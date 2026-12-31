import SwiftUI
import AppKit

// MARK: - URL field anchor

struct URLFieldAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

// MARK: - Root browser view

struct BrowserView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject private var chromeMode = ChromeMode.shared
    @ObservedObject private var frameless = FramelessMode.shared
    @ObservedObject private var settings = SettingsStore.shared

    private var menuTop: CGFloat {
        switch settings.browserLayout {
        case .standard: return Metrics.menuTop
        case .compact: return Metrics.compactMenuTop
        case .vertical: return Metrics.verticalMenuTop
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                theme.palette.contentBackground
                    .frame(width: proxy.size.width, height: proxy.size.height)

                layoutContent(palette: theme.palette)
                    .frame(width: proxy.size.width, height: proxy.size.height)

                // Frameless mode: invisible edge strips reveal the chrome even
                // if a mouse-moved event was consumed by the webpage.
                if frameless.isActive && !frameless.revealed {
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: 8, height: proxy.size.height)
                        .onHover { inside in
                            if inside { frameless.reveal() }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                        .zIndex(5)

                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: proxy.size.width, height: 8)
                        .onHover { inside in
                            if inside { frameless.reveal() }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                        .zIndex(5)
                }

                if controller.isMenuOpen {
                    MainMenuOverlay(controller: controller, palette: theme.palette,
                                    containerSize: proxy.size, topOffset: menuTop)
                        .transition(.opacity)
                        .zIndex(50)
                }

                if controller.isFloatingURLBarVisible {
                    FloatingURLBarView(
                        controller: controller,
                        palette: theme.palette,
                        width: min(480, max(280, proxy.size.width - 48))
                    )
                    .padding(.top, 12)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(80)
                }

                if let toast = controller.toastMessage {
                    ToastView(message: toast, palette: theme.palette)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
                        .padding(.bottom, 26)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                        .allowsHitTesting(false)
                        .zIndex(90)
                }

                // Native macOS full-screen hides the titlebar and its traffic
                // lights; draw matching controls at the original coordinates so
                // close / minimize / exit-full-screen stay reachable.
                NativeFullScreenTrafficLights()
                    .padding(.leading, Metrics.trafficLightXs[0])
                    .padding(.top, Metrics.trafficLightTop + 0.5)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .zIndex(100)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point):
                    frameless.pointerMovedFromTop(to: point, size: proxy.size)
                case .ended:
                    break
                }
            }
            .overlayPreferenceValue(URLFieldAnchorKey.self) { anchor in
                if let active = controller.activeTab,
                   active.showSuggestions, !active.suggestions.isEmpty,
                   let anchor {
                    let rect = proxy[anchor]
                    SuggestionDropdown(tab: active, palette: theme.palette)
                        .frame(width: rect.width)
                        .offset(x: rect.minX, y: rect.maxY + Metrics.dropdownGap)
                        .transition(.opacity.combined(with: .offset(y: -4)))
                        .zIndex(70)
                }
            }
            .animation(theme.smoothTransitions ? Motion.quick : nil,
                       value: controller.activeTab?.showSuggestions == true && !(controller.activeTab?.suggestions.isEmpty ?? true))
        }
        .ignoresSafeArea()
        .background(theme.palette.tabBarBackground)
        .animation(theme.smoothTransitions ? Motion.theme : nil, value: theme.isDark)
    }

    @ViewBuilder
    private func layoutContent(palette: Palette) -> some View {
        switch settings.browserLayout {
        case .standard:
            StandardBrowserLayout(controller: controller, palette: palette,
                                  chromeHidden: chromeMode.chromeHidden)
        case .compact:
            CompactBrowserLayout(controller: controller, palette: palette,
                                 chromeHidden: chromeMode.chromeHidden)
        case .vertical:
            VerticalBrowserLayout(controller: controller, palette: palette,
                                  chromeHidden: chromeMode.chromeHidden)
        }
    }
}

// MARK: - Layout A: Default

struct StandardBrowserLayout: View {
    @ObservedObject var controller: BrowserController
    let palette: Palette
    let chromeHidden: Bool

    var body: some View {
        VStack(spacing: 0) {
            // The chrome stays in the view tree and collapses its height so
            // entering/exiting website full-screen is a smooth resize with no
            // layout jump, flicker or WKWebView re-creation.
            ProTabBar(controller: controller, palette: palette)
                .frame(height: chromeHidden ? 0 : Metrics.tabBarHeight, alignment: .top)
                .clipped()
                .opacity(chromeHidden ? 0 : 1)
                .allowsHitTesting(!chromeHidden)

            if let tab = controller.activeTab {
                TabWorkspaceView(tab: tab, controller: controller, palette: palette,
                                 showNavBar: !chromeHidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
        .animation(Motion.fullscreen, value: chromeHidden)
    }
}

// MARK: - Tab strip

struct ProTabBar: View {
    @ObservedObject var controller: BrowserController
    let palette: Palette

    private var tabIDs: [UUID] { controller.tabs.map(\.id) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let plusReserve: CGFloat = 28 + 8
                let tabWidth = Metrics.uniformTabWidth(
                    availableWidth: geo.size.width - Metrics.tabBarLeading - plusReserve,
                    count: controller.tabs.count,
                    min: Metrics.tabMinWidth,
                    max: Metrics.tabMaxWidth,
                    spacing: 4,
                    trailingPadding: 4
                )
                HStack(spacing: 0) {
                    WindowDragArea(color: .clear)
                        .frame(width: Metrics.tabBarLeading)

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(controller.tabs) { tab in
                                    TabChip(
                                        tab: tab,
                                        isActive: controller.activeTabID == tab.id,
                                        palette: palette,
                                        onSelect: { controller.selectTab(tab.id) },
                                        onClose: { controller.closeTab(tab.id) },
                                        width: tabWidth
                                    )
                                    .transition(.tabInsert)
                                    .id(tab.id)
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    IconButton(
                        systemName: "plus",
                        fontSize: 15.5,
                        weight: .regular,
                        width: 28,
                        height: 28,
                        palette: palette,
                        disabled: false,
                        help: "New tab (⌘T)",
                        action: { controller.newTab() }
                    )
                    .padding(.trailing, 8)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: Metrics.tabBarHeight - 1)

            Rectangle()
                .fill(palette.tabBarBorder)
                .frame(height: 1)
        }
        .frame(height: Metrics.tabBarHeight)
        .background(WindowDragArea(color: palette.nsTabBarBackground))
    }
}

struct TabChip: View {
    @ObservedObject var tab: BrowserTab
    let isActive: Bool
    let palette: Palette
    let onSelect: () -> Void
    let onClose: () -> Void
    var height: CGFloat = Metrics.tabHeight
    /// Fixed width chosen by the enclosing tab strip so every tab is the same
    /// size regardless of title length.
    var width: CGFloat = 176
    var fontSize: CGFloat = 13

    @State private var hovering = false
    @State private var closeHovering = false

    private var activeBackground: Color {
        tab.isPrivate ? palette.privateActiveTabBackground : palette.activeTabBackground
    }

    private var inactiveBackground: Color {
        tab.isPrivate ? palette.privateTabBackground : palette.inactiveTabBackground
    }

    private var textColor: Color {
        isActive ? palette.activeTabText : palette.inactiveTabText
    }

    private var displayTitle: String {
        tab.title.isEmpty ? "New Tab" : tab.title
    }

    private var helpText: String {
        if tab.isSleeping { return "\(displayTitle) — sleeping to save memory. Click to reload." }
        return tab.isPrivate ? "Private tab · \(displayTitle)" : displayTitle
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            // Selection and closing are sibling buttons in a ZStack so the
            // close button always sits on top and can be clicked on any tab,
            // active or inactive, with no parent tap gesture competing for it.
            Button(action: onSelect) {
                HStack(spacing: 5) {
                    if tab.isPrivate {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(textColor.opacity(isActive ? 0.85 : 0.65))
                    }

                    if tab.isSleeping {
                        Image(systemName: "moon.zzz.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(textColor.opacity(isActive ? 0.85 : 0.62))
                    }

                    Text(displayTitle)
                        .font(.system(size: fontSize, weight: isActive ? .medium : .regular))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    Spacer(minLength: 0)
                }
                .padding(.leading, height < 27 ? 9 : 12)
                .padding(.trailing, height < 27 ? 22 : 26)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(textColor.opacity(closeHovering ? 1.0 : 0.7))
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(closeHovering ? Color.white.opacity(palette.isDark ? 0.10 : 0.35) : Color.clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { closeHovering = $0 }
            .help("Close tab (⌘W)")
            .padding(.trailing, 4)
        }
        .frame(width: width, height: height)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isActive ? activeBackground : inactiveBackground)
                if hovering && !isActive {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(palette.isDark ? 0.06 : 0.2))
                }
            }
        }
        .background(MiddleClickCatcher(onMiddleClick: onClose))
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: closeHovering)
        .help(helpText)
    }
}

// MARK: - Active tab workspace (nav bar + page + overlay)

struct TabWorkspaceView: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var controller: BrowserController
    let palette: Palette
    var showNavBar: Bool = true
    /// Horizontal inset for the nav bar controls. Kept tight so the nav bar
    /// never has an empty gap on the left.
    var navBarLeadingPadding: CGFloat = 4

    var body: some View {
        ZStack(alignment: .topLeading) {
            palette.contentBackground

            VStack(spacing: 0) {
                // Keep the nav bar mounted and collapse its height instead of
                // inserting/removing it. The WKWebView below keeps its identity
                // and scroll position through the full-screen transition.
                BrowserNavBar(
                    tab: tab,
                    palette: palette,
                    leadingPadding: navBarLeadingPadding,
                    onProfile: { SettingsWindowController.shared.open(section: .privacy) },
                    onMenu: { controller.toggleMenu() }
                )
                .frame(height: showNavBar ? Metrics.navBarHeight : 0, alignment: .top)
                .clipped()
                .opacity(showNavBar ? 1 : 0)
                .allowsHitTesting(showNavBar)

                ZStack {
                    palette.contentBackground

                    if tab.webView != nil {
                        WKWebViewHost(tab: tab)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if tab.showsNewTabPlaceholder {
                        NewTabPlaceholderView(palette: palette)
                    }

                    if let overlay = tab.overlay {
                        BrowserOverlayView(overlay: overlay, tab: tab, palette: palette)
                            .transition(.opacity)
                            .id(overlay)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(Motion.quick, value: tab.overlay)
            }
            .animation(Motion.fullscreen, value: showNavBar)
        }
    }
}

// MARK: - Navigation bar

struct BrowserNavBar: View {
    @ObservedObject var tab: BrowserTab
    let palette: Palette
    var leadingPadding: CGFloat = 4
    let onProfile: () -> Void
    let onMenu: () -> Void

    @State private var refreshHovering = false
    @State private var profileHovering = false
    @State private var menuHovering = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                IconButton(
                    systemName: "arrow.left",
                    fontSize: 15.5,
                    weight: .regular,
                    width: Metrics.navButtonSize,
                    height: 28,
                    palette: palette,
                    disabled: !tab.canGoBack,
                    help: "Back (⌘[)",
                    action: { tab.goBack() }
                )

                IconButton(
                    systemName: "arrow.right",
                    fontSize: 15.5,
                    weight: .regular,
                    width: Metrics.navButtonSize,
                    height: 28,
                    palette: palette,
                    disabled: !tab.canGoForward,
                    help: "Forward (⌘])",
                    action: { tab.goForward() }
                )

                Button(action: { tab.reloadOrStop() }) {
                    Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: tab.isLoading ? 11.5 : 13.5, weight: .medium))
                        .foregroundStyle(refreshHovering ? palette.iconHover : palette.icon)
                        .frame(width: Metrics.navButtonSize, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(refreshHovering ? palette.iconHoverBackground : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { refreshHovering = $0 }
                .animation(Motion.quick, value: refreshHovering)
                .animation(Motion.quick, value: tab.isLoading)
                .help(tab.isLoading ? "Stop loading" : "Reload (⌘R)")

                AddressBar(tab: tab, palette: palette)
                    .padding(.leading, Metrics.fieldLeadingGap)

                ProfileButton(palette: palette, hovering: $profileHovering, action: onProfile)
                    .padding(.leading, 8)

                Button(action: onMenu) {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(menuHovering ? palette.iconHover : palette.icon)
                        .frame(width: Metrics.menuButtonWidth, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(menuHovering ? palette.iconHoverBackground : Color.clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { menuHovering = $0 }
                .animation(Motion.quick, value: menuHovering)
                .help("Menu")
                .padding(.leading, 2)
            }
            .padding(.leading, leadingPadding)
            .padding(.trailing, 8)
            .frame(height: Metrics.navBarHeight - 1)

            Rectangle()
                .fill(palette.navBarBorder)
                .frame(height: 1)
        }
        .frame(height: Metrics.navBarHeight)
        .background(palette.navBarBackground)
    }
}

// MARK: - Reusable flat icon button

struct IconButton: View {
    let systemName: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let width: CGFloat
    let height: CGFloat
    let palette: Palette
    let disabled: Bool
    var help: String = ""
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(hovering && !disabled ? palette.iconHover : palette.icon)
                .frame(width: width, height: height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering && !disabled ? palette.iconHoverBackground : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .help(help)
    }
}

// MARK: - Profile button

struct ProfileButton: View {
    let palette: Palette
    @Binding var hovering: Bool
    let action: () -> Void
    @ObservedObject private var iconStore = ProfileIconStore.shared

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(LinearGradient.profileAvatar)
                if iconStore.usesCustomImage, let image = iconStore.customImage {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: iconStore.presetSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.95))
                        .offset(y: 0.5)
                }
            }
            .frame(width: Metrics.profileSize, height: Metrics.profileSize)
            .clipShape(Circle())
            .overlay(
                Circle().strokeBorder(Color.white.opacity(hovering ? 0.55 : 0.18), lineWidth: 1)
            )
            .scaleEffect(hovering ? 1.05 : 1.0)
            .shadow(color: Color.black.opacity(palette.isDark ? 0.25 : 0.12), radius: 2, x: 0, y: 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .help("Local profile · Privacy settings")
    }
}

// MARK: - Address bar

struct AddressBar: View {
    @ObservedObject var tab: BrowserTab
    let palette: Palette

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: Metrics.fieldCornerRadius, style: .continuous)
                .fill(palette.fieldBackground)

            URLTextField(
                text: tab.urlText,
                revision: tab.addressRevision,
                focusRequest: tab.focusRequest,
                blurRequest: tab.blurRequest,
                selectAllOnFocus: tab.wantsSelectAllOnFocus,
                placeholder: "Powered by Mock",
                palette: palette,
                onTextChange: { tab.addressTextDidChange($0) },
                onFocusChange: { tab.addressFocusDidChange($0) },
                onSubmit: { tab.acceptAddressEntry() },
                onCancel: { tab.cancelAddressEditing() },
                onMoveUp: { tab.moveSuggestionSelection(up: true) },
                onMoveDown: { tab.moveSuggestionSelection(up: false) }
            )
            .padding(.horizontal, Metrics.fieldHorizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if tab.isLoading {
                GeometryReader { geo in
                    Rectangle()
                        .fill(palette.progress)
                        .frame(width: max(2, geo.size.width * CGFloat(max(0.04, min(1, tab.progress)))), height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .animation(.easeOut(duration: 0.18), value: tab.progress)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.fieldHeight)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.fieldCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.fieldCornerRadius, style: .continuous)
                .strokeBorder(tab.isAddressFocused ? palette.fieldFocusRing : Color.clear, lineWidth: 2)
                .allowsHitTesting(false)
        )
        .animation(Motion.quick, value: tab.isAddressFocused)
        .anchorPreference(key: URLFieldAnchorKey.self, value: .bounds) { $0 }
    }
}

// MARK: - Suggestions dropdown

struct SuggestionDropdown: View {
    @ObservedObject var tab: BrowserTab
    let palette: Palette

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(tab.suggestions.enumerated()), id: \.element.id) { index, item in
                SuggestionRow(
                    item: item,
                    isSelected: tab.selectedSuggestion == index,
                    palette: palette,
                    action: { tab.selectSuggestion(index) }
                )
            }
        }
        .padding(.vertical, 4)
        .background(palette.dropdownBackground)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.dropdownCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.dropdownCornerRadius, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        )
        .shadow(color: palette.dropdownShadow, radius: 16, x: 0, y: 8)
    }
}

struct SuggestionRow: View {
    let item: SuggestionItem
    let isSelected: Bool
    let palette: Palette
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: item.symbolName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.icon)
                    .frame(width: 16)

                Text(item.title)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                Spacer(minLength: 8)

                Text(item.hint)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill((hovering || isSelected) ? palette.dropdownHover : Color.clear)
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
