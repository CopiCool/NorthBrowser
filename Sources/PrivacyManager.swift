import Foundation
import WebKit
import Combine

extension Notification.Name {
    static let browserStorageDidChange = Notification.Name("browser.storageDidChange")
    static let browserRulesNeedReload = Notification.Name("browser.rulesNeedReload")
    static let browserMemoryPressure = Notification.Name("browser.memoryPressure")
}

// MARK: - WebKit async helpers

extension WKWebsiteDataStore {
    func mb_removeData(ofTypes types: Set<String>) async {
        await withCheckedContinuation { continuation in
            self.removeData(ofTypes: types, modifiedSince: .distantPast) {
                continuation.resume()
            }
        }
    }

    func mb_dataRecords(ofTypes types: Set<String>) async -> [WKWebsiteDataRecord] {
        await withCheckedContinuation { continuation in
            self.fetchDataRecords(ofTypes: types) { records in
                continuation.resume(returning: records)
            }
        }
    }
}

extension WKHTTPCookieStore {
    func mb_allCookies() async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            self.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }
}

// MARK: - PrivacyManager

/// All clearing operations use WebKit's data-store APIs for this app only.
/// Nothing outside the app's own container is touched.
@MainActor
final class PrivacyManager: ObservableObject {
    static let shared = PrivacyManager()

    enum ClearScope {
        case cache
        case cookies
        case websiteStorage
        case everything
    }

    /// WebKit cache types (safe to clear without signing the user out).
    static let cacheTypes: Set<String> = [
        WKWebsiteDataTypeDiskCache,
        WKWebsiteDataTypeMemoryCache,
        WKWebsiteDataTypeFetchCache
    ]

    static let cookieTypes: Set<String> = [WKWebsiteDataTypeCookies]

    /// Everything that is not a cookie or a cache.
    static var storageTypes: Set<String> {
        WKWebsiteDataStore.allWebsiteDataTypes()
            .subtracting(cookieTypes)
            .subtracting(cacheTypes)
    }

    @Published private(set) var isClearing = false
    @Published private(set) var lastClearedScope: ClearScope?
    @Published private(set) var lastClearedDate: Date?

    private init() {}

    /// A fresh non-persistent store for private sessions, or the shared
    /// persistent store for normal browsing.
    func makeWebsiteDataStore(private isPrivate: Bool) -> WKWebsiteDataStore {
        isPrivate ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore.default()
    }

    // MARK: Clearing

    func clear(_ scope: ClearScope, label: String? = nil) async {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }

        let store = WKWebsiteDataStore.default()
        switch scope {
        case .cache:
            await store.mb_removeData(ofTypes: Self.cacheTypes)
            URLCache.shared.removeAllCachedResponses()
        case .cookies:
            let cookies = await store.httpCookieStore.mb_allCookies()
            for cookie in cookies {
                await withCheckedContinuation { continuation in
                    store.httpCookieStore.delete(cookie) { continuation.resume() }
                }
            }
            await store.mb_removeData(ofTypes: Self.cookieTypes)
        case .websiteStorage:
            await store.mb_removeData(ofTypes: Self.storageTypes)
        case .everything:
            await store.mb_removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
            URLCache.shared.removeAllCachedResponses()
        }

        lastClearedScope = scope
        lastClearedDate = Date()
        NotificationCenter.default.post(name: .browserStorageDidChange, object: nil)
    }

    /// Called on memory pressure; frees only in-memory caches.
    func releaseMemoryCaches() async {
        URLCache.shared.removeAllCachedResponses()
        await WKWebsiteDataStore.default().mb_removeData(ofTypes: [WKWebsiteDataTypeMemoryCache])
    }

    /// Called during termination if "Clear data when quitting" is on.
    func clearPersistentDataForQuit() async {
        URLCache.shared.removeAllCachedResponses()
        await WKWebsiteDataStore.default().mb_removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
    }

    // MARK: Diagnostics

    func cookieCount() async -> Int {
        await WKWebsiteDataStore.default().httpCookieStore.mb_allCookies().count
    }
}
