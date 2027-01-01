import Foundation
import AppKit
import WebKit
import Combine
import Darwin

// MARK: - Models

struct MemorySnapshot: Equatable, Sendable {
    var appBytes: UInt64 = 0
    var webContentBytes: UInt64 = 0
    var gpuBytes: UInt64 = 0
    var networkingBytes: UInt64 = 0
    var otherHelperBytes: UInt64 = 0
    var webContentProcessCount: Int = 0
    var webKitMeasured: Bool = false
    var physicalBytes: UInt64 = 0

    var webKitHelperBytes: UInt64 {
        gpuBytes + networkingBytes + otherHelperBytes
    }

    var totalBrowserBytes: UInt64 {
        appBytes + (webKitMeasured ? webContentBytes + webKitHelperBytes : 0)
    }
}

struct StorageSnapshot: Equatable, Sendable {
    var cacheBytes: UInt64 = 0
    var websiteDataBytes: UInt64 = 0
    var siteCount: Int = 0
    var cookieCount: Int = 0
    var diskCacheBytes: UInt64 = 0
}

enum TabMemoryStatus: String, Sendable {
    case active = "Active"
    case background = "Background"
    case loading = "Loading"
    case playingMedia = "Playing media"
    case suspended = "Suspended"
    case blank = "Blank"
}

/// One row in the lightweight task manager. Values are real OS measurements;
/// `footprintBytes` is nil when there is no live renderer to measure (a blank
/// or suspended tab) or when WebKit does not expose a process identifier.
struct TabMemorySnapshot: Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let host: String
    let isPrivate: Bool
    let status: TabMemoryStatus
    let processIdentifier: Int32?
    let footprintBytes: UInt64?
    let canSuspend: Bool
}

enum MemoryPressureLevel: String {
    case normal = "Normal"
    case warning = "Warning handled"
    case critical = "Critical handled"
}

// MARK: - MemoryManager

/// Observes memory pressure and automatic-cleanup preferences, measures this
/// process and its WebKit helpers, and exposes storage statistics. It never
/// runs a background timer unless automatic cleanup is enabled, and it never
/// polls while the Settings window is closed.
@MainActor
final class MemoryManager: ObservableObject {
    static let shared = MemoryManager()

    @Published private(set) var snapshot = MemorySnapshot()
    @Published private(set) var tabSnapshots: [TabMemorySnapshot] = []
    @Published private(set) var storage = StorageSnapshot()
    @Published private(set) var pressureLevel: MemoryPressureLevel = .normal
    @Published private(set) var pressureEventsHandled: Int = 0
    @Published private(set) var processTerminationsRecovered: Int = 0
    @Published private(set) var lastCleanup: Date?
    @Published private(set) var nextCleanup: Date?
    @Published private(set) var isCleaning = false
    @Published private(set) var lastCleanupWasAutomatic = false
    @Published private(set) var lastMemoryRefresh: Date?

    private var pressureSource: DispatchSourceMemoryPressure?
    private var cleanupTimer: DispatchSourceTimer?
    private var cancellables = Set<AnyCancellable>()
    private var started = false

    private let lastCleanupKey = "browser.lastAutoCleanup"

    private struct TabDescriptor: Sendable {
        let id: UUID
        let title: String
        let host: String
        let isPrivate: Bool
        let status: TabMemoryStatus
        let processIdentifier: Int32?
        let canSuspend: Bool
    }

    private init() {}

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true

        if let timestamp = UserDefaults.standard.object(forKey: lastCleanupKey) as? Date {
            lastCleanup = timestamp
        }

        startPressureMonitoring()
        observeSettings()
        rescheduleAutomaticCleanup()
    }

    // MARK: Memory pressure

    private func startPressureMonitoring() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let critical = self.pressureSource?.data.contains(.critical) ?? false
            Task { @MainActor [weak self] in
                self?.handleMemoryPressure(critical: critical)
            }
        }
        pressureSource = source
        source.resume()
    }

    private func handleMemoryPressure(critical: Bool) {
        pressureLevel = critical ? .critical : .warning
        pressureEventsHandled += 1

        SuggestionService.shared.clearCache()
        NotificationCenter.default.post(name: .browserMemoryPressure, object: nil, userInfo: ["critical": critical])

        Task { [weak self] in
            // Free only in-memory caches; never wipe cookies or sign the user out.
            await PrivacyManager.shared.releaseMemoryCaches()
            await self?.refreshMemorySnapshot(
                tabs: BrowserController.shared.tabs,
                activeTabID: BrowserController.shared.activeTabID
            )
        }
    }

    // MARK: Automatic cache cleanup

    private func observeSettings() {
        let store = SettingsStore.shared
        store.$autoCleanup
            .dropFirst()
            .sink { [weak self] _ in self?.rescheduleAutomaticCleanup() }
            .store(in: &cancellables)
        store.$cleanupInterval
            .dropFirst()
            .sink { [weak self] _ in self?.rescheduleAutomaticCleanup() }
            .store(in: &cancellables)
    }

    func rescheduleAutomaticCleanup() {
        cleanupTimer?.cancel()
        cleanupTimer = nil
        nextCleanup = nil

        let store = SettingsStore.shared
        guard store.autoCleanup else { return }

        let interval = store.cleanupInterval.seconds
        let now = Date()
        var delay: TimeInterval

        if let last = lastCleanup {
            let due = last.addingTimeInterval(interval)
            delay = max(15, due.timeIntervalSince(now))
            if due.timeIntervalSince(now) > interval { delay = interval }
        } else {
            delay = interval
        }

        nextCleanup = now.addingTimeInterval(delay)

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + delay, leeway: .seconds(min(30, max(5, Int(interval * 0.05)))))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                await self?.runAutomaticCleanupIfIdle()
            }
        }
        cleanupTimer = timer
        timer.resume()
    }

    private func runAutomaticCleanupIfIdle() async {
        guard SettingsStore.shared.autoCleanup else { return }
        // Never clear caches while a page is actively loading.
        if BrowserController.shared.isLoading {
            cleanupTimer?.cancel()
            let retry = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            retry.schedule(deadline: .now() + 45, leeway: .seconds(5))
            retry.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in await self?.runAutomaticCleanupIfIdle() }
            }
            cleanupTimer = retry
            retry.resume()
            nextCleanup = Date().addingTimeInterval(45)
            return
        }

        isCleaning = true
        lastCleanupWasAutomatic = true
        await PrivacyManager.shared.clear(.cache)
        isCleaning = false
        lastCleanup = Date()
        UserDefaults.standard.set(lastCleanup, forKey: lastCleanupKey)
        await refreshStorage()
        await refreshMemorySnapshot(
            tabs: BrowserController.shared.tabs,
            activeTabID: BrowserController.shared.activeTabID
        )
        rescheduleAutomaticCleanup()
    }

    // MARK: Measurements

    /// Scans process footprints off the main thread, then publishes the
    /// aggregate snapshot plus one real per-tab row for each open tab. Passing
    /// no tabs updates only the aggregate (for panes that do not show tasks).
    func refreshMemorySnapshot(tabs: [BrowserTab] = [], activeTabID: UUID? = nil) async {
        let descriptors: [TabDescriptor] = tabs.map { tab in
            let status: TabMemoryStatus
            if tab.isSleeping {
                status = .suspended
            } else if tab.webView == nil {
                status = .blank
            } else if tab.id == activeTabID {
                status = .active
            } else if tab.isLoading {
                status = .loading
            } else if tab.isPlayingAudio {
                status = .playingMedia
            } else {
                status = .background
            }

            let address = tab.currentURL ?? (tab.isSleeping ? URL(string: tab.urlText) : nil)
            let host = address?.host ?? tab.urlText
            let title = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let pid: Int32? = (status == .suspended || status == .blank) ? nil : tab.rendererProcessIdentifier
            let canSuspend = tab.id != activeTabID && tab.canSuspend

            return TabDescriptor(
                id: tab.id,
                title: title.isEmpty ? "New Tab" : title,
                host: host,
                isPrivate: tab.isPrivate,
                status: status,
                processIdentifier: pid,
                canSuspend: canSuspend
            )
        }

        let scan: MemoryIntrospection.ScanResult = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: MemoryIntrospection.scan())
            }
        }

        snapshot = scan.snapshot
        if !descriptors.isEmpty {
            tabSnapshots = descriptors.map { descriptor in
                let footprint: UInt64?
                if let pid = descriptor.processIdentifier, pid > 0 {
                    let bytes = scan.footprints[pid] ?? MemoryIntrospection.footprint(of: pid)
                    footprint = bytes > 0 ? bytes : nil
                } else {
                    footprint = nil
                }
                return TabMemorySnapshot(
                    id: descriptor.id,
                    title: descriptor.title,
                    host: descriptor.host,
                    isPrivate: descriptor.isPrivate,
                    status: descriptor.status,
                    processIdentifier: descriptor.processIdentifier,
                    footprintBytes: footprint,
                    canSuspend: descriptor.canSuspend
                )
            }
        }
        lastMemoryRefresh = Date()
    }

    func refreshStorage() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.mb_dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let cookies = await store.httpCookieStore.mb_allCookies()
        let sizes = await StorageIntrospection.sizes()
        storage = StorageSnapshot(
            cacheBytes: sizes.cacheBytes,
            websiteDataBytes: sizes.websiteDataBytes,
            siteCount: records.count,
            cookieCount: cookies.count,
            diskCacheBytes: sizes.cacheBytes
        )
    }

    /// Refreshes everything once; used when the Memory pane appears or after an action.
    func refreshAll(tabs: [BrowserTab] = [], activeTabID: UUID? = nil) async {
        await refreshMemorySnapshot(tabs: tabs, activeTabID: activeTabID)
        await refreshStorage()
    }

    func recordProcessTermination() {
        processTerminationsRecovered += 1
    }

    // MARK: Formatting helpers

    static func formatBytes(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        if value >= 1_073_741_824 {
            return String(format: "%.2f GB", value / 1_073_741_824)
        }
        if value >= 1_048_576 {
            return String(format: "%.1f MB", value / 1_048_576)
        }
        if value >= 1024 {
            return String(format: "%.0f KB", value / 1024)
        }
        return "\(bytes) B"
    }

    static func formatMemory(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        if mb >= 1024 { return String(format: "%.2f GB", mb / 1024) }
        return String(format: "%.1f MB", mb)
    }

    static func relativeTime(until date: Date?) -> String {
        guard let date else { return "Off" }
        let seconds = max(0, Int(date.timeIntervalSinceNow))
        if seconds < 60 { return "in less than a minute" }
        let minutes = seconds / 60
        if minutes < 60 { return "in \(minutes)m" }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        if hours < 24 { return remMinutes > 0 ? "in \(hours)h \(remMinutes)m" : "in \(hours)h" }
        let days = hours / 24
        let remHours = hours % 24
        return remHours > 0 ? "in \(days)d \(remHours)h" : "in \(days)d"
    }
}

// MARK: - Memory introspection

/// Measures `phys_footprint` for this process via `task_info`, and attributes
/// WebKit XPC helpers to this app using the system responsibility API when it
/// is available. No polling happens here — callers refresh explicitly.
enum MemoryIntrospection {
    private typealias ResponsibilityFunction = @convention(c) (Int32) -> Int32

    struct ScanResult: Sendable {
        let snapshot: MemorySnapshot
        let footprints: [Int32: UInt64]
    }

    private static let responsibility: ResponsibilityFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibilityFunction.self)
    }()

    static func scan() -> ScanResult {
        var result = MemorySnapshot()
        result.physicalBytes = ProcessInfo.processInfo.physicalMemory
        var footprints: [Int32: UInt64] = [:]

        let myPID = getpid()
        let appBytes = footprint(of: myPID)
        result.appBytes = appBytes
        footprints[myPID] = appBytes

        guard let responsibility else {
            return ScanResult(snapshot: result, footprints: footprints)
        }
        // Normally this app is its own responsible process. When it is launched
        // from a shell or test harness, macOS attributes it and its WebKit XPC
        // helpers to that parent instead, so accept that shared owner as well.
        let myOwner = responsibility(myPID)
        let byteCount = proc_listallpids(nil, 0)
        guard byteCount > 0 else {
            return ScanResult(snapshot: result, footprints: footprints)
        }

        var pids = [Int32](repeating: 0, count: Int(byteCount) + 64)
        let count = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<Int32>.size))
        }
        guard count > 0 else {
            return ScanResult(snapshot: result, footprints: footprints)
        }

        var webContent: UInt64 = 0
        var gpu: UInt64 = 0
        var networking: UInt64 = 0
        var otherHelpers: UInt64 = 0
        var webContentProcesses = 0
        var measured = false

        for index in 0..<Int(count) {
            let pid = pids[index]
            guard pid > 0, pid != myPID else { continue }
            let owner = responsibility(pid)
            let isOwned = owner == myPID || (myOwner > 0 && myOwner != myPID && owner == myOwner)
            guard isOwned else { continue }

            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
            guard pathLength > 0 else { continue }
            let path = String(cString: pathBuffer)

            guard path.contains("WebKit.framework") || path.contains("com.apple.WebKit") else { continue }
            let bytes = footprint(of: pid)
            footprints[pid] = bytes
            measured = true
            if path.contains("WebContent") {
                webContent += bytes
                webContentProcesses += 1
            } else if path.contains("WebKit.GPU") || path.contains("GPU.xpc") {
                gpu += bytes
            } else if path.contains("Networking") {
                networking += bytes
            } else {
                otherHelpers += bytes
            }
        }

        result.webContentBytes = webContent
        result.webContentProcessCount = webContentProcesses
        result.gpuBytes = gpu
        result.networkingBytes = networking
        result.otherHelperBytes = otherHelpers
        result.webKitMeasured = measured
        return ScanResult(snapshot: result, footprints: footprints)
    }

    static func footprint(of pid: pid_t) -> UInt64 {
        if pid == getpid() {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
                }
            }
            return result == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
        }

        // For other processes use proc_pid_rusage, which is permitted for
        // processes owned by the same user.
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        return status == 0 ? UInt64(usage.ri_phys_footprint) : 0
    }
}

// MARK: - Storage introspection

enum StorageIntrospection {
    struct Sizes: Sendable {
        let cacheBytes: UInt64
        let websiteDataBytes: UInt64
    }

    static func sizes() async -> Sizes {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let bundleID = Bundle.main.bundleIdentifier ?? "com.north.browser"
                let home = FileManager.default.homeDirectoryForCurrentUser
                let networkCache = home.appendingPathComponent("Library/Caches/\(bundleID)/WebKit/NetworkCache", isDirectory: true)
                let websiteData = home.appendingPathComponent("Library/WebKit/\(bundleID)/WebsiteData", isDirectory: true)
                let cache = directorySize(networkCache)
                let data = directorySize(websiteData)
                continuation.resume(returning: Sizes(cacheBytes: cache, websiteDataBytes: data))
            }
        }
    }

    private static func directorySize(_ url: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += UInt64(size)
        }
        return total
    }
}
