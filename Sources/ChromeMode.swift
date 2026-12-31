import AppKit
import SwiftUI
import Combine

// MARK: - ChromeMode

/// Toggles the browser chrome (tab strip, sidebar and nav bar) against a
/// "website only" mode where the web content fills the window. The chrome is
/// never torn out of the view tree; layouts collapse it with an animated
/// height/width so the hosted WKWebView keeps its page and scroll position.
@MainActor
final class ChromeMode: ObservableObject {
    static let shared = ChromeMode()

    @Published private(set) var chromeHidden = false

    private init() {}

    func toggle() {
        chromeHidden.toggle()
    }

    func setChromeHidden(_ hidden: Bool) {
        guard hidden != chromeHidden else { return }
        chromeHidden = hidden
    }
}

// MARK: - FramelessMode

/// Vertical-layout frameless mode state: only the vertical tab sidebar hides
/// until the pointer reaches the left or top window edge (or a keyboard action
/// such as ⌘L / ⌘T needs it). The URL bar always stays visible.
@MainActor
final class FramelessMode: ObservableObject {
    static let shared = FramelessMode()

    /// True while chrome is currently shown in frameless mode. The chrome is
    /// hidden by default whenever frameless mode is active.
    @Published private(set) var revealed = false

    private var concealTask: Task<Void, Never>?

    private init() {}

    /// Frameless behaviour only applies to the Vertical tabs layout while
    /// website full-screen (⌘F) is not active and the user enabled the option.
    var isActive: Bool {
        let settings = SettingsStore.shared
        return settings.browserLayout == .vertical
            && settings.framelessMode
            && !ChromeMode.shared.chromeHidden
    }

    /// Whether the vertical sidebar and toolbar should be laid out right now.
    var showsChrome: Bool {
        !isActive || revealed
    }

    func reveal() {
        concealTask?.cancel()
        concealTask = nil
        guard !revealed else { return }
        withAnimation(Motion.sidebar) {
            revealed = true
        }
    }

    /// Reveals the chrome briefly (used for keyboard shortcuts and when the
    /// user switches into vertical/frameless mode so the UI is discoverable).
    func revealTemporarily(seconds: Double = 1.4) {
        reveal()
        concealTask?.cancel()
        concealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.concealTask = nil
            self.conceal()
        }
    }

    func conceal() {
        concealTask?.cancel()
        concealTask = nil
        guard revealed else { return }
        withAnimation(Motion.sidebar) {
            revealed = false
        }
    }

    func reset() {
        concealTask?.cancel()
        concealTask = nil
        if revealed {
            revealed = false
        }
    }

    /// Called from the window's mouse-moved monitor. `location` is in AppKit
    /// window coordinates (origin bottom-left). Moving to the left edge or the
    /// top edge reveals the chrome; moving away into the webpage hides it
    /// again after a short grace period.
    func pointerMoved(to location: CGPoint, windowSize: CGSize) {
        // AppKit window coordinates are bottom-left based.
        pointerMovedFromTop(
            to: CGPoint(x: location.x, y: windowSize.height - location.y),
            size: windowSize
        )
    }

    /// Same logic as `pointerMoved(to:windowSize:)` but with a top-left based
    /// point, matching SwiftUI's coordinate space.
    func pointerMovedFromTop(to location: CGPoint, size: CGSize) {
        guard isActive else {
            reset()
            return
        }
        let edge: CGFloat = 7
        if location.x <= edge || location.y <= edge {
            reveal()
            return
        }
        guard revealed else { return }
        let settings = SettingsStore.shared
        let sidebarWidth: CGFloat = settings.verticalSidebarCollapsed ? Metrics.sidebarCollapsedWidth : Metrics.sidebarExpandedWidth
        let insideSidebar = location.x <= sidebarWidth + 4
        let insideTopChrome = location.y <= Metrics.contentTop + 4
        if insideSidebar || insideTopChrome {
            concealTask?.cancel()
            concealTask = nil
        } else {
            scheduleConceal()
        }
    }

    private func scheduleConceal() {
        guard concealTask == nil else { return }
        concealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            self?.concealTask = nil
            self?.conceal()
        }
    }
}
