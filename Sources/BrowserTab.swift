import Foundation
import AppKit
import WebKit
import Combine
import ObjectiveC

// MARK: - Overlay model

enum BrowserOverlay: Equatable, Hashable {
    case invalidAddress(String)
    case unsupportedScheme(scheme: String, input: String)
    case blockedMalicious(host: String, url: String)
    case tlsFailure(url: String, host: String, detail: String)
    case loadFailure(url: String, title: String, message: String, detail: String)
    case crashed(url: String)

    var isRetryable: Bool {
        switch self {
        case .tlsFailure, .loadFailure, .crashed: return true
        default: return false
        }
    }
}

// MARK: - Guarded WebKit runtime telemetry

/// Optional WebKit runtime probes used for real process-level telemetry and
/// media protection. Every selector is resolved defensively; if a future
/// WebKit removes it, the app falls back to aggregate attribution and the
/// injected media observer instead of failing.
private enum WebKitProcessIntrospection {
    private typealias PIDGetter = @convention(c) (AnyObject, Selector) -> Int32
    private typealias BoolGetter = @convention(c) (AnyObject, Selector) -> Bool

    private static let webProcessSelector = NSSelectorFromString("_webProcessIdentifier")
    private static let provisionalProcessSelector = NSSelectorFromString("_provisionalWebProcessIdentifier")
    private static let playingAudioSelector = NSSelectorFromString("_isPlayingAudio")

    private static let webProcessGetter: PIDGetter? = {
        guard let method = class_getInstanceMethod(WKWebView.self, webProcessSelector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: PIDGetter.self)
    }()

    private static let provisionalProcessGetter: PIDGetter? = {
        guard let method = class_getInstanceMethod(WKWebView.self, provisionalProcessSelector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: PIDGetter.self)
    }()

    private static let playingAudioGetter: BoolGetter? = {
        guard let method = class_getInstanceMethod(WKWebView.self, playingAudioSelector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: BoolGetter.self)
    }()

    static func rendererPID(of webView: WKWebView) -> Int32? {
        if let getter = webProcessGetter {
            let pid = getter(webView, webProcessSelector)
            if pid > 0 { return pid }
        }
        if let getter = provisionalProcessGetter {
            let pid = getter(webView, provisionalProcessSelector)
            if pid > 0 { return pid }
        }
        return nil
    }

    static func engineReportsPlayingAudio(_ webView: WKWebView) -> Bool {
        guard let getter = playingAudioGetter else { return false }
        return getter(webView, playingAudioSelector)
    }
}

// MARK: - Tab strip summary

/// Small, separate observable object for lightweight tab-strip views. It only
/// changes when a visual property of the tab chip changes (title, sleep/audio
/// state, favicon host), so frequent address-bar/navigation/progress updates
/// on `BrowserTab` never re-render every open tab.
@MainActor
final class TabSummary: ObservableObject, Identifiable {
    let id: UUID
    @Published fileprivate(set) var title: String = "New Tab"
    @Published fileprivate(set) var host: String = ""
    @Published fileprivate(set) var isPrivate: Bool
    @Published fileprivate(set) var isSleeping: Bool = false
    @Published fileprivate(set) var isPlayingAudio: Bool = false

    init(id: UUID, isPrivate: Bool) {
        self.id = id
        self.isPrivate = isPrivate
    }
}

// MARK: - BrowserTab

/// One browsing tab: a WebKit-backed page, its address field state, overlay,
/// and tab title. Each tab owns its own WKWebView. Private tabs use a fresh
/// non-persistent WKWebsiteDataStore.
@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id: UUID
    let isPrivate: Bool
    /// Lightweight projection consumed by tab-strip/sidebar rows.
    let summary: TabSummary

    // Tab strip
    @Published var title: String = "New Tab" {
        didSet { if summary.title != title { summary.title = title } }
    }

    // Address / suggestions
    @Published var urlText: String = ""
    @Published private(set) var suggestions: [SuggestionItem] = []
    @Published private(set) var showSuggestions = false
    @Published private(set) var selectedSuggestion: Int?
    @Published private(set) var isAddressFocused = false
    @Published private(set) var addressRevision = 0
    @Published private(set) var focusRequest = 0
    @Published private(set) var blurRequest = 0

    /// True only between an explicit focus request and the URL field consuming
    /// it. Kept out of `@Published` so consuming it during a SwiftUI view update
    /// never triggers a state-mutation warning or a second render pass.
    private(set) var wantsAddressFocus = false
    /// Whether the pending focus request should select the existing address
    /// text. Automatic new-tab focus keeps this false so it can never overwrite
    /// characters the user already started typing.
    private(set) var wantsSelectAllOnFocus = true

    // Page / navigation
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var currentURL: URL? {
        didSet { syncSummaryHost() }
    }
    @Published private(set) var hasCommittedPage = false
    @Published private(set) var overlay: BrowserOverlay?
    @Published private(set) var webView: WKWebView?
    @Published private(set) var isSleeping = false {
        didSet { if summary.isSleeping != isSleeping { summary.isSleeping = isSleeping } }
    }
    /// True while page media (audio or video) is actively playing. Updated by
    /// a tiny document-end media observer so inactive-tab sleep never freezes a
    /// tab that is playing sound.
    @Published private(set) var isPlayingAudio = false {
        didSet { if summary.isPlayingAudio != isPlayingAudio { summary.isPlayingAudio = isPlayingAudio } }
    }

    /// True while an overlay can be dismissed back to a real committed page.
    var overlayHasPriorPage: Bool { overlay != nil && overlayReturnsToPage && hasCommittedPage }

    var isBlank: Bool { webView == nil && overlay == nil && !isSleeping }

    /// True when the tab has no rendering environment at all yet: a brand new
    /// empty tab or a tab returned to blank. The workspace shows a lightweight
    /// SwiftUI placeholder for this state and never instantiates a WKWebView.
    var showsNewTabPlaceholder: Bool { webView == nil && overlay == nil && !isSleeping }

    /// A tab can be put to sleep once it has a committed, settled page that
    /// isn't showing an overlay and isn't playing media. Sleep releases the
    /// WKWebView (and its page memory) while keeping the tab's title, address
    /// and position in the tab strip.
    var canSleep: Bool {
        guard !isSleeping, overlay == nil, hasCommittedPage, currentURL != nil,
              !isLoading, let webView, !isPlayingAudio else { return false }
        return !WebKitProcessIntrospection.engineReportsPlayingAudio(webView)
    }

    /// Explicit task-manager suspension also covers an idle background view
    /// that never committed a page, as long as nothing active would be lost.
    var canSuspend: Bool {
        guard !isSleeping, overlay == nil, !isLoading, let webView, !isPlayingAudio else { return false }
        return !WebKitProcessIntrospection.engineReportsPlayingAudio(webView)
    }

    /// The real WebContent process currently rendering this tab, when WebKit
    /// exposes it. Used by the task manager; nil for blank/suspended tabs.
    var rendererProcessIdentifier: Int32? {
        guard !isSleeping, let webView else { return nil }
        return WebKitProcessIntrospection.rendererPID(of: webView)
    }

    /// When this tab stopped being the active tab. Managed by BrowserController.
    var inactiveSince: Date?
    /// Called after this tab enters or leaves the sleeping state.
    var onSleepStateChange: (() -> Void)?
    /// Called when media playback starts or stops in this tab.
    var onAudioStateChange: ((Bool) -> Void)?

    // MARK: Private state

    weak var hostView: NSView?
    private let navigation = NavigationController()
    /// Created lazily on the first navigation so an empty tab never allocates
    /// a WebKit data store or rendering environment.
    private var cachedDataStore: WKWebsiteDataStore?
    private var dataStore: WKWebsiteDataStore {
        if let cachedDataStore { return cachedDataStore }
        // Reuse one data store per private tab so cookies and logins survive a
        // sleep/wake cycle while remaining non-persistent for the tab's lifetime.
        let store = isPrivate ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore.default()
        cachedDataStore = store
        return store
    }
    private let mediaHandler = MediaActivityHandler()
    private static let mediaHandlerName = "obMedia"
    /// Identifiers of frames that currently report playing media. Each injected
    /// frame script generates a document-local id so SPA URL changes never
    /// strand an "audio playing" flag, and multiple frames aggregate correctly.
    private var playingMediaFrames: Set<String> = []
    private var suggestionTask: Task<Void, Never>?
    private var hideSuggestionsTask: Task<Void, Never>?
    private var isUserEditingAddress = false
    private var pendingURL: URL?
    private var failedURL: URL?
    private var overlayReturnsToPage = false
    private var crashRecoveryAttempts = 0
    private var pendingProtectionReload = false
    private var latestNavState = NavigationState()
    private var sleepRestoreURL: URL?
    /// WKWebView's serialized interaction state (back/forward history, scroll
    /// position, form values) kept while a tab is suspended.
    private var sleepInteractionState: Any?

    private struct PendingWakeRestore {
        let state: Any
        let url: URL?
    }
    private var pendingWakeRestore: PendingWakeRestore?
    private var pendingWakeRestoreAttempts = 0
    private var awaitingWakeRestore = false
    private var wakeRestoreWatchdog: Task<Void, Never>?

    // MARK: Init

    init(isPrivate: Bool) {
        let identifier = UUID()
        self.id = identifier
        self.isPrivate = isPrivate
        self.summary = TabSummary(id: identifier, isPrivate: isPrivate)
        super.init()
        mediaHandler.tab = self
        navigation.onChange = { [weak self] state in
            self?.navigationStateDidChange(state)
        }
    }

    private func syncSummaryHost() {
        let host = isPrivate ? "" : (currentURL?.host?.lowercased() ?? "")
        if summary.host != host { summary.host = host }
    }

    // MARK: Hosting

    func hostDidAttach(_ host: NSView) {
        hostView = host
        if isSleeping {
            // Never mutate published state synchronously inside a SwiftUI view
            // update; wake on the next run-loop turn instead.
            DispatchQueue.main.async { [weak self] in self?.wakeFromSleep() }
            return
        }
        attachWebViewIfNeeded()
        if pendingWakeRestore != nil {
            // Restore only once SwiftUI has placed the host in its window.
            pendingWakeRestoreAttempts = 0
            DispatchQueue.main.async { [weak self] in self?.applyPendingWakeRestoreIfPossible() }
            return
        }
        if pendingProtectionReload, hasCommittedPage, overlay == nil {
            pendingProtectionReload = false
            if !isLoading { webView?.reload() }
        }
    }

    func hostDidDetach(_ host: NSView) {
        guard hostView === host else { return }
        if webView?.superview === host {
            webView?.removeFromSuperview()
        }
        hostView = nil
    }

    private func attachWebViewIfNeeded() {
        guard let host = hostView, let webView else { return }
        guard webView.superview !== host else { return }
        webView.removeFromSuperview()
        webView.frame = host.bounds
        webView.autoresizingMask = [.width, .height]
        host.addSubview(webView)
    }

    /// Safari's marketing version from the installed app, used to build an
    /// accurate Safari-compatible UA suffix. Refreshes with system updates.
    private static let safariApplicationName: String? = {
        let candidates = [
            "/Applications/Safari.app/Contents/Info.plist",
            "/System/Cryptexes/App/System/Applications/Safari.app/Contents/Info.plist",
            "/System/Applications/Safari.app/Contents/Info.plist"
        ]
        for path in candidates {
            if let info = NSDictionary(contentsOfFile: path),
               let version = info["CFBundleShortVersionString"] as? String,
               !version.isEmpty {
                return "Version/\(version) Safari/605.1.15"
            }
        }
        return nil
    }()

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }

        // Lazy initialization: a WKWebView, its configuration, content-rule
        // controller and data store are only created once this tab actually
        // navigates. Empty tabs therefore cost no WebKit renderer memory.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        // WKWebView's default UA omits Safari's `Version/... Safari/...` tokens,
        // so some sites show false "update your browser" banners even though
        // this runs on the system WebKit engine. Append the real installed
        // Safari identity; this does not spoof a different engine or platform.
        if let safariName = Self.safariApplicationName {
            config.applicationNameForUserAgent = safariName
        }
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Let WebKit's own scheduler suspend the web process of detached
        // background tabs while keeping the page alive (no reload when the
        // user switches back before the sleep delay).
        config.preferences.inactiveSchedulingPolicy = .suspend
        Self.applyMemoryPreferences(to: config.preferences)
        let controller = WKUserContentController()
        config.userContentController = controller
        Self.installUserScripts(on: controller)
        controller.add(mediaHandler, name: Self.mediaHandlerName)
        ContentBlocker.shared.attach(to: controller)

        let wv = WKWebView(frame: hostView?.bounds ?? .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        // WKWebView renders through WebKit's GPU process by default. Keep the
        // host layer-backed and sized with springs/struts (no Auto Layout pass
        // per frame) so resizing and native async wheel scrolling stay on the
        // compositor fast path.
        wv.wantsLayer = true
        wv.translatesAutoresizingMaskIntoConstraints = true
        wv.autoresizingMask = [.width, .height]
        wv.underPageBackgroundColor = NSColor(ThemeManager.shared.palette.contentBackground)
        if #available(macOS 13.3, *) {
            wv.isInspectable = false
        }

        webView = wv
        navigation.attach(to: wv)
        attachWebViewIfNeeded()
        return wv
    }

    private static func mediaActivityScript() -> WKUserScript {
        let source = """
        (function() {
          if (window.__northMedia) { return; }
          window.__northMedia = true;
          var frameId = Math.random().toString(36).slice(2) + '-' + Date.now();
          var last = null;
          function post(playing) {
            try { window.webkit.messageHandlers.obMedia.postMessage({ frame: frameId, playing: playing }); } catch (e) {}
          }
          function report() {
            var media = document.querySelectorAll('video, audio');
            var playing = false;
            for (var i = 0; i < media.length; i++) {
              var m = media[i];
              if (!m.paused && !m.ended) { playing = true; break; }
            }
            if (playing !== last) {
              last = playing;
              post(playing);
            }
          }
          ['play', 'playing', 'pause', 'ended', 'emptied', 'abort'].forEach(function(t) {
            document.addEventListener(t, report, true);
          });
          window.addEventListener('pagehide', function() { post(false); }, true);
          report();
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    func mediaActivityDidChange(_ playing: Bool, frame: String) {
        if playing {
            playingMediaFrames.insert(frame)
        } else {
            playingMediaFrames.remove(frame)
        }
        let nowPlaying = !playingMediaFrames.isEmpty
        guard isPlayingAudio != nowPlaying else { return }
        isPlayingAudio = nowPlaying
        onAudioStateChange?(nowPlaying)
    }

    private func clearPlayingMedia(notify: Bool) {
        playingMediaFrames.removeAll()
        guard isPlayingAudio else { return }
        isPlayingAudio = false
        if notify { onAudioStateChange?(false) }
    }

    // MARK: Public actions

    func focusAddressBar(selectAll: Bool = true) {
        wantsSelectAllOnFocus = selectAll
        wantsAddressFocus = true
        focusRequest += 1
    }

    /// Called by the URL field as soon as it has actually taken first responder.
    func consumeAddressFocus() {
        wantsAddressFocus = false
    }

    func blurAddressBar() {
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }
        if showSuggestions { scheduleHideAfterBlur() }
        blurRequest += 1
    }

    /// Clears transient editing state when this tab stops being the active tab.
    func prepareForDeactivation() {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        showSuggestions = false
        selectedSuggestion = nil
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }
        blurRequest += 1
    }

    private func requestAddressBlur() {
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }
        blurRequest += 1
    }

    func addressFocusDidChange(_ focused: Bool) {
        if focused {
            wantsAddressFocus = false
            hideSuggestionsTask?.cancel()
            if !isAddressFocused { isAddressFocused = true }
        } else {
            isUserEditingAddress = false
            if isAddressFocused { isAddressFocused = false }
            scheduleHideAfterBlur()
        }
    }

    func addressTextDidChange(_ text: String) {
        hideSuggestionsTask?.cancel()
        isUserEditingAddress = true
        urlText = text
        selectedSuggestion = nil
        scheduleSuggestions(for: text)
    }

    func navigate(to raw: String) {
        dismissSuggestions(clear: true)
        switch URLClassifier.classify(raw, httpsFirst: SettingsStore.shared.httpsFirst) {
        case .blank:
            break
        case .url(let url):
            if SecurityManager.shared.isMalicious(host: url.host ?? "") {
                showMaliciousOverlay(url: url, isTyped: true)
            } else {
                startLoad(url: url)
            }
        case .search(let query):
            performSearch(query)
        case .invalid(let text):
            showInvalidOverlay(for: text)
        }
    }

    func acceptAddressEntry() {
        if let index = selectedSuggestion, suggestions.indices.contains(index) {
            selectSuggestion(index)
            return
        }
        // If the typed text isn't a complete URL yet but matches a known
        // visited URL's host, open that URL on Enter.
        if let index = firstOpenURLSuggestionMatchingPrefix() {
            selectSuggestion(index)
            return
        }
        navigate(to: urlText)
    }

    private func firstOpenURLSuggestionMatchingPrefix() -> Int? {
        let lower = urlText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        return suggestions.firstIndex { item in
            if case .openURL(let urlString) = item.kind {
                guard let url = URL(string: urlString), let host = url.host else { return false }
                return host.lowercased().hasPrefix(lower)
            }
            return false
        }
    }

    func moveSuggestionSelection(up: Bool) -> Bool {
        guard showSuggestions, !suggestions.isEmpty else { return false }
        let count = suggestions.count
        if let current = selectedSuggestion {
            selectedSuggestion = up ? (current - 1 + count) % count : (current + 1) % count
        } else {
            selectedSuggestion = up ? count - 1 : 0
        }
        return true
    }

    func selectSuggestion(_ index: Int) {
        guard suggestions.indices.contains(index) else { return }
        let item = suggestions[index]
        dismissSuggestions(clear: true)
        switch item.kind {
        case .search(let query):
            performSearch(query)
        case .openURL(let urlString):
            if let url = URL(string: urlString) {
                if SecurityManager.shared.isMalicious(host: url.host ?? "") {
                    showMaliciousOverlay(url: url, isTyped: true)
                } else {
                    startLoad(url: url)
                }
            }
        }
    }

    func cancelAddressEditing() {
        if showSuggestions {
            dismissSuggestions(clear: false)
            return
        }
        if overlay != nil, overlayReturnsToPage, hasCommittedPage {
            dismissOverlayToCurrentPage()
        } else if let currentURL {
            setAddressText(URLClassifier.displayString(for: currentURL))
        } else if !hasCommittedPage {
            setAddressText("")
        }
    }

    func dismissSuggestions(clear: Bool = false) {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        showSuggestions = false
        selectedSuggestion = nil
        if clear { suggestions = [] }
    }

    func goBack() {
        dismissSuggestions(clear: true)
        blurRequest += 1
        if overlay != nil {
            if overlayReturnsToPage, hasCommittedPage {
                dismissOverlayToCurrentPage()
            }
            return
        }
        guard let webView, webView.canGoBack else { return }
        webView.goBack()
    }

    func goForward() {
        dismissSuggestions(clear: true)
        guard overlay == nil, let webView, webView.canGoForward else { return }
        webView.goForward()
    }

    func reloadOrStop() {
        if isLoading {
            webView?.stopLoading()
            isLoading = false
            progress = 0
            refreshNavigationAvailability()
            return
        }
        reload()
    }

    func reload() {
        if overlay != nil {
            retryFailedNavigation()
            return
        }
        guard let webView, hasCommittedPage else { return }
        webView.reload()
    }

    func retryFailedNavigation() {
        if let overlay {
            switch overlay {
            case .invalidAddress, .unsupportedScheme:
                focusAddressBar()
                return
            case .blockedMalicious:
                backToSafety()
                return
            default:
                break
            }
        }
        guard let url = failedURL else { return }
        startLoad(url: url)
    }

    func backToSafety() {
        guard overlay != nil else { return }
        if overlayReturnsToPage, hasCommittedPage {
            dismissOverlayToCurrentPage()
        } else {
            returnToBlank()
        }
    }

    /// Tears down this tab's page and returns it to a blank start page.
    func returnToBlank() {
        discardWebView()
        resetTransientState()
        title = "New Tab"
    }

    func prepareForClose() {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        wakeRestoreWatchdog?.cancel()
        wakeRestoreWatchdog = nil
        onSleepStateChange = nil
        onAudioStateChange = nil
        sleepInteractionState = nil
        sleepRestoreURL = nil
        pendingWakeRestore = nil
        awaitingWakeRestore = false
        discardWebView()
        cachedDataStore = nil
    }

    /// Gives keyboard focus back to the hosted web content (used after the
    /// floating full-screen URL bar is dismissed).
    func focusWebContent() {
        guard let wv = webView, let window = wv.window ?? hostView?.window else { return }
        window.makeFirstResponder(wv)
    }

    /// Releases this tab's WKWebView while remembering where the page was.
    /// Called only for inactive tabs; returns false when the tab cannot sleep.
    @discardableResult
    func sleepIfPossible() -> Bool {
        guard canSleep, let url = currentURL else { return false }
        enterSleep(restoring: url)
        return true
    }

    /// Extra pass used by the manual "Optimize Memory" action for inactive tabs
    /// that own an idle WKWebView but are not covered by `canSleep` (for
    /// example a failed load with no committed page). Never touches the active
    /// tab, audio, loading pages or overlays.
    @discardableResult
    func releaseIdleResourcesForMemory() -> Bool {
        guard !isSleeping, !isLoading, !isPlayingAudio else { return false }
        if canSleep, let url = currentURL {
            enterSleep(restoring: url)
            return true
        }
        guard webView != nil, overlay == nil else { return false }
        if let url = currentURL ?? webView?.url, url.absoluteString != "about:blank" {
            enterSleep(restoring: url)
            return true
        }
        // Blank tab that somehow still owns a web view: release it completely.
        returnToBlank()
        return true
    }

    private func enterSleep(restoring url: URL) {
        sleepRestoreURL = url
        // Archive WebKit's real session/back-forward/scroll/form state before
        // tearing down the view. Public API, no private serialization needed.
        sleepInteractionState = webView?.interactionState

        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        suggestions = []
        showSuggestions = false
        selectedSuggestion = nil
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }

        // Mark sleeping before tearing down the web view so the audio
        // observer's synchronous "false" callback cannot reschedule sleep.
        isSleeping = true
        discardWebView()
        isLoading = false
        progress = 0
        canGoBack = false
        canGoForward = false
        latestNavState = NavigationState()
        pendingProtectionReload = false
        setAddressText(URLClassifier.displayString(for: url))
        onSleepStateChange?()
    }

    /// Recreates the WKWebView for a sleeping tab. When WebKit saved an
    /// interaction state, the new view restores the page, back/forward history,
    /// scroll position and form values in place; only if that is unavailable
    /// does it fall back to loading the saved URL.
    func wakeFromSleep() {
        guard isSleeping else { return }
        isSleeping = false
        wakeRestoreWatchdog?.cancel()
        wakeRestoreWatchdog = nil
        let url = sleepRestoreURL ?? currentURL
        let state = sleepInteractionState
        sleepRestoreURL = nil
        sleepInteractionState = nil
        pendingWakeRestore = nil
        pendingWakeRestoreAttempts = 0
        awaitingWakeRestore = false

        if let state {
            pendingWakeRestore = PendingWakeRestore(state: state, url: url)
            awaitingWakeRestore = true
            if let url {
                hasCommittedPage = true
                pendingURL = url
                if currentURL != url { currentURL = url }
                setAddressText(URLClassifier.displayString(for: url))
            }
            overlay = nil
            overlayReturnsToPage = false
            failedURL = nil
            isLoading = true
            progress = 0.06
            _ = ensureWebView()
            DispatchQueue.main.async { [weak self] in
                self?.applyPendingWakeRestoreIfPossible()
            }
        } else if let url {
            hasCommittedPage = true
            startLoad(url: url)
        }
        onSleepStateChange?()
    }

    private func applyPendingWakeRestoreIfPossible() {
        guard let pending = pendingWakeRestore, let wv = webView, !isSleeping else { return }
        // Setting interactionState starts a restoration navigation; wait until
        // SwiftUI has mounted the host in a window so the restored view has a
        // real backing store and visible viewport.
        guard hostView?.window != nil, wv.window != nil else {
            pendingWakeRestoreAttempts += 1
            if pendingWakeRestoreAttempts <= 60 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.applyPendingWakeRestoreIfPossible()
                }
            } else {
                fallbackFromWakeRestore(url: pending.url)
            }
            return
        }
        pendingWakeRestore = nil
        pendingWakeRestoreAttempts = 0
        let restoreURL = pending.url
        wv.interactionState = pending.state
        wakeRestoreWatchdog?.cancel()
        wakeRestoreWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self, self.awaitingWakeRestore,
                  let current = self.webView else { return }
            let restoredURL = current.url
            if restoredURL == nil || restoredURL?.absoluteString == "about:blank" {
                self.fallbackFromWakeRestore(url: restoreURL)
            } else {
                self.finishWakeRestore()
                self.navigation.publish()
                self.refreshNavigationAvailability()
            }
        }
    }

    private func finishWakeRestore() {
        guard awaitingWakeRestore else { return }
        awaitingWakeRestore = false
        pendingWakeRestore = nil
        pendingWakeRestoreAttempts = 0
        wakeRestoreWatchdog?.cancel()
        wakeRestoreWatchdog = nil
    }

    private func fallbackFromWakeRestore(url: URL?) {
        guard awaitingWakeRestore else { return }
        let target = url ?? pendingWakeRestore?.url ?? currentURL
        finishWakeRestore()
        if let target {
            startLoad(url: target)
        }
    }

    /// Keeps the page's backdrop in sync when the theme changes.
    func themeDidChange(_ palette: Palette) {
        webView?.underPageBackgroundColor = NSColor(palette.contentBackground)
    }

    func reloadForProtectionChange() {
        guard hasCommittedPage, overlay == nil else { return }
        if hostView?.window != nil, !isSleeping {
            webView?.reload()
        } else {
            pendingProtectionReload = true
        }
    }

    func updateMixedContentSetting() {
        guard let controller = webView?.configuration.userContentController else { return }
        controller.removeAllUserScripts()
        // removeAllUserScripts also dropped the mixed-content and media
        // observers; put them back.
        Self.installUserScripts(on: controller)
        reloadForProtectionChange()
    }

    /// Installs every user script this tab needs. Kept in one place so a
    /// settings change that rebuilds the controller can never silently drop
    /// the media observer or mixed-content protection.
    private static func installUserScripts(on controller: WKUserContentController) {
        if SettingsStore.shared.blockMixedContent {
            controller.addUserScript(SecurityManager.mixedContentScript())
        }
        controller.addUserScript(mediaActivityScript())
    }

    /// WebKit's (non-public) memory preferences, each skipped when the running
    /// WebKit no longer exposes it:
    /// - no back/forward page cache, so navigating away doesn't keep entire
    ///   previous pages (and their processes) alive in RAM;
    /// - smaller audio/video buffers while media plays;
    /// - slower timers and process suppression for hidden pages.
    private static func applyMemoryPreferences(to preferences: WKPreferences) {
        let settings: [(String, Bool)] = [
            ("usesPageCache", false),
            ("lowPowerVideoAudioBufferSizeEnabled", true),
            ("hiddenPageDOMTimerThrottlingEnabled", true),
            ("pageVisibilityBasedProcessSuppressionEnabled", true)
        ]
        for (key, value) in settings {
            let setter = "set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
            if preferences.responds(to: NSSelectorFromString("_" + setter)) {
                preferences.setValue(value, forKey: key)
            }
        }
    }

    func applyHTTPSFirstToSuggestions() {
        guard isAddressFocused, !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        scheduleSuggestions(for: urlText)
    }

    // MARK: Core loading

    private func performSearch(_ query: String) {
        let urlString = SettingsStore.shared.searchEngine.searchURL(for: query)
        guard let url = URL(string: urlString) else { return }
        startLoad(url: url)
    }

    private func startLoad(url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            showInvalidOverlay(for: url.absoluteString)
            return
        }
        if SecurityManager.shared.isMalicious(host: url.host ?? "") {
            showMaliciousOverlay(url: url, isTyped: true)
            return
        }

        dismissSuggestions(clear: true)
        finishWakeRestore()
        let wv = ensureWebView()
        overlay = nil
        overlayReturnsToPage = false
        failedURL = nil
        pendingURL = url
        pendingProtectionReload = false
        crashRecoveryAttempts = 0
        isUserEditingAddress = false

        setAddressText(URLClassifier.displayString(for: url))
        if !hasCommittedPage {
            title = displayHost(for: url)
        }
        blurRequest += 1

        isLoading = true
        progress = 0.06
        wv.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 60))
    }

    private func setAddressText(_ text: String) {
        guard urlText != text else { return }
        urlText = text
        addressRevision += 1
    }

    private func showInvalidOverlay(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let scheme = unsupportedScheme(in: trimmed) {
            presentOverlay(.unsupportedScheme(scheme: scheme, input: trimmed))
        } else {
            presentOverlay(.invalidAddress(trimmed))
        }
    }

    private func presentOverlay(_ newOverlay: BrowserOverlay) {
        overlayReturnsToPage = hasCommittedPage && currentURL != nil
        failedURL = nil
        overlay = newOverlay
        isLoading = false
        progress = 0
        pendingURL = nil
        blurRequest += 1
        refreshNavigationAvailability()
    }

    private func showMaliciousOverlay(url: URL, isTyped: Bool) {
        let host = url.host ?? url.absoluteString
        overlayReturnsToPage = hasCommittedPage && currentURL != nil
        failedURL = nil
        if isTyped {
            setAddressText(URLClassifier.displayString(for: url))
        }
        overlay = .blockedMalicious(host: host, url: url.absoluteString)
        isLoading = false
        progress = 0
        pendingURL = nil
        blurRequest += 1
        refreshNavigationAvailability()
    }

    private func showUnsupportedOverlay(scheme: String, input: String) {
        presentOverlay(.unsupportedScheme(scheme: scheme, input: input))
    }

    private func unsupportedScheme(in text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = text[..<colon].lowercased()
        guard !scheme.isEmpty, scheme.count <= 20,
              scheme.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }),
              scheme.first?.isLetter == true else { return nil }
        if scheme == "http" || scheme == "https" { return nil }
        return scheme
    }

    private func dismissOverlayToCurrentPage() {
        overlay = nil
        overlayReturnsToPage = false
        failedURL = nil
        pendingURL = nil
        if let currentURL {
            setAddressText(URLClassifier.displayString(for: currentURL))
        }
        refreshNavigationAvailability()
    }

    private func resetTransientState() {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        suggestions = []
        showSuggestions = false
        selectedSuggestion = nil
        overlay = nil
        overlayReturnsToPage = false
        hasCommittedPage = false
        currentURL = nil
        pendingURL = nil
        failedURL = nil
        isLoading = false
        progress = 0
        canGoBack = false
        canGoForward = false
        crashRecoveryAttempts = 0
        pendingProtectionReload = false
        isSleeping = false
        sleepRestoreURL = nil
        sleepInteractionState = nil
        pendingWakeRestore = nil
        pendingWakeRestoreAttempts = 0
        awaitingWakeRestore = false
        wakeRestoreWatchdog?.cancel()
        wakeRestoreWatchdog = nil
        latestNavState = NavigationState()
        title = "New Tab"
        isUserEditingAddress = false
        setAddressText("")
        blurRequest += 1
        onSleepStateChange?()
    }

    private func discardWebView() {
        wakeRestoreWatchdog?.cancel()
        wakeRestoreWatchdog = nil
        pendingWakeRestore = nil
        pendingWakeRestoreAttempts = 0
        awaitingWakeRestore = false
        navigation.detach()
        if let wv = webView {
            wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.mediaHandlerName)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.stopLoading()
            wv.removeFromSuperview()
            // Ask WebKit to terminate this tab's WebContent process now
            // instead of keeping it warm in the process cache, which can pin
            // hundreds of megabytes after a tab sleeps, closes or navigates.
            let closeSelector = NSSelectorFromString("_close")
            if wv.responds(to: closeSelector) {
                wv.perform(closeSelector)
            }
        }
        webView = nil
        hostView = nil
        clearPlayingMedia(notify: true)
    }

    // MARK: Suggestions

    private func scheduleSuggestions(for text: String) {
        suggestionTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            showSuggestions = false
            selectedSuggestion = nil
            return
        }
        let httpsFirst = SettingsStore.shared.httpsFirst
        let engine = SettingsStore.shared.searchEngine
        let includeRemote = SettingsStore.shared.searchSuggestionsEnabled
        suggestionTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let items = await SuggestionService.shared.suggestions(
                for: trimmed,
                engine: engine,
                httpsFirst: httpsFirst,
                includeRemote: includeRemote
            )
            guard !Task.isCancelled, let self else { return }
            guard self.isAddressFocused,
                  self.urlText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            self.suggestions = items
            self.showSuggestions = !items.isEmpty
            self.selectedSuggestion = nil
        }
    }

    private func scheduleHideAfterBlur() {
        hideSuggestionsTask?.cancel()
        guard showSuggestions else { return }
        hideSuggestionsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 170_000_000)
            guard !Task.isCancelled, let self else { return }
            self.showSuggestions = false
            self.selectedSuggestion = nil
        }
    }

    // MARK: Navigation state

    private func navigationStateDidChange(_ state: NavigationState) {
        guard state != latestNavState else { return }
        latestNavState = state
        if isLoading != state.isLoading {
            isLoading = state.isLoading
        }
        let newProgress = state.isLoading ? max(0.04, min(1, state.progress)) : 0
        // WebKit emits estimatedProgress very frequently; only publish
        // visible changes so tab chrome is not re-rendered for every 0.1%.
        let progressChanged = abs(newProgress - progress) >= 0.01
            || (newProgress == 0 && progress != 0)
            || (newProgress > 0 && progress == 0)
        if progressChanged {
            progress = newProgress
        }

        if overlay == nil, hasCommittedPage {
            if !state.isLoading, let url = state.url, url.absoluteString != "about:blank" {
                if currentURL != url {
                    currentURL = url
                    if !isUserEditingAddress {
                        setAddressText(URLClassifier.displayString(for: url))
                    }
                }
            }
            if let rawTitle = state.title?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty {
                if title != rawTitle { title = rawTitle }
            }
        }
        refreshNavigationAvailability()
    }

    private func refreshNavigationAvailability() {
        let newBack: Bool
        let newForward: Bool
        if overlay != nil {
            newBack = overlayReturnsToPage && hasCommittedPage
            newForward = false
        } else {
            newBack = webView?.canGoBack ?? latestNavState.canGoBack
            newForward = webView?.canGoForward ?? latestNavState.canGoForward
        }
        if canGoBack != newBack { canGoBack = newBack }
        if canGoForward != newForward { canGoForward = newForward }
    }

    private func displayHost(for url: URL) -> String {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let scheme = url.scheme?.lowercased() ?? ""

        if isMainFrame {
            if navigationAction.shouldPerformDownload {
                decisionHandler(.cancel)
                showUnsupportedOverlay(scheme: "download", input: url.absoluteString)
                return
            }
            guard scheme == "http" || scheme == "https" else {
                decisionHandler(.cancel)
                if scheme == "about" { return }
                showUnsupportedOverlay(scheme: scheme.isEmpty ? "unknown" : scheme, input: url.absoluteString)
                return
            }
            if SecurityManager.shared.isMalicious(host: url.host ?? "") {
                decisionHandler(.cancel)
                showMaliciousOverlay(url: url, isTyped: false)
                return
            }
            if navigationAction.targetFrame == nil {
                decisionHandler(.cancel)
                DispatchQueue.main.async { [weak self] in
                    self?.startLoad(url: url)
                }
                return
            }
            prepareForMainFrameNavigation(to: url)
            decisionHandler(.allow)
        } else {
            if scheme == "http" || scheme == "https",
               SecurityManager.shared.isMalicious(host: url.host ?? "") {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }

    private func prepareForMainFrameNavigation(to url: URL) {
        overlay = nil
        overlayReturnsToPage = false
        failedURL = nil
        pendingURL = url
        if !isUserEditingAddress {
            setAddressText(URLClassifier.displayString(for: url))
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // A new main-frame document replaces every frame's media observer.
        clearPlayingMedia(notify: true)
        isLoading = true
        if progress < 0.06 { progress = 0.06 }
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        if let url = webView.url, url.absoluteString != "about:blank" {
            pendingURL = url
            if !isUserEditingAddress {
                setAddressText(URLClassifier.displayString(for: url))
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        finishWakeRestore()
        hasCommittedPage = true
        if let url = webView.url, url.absoluteString != "about:blank" {
            currentURL = url
            pendingURL = nil
            if !isUserEditingAddress {
                setAddressText(URLClassifier.displayString(for: url))
            }
            if title == "New Tab" || title.isEmpty {
                title = displayHost(for: url)
            }
            SuggestionService.shared.record(urlString: url.absoluteString)
        }
        overlay = nil
        overlayReturnsToPage = false
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishWakeRestore()
        hasCommittedPage = true
        isLoading = false
        progress = 0
        crashRecoveryAttempts = 0
        if let url = webView.url, url.absoluteString != "about:blank" {
            currentURL = url
            if !isUserEditingAddress {
                setAddressText(URLClassifier.displayString(for: url))
            }
            let pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = pageTitle.isEmpty ? displayHost(for: url) : pageTitle
            SuggestionService.shared.record(urlString: url.absoluteString)
        }
        overlay = nil
        overlayReturnsToPage = false
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if SecurityManager.isIgnorableNavigationError(nsError) { return }
        handleFailure(nsError)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if SecurityManager.isIgnorableNavigationError(nsError) { return }
        handleFailure(nsError)
    }

    private func handleFailure(_ error: NSError) {
        let priorPageAvailable = hasCommittedPage && webView?.url != nil
        let attempted = pendingURL ?? webView?.url ?? failedURL
        failedURL = attempted ?? failedURL
        overlayReturnsToPage = priorPageAvailable
        isLoading = false
        progress = 0
        pendingURL = nil

        let urlString = attempted?.absoluteString ?? ""
        let host = attempted?.host ?? ""
        if attempted != nil, !isUserEditingAddress {
            setAddressText(URLClassifier.displayString(for: attempted!))
        }

        if SecurityManager.isCertificateError(error) {
            if SettingsStore.shared.detailedTLSWarnings {
                overlay = .tlsFailure(url: urlString, host: host, detail: error.localizedDescription)
            } else {
                overlay = .loadFailure(
                    url: urlString,
                    title: "This page couldn’t be opened",
                    message: "A secure connection to this site couldn’t be established. Check the address and try again.",
                    detail: ""
                )
            }
        } else {
            let friendly = SecurityManager.friendlyFailure(for: error)
            overlay = .loadFailure(
                url: urlString,
                title: friendly.title,
                message: friendly.message,
                detail: "\(error.localizedDescription) (\(error.domain) \(error.code))"
            )
        }
        refreshNavigationAvailability()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if crashRecoveryAttempts < 1, hasCommittedPage, overlay == nil {
            crashRecoveryAttempts += 1
            MemoryManager.shared.recordProcessTermination()
            isLoading = true
            progress = 0.08
            webView.reload()
            return
        }
        let url = currentURL?.absoluteString ?? webView.url?.absoluteString ?? ""
        failedURL = currentURL ?? webView.url
        overlayReturnsToPage = false
        overlay = .crashed(url: url)
        isLoading = false
        progress = 0
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Never bypass certificate validation. System handling covers server
        // trust and standard HTTP authentication challenges.
        completionHandler(.performDefaultHandling, nil)
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", !SecurityManager.shared.isMalicious(host: url.host ?? "") {
            DispatchQueue.main.async { [weak self] in self?.startLoad(url: url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = "This page asks"
        alert.informativeText = prompt
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        let response = alert.runModal()
        completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
    }
}

// MARK: - Media activity bridge

/// Weak script-message bridge for the tiny media observer script. Keeping the
/// proxy weak avoids the retain cycle WKUserContentController would otherwise
/// create between a tab and its own web view configuration.
private final class MediaActivityHandler: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        var playing = false
        var frame = "main"
        if let body = message.body as? [String: Any] {
            if let value = body["playing"] as? Bool {
                playing = value
            } else if let number = body["playing"] as? NSNumber {
                playing = number.boolValue
            }
            if let id = body["frame"] as? String, !id.isEmpty {
                frame = id
            }
        } else if let value = message.body as? Bool {
            playing = value
        } else if let number = message.body as? NSNumber {
            playing = number.boolValue
        }
        DispatchQueue.main.async { [weak self] in
            self?.tab?.mediaActivityDidChange(playing, frame: frame)
        }
    }
}
