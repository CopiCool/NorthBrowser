import Foundation

// MARK: - Search engine

/// Search engines supported by the smart address bar. Each engine provides a
/// results URL and a public autocomplete endpoint (all return the OpenSearch
/// `[query, [suggestions]]` shape, so one parser covers them).
enum SearchEngine: String, CaseIterable, Identifiable {
    case duckDuckGo = "duckduckgo"
    case google
    case bing
    case brave

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .google: return "Google"
        case .bing: return "Bing"
        case .brave: return "Brave Search"
        }
    }

    var detail: String {
        switch self {
        case .duckDuckGo: return "Private search with DuckDuckGo autocomplete"
        case .google: return "Google web search with live suggestions"
        case .bing: return "Microsoft Bing search with live suggestions"
        case .brave: return "Independent Brave Search with live suggestions"
        }
    }

    func searchURL(for query: String) -> String {
        var components = URLComponents()
        components.scheme = "https"
        switch self {
        case .duckDuckGo:
            components.host = "duckduckgo.com"
            components.path = "/"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case .google:
            components.host = "www.google.com"
            components.path = "/search"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case .bing:
            components.host = "www.bing.com"
            components.path = "/search"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case .brave:
            components.host = "search.brave.com"
            components.path = "/search"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        }
        return components.url?.absoluteString ?? "https://duckduckgo.com/"
    }

    func suggestionsURL(for query: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        switch self {
        case .duckDuckGo:
            components.host = "duckduckgo.com"
            components.path = "/ac/"
            components.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "type", value: "list")
            ]
        case .google:
            components.host = "suggestqueries.google.com"
            components.path = "/complete/search"
            components.queryItems = [
                URLQueryItem(name: "client", value: "firefox"),
                URLQueryItem(name: "q", value: query)
            ]
        case .bing:
            components.host = "www.bing.com"
            components.path = "/osjson.aspx"
            components.queryItems = [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "market", value: "en-US")
            ]
        case .brave:
            components.host = "search.brave.com"
            components.path = "/api/suggest"
            components.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "source", value: "web")
            ]
        }
        return components.url
    }
}

// MARK: - SuggestionItem

struct SuggestionItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case search(String)
        case openURL(String)
    }

    let kind: Kind
    let title: String
    let hint: String

    var id: String {
        switch kind {
        case .search(let query): return "search:" + query
        case .openURL(let url): return "open:" + url
        }
    }

    var symbolName: String {
        switch kind {
        case .search: return "magnifyingglass"
        case .openURL: return "globe"
        }
    }
}

// MARK: - SuggestionService

/// Smart address-bar suggestions: direct URL detection, visited-URL matches
/// and live autocomplete from the selected search engine. Requests use an
/// ephemeral, memory-only URL session; the tab debounces and cancels in-flight
/// requests, and an NSCache avoids repeat lookups for identical prefixes.
final class SuggestionService {
    static let shared = SuggestionService()

    private final class CacheBox {
        let items: [SuggestionItem]
        init(_ items: [SuggestionItem]) { self.items = items }
    }

    private let session: URLSession
    private let cache = NSCache<NSString, CacheBox>()
    private var visitedURLs: Set<String> = []

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3.5
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpAdditionalHeaders = ["Accept": "application/json, text/javascript;q=0.9, */*;q=0.5"]
        session = URLSession(configuration: config)
        cache.countLimit = 120
    }

    /// Records a visited URL so it can be offered as an address-bar
    /// suggestion when the user starts typing its host.
    func record(urlString: String) {
        visitedURLs.insert(urlString)
    }

    /// URL suggestions from previously visited pages whose host matches the
    /// typed prefix (or whose full address contains the typed text).
    func localURLSuggestions(for prefix: String, limit: Int = 6) -> [SuggestionItem] {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lower = trimmed.lowercased()
        let matching = visitedURLs
            .filter { urlString in
                let address = urlString.lowercased()
                if address.hasPrefix(lower) || address.contains("://" + lower) { return true }
                guard let url = URL(string: urlString), let host = url.host else { return false }
                return host.lowercased().hasPrefix(lower)
            }
            .sorted { lhs, rhs in
                let lhost = URL(string: lhs)?.host?.lowercased() ?? lhs.lowercased()
                let rhost = URL(string: rhs)?.host?.lowercased() ?? rhs.lowercased()
                let lprefix = lhost.hasPrefix(lower)
                let rprefix = rhost.hasPrefix(lower)
                if lprefix != rprefix { return lprefix }
                return lhs.count < rhs.count
            }
        var seen = Set<String>()
        var items: [SuggestionItem] = []
        for urlString in matching {
            guard let url = URL(string: urlString), seen.insert(urlString).inserted else { continue }
            let display = URLClassifier.displayString(for: url)
            items.append(SuggestionItem(kind: .openURL(urlString), title: display, hint: "Open"))
            if items.count >= limit { break }
        }
        return items
    }

    /// Returns a direct-open row for detected URLs; for search queries returns
    /// the immediate search row, local visited-URL matches and (when enabled)
    /// live suggestions from the selected engine.
    func suggestions(for rawPrefix: String,
                     engine: SearchEngine = .duckDuckGo,
                     httpsFirst: Bool = true,
                     includeRemote: Bool = true,
                     limit: Int = 7) async -> [SuggestionItem] {
        let trimmed = rawPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        switch URLClassifier.classify(trimmed, httpsFirst: httpsFirst) {
        case .url(let url):
            // A complete address needs no network lookup — offer to open it,
            // followed by any other visited pages matching the same input.
            let display = URLClassifier.displayString(for: url)
            var items = [SuggestionItem(kind: .openURL(url.absoluteString), title: display, hint: "Open website")]
            let local = localURLSuggestions(for: trimmed, limit: limit)
            for item in local where item.kind != items[0].kind {
                items.append(item)
                if items.count >= limit { break }
            }
            return items
        case .blank, .invalid:
            return []
        case .search:
            break
        }

        let localSearch = SuggestionItem(
            kind: .search(trimmed),
            title: trimmed,
            hint: "Search \(engine.displayName)"
        )

        let cacheKey = "\(engine.rawValue)|\(includeRemote ? "remote" : "local")|\(trimmed.lowercased())" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return Array(cached.items.prefix(limit))
        }

        var items: [SuggestionItem] = [localSearch]
        var seen = Set<String>([localSearch.id, trimmed.lowercased()])

        for item in localURLSuggestions(for: trimmed, limit: limit) {
            if seen.contains(item.id) { continue }
            seen.insert(item.id)
            items.append(item)
            if items.count >= limit { break }
        }

        var phrases: [String] = []
        if includeRemote, items.count < limit, let url = engine.suggestionsURL(for: trimmed) {
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 North/1.1",
                             forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    phrases = Self.parseSuggestions(data)
                }
            } catch {
                // Offline or timed out: the local search row remains usable.
            }
        }

        if Task.isCancelled { return [localSearch] }

        for phrase in phrases {
            let cleaned = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            let key = cleaned.lowercased()
            if seen.contains(key) || seen.contains("search:" + cleaned) { continue }
            seen.insert(key)
            seen.insert("search:" + cleaned)
            items.append(SuggestionItem(kind: .search(cleaned), title: cleaned, hint: "Search"))
            if items.count >= limit { break }
        }

        let result = Array(items.prefix(limit))
        if includeRemote, !phrases.isEmpty {
            cache.setObject(CacheBox(result), forKey: cacheKey)
        }
        return result
    }

    /// Parses OpenSearch-style JSON payloads:
    /// `["query", ["suggestion", ...], ...]` and tolerant object variants.
    static func parseSuggestions(_ data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let array = object as? [Any], array.count >= 2, let values = array[1] as? [String] {
            return values
        }
        if let dict = object as? [String: Any] {
            if let values = dict["suggestions"] as? [String] { return values }
            if let values = dict["results"] as? [String] { return values }
            if let nested = dict["data"] as? [String: Any], let values = nested["suggestions"] as? [String] {
                return values
            }
        }
        return []
    }

    func clearCache() {
        cache.removeAllObjects()
    }
}
