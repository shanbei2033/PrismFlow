import Combine
import CryptoKit
import Foundation

// MARK: - Redirect SSRF Guard Delegate

private final class AudioCacheRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              AudioCacheManager.canCache(url: nextURL, headers: request.allHTTPHeaderFields ?? [:]) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

// MARK: - Swift 6 Actor Concurrency Gate & Coalescer (Max 2 Concurrent Downloads)

private actor AudioPrecacheCoordinator {
    private let maxConcurrent: Int
    private var activeCount: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var inFlightTasks: [String: Task<URL?, Never>] = [:]

    init(maxConcurrent: Int = 2) {
        self.maxConcurrent = max(1, maxConcurrent)
    }

    func runCoalesced(
        key: String,
        operation: @escaping @Sendable () async -> URL?
    ) async -> URL? {
        if let existing = inFlightTasks[key] {
            return await existing.value
        }
        let task = Task<URL?, Never> {
            await self.acquireSlot()
            let output = await operation()
            await self.releaseSlot()
            return output
        }
        inFlightTasks[key] = task
        let result = await task.value
        inFlightTasks.removeValue(forKey: key)
        return result
    }

    private func acquireSlot() async {
        if activeCount < maxConcurrent {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }
}

// MARK: - AudioCacheManager

/// Online audio cache manager with SHA-256 keying (both URL keys and immutable logical track keys),
/// O(1) in-memory index + total-bytes accounting (zero main-thread directory scans), streaming disk
/// pre-caching (`URLSession.download`), 30s VIP trial / magic-byte validation, LRU pruning, and lease protection.
/// Local user audio files, covers, logs, and playlists never enter this cache.
public final class AudioCacheManager: AudioCacheManagerProtocol, @unchecked Sendable {
    public static let minimumLimitBytes: Int64 = 256 * 1024 * 1024
    public static let maximumLimitBytes: Int64 = 16 * 1024 * 1024 * 1024
    public static let defaultLimitBytes: Int64 = 2 * 1024 * 1024 * 1024
    public static let maxSingleFileBytes: Int64 = 128 * 1024 * 1024
    public static let minimumValidAudioBytes: Int64 = 16 * 1024
    public static let trialClipMinBytes: Int64 = 520_000
    public static let fullTrackMinBytesPerSecond: Double = 8_500.0

    private struct IndexedEntry {
        let url: URL
        let size: Int64
    }

    private let cacheDirectory: URL
    private let lock = NSLock()
    private let maintenanceQueue = DispatchQueue(label: "io.prismflow.audiocache.maintenance", qos: .utility)
    private let usageSubject: CurrentValueSubject<Int64, Never>
    private let precacheCoordinator = AudioPrecacheCoordinator(maxConcurrent: 2)
    private let redirectDelegate = AudioCacheRedirectDelegate()
    private let downloadSession: URLSession
    private let ownsDownloadSession: Bool

    private var _limitBytes: Int64
    private var _isOnlineAllowed: (@Sendable () -> Bool)?
    private var activeLeases: [String: Int] = [:]
    private var deferredDeletions: Set<String> = []
    private var keyIndex: [String: IndexedEntry] = [:]
    private var totalUsageBytes: Int64 = 0
    private var indexLoaded: Bool = false
    private var clearGeneration: UInt64 = 0

    public var usageBytesPublisher: AnyPublisher<Int64, Never> {
        usageSubject.eraseToAnyPublisher()
    }

    public var isOnlineAllowed: (@Sendable () -> Bool)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _isOnlineAllowed
        }
        set {
            lock.lock()
            _isOnlineAllowed = newValue
            lock.unlock()
        }
    }

    public var limitBytes: Int64 {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _limitBytes
        }
        set {
            let clamped = min(max(newValue, Self.minimumLimitBytes), Self.maximumLimitBytes)
            lock.lock()
            _limitBytes = clamped
            lock.unlock()
            pruneToBudget()
        }
    }

    public init(
        directory: URL? = nil,
        limitBytes: Int64 = AudioCacheManager.defaultLimitBytes,
        urlSession: URLSession? = nil
    ) {
        let base = directory ?? Self.defaultDirectory()
        self.cacheDirectory = base
        self._limitBytes = min(max(limitBytes, Self.minimumLimitBytes), Self.maximumLimitBytes)
        self.usageSubject = CurrentValueSubject(0)

        if let urlSession {
            self.downloadSession = urlSession
            self.ownsDownloadSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 15.0
            config.timeoutIntervalForResource = 90.0
            self.downloadSession = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
            self.ownsDownloadSession = true
        }

        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        lock.lock()
        rebuildIndexLocked()
        let initialBytes = totalUsageBytes
        lock.unlock()
        usageSubject.send(initialBytes)
    }

    deinit {
        if ownsDownloadSession {
            downloadSession.invalidateAndCancel()
        }
    }

    // MARK: - Keying & Validation Policies

    public static func cacheKey(for url: URL) -> String {
        sha256Hex(url.absoluteString)
    }

    /// Immutable logical track key scoped by `(trackId, qualityTag)` so replays hit cache across
    /// expiring signed CDN tokens while never serving stale bitrates when quality or VIP state changes.
    public static func trackCacheKey(trackId: String, qualityTag: String) -> String {
        let cleanId = trackId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanQuality = qualityTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sha256Hex("track|\(cleanId)|\(cleanQuality.isEmpty ? "320k" : cleanQuality)")
    }

    public static func canCache(url: URL, headers: [String: String] = [:]) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host?.lowercased(),
              !host.isEmpty,
              host.contains("."),
              host != "localhost",
              !host.hasSuffix(".local"),
              url.user == nil,
              url.password == nil,
              !isPrivateOrLoopbackHost(host) else {
            return false
        }
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") || path.hasSuffix(".m3u") || path.hasSuffix(".mpd") || path.contains(".ism/") {
            return false
        }
        for key in headers.keys {
            let lower = key.lowercased()
            if lower == "authorization" || lower == "cookie" {
                return false
            }
        }
        return true
    }

    public static func responseAllowsPrivateReplay(headers: [String: String]) -> Bool {
        for (key, value) in headers {
            let lowerKey = key.lowercased()
            if lowerKey == "cache-control" {
                let directives = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                for directive in directives {
                    if directive == "no-store" || directive == "no-cache" { return false }
                    if directive.hasPrefix("max-age=") {
                        let raw = directive.dropFirst("max-age=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                        if Int64(raw) == 0 { return false }
                    }
                }
            } else if lowerKey == "pragma" && value.lowercased().contains("no-cache") {
                return false
            } else if lowerKey == "vary" {
                let parts = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.contains("*") { return false }
            }
        }
        return true
    }

    /// Response guard for background audio caching of signed China CDN streams:
    /// blocks explicit `Cache-Control: no-store` and non-audio HTML/JSON error pages while allowing
    /// China signed CDN audio streams that send `no-cache` or `max-age=0`.
    public static func responseAllowsAudioCaching(headers: [String: String]) -> Bool {
        for (key, value) in headers {
            let lowerKey = key.lowercased()
            if lowerKey == "cache-control" {
                let directives = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if directives.contains("no-store") {
                    return false
                }
            } else if lowerKey == "content-type" {
                let lowerVal = value.lowercased()
                if lowerVal.contains("text/html") ||
                    lowerVal.contains("application/json") ||
                    lowerVal.contains("text/plain") ||
                    lowerVal.contains("application/xml") ||
                    lowerVal.contains("text/xml") ||
                    lowerVal.contains("application/vnd.apple.mpegurl") ||
                    lowerVal.contains("audio/mpegurl") {
                    return false
                }
            }
        }
        return true
    }

    /// Rejects truncated stubs (<16 KB) and 30-second VIP trial clips (including 1.2 MB 320 kbps trials
    /// on 3–4 minute tracks) so corrupt or preview clips never poison the persistent cache.
    public static func isValidCachedAudioSize(_ byteCount: Int64, expectedDurationMs: Int64) -> Bool {
        guard byteCount >= minimumValidAudioBytes else { return false }
        if expectedDurationMs >= 90_000 {
            let durationSec = Double(expectedDurationMs) / 1000.0
            let minBytes = max(trialClipMinBytes, Int64(durationSec * fullTrackMinBytesPerSecond))
            return byteCount >= minBytes
        }
        if expectedDurationMs == 0 {
            return byteCount >= trialClipMinBytes
        }
        let durationSec = Double(expectedDurationMs) / 1000.0
        let interludeFloor = max(minimumValidAudioBytes, Int64(durationSec * 4_000.0))
        return byteCount >= interludeFloor
    }

    // MARK: - Leases & Eviction

    public func acquireLease(for remoteURL: URL) {
        acquireLease(forKey: Self.cacheKey(for: remoteURL))
    }

    public func releaseLease(for remoteURL: URL) {
        releaseLease(forKey: Self.cacheKey(for: remoteURL))
    }

    public func acquireLease(forKey key: String) {
        guard !key.isEmpty else { return }
        lock.lock()
        activeLeases[key, default: 0] += 1
        lock.unlock()
    }

    public func releaseLease(forKey key: String) {
        guard !key.isEmpty else { return }
        var shouldDelete = false
        var updatedTotal: Int64?
        lock.lock()
        if let count = activeLeases[key] {
            if count > 1 {
                activeLeases[key] = count - 1
            } else {
                activeLeases.removeValue(forKey: key)
                if deferredDeletions.remove(key) != nil {
                    shouldDelete = true
                    if let removed = keyIndex.removeValue(forKey: key) {
                        totalUsageBytes = max(0, totalUsageBytes - removed.size)
                        updatedTotal = totalUsageBytes
                    }
                }
            }
        }
        lock.unlock()

        if shouldDelete {
            removeFilesMatchingKey(key)
        }
        if let updatedTotal {
            usageSubject.send(updatedTotal)
        }
    }

    public func evict(key: String) {
        guard !key.isEmpty else { return }
        var urlToRemove: URL?
        var updatedTotal: Int64?

        lock.lock()
        if (activeLeases[key] ?? 0) > 0 {
            deferredDeletions.insert(key)
            if let removed = keyIndex.removeValue(forKey: key) {
                totalUsageBytes = max(0, totalUsageBytes - removed.size)
                updatedTotal = totalUsageBytes
            }
        } else {
            deferredDeletions.remove(key)
            if let removed = keyIndex.removeValue(forKey: key) {
                urlToRemove = removed.url
                totalUsageBytes = max(0, totalUsageBytes - removed.size)
                updatedTotal = totalUsageBytes
            }
        }
        lock.unlock()

        if let urlToRemove {
            try? FileManager.default.removeItem(at: urlToRemove)
        }
        if let updatedTotal {
            usageSubject.send(updatedTotal)
        }
    }

    // MARK: - O(1) Lookups

    public func cachedEntry(forKey key: String) -> (url: URL, key: String)? {
        guard !key.isEmpty else { return nil }
        lock.lock()
        if deferredDeletions.contains(key) {
            lock.unlock()
            return nil
        }
        if !indexLoaded {
            rebuildIndexLocked()
        }
        let candidate = keyIndex[key]
        lock.unlock()

        guard let entry = candidate else { return nil }
        guard FileManager.default.fileExists(atPath: entry.url.path) else {
            var updatedTotal: Int64?
            lock.lock()
            if keyIndex[key]?.url == entry.url {
                keyIndex.removeValue(forKey: key)
                totalUsageBytes = max(0, totalUsageBytes - entry.size)
                updatedTotal = totalUsageBytes
            }
            lock.unlock()
            if let updatedTotal {
                usageSubject.send(updatedTotal)
            }
            return nil
        }

        // Touch mtime asynchronously off-main for LRU tracking (zero 120Hz UI stutter)
        let matchPath = entry.url.path
        maintenanceQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: matchPath)
        }
        return (entry.url, key)
    }

    public func cachedEntry(for remoteURL: URL, trackKey: String?) -> (url: URL, key: String)? {
        if let trackKey, !trackKey.isEmpty, let hit = cachedEntry(forKey: trackKey) {
            return hit
        }
        guard Self.canCache(url: remoteURL) else { return nil }
        return cachedEntry(forKey: Self.cacheKey(for: remoteURL))
    }

    /// O(1) main-thread-safe cache lookup backed by in-memory index; touches mtime asynchronously off-main.
    public func cachedURL(for remoteURL: URL) -> URL? {
        guard Self.canCache(url: remoteURL) else { return nil }
        return cachedEntry(forKey: Self.cacheKey(for: remoteURL))?.url
    }

    // MARK: - Storage & Streaming Pre-Caching

    @discardableResult
    public func store(data: Data, for remoteURL: URL, fileExtension: String? = nil) throws -> URL {
        let key = Self.cacheKey(for: remoteURL)
        let ext = Self.resolveExtension(preferred: fileExtension, url: remoteURL, contentType: nil, headerBytes: data.prefix(16))
        let target = cacheDirectory.appendingPathComponent("\(key).\(ext)")
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        var staleURL: URL?
        lock.lock()
        deferredDeletions.remove(key)
        if let existing = keyIndex[key], existing.url != target {
            staleURL = existing.url
        }
        lock.unlock()

        if let staleURL {
            try? FileManager.default.removeItem(at: staleURL)
        }
        try data.write(to: target, options: .atomic)

        let newSize = Int64(data.count)
        if let publishedTotal = commitStoredEntry(key: key, url: target, size: newSize) {
            usageSubject.send(publishedTotal)
        }
        pruneToBudget()
        return target
    }

    @discardableResult
    public func storeFile(at tempURL: URL, forKey key: String, fileExtension: String) throws -> URL {
        guard let saved = try storeFileInternal(
            at: tempURL,
            forKey: key,
            fileExtension: fileExtension,
            expectedClearGeneration: nil
        ) else {
            throw NSError(domain: "PrismFlowAudioCache", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cache write aborted"])
        }
        return saved
    }

    private func storeFileInternal(
        at tempURL: URL,
        forKey key: String,
        fileExtension: String,
        expectedClearGeneration: UInt64?
    ) throws -> URL? {
        if expectedClearGeneration != nil, !isOnlinePermitted() {
            return nil
        }

        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let finalExt = cleanExt.isEmpty ? "mp3" : cleanExt
        let target = cacheDirectory.appendingPathComponent("\(key).\(finalExt)")
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        var staleURL: URL?
        lock.lock()
        if let expectedGen = expectedClearGeneration, clearGeneration != expectedGen {
            lock.unlock()
            return nil
        }
        deferredDeletions.remove(key)
        if let existing = keyIndex[key], existing.url != target {
            staleURL = existing.url
        }
        lock.unlock()

        let fm = FileManager.default
        if let staleURL {
            try? fm.removeItem(at: staleURL)
        }
        if fm.fileExists(atPath: target.path) {
            try? fm.removeItem(at: target)
        }
        try fm.moveItem(at: tempURL, to: target)

        let fileSize = Int64((try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if expectedClearGeneration != nil, !isOnlinePermitted() {
            try? fm.removeItem(at: target)
            return nil
        }
        guard let publishedTotal = commitStoredEntry(
            key: key,
            url: target,
            size: fileSize,
            expectedClearGeneration: expectedClearGeneration
        ) else {
            try? fm.removeItem(at: target)
            return nil
        }
        usageSubject.send(publishedTotal)
        pruneToBudget()
        return target
    }

    @discardableResult
    public func precache(
        url: URL,
        headers: [String: String] = [:],
        trackKey: String? = nil,
        expectedDurationMs: Int64 = 0,
        fileExtension: String? = nil
    ) async -> URL? {
        guard isOnlinePermitted() else { return nil }
        guard Self.canCache(url: url, headers: headers) else { return nil }

        let targetKey = (trackKey?.isEmpty == false) ? trackKey! : Self.cacheKey(for: url)
        if let existing = cachedEntry(forKey: targetKey) {
            return existing.url
        }

        let maxBytes = effectiveSingleFileCap()
        return await precacheCoordinator.runCoalesced(key: targetKey) { [weak self] in
            guard let self else { return nil }
            if let existing = self.cachedEntry(forKey: targetKey) {
                return existing.url
            }
            guard self.isOnlinePermitted() else { return nil }
            let generation = self.currentClearGeneration()
            return await self.performStreamingDownload(
                url: url,
                headers: headers,
                targetKey: targetKey,
                expectedDurationMs: expectedDurationMs,
                preferredExtension: fileExtension,
                maxBytes: maxBytes,
                expectedClearGeneration: generation
            )
        }
    }

    // MARK: - Usage & Pruning (O(1) Accounting)

    public func currentUsageBytes() -> Int64 {
        lock.lock()
        if !indexLoaded {
            rebuildIndexLocked()
        }
        let bytes = totalUsageBytes
        lock.unlock()
        return bytes
    }

    public func formattedUsageText() -> String {
        let bytes = currentUsageBytes()
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    public func pruneToBudget() {
        var updatedTotal: Int64?
        lock.lock()
        let cap = _limitBytes
        if totalUsageBytes > cap {
            var files = allCachedFiles()
            var total = files.reduce(Int64(0)) { $0 + $1.size }
            if total > cap {
                files.sort { $0.modifiedAt < $1.modifiedAt }
                for item in files {
                    if total <= cap { break }
                    if (activeLeases[item.key] ?? 0) > 0 { continue }
                    if (try? FileManager.default.removeItem(at: item.url)) != nil {
                        keyIndex.removeValue(forKey: item.key)
                        total = max(0, total - item.size)
                    }
                }
            }
            totalUsageBytes = total
            updatedTotal = total
        }
        lock.unlock()

        if let updatedTotal {
            usageSubject.send(updatedTotal)
        }
    }

    public func clearAll() {
        let files = allCachedFiles()
        var newTotal: Int64 = 0
        lock.lock()
        clearGeneration &+= 1
        for item in files {
            if (activeLeases[item.key] ?? 0) > 0 {
                deferredDeletions.insert(item.key)
            } else {
                try? FileManager.default.removeItem(at: item.url)
            }
            keyIndex.removeValue(forKey: item.key)
        }
        totalUsageBytes = 0
        newTotal = totalUsageBytes
        lock.unlock()
        usageSubject.send(newTotal)
    }

    // MARK: - Private Download & Helpers

    private func currentClearGeneration() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return clearGeneration
    }

    private func isOnlinePermitted() -> Bool {
        lock.lock()
        let check = _isOnlineAllowed
        lock.unlock()
        return check?() ?? true
    }

    private func effectiveSingleFileCap() -> Int64 {
        lock.lock()
        let limit = _limitBytes
        lock.unlock()
        return min(Self.maxSingleFileBytes, max(Self.minimumValidAudioBytes, limit / 2))
    }

    private func commitStoredEntry(
        key: String,
        url: URL,
        size: Int64,
        expectedClearGeneration: UInt64? = nil
    ) -> Int64? {
        lock.lock()
        if let expectedGen = expectedClearGeneration, clearGeneration != expectedGen {
            lock.unlock()
            return nil
        }
        let previousSize = keyIndex[key]?.size ?? 0
        keyIndex[key] = IndexedEntry(url: url, size: max(0, size))
        totalUsageBytes = max(0, totalUsageBytes - previousSize) + max(0, size)
        indexLoaded = true
        let total = totalUsageBytes
        lock.unlock()
        return total
    }

    private func performStreamingDownload(
        url: URL,
        headers: [String: String],
        targetKey: String,
        expectedDurationMs: Int64,
        preferredExtension: String?,
        maxBytes: Int64,
        expectedClearGeneration: UInt64
    ) async -> URL? {
        if let stored = await downloadSingleAttempt(
            url: url,
            headers: headers,
            targetKey: targetKey,
            expectedDurationMs: expectedDurationMs,
            preferredExtension: preferredExtension,
            maxBytes: maxBytes,
            expectedClearGeneration: expectedClearGeneration
        ) {
            return stored
        }
        return nil
    }

    private func downloadSingleAttempt(
        url: URL,
        headers: [String: String],
        targetKey: String,
        expectedDurationMs: Int64,
        preferredExtension: String?,
        maxBytes: Int64,
        expectedClearGeneration: UInt64,
        allowHTTPSUpgradeRetry: Bool = true
    ) async -> URL? {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        var hasUserAgent = false
        for (k, v) in headers {
            let lower = k.lowercased()
            if lower == "authorization" || lower == "cookie" { continue }
            if lower == "user-agent" { hasUserAgent = true }
            request.setValue(v, forHTTPHeaderField: k)
        }
        if !hasUserAgent {
            request.setValue("Mozilla/5.0 PrismWave/1.0.0", forHTTPHeaderField: "User-Agent")
        }

        do {
            let (tempURL, response) = try await downloadSession.download(for: request)
            var movedTemp = false
            defer {
                if !movedTemp {
                    try? FileManager.default.removeItem(at: tempURL)
                }
            }

            guard !Task.isCancelled,
                  let http = response as? HTTPURLResponse,
                  http.statusCode == 200 else {
                return nil
            }

            // Re-validate final URL against SSRF rules
            if let finalURL = http.url, !Self.canCache(url: finalURL) {
                return nil
            }

            var responseHeaders: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    responseHeaders[ks] = vs
                }
            }
            guard Self.responseAllowsAudioCaching(headers: responseHeaders) else {
                return nil
            }

            let expectedLength = http.expectedContentLength
            if expectedLength > maxBytes {
                return nil
            }

            let actualSize = Int64((try? tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            if expectedLength > 0 && actualSize < expectedLength {
                return nil
            }
            guard actualSize <= maxBytes,
                  Self.isValidCachedAudioSize(actualSize, expectedDurationMs: expectedDurationMs) else {
                return nil
            }

            // Validate true audio magic bytes (reject HTML/JSON soft-errors masquerading as octet-stream;
            // inspectLocalAudioContainer also skips prepended ID3v2 headers to detect ID3-prefixed FLAC/AAC)
            let containerInfo = PlaybackEngine.inspectLocalAudioContainer(at: tempURL)
            guard let detectedExt = containerInfo.detectedExtension else {
                return nil
            }
            let headerBytes = Self.readLeadingBytes(at: tempURL, count: 16)

            let ext = Self.resolveExtension(
                preferred: detectedExt,
                url: http.url ?? url,
                contentType: responseHeaders.first(where: { $0.key.lowercased() == "content-type" })?.value,
                headerBytes: headerBytes,
                fallbackPreferred: preferredExtension
            )

            guard isOnlinePermitted(), currentClearGeneration() == expectedClearGeneration else {
                return nil
            }

            guard let saved = try storeFileInternal(
                at: tempURL,
                forKey: targetKey,
                fileExtension: ext,
                expectedClearGeneration: expectedClearGeneration
            ) else {
                return nil
            }
            movedTemp = true
            return saved
        } catch let urlError as URLError where allowHTTPSUpgradeRetry &&
            urlError.code == .appTransportSecurityRequiresSecureConnection &&
            url.scheme?.lowercased() == "http" {
            // NSAllowsArbitraryLoadsForMedia exempts AVFoundation but NOT URLSession; retry https:// once cleanly.
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.scheme = "https"
            guard let upgradedURL = comps?.url, Self.canCache(url: upgradedURL, headers: headers) else {
                return nil
            }
            return await downloadSingleAttempt(
                url: upgradedURL,
                headers: headers,
                targetKey: targetKey,
                expectedDurationMs: expectedDurationMs,
                preferredExtension: preferredExtension,
                maxBytes: maxBytes,
                expectedClearGeneration: expectedClearGeneration,
                allowHTTPSUpgradeRetry: false
            )
        } catch {
            return nil
        }
    }

    private struct CachedEntry {
        let url: URL
        let key: String
        let size: Int64
        let modifiedAt: Date
    }

    private func rebuildIndexLocked() {
        var fresh: [String: IndexedEntry] = [:]
        var runningTotal: Int64 = 0
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in urls {
                guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      vals.isRegularFile == true else {
                    continue
                }
                let key = url.deletingPathExtension().lastPathComponent
                let size = max(0, Int64(vals.fileSize ?? 0))
                if !key.isEmpty {
                    let existingSize = fresh[key]?.size ?? 0
                    fresh[key] = IndexedEntry(url: url, size: size)
                    runningTotal = max(0, runningTotal - existingSize) + size
                }
            }
        }
        keyIndex = fresh
        totalUsageBytes = runningTotal
        indexLoaded = true
    }

    private func allCachedFiles() -> [CachedEntry] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls.compactMap { url in
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else {
                return nil
            }
            let size = Int64(vals.fileSize ?? 0)
            let modified = vals.contentModificationDate ?? Date.distantPast
            let key = url.deletingPathExtension().lastPathComponent
            return CachedEntry(url: url, key: key, size: size, modifiedAt: modified)
        }
    }

    private func removeFilesMatchingKey(_ key: String) {
        for item in allCachedFiles() where item.key == key {
            try? FileManager.default.removeItem(at: item.url)
        }
    }

    private static func readLeadingBytes(at url: URL, count: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    private static func resolveExtension(
        preferred: String?,
        url: URL,
        contentType: String?,
        headerBytes: Data,
        fallbackPreferred: String? = nil
    ) -> String {
        let validAudioExts: Set<String> = ["mp3", "m4a", "flac", "aac", "ogg", "wav", "aiff", "caf"]
        if let cleaned = preferred?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(),
           validAudioExts.contains(cleaned) {
            return cleaned
        }
        if let detected = PlaybackEngine.detectContainer(from: headerBytes).extension,
           validAudioExts.contains(detected) {
            return detected
        }
        if let fallback = fallbackPreferred?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(),
           validAudioExts.contains(fallback) {
            return fallback
        }
        if let ct = contentType?.lowercased() {
            if ct.contains("flac") { return "flac" }
            if ct.contains("mp4") || ct.contains("m4a") { return "m4a" }
            if ct.contains("aac") { return "aac" }
            if ct.contains("wav") { return "wav" }
            if ct.contains("ogg") { return "ogg" }
            if ct.contains("mpeg") || ct.contains("mp3") { return "mp3" }
        }
        let urlExt = url.pathExtension.lowercased()
        if validAudioExts.contains(urlExt) {
            return urlExt
        }
        return "mp3"
    }

    private static func isPrivateOrLoopbackHost(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let parts = host.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ Int($0) != nil }) else {
            return false
        }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4 else { return true }
        let a = octets[0], b = octets[1]
        if a == 0 || a == 10 || a == 127 { return true }
        if a == 169 && b == 254 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        if a == 100 && (64...127).contains(b) { return true }
        return false
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("prismwave-online-audio-v1", isDirectory: true)
    }
}
