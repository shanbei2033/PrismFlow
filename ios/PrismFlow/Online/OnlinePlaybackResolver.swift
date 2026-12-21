import Foundation

// MARK: - Online Playback Resolver (GDStudio + Built-in/Custom MusicSources + LX Scripts + Audius + Local Fallback)

public enum MusicSourceImportError: Error, LocalizedError, Sendable {
    case invalidData(String)
    case duplicateName
    case invalidURL

    public var errorDescription: String? {
        switch self {
        case .invalidData(let msg): return "无法导入音源：\(msg)"
        case .duplicateName: return "已存在同名音源组"
        case .invalidURL: return "订阅地址必须是公开的 HTTPS 链接"
        }
    }
}

/// Dotted path reader matching desktop `MusicSources.Read(root, "data.items.0.url")`.
public func readJSONPath(_ root: Any, path: String) -> String? {
    var current: Any = root
    for segment in path.split(separator: ".").map(String.init) {
        if let arr = current as? [Any], let index = Int(segment), index >= 0 && index < arr.count {
            current = arr[index]
        } else if let dict = current as? [String: Any], let next = dict[segment] {
            current = next
        } else {
            return nil
        }
    }
    if let s = current as? String { return s }
    if let n = current as? NSNumber { return n.stringValue }
    return nil
}

public func normalizeOnlineProvider(_ value: String?) -> String {
    switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "net-ease", "netease", "netease cloud music", "pyncmd", "wy": return "netease"
    case "酷我", "kuwo music", "kuwo", "kw": return "kuwo"
    case "咪咕", "migu music", "migu", "mg": return "migu"
    case "qqmusic", "qq music", "qq", "tx", "tencent": return "qq"
    case "酷狗", "kugou music", "kugou", "kg": return "kugou"
    case "joox": return "joox"
    case "百度", "baidu", "taihe": return "taihe"
    case "audius": return "audius"
    case "apple_music", "applemusic", "apple music", "itunes": return AppleMusicProviderID
    case "online", "editorial", "resolve", "virtual", "unknown", "hits", "search": return "online"
    case let other? where !other.isEmpty: return other
    default: return "online"
    }
}

/// Deduplicates concurrent async requests for the same key (e.g. background next-track prefetch + foreground playback)
/// while ensuring an individual caller's cancellation resumes immediately with `nil` without stalling UI or aborting other waiters.
public final class InFlightRequestCoalescer<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private struct Entry {
        let token: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Value?, Never>]
    }

    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]

    public init() {}

    public func run(
        key: Key,
        operation: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        if Task.isCancelled { return nil }
        let waiterId = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeImmediately: Bool = lock.withLock {
                    if Task.isCancelled {
                        return true
                    }
                    if var existing = entries[key] {
                        existing.waiters[waiterId] = continuation
                        entries[key] = existing
                    } else {
                        let token = UUID()
                        let task = Task { [weak self] in
                            let value = await operation()
                            self?.finish(key: key, token: token, value: value)
                        }
                        entries[key] = Entry(token: token, task: task, waiters: [waiterId: continuation])
                    }
                    return false
                }
                if resumeImmediately {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            self.cancelWaiter(key: key, waiterId: waiterId)
        }
    }

    private func finish(key: Key, token: UUID, value: Value?) {
        let waiters: [CheckedContinuation<Value?, Never>] = lock.withLock {
            guard let entry = entries[key], entry.token == token else { return [] }
            entries.removeValue(forKey: key)
            return Array(entry.waiters.values)
        }
        for continuation in waiters {
            continuation.resume(returning: value)
        }
    }

    private func cancelWaiter(key: Key, waiterId: UUID) {
        let outcome: (CheckedContinuation<Value?, Never>?, Task<Void, Never>?) = lock.withLock {
            guard var entry = entries[key],
                  let continuation = entry.waiters.removeValue(forKey: waiterId) else {
                return (nil, nil)
            }
            if entry.waiters.isEmpty {
                entries.removeValue(forKey: key)
                return (continuation, entry.task)
            } else {
                entries[key] = entry
                return (continuation, nil)
            }
        }
        outcome.1?.cancel()
        outcome.0?.resume(returning: nil)
    }

    public func cancelAll() {
        let snapshot: [Entry] = lock.withLock {
            let all = Array(entries.values)
            entries.removeAll()
            return all
        }
        for entry in snapshot {
            entry.task.cancel()
            for continuation in entry.waiters.values {
                continuation.resume(returning: nil)
            }
        }
    }
}

public func playbackHeaders(for provider: String) -> [String: String] {
    switch normalizeOnlineProvider(provider) {
    case "netease": return ["Referer": "https://music.163.com/"]
    case "qq": return ["Referer": "https://y.qq.com/"]
    case "kuwo": return ["Referer": "https://www.kuwo.cn/"]
    case "migu": return ["Referer": "https://m.music.migu.cn/"]
    case "kugou": return ["Referer": "https://m.kugou.com/"]
    default: return [:]
    }
}

private enum SpeculativeRaceEvent<V: Sendable>: Sendable {
    case pinned(V?)
    case timer
    case speculative(V?)
}

private struct ProbedStream: Sendable {
    let finalURL: String
    let status: Int
}

private final class NoRedirectProbeDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

public final class OnlinePlaybackResolver: OnlinePlaybackResolverProtocol, @unchecked Sendable {
    public static let shared = OnlinePlaybackResolver()
    public static let defaultSpeculativeDelayMs: Int64 = 300
    public static let vipPreferenceDelayMs: Int64 = 600
    public static let trialClipMinBytes: Int64 = 520_000

    private let client: ChinaWeakNetworkClient
    private let gdStudio: GDStudioClient
    private let directProviders: DirectChinaProviders
    private let appleMusicCatalog: AppleMusicCatalogService
    private let sourcesStore: MusicSourcesStoreProtocol
    private let priority: SourcePriorityRanker
    private let localLibraryProvider: (@Sendable () -> [CatalogTrack])?
    private let netEaseAuthProvider: @Sendable () -> (cookie: String?, isVip: Bool)
    private let speculativeDelayMs: Int64
    private let probeSession: URLSession
    private let probeDelegate: NoRedirectProbeDelegate

    private let lock = NSLock()
    private var _appleMusicFallbackEnabledProvider: @Sendable () -> Bool = { false }
    private var _appleMusicStorefrontProvider: @Sendable () -> String = { "cn" }
    private var resolutionCache: [String: (resolution: OnlinePlaybackResolution, expiresAtMs: Int64)] = [:]
    private var cacheEpoch: Int = 0
    private var inFlightPrefetchKeys: Set<String> = []
    private let resolutionCoalescer = InFlightRequestCoalescer<String, OnlinePlaybackResolution>()
    private let prefetchSemaphore = AsyncSemaphore(value: 2)
    private let cacheTTLMs: Int64 = 5 * 60_000

    public init(
        client: ChinaWeakNetworkClient = .shared,
        gdStudio: GDStudioClient = .shared,
        directProviders: DirectChinaProviders = .shared,
        appleMusicCatalog: AppleMusicCatalogService = .shared,
        sourcesStore: MusicSourcesStoreProtocol = MusicSourcesStore(),
        priority: SourcePriorityRanker = SourcePriorityRanker(),
        localLibraryProvider: (@Sendable () -> [CatalogTrack])? = nil,
        netEaseAuthProvider: @escaping @Sendable () -> (cookie: String?, isVip: Bool) = {
            (NetEaseAccountService.shared.currentCookieHeader(), NetEaseAccountService.shared.isVipAuthenticated)
        },
        speculativeDelayMs: Int64 = OnlinePlaybackResolver.defaultSpeculativeDelayMs
    ) {
        self.client = client
        self.gdStudio = gdStudio
        self.directProviders = directProviders
        self.appleMusicCatalog = appleMusicCatalog
        self.sourcesStore = sourcesStore
        self.priority = priority
        self.localLibraryProvider = localLibraryProvider
        self.netEaseAuthProvider = netEaseAuthProvider
        self.speculativeDelayMs = max(0, speculativeDelayMs)
        self.probeDelegate = NoRedirectProbeDelegate()

        let probeConfig = URLSessionConfiguration.ephemeral
        probeConfig.waitsForConnectivity = false
        probeConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        probeConfig.httpMaximumConnectionsPerHost = 8
        probeConfig.timeoutIntervalForRequest = 2.0
        probeConfig.timeoutIntervalForResource = 2.2
        probeConfig.httpShouldSetCookies = false
        probeConfig.httpCookieAcceptPolicy = .never
        self.probeSession = URLSession(configuration: probeConfig, delegate: probeDelegate, delegateQueue: nil)
    }

    deinit {
        probeSession.invalidateAndCancel()
    }

    public func invalidateCache(for url: String? = nil) {
        let shouldCancelCoalesced = lock.withLock { () -> Bool in
            if let url {
                resolutionCache = resolutionCache.filter { $0.value.resolution.playbackUrl != url }
                return false
            } else {
                resolutionCache.removeAll()
                cacheEpoch &+= 1
                return true
            }
        }
        if shouldCancelCoalesced {
            resolutionCoalescer.cancelAll()
        }
    }

    public func setAppleMusicFallbackEnabledProvider(_ provider: @escaping @Sendable () -> Bool) {
        lock.withLock {
            _appleMusicFallbackEnabledProvider = provider
        }
        invalidateCache()
    }

    public func setAppleMusicStorefrontProvider(_ provider: @escaping @Sendable () -> String) {
        lock.withLock {
            _appleMusicStorefrontProvider = provider
        }
    }

    public func isAppleMusicFallbackEnabled() -> Bool {
        let provider: @Sendable () -> Bool = lock.withLock { _appleMusicFallbackEnabledProvider }
        return provider()
    }

    private func currentAppleMusicStorefront() -> String {
        let provider: @Sendable () -> String = lock.withLock { _appleMusicStorefrontProvider }
        return provider()
    }

    // MARK: - Slow Overseas Media Detection & Radio Resolution Helpers

    public static func isSlowOverseasMediaURL(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: trimmed),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        return isSlowOverseasHost(host)
    }

    /// Builds a clean `CatalogTrack` for a HITS Radio program, extracting `providerTrackId` strictly from
    /// real pinned `online://<provider>/<id>` URIs (NEVER leaking `station_track_id` for `editorial` or `audius`).
    public static func radioCatalogTrack(for program: HitsProgram, ignoreDirectURL: Bool = false) -> CatalogTrack {
        var resolvedProvider: String? = {
            let norm = normalizeOnlineProvider(program.provider)
            return norm == "online" ? nil : norm
        }()
        var resolvedTrackId: String? = nil

        if let rawURI = program.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           let components = URLComponents(string: rawURI),
           let scheme = components.scheme?.lowercased(),
           scheme == "online" || scheme == "hits" {
            let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let normHost = normalizeOnlineProvider(rawHost)
            let isPlaceholder = rawHost.isEmpty || placeholderVirtualHosts.contains(rawHost) || normHost == "online"
            if !isPlaceholder {
                let rawPath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let decodedId = (rawPath.removingPercentEncoding ?? rawPath)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !decodedId.isEmpty {
                    resolvedProvider = normHost
                    resolvedTrackId = decodedId
                }
            }
        }

        return CatalogTrack(
            id: "hits:\(program.id)",
            title: program.title,
            artist: program.artist,
            album: program.album.isEmpty ? "HITS Radio" : program.album,
            durationMs: program.durationMs,
            artworkUri: program.coverUrl,
            playbackUri: ignoreDirectURL ? nil : program.audioUrl,
            provider: resolvedProvider,
            providerTrackId: resolvedTrackId,
            isLocal: false
        )
    }

    public func resolveRadioProgram(
        _ program: HitsProgram,
        quality: OnlineQualityPreference = .high320,
        ignoreDirectURL: Bool = false
    ) async -> OnlinePlaybackResolution? {
        let track = Self.radioCatalogTrack(for: program, ignoreDirectURL: ignoreDirectURL)
        guard let res = await resolve(track: track, quality: quality),
              !res.playbackUrl.lowercased().hasPrefix("applemusic://") else { return nil }
        return OnlinePlaybackResolution(
            playbackUrl: res.playbackUrl,
            provider: res.provider,
            headers: res.headers,
            coverUrl: res.coverUrl ?? program.coverUrl,
            durationMs: res.durationMs ?? (program.durationMs > 0 ? program.durationMs : nil),
            candidateKey: res.candidateKey,
            attempt: res.attempt,
            backupSourceName: res.backupSourceName
        )
    }

    public func prefetchRadioProgram(
        _ program: HitsProgram,
        quality: OnlineQualityPreference = .high320,
        audioCache: AudioCacheManagerProtocol? = nil,
        cacheQualityTag: String? = nil
    ) async {
        guard OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else { return }
        let trackId = "hits:\(program.id)"
        let effectiveTag = cacheQualityTag ?? quality.rawValue
        let trackKey = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: effectiveTag)
        if audioCache?.cachedEntry(forKey: trackKey) != nil { return }
        guard let res = await resolveRadioProgram(program, quality: quality),
              let streamURL = URL(string: res.playbackUrl) else {
            return
        }
        if let audioCache {
            _ = await audioCache.precache(
                url: streamURL,
                headers: res.headers,
                trackKey: trackKey,
                expectedDurationMs: program.durationMs > 0 ? program.durationMs : (res.durationMs ?? 0),
                fileExtension: nil
            )
        }
    }

    // MARK: - OnlinePlaybackResolverProtocol

    public func resolve(
        track: CatalogTrack,
        quality: OnlineQualityPreference = .high320
    ) async -> OnlinePlaybackResolution? {
        var overseasDirectCandidate: (url: String, host: String, provider: String)? = nil

        // 1. Direct file or already-resolved non-overseas HTTPS/HTTP audio URL.
        // Slow overseas hosts (e.g. api.audius.co in Mainland China) skip this early return so they enter
        // resolutionCache + resolutionCoalescer and race Mainland China providers cleanly!
        if let direct = track.playbackUri?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: direct) {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "applemusic" {
                guard !track.id.hasPrefix("hits:"),
                      direct.range(of: #"^applemusic://track/[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil else {
                    return nil
                }
                return OnlinePlaybackResolution(
                    playbackUrl: direct,
                    provider: AppleMusicProviderID,
                    headers: [:],
                    coverUrl: track.artworkUri,
                    durationMs: track.durationMs > 0 ? track.durationMs : nil,
                    candidateKey: "apple_music:\(track.providerTrackId ?? track.id)"
                )
            }
            if scheme == "file" {
                return OnlinePlaybackResolution(
                    playbackUrl: direct,
                    provider: normalizeOnlineProvider(track.provider),
                    coverUrl: track.artworkUri,
                    durationMs: track.durationMs > 0 ? track.durationMs : nil
                )
            }
            if (scheme == "https" || scheme == "http") && isPublicMediaStreamURL(direct) {
                if Self.isSlowOverseasMediaURL(direct), let host = url.host?.lowercased() {
                    overseasDirectCandidate = (direct, host, normalizeOnlineProvider(track.provider))
                } else {
                    return OnlinePlaybackResolution(
                        playbackUrl: direct,
                        provider: normalizeOnlineProvider(track.provider),
                        headers: playbackHeaders(for: track.provider ?? "online"),
                        coverUrl: track.artworkUri,
                        durationMs: track.durationMs > 0 ? track.durationMs : nil
                    )
                }
            }
        }

        // Parse descriptor (online://provider/id or track.provider + track.providerTrackId).
        let (provider, providerTrackId) = Self.extractDescriptor(for: track)

        let cacheKey = Self.resolutionCacheKey(for: track, quality: quality)
        if let cached = cachedResolution(for: cacheKey) {
            return cached
        }

        // Synthesize Audius candidate when provider == "audius" (handled through China race + circuit breaker below).
        if overseasDirectCandidate == nil,
           provider == "audius",
           let id = providerTrackId,
           id.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil {
            overseasDirectCandidate = ("https://api.audius.co/v1/tracks/\(id)/stream", "api.audius.co", "audius")
        }

        // 2. Coalesced online multi-source race: deduplicates concurrent prefetch + user playback for the same track.
        if OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline {
            let epochAtStart = currentCacheEpoch()
            let overseasCand = overseasDirectCandidate
            let effectiveProvider = provider == "audius" ? "online" : provider
            let effectiveTrackId = provider == "audius" ? nil : providerTrackId
            if let resolved = await resolutionCoalescer.run(key: cacheKey, operation: { [self] in
                if let hit = self.cachedResolution(for: cacheKey) {
                    return hit
                }
                let primary: OnlinePlaybackResolution?
                if let overseasCand {
                    primary = await self.resolveWithOverseasFallbackRace(
                        track: track,
                        chinaProvider: effectiveProvider,
                        chinaTrackId: effectiveTrackId,
                        overseasURL: overseasCand.url,
                        overseasHost: overseasCand.host,
                        overseasProvider: overseasCand.provider,
                        quality: quality
                    )
                } else {
                    primary = await self.resolveOnline(
                        track: track,
                        provider: effectiveProvider,
                        trackId: effectiveTrackId,
                        quality: quality
                    )
                }
                let fresh: OnlinePlaybackResolution?
                if let primary {
                    fresh = primary
                } else if let localHit = self.resolveFromLocalLibrary(matching: track) {
                    // Prefer local AVPlayer + 10-band EQ copy over Apple Music DRM fallback when available.
                    return localHit
                } else if !track.id.hasPrefix("hits:") && self.isAppleMusicFallbackEnabled() {
                    // Optional Apple Music catalog fallback (strictly excluded for live HITS Radio `hits:` tracks!).
                    fresh = await self.resolveViaAppleMusicCatalogFallback(track: track)
                } else {
                    fresh = nil
                }
                guard let fresh else { return nil }
                self.storeResolution(fresh, for: cacheKey, expectedEpoch: epochAtStart)
                return fresh
            }) {
                return resolved
            }
        }

        // 3. Local library exact match fallback when offline or all online sources fail.
        if let localFallback = resolveFromLocalLibrary(matching: track) {
            return localFallback
        }

        return nil
    }

    private func resolveWithOverseasFallbackRace(
        track: CatalogTrack,
        chinaProvider: String,
        chinaTrackId: String?,
        overseasURL: String,
        overseasHost: String,
        overseasProvider: String,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        if await client.circuitBreaker.isDegraded(host: overseasHost) {
            return await resolveOnline(track: track, provider: chinaProvider, trackId: chinaTrackId, quality: quality)
        }

        let isCNRegion = (Locale.current.region?.identifier ?? "").caseInsensitiveCompare("CN") == .orderedSame
            || containsCjk(track.title) || containsCjk(track.artist)
        let delayMs: Int64 = isCNRegion ? 250 : 0

        return await Self.racePinnedAndSpeculative(
            delayMs: delayMs,
            pinned: { [self] in
                await self.resolveOnline(track: track, provider: chinaProvider, trackId: chinaTrackId, quality: quality)
            },
            speculative: { [self] in
                await self.probeOverseasDirectStream(
                    url: overseasURL,
                    host: overseasHost,
                    provider: overseasProvider,
                    track: track
                )
            }
        )
    }

    private func probeOverseasDirectStream(
        url overseasURL: String,
        host overseasHost: String,
        provider overseasProvider: String,
        track: CatalogTrack
    ) async -> OnlinePlaybackResolution? {
        if Task.isCancelled { return nil }
        if await client.circuitBreaker.isDegraded(host: overseasHost) { return nil }

        let result: (finalURL: String, status: Int)? = await withTaskGroup(of: (finalURL: String, status: Int)?.self) { group in
            group.addTask { [self] in
                await self.probeAudioURL(url: overseasURL, durationMs: track.durationMs, provider: overseasProvider)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                return nil
            }
            var winner: (finalURL: String, status: Int)?
            for await candidate in group {
                if let candidate {
                    winner = candidate
                    group.cancelAll()
                    break
                } else {
                    group.cancelAll()
                    break
                }
            }
            return winner
        }

        if Task.isCancelled { return nil }
        if let probed = result {
            await client.circuitBreaker.recordSuccess(host: overseasHost)
            return OnlinePlaybackResolution(
                playbackUrl: probed.finalURL,
                provider: overseasProvider,
                headers: playbackHeaders(for: overseasProvider),
                coverUrl: track.artworkUri,
                durationMs: track.durationMs > 0 ? track.durationMs : nil,
                candidateKey: "overseas:\(overseasProvider):\(track.id)"
            )
        }
        await client.circuitBreaker.recordTransientFailure(host: overseasHost)
        return nil
    }

    /// Silently pre-resolves online stream URLs for visible Trends/Search tracks and upcoming queue tracks
    /// so tapping play starts almost instantaneously. Deduplicates in-flight & already-cached tracks.
    public func prefetch(tracks: [CatalogTrack], quality: OnlineQualityPreference = .high320) async {
        prefetchInBackground(tracks: tracks, quality: quality, maxCount: 4)
    }

    public func prefetchInBackground(
        tracks: [CatalogTrack],
        quality: OnlineQualityPreference = .high320,
        maxCount: Int = 4
    ) {
        guard OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else { return }
        let eligible = tracks.filter { !$0.isLocal }.prefix(max(1, maxCount))
        for track in eligible {
            if let direct = track.playbackUri?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !Self.isSlowOverseasMediaURL(direct),
               (direct.hasPrefix("https://") || direct.hasPrefix("http://") || direct.hasPrefix("file://") || direct.hasPrefix("applemusic://")) {
                continue
            }
            let cacheKey = Self.resolutionCacheKey(for: track, quality: quality)
            if cachedResolution(for: cacheKey) != nil { continue }

            let inserted = lock.withLock {
                inFlightPrefetchKeys.insert(cacheKey).inserted
            }
            guard inserted else { continue }

            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.withLock {
                        _ = self.inFlightPrefetchKeys.remove(cacheKey)
                    }
                }
                _ = try? await self.prefetchSemaphore.withPermit { [self] () async -> Bool in
                    _ = await self.resolve(track: track, quality: quality)
                    return true
                }
            }
        }
    }

    public static func isGDStudioGroup(_ group: SourceGroup) -> Bool {
        group.isGdStudioGroup ||
            group.id.hasPrefix("builtin-gdstudio") ||
            group.sources.contains(where: { $0.url.contains("music-api.gdstudio.xyz") })
    }

    public static func isDirectNativeGroup(_ group: SourceGroup) -> Bool {
        group.id == "builtin-netease-direct" || group.id == "builtin-china-direct"
    }

    public func checkAllSources(sampleTrack: CatalogTrack? = nil) async -> [String: SourceCheckResult] {
        await checkSourceGroups(sourcesStore.groups, sampleTrack: sampleTrack)
    }

    public func checkSourceGroups(
        _ targetGroups: [SourceGroup],
        sampleTrack: CatalogTrack? = nil
    ) async -> [String: SourceCheckResult] {
        guard !targetGroups.isEmpty else { return [:] }
        let gate = AsyncSemaphore(value: 4)
        return await withTaskGroup(of: (String, SourceCheckResult).self) { group in
            for sg in targetGroups {
                group.addTask { [self] in
                    let result = (try? await gate.withPermit { [self] () async -> SourceCheckResult in
                        await self.checkSourceGroup(sg, sampleTrack: sampleTrack)
                    }) ?? SourceCheckResult(title: "", provider: sg.providers.joined(separator: " / "), outcome: "timeout", httpStatus: nil, elapsedMs: 0)
                    return (sg.id, result)
                }
            }
            var results: [String: SourceCheckResult] = [:]
            for await (id, res) in group {
                results[id] = res
            }
            return results
        }
    }

    public func checkSourceGroup(_ group: SourceGroup, sampleTrack: CatalogTrack?) async -> SourceCheckResult {
        let providersLabel = group.providers.joined(separator: " / ")
        var probes: [(track: CatalogTrack, provider: String, trackId: String)] = []

        if let sample = sampleTrack {
            let (rawProvider, rawId) = Self.extractDescriptor(for: sample)
            if let trackId = rawId, !trackId.isEmpty,
               group.sources.contains(where: { $0.provider == rawProvider }) {
                probes.append((sample, rawProvider, trackId))
            }
        }
        probes.append(contentsOf: Self.defaultCheckSamples(for: group))

        // Deduplicate probes by provider:trackId preserving priority order.
        var seenProbeKeys = Set<String>()
        probes = probes.filter { seenProbeKeys.insert("\($0.provider):\($0.trackId)").inserted }

        guard !probes.isEmpty else {
            return SourceCheckResult(title: sampleTrack?.title ?? "", provider: providersLabel, outcome: "need-track", httpStatus: nil, elapsedMs: 0)
        }

        let startedAt = monotonicMillis()
        var lastOutcome = "unavailable"
        var lastStatus: Int?
        var lastTitle = probes[0].track.title
        var lastProvider = probes[0].provider

        let isGD = Self.isGDStudioGroup(group)
        let isDirect = Self.isDirectNativeGroup(group)
        for probe in probes.prefix(isGD ? 6 : 4) {
            if Task.isCancelled {
                return SourceCheckResult(title: probe.track.title, provider: probe.provider, outcome: "cancelled", httpStatus: nil, elapsedMs: max(0, monotonicMillis() - startedAt))
            }
            let probeStart = monotonicMillis()
            if isDirect {
                if let _ = await resolveViaDirectNative(
                    provider: probe.provider,
                    trackId: probe.trackId,
                    track: probe.track,
                    quality: .high320
                ) {
                    return SourceCheckResult(
                        title: probe.track.title,
                        provider: probe.provider,
                        outcome: "ready",
                        httpStatus: 200,
                        elapsedMs: max(1, monotonicMillis() - probeStart),
                        matchedProvider: probe.provider
                    )
                }
                lastOutcome = "no-url"
                lastTitle = probe.track.title
                lastProvider = probe.provider
            } else if isGD {
                if let _ = await resolveViaGDStudioDirect(
                    provider: probe.provider,
                    trackId: probe.trackId,
                    track: probe.track,
                    quality: .high320
                ) {
                    return SourceCheckResult(
                        title: probe.track.title,
                        provider: probe.provider,
                        outcome: "ready",
                        httpStatus: 200,
                        elapsedMs: max(1, monotonicMillis() - probeStart),
                        matchedProvider: probe.provider
                    )
                }
                lastOutcome = "no-url"
                lastTitle = probe.track.title
                lastProvider = probe.provider
            } else {
                let (resolution, outcome, status) = await resolveWithGroup(
                    group: group,
                    track: probe.track,
                    provider: probe.provider,
                    trackId: probe.trackId,
                    quality: .high320
                )
                if resolution != nil {
                    return SourceCheckResult(
                        title: probe.track.title,
                        provider: probe.provider,
                        outcome: "ready",
                        httpStatus: status ?? 200,
                        elapsedMs: max(1, monotonicMillis() - probeStart),
                        matchedProvider: probe.provider
                    )
                }
                lastOutcome = outcome
                lastStatus = status
                lastTitle = probe.track.title
                lastProvider = probe.provider
            }
        }

        if isDirect {
            for p in group.providers where Set(["netease", "kuwo", "migu", "kugou", "qq"]).contains(p) {
                if Task.isCancelled { break }
                let searchStart = monotonicMillis()
                let hits = await directProviders.search(provider: p, query: "陈奕迅 十年")
                for hit in hits.prefix(2) {
                    let catalog = hit.toCatalogTrack()
                    if let _ = await resolveViaDirectNative(provider: p, trackId: hit.id, track: catalog, quality: .high320) {
                        return SourceCheckResult(
                            title: hit.title.isEmpty ? "十年" : hit.title,
                            provider: p,
                            outcome: "ready",
                            httpStatus: 200,
                            elapsedMs: max(1, monotonicMillis() - searchStart),
                            matchedProvider: p
                        )
                    }
                }
            }
        }

        // For multi-platform GDStudio groups, fall back to search -> url across supported providers if direct IDs missed.
        if isGD {
            let searchProviders = group.providers.filter { $0 != "audius" }
            let queries = [("陈奕迅 十年", "十年"), ("薛之谦 演员", "演员")]
            for (query, fallbackTitle) in queries {
                if Task.isCancelled { break }
                let searchStart = monotonicMillis()
                let hits = await gdStudio.search(
                    query: query,
                    sources: searchProviders.isEmpty ? GDStudioClient.defaultSearchSources : searchProviders.map(GDStudioClient.mapProviderToGDSource),
                    count: 5
                )
                for hit in hits.prefix(3) {
                    let catalog = hit.toCatalogTrack()
                    if let _ = await resolveViaGDStudioDirect(
                        provider: hit.provider,
                        trackId: hit.id,
                        track: catalog,
                        quality: .high320
                    ) {
                        return SourceCheckResult(
                            title: hit.title.isEmpty ? fallbackTitle : hit.title,
                            provider: hit.provider,
                            outcome: "ready",
                            httpStatus: 200,
                            elapsedMs: max(1, monotonicMillis() - searchStart),
                            matchedProvider: hit.provider
                        )
                    }
                }
            }
        }

        let elapsed = max(0, monotonicMillis() - startedAt)
        return SourceCheckResult(
            title: lastTitle,
            provider: lastProvider,
            outcome: lastOutcome,
            httpStatus: lastStatus,
            elapsedMs: elapsed
        )
    }

    /// Multi-song well-known broadly playable probe list across all supported Mainland China providers.
    /// Avoids VIP/copyright-locked NetEase tracks like 186016 (晴天) so source health checks reflect real availability.
    public static func defaultCheckSamples(for group: SourceGroup) -> [(track: CatalogTrack, provider: String, trackId: String)] {
        let providers = group.providers
        var list: [(CatalogTrack, String, String)] = []

        if providers.contains("netease") {
            let neTracks: [(String, String, String, String, Int64)] = [
                ("65528", "十年", "陈奕迅", "黑白灰", 205_000),
                ("65766", "富士山下", "陈奕迅", "What's Going On...?", 259_000),
                ("32507038", "演员", "薛之谦", "绅士", 261_000),
                ("569200213", "消愁", "毛不易", "平凡的一天", 261_000)
            ]
            for (id, title, artist, album, dur) in neTracks {
                let t = CatalogTrack(id: "netease:\(id)", title: title, artist: artist, album: album, durationMs: dur, provider: "netease", providerTrackId: id)
                list.append((t, "netease", id))
            }
        }
        if providers.contains("qq") {
            let qqTracks: [(String, String, String, String, Int64)] = [
                ("001OyHbk2MSIi4", "十年", "陈奕迅", "黑白灰", 205_000),
                ("0039MnYb0qxYhV", "晴天", "周杰伦", "叶惠美", 269_000)
            ]
            for (mid, title, artist, album, dur) in qqTracks {
                let t = CatalogTrack(id: "qq:\(mid)", title: title, artist: artist, album: album, durationMs: dur, provider: "qq", providerTrackId: mid)
                list.append((t, "qq", mid))
            }
        }
        if providers.contains("kuwo") {
            let kwTracks: [(String, String, String, String, Int64)] = [
                ("324244", "十年", "陈奕迅", "黑白灰", 205_000),
                ("6235776", "演员", "薛之谦", "绅士", 261_000),
                ("228908", "晴天", "周杰伦", "叶惠美", 269_000)
            ]
            for (id, title, artist, album, dur) in kwTracks {
                let t = CatalogTrack(id: "kuwo:\(id)", title: title, artist: artist, album: album, durationMs: dur, provider: "kuwo", providerTrackId: id)
                list.append((t, "kuwo", id))
            }
        }
        if providers.contains("migu") {
            let t = CatalogTrack(id: "migu:60054701923", title: "十年", artist: "陈奕迅", album: "黑白灰", durationMs: 205_000, provider: "migu", providerTrackId: "60054701923")
            list.append((t, "migu", "60054701923"))
        }
        if providers.contains("joox") {
            let t = CatalogTrack(id: "joox:65528", title: "十年", artist: "陈奕迅", album: "黑白灰", durationMs: 205_000, provider: "joox", providerTrackId: "65528")
            list.append((t, "joox", "65528"))
        }
        if list.isEmpty, let first = providers.first {
            let t = CatalogTrack(id: "\(first):65528", title: "十年", artist: "陈奕迅", album: "黑白灰", durationMs: 205_000, provider: first, providerTrackId: "65528")
            list.append((t, first, "65528"))
        }
        return list
    }

    public static func defaultCheckSample(for group: SourceGroup) -> (track: CatalogTrack, provider: String, trackId: String)? {
        defaultCheckSamples(for: group).first
    }

    public func importSource(data: Data, subscriptionUrl: String? = nil) async throws -> SourceGroup {
        guard data.count <= LxSourceEngine.maxScriptBytes else {
            throw MusicSourceImportError.invalidData("文件大小超过 1MB 限制")
        }
        if let sub = subscriptionUrl, !isPublicHTTPSURL(sub) {
            throw MusicSourceImportError.invalidURL
        }
        let cleanedData: Data
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            cleanedData = data.dropFirst(3)
        } else {
            cleanedData = data
        }
        guard let text = String(data: cleanedData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            throw MusicSourceImportError.invalidData("不是有效的 UTF-8 文本")
        }

        let parsedGroup: SourceGroup
        if text.hasPrefix("{") {
            guard cleanedData.count <= 65_536 else {
                throw MusicSourceImportError.invalidData("JSON 配置文件过大")
            }
            guard let jsonObj = try? JSONSerialization.jsonObject(with: cleanedData) as? [String: Any] else {
                throw MusicSourceImportError.invalidData("JSON 格式无效")
            }
            parsedGroup = try parseCustomJSONSourceGroup(jsonObj, subscription: subscriptionUrl)
        } else {
            parsedGroup = try LxSourceEngine.inspect(script: text, subscription: subscriptionUrl)
        }

        let saved = sourcesStore.upsertCustomGroup(parsedGroup)
        guard saved else { throw MusicSourceImportError.duplicateName }
        priority.resetAll()
        return parsedGroup
    }

    public func subscribeSource(url: URL) async throws -> SourceGroup {
        guard isPublicHTTPSURL(url.absoluteString) else {
            throw MusicSourceImportError.invalidURL
        }
        let response = try await client.get(
            url: url,
            headers: ["Accept": "*/*"],
            timeout: .publicHome,
            maxBytes: LxSourceEngine.maxScriptBytes,
            maxRetries: 1
        )
        guard (200...299).contains(response.status) else {
            throw MusicSourceImportError.invalidData("HTTP \(response.status)")
        }
        return try await importSource(data: response.data, subscriptionUrl: url.absoluteString)
    }

    // MARK: - Multi-Source Resolution Engine (Desktop 300ms Speculative Cross-Platform Race)

    /// Desktop PrismWave `OnlinePlaybackResolver.cs` 300ms speculative race using ONE structured TaskGroup:
    /// - Fast pinned hit (< delayMs): returns immediately with ZERO speculative traffic and cancels timer.
    /// - Fast pinned miss (< delayMs, e.g. NetEase VIP 30s snippet): launches speculative IMMEDIATELY (0ms wasted).
    /// - Slow pinned (> delayMs): launches speculative in parallel at `delayMs`; first non-nil result cancels the loser immediately.
    public static func racePinnedAndSpeculative<T: Sendable>(
        delayMs: Int64 = defaultSpeculativeDelayMs,
        pinned: @escaping @Sendable () async -> T?,
        speculative: @escaping @Sendable () async -> T?
    ) async -> T? {
        if Task.isCancelled { return nil }

        return await withTaskGroup(of: SpeculativeRaceEvent<T>?.self) { group in
            group.addTask {
                .pinned(await pinned())
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(0, delayMs)) * 1_000_000)
                    return .timer
                } catch {
                    return nil
                }
            }

            var speculativeStarted = false

            for await maybeEvent in group {
                guard let event = maybeEvent else { continue }
                switch event {
                case .pinned(let hit):
                    if let hit {
                        group.cancelAll()
                        return hit
                    }
                    if !speculativeStarted && !Task.isCancelled {
                        speculativeStarted = true
                        group.addTask {
                            .speculative(await speculative())
                        }
                    }

                case .timer:
                    if !speculativeStarted && !Task.isCancelled {
                        speculativeStarted = true
                        group.addTask {
                            .speculative(await speculative())
                        }
                    }

                case .speculative(let hit):
                    if let hit {
                        group.cancelAll()
                        return hit
                    }
                }
            }
            return nil
        }
    }

    private func isDirectNetEaseEnabled() -> Bool {
        !sourcesStore.groups.contains { $0.id == "builtin-netease-direct" && !$0.enabled }
    }

    private func isDirectChinaEnabled() -> Bool {
        !sourcesStore.groups.contains { $0.id == "builtin-china-direct" && !$0.enabled }
    }

    private func resolveOnline(
        track: CatalogTrack,
        provider: String,
        trackId: String?,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        let auth = netEaseAuthProvider()

        // When user has an authenticated NetEase VIP account AND NetEase Direct is enabled, give NetEase VIP top priority (600ms preference window):
        // - Pinned NetEase track -> try authenticated NetEase VIP first for 600ms before third-party fallbacks.
        // - Non-NetEase / editorial track -> search NetEase FIRST and play directly from user's NetEase VIP!
        if auth.isVip && (auth.cookie?.isEmpty == false) && isDirectNetEaseEnabled() {
            if provider == "netease", let trackId, !trackId.isEmpty {
                return await Self.racePinnedAndSpeculative(
                    delayMs: max(speculativeDelayMs, Self.vipPreferenceDelayMs),
                    pinned: { [self] in
                        await self.resolveViaDirectNative(provider: "netease", trackId: trackId, track: track, quality: quality)
                    },
                    speculative: { [self] in
                        await self.resolvePinnedFallbacksAndCrossPlatform(track: track, provider: provider, trackId: trackId, quality: quality)
                    }
                )
            } else {
                return await Self.racePinnedAndSpeculative(
                    delayMs: max(speculativeDelayMs, Self.vipPreferenceDelayMs),
                    pinned: { [self] in
                        await self.resolveViaNetEaseVipSearch(track: track, quality: quality)
                    },
                    speculative: { [self] in
                        if let trackId, !trackId.isEmpty {
                            return await Self.racePinnedAndSpeculative(
                                delayMs: self.speculativeDelayMs,
                                pinned: { [self] in
                                    await self.resolvePinned(track: track, provider: provider, trackId: trackId, quality: quality, skipDirectNetEase: true)
                                },
                                speculative: { [self] in
                                    await self.resolveCrossPlatform(track: track, preferredProvider: provider, quality: quality, skipDirectNetEase: true)
                                }
                            )
                        }
                        return await self.resolveCrossPlatform(track: track, preferredProvider: provider, quality: quality, skipDirectNetEase: true)
                    }
                )
            }
        }

        guard let trackId, !trackId.isEmpty else {
            return await resolveCrossPlatform(track: track, preferredProvider: provider, quality: quality)
        }

        return await Self.racePinnedAndSpeculative(
            delayMs: speculativeDelayMs,
            pinned: { [self] in
                await self.resolvePinned(track: track, provider: provider, trackId: trackId, quality: quality)
            },
            speculative: { [self] in
                await self.resolveCrossPlatform(track: track, preferredProvider: provider, quality: quality)
            }
        )
    }

    private func resolvePinnedFallbacksAndCrossPlatform(
        track: CatalogTrack,
        provider: String,
        trackId: String,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        await withTaskGroup(of: OnlinePlaybackResolution?.self) { group in
            group.addTask { [self] in
                await self.resolvePinned(track: track, provider: provider, trackId: trackId, quality: quality, skipDirectNetEase: true)
            }
            group.addTask { [self] in
                await self.resolveCrossPlatform(track: track, preferredProvider: provider, quality: quality, skipDirectNetEase: true)
            }
            for await candidate in group {
                if let ready = candidate {
                    group.cancelAll()
                    return ready
                }
            }
            return nil
        }
    }

    private func resolveViaNetEaseVipSearch(
        track: CatalogTrack,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        let cleanTitle = stripTitleBracketsAndSuffixes(track.title)
        let effectiveTitle = cleanTitle.isEmpty ? track.title : cleanTitle
        let query = [effectiveTitle, primaryArtistHint(track.artist)]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let hits = await directProviders.search(provider: "netease", query: query)
        let ranked = rankDirectHits(hits, for: track)
        guard !ranked.isEmpty else { return nil }
        return await withTaskGroup(of: OnlinePlaybackResolution?.self) { group in
            for hit in ranked.prefix(2) {
                group.addTask { [self] in
                    await self.resolveViaDirectNative(
                        provider: "netease",
                        trackId: hit.id,
                        track: track,
                        quality: quality,
                        fallbackCover: hit.coverUrl,
                        fallbackDurationMs: hit.durationMs
                    )
                }
            }
            for await candidate in group {
                if let ready = candidate {
                    group.cancelAll()
                    return ready
                }
            }
            return nil
        }
    }

    private func resolvePinned(
        track: CatalogTrack,
        provider: String,
        trackId: String,
        quality: OnlineQualityPreference,
        skipDirectNetEase: Bool = false
    ) async -> OnlinePlaybackResolution? {
        let matchingGroups = sourcesStore.enabledGroups(for: provider)
            .map { (group: $0, rank: priority.rank("\(provider):\($0.name)")) }
            .filter { $0.rank.isFinite }
            .sorted { $0.rank < $1.rank }
            .map(\.group)

        let gdEnabled = sourcesStore.groups.contains { $0.enabled && Self.isGDStudioGroup($0) }
        let directNetEaseEnabled = isDirectNetEaseEnabled()
        let directChinaEnabled = isDirectChinaEnabled()
        let nativeAllowedForProvider: Bool = {
            if provider == "netease" { return directNetEaseEnabled }
            if Set(["kuwo", "migu", "kugou"]).contains(provider) { return directChinaEnabled }
            return provider == "qq"
        }()
        let gdSupported = Set(["netease", "kuwo", "joox", "kugou", "migu", "qq"]).contains(provider)

        return await withTaskGroup(of: OnlinePlaybackResolution?.self) { group in
            // 1. Direct Native China Resolver (100-300ms; NetEase strictly rejects 30s VIP freeTrialInfo).
            if nativeAllowedForProvider && !(skipDirectNetEase && provider == "netease") {
                group.addTask { [self] in
                    await self.resolveViaDirectNative(
                        provider: provider,
                        trackId: trackId,
                        track: track,
                        quality: quality
                    )
                }
            }
            // 2. GDStudio Direct on dedicated 6-slot playback lane.
            if gdEnabled && gdSupported {
                group.addTask { [self] in
                    await self.resolveViaGDStudioDirect(
                        provider: provider,
                        trackId: trackId,
                        track: track,
                        quality: quality
                    )
                }
            }
            // 3. Enabled Backup SourceGroups (OIAPI, Xunhuisi, Meting, Custom JSON, LX JS).
            for sg in matchingGroups.filter({ !Self.isGDStudioGroup($0) && !Self.isDirectNativeGroup($0) }).prefix(4) {
                group.addTask { [self] in
                    let (res, _, _) = await self.resolveWithGroup(
                        group: sg,
                        track: track,
                        provider: provider,
                        trackId: trackId,
                        quality: quality
                    )
                    return res
                }
            }
            for await candidate in group {
                if let ready = candidate {
                    group.cancelAll()
                    return ready
                }
            }
            return nil
        }
    }

    /// Parallel cross-platform search-and-resolve across Direct Kuwo, Migu, Kugou, QQ, and GDStudio (`kuwo`/`netease`/`joox`/`tencent`).
    /// Each platform streams independently and races its top 2 ranked hits IN PARALLEL — first verified full-track stream wins immediately!
    private func resolveCrossPlatform(
        track: CatalogTrack,
        preferredProvider: String,
        quality: OnlineQualityPreference,
        skipDirectNetEase: Bool = false
    ) async -> OnlinePlaybackResolution? {
        let cleanTitle = stripTitleBracketsAndSuffixes(track.title)
        let effectiveTitle = cleanTitle.isEmpty ? track.title : cleanTitle
        let query = [effectiveTitle, primaryArtistHint(track.artist)]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        var nativeProviders: [String] = []
        if !skipDirectNetEase && isDirectNetEaseEnabled() {
            nativeProviders.append("netease")
        }
        if isDirectChinaEnabled() {
            nativeProviders.append(contentsOf: ["kuwo", "migu", "kugou"])
        }
        nativeProviders.append("qq")
        let gdEnabled = sourcesStore.groups.contains { $0.enabled && Self.isGDStudioGroup($0) }
        let gdSources = gdEnabled ? ["kuwo", "netease", "joox", "tencent"] : []

        return await withTaskGroup(of: OnlinePlaybackResolution?.self) { group in
            // Direct native Mainland China platform races (no GDStudio bottleneck).
            for p in nativeProviders {
                group.addTask { [self] in
                    await self.searchAndResolveNativeProvider(provider: p, query: query, track: track, quality: quality)
                }
            }
            // Parallel per-source GDStudio playback-lane races.
            for src in gdSources {
                group.addTask { [self] in
                    await self.searchAndResolveGDStudioSource(source: src, query: query, track: track, quality: quality)
                }
            }
            for await candidate in group {
                if let ready = candidate {
                    group.cancelAll()
                    return ready
                }
            }
            return nil
        }
    }

    private func searchAndResolveNativeProvider(
        provider: String,
        query: String,
        track: CatalogTrack,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        if Task.isCancelled { return nil }
        let hits = await directProviders.search(provider: provider, query: query)
        let ranked = rankDirectHits(hits, for: track)
        guard !ranked.isEmpty else { return nil }

        return await withTaskGroup(of: OnlinePlaybackResolution?.self) { group in
            for hit in ranked.prefix(2) {
                group.addTask { [self] in
                    if Task.isCancelled { return nil }
                    if let directURL = hit.directAudioUrl,
                       let probed = await self.probeAudioURL(url: directURL, durationMs: hit.durationMs > 0 ? hit.durationMs : track.durationMs, provider: provider) {
                        return OnlinePlaybackResolution(
                            playbackUrl: probed.finalURL,
                            provider: provider,
                            headers: playbackHeaders(for: provider),
                            coverUrl: track.artworkUri ?? hit.coverUrl,
                            durationMs: hit.durationMs > 0 ? hit.durationMs : (track.durationMs > 0 ? track.durationMs : nil),
                            candidateKey: "direct:\(provider):\(hit.id)",
                            backupSourceName: "\(provider.uppercased())直连"
                        )
                    }
                    if let direct = await self.resolveViaDirectNative(
                        provider: provider,
                        trackId: hit.id,
                        track: track,
                        quality: quality,
                        fallbackCover: hit.coverUrl,
                        fallbackDurationMs: hit.durationMs,
                        mediaMid: hit.mediaMid
                    ) {
                        return direct
                    }
                    let backups = self.sourcesStore.enabledGroups(for: provider).filter { !Self.isGDStudioGroup($0) && !Self.isDirectNativeGroup($0) }
                    for sg in backups.prefix(1) {
                        let (res, _, _) = await self.resolveWithGroup(
                            group: sg,
                            track: track,
                            provider: provider,
                            trackId: hit.id,
                            quality: quality
                        )
                        if let res { return res }
                    }
                    return nil
                }
            }
            for await candidate in group {
                if let ready = candidate {
                    group.cancelAll()
                    return ready
                }
            }
            return nil
        }
    }

    private func searchAndResolveGDStudioSource(
        source: String,
        query: String,
        track: CatalogTrack,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        if Task.isCancelled { return nil }
        let hits = await gdStudio.searchSingleSource(source: source, query: query, count: 6, lane: .playback)
        let ranked = rankSearchHits(hits, for: track)
        guard !ranked.isEmpty else { return nil }

        return await withTaskGroup(of: OnlinePlaybackResolution?.self) { group in
            for hit in ranked.prefix(2) {
                group.addTask { [self] in
                    if Task.isCancelled { return nil }
                    let mappedProvider = normalizeOnlineProvider(hit.provider)
                    return await self.resolveViaGDStudioDirect(
                        provider: mappedProvider,
                        trackId: hit.id,
                        track: track,
                        quality: quality
                    )
                }
            }
            for await candidate in group {
                if let ready = candidate {
                    group.cancelAll()
                    return ready
                }
            }
            return nil
        }
    }

    private func resolveViaDirectNative(
        provider: String,
        trackId: String,
        track: CatalogTrack,
        quality: OnlineQualityPreference = .high320,
        fallbackCover: String? = nil,
        fallbackDurationMs: Int64 = 0,
        mediaMid: String? = nil
    ) async -> OnlinePlaybackResolution? {
        let routeKey = "direct:\(provider)"
        let startedAt = monotonicMillis()
        let effectiveDuration = track.durationMs > 0 ? track.durationMs : fallbackDurationMs
        let cookieHeader = provider == "netease" ? netEaseAuthProvider().cookie : nil
        guard let raw = await directProviders.resolveDirect(
            provider: provider,
            trackId: trackId,
            coverUrl: track.artworkUri ?? fallbackCover,
            durationMs: effectiveDuration,
            quality: quality,
            netEaseCookieHeader: cookieHeader,
            mediaMid: mediaMid
        ) else {
            priority.failed(routeKey)
            return nil
        }
        guard let probed = await probeAudioURL(url: raw.playbackUrl, durationMs: effectiveDuration, provider: provider) else {
            priority.failed(routeKey)
            return nil
        }
        priority.ready(routeKey, milliseconds: Double(max(1, monotonicMillis() - startedAt)))
        return OnlinePlaybackResolution(
            playbackUrl: probed.finalURL,
            provider: raw.provider,
            headers: raw.headers,
            coverUrl: raw.coverUrl ?? track.artworkUri ?? fallbackCover,
            durationMs: raw.durationMs ?? (effectiveDuration > 0 ? effectiveDuration : nil),
            candidateKey: raw.candidateKey,
            backupSourceName: raw.backupSourceName
        )
    }

    private func resolveViaGDStudioDirect(
        provider: String,
        trackId: String,
        track: CatalogTrack,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        let routeKey = "gdstudio:\(provider)"
        let startedAt = monotonicMillis()
        guard let url = await gdStudio.resolveStreamURL(
            source: provider,
            trackId: trackId,
            quality: quality,
            expectedDurationMs: track.durationMs
        ) else {
            priority.failed(routeKey)
            return nil
        }
        guard let probed = await probeAudioURL(url: url, durationMs: track.durationMs, provider: provider) else {
            priority.failed(routeKey)
            return nil
        }
        priority.ready(routeKey, milliseconds: Double(max(1, monotonicMillis() - startedAt)))
        return OnlinePlaybackResolution(
            playbackUrl: probed.finalURL,
            provider: provider,
            headers: playbackHeaders(for: provider),
            coverUrl: track.artworkUri,
            durationMs: track.durationMs > 0 ? track.durationMs : nil,
            candidateKey: "gdstudio:\(provider):\(trackId)",
            backupSourceName: "GDStudio · 多源聚合"
        )
    }

    private func resolveWithGroup(
        group: SourceGroup,
        track: CatalogTrack,
        provider: String,
        trackId: String,
        quality: OnlineQualityPreference
    ) async -> (OnlinePlaybackResolution?, String, Int?) {
        let routeKey = "\(provider):\(group.name)"
        let matchingSources = group.sources.filter { $0.provider == provider }
        var outcome = "unavailable"
        var httpStatus: Int?

        for source in matchingSources {
            if Task.isCancelled { return (nil, "cancelled", httpStatus) }
            let startedAt = monotonicMillis()
            outcome = "invalid-url"
            httpStatus = nil

            do {
                let rawAudioURL: String?
                if let script = group.script, !script.isEmpty {
                    do {
                        rawAudioURL = try await LxSourceEngine.resolve(
                            script: script,
                            sourceKey: source.name,
                            track: track,
                            trackId: trackId,
                            quality: quality
                        )
                    } catch LxSourceError.timeout {
                        outcome = "timeout"
                        priority.failed(routeKey)
                        continue
                    } catch {
                        outcome = "script-error"
                        continue
                    }
                } else {
                    let expanded = source.url.replacingOccurrences(of: "{id}", with: urlEncodeQueryComponent(trackId))
                    guard let lookupURL = URL(string: expanded), isPublicHTTPSURL(expanded) else {
                        outcome = "invalid-url"
                        continue
                    }
                    let response = try await client.get(
                        url: lookupURL,
                        headers: ["Accept": "application/json"],
                        timeout: .onlineResolve,
                        maxBytes: 512 * 1024,
                        maxRetries: 0
                    )
                    httpStatus = response.status
                    if [301, 302, 303, 307, 308].contains(response.status),
                       let loc = response.redirectLocation,
                       let redirectTarget = URL(string: loc, relativeTo: lookupURL)?.absoluteURL {
                        rawAudioURL = redirectTarget.absoluteString
                    } else {
                        guard (200...299).contains(response.status) else {
                            outcome = "http"
                            if response.status == 408 || response.status == 429 || response.status >= 500 {
                                priority.failed(routeKey)
                            }
                            continue
                        }
                        guard let jsonRoot = try? JSONSerialization.jsonObject(with: response.data) else {
                            outcome = "parse-error"
                            continue
                        }
                        if let idPath = source.idPath, !idPath.isEmpty,
                           readJSONPath(jsonRoot, path: idPath) != trackId {
                            outcome = "id-mismatch"
                            continue
                        }
                        if let titlePath = source.titlePath, !titlePath.isEmpty {
                            let returnedTitle = readJSONPath(jsonRoot, path: titlePath) ?? ""
                            if !sameNormalizedTitle(returnedTitle, track.title) {
                                outcome = "title-mismatch"
                                continue
                            }
                        }
                        rawAudioURL = readJSONPath(jsonRoot, path: source.urlPath)
                            ?? readJSONPath(jsonRoot, path: "0.\(source.urlPath)")
                    }
                }

                guard let normalized = normalizeAudioStreamURL(rawAudioURL) else {
                    outcome = rawAudioURL == nil ? "no-url" : "invalid-url"
                    continue
                }

                guard let probe = await probeAudioURL(url: normalized, durationMs: track.durationMs, provider: provider) else {
                    outcome = "probe-failed"
                    continue
                }

                priority.ready(routeKey, milliseconds: Double(max(1, monotonicMillis() - startedAt)))
                let resolution = OnlinePlaybackResolution(
                    playbackUrl: probe.finalURL,
                    provider: provider,
                    headers: playbackHeaders(for: provider),
                    coverUrl: track.artworkUri,
                    durationMs: track.durationMs > 0 ? track.durationMs : nil,
                    candidateKey: "backup:\(sha256Hex(probe.finalURL))",
                    backupSourceName: group.name
                )
                return (resolution, "ready", probe.status)
            } catch is CancellationError {
                return (nil, "cancelled", httpStatus)
            } catch WeakNetworkError.timeout {
                outcome = "timeout"
                priority.failed(routeKey)
            } catch {
                outcome = "network-error"
                priority.failed(routeKey)
            }
        }

        return (nil, outcome, httpStatus)
    }

    /// Fast 2.0s streaming audio probe using `URLSession.bytes(for:)` + `Range: bytes=0-127`.
    /// - Reads ONLY the first 16 bytes so CDNs that ignore `Range` never stall or fail with `.sizeExceeded`.
    /// - For originally `http://` public China music CDN URLs (`sycdn.kuwo.cn`, `freetyst.nf.migu.cn`, `ws.stream.qqmusic.qq.com`, etc.),
    ///   races `https://` at 0ms with a staggered `http://` fallback at 250ms (or immediately on HTTPS failure) — zero 2.0s port-443 blackhole stall!
    public func probeAudioURL(
        url initialURL: String,
        durationMs: Int64,
        provider: String = "online"
    ) async -> (finalURL: String, status: Int)? {
        guard isPublicMediaStreamURL(initialURL) else { return nil }
        let isOriginalHTTP = initialURL.lowercased().hasPrefix("http://")
        guard isOriginalHTTP else {
            return await probeSingleCandidate(url: initialURL, durationMs: durationMs, provider: provider)
        }
        let httpsCandidate = "https://" + initialURL.dropFirst(7)
        let probed: ProbedStream? = await Self.racePinnedAndSpeculative(
            delayMs: 250,
            pinned: { [self] in
                guard let hit = await self.probeSingleCandidate(url: httpsCandidate, durationMs: durationMs, provider: provider) else {
                    return nil
                }
                return ProbedStream(finalURL: hit.finalURL, status: hit.status)
            },
            speculative: { [self] in
                guard let hit = await self.probeSingleCandidate(url: initialURL, durationMs: durationMs, provider: provider) else {
                    return nil
                }
                return ProbedStream(finalURL: hit.finalURL, status: hit.status)
            }
        )
        return probed.map { ($0.finalURL, $0.status) }
    }

    public static func isValidProbedAudioSize(
        status: Int,
        contentRangeHeader: String?,
        contentLengthHeader: String?,
        durationMs: Int64
    ) -> Bool {
        // On HTTP 206 Partial Content, Content-Length is only the requested 128-byte range slice —
        // NEVER treat a 206 Content-Length as the total file size when Content-Range total is unknown (`/*`).
        let totalSize = parseContentRangeTotal(contentRangeHeader)
            ?? (status == 200 ? contentLengthHeader.flatMap(Int64.init) : nil)
            ?? 0
        guard totalSize > 0 else { return true }
        // Reject 30s VIP trial clips (both 128kbps ~480KB and 320kbps ~1.2MB!):
        // - Full-length tracks (>= 90s): require >= 8,500 B/s (~68 kbps -> >= 2.04 MB for a 4-min song), blocking 320k 30s trials.
        // - Unknown-duration tracks (0): enforce 520 KB floor (complementing GDStudio br+size duration check).
        // - Explicitly short tracks (0 < durationMs < 90s): keep 4,000 B/s so 40s interludes still pass.
        let floorBytes: Int64 = (durationMs == 0 || durationMs >= 90_000) ? trialClipMinBytes : 0
        let bytesPerSec: Double = durationMs >= 90_000 ? 8_500.0 : 4_000.0
        let durationBytes: Int64 = durationMs > 0 ? Int64(Double(durationMs) / 1000.0 * bytesPerSec) : 0
        let minBytes = max(floorBytes, durationBytes)
        return totalSize >= minBytes
    }

    public static func isLikelyErrorBodyPayload(_ bytes: [UInt8]) -> Bool {
        guard !bytes.isEmpty else { return true }
        let prefix = String(decoding: bytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return prefix.hasPrefix("<!doc")
            || prefix.hasPrefix("<html")
            || prefix.hasPrefix("<xml")
            || prefix.hasPrefix("<?xml")
            || prefix.hasPrefix("{\"code\"")
            || prefix.hasPrefix("{\"err")
            || prefix.hasPrefix("{\"msg\"")
            || prefix.hasPrefix("{\"status\"")
    }

    private func probeSingleCandidate(
        url startURL: String,
        durationMs: Int64,
        provider: String
    ) async -> (finalURL: String, status: Int)? {
        var current = startURL
        var headers = playbackHeaders(for: provider)
        headers["Range"] = "bytes=0-127"
        headers["User-Agent"] = DirectChinaProviders.desktopUserAgent

        for _ in 0..<3 {
            if Task.isCancelled { return nil }
            guard isPublicMediaStreamURL(current), let parsed = URL(string: current) else { return nil }
            var request = URLRequest(url: parsed)
            request.httpMethod = "GET"
            request.timeoutInterval = 2.0
            for (k, v) in headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            do {
                let (bytes, rawResponse) = try await probeSession.bytes(for: request)
                guard let http = rawResponse as? HTTPURLResponse else { return nil }
                let status = http.statusCode
                if [301, 302, 303, 307, 308].contains(status),
                   let loc = http.value(forHTTPHeaderField: "Location"),
                   let nextURL = URL(string: loc, relativeTo: parsed)?.absoluteURL,
                   let validated = normalizeAudioStreamURL(nextURL.absoluteString) {
                    current = validated
                    continue
                }
                guard (200...299).contains(status) else { return nil }
                let mime = http.value(forHTTPHeaderField: "Content-Type")?
                    .split(separator: ";").first?
                    .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                let isAudioMime = mime.hasPrefix("audio/")
                    || mime == "application/octet-stream"
                    || mime == "binary/octet-stream"
                    || mime == "application/ogg"
                    || mime.isEmpty
                guard isAudioMime else { return nil }

                guard Self.isValidProbedAudioSize(
                    status: status,
                    contentRangeHeader: http.value(forHTTPHeaderField: "Content-Range"),
                    contentLengthHeader: http.value(forHTTPHeaderField: "Content-Length"),
                    durationMs: durationMs
                ) else {
                    return nil
                }

                // Read ONLY 16 bytes from the stream and stop immediately (zero full-file download).
                var headBytes: [UInt8] = []
                headBytes.reserveCapacity(16)
                for try await byte in bytes {
                    headBytes.append(byte)
                    if headBytes.count >= 16 { break }
                }
                guard headBytes.count >= 16, !Self.isLikelyErrorBodyPayload(headBytes) else { return nil }
                return (current, status)
            } catch {
                return nil
            }
        }
        return nil
    }

    private static func parseContentRangeTotal(_ header: String?) -> Int64? {
        guard let header, let slash = header.lastIndex(of: "/") else { return nil }
        let suffix = header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        return Int64(suffix)
    }

    private static let playbackHardVersionRegex = try! NSRegularExpression(
        pattern: #"(?:(?<![a-z0-9])(?:live|karaoke|instrumental|remix(?:ed)?|sped\s*up|slowed|acoustic|cover|tribute|demo|dj)(?![a-z0-9])|伴奏|纯音乐|消音|翻唱|致敬|现场版?|演唱版?|原声伴奏)"#,
        options: .caseInsensitive
    )

    private static func playbackHardVersionTokens(_ title: String) -> Set<String> {
        let normalized = title.precomposedStringWithCompatibilityMapping.lowercased()
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        var out: Set<String> = []
        for match in playbackHardVersionRegex.matches(in: normalized, range: range) {
            guard let r = Range(match.range, in: normalized) else { continue }
            let token = String(normalized[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            switch token {
            case "现场", "现场版", "演唱", "演唱版": out.insert("live")
            case "伴奏", "纯音乐", "消音", "原声伴奏", "karaoke": out.insert("instrumental")
            case "翻唱", "致敬", "tribute": out.insert("cover")
            default: out.insert(token)
            }
        }
        return out
    }

    /// Strict cross-platform playback candidate scorer:
    /// - Rejects cover/tribute noise unless requested
    /// - Rejects hard version mismatches (`Live`/`Remix`/`DJ`/`伴奏`/`纯音乐`/`现场版`)
    /// - Strictly requires `sameArtistEntity` when `requested.artist` is known (never plays the wrong singer!)
    public static func scorePlaybackCandidate(
        requested: CatalogTrack,
        candidateTitle: String,
        candidateArtist: String,
        candidateAlbum: String = "",
        candidateDurationMs: Int64 = 0,
        candidateProvider: String = "",
        hasDirectAudio: Bool = false
    ) -> Int? {
        let localWantsCover = isCoverOrTributeNoise(title: requested.title, album: requested.album, artist: requested.artist)
        if !localWantsCover && isCoverOrTributeNoise(title: candidateTitle, album: candidateAlbum, artist: candidateArtist) {
            return nil
        }

        // Reject hard version mismatches (e.g. Live / Remix / DJ / 伴奏 when original studio track was requested).
        let reqVersions = playbackHardVersionTokens(requested.title)
        let candVersions = playbackHardVersionTokens(candidateTitle)
        if reqVersions != candVersions {
            return nil
        }

        let targetTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(requested.title))
        let hitTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(candidateTitle))
        guard !targetTitle.isEmpty, !hitTitle.isEmpty else { return nil }

        var score = 0
        if hitTitle == targetTitle {
            score += 50
        } else if hitTitle.contains(targetTitle) || targetTitle.contains(hitTitle) {
            score += 24
        } else {
            return nil
        }

        if let targetArtist = usefulTag(requested.artist) {
            guard sameArtistEntity(targetArtist, candidateArtist) else { return nil }
            if let artistScore = artistMatchScore(targetArtist, candidateArtist) {
                score += artistScore + 16
            } else {
                score += 24
            }
        }

        if requested.durationMs > 0 && candidateDurationMs > 0 {
            let diff = abs(requested.durationMs - candidateDurationMs)
            if diff > 12_000 { return nil }
            if diff <= 3_000 { score += 14 }
            else if diff <= 8_000 { score += 8 }
        }
        if hasDirectAudio { score += 6 }
        if normalizeOnlineProvider(candidateProvider) == normalizeOnlineProvider(requested.provider) { score += 10 }
        return score >= 44 ? score : nil
    }

    private func rankDirectHits(_ hits: [DirectChinaTrack], for track: CatalogTrack) -> [DirectChinaTrack] {
        hits.compactMap { hit -> (DirectChinaTrack, Int)? in
            guard let score = Self.scorePlaybackCandidate(
                requested: track,
                candidateTitle: hit.title,
                candidateArtist: hit.artist,
                candidateAlbum: hit.album,
                candidateDurationMs: hit.durationMs,
                candidateProvider: hit.provider,
                hasDirectAudio: hit.directAudioUrl != nil
            ) else {
                return nil
            }
            return (hit, score)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    // MARK: - Helpers

    private func rankSearchHits(_ hits: [GDStudioTrack], for track: CatalogTrack) -> [GDStudioTrack] {
        hits.compactMap { hit -> (GDStudioTrack, Int)? in
            guard let score = Self.scorePlaybackCandidate(
                requested: track,
                candidateTitle: hit.title,
                candidateArtist: hit.artist,
                candidateAlbum: hit.album,
                candidateDurationMs: 0,
                candidateProvider: hit.provider,
                hasDirectAudio: false
            ) else {
                return nil
            }
            return (hit, score)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    private func resolveFromLocalLibrary(matching track: CatalogTrack) -> OnlinePlaybackResolution? {
        guard let library = localLibraryProvider?(), !library.isEmpty else { return nil }
        let targetTitle = normalizeTrackTag(track.title)
        let targetArtist = normalizeTrackTag(track.artist)
        guard !targetTitle.isEmpty, !targetArtist.isEmpty else { return nil }

        let matches = library.filter { local in
            local.isLocal &&
                local.playbackUri != nil &&
                normalizeTrackTag(local.title) == targetTitle &&
                sameArtistEntity(local.artist, track.artist) &&
                (track.durationMs <= 0 || local.durationMs <= 0 || abs(local.durationMs - track.durationMs) <= 2_500)
        }
        guard let best = matches.first, let uri = best.playbackUri else { return nil }
        return OnlinePlaybackResolution(
            playbackUrl: uri,
            provider: "local",
            coverUrl: track.artworkUri ?? best.artworkUri,
            durationMs: best.durationMs > 0 ? best.durationMs : nil,
            candidateKey: "local:\(best.id)"
        )
    }

    private static let placeholderVirtualHosts: Set<String> = [
        "online", "editorial", "resolve", "virtual", "unknown", "hits", "search"
    ]

    /// Extracts canonical `(provider, providerTrackId)` for an online track while treating placeholder
    /// virtual hosts (`online://resolve/...`, `online://editorial/...`) as unpinned descriptors so
    /// cross-platform / NetEase VIP search runs immediately without a wasted pinned hop.
    public static func extractDescriptor(for track: CatalogTrack) -> (provider: String, trackId: String?) {
        let fallbackProvider = normalizeOnlineProvider(track.provider)
        let fallbackTrackId: String? = {
            let trimmed = track.providerTrackId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }()

        if let uriStr = track.playbackUri?.trimmingCharacters(in: .whitespacesAndNewlines),
           let components = URLComponents(string: uriStr),
           let scheme = components.scheme?.lowercased(),
           scheme == "online" || scheme == "hits" {
            let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let hostProvider = normalizeOnlineProvider(rawHost)
            let isPlaceholder = rawHost.isEmpty || placeholderVirtualHosts.contains(rawHost) || hostProvider == "online"
            if !isPlaceholder {
                let rawPath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let decodedId = (rawPath.removingPercentEncoding ?? rawPath)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !decodedId.isEmpty {
                    return (hostProvider, decodedId)
                }
                return (hostProvider, fallbackTrackId)
            }
        }

        return (fallbackProvider, fallbackTrackId)
    }

    public static func resolutionCacheKey(for track: CatalogTrack, quality: OnlineQualityPreference) -> String {
        let (provider, providerTrackId) = extractDescriptor(for: track)
        return "\(provider):\(providerTrackId ?? track.id):\(quality.rawValue)"
    }

    private func sameNormalizedTitle(_ a: String, _ b: String) -> Bool {
        let normA = normalizeTrackTag(a)
        let normB = normalizeTrackTag(b)
        if normB.isEmpty { return true }
        guard !normA.isEmpty else { return false }
        if normA == normB { return true }
        let baseA = normalizeTrackTag(stripTitleBracketsAndSuffixes(a))
        let baseB = normalizeTrackTag(stripTitleBracketsAndSuffixes(b))
        return !baseA.isEmpty && baseA == baseB
    }

    private func parseCustomJSONSourceGroup(_ json: [String: Any], subscription: String?) throws -> SourceGroup {
        if json["script"] != nil {
            throw MusicSourceImportError.invalidData("JSON 源不支持内嵌脚本")
        }
        let name = jsonString(json["name"])
        guard (1...64).contains(name.count) else {
            throw MusicSourceImportError.invalidData("音源组名称无效")
        }
        guard let rawSources = json["sources"] as? [[String: Any]], (1...12).contains(rawSources.count) else {
            throw MusicSourceImportError.invalidData("sources 列表无效")
        }
        var sources: [MusicSource] = []
        for row in rawSources {
            let sName = jsonString(row["name"])
            let sProvider = normalizeOnlineProvider(jsonString(row["provider"]))
            let sUrl = jsonString(row["url"])
            let sUrlPath = {
                let p = jsonString(row["urlPath"])
                return p.isEmpty ? "url" : p
            }()
            let sTitlePath = {
                let p = jsonString(row["titlePath"])
                return p.isEmpty ? nil : p
            }()
            let sIdPath = {
                let p = jsonString(row["idPath"])
                return p.isEmpty ? nil : p
            }()
            guard MusicSourcesStore.allowedProviders.contains(sProvider),
                  isPublicHTTPSURL(sUrl),
                  sUrl.contains("{id}") else {
                throw MusicSourceImportError.invalidData("音源 \(sName) 配置不合法")
            }
            sources.append(MusicSource(
                name: sName.isEmpty ? sProvider : sName,
                provider: sProvider,
                url: sUrl,
                urlPath: sUrlPath,
                titlePath: sTitlePath,
                idPath: sIdPath
            ))
        }
        return SourceGroup(
            name: name,
            sources: sources,
            enabled: false,
            subscription: subscription,
            builtIn: false,
            script: nil
        )
    }

    private func currentCacheEpoch() -> Int {
        lock.withLock { cacheEpoch }
    }

    private func resolveViaAppleMusicCatalogFallback(track: CatalogTrack) async -> OnlinePlaybackResolution? {
        guard !Task.isCancelled, !track.id.hasPrefix("hits:"), isAppleMusicFallbackEnabled() else { return nil }
        // 0ms fast path when track already carries a verified numeric Apple Music storeId.
        if normalizeOnlineProvider(track.provider) == AppleMusicProviderID,
           let pid = track.providerTrackId?.trimmingCharacters(in: .whitespacesAndNewlines),
           pid.range(of: #"^[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil {
            return OnlinePlaybackResolution(
                playbackUrl: PlaybackTrack.appleMusicURI(storeId: pid),
                provider: AppleMusicProviderID,
                headers: [:],
                coverUrl: track.artworkUri,
                durationMs: track.durationMs > 0 ? track.durationMs : nil,
                candidateKey: "apple_music:\(pid)"
            )
        }
        let storefront = currentAppleMusicStorefront()
        guard let identity = await appleMusicCatalog.resolveIdentity(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            preferredStorefront: storefront
        ),
        let storeId = identity.primaryStoreId,
        !storeId.isEmpty else {
            return nil
        }
        return OnlinePlaybackResolution(
            playbackUrl: PlaybackTrack.appleMusicURI(storeId: storeId),
            provider: AppleMusicProviderID,
            headers: [:],
            coverUrl: identity.hdArtworkUrl ?? track.artworkUri,
            durationMs: identity.durationMs > 0 ? identity.durationMs : (track.durationMs > 0 ? track.durationMs : nil),
            candidateKey: "apple_music:\(storeId)"
        )
    }

    private func cachedResolution(for key: String) -> OnlinePlaybackResolution? {
        let allowAppleMusic = isAppleMusicFallbackEnabled()
        return lock.withLock {
            guard let entry = resolutionCache[key] else { return nil }
            if monotonicMillis() < entry.expiresAtMs {
                if !allowAppleMusic && entry.resolution.playbackUrl.lowercased().hasPrefix("applemusic://") {
                    resolutionCache.removeValue(forKey: key)
                    return nil
                }
                return entry.resolution
            }
            resolutionCache.removeValue(forKey: key)
            return nil
        }
    }

    private func storeResolution(_ resolution: OnlinePlaybackResolution, for key: String, expectedEpoch: Int) {
        lock.withLock {
            guard cacheEpoch == expectedEpoch else { return }
            resolutionCache[key] = (resolution, monotonicMillis() + cacheTTLMs)
            if resolutionCache.count > 256 {
                let now = monotonicMillis()
                resolutionCache = resolutionCache.filter { $0.value.expiresAtMs > now }
            }
        }
    }
}
