import SwiftUI

// MARK: - Toolbar buttons shared by compact mode

private struct ReloadNavButton: View {
    @ObservedObject var tab: BrowserTab
    let palette: Palette
    var width: CGFloat = Metrics.navButtonSize
    var height: CGFloat = 28

    @State private var hovering = false

    var body: some View {
        Button(action: { tab.reloadOrStop() }) {
            Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                .font(.system(size: tab.isLoading ? 11 : 12.5, weight: .medium))
                .foregroundStyle(hovering ? palette.iconHover : palette.icon)
                .frame(width: width, height: height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? palette.iconHoverBackground : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: tab.isLoading)
        .help(tab.isLoading ? "Stop loading" : "Reload (⌘R)")
    }
}

private struct EllipsisMenuButton: View {
    let palette: Palette
    var width: CGFloat = Metrics.menuButtonWidth
    var height: CGFloat = 28
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(90))
                .font(.system(size: 15.5, weight: .regular))
                .foregroundStyle(hovering ? palette.iconHover : palette.icon)
                .frame(width: width, height: height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? palette.iconHoverBackground : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .help("Menu")
    }
}

// MARK: - Layout B: Compact

struct CompactBrowserLayout: View {
    @ObservedObject var controller: BrowserController
    let palette: Palette
    let chromeHidden: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let tab = controller.activeTab {
                CompactBar(controller: controller, tab: tab, palette: palette)
                    .frame(height: chromeHidden ? 0 : Metrics.compactBarHeight, alignment: .top)
                    .clipped()
                    .opacity(chromeHidden ? 0 : 1)
                    .allowsHitTesting(!chromeHidden)

                TabWorkspaceView(tab: tab, controller: controller, palette: palette,
                                 showNavBar: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .animation(Motion.fullscreen, value: chromeHidden)
    }
}

struct CompactBar: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject var tab: BrowserTab
    let palette: Palette

    @State private var profileHovering = false

    private var tabIDs: [UUID] { controller.tabs.map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                // Chrome-like compact bar: navigation + address bar live on the
                // left, and the tab strip begins right where the URL bar ends.
                let addressWidth = min(320, max(160, geo.size.width * 0.27))
                HStack(spacing: 0) {
                    // Traffic-light zone; also a window drag region.
                    WindowDragArea(color: .clear)
                        .frame(width: Metrics.tabBarLeading)

                    HStack(spacing: 0) {
                        IconButton(
                            systemName: "arrow.left",
                            fontSize: 13.5,
                            weight: .regular,
                            width: 22,
                            height: 26,
                            palette: palette,
                            disabled: !tab.canGoBack,
                            help: "Back (⌘[)",
                            action: { tab.goBack() }
                        )
                        IconButton(
                            systemName: "arrow.right",
                            fontSize: 13.5,
                            weight: .regular,
                            width: 22,
                            height: 26,
                            palette: palette,
                            disabled: !tab.canGoForward,
                            help: "Forward (⌘])",
                            action: { tab.goForward() }
                        )
                        ReloadNavButton(tab: tab, palette: palette, width: 22, height: 26)
                    }
                    .padding(.trailing, 4)

                    AddressBar(tab: tab, palette: palette)
                        .frame(width: addressWidth, height: Metrics.fieldHeight)
                        .padding(.leading, 2)
                        .padding(.trailing, 6)

                    GeometryReader { tabGeo in
                        let tabWidth = Metrics.uniformTabWidth(
                            availableWidth: tabGeo.size.width,
                            count: controller.tabs.count,
                            min: Metrics.compactTabMinWidth,
                            max: Metrics.compactTabMaxWidth,
                            spacing: 4,
                            trailingPadding: 4
                        )
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 4) {
                                    ForEach(controller.tabs) { item in
                                        TabChip(
                                            summary: item.summary,
                                            isActive: controller.activeTabID == item.id,
                                            palette: palette,
                                            onSelect: { controller.selectTab(item.id) },
                                            onClose: { controller.closeTab(item.id) },
                                            height: Metrics.compactTabHeight,
                                            width: tabWidth,
                                            fontSize: 12.5
                                        )
                                        .transition(.tabInsert)
                                        .id(item.id)
                                    }
                                }
                                .padding(.trailing, 4)
                                .frame(maxHeight: .infinity, alignment: .center)
                                .animation(Motion.tabInsert, value: tabIDs)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .onChange(of: controller.activeTabID) { _, newID in
                                guard let newID else { return }
                                DispatchQueue.main.async {
                                    withAnimation(Motion.tabInsert) {
                                        proxy.scrollTo(newID, anchor: .center)
                                    }
                                }
                            }
                            .onChange(of: controller.tabs.count) { _, _ in
                                guard let id = controller.activeTabID else { return }
                                DispatchQueue.main.async {
                                    withAnimation(Motion.tabInsert) {
                                        proxy.scrollTo(id, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    IconButton(
                        systemName: "plus",
                        fontSize: 14,
                        weight: .regular,
                        width: 24,
                        height: 26,
                        palette: palette,
                        disabled: false,
                        help: "New tab (⌘T)",
                        action: { controller.newTab() }
                    )
                    .padding(.leading, 2)

                    ProfileButton(palette: palette, hovering: $profileHovering, action: {
                        SettingsWindowController.shared.open(section: .privacy)
                    })
                    .padding(.leading, 6)

                    EllipsisMenuButton(palette: palette, width: 22, height: 26, action: {
                        controller.toggleMenu()
                    })
                    .padding(.leading, 2)
                }
                .padding(.trailing, 8)
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: Metrics.compactBarHeight - 1)

            Rectangle()
                .fill(palette.navBarBorder)
                .frame(height: 1)
        }
        .frame(height: Metrics.compactBarHeight)
        .background(WindowDragArea(color: palette.nsNavBarBackground))
    }
}

// MARK: - Layout C: Vertical tabs

struct VerticalBrowserLayout: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var frameless = FramelessMode.shared
    let palette: Palette
    let chromeHidden: Bool

    /// Only the vertical tab sidebar collapses in frameless mode; the URL bar
    /// (navigation toolbar) stays visible at all times.
    private var sidebarCollapsed: Bool {
        chromeHidden || (frameless.isActive && !frameless.revealed)
    }

    private var sidebarWidth: CGFloat {
        if sidebarCollapsed { return 0 }
        return settings.verticalSidebarCollapsed ? Metrics.sidebarCollapsedWidth : Metrics.sidebarExpandedWidth
    }

    var body: some View {
        HStack(spacing: 0) {
            VerticalTabSidebar(
                controller: controller,
                palette: palette,
                collapsed: settings.verticalSidebarCollapsed,
                onToggleCollapse: {
                    withAnimation(Motion.sidebar) {
                        settings.verticalSidebarCollapsed.toggle()
                    }
                }
            )
            // Keep the inner sidebar at its normal width and clip the outer
            // frame, so collapsing for website full-screen or frameless mode
            // never reflows rows or tears down the WKWebView.
            .frame(width: settings.verticalSidebarCollapsed ? Metrics.sidebarCollapsedWidth : Metrics.sidebarExpandedWidth)
            .frame(width: sidebarWidth, alignment: .leading)
            .clipped()
            .opacity(sidebarCollapsed ? 0 : 1)
            .allowsHitTesting(!sidebarCollapsed)

            if let tab = controller.activeTab {
                TabWorkspaceView(tab: tab, controller: controller, palette: palette,
                                 showNavBar: !chromeHidden,
                                 navBarLeadingPadding: sidebarWidth == 0 ? Metrics.tabBarLeading : 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .animation(Motion.fullscreen, value: chromeHidden)
        .animation(Motion.sidebar, value: settings.verticalSidebarCollapsed)
        .animation(Motion.sidebar, value: frameless.revealed)
    }
}

struct VerticalTabSidebar: View {
    @ObservedObject var controller: BrowserController
    let palette: Palette
    let collapsed: Bool
    let onToggleCollapse: () -> Void

    @State private var newTabHovering = false
    @State private var collapseHovering = false

    private var tabIDs: [UUID] { controller.tabs.map(\.id) }

    var body: some View {
        VStack(alignment: collapsed ? .center : .leading, spacing: 0) {
            // Traffic-light zone (37 pt) doubles as the sidebar drag handle.
            WindowDragArea(color: .clear)
                .frame(height: Metrics.tabBarHeight)
                .frame(maxWidth: .infinity)

            if collapsed {
                Button(action: { controller.newTab() }) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(newTabHovering ? palette.verticalNewTabHover : palette.verticalNewTabBackground)
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .frame(width: 40, height: 34)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.verticalActiveRowBorder, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { newTabHovering = $0 }
                .animation(Motion.quick, value: newTabHovering)
                .help("New tab (⌘T)")
                .padding(.top, 2)
                .padding(.bottom, 8)
            } else {
                Button(action: { controller.newTab() }) {
                    HStack(spacing: 9) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.accentSoft)
                            Image(systemName: "plus")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.accent)
                        }
                        .frame(width: 24, height: 24)

                        Text("New Tab")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text("⌘T")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.textTertiary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 38)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(newTabHovering ? palette.verticalNewTabHover : palette.verticalNewTabBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.verticalActiveRowBorder, lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.18 : 0.05), radius: 2, x: 0, y: 1)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { newTabHovering = $0 }
                .animation(Motion.quick, value: newTabHovering)
                .help("New tab (⌘T)")
                .padding(.horizontal, 10)
                .padding(.top, 2)

                HStack(spacing: 0) {
                    Text("TABS")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.9)
                        .foregroundStyle(palette.textTertiary)
                    Spacer(minLength: 0)
                    Text("\(controller.tabs.count)")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.controlBackground.opacity(palette.isDark ? 0.65 : 0.8))
                        )
                }
                .padding(.horizontal, 17)
                .padding(.top, 15)
                .padding(.bottom, 7)
            }

            if collapsed {
                Rectangle()
                    .fill(palette.tabBarBorder.opacity(palette.isDark ? 0.75 : 0.9))
                    .frame(width: 30, height: 1)
                    .padding(.bottom, 8)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 3) {
                    ForEach(controller.tabs) { tab in
                        VerticalTabRow(
                            summary: tab.summary,
                            isActive: controller.activeTabID == tab.id,
                            collapsed: collapsed,
                            palette: palette,
                            onSelect: { controller.selectTab(tab.id) },
                            onClose: { controller.closeTab(tab.id) }
                        )
                        .transition(.verticalTabInsert)
                        .id(tab.id)
                    }
                }
                .padding(.horizontal, collapsed ? 9 : 10)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity)
                .animation(Motion.tabInsert, value: tabIDs)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                Rectangle()
                    .fill(palette.tabBarBorder.opacity(palette.isDark ? 0.75 : 0.9))
                    .frame(height: 1)
                    .padding(.horizontal, collapsed ? 14 : 12)

                Button(action: onToggleCollapse) {
                    if collapsed {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 40, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(collapseHovering ? palette.iconHoverBackground : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 20)
                            Text("Collapse sidebar")
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(palette.textTertiary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(collapseHovering ? palette.iconHoverBackground : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                }
                .buttonStyle(.plain)
                .onHover { collapseHovering = $0 }
                .animation(Motion.quick, value: collapseHovering)
                .help(collapsed ? "Expand sidebar" : "Collapse sidebar")
                .padding(.horizontal, collapsed ? 0 : 8)
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(WindowDragArea(color: palette.nsVerticalSidebarBackground))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.tabBarBorder.opacity(palette.isDark ? 0.8 : 0.9))
                .frame(width: 1)
        }
    }
}

struct VerticalTabRow: View {
    @ObservedObject var summary: TabSummary
    let isActive: Bool
    let collapsed: Bool
    let palette: Palette
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var hovering = false
    @State private var closeHovering = false

    private var displayTitle: String {
        summary.title.isEmpty ? "New Tab" : summary.title
    }

    private var helpText: String {
        if summary.isSleeping { return "\(displayTitle) — sleeping to save memory. Click to reload." }
        return summary.isPrivate ? "Private tab · \(displayTitle)" : displayTitle
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: onSelect) {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isActive ? palette.accentSoft.opacity(palette.isDark ? 0.9 : 1.0) : palette.controlBackground.opacity(palette.isDark ? 0.55 : 0.65))
                        FaviconView(
                            summary: summary,
                            size: Metrics.faviconSize,
                            palette: palette,
                            tint: isActive ? palette.accent : palette.textSecondary
                        )
                    }
                    .frame(width: 24, height: 24)

                    if !collapsed {
                        Text(displayTitle)
                            .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                            .foregroundStyle(isActive ? palette.textPrimary : palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)

                        Spacer(minLength: 4)

                        HStack(spacing: 4) {
                            if summary.isPrivate {
                                Image(systemName: "eye.slash.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(palette.textTertiary)
                            }
                            if summary.isSleeping {
                                Image(systemName: "moon.zzz.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(palette.textTertiary)
                            }
                            if summary.isPlayingAudio {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                    }
                }
                .padding(.leading, collapsed ? 0 : 7)
                .padding(.trailing, collapsed ? 0 : 26)
                .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
                .frame(height: Metrics.sidebarRowHeight)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isActive ? palette.verticalActiveRowBackground : (hovering ? palette.iconHoverBackground : Color.clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isActive ? palette.verticalActiveRowBorder : Color.clear, lineWidth: 1)
                )
                .overlay(alignment: .leading) {
                    if isActive && !collapsed {
                        Capsule(style: .continuous)
                            .fill(palette.accent)
                            .frame(width: 2.5, height: 16)
                    }
                }
                .shadow(color: Color.black.opacity(isActive ? (palette.isDark ? 0.22 : 0.07) : 0), radius: 2, x: 0, y: 1)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)

            if !collapsed {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(palette.textSecondary.opacity(closeHovering ? 1.0 : 0.72))
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(closeHovering ? palette.iconHoverBackground : Color.clear)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { closeHovering = $0 }
                .help("Close tab (⌘W)")
                .padding(.trailing, 4)
                .opacity(hovering || isActive ? 1 : 0)
                .allowsHitTesting(hovering || isActive)
            }
        }
        .frame(maxWidth: .infinity)
        .background(MiddleClickCatcher(onMiddleClick: onClose))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: closeHovering)
        .animation(Motion.quick, value: isActive)
        .help(helpText)
    }
}
