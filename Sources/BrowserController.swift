import Foundation
import SwiftUI
import Combine

// MARK: - BrowserController

/// Owns the tab collection and coordinates app-wide browser behavior:
/// tab creation/closing, inactive-tab sleeping, the Mock Pro main menu,
/// private tabs, and reloads when protection settings change.
@MainActor
final class BrowserController: ObservableObject {
    static let shared = BrowserController()

    @Published private(set) var tabs: [BrowserTab] = []
    @Published private(set) var activeTabID: UUID?
    @Published var isMenuOpen = false
    /// Number of tabs currently in the sleeping state.
    @Published private(set) var sleepingTabCount = 0

    // Full-screen floating URL bar (⌘T while browser chrome is hidden)
    @Published private(set) var isFloatingURLBarVisible = false
    @Published var floatingURLText = ""
    @Published private(set) var floatingFocusRequest = 0
    private var floatingTabIsPrivate = false

    // Memory optimisation feedback
    @Published private(set) var isOptimizingMemory = false
    @Published private(set) var lastOptimizationSummary: String?
    @Published private(set) var toastMessage: String?

    private var cancellables = Set<AnyCancellable>()
    private var sleepTasks: [UUID: Task<Void, Never>] = [:]
    private var toastTask: Task<Void, Never>?

    var activeTab: BrowserTab? {
        guard let activeTabID else { return nil }
        return tabs.first { $0.id == activeTabID }
    }

    var isLoading: Bool {
        tabs.contains { $0.isLoading }
    }

    var inactiveTabCount: Int {
        max(0, tabs.count - 1)
    }

    /// Tabs that are not suspended (kept loaded or lightweight blank tabs).
    var activeTabCount: Int {
        max(0, tabs.count - sleepingTabCount)
    }

    private init() {
        let first = makeTab(isPrivate: SettingsStore.shared.privateBrowsing)
        tabs = [first]
        activeTabID = first.id

        ContentBlocker.shared.onRulesApplied = { [weak self] in
            self?.reloadTabsForProtectionChange()
        }
        observeSettings()
        observeMemoryPressure()
        observeTheme()
        observeChromeMode()
    }

    // MARK: Tab management

    /// Handles the ⌘T shortcut / File > New Tab. In website full-screen mode it
    /// presents the compact floating URL bar over the current page instead of
    /// revealing the full toolbar or immediately replacing the visible page.
    func newTabFromShortcut() {
        if ChromeMode.shared.chromeHidden {
            presentFloatingURLBar()
        } else {
            if FramelessMode.shared.isActive {
                FramelessMode.shared.revealTemporarily(seconds: 2.6)
            }
            _ = newTab()
        }
    }

    @discardableResult
    func newTab(private explicitPrivate: Bool = false, focusAddress: Bool = true) -> BrowserTab {
        let usePrivate = explicitPrivate || SettingsStore.shared.privateBrowsing
        let tab = makeTab(isPrivate: usePrivate)
        isMenuOpen = false
        let previousID = activeTabID
        tabs.append(tab)
        activeTabID = tab.id
        if let previousID, let previous = tabs.first(where: { $0.id == previousID }) {
            cancelSleepTask(for: previous.id)
            previous.prepareForDeactivation()
            previous.inactiveSince = Date()
            scheduleSleep(for: previous)
        }
        updateTabStats()
        if focusAddress {
            let tabID = tab.id
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard let self, self.activeTabID == tabID, let current = self.activeTab else { return }
                // Only focus programmatically if the URL field wasn't
                // focused already; automatic focus must not steal characters.
                guard !current.isAddressFocused else { return }
                current.focusAddressBar(selectAll: false)
            }
        }
        return tab
    }

    func selectTab(_ id: UUID) {
        guard let target = tabs.first(where: { $0.id == id }) else { return }
        isMenuOpen = false
        guard id != activeTabID else { return }
        let previousID = activeTabID
        cancelSleepTask(for: id)
        target.inactiveSince = nil
        target.wakeFromSleep()
        activeTabID = id
        if let previousID, let previous = tabs.first(where: { $0.id == previousID }) {
            cancelSleepTask(for: previous.id)
            previous.prepareForDeactivation()
            previous.inactiveSince = Date()
            scheduleSleep(for: previous)
        }
        updateTabStats()
    }

    /// Selects a tab by its zero-based position in the tab strip (⌘1…⌘9).
    func selectTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectTab(tabs[index].id)
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let closing = tabs[index]
        let wasActive = activeTabID == id
        isMenuOpen = false
        cancelSleepTask(for: id)
        closing.onSleepStateChange = nil
        closing.prepareForClose()
        tabs.remove(at: index)
        if tabs.isEmpty {
            let replacement = makeTab(isPrivate: SettingsStore.shared.privateBrowsing)
            tabs = [replacement]
            activeTabID = replacement.id
        } else if wasActive {
            let nextIndex = min(index, tabs.count - 1)
            let next = tabs[nextIndex]
            cancelSleepTask(for: next.id)
            next.inactiveSince = nil
            next.wakeFromSleep()
            activeTabID = next.id
        }
        updateTabStats()
    }

    func closeActiveTab() {
        guard let id = activeTabID else { return }
        closeTab(id)
    }

    /// Closes every tab except the active one.
    func closeInactiveTabs() {
        guard let activeID = activeTabID, tabs.count > 1 else { return }
        let closing = tabs.filter { $0.id != activeID }
        guard !closing.isEmpty else { return }
        isMenuOpen = false
        for tab in closing {
            cancelSleepTask(for: tab.id)
            tab.onSleepStateChange = nil
            tab.prepareForClose()
        }
        let ids = Set(closing.map(\.id))
        tabs.removeAll { ids.contains($0.id) }
        updateTabStats()
    }

    func nextTab() {
        guard tabs.count > 1, let current = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        selectTab(tabs[(current + 1) % tabs.count].id)
    }

    func previousTab() {
        guard tabs.count > 1, let current = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        selectTab(tabs[(current - 1 + tabs.count) % tabs.count].id)
    }

    func toggleMenu() {
        if let tab = activeTab, !isMenuOpen {
            tab.dismissSuggestions(clear: true)
        }
        if !isMenuOpen, FramelessMode.shared.isActive {
            FramelessMode.shared.revealTemporarily(seconds: 2.6)
        }
        withAnimation(Motion.menu) {
            isMenuOpen.toggle()
        }
    }

    func closeMenu() {
        guard isMenuOpen else { return }
        withAnimation(Motion.menu) {
            isMenuOpen = false
        }
    }

    /// Closes every tab and starts over with a single blank tab.
    func resetAllTabs(private makePrivate: Bool) {
        isMenuOpen = false
        isFloatingURLBarVisible = false
        floatingURLText = ""
        for task in sleepTasks.values { task.cancel() }
        sleepTasks.removeAll()
        for tab in tabs {
            tab.onSleepStateChange = nil
            tab.prepareForClose()
        }
        let replacement = makeTab(isPrivate: makePrivate)
        tabs = [replacement]
        activeTabID = replacement.id
        updateTabStats()
    }

    func openNewPrivateTab() {
        // Match ⌘T: while website full-screen, collect the address in the
        // floating bar instead of exposing a blank tab with hidden chrome.
        if ChromeMode.shared.chromeHidden {
            presentFloatingURLBar(private: true)
        } else {
            if FramelessMode.shared.isActive {
                FramelessMode.shared.revealTemporarily(seconds: 2.6)
            }
            _ = newTab(private: true, focusAddress: true)
        }
    }

    // MARK: Full-screen floating URL bar

    func presentFloatingURLBar(private privateTab: Bool = false) {
        isMenuOpen = false
        activeTab?.dismissSuggestions(clear: true)
        activeTab?.blurAddressBar()
        floatingTabIsPrivate = privateTab || SettingsStore.shared.privateBrowsing
        floatingURLText = ""
        floatingFocusRequest += 1
        if isFloatingURLBarVisible { return }
        withAnimation(Motion.floatingBar) {
            isFloatingURLBarVisible = true
        }
    }

    func dismissFloatingURLBar(restoreFocus: Bool = true) {
        guard isFloatingURLBarVisible else { return }
        withAnimation(Motion.floatingBar) {
            isFloatingURLBarVisible = false
        }
        floatingURLText = ""
        floatingTabIsPrivate = false
        if restoreFocus {
            let tab = activeTab
            DispatchQueue.main.async {
                tab?.focusWebContent()
            }
        }
    }

    func submitFloatingURLBar() {
        let raw = floatingURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let usePrivate = floatingTabIsPrivate || SettingsStore.shared.privateBrowsing
        withAnimation(Motion.floatingBar) {
            isFloatingURLBarVisible = false
        }
        floatingURLText = ""
        floatingTabIsPrivate = false
        guard !raw.isEmpty else {
            activeTab?.focusWebContent()
            return
        }
        // The new tab is created lazily on submit and navigates immediately;
        // full-screen chrome stays hidden.
        let tab = newTab(private: usePrivate, focusAddress: false)
        tab.navigate(to: raw)
    }

    // MARK: Inactive-tab sleeping

    /// Puts every inactive tab that can sleep into the sleeping state now.
    func sleepInactiveTabsNow() {
        for tab in tabs where tab.id != activeTabID {
            guard !tab.isSleeping else { continue }
            cancelSleepTask(for: tab.id)
            if tab.sleepIfPossible() { continue }
            _ = tab.releaseIdleResourcesForMemory()
        }
        updateTabStats()
    }

    // MARK: Memory optimisation

    /// Manual "Optimize Memory" action. Suspends eligible inactive tabs (even
    /// when the automatic sleep timer is off), releases idle tab web views,
    /// frees only in-memory caches and reports what actually happened. The
    /// active tab is never touched.
    func optimizeMemory() async {
        guard !isOptimizingMemory else { return }
        isOptimizingMemory = true
        defer { isOptimizingMemory = false }

        MemoryManager.shared.refreshMemorySnapshot()
        let before = MemoryManager.shared.snapshot.totalBrowserBytes

        var suspended = 0
        var releasedIdlePages = 0
        var alreadySleeping = 0
        for tab in tabs where tab.id != activeTabID {
            if tab.isSleeping {
                alreadySleeping += 1
                continue
            }
            cancelSleepTask(for: tab.id)
            _ = tab.sleepIfPossible() || tab.releaseIdleResourcesForMemory()
            if tab.isSleeping {
                suspended += 1
            } else if tab.webView == nil && tab.overlay == nil {
                // `releaseIdleResourcesForMemory` returned a stray blank tab
                // with no page to sleep; it still released a WebKit view.
                releasedIdlePages += 1
            }
        }
        updateTabStats()

        // Only in-memory caches are released here; cookies and storage remain.
        await PrivacyManager.shared.releaseMemoryCaches()

        // Give WebKit a moment to retire released content processes so the
        // reported saving reflects the optimisation.
        try? await Task.sleep(nanoseconds: 250_000_000)
        MemoryManager.shared.refreshMemorySnapshot()
        let after = MemoryManager.shared.snapshot.totalBrowserBytes
        let freed = before > after ? before - after : 0

        var pieces: [String] = []
        if suspended > 0 {
            pieces.append("Suspended \(suspended) inactive tab\(suspended == 1 ? "" : "s")")
        } else if alreadySleeping > 0 {
            pieces.append("\(alreadySleeping) inactive tab\(alreadySleeping == 1 ? "" : "s") already suspended")
        } else {
            pieces.append("No inactive tabs needed suspending")
        }
        if releasedIdlePages > 0 {
            pieces.append("released \(releasedIdlePages) idle page\(releasedIdlePages == 1 ? "" : "s")")
        }
        if freed > 0 {
            pieces.append("released \(MemoryManager.formatBytes(freed))")
        }
        pieces.append("in-memory caches cleared")
        let summary = pieces.joined(separator: " · ")
        lastOptimizationSummary = summary
        showToast(summary)
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(Motion.toast) {
            toastMessage = message
        }
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.toast) {
                self?.toastMessage = nil
            }
        }
    }

    private func scheduleSleep(for tab: BrowserTab) {
        let tabID = tab.id
        guard tabID != activeTabID else { return }
        sleepTasks[tabID]?.cancel()
        sleepTasks[tabID] = nil
        guard SettingsStore.shared.tabSleepEnabled else { return }
        let since = tab.inactiveSince ?? Date()
        let delay = max(0, SettingsStore.shared.tabSleepDelay.seconds - Date().timeIntervalSince(since))
        sleepTasks[tabID] = Task { @MainActor [weak self, weak tab] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled, let self, let tab else { return }
            self.sleepTasks[tabID] = nil
            guard self.activeTabID != tabID, self.tabs.contains(where: { $0.id == tabID }) else { return }
            tab.sleepIfPossible()
            self.updateTabStats()
        }
    }

    private func rescheduleInactiveTabSleep() {
        for task in sleepTasks.values { task.cancel() }
        sleepTasks.removeAll()
        guard SettingsStore.shared.tabSleepEnabled else { return }
        for tab in tabs where tab.id != activeTabID && !tab.isSleeping {
            if tab.inactiveSince == nil { tab.inactiveSince = Date() }
            scheduleSleep(for: tab)
        }
    }

    private func cancelSleepTask(for id: UUID) {
        sleepTasks[id]?.cancel()
        sleepTasks[id] = nil
    }

    private func makeTab(isPrivate: Bool) -> BrowserTab {
        let tab = BrowserTab(isPrivate: isPrivate)
        tab.onSleepStateChange = { [weak self] in
            self?.updateTabStats()
        }
        tab.onAudioStateChange = { [weak self, weak tab] playing in
            guard let self, let tab else { return }
            // Once background media stops, restart the sleep grace period so
            // the tab can be suspended again after the configured delay.
            if !playing, tab.id != self.activeTabID, !tab.isSleeping, self.tabs.contains(where: { $0.id == tab.id }) {
                tab.inactiveSince = Date()
                self.scheduleSleep(for: tab)
            }
        }
        return tab
    }

    private func updateTabStats() {
        let count = tabs.reduce(0) { $0 + ($1.isSleeping ? 1 : 0) }
        if count != sleepingTabCount {
            sleepingTabCount = count
        }
    }

    // MARK: Protection changes

    func reloadTabsForProtectionChange() {
        for tab in tabs {
            tab.reloadForProtectionChange()
        }
    }

    // MARK: Observing

    private func observeSettings() {
        let store = SettingsStore.shared

        store.$privateBrowsing
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.applyGlobalPrivateMode(enabled)
            }
            .store(in: &cancellables)

        store.$blockMixedContent
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.tabs.forEach { $0.updateMixedContentSetting() }
            }
            .store(in: &cancellables)

        store.$httpsFirst
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.tabs.forEach { $0.applyHTTPSFirstToSuggestions() }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(store.$searchEngine, store.$searchSuggestionsEnabled)
            .dropFirst()
            .sink { [weak self] _ in
                SuggestionService.shared.clearCache()
                self?.tabs.forEach { $0.applyHTTPSFirstToSuggestions() }
            }
            .store(in: &cancellables)

        let adSettings = Publishers.CombineLatest4(
            store.$adBlockingEnabled,
            store.$blockAds,
            store.$blockTracking,
            store.$blockTrackingScripts
        )
        Publishers.CombineLatest(adSettings, store.$maliciousBlockingEnabled)
            .dropFirst()
            .debounce(for: .milliseconds(70), scheduler: RunLoop.main)
            .sink { _ in
                ContentBlocker.shared.settingsDidChange()
            }
            .store(in: &cancellables)

        store.$memorySaverEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                for tab in self.tabs {
                    tab.applyMemorySaverChange()
                }
                if enabled {
                    self.sleepInactiveTabsNow()
                    self.showToast("Memory Saver on — YouTube now loads its lightweight mobile page")
                } else {
                    self.showToast("Memory Saver off — YouTube loads the full desktop page")
                }
            }
            .store(in: &cancellables)

        store.$tabSleepEnabled
            .dropFirst()
            .sink { [weak self] _ in
                self?.rescheduleInactiveTabSleep()
            }
            .store(in: &cancellables)

        store.$tabSleepDelay
            .dropFirst()
            .sink { [weak self] _ in
                self?.rescheduleInactiveTabSleep()
            }
            .store(in: &cancellables)
    }

    private func observeTheme() {
        ThemeManager.shared.$isDark
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                let palette = ThemeManager.shared.palette
                self?.tabs.forEach { $0.themeDidChange(palette) }
            }
            .store(in: &cancellables)
    }

    private func observeMemoryPressure() {
        NotificationCenter.default.publisher(for: .browserMemoryPressure)
            .sink { [weak self] _ in
                self?.sleepInactiveTabsNow()
            }
            .store(in: &cancellables)
    }

    private func observeChromeMode() {
        ChromeMode.shared.$chromeHidden
            .dropFirst()
            .sink { [weak self] hidden in
                guard let self else { return }
                if hidden {
                    // Entering website full-screen: clear transient chrome UI
                    // and hand keyboard focus to the page.
                    self.closeMenu()
                    let tab = self.activeTab
                    tab?.dismissSuggestions(clear: true)
                    tab?.blurAddressBar()
                    DispatchQueue.main.async {
                        tab?.focusWebContent()
                    }
                } else {
                    // Leaving website full-screen dismisses any floating URL bar.
                    self.dismissFloatingURLBar(restoreFocus: false)
                }
            }
            .store(in: &cancellables)
    }

    private func applyGlobalPrivateMode(_ enabled: Bool) {
        if let only = tabs.first, tabs.count == 1, only.isBlank, only.isPrivate == enabled {
            return
        }
        resetAllTabs(private: enabled)
    }
}
