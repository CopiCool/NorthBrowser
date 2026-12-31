import Foundation
import Combine

// MARK: - Enums

enum TabSleepDelay: String, CaseIterable, Identifiable {
    case seconds30
    case minute1
    case minutes5
    case minutes15
    case hour1

    var id: String { rawValue }

    var label: String {
        switch self {
        case .seconds30: return "30 seconds"
        case .minute1: return "1 minute"
        case .minutes5: return "5 minutes"
        case .minutes15: return "15 minutes"
        case .hour1: return "1 hour"
        }
    }

    var seconds: TimeInterval {
        switch self {
        case .seconds30: return 30
        case .minute1: return 60
        case .minutes5: return 5 * 60
        case .minutes15: return 15 * 60
        case .hour1: return 60 * 60
        }
    }
}

enum CleanupInterval: String, CaseIterable, Identifiable {
    case hourly
    case daily
    case weekly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hourly: return "Every hour"
        case .daily: return "Every day"
        case .weekly: return "Every week"
        }
    }

    var seconds: TimeInterval {
        switch self {
        case .hourly: return 60 * 60
        case .daily: return 24 * 60 * 60
        case .weekly: return 7 * 24 * 60 * 60
        }
    }
}

// MARK: - Browser layout

enum BrowserLayout: String, CaseIterable, Identifiable {
    case standard
    case compact
    case vertical

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Default"
        case .compact: return "Compact"
        case .vertical: return "Vertical tabs"
        }
    }

    var detail: String {
        switch self {
        case .standard: return "Tab strip above the navigation bar."
        case .compact: return "Tabs and the address bar share one row."
        case .vertical: return "Arc-style sidebar with a collapsible tab rail."
        }
    }

    var symbol: String {
        switch self {
        case .standard: return "macwindow"
        case .compact: return "rectangle.topthird.inset.filled"
        case .vertical: return "sidebar.left"
        }
    }
}

// MARK: - SettingsStore

/// Persisted browser preferences. Properties persist themselves when changed so
/// the store can be mutated directly from SwiftUI bindings.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    // Ad blocking
    @Published var adBlockingEnabled: Bool {
        didSet { persist(adBlockingEnabled, key: Keys.adBlocking) }
    }
    @Published var blockAds: Bool {
        didSet { persist(blockAds, key: Keys.blockAds) }
    }
    @Published var blockTracking: Bool {
        didSet { persist(blockTracking, key: Keys.blockTracking) }
    }
    @Published var blockTrackingScripts: Bool {
        didSet { persist(blockTrackingScripts, key: Keys.blockTrackingScripts) }
    }

    // DNS & security
    @Published var dnsProvider: DNSProvider {
        didSet { UserDefaults.standard.set(dnsProvider.rawValue, forKey: Keys.dnsProvider) }
    }
    @Published var httpsFirst: Bool {
        didSet { persist(httpsFirst, key: Keys.httpsFirst) }
    }
    @Published var detailedTLSWarnings: Bool {
        didSet { persist(detailedTLSWarnings, key: Keys.detailedTLSWarnings) }
    }
    @Published var blockMixedContent: Bool {
        didSet { persist(blockMixedContent, key: Keys.blockMixedContent) }
    }
    @Published var maliciousBlockingEnabled: Bool {
        didSet { persist(maliciousBlockingEnabled, key: Keys.maliciousBlocking) }
    }

    // Privacy
    @Published var privateBrowsing: Bool {
        didSet { persist(privateBrowsing, key: Keys.privateBrowsing) }
    }
    @Published var clearDataOnQuit: Bool {
        didSet { persist(clearDataOnQuit, key: Keys.clearOnQuit) }
    }

    // Inactive tab sleeping
    @Published var tabSleepEnabled: Bool {
        didSet { persist(tabSleepEnabled, key: Keys.tabSleepEnabled) }
    }
    @Published var tabSleepDelay: TabSleepDelay {
        didSet { UserDefaults.standard.set(tabSleepDelay.rawValue, forKey: Keys.tabSleepDelay) }
    }

    // Memory management
    /// Loads heavy video sites (YouTube) through their lightweight mobile web
    /// app, trims in-page bloat, evicts played video buffers and terminates
    /// background WebKit processes immediately. On by default because a single
    /// desktop YouTube tab otherwise uses close to 1 GB of RAM.
    @Published var memorySaverEnabled: Bool {
        didSet { persist(memorySaverEnabled, key: Keys.memorySaverEnabled) }
    }
    @Published var autoCleanup: Bool {
        didSet { persist(autoCleanup, key: Keys.autoCleanup) }
    }
    @Published var cleanupInterval: CleanupInterval {
        didSet { UserDefaults.standard.set(cleanupInterval.rawValue, forKey: Keys.cleanupInterval) }
    }

    // Smart address bar
    @Published var searchEngine: SearchEngine {
        didSet { UserDefaults.standard.set(searchEngine.rawValue, forKey: Keys.searchEngine) }
    }
    @Published var searchSuggestionsEnabled: Bool {
        didSet { persist(searchSuggestionsEnabled, key: Keys.searchSuggestionsEnabled) }
    }

    // Layout
    @Published var browserLayout: BrowserLayout {
        didSet { UserDefaults.standard.set(browserLayout.rawValue, forKey: Keys.browserLayout) }
    }
    @Published var verticalSidebarCollapsed: Bool {
        didSet { persist(verticalSidebarCollapsed, key: Keys.verticalSidebarCollapsed) }
    }
    /// Frameless mode (Vertical tabs layout): hides the sidebar and toolbar
    /// until the pointer touches the left or top window edge.
    @Published var framelessMode: Bool {
        didSet { persist(framelessMode, key: Keys.framelessMode) }
    }

    private enum Keys {
        static let adBlocking = "browser.adBlockingEnabled"
        static let blockAds = "browser.blockAds"
        static let blockTracking = "browser.blockTracking"
        static let blockTrackingScripts = "browser.blockTrackingScripts"
        static let dnsProvider = "browser.dnsProvider"
        static let httpsFirst = "browser.httpsFirst"
        static let detailedTLSWarnings = "browser.detailedTLSWarnings"
        static let blockMixedContent = "browser.blockMixedContent"
        static let maliciousBlocking = "browser.maliciousBlockingEnabled"
        static let privateBrowsing = "browser.privateBrowsing"
        static let clearOnQuit = "browser.clearDataOnQuit"
        static let tabSleepEnabled = "browser.tabSleepEnabled"
        static let tabSleepDelay = "browser.tabSleepDelay"
        static let memorySaverEnabled = "browser.memorySaverEnabled"
        static let autoCleanup = "browser.autoCleanup"
        static let cleanupInterval = "browser.cleanupInterval"
        static let searchEngine = "browser.searchEngine"
        static let searchSuggestionsEnabled = "browser.searchSuggestionsEnabled"
        static let browserLayout = "browser.layout"
        static let verticalSidebarCollapsed = "browser.verticalSidebarCollapsed"
        static let framelessMode = "browser.framelessMode"
    }

    private init() {
        let defaults = UserDefaults.standard

        adBlockingEnabled = defaults.object(forKey: Keys.adBlocking) as? Bool ?? true
        blockAds = defaults.object(forKey: Keys.blockAds) as? Bool ?? true
        blockTracking = defaults.object(forKey: Keys.blockTracking) as? Bool ?? true
        blockTrackingScripts = defaults.object(forKey: Keys.blockTrackingScripts) as? Bool ?? true

        dnsProvider = DNSProvider(rawValue: defaults.string(forKey: Keys.dnsProvider) ?? "") ?? .system
        httpsFirst = defaults.object(forKey: Keys.httpsFirst) as? Bool ?? true
        detailedTLSWarnings = defaults.object(forKey: Keys.detailedTLSWarnings) as? Bool ?? true
        blockMixedContent = defaults.object(forKey: Keys.blockMixedContent) as? Bool ?? true
        maliciousBlockingEnabled = defaults.object(forKey: Keys.maliciousBlocking) as? Bool ?? true

        privateBrowsing = defaults.object(forKey: Keys.privateBrowsing) as? Bool ?? false
        clearDataOnQuit = defaults.object(forKey: Keys.clearOnQuit) as? Bool ?? false

        tabSleepEnabled = defaults.object(forKey: Keys.tabSleepEnabled) as? Bool ?? true
        tabSleepDelay = TabSleepDelay(rawValue: defaults.string(forKey: Keys.tabSleepDelay) ?? "") ?? .minute1

        memorySaverEnabled = defaults.object(forKey: Keys.memorySaverEnabled) as? Bool ?? true
        autoCleanup = defaults.object(forKey: Keys.autoCleanup) as? Bool ?? false
        cleanupInterval = CleanupInterval(rawValue: defaults.string(forKey: Keys.cleanupInterval) ?? "") ?? .daily

        searchEngine = SearchEngine(rawValue: defaults.string(forKey: Keys.searchEngine) ?? "") ?? .duckDuckGo
        searchSuggestionsEnabled = defaults.object(forKey: Keys.searchSuggestionsEnabled) as? Bool ?? true

        browserLayout = BrowserLayout(rawValue: defaults.string(forKey: Keys.browserLayout) ?? "") ?? .standard
        verticalSidebarCollapsed = defaults.object(forKey: Keys.verticalSidebarCollapsed) as? Bool ?? false
        framelessMode = defaults.object(forKey: Keys.framelessMode) as? Bool ?? true
    }

    private func persist(_ value: Bool, key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
