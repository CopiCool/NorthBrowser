import Foundation
import WebKit
import Combine

// MARK: - Domain lists

struct ContentBlockerDomainLists {
    let ads: [String]
    let tracking: [String]
    let trackingScripts: [String]

    static func loadFromBundle() -> ContentBlockerDomainLists {
        ContentBlockerDomainLists(
            ads: load(name: "ad-domains", fallback: ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "adnxs.com", "criteo.com", "taboola.com", "outbrain.com", "amazon-adsystem.com"]),
            tracking: load(name: "tracking-domains", fallback: ["google-analytics.com", "scorecardresearch.com", "hotjar.com", "mixpanel.com", "segment.io", "amplitude.com"]),
            trackingScripts: load(name: "tracking-script-domains", fallback: ["googletagmanager.com", "google-analytics.com", "connect.facebook.net", "static.hotjar.com", "bat.bing.com"])
        )
    }

    private static func load(name: String, fallback: [String]) -> [String] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return fallback
        }
        var seen = Set<String>()
        var result: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let hash = line.firstIndex(of: "#") {
                line = String(line[..<hash]).trimmingCharacters(in: .whitespaces)
            }
            // Accept plain domains; tolerate hosts-file style "0.0.0.0 domain".
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            let candidate = tokens.last.map(String.init) ?? line
            guard candidate.contains("."), candidate.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }),
                  !candidate.hasPrefix("."), !candidate.hasSuffix(".") else { continue }
            if seen.insert(candidate).inserted { result.append(candidate) }
        }
        return result.isEmpty ? fallback : result
    }
}

// MARK: - ContentBlocker

/// Compiles real `WKContentRuleList` rules for WebKit. Rules are rebuilt when
/// settings change, applied to the active web view's user-content controller,
/// and the page is reloaded by the browser controller so the new rules take
/// effect immediately.
@MainActor
final class ContentBlocker: ObservableObject {
    static let shared = ContentBlocker()

    struct Counts: Equatable {
        var ads = 0
        var tracking = 0
        var trackingScripts = 0
        var threats = 0
        var total = 0
    }

    // Published state for the Settings UI
    @Published private(set) var isActive = false
    @Published private(set) var counts = Counts()
    @Published private(set) var isUpdating = false
    @Published private(set) var statusMessage = "Preparing rules…"
    @Published private(set) var lastError: String?
    @Published private(set) var lastUpdated: Date?

    /// Called after a settings/threat change has been applied and the current
    /// page should be reloaded to pick up the new rules.
    var onRulesApplied: (() -> Void)?

    private let controllers = NSHashTable<WKUserContentController>.weakObjects()
    private var activeList: WKContentRuleList?
    private var activeSignature: String?
    private var lists = ContentBlockerDomainLists.loadFromBundle()
    private var workTask: Task<Void, Never>?
    private var runCounter = 0

    private let lastUpdatedKey = "browser.contentRulesLastUpdated"

    private init() {
        if let date = UserDefaults.standard.object(forKey: lastUpdatedKey) as? Date {
            lastUpdated = date
        }
    }

    // MARK: Public actions

    /// Attach to a newly created WKWebView's user-content controller. If rules
    /// are already compiled they are added synchronously before the first load.
    func attach(to controller: WKUserContentController) {
        controllers.add(controller)
        if let list = activeList, hasRules {
            controller.add(list)
        }
        // If nothing has been prepared yet, prepare now without reloading.
        if activeSignature == nil {
            scheduleApply(forceCompile: false, reload: false, debounce: false)
        }
    }

    /// Call after any ad-blocking toggle changes.
    func settingsDidChange() {
        scheduleApply(forceCompile: false, reload: true, debounce: true)
    }

    /// Call after the threat filter's domain set changes.
    func threatDomainsDidChange() {
        scheduleApply(forceCompile: false, reload: true, debounce: false)
    }

    /// User pressed "Update rules": reload rule definitions from the bundle,
    /// force recompilation and apply to the current page.
    func updateRules() {
        lists = ContentBlockerDomainLists.loadFromBundle()
        scheduleApply(forceCompile: true, reload: true, debounce: false)
    }

    /// Re-reads settings at launch so the first web view can attach instantly.
    func prepareAtLaunch() {
        scheduleApply(forceCompile: false, reload: false, debounce: false)
    }

    // MARK: Applying

    private var hasRules: Bool { (activeSignature != nil) }

    private func scheduleApply(forceCompile: Bool, reload: Bool, debounce: Bool) {
        runCounter += 1
        let runID = runCounter
        workTask?.cancel()
        let capturedLists = lists
        workTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            guard !Task.isCancelled else { return }
            await self?.apply(lists: capturedLists, forceCompile: forceCompile, reload: reload, runID: runID)
        }
    }

    private func removeActiveListFromControllers() {
        guard let old = activeList else { return }
        for controller in controllers.allObjects {
            controller.remove(old)
        }
    }

    private func apply(lists: ContentBlockerDomainLists, forceCompile: Bool, reload: Bool, runID: Int) async {
        let desired = buildRules(lists: lists)
        let desiredSignature = desired.json.map(Self.fnv1a) ?? "off"

        if !forceCompile, desiredSignature == activeSignature {
            // Already compiled and applied. Nothing to do (and no need to reload).
            updateIdleStatus(counts: desired.counts)
            return
        }

        guard let json = desired.json else {
            // All protection disabled (or no rules).
            removeActiveListFromControllers()
            activeList = nil
            activeSignature = nil
            counts = desired.counts
            isActive = false
            isUpdating = false
            lastError = nil
            statusMessage = "Ad blocking is off"
            if reload { onRulesApplied?() }
            return
        }

        isUpdating = true
        lastError = nil
        statusMessage = "Compiling \(desired.counts.total) rules…"

        let identifier = "minimalbrowser.rules.v3." + desiredSignature + (forceCompile ? ".r\(runID)" : "")
        guard let store = WKContentRuleListStore.default() else {
            guard runID == runCounter else { return }
            isUpdating = false
            lastError = "WebKit's content rule list store is unavailable."
            statusMessage = "Couldn’t apply content rules"
            return
        }
        var compiled: WKContentRuleList?

        if !forceCompile {
            let existing: WKContentRuleList? = try? await store.contentRuleList(forIdentifier: identifier)
            compiled = existing
        }
        if compiled == nil {
            do {
                let list: WKContentRuleList? = try await store.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: json
                )
                compiled = list
            } catch {
                guard runID == runCounter else { return }
                isUpdating = false
                lastError = Self.describeCompileError(error)
                statusMessage = "Couldn’t apply content rules"
                return
            }
        }

        guard runID == runCounter, !Task.isCancelled else { return }
        guard let list = compiled else {
            isUpdating = false
            lastError = "WebKit didn’t return a compiled rule list."
            statusMessage = "Couldn’t apply content rules"
            return
        }

        removeActiveListFromControllers()
        activeList = list
        activeSignature = desiredSignature
        for controller in controllers.allObjects {
            controller.add(list)
        }

        counts = desired.counts
        isActive = true
        isUpdating = false
        updateIdleStatus(counts: desired.counts)

        let now = Date()
        if forceCompile || lastUpdated == nil {
            lastUpdated = now
            UserDefaults.standard.set(now, forKey: lastUpdatedKey)
        }

        if reload {
            // Let WebKit finish committing the rule list before reloading.
            onRulesApplied?()
        }
    }

    private func updateIdleStatus(counts: Counts) {
        let settings = SettingsStore.shared
        if settings.adBlockingEnabled {
            statusMessage = "Active · \(counts.total) rules"
        } else if counts.threats > 0 {
            statusMessage = "Ad blocking off · threat filter active (\(counts.threats) rules)"
        } else {
            statusMessage = "Ad blocking is off"
        }
    }

    private static func describeCompileError(_ error: Error) -> String {
        let ns = error as NSError
        if let description = ns.userInfo[NSLocalizedDescriptionKey] as? String, !description.isEmpty {
            return description
        }
        return ns.localizedDescription
    }

    // MARK: Rule generation

    private struct BuiltRules {
        let json: String?
        let counts: Counts
    }

    private static let allResourceTypes = ["image", "style-sheet", "script", "font", "media", "raw", "svg-document", "popup"]
    private static let nonScriptResourceTypes = ["image", "style-sheet", "font", "media", "raw", "svg-document"]

    private func buildRules(lists: ContentBlockerDomainLists) -> BuiltRules {
        let settings = SettingsStore.shared
        var rules: [[String: Any]] = []
        var counts = Counts()

        func escapedDomain(_ domain: String) -> String {
            domain.replacingOccurrences(of: ".", with: "\\.")
        }

        func append(domain: String, prefix: String, resourceTypes: [String]?, bucket: inout Int) {
            let index = bucket
            bucket += 1
            var trigger: [String: Any] = [
                "url-filter": "^https?://([^/]+\\.)?" + escapedDomain(domain) + "(:[0-9]+)?/"
            ]
            if let resourceTypes {
                trigger["resource-type"] = resourceTypes
            }
            rules.append([
                "id": "\(prefix)-\(index)",
                "priority": 1,
                "action": ["type": "block"],
                "trigger": trigger
            ])
        }

        if settings.adBlockingEnabled {
            if settings.blockAds {
                for domain in lists.ads {
                    append(domain: domain, prefix: "ad", resourceTypes: Self.allResourceTypes, bucket: &counts.ads)
                }
            }
            if settings.blockTracking {
                for domain in lists.tracking {
                    append(domain: domain, prefix: "trk", resourceTypes: Self.nonScriptResourceTypes, bucket: &counts.tracking)
                }
            }
            if settings.blockTrackingScripts {
                for domain in lists.trackingScripts {
                    append(domain: domain, prefix: "scr", resourceTypes: ["script"], bucket: &counts.trackingScripts)
                }
            }
        }

        if settings.maliciousBlockingEnabled {
            let threatDomains = SecurityManager.shared.domainsForContentBlocking()
            for domain in threatDomains {
                // No resource-type restriction: block documents, frames and
                // subresources from known malicious/phishing hosts.
                append(domain: domain, prefix: "threat", resourceTypes: nil, bucket: &counts.threats)
            }
        }

        counts.total = rules.count
        guard !rules.isEmpty else { return BuiltRules(json: nil, counts: counts) }
        guard let data = try? JSONSerialization.data(withJSONObject: rules,
                                                     options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return BuiltRules(json: nil, counts: counts)
        }
        return BuiltRules(json: json, counts: counts)
    }

    private static func fnv1a(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
