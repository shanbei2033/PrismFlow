import Foundation
import Network
import CryptoKit

// MARK: - Online Lookup Diagnostics Helper

public func onlineLookupFailure(
    status: Int?,
    parseFailed: Bool = false,
    transientFailure: Bool = false,
    noMatch: Bool = false
) -> OnlineLookupFailure {
    OnlineLookupFailure.classify(
        status: status,
        parseFailed: parseFailed,
        transientFailure: transientFailure,
        noMatch: noMatch
    )
}

public final class OnlineLookupDiagnostics: @unchecked Sendable {
    public static let shared = OnlineLookupDiagnostics()
    private let lock = NSLock()
    private var _sink: (@Sendable (OnlineLookupDiagnostic) -> Void)?
    private var recentLines: [String] = []
    private let maxRecentLines = 200

    public var sink: (@Sendable (OnlineLookupDiagnostic) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _sink
        }
        set {
            lock.lock()
            _sink = newValue
            lock.unlock()
        }
    }

    public func record(_ diagnostic: OnlineLookupDiagnostic) {
        let line = diagnostic.toSanitizedLine()
        lock.lock()
        let currentSink = _sink
        recentLines.append(line)
        if recentLines.count > maxRecentLines {
            recentLines.removeFirst(recentLines.count - maxRecentLines)
        }
        lock.unlock()
        currentSink?(diagnostic)
    }

    public func snapshotLogs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recentLines
    }

    public func clearLogs() {
        lock.lock()
        recentLines.removeAll()
        lock.unlock()
    }
}

// MARK: - Network Timeout Policy

public struct NetworkTimeoutBudget: Sendable, Equatable {
    public let connectMillis: Int
    public let readMillis: Int
    public let totalMillis: Int

    public init(connectMillis: Int, readMillis: Int, totalMillis: Int) {
        self.connectMillis = connectMillis
        self.readMillis = readMillis
        self.totalMillis = totalMillis
    }

    public static let metadataJSON = NetworkTimeoutBudget(connectMillis: 4_000, readMillis: 8_000, totalMillis: 12_000)
    public static let metadataImage = NetworkTimeoutBudget(connectMillis: 3_000, readMillis: 5_000, totalMillis: 8_000)
    public static let artistPortrait = NetworkTimeoutBudget(connectMillis: 3_000, readMillis: 5_000, totalMillis: 8_000)
    public static let lyrics = NetworkTimeoutBudget(connectMillis: 4_000, readMillis: 5_000, totalMillis: 8_000)
    public static let overseasLyrics = NetworkTimeoutBudget(connectMillis: 1_500, readMillis: 3_000, totalMillis: 4_500)
    public static let publicHome = NetworkTimeoutBudget(connectMillis: 9_000, readMillis: 12_000, totalMillis: 20_000)
    public static let hitsSchedule = NetworkTimeoutBudget(connectMillis: 8_500, readMillis: 11_000, totalMillis: 18_000)
    public static let publicSearch = NetworkTimeoutBudget(connectMillis: 1_000, readMillis: 1_400, totalMillis: 2_000)
    public static let audiusSearch = NetworkTimeoutBudget(connectMillis: 700, readMillis: 1_000, totalMillis: 1_400)
    public static let overseasPortrait = NetworkTimeoutBudget(connectMillis: 1_200, readMillis: 1_500, totalMillis: 2_200)
    public static let overseasMetadata = NetworkTimeoutBudget(connectMillis: 1_200, readMillis: 1_800, totalMillis: 2_500)
    public static let onlineResolve = NetworkTimeoutBudget(connectMillis: 3_500, readMillis: 5_500, totalMillis: 9_000)
    public static let directChinaAPI = NetworkTimeoutBudget(connectMillis: 1_600, readMillis: 2_400, totalMillis: 3_800)
    public static let directStreamProbe = NetworkTimeoutBudget(connectMillis: 1_100, readMillis: 1_500, totalMillis: 2_000)
}

public func isSlowOverseasHost(_ host: String) -> Bool {
    let lower = host.lowercased()
    return lower == "api.deezer.com" ||
        lower == "api.audius.co" ||
        lower == "audius.co" ||
        lower.hasSuffix(".audius.co") ||
        lower == "api.amll.dev" ||
        lower == "lrclib.net" ||
        lower == "2755337087.github.io" ||
        lower == "raw.githubusercontent.com" ||
        lower == "musicbrainz.org" ||
        lower == "theaudiodb.com" ||
        lower.hasSuffix(".theaudiodb.com") ||
        lower == "coverartarchive.org" ||
        lower.hasSuffix(".dzcdn.net")
}

public let artistPortraitLookupTimeoutMs: Int64 = 24_000
public let metadataCoverLookupTimeoutMs: Int64 = 24_000

public func monotonicMillis() -> Int64 {
    Int64(ProcessInfo.processInfo.systemUptime * 1_000.0)
}

public func wallMillis() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1_000.0)
}

public func remainingOperationTimeout(deadlineElapsedMs: Int64, nowElapsedMs: Int64) -> Int64? {
    let remaining = deadlineElapsedMs - nowElapsedMs
    return remaining > 0 ? remaining : nil
}

public func remainingReadTimeout(deadlineElapsedMs: Int64, nowElapsedMs: Int64, maximumReadMillis: Int) -> Int? {
    let remaining = deadlineElapsedMs - nowElapsedMs
    if remaining <= 0 { return nil }
    return max(1, Int(min(remaining, Int64(maximumReadMillis))))
}

public func remainingTimeoutBudget(
    base: NetworkTimeoutBudget,
    deadlineElapsedMs: Int64,
    nowElapsedMs: Int64
) -> NetworkTimeoutBudget? {
    let remaining = min(deadlineElapsedMs - nowElapsedMs, Int64(base.totalMillis))
    if remaining < 2 { return nil }
    let total = Int(remaining)
    let connect = min(base.connectMillis, max(1, total * base.connectMillis / max(1, base.totalMillis)))
    let read = min(base.readMillis, max(1, total - connect))
    return NetworkTimeoutBudget(connectMillis: connect, readMillis: read, totalMillis: total)
}

// MARK: - Retry-After Parsing

public func parseRetryAfterMilliseconds(_ value: String?, wallMilliseconds: Int64 = wallMillis()) -> Int64? {
    guard let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else {
        return nil
    }
    if clean.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
        guard let seconds = Int64(clean) else { return Int64.max }
        return seconds > Int64.max / 1_000 ? Int64.max : seconds * 1_000
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    for format in [
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEEE, dd-MMM-yy HH:mm:ss zzz",
        "EEE MMM d HH:mm:ss yyyy"
    ] {
        formatter.dateFormat = format
        if let date = formatter.date(from: clean) {
            let delta = Int64(date.timeIntervalSince1970 * 1_000.0) - wallMilliseconds
            return max(0, delta)
        }
    }
    return nil
}

// MARK: - Online Materials Policy

public enum OnlineMaterialsPolicy {
    private static let enabledKey = "prismflow.online_materials_enabled"
    private static let supplementalKey = "prismflow.supplemental_art_enabled"

    public static func isEnabled() -> Bool {
        if UserDefaults.standard.object(forKey: enabledKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    public static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
    }

    public static func isSupplementalArtEnabled() -> Bool {
        guard isEnabled() else { return false }
        if UserDefaults.standard.object(forKey: supplementalKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: supplementalKey)
    }

    public static func setSupplementalArtEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: supplementalKey)
    }
}

// MARK: - Connectivity & Network Quality (NWPathMonitor)

public enum NetworkQuality: String, Sendable, Equatable {
    case offline
    case constrained
    case cellular
    case wifiOrWired
}

public struct NetworkStatusSnapshot: Sendable, Equatable {
    public let isOnline: Bool
    public let isConstrained: Bool
    public let isExpensive: Bool
    public let quality: NetworkQuality

    public static let unknown = NetworkStatusSnapshot(
        isOnline: true,
        isConstrained: false,
        isExpensive: false,
        quality: .wifiOrWired
    )
}

public func canAttemptOnlineLookups(hasInternet: Bool, captivePortal: Bool = false) -> Bool {
    hasInternet && !captivePortal
}

public final class ConnectivityMonitor: @unchecked Sendable {
    public static let shared = ConnectivityMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "io.prismflow.connectivity", qos: .utility)
    private let lock = NSLock()
    private var started = false
    private var _snapshot: NetworkStatusSnapshot = .unknown
    private var observers: [UUID: @Sendable (NetworkStatusSnapshot) -> Void] = [:]

    public var snapshot: NetworkStatusSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return _snapshot
    }

    public var isOnline: Bool { snapshot.isOnline }
    public var isConstrained: Bool { snapshot.isConstrained }
    public var quality: NetworkQuality { snapshot.quality }

    public func start() {
        lock.lock()
        if started {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let online = path.status == .satisfied
            let constrained = path.isConstrained
            let expensive = path.isExpensive
            let quality: NetworkQuality
            if !online {
                quality = .offline
            } else if constrained {
                quality = .constrained
            } else if path.usesInterfaceType(.cellular) {
                quality = .cellular
            } else {
                quality = .wifiOrWired
            }
            let next = NetworkStatusSnapshot(
                isOnline: online,
                isConstrained: constrained,
                isExpensive: expensive,
                quality: quality
            )
            self.lock.lock()
            let changed = self._snapshot != next
            self._snapshot = next
            let callbacks = Array(self.observers.values)
            self.lock.unlock()
            if changed {
                for callback in callbacks {
                    callback(next)
                }
            }
        }
        monitor.start(queue: queue)
    }

    @discardableResult
    public func addObserver(_ observer: @escaping @Sendable (NetworkStatusSnapshot) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        observers[id] = observer
        let current = _snapshot
        lock.unlock()
        observer(current)
        return id
    }

    public func removeObserver(_ id: UUID) {
        lock.lock()
        observers.removeValue(forKey: id)
        lock.unlock()
    }

    /// Mirrors Android NativeConnectivity.resolveInitialAvailability() with bounded short polling on cold start.
    public func resolveInitialAvailability() async -> Bool {
        start()
        if isOnline { return true }
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 180_000_000)
            if isOnline { return true }
        }
        return isOnline
    }
}

// MARK: - Per-Host Circuit Breaker & Source Priority Ranker

public actor HostCircuitBreaker {
    private struct State {
        var consecutiveFailures: Int = 0
        var openUntilMs: Int64 = 0
        var lastLatencyMs: Int64 = 0
    }

    private var hosts: [String: State] = [:]
    private let failureThreshold: Int
    private let baseCooldownMs: Int64
    private let maxCooldownMs: Int64
    private let clock: @Sendable () -> Int64

    public init(
        failureThreshold: Int = 2,
        baseCooldownMs: Int64 = 90_000,
        maxCooldownMs: Int64 = 300_000,
        clock: @escaping @Sendable () -> Int64 = { monotonicMillis() }
    ) {
        self.failureThreshold = max(1, failureThreshold)
        self.baseCooldownMs = baseCooldownMs
        self.maxCooldownMs = maxCooldownMs
        self.clock = clock
    }

    public func isDegraded(host: String) -> Bool {
        let key = host.lowercased()
        guard let state = hosts[key] else { return false }
        return state.openUntilMs > clock()
    }

    public func recordSuccess(host: String, elapsedMs: Int64 = 0) {
        let key = host.lowercased()
        hosts[key] = State(consecutiveFailures: 0, openUntilMs: 0, lastLatencyMs: elapsedMs)
    }

    public func recordTransientFailure(host: String, retryAfterMs: Int64? = nil) {
        let key = host.lowercased()
        let now = clock()
        var state = hosts[key] ?? State()
        state.consecutiveFailures += 1
        // Slow/geo-blocked overseas hosts trip into cooldown on the very first timeout/failure so they never stall China UX.
        let effectiveThreshold = isSlowOverseasHost(key) ? 1 : failureThreshold
        if let retryAfterMs, retryAfterMs > 0 {
            let clamped = min(retryAfterMs, maxCooldownMs)
            state.openUntilMs = max(state.openUntilMs, now + clamped)
        } else if state.consecutiveFailures >= effectiveThreshold {
            let exponent = min(state.consecutiveFailures - effectiveThreshold, 4)
            let base = isSlowOverseasHost(key) ? max(baseCooldownMs, 180_000) : baseCooldownMs
            let cooldown = min(base << exponent, maxCooldownMs)
            state.openUntilMs = max(state.openUntilMs, now + cooldown)
        }
        hosts[key] = state
    }

    public func resetAll() {
        hosts.removeAll()
    }

    public func reset(host: String) {
        hosts.removeValue(forKey: host.lowercased())
    }
}

/// Port of desktop PrismWave SourcePriority.cs: EWMA latency + exponential cooldown with post-backoff trial.
public final class SourcePriorityRanker: @unchecked Sendable {
    private struct Sample {
        let milliseconds: Double?
        let failures: Int
        let updatedAtMs: Int64
        let retryAtMs: Int64?
    }

    private let lock = NSLock()
    private var samples: [String: Sample] = [:]
    private let clock: @Sendable () -> Int64
    private let freshnessWindowMs: Int64 = 5 * 60_000

    public init(clock: @escaping @Sendable () -> Int64 = { monotonicMillis() }) {
        self.clock = clock
    }

    public func ready(_ key: String, milliseconds: Double) {
        lock.lock()
        defer { lock.unlock() }
        let prev = samples[key]?.milliseconds
        let latency = prev.map { $0 * 0.65 + milliseconds * 0.35 } ?? milliseconds
        samples[key] = Sample(milliseconds: latency, failures: 0, updatedAtMs: clock(), retryAtMs: nil)
    }

    public func failed(_ key: String, threshold: Int = 2) {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        let prev = samples[key]
        if let retry = prev?.retryAtMs, retry > now { return }
        let failures: Int
        if let prev, now - prev.updatedAtMs <= freshnessWindowMs {
            failures = min(5, prev.failures + 1)
        } else {
            failures = 1
        }
        let retryAt: Int64?
        if failures < threshold {
            retryAt = nil
        } else {
            let seconds = Int64(5 << min(failures - threshold, 4))
            retryAt = now + seconds * 1_000
        }
        samples[key] = Sample(milliseconds: prev?.milliseconds, failures: failures, updatedAtMs: now, retryAtMs: retryAt)
    }

    /// Lower is better. Cooled route returns -1 after backoff expires (for a trial), or .infinity during backoff.
    public func rank(_ key: String) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        guard let sample = samples[key], now - sample.updatedAtMs <= freshnessWindowMs else {
            return 1500
        }
        if let retryAt = sample.retryAtMs {
            return retryAt > now ? Double.infinity : -1
        }
        if sample.failures > 0 { return 15_000 }
        return sample.milliseconds ?? 1500
    }

    public func reset(_ key: String) {
        lock.lock()
        samples.removeValue(forKey: key)
        lock.unlock()
    }

    public func resetAll() {
        lock.lock()
        samples.removeAll()
        lock.unlock()
    }
}

// MARK: - Stale-While-Revalidate Disk Response Cache

public actor DiskResponseCache {
    private struct Metadata: Codable {
        let savedAtWallMs: Int64
        let ttlMs: Int64
        let etag: String?
        let contentType: String?
    }

    public struct Entry: Sendable {
        public let data: Data
        public let etag: String?
        public let contentType: String?
        public let isFresh: Bool
    }

    private let directory: URL
    private let maxBytes: Int64
    private let maxFiles: Int

    public init(
        subdirectory: String = "prismflow-net-cache-v1",
        maxBytes: Int64 = 32 * 1024 * 1024,
        maxFiles: Int = 512,
        baseDirectory: URL? = nil
    ) {
        let base = baseDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = base.appendingPathComponent(subdirectory, isDirectory: true)
        self.maxBytes = maxBytes
        self.maxFiles = maxFiles
    }

    public func read(key: String, nowWallMs: Int64 = wallMillis()) -> Entry? {
        let hash = sha256Hex(key)
        let dataURL = directory.appendingPathComponent("\(hash).bin")
        let metaURL = directory.appendingPathComponent("\(hash).meta.json")
        guard let metaData = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(Metadata.self, from: metaData),
              let body = try? Data(contentsOf: dataURL) else {
            return nil
        }
        let fresh = nowWallMs <= meta.savedAtWallMs + meta.ttlMs
        return Entry(data: body, etag: meta.etag, contentType: meta.contentType, isFresh: fresh)
    }

    public func write(
        key: String,
        data: Data,
        ttlMs: Int64,
        etag: String? = nil,
        contentType: String? = nil,
        nowWallMs: Int64 = wallMillis()
    ) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let hash = sha256Hex(key)
        let dataURL = directory.appendingPathComponent("\(hash).bin")
        let metaURL = directory.appendingPathComponent("\(hash).meta.json")
        let meta = Metadata(savedAtWallMs: nowWallMs, ttlMs: ttlMs, etag: etag, contentType: contentType)
        guard let metaBytes = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: dataURL, options: .atomic)
        try? metaBytes.write(to: metaURL, options: .atomic)
        pruneIfNeeded()
    }

    public func clearAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func pruneIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let binFiles = urls.filter { $0.pathExtension == "bin" }
        var items: [(url: URL, size: Int64, modified: Date)] = []
        var totalSize: Int64 = 0
        for url in binFiles {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? Date.distantPast
            items.append((url, size, modified))
            totalSize += size
        }

        if totalSize <= maxBytes && items.count <= maxFiles { return }
        items.sort { $0.modified < $1.modified }
        var remainingCount = items.count
        for item in items {
            if totalSize <= maxBytes && remainingCount <= maxFiles { break }
            let metaURL = item.url.deletingPathExtension().appendingPathExtension("meta.json")
            try? fm.removeItem(at: item.url)
            try? fm.removeItem(at: metaURL)
            totalSize -= item.size
            remainingCount -= 1
        }
    }
}

public func sha256Hex(_ value: String) -> String {
    let digest = SHA256.hash(data: Data(value.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

// MARK: - HTTP Response & Error Types

public struct WeakNetworkResponse: Sendable {
    public let status: Int
    public let data: Data
    public let contentType: String?
    public let contentLength: Int64?
    public let contentRangeLength: Int64?
    public let retryAfter: String?
    public let etag: String?
    public let redirectLocation: String?
    public let redirectHost: String?
    public let finalURL: URL?
    public let fromStaleCache: Bool
    public let setCookie: String?

    public init(
        status: Int,
        data: Data,
        contentType: String? = nil,
        contentLength: Int64? = nil,
        contentRangeLength: Int64? = nil,
        retryAfter: String? = nil,
        etag: String? = nil,
        redirectLocation: String? = nil,
        redirectHost: String? = nil,
        finalURL: URL? = nil,
        fromStaleCache: Bool = false,
        setCookie: String? = nil
    ) {
        self.status = status
        self.data = data
        self.contentType = contentType
        self.contentLength = contentLength
        self.contentRangeLength = contentRangeLength
        self.retryAfter = retryAfter
        self.etag = etag
        self.redirectLocation = redirectLocation
        self.redirectHost = redirectHost
        self.finalURL = finalURL
        self.fromStaleCache = fromStaleCache
        self.setCookie = setCookie
    }
}

public enum WeakNetworkError: Error, Sendable {
    case invalidURL
    case forbiddenHost
    case offline
    case timeout
    case sizeExceeded
    case httpStatus(status: Int, failure: OnlineLookupFailure, retryAfterMs: Int64?, redirectHost: String?)
    case transport(String)
}

// MARK: - No-Redirect URLSession Delegate

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - ChinaWeakNetworkClient

public final class ChinaWeakNetworkClient: @unchecked Sendable {
    public static let shared = ChinaWeakNetworkClient()

    public static let defaultUserAgent = "PrismFlow/0.1 (iOS music player; https://github.com/shanbei2033/PrismWave)"

    public let connectivity: ConnectivityMonitor
    public let circuitBreaker: HostCircuitBreaker
    public let diskCache: DiskResponseCache

    private let session: URLSession
    private let delegate: NoRedirectSessionDelegate

    public init(
        connectivity: ConnectivityMonitor = .shared,
        circuitBreaker: HostCircuitBreaker = HostCircuitBreaker(),
        diskCache: DiskResponseCache = DiskResponseCache()
    ) {
        self.connectivity = connectivity
        self.circuitBreaker = circuitBreaker
        self.diskCache = diskCache
        self.delegate = NoRedirectSessionDelegate()

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.allowsConstrainedNetworkAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    public func adaptiveTimeout(base: NetworkTimeoutBudget, host: String) async -> NetworkTimeoutBudget {
        let degraded = await circuitBreaker.isDegraded(host: host)
        if degraded {
            return NetworkTimeoutBudget(
                connectMillis: min(base.connectMillis, 1_800),
                readMillis: min(base.readMillis, 2_200),
                totalMillis: min(base.totalMillis, 3_000)
            )
        }
        switch connectivity.quality {
        case .constrained:
            return NetworkTimeoutBudget(
                connectMillis: min(Int(Double(base.connectMillis) * 1.25), 10_000),
                readMillis: min(Int(Double(base.readMillis) * 1.3), 15_000),
                totalMillis: min(Int(Double(base.totalMillis) * 1.3), 24_000)
            )
        case .cellular:
            return NetworkTimeoutBudget(
                connectMillis: min(Int(Double(base.connectMillis) * 1.1), 9_500),
                readMillis: min(Int(Double(base.readMillis) * 1.15), 14_000),
                totalMillis: min(Int(Double(base.totalMillis) * 1.15), 22_000)
            )
        case .wifiOrWired, .offline:
            return base
        }
    }

    public func get(
        url: URL,
        headers: [String: String] = [:],
        timeout: NetworkTimeoutBudget = .metadataJSON,
        maxBytes: Int = 1_048_576,
        maxRetries: Int = 1,
        followSafeRedirects: (@Sendable (URL, URL) -> Bool)? = nil,
        cacheKey: String? = nil,
        cacheTTLMs: Int64 = 0,
        allowStaleOnFailure: Bool = false,
        deadlineElapsedMs: Int64? = nil
    ) async throws -> WeakNetworkResponse {
        try await send(
            method: "GET",
            url: url,
            headers: headers,
            body: nil,
            timeout: timeout,
            maxBytes: maxBytes,
            maxRetries: maxRetries,
            followSafeRedirects: followSafeRedirects,
            cacheKey: cacheKey,
            cacheTTLMs: cacheTTLMs,
            allowStaleOnFailure: allowStaleOnFailure,
            deadlineElapsedMs: deadlineElapsedMs
        )
    }

    public func send(
        method: String,
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: NetworkTimeoutBudget = .metadataJSON,
        maxBytes: Int = 1_048_576,
        maxRetries: Int = 1,
        followSafeRedirects: (@Sendable (URL, URL) -> Bool)? = nil,
        cacheKey: String? = nil,
        cacheTTLMs: Int64 = 0,
        allowStaleOnFailure: Bool = false,
        deadlineElapsedMs: Int64? = nil
    ) async throws -> WeakNetworkResponse {
        guard url.scheme?.lowercased() == "https", let initialHost = url.host?.lowercased(), !initialHost.isEmpty else {
            throw WeakNetworkError.invalidURL
        }

        var cachedEntry: DiskResponseCache.Entry?
        if method.uppercased() == "GET", let cacheKey, cacheTTLMs > 0 {
            cachedEntry = await diskCache.read(key: cacheKey)
            if let entry = cachedEntry, entry.isFresh {
                return WeakNetworkResponse(
                    status: 200,
                    data: entry.data,
                    contentType: entry.contentType,
                    etag: entry.etag,
                    finalURL: url,
                    fromStaleCache: false
                )
            }
        }

        let effectiveTimeout = await adaptiveTimeout(base: timeout, host: initialHost)
        let deadline = deadlineElapsedMs ?? (monotonicMillis() + Int64(effectiveTimeout.totalMillis))

        var lastError: Error = WeakNetworkError.transport("Request failed")
        let attempts = max(1, maxRetries + 1)

        for attempt in 0..<attempts {
            try Task.checkCancellation()
            if remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil {
                lastError = WeakNetworkError.timeout
                break
            }

            do {
                let response = try await executeSingleAttempt(
                    method: method,
                    initialURL: url,
                    headers: headers,
                    body: body,
                    etag: cachedEntry?.etag,
                    baseTimeout: effectiveTimeout,
                    maxBytes: maxBytes,
                    followSafeRedirects: followSafeRedirects,
                    deadlineElapsedMs: deadline
                )
                if response.status == 304, let entry = cachedEntry {
                    if let cacheKey, cacheTTLMs > 0 {
                        await diskCache.write(
                            key: cacheKey,
                            data: entry.data,
                            ttlMs: cacheTTLMs,
                            etag: response.etag ?? entry.etag,
                            contentType: entry.contentType
                        )
                    }
                    return WeakNetworkResponse(
                        status: 200,
                        data: entry.data,
                        contentType: entry.contentType,
                        etag: response.etag ?? entry.etag,
                        finalURL: url,
                        fromStaleCache: false
                    )
                }
                if (200...299).contains(response.status) {
                    if method.uppercased() == "GET", let cacheKey, cacheTTLMs > 0 {
                        await diskCache.write(
                            key: cacheKey,
                            data: response.data,
                            ttlMs: cacheTTLMs,
                            etag: response.etag,
                            contentType: response.contentType
                        )
                    }
                    return response
                }
                if response.status < 500 && response.status != 408 {
                    return response
                }
                lastError = WeakNetworkError.httpStatus(
                    status: response.status,
                    failure: onlineLookupFailure(status: response.status),
                    retryAfterMs: parseRetryAfterMilliseconds(response.retryAfter),
                    redirectHost: response.redirectHost
                )
                if attempt + 1 >= attempts {
                    if allowStaleOnFailure, let entry = cachedEntry {
                        return WeakNetworkResponse(
                            status: 200,
                            data: entry.data,
                            contentType: entry.contentType,
                            etag: entry.etag,
                            finalURL: url,
                            fromStaleCache: true
                        )
                    }
                    return response
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt + 1 >= attempts { break }
            }

            let remaining = remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) ?? 0
            if remaining <= 400 { break }
            let baseDelayMs = Int64(250 << min(attempt, 3))
            let jitterMs = Int64.random(in: 0...max(50, baseDelayMs / 2))
            let sleepMs = min(baseDelayMs + jitterMs, remaining - 250)
            if sleepMs > 0 {
                try await Task.sleep(nanoseconds: UInt64(sleepMs) * 1_000_000)
            }
        }

        if allowStaleOnFailure, let entry = cachedEntry {
            return WeakNetworkResponse(
                status: 200,
                data: entry.data,
                contentType: entry.contentType,
                etag: entry.etag,
                finalURL: url,
                fromStaleCache: true
            )
        }
        throw lastError
    }

    private func executeSingleAttempt(
        method: String,
        initialURL: URL,
        headers: [String: String],
        body: Data?,
        etag: String?,
        baseTimeout: NetworkTimeoutBudget,
        maxBytes: Int,
        followSafeRedirects: (@Sendable (URL, URL) -> Bool)?,
        deadlineElapsedMs: Int64
    ) async throws -> WeakNetworkResponse {
        var currentURL = initialURL
        for _ in 0..<4 {
            try Task.checkCancellation()
            guard let budget = remainingTimeoutBudget(
                base: baseTimeout,
                deadlineElapsedMs: deadlineElapsedMs,
                nowElapsedMs: monotonicMillis()
            ) else {
                throw WeakNetworkError.timeout
            }
            let host = currentURL.host?.lowercased() ?? ""
            var request = URLRequest(url: currentURL)
            request.httpMethod = method.uppercased()
            request.httpBody = body
            request.timeoutInterval = max(1.0, Double(budget.totalMillis) / 1_000.0)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            if let etag, method.uppercased() == "GET", request.value(forHTTPHeaderField: "If-None-Match") == nil {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }

            let startedAt = monotonicMillis()
            do {
                let (data, rawResponse) = try await session.data(for: request)
                let elapsed = max(0, monotonicMillis() - startedAt)
                guard let http = rawResponse as? HTTPURLResponse else {
                    await circuitBreaker.recordTransientFailure(host: host)
                    throw WeakNetworkError.transport("Non-HTTP response")
                }
                let status = http.statusCode
                let contentType = http.value(forHTTPHeaderField: "Content-Type")
                let contentLength = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
                let contentRangeLength = parseContentRangeTotalLength(http.value(forHTTPHeaderField: "Content-Range"))
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                let responseEtag = http.value(forHTTPHeaderField: "ETag")
                let setCookie = http.value(forHTTPHeaderField: "Set-Cookie")
                let location = http.value(forHTTPHeaderField: "Location")
                let resolvedRedirectURL = location.flatMap { URL(string: $0, relativeTo: currentURL)?.absoluteURL }
                let redirectHost = resolvedRedirectURL?.host?.lowercased()

                if (300...399).contains(status), let followSafeRedirects, let target = resolvedRedirectURL {
                    if followSafeRedirects(currentURL, target) {
                        currentURL = target
                        continue
                    } else {
                        throw WeakNetworkError.forbiddenHost
                    }
                }

                if status == 429 || status == 503 {
                    await circuitBreaker.recordTransientFailure(
                        host: host,
                        retryAfterMs: parseRetryAfterMilliseconds(retryAfter)
                    )
                } else if (500...599).contains(status) {
                    await circuitBreaker.recordTransientFailure(host: host)
                } else if (200...399).contains(status) {
                    await circuitBreaker.recordSuccess(host: host, elapsedMs: elapsed)
                }

                if data.count > maxBytes {
                    throw WeakNetworkError.sizeExceeded
                }

                return WeakNetworkResponse(
                    status: status,
                    data: data,
                    contentType: contentType,
                    contentLength: contentLength,
                    contentRangeLength: contentRangeLength,
                    retryAfter: retryAfter,
                    etag: responseEtag,
                    redirectLocation: location,
                    redirectHost: redirectHost,
                    finalURL: currentURL,
                    fromStaleCache: false,
                    setCookie: setCookie
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError where urlError.code == .cancelled {
                throw CancellationError()
            } catch _ where Task.isCancelled {
                throw CancellationError()
            } catch let urlError as URLError {
                await circuitBreaker.recordTransientFailure(host: host)
                if urlError.code == .timedOut {
                    throw WeakNetworkError.timeout
                }
                if urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost {
                    throw WeakNetworkError.offline
                }
                throw WeakNetworkError.transport(urlError.localizedDescription)
            } catch let err as WeakNetworkError {
                throw err
            } catch {
                await circuitBreaker.recordTransientFailure(host: host)
                throw WeakNetworkError.transport(error.localizedDescription)
            }
        }
        throw WeakNetworkError.transport("Too many redirects")
    }
}

private func parseContentRangeTotalLength(_ header: String?) -> Int64? {
    guard let header, let slashIdx = header.lastIndex(of: "/") else { return nil }
    let tail = header[header.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)
    return Int64(tail)
}

public func urlEncodeQueryComponent(_ value: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

public func isValidHTTPSURL(_ value: String) -> URL? {
    guard let components = URLComponents(string: value),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty,
          components.user == nil,
          components.password == nil,
          components.port == nil || components.port == 443,
          let url = components.url else {
        return nil
    }
    return url
}

/// Validates a public HTTPS URL (no localhost, no IP literals, no .local, no userinfo, standard port).
public func isPublicHTTPSURL(_ value: String?) -> Bool {
    guard let value,
          let components = URLComponents(string: value),
          components.scheme?.lowercased() == "https",
          let host = components.host?.lowercased(),
          !host.isEmpty,
          host.contains("."),
          host != "localhost",
          !host.hasSuffix(".local"),
          !host.hasSuffix(".internal"),
          components.user == nil,
          components.password == nil,
          components.port == nil || components.port == 443 else {
        return false
    }
    // Reject raw IPv4 / IPv6 literals.
    if host.contains(":") { return false }
    if host.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }) { return false }
    return true
}
