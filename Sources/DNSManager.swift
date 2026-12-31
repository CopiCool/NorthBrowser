import Foundation
import Darwin

// MARK: - Providers

enum DNSProvider: String, CaseIterable, Identifiable {
    case system
    case cloudflare
    case google
    case adguard

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System DNS"
        case .cloudflare: return "Cloudflare (1.1.1.1)"
        case .google: return "Google Public DNS"
        case .adguard: return "AdGuard DNS"
        }
    }

    var shortLabel: String {
        switch self {
        case .system: return "System"
        case .cloudflare: return "Cloudflare"
        case .google: return "Google"
        case .adguard: return "AdGuard"
        }
    }

    var detail: String {
        switch self {
        case .system: return "Resolve with the macOS system resolver."
        case .cloudflare: return "Encrypted JSON lookup via cloudflare-dns.com."
        case .google: return "Encrypted JSON lookup via dns.google."
        case .adguard: return "Encrypted JSON lookup via dns.adguard-dns.com."
        }
    }

    var endpointHost: String? {
        switch self {
        case .system: return nil
        case .cloudflare: return "cloudflare-dns.com"
        case .google: return "dns.google"
        case .adguard: return "dns.adguard-dns.com"
        }
    }

    var endpointPath: String {
        switch self {
        case .cloudflare: return "/dns-query"
        case .google, .adguard: return "/resolve"
        case .system: return ""
        }
    }
}

// MARK: - Result & errors

struct DNSLookupResult: Equatable {
    let provider: DNSProvider
    let host: String
    let addresses: [String]
    let elapsedMilliseconds: Int
    let resolvedAt: Date
}

enum DNSError: LocalizedError {
    case invalidHost
    case noRecords
    case httpStatus(Int)
    case serverFailure(String)
    case systemFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "Enter a valid host name, such as example.com."
        case .noRecords:
            return "No A records were returned for this host."
        case .httpStatus(let code):
            return "The DNS service replied with HTTP \(code)."
        case .serverFailure(let message):
            return message
        case .systemFailure(let message):
            return message
        }
    }
}

// MARK: - DNSManager

/// Real DNS-over-HTTPS lookups for diagnostics and connectivity tests.
///
/// Note: macOS and WebKit do not expose a public per-app resolver hook, so
/// browsing traffic itself is always resolved by the system resolver. This
/// manager performs genuine DoH (or system) lookups with the selected provider
/// for the connection test and for checking how a domain resolves.
final class DNSManager {
    static let shared = DNSManager()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    /// Extracts a host from either a hostname or a pasted URL.
    static func normalizedHost(from input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if text.contains("://") {
            guard let host = URL(string: text)?.host else { return nil }
            text = host
        } else if text.contains("/") {
            text = String(text.split(separator: "/", maxSplits: 1).first ?? "")
        }
        if let portRange = text.range(of: ":", options: [], range: text.startIndex..<text.endIndex),
           !text.hasPrefix("[") {
            text = String(text[..<portRange.lowerBound])
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !text.isEmpty, text.count <= 253 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-._")
        guard text.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        guard !text.contains(".."), !text.hasPrefix("-"), !text.hasSuffix("-") else { return nil }
        return text
    }

    func lookup(host rawHost: String, provider: DNSProvider) async throws -> DNSLookupResult {
        guard let host = Self.normalizedHost(from: rawHost) else { throw DNSError.invalidHost }
        let started = Date()

        let addresses: [String]
        switch provider {
        case .system:
            addresses = try await resolveWithSystem(host: host)
        case .cloudflare, .google, .adguard:
            addresses = try await resolveWithDoH(host: host, provider: provider)
        }

        guard !addresses.isEmpty else { throw DNSError.noRecords }
        let elapsed = max(1, Int(Date().timeIntervalSince(started) * 1000))
        return DNSLookupResult(provider: provider, host: host, addresses: addresses,
                               elapsedMilliseconds: elapsed, resolvedAt: Date())
    }

    // MARK: DoH

    private func resolveWithDoH(host: String, provider: DNSProvider) async throws -> [String] {
        guard let endpointHost = provider.endpointHost else { throw DNSError.invalidHost }
        var components = URLComponents()
        components.scheme = "https"
        components.host = endpointHost
        components.path = provider.endpointPath
        components.queryItems = [
            URLQueryItem(name: "name", value: host),
            URLQueryItem(name: "type", value: "A")
        ]
        guard let url = components.url else { throw DNSError.invalidHost }

        var request = URLRequest(url: url)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        request.setValue("MinimalBrowser/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DNSError.httpStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DNSError.serverFailure("The DNS response could not be read.")
        }
        let status = (json["Status"] as? Int) ?? -1
        if status == 3 { throw DNSError.noRecords }
        if status != 0 {
            throw DNSError.serverFailure("The DNS server returned status \(status).")
        }
        guard let answers = json["Answer"] as? [[String: Any]] else { throw DNSError.noRecords }
        var addresses: [String] = []
        for answer in answers {
            guard (answer["type"] as? Int) == 1, let value = answer["data"] as? String else { continue }
            if !addresses.contains(value) { addresses.append(value) }
        }
        return addresses
    }

    // MARK: System resolver

    private func resolveWithSystem(host: String) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var hints = addrinfo(
                    ai_flags: 0,
                    ai_family: AF_UNSPEC,
                    ai_socktype: SOCK_STREAM,
                    ai_protocol: IPPROTO_TCP,
                    ai_addrlen: 0,
                    ai_canonname: nil,
                    ai_addr: nil,
                    ai_next: nil
                )
                var result: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, nil, &hints, &result)
                guard status == 0, let first = result else {
                    let message = String(cString: gai_strerror(status))
                    continuation.resume(throwing: DNSError.systemFailure(message))
                    return
                }
                defer { freeaddrinfo(first) }

                var addresses: [String] = []
                var pointer: UnsafeMutablePointer<addrinfo>? = first
                while let current = pointer {
                    if let address = current.pointee.ai_addr {
                        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        let length = socklen_t(current.pointee.ai_addrlen)
                        if getnameinfo(address, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let value = String(cString: buffer)
                            if !addresses.contains(value) { addresses.append(value) }
                        }
                    }
                    pointer = current.pointee.ai_next
                }
                continuation.resume(returning: addresses)
            }
        }
    }
}
