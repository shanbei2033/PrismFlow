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
    case let other? where !other.isEmpty: return other
    default: return "online"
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

public final class OnlinePlaybackResolver: OnlinePlaybackResolverProtocol, @unchecked Sendable {
    public static let shared = OnlinePlaybackResolver()

    private let client: ChinaWeakNetworkClient
    private let gdStudio: GDStudioClient
    private let sourcesStore: MusicSourcesStoreProtocol
    private let priority: SourcePriorityRanker
    private let localLibraryProvider: (@Sendable () -> [CatalogTrack])?

    private let lock = NSLock()
    private var resolutionCache: [String: (resolution: OnlinePlaybackResolution, expiresAtMs: Int64)] = [:]
    private var inFlightPrefetchKeys: Set<String> = []
    private let prefetchSemaphore = AsyncSemaphore(value: 2)
    private let cacheTTLMs: Int64 = 5 * 60_000

    public init(
        client: ChinaWeakNetworkClient = .shared,
        gdStudio: GDStudioClient = .shared,
        sourcesStore: MusicSourcesStoreProtocol = MusicSourcesStore(),
        priority: SourcePriorityRanker = SourcePriorityRanker(),
        localLibraryProvider: (@Sendable () -> [CatalogTrack])? = nil
    ) {
        self.client = client
        self.gdStudio = gdStudio
        self.sourcesStore = sourcesStore
        self.priority = priority
        self.localLibraryProvider = localLibraryProvider
    }

    public func invalidateCache(for url: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let url {
            resolutionCache = resolutionCache.filter { $0.value.resolution.playbackUrl != url }
        } else {
            resolutionCache.removeAll()
        }
    }

    // MARK: - OnlinePlaybackResolverProtocol

    public func resolve(
        track: CatalogTrack,
        quality: OnlineQualityPreference = .high320
    ) async -> OnlinePlaybackResolution? {
        // 1. Direct file or already-resolved HTTPS audio URL (except virtual online:// / hits:// descriptors).
        if let direct = track.playbackUri?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: direct) {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "file" {
                return OnlinePlaybackResolution(
                    playbackUrl: direct,
                    provider: normalizeOnlineProvider(track.provider),
                    coverUrl: track.artworkUri,
                    durationMs: track.durationMs > 0 ? track.durationMs : nil
                )
            }
            if scheme == "https" && !direct.isEmpty {
                return OnlinePlaybackResolution(
                    playbackUrl: direct,
                    provider: normalizeOnlineProvider(track.provider),
                    headers: playbackHeaders(for: track.provider ?? "online"),
                    coverUrl: track.artworkUri,
                    durationMs: track.durationMs > 0 ? track.durationMs : nil
                )
            }
        }

        // Parse descriptor (online://provider/id or track.provider + track.providerTrackId).
        let (provider, providerTrackId) = extractDescriptor(for: track)

        let cacheKey = "\(provider):\(providerTrackId ?? track.id):\(quality.rawValue)"
        if let cached = cachedResolution(for: cacheKey) {
            return cached
        }

        // 2. Audius public stream shortcut.
        if provider == "audius", let id = providerTrackId,
           id.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil {
            let res = OnlinePlaybackResolution(
                playbackUrl: "https://api.audius.co/v1/tracks/\(id)/stream",
                provider: "audius",
                coverUrl: track.artworkUri,
                durationMs: track.durationMs > 0 ? track.durationMs : nil,
                candidateKey: "audius:\(id)"
            )
            storeResolution(res, for: cacheKey)
            return res
        }

        // 3. Online multi-source race: enabled SourceGroups (GDStudio, OIAPI, Xunhuisi, Custom JSON, LX JS) + cross-source search fallback.
        if OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline {
            if let resolved = await resolveOnline(track: track, provider: provider, trackId: providerTrackId, quality: quality) {
                storeResolution(resolved, for: cacheKey)
                return resolved
            }
        }

        // 4. Local library exact match fallback when offline or all online sources fail.
        if let localFallback = resolveFromLocalLibrary(matching: track) {
            return localFallback
        }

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
            let (provider, providerTrackId) = extractDescriptor(for: track)
            if let direct = track.playbackUri, direct.hasPrefix("https://") { continue }
            let cacheKey = "\(provider):\(providerTrackId ?? track.id):\(quality.rawValue)"
            if cachedResolution(for: cacheKey) != nil { continue }

            lock.lock()
            let inserted = inFlightPrefetchKeys.insert(cacheKey).inserted
            lock.unlock()
            guard inserted else { continue }

            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.lock()
                    self.inFlightPrefetchKeys.remove(cacheKey)
                    self.lock.unlock()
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
            let (rawProvider, rawId) = extractDescriptor(for: sample)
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
        for probe in probes.prefix(isGD ? 6 : 4) {
            if Task.isCancelled {
                return SourceCheckResult(title: probe.track.title, provider: probe.provider, outcome: "cancelled", httpStatus: nil, elapsedMs: max(0, monotonicMillis() - startedAt))
            }
            let probeStart = monotonicMillis()
            if isGD {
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
                ("0042QMDR1VzSsx", "十年", "陈奕迅", "黑白灰", 205_000),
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

    // MARK: - Multi-Source Resolution Engine

    private func resolveOnline(
        track: CatalogTrack,
        provider: String,
        trackId: String?,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        // Phase 1: If we have a pinned provider + trackId, race enabled SourceGroups supporting that provider + GDStudio.
        if let trackId, !trackId.isEmpty {
            let matchingGroups = sourcesStore.enabledGroups(for: provider)
                .map { (group: $0, rank: priority.rank("\(provider):\($0.name)")) }
                .filter { $0.rank.isFinite }
                .sorted { $0.rank < $1.rank }
                .map(\.group)

            let gdEnabled = sourcesStore.groups.contains { $0.enabled && Self.isGDStudioGroup($0) }
            let directHit: OnlinePlaybackResolution? = await withTaskGroup(of: OnlinePlaybackResolution?.self) { group in
                if gdEnabled && Set(["netease", "kuwo", "joox", "kugou", "migu", "qq"]).contains(provider) {
                    group.addTask { [self] in
                        await self.resolveViaGDStudioDirect(
                            provider: provider,
                            trackId: trackId,
                            track: track,
                            quality: quality
                        )
                    }
                }
                for sg in matchingGroups.filter({ !Self.isGDStudioGroup($0) }).prefix(4) {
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
            if let directHit { return directHit }
        }

        // Phase 2: Cross-source search & resolve (works for ANY editorial/Home/HITS/NetEase/QQ track!).
        let query = [track.title, primaryArtistHint(track.artist)].compactMap { $0 }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        let gdHits = await gdStudio.search(query: query, sources: ["netease", "kuwo", "joox", "tencent"], count: 8)
        let rankedHits = rankSearchHits(gdHits, for: track)
        for hit in rankedHits.prefix(3) {
            if Task.isCancelled { return nil }
            let mappedProvider = normalizeOnlineProvider(hit.provider)
            if let res = await resolveViaGDStudioDirect(provider: mappedProvider, trackId: hit.id, track: track, quality: quality) {
                return res
            }
            let backupGroups = sourcesStore.enabledGroups(for: mappedProvider).filter { !Self.isGDStudioGroup($0) }
            for sg in backupGroups.prefix(2) {
                let (res, _, _) = await resolveWithGroup(
                    group: sg,
                    track: track,
                    provider: mappedProvider,
                    trackId: hit.id,
                    quality: quality
                )
                if let res { return res }
            }
        }
        return nil
    }

    private func resolveViaGDStudioDirect(
        provider: String,
        trackId: String,
        track: CatalogTrack,
        quality: OnlineQualityPreference
    ) async -> OnlinePlaybackResolution? {
        let routeKey = "gdstudio:\(provider)"
        let startedAt = monotonicMillis()
        guard let url = await gdStudio.resolveStreamURL(source: provider, trackId: trackId, quality: quality) else {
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

        for source in matchingSources {
            if Task.isCancelled { return (nil, "cancelled", nil) }
            let startedAt = monotonicMillis()
            var outcome = "invalid-url"
            var httpStatus: Int?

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

                guard let normalized = normalizeOnlineMediaURL(rawAudioURL) else {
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

        return (nil, "unavailable", nil)
    }

    /// Probes resolved stream URL using `Range: bytes=0-127`, validating up to 3 public HTTPS redirect hops
    /// (upgrading `http://` redirects to `https://`), provider headers (`Referer`), audio MIME, and non-short-clip size.
    public func probeAudioURL(
        url initialURL: String,
        durationMs: Int64,
        provider: String = "online"
    ) async -> (finalURL: String, status: Int)? {
        var current = initialURL
        var headers = playbackHeaders(for: provider)
        headers["Range"] = "bytes=0-127"

        for _ in 0..<4 {
            guard isPublicHTTPSURL(current), let parsed = URL(string: current) else { return nil }
            do {
                let response = try await client.get(
                    url: parsed,
                    headers: headers,
                    timeout: NetworkTimeoutBudget(connectMillis: 3_000, readMillis: 4_000, totalMillis: 7_000),
                    maxBytes: 256 * 1024,
                    maxRetries: 0
                )
                if [301, 302, 303, 307, 308].contains(response.status),
                   let loc = response.redirectLocation,
                   let nextURL = URL(string: loc, relativeTo: parsed)?.absoluteURL,
                   let upgraded = normalizeOnlineMediaURL(nextURL.absoluteString) {
                    current = upgraded
                    continue
                }
                guard (200...299).contains(response.status) else { return nil }
                let mime = response.contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                let isAudioMime = mime.hasPrefix("audio/") || mime == "application/octet-stream" || mime == "binary/octet-stream" || mime.isEmpty
                guard isAudioMime else { return nil }
                let totalSize = response.contentRangeLength ?? response.contentLength ?? Int64(response.data.count)
                if durationMs > 0 && totalSize > 0 {
                    let minBytes = Int64(Double(durationMs) / 1000.0 * 4_000.0)
                    if totalSize < minBytes { return nil } // Reject 30s VIP preview clips.
                }
                guard response.data.count >= 16 else { return nil }
                return (current, response.status)
            } catch {
                return nil
            }
        }
        return nil
    }

    // MARK: - Helpers

    private func rankSearchHits(_ hits: [GDStudioTrack], for track: CatalogTrack) -> [GDStudioTrack] {
        let localWantsCover = isCoverOrTributeNoise(title: track.title, album: track.album, artist: track.artist)
        let targetTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(track.title))
        let targetArtist = usefulTag(track.artist)

        return hits.compactMap { hit -> (GDStudioTrack, Int)? in
            if !localWantsCover && isCoverOrTributeNoise(title: hit.title, album: hit.album, artist: hit.artist) {
                return nil
            }
            let hitTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(hit.title))
            var score = 0
            if hitTitle == targetTitle { score += 50 }
            else if !targetTitle.isEmpty && (hitTitle.contains(targetTitle) || targetTitle.contains(hitTitle)) { score += 24 }
            else { return nil }

            if let targetArtist {
                if let artistScore = artistMatchScore(targetArtist, hit.artist) {
                    score += artistScore + 16
                } else {
                    score -= 10
                }
            }
            if hit.provider == normalizeOnlineProvider(track.provider) { score += 12 }
            return score >= 44 ? (hit, score) : nil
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

    private func extractDescriptor(for track: CatalogTrack) -> (provider: String, trackId: String?) {
        let fallback = normalizeOnlineProvider(track.provider)
        if let uriStr = track.playbackUri, let url = URL(string: uriStr),
           let scheme = url.scheme?.lowercased(), scheme == "online" || scheme == "hits" {
            let hostProvider = normalizeOnlineProvider(url.host)
            let p = hostProvider == "online" ? fallback : hostProvider
            let pathId = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).removingPercentEncoding
            if let pathId, !pathId.isEmpty {
                return (p, pathId)
            }
        }
        return (fallback, track.providerTrackId?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func sameNormalizedTitle(_ a: String, _ b: String) -> Bool {
        let na = a.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCompatibilityMapping.lowercased()
        let nb = b.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCompatibilityMapping.lowercased()
        return !na.isEmpty && na == nb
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

    private func cachedResolution(for key: String) -> OnlinePlaybackResolution? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = resolutionCache[key] else { return nil }
        if monotonicMillis() < entry.expiresAtMs {
            return entry.resolution
        }
        resolutionCache.removeValue(forKey: key)
        return nil
    }

    private func storeResolution(_ resolution: OnlinePlaybackResolution, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        resolutionCache[key] = (resolution, monotonicMillis() + cacheTTLMs)
        if resolutionCache.count > 256 {
            let now = monotonicMillis()
            resolutionCache = resolutionCache.filter { $0.value.expiresAtMs > now }
        }
    }
}
