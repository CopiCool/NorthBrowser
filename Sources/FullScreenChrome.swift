import SwiftUI
import AppKit
import Combine

// MARK: - Native full-screen state

/// Tracks AppKit's true (green-button / ⌃⌘F) full-screen state so the window
/// can draw its own traffic lights at the original top-left positions while
/// macOS has hidden the titlebar. The real controls are still used in normal
/// windows.
@MainActor
final class FullScreenState: ObservableObject {
    static let shared = FullScreenState()

    @Published private(set) var isFullScreen = false

    private init() {}

    func update(_ value: Bool) {
        guard value != isFullScreen else { return }
        isFullScreen = value
    }
}

// MARK: - Full-screen traffic lights

/// Drawn only while the window is in native macOS full-screen. Keeps the
/// familiar red / yellow / green controls pinned at the exact original
/// top-left coordinates and wired to close, minimize and exit full-screen.
struct NativeFullScreenTrafficLights: View {
    @ObservedObject private var fullScreen = FullScreenState.shared
    @State private var isKeyWindow = true

    var body: some View {
        if fullScreen.isFullScreen {
            HStack(spacing: 8) {
                FullScreenTrafficButton(kind: .close, isKeyWindow: isKeyWindow, action: closeWindow)
                FullScreenTrafficButton(kind: .minimize, isKeyWindow: isKeyWindow, action: minimizeWindow)
                FullScreenTrafficButton(kind: .zoom, isKeyWindow: isKeyWindow, action: exitFullScreen)
            }
            .onAppear { refreshKeyState() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshKeyState()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                refreshKeyState()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                refreshKeyState()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                refreshKeyState()
            }
        }
    }

    private func refreshKeyState() {
        let keyWindow = NSApp.keyWindow ?? NSApp.mainWindow
        isKeyWindow = NSApp.isActive && (keyWindow is BrowserWindow)
    }

    private func browserWindow() -> NSWindow? {
        NSApp.windows.first { $0 is BrowserWindow } ?? NSApp.mainWindow ?? NSApp.keyWindow
    }

    private func closeWindow() {
        guard let window = browserWindow() else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak window] in
                guard let window else { return }
                if window.isVisible {
                    window.performClose(nil)
                }
            }
        } else {
            window.performClose(nil)
        }
    }

    private func minimizeWindow() {
        guard let window = browserWindow() else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak window] in
                window?.miniaturize(nil)
            }
        } else {
            window.miniaturize(nil)
        }
    }

    private func exitFullScreen() {
        guard let window = browserWindow(), window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }
}

// MARK: - Single traffic light

private struct FullScreenTrafficButton: View {
    enum Kind: Equatable {
        case close, minimize, zoom

        var activeColor: Color {
            switch self {
            case .close: return Color(hex: "FF5F57")
            case .minimize: return Color(hex: "FEBC2E")
            case .zoom: return Color(hex: "28C840")
            }
        }

        var symbol: String {
            switch self {
            case .close: return "xmark"
            case .minimize: return "minus"
            case .zoom: return "arrow.up.left.and.arrow.down.right"
            }
        }

        var help: String {
            switch self {
            case .close: return "Close"
            case .minimize: return "Minimize"
            case .zoom: return "Exit Full Screen"
            }
        }

        var symbolSize: CGFloat {
            switch self {
            case .close: return 7
            case .minimize: return 8
            case .zoom: return 6.5
            }
        }
    }

    let kind: Kind
    let isKeyWindow: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isKeyWindow ? kind.activeColor : Color(hex: "8C9098"))
                if hovering && isKeyWindow {
                    Image(systemName: kind.symbol)
                        .font(.system(size: kind.symbolSize, weight: .bold))
                        .foregroundStyle(Color.black.opacity(kind == .close ? 0.55 : 0.62))
                }
            }
            .frame(width: Metrics.trafficLightDiameter, height: Metrics.trafficLightDiameter)
            .overlay(
                Circle().strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
            )
            .scaleEffect(hovering ? 1.04 : 1.0)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .help(kind.help)
    }
}
