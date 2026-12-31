import Foundation

// MARK: - Classification result

enum URLInput: Equatable {
    case url(URL)
    case search(String)
    case invalid(String)
    case blank
}

// MARK: - URLClassifier

/// Smart address-bar auto-detection: decides whether typed text is a website
/// address (explicit schemes, localhost, intranet hosts with ports, IP
/// addresses, bare domains and optional path/query) or a search query. Bare
/// host names are upgraded to HTTPS when HTTPS-first is enabled.
enum URLClassifier {

    static func classify(_ raw: String, httpsFirst: Bool = true) -> URLInput {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .blank }

        let lower = trimmed.lowercased()

        // about:blank is treated as the empty start page.
        if lower == "about:blank" { return .blank }

        // Explicit scheme, e.g. https://example.com (case-insensitive).
        if let range = trimmed.range(of: "://") {
            let scheme = trimmed[..<range.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else {
                return .invalid(trimmed)
            }
            // Whitespace inside the authority makes the URL invalid, not a search.
            let remainder = trimmed[range.upperBound...]
            let authority = remainder.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            if authority.isEmpty || authority.contains(where: { $0.isWhitespace }) {
                return .invalid(trimmed)
            }
            let normalized = scheme + String(trimmed[range.lowerBound...])
            guard let url = URL(string: normalized), let host = url.host, isValidHost(host) else {
                return .invalid(trimmed)
            }
            return .url(url)
        }

        // Anything containing whitespace is a search query.
        if trimmed.contains(where: { $0.isWhitespace }) {
            return .search(trimmed)
        }

        // Emails are searches, not websites.
        if trimmed.contains("@") {
            return .search(trimmed)
        }

        // localhost[:port][/path] — checked before scheme detection so
        // "localhost:3000" is treated as a host and port, not a scheme.
        if lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/") {
            if let url = URL(string: "http://" + trimmed), let host = url.host, isValidHost(host) {
                return .url(url)
            }
            return .invalid(trimmed)
        }

        // Single-label intranet host with an explicit port, e.g. "myserver:8080".
        if let colon = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colon])
            let rest = trimmed[trimmed.index(after: colon)...]
            let portPart = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            if !prefix.isEmpty,
               prefix.contains(where: { $0.isLetter }),
               isValidLabel(prefix),
               !portPart.isEmpty,
               portPart.allSatisfy({ $0.isNumber }),
               let port = Int(portPart), (1...65535).contains(port),
               let url = URL(string: "http://" + trimmed),
               let host = url.host, isValidHost(host) {
                return .url(url)
            }
        }

        // Scheme without slashes, e.g. mailto:, javascript:, data:
        if let colon = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colon])
            let hasDotOrSlash = prefix.contains(".") || prefix.contains("/")
            if !hasDotOrSlash, let first = prefix.first, first.isLetter,
               prefix.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" }) {
                return .invalid(trimmed)
            }
        }

        // A bare host with a valid public suffix (or an IP address), optional
        // port, path, query and fragment e.g. "example.com/path?q=1".
        let candidate = (httpsFirst ? "https://" : "http://") + trimmed
        guard let components = URLComponents(string: candidate),
              let host = components.host,
              !host.isEmpty,
              isValidPublicHost(host) else {
            return .search(trimmed)
        }
        guard let url = URL(string: candidate) else { return .invalid(trimmed) }
        return .url(url)
    }

    /// A URL string that the input would navigate to directly, or nil if the
    /// input is a search query / blank / invalid.
    static func directURLString(for raw: String, httpsFirst: Bool = true) -> String? {
        if case .url(let url) = classify(raw, httpsFirst: httpsFirst) {
            return url.absoluteString
        }
        return nil
    }

    // MARK: Host validation

    private static func isValidPublicHost(_ host: String) -> Bool {
        if isIPv4(host) || isIPv6(host) { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        guard let tld = labels.last, tld.count >= 2 else { return false }
        let tldString = String(tld)
        let isAlphaTLD = tldString.allSatisfy { $0.isLetter }
        let isPunycodeTLD = tldString.lowercased().hasPrefix("xn--") && tldString.count > 4
        guard isAlphaTLD || isPunycodeTLD else { return false }
        return labels.allSatisfy { isValidLabel(String($0)) }
    }

    private static func isValidHost(_ host: String) -> Bool {
        if isIPv4(host) || isIPv6(host) { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        return labels.allSatisfy { isValidLabel(String($0)) }
    }

    private static func isValidLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.count <= 63 else { return false }
        guard !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
        return label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let value = Int(part), value >= 0, value <= 255, String(value) == String(part) else { return false }
            return true
        }
    }

    private static func isIPv6(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard trimmed.contains(":") else { return false }
        var addr = in6_addr()
        return inet_pton(AF_INET6, trimmed, &addr) == 1
    }

    // MARK: Display

    /// Clean address-bar text: keeps the scheme (like the reference mock), which
    /// makes it clear whether a site is secure, and drops a lone trailing slash.
    static func displayString(for url: URL) -> String {
        var string = url.absoluteString
        if url.path == "/", url.query == nil, url.fragment == nil, string.hasSuffix("/") {
            string.removeLast()
        }
        return string
    }

    static func host(of raw: String) -> String? {
        guard let url = URL(string: raw) else { return nil }
        return url.host?.lowercased()
    }
}
