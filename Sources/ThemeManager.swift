import SwiftUI
import AppKit
import Combine

// MARK: - Theme mode

enum ThemeMode: String, CaseIterable, Identifiable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }

    var symbol: String {
        switch self {
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }
}

// MARK: - ThemeManager

/// Single source of truth for appearance. Persists the selected mode, applies it
/// to the whole application (`NSApp.appearance`) and publishes the resolved
/// palette so SwiftUI views update with a light cross-fade.
@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    @Published private(set) var mode: ThemeMode
    @Published private(set) var smoothTransitions: Bool
    @Published private(set) var isDark: Bool

    private var systemThemeObserver: NSObjectProtocol?
    private let modeKey = "browser.theme.mode"
    private let smoothKey = "browser.theme.smoothTransitions"

    var palette: Palette { isDark ? .dark : .light }

    private init() {
        let defaults = UserDefaults.standard
        let initialMode = ThemeMode(rawValue: defaults.string(forKey: modeKey) ?? "") ?? .dark
        mode = initialMode
        smoothTransitions = defaults.object(forKey: smoothKey) as? Bool ?? true
        isDark = Self.resolveIsDark(mode: initialMode)
        observeSystemAppearance()
    }

    // MARK: Applying

    /// Applies the appearance to AppKit. Call once after `NSApp` exists and
    /// whenever the mode changes.
    func applyToApplication() {
        switch mode {
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system:
            NSApp.appearance = nil
        }
        updateResolvedAppearance()
    }

    func setMode(_ newMode: ThemeMode) {
        guard newMode != mode else { return }
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: modeKey)
        applyToApplication()
    }

    func setSmoothTransitions(_ enabled: Bool) {
        guard enabled != smoothTransitions else { return }
        smoothTransitions = enabled
        UserDefaults.standard.set(enabled, forKey: smoothKey)
    }

    // MARK: Resolution

    private static func resolveIsDark(mode: ThemeMode) -> Bool {
        switch mode {
        case .light:
            return false
        case .dark:
            return true
        case .system:
            if let app = NSApp,
               let best = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) {
                return best == .darkAqua
            }
            return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
    }

    private func updateResolvedAppearance() {
        let dark = Self.resolveIsDark(mode: mode)
        if dark != isDark {
            isDark = dark
        }
    }

    private func observeSystemAppearance() {
        systemThemeObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.mode == .system else { return }
                // The distributed notification can arrive just before AppKit
                // finishes updating its effective appearance.
                DispatchQueue.main.async { [weak self] in
                    self?.updateResolvedAppearance()
                }
            }
        }
    }

    deinit {
        if let systemThemeObserver {
            DistributedNotificationCenter.default().removeObserver(systemThemeObserver)
        }
    }
}
