import SwiftUI
import AppKit
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Sections

enum SettingsSection: String, CaseIterable, Identifiable {
    case appearance
    case layout
    case search
    case memory
    case adBlocking
    case dnsSecurity
    case privacy
    case profile
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .layout: return "Layout"
        case .search: return "Search"
        case .memory: return "Memory"
        case .adBlocking: return "Ad blocking"
        case .dnsSecurity: return "DNS & security"
        case .privacy: return "Privacy"
        case .profile: return "Profile icon"
        case .about: return "About"
        }
    }

    var subtitle: String {
        switch self {
        case .appearance: return "Theme, chrome behavior and motion"
        case .layout: return "Default, compact and vertical tab layouts"
        case .search: return "Address bar search engine and live suggestions"
        case .memory: return "Footprint, caches and automatic cleanup"
        case .adBlocking: return "WebKit content rules compiled on this Mac"
        case .dnsSecurity: return "Encrypted DNS diagnostics and connection safety"
        case .privacy: return "Private tabs, cookies, storage and clearing"
        case .profile: return "Choose a preset or use your own picture"
        case .about: return "Version, credits and open-source information"
        }
    }

    var symbol: String {
        switch self {
        case .appearance: return "paintbrush.fill"
        case .layout: return "rectangle.3.group"
        case .search: return "magnifyingglass"
        case .memory: return "memorychip"
        case .adBlocking: return "shield.lefthalf.filled"
        case .dnsSecurity: return "network.badge.shield.half.filled"
        case .privacy: return "hand.raised.fill"
        case .profile: return "person.crop.circle.fill"
        case .about: return "info.circle.fill"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var section: SettingsSection
    init(section: SettingsSection = .appearance) { self.section = section }
}

// MARK: - Window controller

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?
    private let navigation = SettingsNavigation()
    private let dropdown = DropdownCoordinator()

    func open(section: SettingsSection) {
        navigation.section = section
        dropdown.close()

        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let root = SettingsView(navigation: navigation)
            .environmentObject(dropdown)
        let hosting = NSHostingController(rootView: root)
        let palette = ThemeManager.shared.palette

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Settings"
        win.titlebarAppearsTransparent = false
        win.backgroundColor = palette.nsSettingsBackground
        win.isReleasedWhenClosed = false
        win.tabbingMode = .disallowed
        win.minSize = NSSize(width: 740, height: 520)
        win.contentViewController = hosting
        win.delegate = self
        win.setContentSize(NSSize(width: 820, height: 600))
        win.minSize = NSSize(width: 740, height: 520)
        win.center()
        win.setFrameAutosaveName("MinimalBrowserSettingsMockPro")
        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func close() {
        dropdown.close()
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        dropdown.close()
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        // Release the hosting controller and its SwiftUI view tree. The Memory
        // pane's refresh task is tied to the view lifetime, so closing Settings
        // stops all live process sampling instead of retaining a hidden window.
        closing.contentViewController = nil
        window = nil
    }
}

// MARK: - Root settings view

struct SettingsView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var theme = ThemeManager.shared
    @EnvironmentObject private var dropdown: DropdownCoordinator

    var body: some View {
        let palette = theme.palette
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                sidebar(palette: palette)
                Rectangle()
                    .fill(palette.cardBorder)
                    .frame(width: 1)
                content(palette: palette)
            }

            if dropdown.menu != nil {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { dropdown.close() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.settingsBackground)
        .overlayPreferenceValue(DropdownAnchorKey.self) { anchors in
            GeometryReader { proxy in
                if let menu = dropdown.menu,
                   let anchor = anchors[menu.id] {
                    let rect = proxy[anchor]
                    DropdownMenuPanel(menu: menu, width: max(rect.width, 210), palette: palette)
                        .offset(x: rect.minX, y: rect.maxY + 6)
                        .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
        }
        .animation(Motion.quick, value: dropdown.menu?.id)
        .onChange(of: navigation.section) { _, _ in dropdown.close() }
        .preferredColorScheme(theme.isDark ? .dark : .light)
    }

    // MARK: Sidebar

    private func sidebar(palette: Palette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .padding(.leading, 16)
                .padding(.top, 18)
                .padding(.bottom, 14)

            VStack(spacing: 4) {
                ForEach(SettingsSection.allCases) { section in
                    SidebarRow(
                        section: section,
                        isSelected: navigation.section == section,
                        palette: palette,
                        action: { navigation.section = section }
                    )
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 12)

            HStack(spacing: 7) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.accent)
                Text("Local settings · on-device")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .frame(width: 192)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(palette.sidebarBackground)
    }

    // MARK: Content

    @ViewBuilder
    private func content(palette: Palette) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(navigation.section.title)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(navigation.section.subtitle)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(palette.textSecondary)
                }

                switch navigation.section {
                case .appearance:
                    AppearancePane(palette: palette)
                case .layout:
                    LayoutPane(palette: palette)
                case .search:
                    SearchPane(palette: palette)
                case .memory:
                    MemoryPane(palette: palette)
                case .adBlocking:
                    AdBlockingPane(palette: palette)
                case .dnsSecurity:
                    DNSSecurityPane(palette: palette)
                case .privacy:
                    PrivacyPane(palette: palette)
                case .profile:
                    ProfileIconPane(palette: palette)
                case .about:
                    AboutPane(palette: palette)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.settingsBackground)
    }
}

// MARK: - Sidebar row

private struct SidebarRow: View {
    let section: SettingsSection
    let isSelected: Bool
    let palette: Palette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isSelected ? palette.accent : palette.textSecondary)
                    .frame(width: 18)
                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? palette.cardBackground : (hovering ? palette.controlBackground.opacity(0.55) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isSelected ? palette.cardBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

// MARK: - Appearance

private struct AppearancePane: View {
    @ObservedObject private var theme = ThemeManager.shared
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 11) {
                    Text("Theme")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    HStack(spacing: 10) {
                        ForEach(ThemeMode.allCases) { mode in
                            ThemeChoiceCard(
                                mode: mode,
                                isSelected: theme.mode == mode,
                                currentPalette: palette,
                                action: { theme.setMode(mode) }
                            )
                        }
                    }
                }
                .padding(14)
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Smooth theme transitions",
                    subtitle: "Cross-fade chrome and settings when the theme changes.",
                    isOn: theme.smoothTransitions,
                    palette: palette,
                    showsDivider: false
                ) { theme.setSmoothTransitions($0) }
            }

            SettingsNote(
                text: "Mock Pro uses a dark two-row chrome by default. Light and System follow the same layout using a quiet daylight palette.",
                symbol: "circle.lefthalf.filled",
                palette: palette
            )
        }
    }
}

private struct ThemeChoiceCard: View {
    let mode: ThemeMode
    let isSelected: Bool
    let currentPalette: Palette
    let action: () -> Void
    @State private var hovering = false

    private var dark: Bool { mode == .dark || mode == .system }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(previewBackground)
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(previewChrome)
                            .frame(height: 12)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(previewField)
                            .frame(height: 9)
                            .padding(.horizontal, 12)
                        Spacer(minLength: 0)
                    }
                    .padding(7)
                }
                .frame(height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(dark ? 0.09 : 0.0), lineWidth: 1)
                )

                HStack(spacing: 7) {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isSelected ? currentPalette.accent : currentPalette.textSecondary)
                    Text(mode.label)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(currentPalette.textPrimary)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(currentPalette.accent)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 9)
                .padding(.bottom, 2)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(hovering ? currentPalette.controlBackgroundHover : currentPalette.controlBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isSelected ? currentPalette.accent.opacity(0.85) : currentPalette.cardBorder,
                                  lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: isSelected)
    }

    private var previewBackground: Color {
        switch mode {
        case .light: return Color(hex: "F3F4F6")
        case .dark: return Color(hex: "1A1A1A")
        case .system: return Color(hex: "1A1A1A")
        }
    }

    private var previewChrome: Color {
        switch mode {
        case .light: return Color(hex: "E7E9EE")
        case .dark: return Color(hex: "1E1E1A")
        case .system: return Color(hex: "1E1E1A")
        }
    }

    private var previewField: Color {
        switch mode {
        case .light: return Color(hex: "FFFFFF")
        case .dark: return Color(hex: "1E1E1A")
        case .system: return Color(hex: "1E1E1A")
        }
    }
}

// MARK: - Layout

private struct LayoutPane: View {
    @ObservedObject private var settings = SettingsStore.shared
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 11) {
                    Text("Browser layout")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    HStack(spacing: 10) {
                        ForEach(BrowserLayout.allCases) { layout in
                            LayoutChoiceCard(
                                layout: layout,
                                isSelected: settings.browserLayout == layout,
                                palette: palette,
                                action: { settings.browserLayout = layout }
                            )
                        }
                    }
                }
                .padding(14)
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Frameless mode",
                    subtitle: "Only used by the Vertical tabs layout. Hides the vertical tab bar so the webpage fills the width; the URL bar stays visible. Move the pointer to the left or top edge (or press ⌘L / ⌘T) to reveal the tab bar.",
                    isOn: settings.framelessMode,
                    palette: palette,
                    isEnabled: settings.browserLayout == .vertical,
                    showsDivider: true
                ) { settings.framelessMode = $0 }

                SettingsToggleRow(
                    title: "Collapse vertical sidebar",
                    subtitle: "Collapsed shows a minimal icon-only tab rail and gives the extra width to the webpage. Ignored while Frameless mode is revealing the chrome.",
                    isOn: settings.verticalSidebarCollapsed,
                    palette: palette,
                    isEnabled: settings.browserLayout == .vertical && !settings.framelessMode,
                    showsDivider: false
                ) { settings.verticalSidebarCollapsed = $0 }
            }

            SettingsNote(
                text: "Layout changes apply immediately and never reload or destroy open tabs. Press ⌘F for website full-screen; while full-screen, ⌘T opens a floating URL bar that overlays the page without resizing it.",
                symbol: "rectangle.3.group",
                tint: palette.accent,
                palette: palette
            )
        }
    }
}

private struct LayoutChoiceCard: View {
    let layout: BrowserLayout
    let isSelected: Bool
    let palette: Palette
    let action: () -> Void
    @State private var hovering = false

    private var previewBackground: Color {
        palette.isDark ? Color(hex: "141412") : Color(hex: "EEF0F4")
    }
    private var previewChrome: Color {
        palette.isDark ? Color(hex: "2B2B27") : Color(hex: "DDE1E8")
    }
    private var previewField: Color {
        palette.isDark ? Color(hex: "3A3A35") : Color(hex: "FFFFFF")
    }
    private var previewContent: Color {
        palette.isDark ? Color(hex: "1E1E1A") : Color(hex: "F7F8FA")
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                preview
                    .frame(height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.white.opacity(palette.isDark ? 0.07 : 0.0), lineWidth: 1)
                    )

                HStack(spacing: 7) {
                    Image(systemName: layout.symbol)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isSelected ? palette.accent : palette.textSecondary)
                    Text(layout.label)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.accent)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 8)
                .padding(.bottom, 3)

                Text(layout.detail)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 2)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(hovering ? palette.controlBackgroundHover : palette.controlBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isSelected ? palette.accent.opacity(0.85) : palette.cardBorder,
                                  lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: isSelected)
    }

    @ViewBuilder
    private var preview: some View {
        switch layout {
        case .standard:
            VStack(spacing: 2) {
                HStack(spacing: 3) {
                    Spacer().frame(width: 22)
                    ForEach(0..<3, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(index == 0 ? palette.accent.opacity(0.75) : previewChrome)
                            .frame(width: 20, height: 7)
                    }
                    Spacer(minLength: 0)
                    Circle().fill(previewChrome).frame(width: 5, height: 5)
                }
                .padding(.horizontal, 6)
                .frame(height: 13)
                .background(previewChrome.opacity(0.55))
                HStack(spacing: 3) {
                    Circle().fill(previewChrome).frame(width: 5, height: 5)
                    Circle().fill(previewChrome).frame(width: 5, height: 5)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(previewField)
                        .frame(height: 9)
                }
                .padding(.horizontal, 6)
                .frame(height: 14)
                previewContent
            }
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(previewBackground)
        case .compact:
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    Spacer().frame(width: 20)
                    ForEach(0..<2, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(index == 0 ? palette.accent.opacity(0.75) : previewChrome)
                            .frame(width: 16, height: 7)
                    }
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(previewField)
                        .frame(height: 8)
                }
                .padding(.horizontal, 5)
                .frame(height: 15)
                .background(previewChrome.opacity(0.6))
                previewContent
            }
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(previewBackground)
        case .vertical:
            HStack(spacing: 2) {
                VStack(spacing: 3) {
                    Spacer().frame(height: 8)
                    ForEach(0..<3, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(index == 0 ? palette.accent.opacity(0.75) : previewChrome)
                            .frame(height: 8)
                            .padding(.horizontal, index == 0 ? 3 : 5)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: 28)
                .background(previewChrome.opacity(0.65))
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(previewField)
                        .frame(height: 8)
                        .padding(.horizontal, 4)
                        .padding(.top, 4)
                    previewContent
                        .padding(.horizontal, 4)
                        .padding(.bottom, 4)
                }
            }
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(previewBackground)
        }
    }
}

// MARK: - Memory

private struct MemoryPane: View {
    @ObservedObject private var memory = MemoryManager.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var browser = BrowserController.shared
    let palette: Palette

    private var busy: Bool { memory.isCleaning || privacy.isClearing }

    private var tabSleepStatus: String {
        let inactive = browser.inactiveTabCount
        let sleeping = browser.sleepingTabCount
        if inactive == 0 { return "No inactive tabs" }
        if !settings.tabSleepEnabled { return "\(inactive) inactive tab(s) · sleeping off" }
        return "\(inactive) inactive · \(sleeping) sleeping"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                StatTile(
                    title: "Browser footprint",
                    value: MemoryManager.formatMemory(memory.snapshot.totalBrowserBytes),
                    detail: memory.snapshot.webKitMeasured ? "App + attributed WebKit processes" : "No WebKit page active yet",
                    symbol: "gauge.with.dots.needle.33percent",
                    palette: palette
                )
                StatTile(
                    title: "App process",
                    value: MemoryManager.formatMemory(memory.snapshot.appBytes),
                    detail: "Footprint of \(ProcessInfo.processInfo.processName)",
                    symbol: "app.dashed",
                    palette: palette
                )
                StatTile(
                    title: "Web content",
                    value: memory.snapshot.webKitMeasured ? MemoryManager.formatMemory(memory.snapshot.webContentBytes) : "—",
                    detail: memory.snapshot.webKitMeasured
                        ? "\(memory.snapshot.webContentProcessCount) renderer process\(memory.snapshot.webContentProcessCount == 1 ? "" : "es")"
                        : "No renderer process measured yet",
                    symbol: "globe",
                    palette: palette
                )
                StatTile(
                    title: "GPU process",
                    value: memory.snapshot.webKitMeasured ? MemoryManager.formatMemory(memory.snapshot.gpuBytes) : "—",
                    detail: "Shared WebKit compositor and media",
                    symbol: "cpu",
                    palette: palette
                )
                StatTile(
                    title: "Networking",
                    value: memory.snapshot.webKitMeasured ? MemoryManager.formatMemory(memory.snapshot.networkingBytes) : "—",
                    detail: "Shared WebKit network process",
                    symbol: "network",
                    palette: palette
                )
                StatTile(
                    title: "Tabs",
                    value: "\(browser.tabs.count) open",
                    detail: "\(browser.activeTabCount) live · \(browser.sleepingTabCount) suspended",
                    symbol: "square.on.square",
                    palette: palette
                )
            }

            SettingsCard(palette: palette) {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.accent)
                    Text("Tasks")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    Spacer(minLength: 8)
                    Text(memory.lastMemoryRefresh.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" } ?? "Measuring…")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Rectangle()
                    .fill(palette.rowSeparator)
                    .frame(height: 1)
                    .padding(.leading, 14)

                if memory.tabSnapshots.isEmpty {
                    Text("No tabs to measure.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(memory.tabSnapshots.enumerated()), id: \.element.id) { index, task in
                        TabTaskRow(task: task, palette: palette) {
                            Task {
                                browser.suspendTab(task.id)
                                await memory.refreshAll(tabs: browser.tabs, activeTabID: browser.activeTabID)
                            }
                        }
                        if index < memory.tabSnapshots.count - 1 {
                            Rectangle()
                                .fill(palette.rowSeparator)
                                .frame(height: 1)
                                .padding(.leading, 14)
                        }
                    }
                }
            }

            SettingsCard(palette: palette) {
                SettingsRow(title: "Cache on disk", subtitle: "WebKit caches, safe to clear at any time", palette: palette, showsDivider: true) {
                    Text(MemoryManager.formatBytes(memory.storage.cacheBytes))
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                }
                SettingsRow(title: "Website data", subtitle: "\(memory.storage.siteCount) sites · \(memory.storage.cookieCount) cookies", palette: palette, showsDivider: false) {
                    Text(MemoryManager.formatBytes(memory.storage.websiteDataBytes))
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                }
            }

            HStack(spacing: 8) {
                SettingsActionButton(title: "Refresh", symbol: "arrow.clockwise", palette: palette, isEnabled: !busy) {
                    Task { await memory.refreshAll(tabs: browser.tabs, activeTabID: browser.activeTabID) }
                }
                SettingsActionButton(title: "Clear caches", symbol: "trash", palette: palette, isEnabled: !busy) {
                    Task {
                        await PrivacyManager.shared.clear(.cache)
                        await memory.refreshAll(tabs: browser.tabs, activeTabID: browser.activeTabID)
                    }
                }
                SettingsActionButton(title: "Sleep inactive now", symbol: "moon.zzz", palette: palette, isEnabled: browser.inactiveTabCount > 0) {
                    browser.sleepInactiveTabsNow()
                    Task { await memory.refreshAll(tabs: browser.tabs, activeTabID: browser.activeTabID) }
                }
                SettingsActionButton(title: "Close inactive tabs", symbol: "xmark.circle", kind: .secondary, palette: palette, isEnabled: browser.inactiveTabCount > 0) {
                    browser.closeInactiveTabs()
                    Task { await memory.refreshAll(tabs: browser.tabs, activeTabID: browser.activeTabID) }
                }
                Spacer(minLength: 0)
                if busy || browser.isOptimizingMemory {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            SettingsCard(palette: palette) {
                SettingsRow(
                    title: "Optimize memory",
                    subtitle: "Suspends eligible inactive tabs, releases idle WebKit views and clears in-memory caches. The active tab stays fully operational.",
                    palette: palette,
                    showsDivider: browser.lastOptimizationSummary != nil
                ) {
                    SettingsActionButton(
                        title: browser.isOptimizingMemory ? "Optimizing…" : "Optimize memory",
                        symbol: "memorychip",
                        kind: .primary,
                        palette: palette,
                        isEnabled: !browser.isOptimizingMemory && !busy
                    ) {
                        Task {
                            await browser.optimizeMemory()
                            await memory.refreshAll(tabs: browser.tabs, activeTabID: browser.activeTabID)
                        }
                    }
                }
                if let summary = browser.lastOptimizationSummary {
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.success)
                        Text(summary)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Sleep inactive tabs",
                    subtitle: "Suspends a background tab after the selected delay, preserving its URL, title, back/forward history, scroll position and form state through WebKit session state. Audio, loading pages and overlays are never suspended.",
                    isOn: settings.tabSleepEnabled,
                    palette: palette,
                    showsDivider: true
                ) { settings.tabSleepEnabled = $0 }

                SettingsRow(
                    title: "Sleep after",
                    subtitle: tabSleepStatus,
                    palette: palette,
                    showsDivider: false
                ) {
                    SettingsSelect(
                        id: "memory.tabSleepDelay",
                        options: TabSleepDelay.allCases.map { SettingsSelectOption(title: $0.label, subtitle: nil) },
                        selectedIndex: TabSleepDelay.allCases.firstIndex(of: settings.tabSleepDelay) ?? 1,
                        palette: palette,
                        isEnabled: settings.tabSleepEnabled
                    ) { index in
                        settings.tabSleepDelay = TabSleepDelay.allCases[index]
                    }
                }
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Automatic cache cleanup",
                    subtitle: "Periodically clears browser caches while the app is running. Cookies and website storage are never touched automatically.",
                    isOn: settings.autoCleanup,
                    palette: palette,
                    showsDivider: true
                ) { settings.autoCleanup = $0 }

                SettingsRow(
                    title: "Cleanup interval",
                    subtitle: memory.nextCleanup.map { "Next cleanup \(MemoryManager.relativeTime(until: $0))" } ?? "Automatic cleanup is off",
                    palette: palette,
                    showsDivider: false
                ) {
                    SettingsSelect(
                        id: "memory.interval",
                        options: CleanupInterval.allCases.map { SettingsSelectOption(title: $0.label, subtitle: nil) },
                        selectedIndex: CleanupInterval.allCases.firstIndex(of: settings.cleanupInterval) ?? 1,
                        palette: palette,
                        isEnabled: settings.autoCleanup
                    ) { index in
                        settings.cleanupInterval = CleanupInterval.allCases[index]
                    }
                }
            }

            SettingsCard(palette: palette) {
                SettingsRow(title: "Memory pressure", subtitle: "System pressure sleeps inactive tabs and frees only in-memory caches.", palette: palette, showsDivider: true) {
                    SettingsPill(text: memory.pressureLevel.rawValue,
                                 tint: memory.pressureLevel == .normal ? palette.success : palette.warning,
                                 palette: palette)
                }
                SettingsRow(title: "Recovered page processes", subtitle: "Crashed WebKit pages reload automatically once.", palette: palette, showsDivider: false) {
                    Text("\(memory.processTerminationsRecovered) · \(memory.pressureEventsHandled) pressure events")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(palette.textSecondary)
                }
            }

            SettingsNote(
                text: "Footprints are real phys_footprint values from this app and WebKit helper processes attributed to it by the OS responsibility API. Per-tab rows use WebKit's runtime WebContent process identifier when available (guarded); a suspended or blank tab has no renderer, shown as —. GPU, Networking and shared helpers cannot be attributed to individual tabs. Usage is measured only while this pane is open.",
                symbol: "info.circle",
                palette: palette
            )
        }
        .task {
            await memory.refreshAll(tabs: browser.tabs, activeTabID: browser.activeTabID)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { break }
                await memory.refreshMemorySnapshot(tabs: browser.tabs, activeTabID: browser.activeTabID)
            }
        }
    }
}

private struct TabTaskRow: View {
    let task: TabMemorySnapshot
    let palette: Palette
    let onSuspend: () -> Void

    private var statusTint: Color {
        switch task.status {
        case .active: return palette.accent
        case .loading: return palette.warning
        case .playingMedia: return palette.accent
        case .suspended: return palette.textTertiary
        case .background, .blank: return palette.textSecondary
        }
    }

    private var subtitle: String {
        var pieces: [String] = []
        if task.host.isEmpty { pieces.append("No page loaded") } else { pieces.append(task.host) }
        if let pid = task.processIdentifier { pieces.append("PID \(pid)") }
        if task.isPrivate { pieces.append("Private") }
        return pieces.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(task.footprintBytes.map { MemoryManager.formatBytes($0) } ?? "—")
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textPrimary)
                    .monospacedDigit()
                SettingsPill(text: task.status.rawValue, tint: statusTint, palette: palette)
            }
            SettingsActionButton(
                title: task.status == .suspended ? "Suspended" : "Suspend",
                symbol: "moon.zzz",
                palette: palette,
                isEnabled: task.canSuspend,
                action: onSuspend
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let detail: String
    let symbol: String
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.accent)
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(palette.textTertiary)
                Spacer(minLength: 0)
            }
            Text(value)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(detail)
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }
}

// MARK: - Ad blocking

private struct AdBlockingPane: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var blocker = ContentBlocker.shared
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Ad blocking",
                    subtitle: "Compiles real WKContentRuleList rules and attaches them to every page before it loads. Changes reload open pages.",
                    isOn: settings.adBlockingEnabled,
                    palette: palette,
                    showsDivider: false
                ) { settings.adBlockingEnabled = $0 }
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Block advertising domains",
                    subtitle: "Common ad networks and banner hosts.",
                    isOn: settings.blockAds,
                    palette: palette,
                    isEnabled: settings.adBlockingEnabled,
                    showsDivider: true
                ) { settings.blockAds = $0 }
                SettingsToggleRow(
                    title: "Block tracking resources",
                    subtitle: "Analytics, measurement pixels and telemetry endpoints.",
                    isOn: settings.blockTracking,
                    palette: palette,
                    isEnabled: settings.adBlockingEnabled,
                    showsDivider: true
                ) { settings.blockTracking = $0 }
                SettingsToggleRow(
                    title: "Block tracking scripts",
                    subtitle: "Tag managers and third-party analytics scripts.",
                    isOn: settings.blockTrackingScripts,
                    palette: palette,
                    isEnabled: settings.adBlockingEnabled,
                    showsDivider: false
                ) { settings.blockTrackingScripts = $0 }
            }

            SettingsCard(palette: palette) {
                SettingsRow(title: "Rule list", subtitle: blocker.lastError ?? blocker.statusMessage, palette: palette, showsDivider: true) {
                    SettingsPill(
                        text: blocker.isUpdating ? "Updating" : (blocker.isActive ? "Active" : "Inactive"),
                        tint: blocker.lastError != nil ? palette.danger : (blocker.isActive ? palette.success : palette.textSecondary),
                        palette: palette
                    )
                }
                HStack(spacing: 18) {
                    RuleCount(label: "Ads", count: blocker.counts.ads, palette: palette)
                    RuleCount(label: "Tracking", count: blocker.counts.tracking, palette: palette)
                    RuleCount(label: "Scripts", count: blocker.counts.trackingScripts, palette: palette)
                    RuleCount(label: "Threats", count: blocker.counts.threats, palette: palette)
                    Spacer(minLength: 0)
                    SettingsActionButton(
                        title: blocker.isUpdating ? "Compiling…" : "Update rules",
                        symbol: "arrow.triangle.2.circlepath",
                        palette: palette,
                        isEnabled: !blocker.isUpdating
                    ) { blocker.updateRules() }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            SettingsNote(
                text: "Ad blocking never injects scripts or cosmetic filters. Threat rules stay active even when ad blocking is off. If a page relies on a blocked resource, add its domain to the matching list in Resources and press Update rules.",
                symbol: "shield.checkered",
                tint: palette.accent,
                palette: palette
            )
        }
    }
}

private struct RuleCount: View {
    let label: String
    let count: Int
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count)")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.textPrimary)
            Text(label)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(palette.textTertiary)
        }
    }
}

// MARK: - DNS & security

private struct DNSSecurityPane: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var security = SecurityManager.shared
    let palette: Palette

    @State private var host = "example.com"
    @State private var isLookingUp = false
    @State private var result: DNSLookupResult?
    @State private var lookupError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsCard(palette: palette) {
                    SettingsRow(
                        title: "DNS-over-HTTPS provider",
                        subtitle: settings.dnsProvider.detail,
                        palette: palette,
                        showsDivider: false
                    ) {
                        SettingsSelect(
                            id: "dns.provider",
                            options: DNSProvider.allCases.map { SettingsSelectOption(title: $0.label, subtitle: $0.detail) },
                            selectedIndex: DNSProvider.allCases.firstIndex(of: settings.dnsProvider) ?? 0,
                            palette: palette
                        ) { index in
                            settings.dnsProvider = DNSProvider.allCases[index]
                            result = nil
                            lookupError = nil
                        }
                    }
                }

                SettingsNote(
                    text: "macOS and WebKit do not expose a per-app resolver hook, so web pages always use the system DNS resolver. The provider selected here sends real encrypted DNS lookups for the diagnostics below.",
                    symbol: "network",
                    tint: palette.accent,
                    palette: palette
                )
            }

            SettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 8) {
                        SettingsTextField(text: $host, placeholder: "example.com", palette: palette) {
                            runLookup()
                        }
                        .frame(width: 210)
                        SettingsActionButton(
                            title: isLookingUp ? "Looking up…" : "Look up",
                            symbol: "magnifyingglass",
                            kind: .primary,
                            palette: palette,
                            isEnabled: !isLookingUp && DNSManager.normalizedHost(from: host) != nil,
                            action: runLookup
                        )
                        if isLookingUp {
                            ProgressView().controlSize(.small)
                        }
                        Spacer(minLength: 0)
                    }

                    if let result {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 8) {
                                SettingsPill(text: "\(result.provider.shortLabel) · \(result.elapsedMilliseconds) ms", tint: palette.success, palette: palette)
                                Text(result.host)
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer(minLength: 0)
                            }
                            Text(result.addresses.joined(separator: "   ·   "))
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.controlBackground.opacity(palette.isDark ? 0.65 : 0.75))
                        )
                    } else if let lookupError {
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.warning)
                            Text(lookupError)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.warningSoft)
                        )
                    }
                }
                .padding(14)
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Prefer HTTPS",
                    subtitle: "Typing a bare domain tries https:// first. Explicit http:// addresses still open.",
                    isOn: settings.httpsFirst,
                    palette: palette,
                    showsDivider: true
                ) { settings.httpsFirst = $0 }
                SettingsToggleRow(
                    title: "Block mixed content",
                    subtitle: "Upgrades insecure subresources on HTTPS pages and blocks them if they can’t be upgraded.",
                    isOn: settings.blockMixedContent,
                    palette: palette,
                    showsDivider: true
                ) { settings.blockMixedContent = $0 }
                SettingsToggleRow(
                    title: "Detailed TLS warnings",
                    subtitle: "Shows the host and system error when a certificate can’t be trusted. Certificate errors are never bypassed.",
                    isOn: settings.detailedTLSWarnings,
                    palette: palette,
                    showsDivider: false
                ) { settings.detailedTLSWarnings = $0 }
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Block malicious and phishing sites",
                    subtitle: "Uses the bundled threat list plus an optional OpenPhish feed cached on this Mac for 30 days. Applies to main pages and subresources.",
                    isOn: settings.maliciousBlockingEnabled,
                    palette: palette,
                    showsDivider: true
                ) { settings.maliciousBlockingEnabled = $0 }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(security.domainCount) domains in filter")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Text(security.statusMessage.isEmpty ? "Bundled list ready" : security.statusMessage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(security.lastUpdateFailed ? palette.warning : palette.textSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    SettingsActionButton(
                        title: security.isUpdating ? "Updating…" : "Update threat feed",
                        symbol: "arrow.down.circle",
                        palette: palette,
                        isEnabled: !security.isUpdating
                    ) {
                        Task { await security.updateThreatFeed() }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }

    private func runLookup() {
        let provider = settings.dnsProvider
        let query = host
        isLookingUp = true
        result = nil
        lookupError = nil
        Task {
            do {
                let value = try await DNSManager.shared.lookup(host: query, provider: provider)
                guard !Task.isCancelled else { return }
                result = value
                isLookingUp = false
            } catch {
                guard !Task.isCancelled else { return }
                lookupError = error.localizedDescription
                isLookingUp = false
            }
        }
    }
}

// MARK: - Privacy

private struct PrivacyPane: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var privacy = PrivacyManager.shared
    @ObservedObject private var memory = MemoryManager.shared
    let palette: Palette

    private var busy: Bool { privacy.isClearing }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Private browsing by default",
                    subtitle: "Switches the window to fresh tabs backed by a non-persistent WebKit data store. Cookies and history disappear when those tabs close.",
                    isOn: settings.privateBrowsing,
                    palette: palette,
                    showsDivider: true
                ) { settings.privateBrowsing = $0 }
                SettingsToggleRow(
                    title: "Clear browsing data when quitting",
                    subtitle: "Removes cookies, caches and website storage for this app when North quits.",
                    isOn: settings.clearDataOnQuit,
                    palette: palette,
                    showsDivider: false
                ) { settings.clearDataOnQuit = $0 }
            }

            SettingsCard(palette: palette) {
                SettingsRow(
                    title: "Stored data",
                    subtitle: "\(memory.storage.cookieCount) cookies · \(memory.storage.siteCount) sites · \(MemoryManager.formatBytes(memory.storage.cacheBytes)) cache",
                    palette: palette,
                    showsDivider: true
                ) {
                    if busy { ProgressView().controlSize(.small) }
                    else {
                        SettingsActionButton(title: "Clear caches", symbol: "trash", palette: palette) {
                            runClear(.cache)
                        }
                    }
                }
                HStack(spacing: 8) {
                    SettingsActionButton(title: "Clear cookies", symbol: "circle.slash", palette: palette, isEnabled: !busy) {
                        runClear(.cookies)
                    }
                    SettingsActionButton(title: "Clear website storage", symbol: "externaldrive", palette: palette, isEnabled: !busy) {
                        runClear(.websiteStorage)
                    }
                    Spacer(minLength: 0)
                    SettingsActionButton(title: "Clear everything", symbol: "trash.fill", kind: .danger, palette: palette, isEnabled: !busy) {
                        runClear(.everything)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            if let date = privacy.lastClearedDate {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.success)
                    Text("Last cleared \(date.formatted(date: .omitted, time: .shortened)) · \(clearedLabel(privacy.lastClearedScope))")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                .padding(.horizontal, 2)
            }

            SettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 7) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.accent)
                        Text("Passwords & Apple Passwords")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                    }
                    Text("North has no password manager and cannot read or export passwords saved in Apple Passwords. If a site offers system password autofill or Sign in with Apple, that sheet is provided by macOS and WebKit itself.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsNote(
                text: "Clearing only touches this app’s own WebKit data store and URLCache. Safari, other browsers and macOS system data are never modified.",
                symbol: "hand.raised",
                tint: palette.accent,
                palette: palette
            )
        }
        .task {
            await memory.refreshAll()
        }
    }

    private func runClear(_ scope: PrivacyManager.ClearScope) {
        Task {
            await privacy.clear(scope)
            await memory.refreshAll()
        }
    }

    private func clearedLabel(_ scope: PrivacyManager.ClearScope?) -> String {
        switch scope {
        case .cache: return "caches"
        case .cookies: return "cookies"
        case .websiteStorage: return "website storage"
        case .everything: return "all browsing data"
        case nil: return ""
        }
    }
}

// MARK: - Search

private struct SearchPane: View {
    @ObservedObject private var settings = SettingsStore.shared
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Search engine")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    Text("Used when text in the address bar is a search query instead of a website address.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 6) {
                        ForEach(SearchEngine.allCases) { engine in
                            SearchEngineRow(
                                engine: engine,
                                isSelected: settings.searchEngine == engine,
                                palette: palette,
                                action: { settings.searchEngine = engine }
                            )
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsCard(palette: palette) {
                SettingsToggleRow(
                    title: "Live search suggestions",
                    subtitle: "Shows matching searches and visited addresses as you type. Suggestions are requested directly from the selected search engine with an ephemeral, memory-only session.",
                    isOn: settings.searchSuggestionsEnabled,
                    palette: palette,
                    showsDivider: false
                ) { settings.searchSuggestionsEnabled = $0 }
            }

            SettingsNote(
                text: "Websites typed with a scheme (https://…), bare domains (example.com), localhost, IP addresses and intranet hosts with a port open directly. Everything else is sent to \(settings.searchEngine.displayName).",
                symbol: "magnifyingglass",
                tint: palette.accent,
                palette: palette
            )
        }
    }
}

private struct SearchEngineRow: View {
    let engine: SearchEngine
    let isSelected: Bool
    let palette: Palette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.controlBackground)
                    Text(String(engine.displayName.prefix(1)))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? palette.accent : palette.textSecondary)
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.displayName)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(palette.textPrimary)
                    Text(engine.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? palette.accent : palette.textTertiary.opacity(0.6))
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hovering ? palette.controlBackgroundHover : palette.controlBackground.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? palette.accent.opacity(0.6) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: isSelected)
    }
}

// MARK: - Profile icon

private struct ProfileIconPane: View {
    @ObservedObject private var store = ProfileIconStore.shared
    let palette: Palette

    @State private var photoPickerItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    private var sourceDescription: String {
        if store.usesCustomImage {
            return "Custom picture" + (store.customImageName.map { " · \($0)" } ?? "")
        }
        let preset = ProfileIconPreset.all.first { $0.symbol == store.presetSymbol }
        return "Built-in preset · \(preset?.label ?? "Person")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        ProfilePreview(store: store, size: 58)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Profile icon")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            Text(sourceDescription)
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                            Text("Shown on the profile button in the toolbar. Stored locally on this Mac.")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 8) {
                        PhotosPicker(selection: $photoPickerItem, matching: .images, photoLibrary: .shared()) {
                            pickerLabel(title: "Choose from Photos", symbol: "photo.on.rectangle")
                        }
                        .buttonStyle(.plain)

                        SettingsActionButton(title: "Choose File…", symbol: "folder", palette: palette) {
                            showFileImporter = true
                        }

                        if store.usesCustomImage {
                            SettingsActionButton(title: "Remove picture", symbol: "trash", kind: .danger, palette: palette) {
                                store.removeCustomImage()
                                statusMessage = "Custom picture removed. Preset icon is back."
                                statusIsError = false
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    if let statusMessage {
                        HStack(spacing: 6) {
                            Image(systemName: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(statusIsError ? palette.danger : palette.success)
                            Text(statusMessage)
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsCard(palette: palette) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text("Built-in presets")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer(minLength: 0)
                        if !store.usesCustomImage {
                            Text("Tap to select")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textTertiary)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 8) {
                        ForEach(ProfileIconPreset.all) { preset in
                            ProfilePresetButton(
                                preset: preset,
                                isSelected: !store.usesCustomImage && store.presetSymbol == preset.symbol,
                                palette: palette,
                                action: {
                                    store.selectPreset(preset.symbol)
                                    statusMessage = "Preset icon selected · \(preset.label)"
                                    statusIsError = false
                                }
                            )
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsNote(
                text: "Pictures from Photos or Finder are cropped to a square, resized to 256×256 and saved inside North’s Application Support folder. The original photo is never modified.",
                symbol: "person.crop.circle",
                tint: palette.accent,
                palette: palette
            )
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            handleFileImport(result)
        }
        .onChange(of: photoPickerItem) { _, item in
            guard let item else { return }
            Task {
                do {
                    if let data = try await item.loadTransferable(type: Data.self),
                       let image = NSImage(data: data) {
                        let saved = store.setCustomImage(image, name: "Photos library")
                        statusMessage = saved ? "Profile picture updated from Photos." : "Picture applied for this session, but it could not be saved to disk."
                        statusIsError = !saved
                    } else {
                        statusMessage = "That Photos item could not be loaded as an image."
                        statusIsError = true
                    }
                } catch {
                    statusMessage = "Could not load the selected photo: \(error.localizedDescription)"
                    statusIsError = true
                }
                photoPickerItem = nil
            }
        }
    }

    private func pickerLabel(title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
        }
        .foregroundStyle(palette.textPrimary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.controlBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let image = NSImage(contentsOf: url) else {
                statusMessage = "That file could not be read as an image."
                statusIsError = true
                return
            }
            let saved = store.setCustomImage(image, name: url.lastPathComponent)
            statusMessage = saved ? "Profile picture updated from \(url.lastPathComponent)." : "Picture applied for this session, but it could not be saved to disk."
            statusIsError = !saved
        case .failure(let error):
            statusMessage = "Could not import the file: \(error.localizedDescription)"
            statusIsError = true
        }
    }
}

private struct ProfilePreview: View {
    @ObservedObject var store: ProfileIconStore
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient.profileAvatar)
            if store.usesCustomImage, let image = store.customImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: store.presetSymbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.95))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
    }
}

private struct ProfilePresetButton: View {
    let preset: ProfileIconPreset
    let isSelected: Bool
    let palette: Palette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(isSelected ? palette.accent : palette.controlBackground)
                    Image(systemName: preset.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isSelected ? (palette.isDark ? Color(hex: "0B1220") : Color.white) : palette.textSecondary)
                }
                .frame(width: 34, height: 34)
                .overlay(
                    Circle().strokeBorder(isSelected ? palette.accent.opacity(0.0) : palette.cardBorder, lineWidth: 1)
                )
                .scaleEffect(hovering ? 1.06 : 1.0)

                Text(preset.label)
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.textPrimary : palette.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hovering ? palette.controlBackgroundHover : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: isSelected)
        .help(preset.label)
    }
}

// MARK: - About

private struct AboutPane: View {
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(palette: palette) {
                VStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                    VStack(spacing: 3) {
                        Text(AppInfo.name)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text("Version \(AppInfo.version)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.accent)
                        Text("Built by \(AppInfo.studio) · \(AppInfo.engineCredit)")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Text("A fast, private, native macOS browser. \(AppInfo.license).")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textTertiary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 20)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
            }

            SettingsCard(palette: palette) {
                AboutInfoRow(title: "App", value: AppInfo.name, palette: palette, showsDivider: true)
                AboutInfoRow(title: "Version", value: "\(AppInfo.version) (build \(AppInfo.build))", palette: palette, showsDivider: true)
                AboutInfoRow(title: "Built by", value: AppInfo.studio, palette: palette, showsDivider: true)
                AboutInfoRow(title: "Engine", value: AppInfo.engineCredit, palette: palette, showsDivider: true)
                AboutInfoRow(title: "Copyright", value: AppInfo.copyright, palette: palette, showsDivider: true)
                AboutInfoRow(title: "License", value: AppInfo.license, palette: palette, showsDivider: false)
            }

            HStack(spacing: 8) {
                SettingsActionButton(title: "Open About Panel", symbol: "info.circle", kind: .primary, palette: palette) {
                    AppInfo.presentAboutPanel()
                }
                Spacer(minLength: 0)
            }

            SettingsNote(
                text: "\(AppInfo.name) \(AppInfo.version) is free to use and open source. Built by \(AppInfo.studio). \(AppInfo.engineCredit). \(AppInfo.copyright).",
                symbol: "sparkles",
                tint: palette.accent,
                palette: palette
            )
        }
    }
}

private struct AboutInfoRow: View {
    let title: String
    let value: String
    let palette: Palette
    let showsDivider: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                Spacer(minLength: 12)
                Text(value)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            if showsDivider {
                Rectangle()
                    .fill(palette.rowSeparator)
                    .frame(height: 1)
                    .padding(.leading, 14)
            }
        }
    }
}
