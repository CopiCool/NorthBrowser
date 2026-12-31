import Foundation
import WebKit
import Combine

// MARK: - SecurityManager

/// Maintains the malicious/phishing domain filter and security helpers.
///
/// The filter combines a bundled, human-maintainable domain list with an
/// optional refreshed phishing feed (OpenPhish public feed, cached locally).
/// Lookups check the host and each parent domain, so `login.bad.example` is
/// blocked when `bad.example` is listed.
@MainActor
final class SecurityManager: ObservableObject {
    static let shared = SecurityManager()

    @Published private(set) var domainCount: Int = 0
    @Published private(set) var cachedFeedCount: Int = 0
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isUpdating: Bool = false
    @Published private(set) var statusMessage: String = ""
    @Published private(set) var lastUpdateFailed: Bool = false

    private var domains: Set<String> = []
    private var bundledDomains: Set<String> = []
    private var cachedDomains: Set<String> = []

    private let feedURL = URL(string: "https://openphish.com/feed.txt")!
    private let session: URLSession
    private let cacheFileURL: URL

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "MinimalBrowser/1.0"]
        session = URLSession(configuration: config)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = support.appendingPathComponent("MinimalBrowser", isDirectory: true)
        cacheFileURL = folder.appendingPathComponent("threat-cache.json", isDirectory: false)

        loadDomains()
    }

    // MARK: Lookup

    func isMalicious(host: String) -> Bool {
        guard SettingsStore.shared.maliciousBlockingEnabled else { return false }
        let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalized.isEmpty else { return false }
        var labels = normalized.split(separator: ".").map(String.init)
        while labels.count >= 2 {
            if domains.contains(labels.joined(separator: ".")) { return true }
            labels.removeFirst()
        }
        return domains.contains(normalized)
    }

    /// Domains passed to the WebKit content blocker for resource/frame blocking.
    func domainsForContentBlocking() -> [String] {
        domains.sorted()
    }

    // MARK: Loading

    private func loadDomains() {
        bundledDomains = Self.loadBundledDomains()
        if let cached = loadCache() {
            cachedDomains = cached.domains
            lastUpdated = cached.updated
        }
        rebuildDomainSet()
        if cachedDomains.isEmpty {
            statusMessage = "\(domainCount) domains in built-in filter"
        } else {
            statusMessage = "\(domainCount) domains · feed cached"
        }
    }

    private func rebuildDomainSet() {
        domains = bundledDomains.union(cachedDomains)
        domainCount = domains.count
        cachedFeedCount = cachedDomains.count
    }

    private static func loadBundledDomains() -> Set<String> {
        var result: Set<String> = [
            "malware.testing.google.test",
            "phishing.testing.google.test",
            "testsafebrowsing.appspot.com",
            "malware.example",
            "phishing.example"
        ]
        guard let url = Bundle.main.url(forResource: "threat-domains", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return result
        }
        for host in parseHosts(from: text) {
            result.insert(host)
        }
        return result
    }

    // MARK: Feed update

    /// Downloads a fresh public phishing feed, validates it, caches it locally
    /// and rebuilds the WebKit content-blocking rules.
    func updateThreatFeed() async {
        guard !isUpdating else { return }
        isUpdating = true
        lastUpdateFailed = false
        statusMessage = "Updating threat filter…"
        defer { isUpdating = false }

        do {
            let (data, response) = try await session.data(from: feedURL)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw NSError(domain: "SecurityManager", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "The feed returned HTTP \(http.statusCode)."])
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw NSError(domain: "SecurityManager", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "The feed response wasn't readable text."])
            }
            let hosts = Self.parseHosts(from: text, limit: 5000)
            guard hosts.count >= 5 else {
                throw NSError(domain: "SecurityManager", code: -2,
                              userInfo: [NSLocalizedDescriptionKey: "The feed didn't contain enough valid entries."])
            }

            cachedDomains = Set(hosts)
            let now = Date()
            lastUpdated = now
            rebuildDomainSet()
            saveCache(ThreatCache(updated: now, domains: Array(cachedDomains).sorted()))
            statusMessage = "\(domainCount) domains · updated just now"
            ContentBlocker.shared.threatDomainsDidChange()
        } catch {
            lastUpdateFailed = true
            statusMessage = "Update failed — \(error.localizedDescription)"
        }
    }

    /// Parses either URL-per-line feeds (OpenPhish) or plain host lists.
    nonisolated static func parseHosts(from text: String, limit: Int = 10_000) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("!") || line.hasPrefix("//") { continue }
            // Inline comments
            if let hash = line.firstIndex(of: "#") {
                line = String(line[..<hash]).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }

            var host: String?
            if line.contains("://"), let parsed = URL(string: line)?.host {
                host = parsed
            } else {
                let token = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? line
                if token.contains("."), !token.contains("/") {
                    host = token
                } else if let parsed = URL(string: "http://" + token)?.host {
                    host = parsed
                }
            }

            guard var candidate = host?.lowercased() else { continue }
            candidate = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard candidate.contains("."), candidate.count <= 253 else { continue }
            // Skip IP literals and obviously malformed entries.
            if candidate.allSatisfy({ $0.isNumber || $0 == "." }) { continue }
            let validCharacters = candidate.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }
            guard validCharacters, !candidate.contains(".."), !candidate.hasPrefix("-"), !candidate.hasSuffix("-") else { continue }
            guard candidate.split(separator: ".").allSatisfy({ !$0.isEmpty && $0.count <= 63 }) else { continue }

            if seen.insert(candidate).inserted {
                result.append(candidate)
                if result.count >= limit { break }
            }
        }
        return result
    }

    // MARK: Cache

    private struct ThreatCache: Codable {
        let updated: Date
        let domains: [String]
    }

    private func loadCache() -> (updated: Date, domains: Set<String>)? {
        guard let data = try? Data(contentsOf: cacheFileURL),
              let cache = try? JSONDecoder().decode(ThreatCache.self, from: data) else { return nil }
        // Expire a cached feed after 30 days so old entries don't accumulate forever.
        let age = Date().timeIntervalSince(cache.updated)
        guard age >= 0, age < 30 * 24 * 60 * 60 else { return nil }
        let valid = cache.domains.filter { $0.contains(".") && $0.count <= 253 }
        guard !valid.isEmpty else { return nil }
        return (cache.updated, Set(valid))
    }

    private func saveCache(_ cache: ThreatCache) {
        do {
            try FileManager.default.createDirectory(at: cacheFileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cache)
            try data.write(to: cacheFileURL, options: .atomic)
        } catch {
            // Caching is best-effort; the in-memory filter still applies.
        }
    }

    // MARK: Security helpers

    /// A document-start script that asks WebKit to upgrade any HTTP subresource
    /// on an HTTPS page to HTTPS (blocking it if the upgrade fails). This backs
    /// up WebKit's native mixed-content protection.
    static func mixedContentScript() -> WKUserScript {
        let source = """
        (function () {
          try {
            if (location.protocol !== 'https:') { return; }
            if (window.__minimalBrowserMixedContentGuard) { return; }
            window.__minimalBrowserMixedContentGuard = true;
            var meta = document.createElement('meta');
            meta.httpEquiv = 'Content-Security-Policy';
            meta.content = 'upgrade-insecure-requests';
            (document.head || document.documentElement).appendChild(meta);
          } catch (e) {}
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    static func isCertificateError(_ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain else { return false }
        let certificateCodes: Set<Int> = [-1200, -1201, -1202, -1203, -1204, -1205, -1206]
        return certificateCodes.contains(error.code) || error.code == NSURLErrorAppTransportSecurityRequiresSecureConnection
    }

    static func isIgnorableNavigationError(_ error: NSError) -> Bool {
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return true }
        if error.domain == "WebKitErrorDomain" && (error.code == 102 || error.code == 101) { return true }
        return false
    }

    /// Human-friendly explanation for a navigation failure.
    static func friendlyFailure(for error: NSError) -> (title: String, message: String) {
        if isCertificateError(error) {
            return ("Secure connection failed",
                    "This site presented an invalid or untrusted TLS certificate, so the connection was blocked before any data was exchanged.")
        }
        guard error.domain == NSURLErrorDomain else {
            return ("This page couldn’t be opened", error.localizedDescription)
        }
        switch error.code {
        case NSURLErrorTimedOut:
            return ("The connection timed out", "The server took too long to respond. Check your connection and try again.")
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return ("Server not found", "We couldn’t find that server. Check the address for typos and try again.")
        case NSURLErrorNotConnectedToInternet:
            return ("You’re offline", "This page can’t be loaded because this Mac isn’t connected to the internet.")
        case NSURLErrorNetworkConnectionLost:
            return ("Connection interrupted", "The network connection was lost while loading this page.")
        case NSURLErrorHTTPTooManyRedirects:
            return ("Too many redirects", "This site redirected the request too many times, so loading was stopped.")
        case NSURLErrorUnsupportedURL:
            return ("Unsupported address", "This address uses a scheme that the browser can’t open.")
        case NSURLErrorRedirectToNonExistentLocation:
            return ("Broken redirect", "The site sent the request to an address that doesn’t exist.")
        case NSURLErrorCannotConnectToHost:
            return ("Can’t connect to server", "The server refused the connection or isn’t available right now.")
        default:
            return ("This page couldn’t be opened", error.localizedDescription)
        }
    }
}
