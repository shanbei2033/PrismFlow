import Foundation

// MARK: - Lookup Result Types

public struct TrackMetadataLookup: Sendable {
    public let rows: [TrackMetadataCandidate]
    public let providerAvailable: Bool
    public let retryableFailure: Bool
    public let retryAfterMillis: Int64?
    public let failure: OnlineLookupFailure
    public let status: Int?

    public init(
        rows: [TrackMetadataCandidate],
        providerAvailable: Bool,
        retryableFailure: Bool = false,
        retryAfterMillis: Int64? = nil,
        failure: OnlineLookupFailure = .none,
        status: Int? = nil
    ) {
        self.rows = rows
        self.providerAvailable = providerAvailable
        self.retryableFailure = retryableFailure
        self.retryAfterMillis = retryAfterMillis
        self.failure = failure
        self.status = status
    }
}

public struct TrackMetadataCoverLookup: Sendable {
    public let uri: String?
    public let retryableFailure: Bool
    public let retryAfterMillis: Int64?
    public let failure: OnlineLookupFailure
    public let status: Int?

    public init(
        uri: String? = nil,
        retryableFailure: Bool = false,
        retryAfterMillis: Int64? = nil,
        failure: OnlineLookupFailure = .none,
        status: Int? = nil
    ) {
        self.uri = uri
        self.retryableFailure = retryableFailure
        self.retryAfterMillis = retryAfterMillis
        self.failure = failure
        self.status = status
    }
}

// MARK: - MusicBrainz Rate-Limit Slot Actor

private actor MusicBrainzRateGate {
    static let shared = MusicBrainzRateGate()
    private var lastSlotMs: Int64 = 0

    func reserveWaitMillis() -> Int64 {
        let now = monotonicMillis()
        let slot = max(now, lastSlotMs + 1_050)
        lastSlotMs = slot
        return max(0, slot - now)
    }
}

// MARK: - TheAudioDB Rate Limiter & Parser

private actor TheAudioDBRateGate {
    static let shared = TheAudioDBRateGate()
    private var calls: [Int64] = []
    private var blockedUntilMs: Int64 = 0

    func permit() -> Bool {
        let now = monotonicMillis()
        calls.removeAll { now - $0 >= 60_000 }
        if calls.count >= 28 || now < blockedUntilMs { return false }
        calls.append(now)
        return true
    }

    func markRateLimited() {
        blockedUntilMs = monotonicMillis() + 60_000
    }
}

public func parseAudioDbImage(root: [String: Any], artist: String, album: String?) -> String? {
    guard let rows = root[album == nil ? "artists" : "album"] as? [[String: Any]] else { return nil }
    let artistKey = artistPortraitKey(artist)
    guard !artistKey.isEmpty else { return nil }
    let artistMatchKeys = artistPortraitMatchKeys(artist)
    let albumKey = album.map(artistPortraitKey)
    let items = Array(rows.prefix(20))

    let exact = items.filter { row in
        let rowArtist = jsonString(row["strArtist"])
        let matchesArtist = artistPortraitKey(rowArtist) == artistKey ||
            (album == nil && !artistPortraitMatchKeys(rowArtist).isDisjoint(with: artistMatchKeys))
        let matchesAlbum = albumKey == nil || artistPortraitKey(jsonString(row["strAlbum"])) == albumKey
        return matchesArtist && matchesAlbum
    }
    let chosen: [String: Any]?
    if exact.count == 1 {
        chosen = exact[0]
    } else if album == nil && exact.isEmpty {
        let altMatches = items.filter { row in
            let alt = jsonString(row["strArtistAlternate"])
            return alt.split(whereSeparator: { ",;/|".contains($0) })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .contains { !$0.isEmpty && !artistPortraitMatchKeys($0).isDisjoint(with: artistMatchKeys) }
        }
        chosen = altMatches.count == 1 ? altMatches[0] : nil
    } else {
        chosen = nil
    }
    guard let chosen else { return nil }
    let rawThumb = jsonString(chosen[album == nil ? "strArtistThumb" : "strAlbumThumb"])
    return publicImageUrl(rawThumb, audioDb: true)
}

// MARK: - TitleMetadataRepository

public final class TitleMetadataRepository: MetadataEnrichmentServiceProtocol, @unchecked Sendable {
    public static let shared = TitleMetadataRepository()

    private static let earlyReturnGraceMs: Int64 = 100
    private static let itunesTimeoutMs: Int64 = 5_500
    private static let degradedProviderTimeoutMs: Int64 = 2_200
    private static let providerDegradedCooldownMs: Int64 = 120_000

    private let client: ChinaWeakNetworkClient
    private let artworkCache: ArtworkCacheManager
    private let appleMusicCatalog: AppleMusicCatalogService
    private let directProviders: DirectChinaProviders
    private let dataFileURL: URL

    private let lock = NSLock()
    private var albumCovers: [String: String] = [:]
    private var albumCoverOrder: [String] = []
    private var highResCoverCache: [String: (url: String?, expiresAtMs: Int64)] = [:]
    private var highResCoverOrder: [String] = []
    private let highResCoverCoalescer = InFlightRequestCoalescer<String, HighResCoverFetchOutcome>()
    private var providerFailures: [MetadataSource: Int] = [:]
    private var providerDegradedUntil: [MetadataSource: Int64] = [:]

    public init(
        client: ChinaWeakNetworkClient = .shared,
        artworkCache: ArtworkCacheManager = .shared,
        appleMusicCatalog: AppleMusicCatalogService = .shared,
        directProviders: DirectChinaProviders = .shared,
        storageDirectory: URL? = nil
    ) {
        self.client = client
        self.artworkCache = artworkCache
        self.appleMusicCatalog = appleMusicCatalog
        self.directProviders = directProviders
        let base = storageDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.dataFileURL = base.appendingPathComponent("metadata-enrichment-v1.json")
    }

    // MARK: - Session Album Cover Cache

    private func albumCacheKey(artist: String?, album: String?) -> String? {
        guard let primary = primaryArtistHint(artist),
              let rawAlbum = usefulTag(album) else { return nil }
        let a = normalizeTrackTag(primary)
        let b = normalizeTrackTag(stripTitleBracketsAndSuffixes(rawAlbum))
        guard !a.isEmpty, !b.isEmpty else { return nil }
        return "\(a)|\(b)"
    }

    public func cachedAlbumCover(artist: String?, album: String?) -> String? {
        guard let key = albumCacheKey(artist: artist, album: album) else { return nil }
        lock.lock()
        let uri = albumCovers[key]
        lock.unlock()
        guard let uri, let url = URL(string: uri), ArtworkCacheManager.usableArtworkFile(at: url) else {
            if uri != nil {
                lock.lock()
                albumCovers.removeValue(forKey: key)
                albumCoverOrder.removeAll { $0 == key }
                lock.unlock()
            }
            return nil
        }
        return uri
    }

    public func rememberAlbumCover(artist: String?, album: String?, uri: String?) {
        guard let uri, !uri.isEmpty, let key = albumCacheKey(artist: artist, album: album) else { return }
        lock.lock()
        albumCovers[key] = uri
        if let idx = albumCoverOrder.firstIndex(of: key) {
            albumCoverOrder.remove(at: idx)
        }
        albumCoverOrder.append(key)
        while albumCoverOrder.count > 512 {
            let oldest = albumCoverOrder.removeFirst()
            albumCovers.removeValue(forKey: oldest)
        }
        lock.unlock()
    }

    public func clearAlbumCoverCache() {
        lock.lock()
        albumCovers.removeAll()
        albumCoverOrder.removeAll()
        highResCoverCache.removeAll()
        highResCoverOrder.removeAll()
        lock.unlock()
    }

    public func resetProviderHealth() {
        lock.lock()
        providerFailures.removeAll()
        providerDegradedUntil.removeAll()
        lock.unlock()
    }

    private func isProviderDegraded(_ provider: MetadataSource, now: Int64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (providerDegradedUntil[provider] ?? 0) > now
    }

    private func recordProviderSuccess(_ provider: MetadataSource) {
        lock.lock()
        providerFailures.removeValue(forKey: provider)
        providerDegradedUntil.removeValue(forKey: provider)
        lock.unlock()
    }

    private func recordProviderTransientFailure(_ provider: MetadataSource, now: Int64) {
        lock.lock()
        let count = (providerFailures[provider] ?? 0) + 1
        providerFailures[provider] = count
        if count >= 2 {
            providerDegradedUntil[provider] = now + Self.providerDegradedCooldownMs
        }
        lock.unlock()
    }

    // MARK: - Persistence of Auto-Enriched Patches

    public func readPersistedPatches() -> [String: TrackMetadataPatch] {
        guard let data = try? Data(contentsOf: dataFileURL),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return [:]
        }
        var result: [String: TrackMetadataPatch] = [:]
        for row in rows.prefix(4096) {
            let id = jsonString(row["id"])
            guard !id.isEmpty else { continue }
            let artist = usefulTag(jsonString(row["artist"]))
            let album = usefulTag(jsonString(row["album"]))
            let coverName = jsonString(row["cover"])
            var coverUri: String?
            if coverName.range(of: #"^[a-f0-9]{64}\.(jpg|jpeg|png|webp)$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                let file = artworkCache.autoAlbumDirectory.appendingPathComponent(coverName)
                if ArtworkCacheManager.usableArtworkFile(at: file) {
                    coverUri = file.absoluteString
                }
            }
            if artist != nil || album != nil || coverUri != nil {
                result[id] = TrackMetadataPatch(artist: artist, album: album, coverUri: coverUri)
            }
        }
        return result
    }

    public func writePersistedPatches(_ rows: [String: TrackMetadataPatch]) {
        let entries = Array(rows.suffix(4096))
        let payload: [[String: String]] = entries.map { (id, patch) in
            let coverName = patch.coverUri.flatMap { URL(string: $0)?.lastPathComponent } ?? ""
            return [
                "id": id,
                "artist": patch.artist ?? "",
                "album": patch.album ?? "",
                "cover": coverName
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        let dir = dataFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dataFileURL, options: .atomic)
    }

    // MARK: - MetadataEnrichmentServiceProtocol

    public func searchMetadata(
        title: String,
        artist: String?,
        album: String?,
        durationMs: Int64
    ) async -> [TrackMetadataCandidate] {
        let lookupResult = await lookup(
            title: title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            needCover: true,
            stopOnFirstMatch: false
        )
        return lookupResult.rows
    }

    public func searchCovers(
        title: String,
        artist: String?,
        album: String?
    ) async -> [TrackMetadataCandidate] {
        let lookupResult = await lookup(
            title: title,
            artist: artist,
            album: album,
            durationMs: 0,
            needCover: true,
            stopOnFirstMatch: false
        )
        return lookupResult.rows.filter { !coverUrls($0).isEmpty }
    }

    public func enrichTrack(_ track: CatalogTrack) async -> TrackMetadataPatch? {
        guard OnlineMaterialsPolicy.isEnabled() else { return nil }
        let hasArtist = usefulTag(track.artist) != nil
        let hasAlbum = usefulTag(track.album) != nil
        let hasCover = Self.hasUsableCover(track.artworkUri)
        if hasArtist && hasAlbum && hasCover { return nil }

        // Reuse session album cover cache when artist + album are already known.
        if hasArtist && hasAlbum && !hasCover,
           let cached = cachedAlbumCover(artist: track.artist, album: track.album) {
            return TrackMetadataPatch(coverUri: cached)
        }

        let result = await lookup(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            needCover: !hasCover,
            stopOnFirstMatch: true
        )
        guard let best = bestAutomaticMatch(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            rows: result.rows
        ) else {
            return nil
        }

        let patchedArtist = hasArtist ? nil : usefulTag(best.artist)
        let patchedAlbum = hasAlbum ? nil : usefulTag(best.album)
        let resolvedArtist = patchedArtist ?? usefulTag(track.artist)
        let resolvedAlbum = patchedAlbum ?? usefulTag(track.album)

        var coverUri: String?
        if !hasCover {
            if let cached = cachedAlbumCover(artist: resolvedArtist, album: resolvedAlbum) {
                coverUri = cached
            } else {
                let matching = [best] + matchingTracks(
                    title: track.title,
                    artist: resolvedArtist,
                    album: resolvedAlbum,
                    durationMs: track.durationMs,
                    candidates: result.rows
                ).filter { sameArtistEntity($0.artist, best.artist) }
                let coverLookup = await fetchCover(options: matching)
                coverUri = coverLookup.uri
                if let coverUri {
                    rememberAlbumCover(artist: resolvedArtist, album: resolvedAlbum, uri: coverUri)
                }
            }
        }

        let patch = TrackMetadataPatch(artist: patchedArtist, album: patchedAlbum, coverUri: coverUri)
        return patch.isEmpty ? nil : patch
    }

    public func clearAutoCache() async {
        clearAlbumCoverCache()
        artworkCache.clearAutoAlbumCache()
    }

    /// Fast China-accessible cover fallback for Trends / Home / Daily Album / Search tracks whose cover is blank or failed/timed out.
    /// Races NetEase + iTunes (HK/TW/US) + GDStudio `types=pic` and persists the normalized cover locally so repeat renders are instant.
    public func resolveOnlineCoverFallback(for track: CatalogTrack) async -> String? {
        guard OnlineMaterialsPolicy.isEnabled() else { return nil }

        let fallbackKey = onlineCoverFallbackKey(for: track)
        if let diskCached = artworkCache.cachedAutoAlbumURI(forRemoteURL: fallbackKey) {
            return diskCached
        }
        if let albumCached = cachedAlbumCover(artist: track.artist, album: track.album) {
            return albumCached
        }
        guard client.connectivity.isOnline else { return nil }

        // Race fast China-first metadata lookup (Wave 1: NetEase + iTunes HK/TW/US + GDStudio; skip slow Wave 2 overseas) alongside GDStudio types=pic.
        async let gdPicURL: String? = {
            let query = [track.title, primaryArtistHint(track.artist)].compactMap { $0 }.joined(separator: " ")
            guard !query.isEmpty else { return nil }
            let hits = await GDStudioClient.shared.search(query: query, sources: ["netease", "kuwo"], count: 5)
            let targetTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(track.title))
            if let hit = hits.first(where: {
                normalizeTrackTag(stripTitleBracketsAndSuffixes($0.title)) == targetTitle &&
                    (usefulTag(track.artist) == nil || sameArtistEntity(track.artist, $0.artist))
            }) {
                if let direct = hit.coverUrl { return direct }
                let picId = hit.picId ?? hit.id
                return await GDStudioClient.shared.resolveCoverURL(source: hit.provider, picOrTrackId: picId)
            }
            return nil
        }()

        let lookupResult = await lookup(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            needCover: true,
            stopOnFirstMatch: true,
            includeSlowOverseasWave: false
        )

        var coverCandidates: [TrackMetadataCandidate] = []
        if let best = bestAutomaticMatch(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            rows: lookupResult.rows
        ) {
            coverCandidates = [best] + matchingTracks(
                title: track.title,
                artist: track.artist,
                album: track.album,
                durationMs: track.durationMs,
                candidates: lookupResult.rows
            ).filter { sameArtistEntity($0.artist, best.artist) }
        }

        if !coverCandidates.isEmpty {
            let coverLookup = await fetchCover(options: coverCandidates)
            if let uri = coverLookup.uri {
                rememberAlbumCover(artist: track.artist, album: track.album, uri: uri)
                if let fileURL = URL(string: uri), let bytes = try? Data(contentsOf: fileURL) {
                    _ = artworkCache.storeAutoAlbumCover(data: bytes, forRemoteURL: fallbackKey)
                }
                return uri
            }
        }

        if let gdURLString = await gdPicURL, let gdURL = URL(string: gdURLString), isPublicHTTPSURL(gdURLString) {
            if let response = try? await client.get(
                url: gdURL,
                headers: Self.coverHeaders(for: gdURL),
                timeout: .metadataImage,
                maxBytes: 3 * 1024 * 1024,
                maxRetries: 0
            ), response.status == 200,
            ArtworkCacheManager.isValidImageData(response.data),
            let storedURI = artworkCache.storeAutoAlbumCover(data: response.data, forRemoteURL: fallbackKey) {
                rememberAlbumCover(artist: track.artist, album: track.album, uri: storedURI)
                return storedURI
            }
        }

        return nil
    }

    public static func hasUsableCover(_ uri: String?) -> Bool {
        guard let trimmed = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return false
        }
        if trimmed.lowercased().hasPrefix("file://") {
            guard let url = URL(string: trimmed) else { return false }
            return ArtworkCacheManager.usableArtworkFile(at: url)
        }
        return true
    }

    private static func coverHeaders(for url: URL) -> [String: String] {
        var headers = ["Accept": "image/*"]
        let host = url.host?.lowercased() ?? ""
        if host == "music.126.net" || host.hasSuffix(".music.126.net") {
            headers["Referer"] = "https://music.163.com/"
        } else if host == "y.gtimg.cn" || host.hasSuffix(".y.gtimg.cn") {
            headers["Referer"] = "https://y.qq.com/"
        } else if host.hasSuffix("gdstudio.xyz") || host.hasSuffix("kuwo.cn") || host.hasSuffix("joox.com") {
            headers["Referer"] = "https://music.gdstudio.xyz/"
        }
        return headers
    }

    private static func effectiveSearchTitle(queryTitle: String, baseTitle: String, queryArtist: String?) -> String {
        if let queryArtist, let (left, right) = splitDashArtistTitle(queryTitle) {
            if sameArtistEntity(left, queryArtist) {
                let stripped = stripTitleBracketsAndSuffixes(right)
                return stripped.isEmpty ? right : stripped
            }
            if sameArtistEntity(right, queryArtist) {
                let stripped = stripTitleBracketsAndSuffixes(left)
                return stripped.isEmpty ? left : stripped
            }
        }
        return baseTitle
    }

    private enum LookupChannel: Equatable {
        case netEase
        case itunes
        case gdStudio
        case musicBrainz
        case deezer
        case theAudioDB

        var providerSource: MetadataSource {
            switch self {
            case .netEase: return .netEase
            case .itunes: return .itunes
            case .gdStudio: return .qqMusic
            case .musicBrainz: return .musicBrainz
            case .deezer: return .deezer
            case .theAudioDB: return .theAudioDB
            }
        }

        var diagnosticName: String {
            switch self {
            case .gdStudio: return "gdstudio"
            default: return providerSource.rawValue.lowercased()
            }
        }
    }

    private func onlineCoverFallbackKey(for track: CatalogTrack) -> String {
        let titleKey = normalizeTrackTag(stripTitleBracketsAndSuffixes(track.title))
        let artistKey = primaryArtistKey(track.artist)
        return "online-cover-fallback:\(titleKey)|\(artistKey)"
    }

    // MARK: - Two-Wave Concurrent Provider Race

    public func lookup(
        title: String,
        artist: String?,
        album: String?,
        durationMs: Int64 = 0,
        needCover: Bool = true,
        stopOnFirstMatch: Bool = true,
        includeSlowOverseasWave: Bool = true
    ) async -> TrackMetadataLookup {
        guard OnlineMaterialsPolicy.isEnabled() else {
            return TrackMetadataLookup(rows: [], providerAvailable: false, failure: .permission)
        }
        guard let queryTitle = networkTitle(title) else {
            return TrackMetadataLookup(rows: [], providerAvailable: true, failure: .noMatch)
        }
        let queryArtist = networkHint(artist)
        let queryAlbum = networkHint(album)
        let baseTitle = {
            let s = stripTitleBracketsAndSuffixes(queryTitle)
            return s.isEmpty ? queryTitle : s
        }()
        let primaryArtist = primaryArtistHint(queryArtist)
        let supplementalEnabled = OnlineMaterialsPolicy.isSupplementalArtEnabled()
        let nowStart = monotonicMillis()
        let countryCode = Locale.current.region?.identifier ?? ""
        let cnPreferred = countryCode.caseInsensitiveCompare("CN") == .orderedSame ||
            containsCjk(queryTitle) || containsCjk(queryArtist)

        var fastWave: [LookupChannel] = []
        if supplementalEnabled {
            fastWave.append(.netEase)
            fastWave.append(.gdStudio)
        }
        fastWave.append(.itunes)
        if !cnPreferred { fastWave.append(.deezer) }

        let allChannels: [LookupChannel] = [.netEase, .itunes, .gdStudio, .musicBrainz, .deezer, .theAudioDB]
        let slowWave = allChannels.filter { !fastWave.contains($0) }

        var outcomes: [MetadataSourceOutcome] = []
        var allRows: [TrackMetadataCandidate] = []
        var earlyMatched = false

        func runWave(_ channels: [LookupChannel]) async {
            guard !channels.isEmpty, !(stopOnFirstMatch && earlyMatched) else { return }
            let nowWave = monotonicMillis()
            let hasHealthy = channels.contains { !isProviderDegraded($0.providerSource, now: nowWave) }

            await withTaskGroup(of: MetadataSourceOutcome.self) { group in
                for channel in channels {
                    let tight = hasHealthy && isProviderDegraded(channel.providerSource, now: nowStart)
                    group.addTask { [self] in
                        await self.queryChannel(
                            channel: channel,
                            queryTitle: queryTitle,
                            baseTitle: baseTitle,
                            queryArtist: queryArtist,
                            primaryArtist: primaryArtist,
                            queryAlbum: queryAlbum,
                            tightTimeout: tight
                        )
                    }
                }

                for await outcome in group {
                    outcomes.append(outcome)
                    if !outcome.rows.isEmpty {
                        allRows.append(contentsOf: outcome.rows)
                        if stopOnFirstMatch && !earlyMatched {
                            if let best = bestAutomaticMatch(
                                title: queryTitle,
                                artist: queryArtist,
                                album: queryAlbum,
                                durationMs: durationMs,
                                rows: allRows
                            ) {
                                let coverReady = !needCover || !safeCoverCandidates(
                                    [best] + matchingTracks(
                                        title: queryTitle,
                                        artist: queryArtist,
                                        album: queryAlbum,
                                        durationMs: durationMs,
                                        candidates: allRows
                                    ).filter { sameArtistEntity($0.artist, best.artist) }
                                ).isEmpty
                                if coverReady {
                                    earlyMatched = true
                                    // Brief grace window to let already-arriving Wave 1 partner finish, then cancel slow stragglers.
                                    group.cancelAll()
                                    break
                                }
                            }
                        }
                    }
                }
            }
        }

        // Wave 1: fastest CN-friendly & official sources (NetEase + iTunes HK/TW/US).
        await runWave(fastWave)

        // Wave 2: fallback sources (MusicBrainz, Deezer, TheAudioDB) ONLY if Wave 1 didn't complete match + cover.
        if includeSlowOverseasWave && (!earlyMatched || !stopOnFirstMatch) && OnlineMaterialsPolicy.isEnabled() {
            await runWave(slowWave)
        }

        guard OnlineMaterialsPolicy.isEnabled() else {
            return TrackMetadataLookup(rows: [], providerAvailable: false, failure: .permission)
        }

        let extraAllowed = OnlineMaterialsPolicy.isSupplementalArtEnabled()
        let permitted = outcomes.flatMap(\.rows).filter { cand in
            extraAllowed || (cand.source != .netEase && cand.source != .theAudioDB)
        }
        let failure = strongestMetadataFailure(outcomes.map { MetadataFailureSignal(failure: $0.failure, status: $0.status) })
        let resolvedFailure: OnlineLookupFailure
        if earlyMatched {
            resolvedFailure = .none
        } else if failure.failure != .none {
            resolvedFailure = failure.failure
        } else {
            resolvedFailure = permitted.isEmpty ? .noMatch : .none
        }

        return TrackMetadataLookup(
            rows: permitted,
            providerAvailable: outcomes.contains { $0.attempted && $0.available },
            retryableFailure: earlyMatched ? false : metadataHasRetryableFailure(outcomes),
            retryAfterMillis: outcomes.compactMap(\.retryAfterMillis).max(),
            failure: resolvedFailure,
            status: earlyMatched ? 200 : failure.status
        )
    }

    // MARK: - Cover Download & Caching

    public func fetchCover(options: [TrackMetadataCandidate]) async -> TrackMetadataCoverLookup {
        func permitted(_ url: String) -> Bool {
            OnlineMaterialsPolicy.isEnabled() &&
                ((publicImageUrl(url) == nil && publicImageUrl(url, audioDb: true) == nil) ||
                    OnlineMaterialsPolicy.isSupplementalArtEnabled())
        }

        let deadline = monotonicMillis() + metadataCoverLookupTimeoutMs
        let urls = safeCoverCandidates(options).filter(permitted)

        for url in urls {
            if Task.isCancelled { return TrackMetadataCoverLookup(failure: .transient) }
            if let cached = artworkCache.cachedAutoAlbumURI(forRemoteURL: url) {
                return TrackMetadataCoverLookup(uri: cached)
            }
        }

        var retryableFailure = false
        var retryAfterMillis: Int64?
        var failures: [MetadataFailureSignal] = []
        var failedHosts: Set<String> = []

        for urlString in urls {
            if Task.isCancelled { break }
            let sizedUrlString = sizedArtworkURL(urlString, targetPixels: 800)
            let fetchCandidate = allowedMetadataUrl(sizedUrlString, image: true) != nil ? sizedUrlString : urlString
            guard permitted(urlString), let url = allowedMetadataUrl(fetchCandidate, image: true) else { continue }
            let host = url.host?.lowercased() ?? ""
            if !host.isEmpty && failedHosts.contains(host) { continue }
            let slowOverseas = !host.isEmpty && isSlowOverseasHost(host)
            if slowOverseas, await client.circuitBreaker.isDegraded(host: host) { continue }
            if remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil { break }

            do {
                let response = try await client.get(
                    url: url,
                    headers: Self.coverHeaders(for: url),
                    timeout: slowOverseas ? .overseasMetadata : .metadataImage,
                    maxBytes: 3 * 1024 * 1024,
                    maxRetries: 0,
                    followSafeRedirects: { sourceURL, targetURL in
                        guard let allowedTarget = allowedMetadataUrl(targetURL.absoluteString, image: true) else {
                            return false
                        }
                        return Self.imageOrigin(allowedTarget) == Self.imageOrigin(sourceURL)
                    },
                    deadlineElapsedMs: deadline
                )
                if response.status != 200 {
                    let failure = onlineLookupFailure(status: response.status)
                    retryableFailure = retryableFailure || metadataFailureRetryable(failure)
                    if let ra = metadataRetryAfter(status: response.status, header: response.retryAfter) {
                        retryAfterMillis = max(retryAfterMillis ?? 0, ra)
                    }
                    failures.append(MetadataFailureSignal(failure: failure, status: response.status))
                    continue
                }
                guard ArtworkCacheManager.isValidImageData(response.data),
                      let storedURI = artworkCache.storeAutoAlbumCover(data: response.data, forRemoteURL: urlString) else {
                    retryableFailure = true
                    failures.append(MetadataFailureSignal(failure: .parse))
                    continue
                }
                return TrackMetadataCoverLookup(uri: storedURI)
            } catch is CancellationError {
                break
            } catch {
                retryableFailure = true
                if !host.isEmpty { failedHosts.insert(host) }
                failures.append(MetadataFailureSignal(failure: .transient))
            }
        }

        let strongest = strongestMetadataFailure(failures)
        return TrackMetadataCoverLookup(
            uri: nil,
            retryableFailure: retryableFailure,
            retryAfterMillis: retryAfterMillis,
            failure: strongest.failure != .none ? strongest.failure : .noMatch,
            status: strongest.status
        )
    }

    public func downloadManualCover(from candidate: TrackMetadataCandidate, forTrackId trackId: String) async -> String? {
        for urlString in coverUrls(candidate) {
            guard let url = allowedMetadataUrl(urlString, image: true) else { continue }
            guard let response = try? await client.get(
                url: url,
                headers: Self.coverHeaders(for: url),
                timeout: .metadataImage,
                maxBytes: 4 * 1024 * 1024,
                maxRetries: 1,
                followSafeRedirects: { src, dst in
                    guard let allowed = allowedMetadataUrl(dst.absoluteString, image: true) else { return false }
                    return Self.imageOrigin(allowed) == Self.imageOrigin(src)
                }
            ), response.status == 200, ArtworkCacheManager.isValidImageData(response.data) else { continue }
            if let uri = artworkCache.storeManualAlbumCover(data: response.data, trackId: trackId) {
                return uri
            }
        }
        return nil
    }

    private static func imageOrigin(_ url: URL) -> String {
        let s = url.absoluteString
        if publicImageUrl(s) != nil { return "netease" }
        if publicImageUrl(s, audioDb: true) != nil { return "audiodb" }
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix("mzstatic.com") { return "itunes" }
        if host.hasSuffix("dzcdn.net") { return "deezer" }
        if host.hasSuffix("y.gtimg.cn") { return "qq" }
        if host.hasSuffix("kuwo.cn") { return "kuwo" }
        if host.hasSuffix("joox.com") { return "joox" }
        if host.hasSuffix("gdstudio.xyz") { return "gdstudio" }
        return "archive"
    }

    // MARK: - Per-Provider Queries

    private func queryChannel(
        channel: LookupChannel,
        queryTitle: String,
        baseTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        queryAlbum: String?,
        tightTimeout: Bool
    ) async -> MetadataSourceOutcome {
        let startedAt = monotonicMillis()
        func report(status: Int? = nil, parse: String = "n/a", failure: OnlineLookupFailure = .none) {
            OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
                provider: channel.diagnosticName,
                status: status,
                parse: parse,
                cache: "bypass",
                elapsedMs: max(0, monotonicMillis() - startedAt),
                failure: failure
            ))
        }

        if Task.isCancelled { return MetadataSourceOutcome() }
        guard OnlineMaterialsPolicy.isEnabled() else {
            report(failure: .permission)
            return MetadataSourceOutcome(failure: .permission)
        }

        switch channel {
        case .netEase:
            guard OnlineMaterialsPolicy.isSupplementalArtEnabled() else {
                report(failure: .permission)
                return MetadataSourceOutcome(failure: .permission)
            }
            return await queryNetEase(
                queryTitle: queryTitle,
                baseTitle: baseTitle,
                queryArtist: queryArtist,
                primaryArtist: primaryArtist,
                report: report
            )

        case .gdStudio:
            guard OnlineMaterialsPolicy.isSupplementalArtEnabled() else {
                report(failure: .permission)
                return MetadataSourceOutcome(failure: .permission)
            }
            return await queryGDStudio(
                queryTitle: queryTitle,
                baseTitle: baseTitle,
                queryArtist: queryArtist,
                primaryArtist: primaryArtist,
                queryAlbum: queryAlbum,
                report: report
            )

        case .itunes:
            return await queryITunes(
                queryTitle: queryTitle,
                baseTitle: baseTitle,
                queryArtist: queryArtist,
                primaryArtist: primaryArtist,
                queryAlbum: queryAlbum,
                tightTimeout: tightTimeout,
                report: report
            )

        case .musicBrainz:
            return await queryMusicBrainz(
                queryTitle: queryTitle,
                baseTitle: baseTitle,
                queryArtist: queryArtist,
                primaryArtist: primaryArtist,
                tightTimeout: tightTimeout,
                report: report
            )

        case .deezer:
            return await queryDeezer(
                queryTitle: queryTitle,
                queryArtist: queryArtist,
                queryAlbum: queryAlbum,
                tightTimeout: tightTimeout,
                report: report
            )

        case .theAudioDB:
            return await queryTheAudioDB(
                queryTitle: queryTitle,
                queryArtist: queryArtist,
                primaryArtist: primaryArtist,
                queryAlbum: queryAlbum,
                report: report
            )
        }
    }

    private func queryNetEase(
        queryTitle: String,
        baseTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        report: (Int?, String, OnlineLookupFailure) -> Void
    ) async -> MetadataSourceOutcome {
        let searchTitle = Self.effectiveSearchTitle(queryTitle: queryTitle, baseTitle: baseTitle, queryArtist: queryArtist)
        let dashPair = queryArtist == nil ? splitDashArtistTitle(queryTitle) : nil
        var rawQueries: [String] = []
        if let (left, right) = dashPair {
            rawQueries.append("\(stripTitleBracketsAndSuffixes(left)) \(stripTitleBracketsAndSuffixes(right))")
        }
        if !searchTitle.isEmpty && searchTitle != queryTitle {
            rawQueries.append([searchTitle, primaryArtist].compactMap { $0 }.joined(separator: " "))
            rawQueries.append([queryTitle, queryArtist].compactMap { $0 }.joined(separator: " "))
        } else {
            rawQueries.append([queryTitle, primaryArtist].compactMap { $0 }.joined(separator: " "))
            if let queryArtist, queryArtist != primaryArtist {
                rawQueries.append([queryTitle, queryArtist].joined(separator: " "))
            }
        }
        let queries = Array(deduplicatedOrdered(
            rawQueries
                .map { String($0.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }
                .filter { !$0.isEmpty }
        ).prefix(2))

        var collected: [TrackMetadataCandidate] = []
        var seenIds: Set<String> = []
        var lastError: (status: Int, failure: OnlineLookupFailure, retryAfter: Int64?)?

        func parseSongs(from root: [String: Any]) -> [TrackMetadataCandidate] {
            let songs = ((root["result"] as? [String: Any])?["songs"] as? [[String: Any]]) ?? []
            var batch: [TrackMetadataCandidate] = []
            for row in songs.prefix(20) {
                let id = jsonStringOrNumber(row["id"])
                let title = jsonString(row["name"])
                guard !id.isEmpty, !title.isEmpty else { continue }
                let ar = (row["ar"] as? [[String: Any]]) ?? (row["artists"] as? [[String: Any]]) ?? []
                let rawArtist = ar.map { jsonString($0["name"]) }.filter { !$0.isEmpty }.joined(separator: ", ")
                let artist: String = {
                    guard let queryArtist, !rawArtist.isEmpty, artistMatchScore(queryArtist, rawArtist) == nil else {
                        return rawArtist
                    }
                    let aliases: [String] = ar.flatMap { item -> [String] in
                        let a = (item["alias"] as? [Any])?.compactMap { $0 as? String } ?? []
                        let t = (item["tns"] as? [Any])?.compactMap { $0 as? String } ?? []
                        return a + t
                    }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if let matchedAlias = aliases.first(where: { artistMatchScore(queryArtist, $0) != nil }) {
                        return "\(rawArtist) (\(matchedAlias))"
                    }
                    return rawArtist
                }()
                let al = (row["al"] as? [String: Any]) ?? (row["album"] as? [String: Any])
                let album = jsonString(al?["name"])
                let rawPic = jsonString(al?["picUrl"])
                let rawBlur = jsonString(al?["blurPicUrl"])
                let rawArt = (!rawPic.isEmpty ? rawPic : rawBlur).replacingOccurrences(of: "http://", with: "https://")
                let art = publicImageUrl(rawArt)
                let durationMs = max(0, jsonInt64(row["dt"], default: jsonInt64(row["duration"])))
                if seenIds.insert(id).inserted {
                    let cand = TrackMetadataCandidate(
                        id: id, title: title, artist: artist, album: album,
                        durationMs: durationMs, source: .netEase, coverRef: art
                    )
                    batch.append(cand)
                    collected.append(cand)
                }
            }
            return batch
        }

        for term in queries {
            if Task.isCancelled { return MetadataSourceOutcome() }
            let encoded = urlEncodeQueryComponent(term)
            let endpoints = [
                "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=1&limit=15",
                "https://music.163.com/api/search/get/web?s=\(encoded)&type=1&limit=15"
            ]
            var matchedThisTerm = false
            for (idx, endpoint) in endpoints.enumerated() {
                if Task.isCancelled { return MetadataSourceOutcome() }
                // Only fall back to search/get/web when cloudsearch/pc returned no rows or failed.
                if idx > 0 && !collected.isEmpty { break }
                guard let url = URL(string: endpoint) else { continue }
                do {
                    let response = try await client.get(
                        url: url,
                        headers: [
                            "Accept": "application/json",
                            "Referer": "https://music.163.com/"
                        ],
                        timeout: .publicSearch,
                        maxBytes: 1_048_576,
                        maxRetries: idx == 0 ? 1 : 0
                    )
                    if !(200...299).contains(response.status) {
                        let failure = onlineLookupFailure(status: response.status)
                        let ra = metadataRetryAfter(status: response.status, header: response.retryAfter)
                        lastError = (response.status, failure, ra)
                        continue
                    }
                    guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                          jsonInt(root["code"]) == 200 else {
                        lastError = (response.status, .parse, nil)
                        continue
                    }
                    let batch = parseSongs(from: root)
                    if !batch.isEmpty {
                        lastError = nil
                    }
                    if hasExactMetadataCandidate(title: queryTitle, artist: queryArtist, candidates: batch) {
                        matchedThisTerm = true
                        break
                    }
                    if !batch.isEmpty {
                        break
                    }
                } catch is CancellationError {
                    return MetadataSourceOutcome()
                } catch _ where Task.isCancelled {
                    return MetadataSourceOutcome()
                } catch {
                    recordProviderTransientFailure(.netEase, now: monotonicMillis())
                    lastError = (0, .transient, nil)
                }
            }
            if matchedThisTerm { break }
        }

        if collected.isEmpty, let err = lastError {
            if err.failure == .transient {
                recordProviderTransientFailure(.netEase, now: monotonicMillis())
            }
            report(err.status > 0 ? err.status : nil, err.failure == .parse ? "invalid" : "n/a", err.failure)
            return MetadataSourceOutcome(
                attempted: true,
                retryableFailure: metadataFailureRetryable(err.failure),
                retryAfterMillis: err.retryAfter,
                failure: err.failure,
                status: err.status > 0 ? err.status : nil
            )
        }

        recordProviderSuccess(.netEase)
        let failure: OnlineLookupFailure = collected.isEmpty ? .noMatch : .none
        report(200, "valid", failure)
        return MetadataSourceOutcome(
            rows: collected,
            attempted: true,
            available: true,
            failure: failure,
            status: 200
        )
    }

    private func queryGDStudio(
        queryTitle: String,
        baseTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        queryAlbum: String?,
        report: (Int?, String, OnlineLookupFailure) -> Void
    ) async -> MetadataSourceOutcome {
        if Task.isCancelled { return MetadataSourceOutcome() }
        let searchTitle = Self.effectiveSearchTitle(queryTitle: queryTitle, baseTitle: baseTitle, queryArtist: queryArtist)
        let dashPair = queryArtist == nil ? splitDashArtistTitle(queryTitle) : nil
        let rawTerm: String
        if let (left, right) = dashPair {
            rawTerm = "\(stripTitleBracketsAndSuffixes(left)) \(stripTitleBracketsAndSuffixes(right))"
        } else {
            rawTerm = [searchTitle, primaryArtist].compactMap { $0 }.joined(separator: " ")
        }
        let cleanTerm = String(
            rawTerm.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(100)
        )
        guard !cleanTerm.isEmpty else {
            return MetadataSourceOutcome(attempted: true, available: true, failure: .noMatch, status: 200)
        }

        let hits = await GDStudioClient.shared.search(query: cleanTerm, sources: ["netease", "kuwo"], count: 6)
        if Task.isCancelled { return MetadataSourceOutcome() }
        guard !hits.isEmpty else {
            report(200, "valid", .noMatch)
            return MetadataSourceOutcome(rows: [], attempted: true, available: true, failure: .noMatch, status: 200)
        }

        // Build provisional candidates first so we only resolve types=pic for the best-matching hits.
        let provisional: [(hit: GDStudioTrack, candidate: TrackMetadataCandidate)] = hits.map { hit in
            let source: MetadataSource = hit.provider.lowercased() == "netease" ? .netEase : .qqMusic
            let directCover = hit.coverUrl.flatMap { allowedMetadataUrl($0, image: true)?.absoluteString }
            let cand = TrackMetadataCandidate(
                id: "gd:\(hit.provider):\(hit.id)",
                title: hit.title,
                artist: hit.artist,
                album: hit.album,
                durationMs: 0,
                source: source,
                coverRef: directCover
            )
            return (hit, cand)
        }

        let matchedIds = Set(
            matchingTracks(
                title: queryTitle,
                artist: queryArtist,
                album: queryAlbum,
                durationMs: 0,
                candidates: provisional.map(\.candidate)
            ).prefix(3).map(\.id)
        )

        var resolvedCovers: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for pair in provisional where pair.candidate.coverRef == nil && matchedIds.contains(pair.candidate.id) {
                let picId = pair.hit.picId ?? pair.hit.id
                let provider = pair.hit.provider
                let candId = pair.candidate.id
                group.addTask {
                    let resolved = await GDStudioClient.shared.resolveCoverURL(source: provider, picOrTrackId: picId)
                    return (candId, resolved.flatMap { allowedMetadataUrl($0, image: true)?.absoluteString })
                }
            }
            for await (candId, url) in group {
                if let url { resolvedCovers[candId] = url }
            }
        }

        let rows: [TrackMetadataCandidate] = provisional.map { pair in
            guard pair.candidate.coverRef == nil, let resolved = resolvedCovers[pair.candidate.id] else {
                return pair.candidate
            }
            return TrackMetadataCandidate(
                id: pair.candidate.id,
                title: pair.candidate.title,
                artist: pair.candidate.artist,
                album: pair.candidate.album,
                durationMs: pair.candidate.durationMs,
                source: pair.candidate.source,
                coverRef: resolved
            )
        }

        recordProviderSuccess(.qqMusic)
        let failure: OnlineLookupFailure = rows.isEmpty ? .noMatch : .none
        report(200, "valid", failure)
        return MetadataSourceOutcome(rows: rows, attempted: true, available: true, failure: failure, status: 200)
    }

    private func queryITunes(
        queryTitle: String,
        baseTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        queryAlbum: String?,
        tightTimeout: Bool,
        report: (Int?, String, OnlineLookupFailure) -> Void
    ) async -> MetadataSourceOutcome {
        let budgetMs = tightTimeout ? Self.degradedProviderTimeoutMs : Self.itunesTimeoutMs
        let deadline = monotonicMillis() + budgetMs
        let searchTitle = Self.effectiveSearchTitle(queryTitle: queryTitle, baseTitle: baseTitle, queryArtist: queryArtist)
        let dashPair = queryArtist == nil ? splitDashArtistTitle(queryTitle) : nil
        let rawTerm: String
        if let (left, right) = dashPair {
            rawTerm = "\(stripTitleBracketsAndSuffixes(left)) \(stripTitleBracketsAndSuffixes(right))"
        } else {
            rawTerm = [searchTitle, primaryArtist].compactMap { $0 }.joined(separator: " ")
        }
        let cleanTerm = String(
            rawTerm.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(100)
        )
        let isCjk = containsCjk(queryTitle) || containsCjk(queryArtist)
        // NEVER use country=CN (Apple disabled public iTunes search on CN storefront).
        let storefronts = isCjk ? ["HK", "TW", "US"] : ["US", "HK"]
        let maxStores = tightTimeout ? 1 : 2

        var found: [TrackMetadataCandidate] = []
        var seenIds: Set<String> = []
        var invalid = false

        for country in storefronts.prefix(maxStores) {
            if Task.isCancelled { return MetadataSourceOutcome() }
            if remainingTimeoutBudget(base: .metadataJSON, deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil {
                break
            }
            guard let url = URL(string: "https://itunes.apple.com/search?term=\(urlEncodeQueryComponent(cleanTerm))&country=\(country)&media=music&entity=song&limit=12") else {
                continue
            }
            do {
                let response = try await client.get(
                    url: url,
                    headers: ["Accept": "application/json"],
                    timeout: .metadataJSON,
                    maxBytes: 640 * 1024,
                    maxRetries: 0,
                    deadlineElapsedMs: deadline
                )
                if response.status != 200 {
                    let failure = onlineLookupFailure(status: response.status)
                    if failure == .transient { recordProviderTransientFailure(.itunes, now: monotonicMillis()) }
                    if !found.isEmpty { break }
                    report(response.status, "n/a", failure)
                    return MetadataSourceOutcome(
                        attempted: true,
                        retryableFailure: metadataFailureRetryable(failure),
                        retryAfterMillis: metadataRetryAfter(status: response.status, header: response.retryAfter),
                        failure: failure,
                        status: response.status
                    )
                }
                guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                      let parsed = titleMetadataRows(json: json, source: .itunes) else {
                    invalid = true
                    continue
                }
                for cand in parsed where seenIds.insert(cand.id).inserted {
                    found.append(cand)
                }
                if hasExactMetadataCandidate(title: queryTitle, artist: queryArtist, candidates: parsed) ||
                    (dashPair != nil && !matchingTracks(title: queryTitle, artist: queryArtist, album: queryAlbum, durationMs: 0, candidates: parsed).isEmpty) {
                    break
                }
            } catch is CancellationError {
                return MetadataSourceOutcome()
            } catch _ where Task.isCancelled {
                return MetadataSourceOutcome()
            } catch {
                recordProviderTransientFailure(.itunes, now: monotonicMillis())
                if !found.isEmpty { break }
                report(nil, "n/a", .transient)
                return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .transient)
            }
        }

        if found.isEmpty && invalid {
            report(200, "invalid", .parse)
            return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .parse, status: 200)
        }
        recordProviderSuccess(.itunes)
        let failure: OnlineLookupFailure = found.isEmpty ? .noMatch : .none
        report(200, "valid", failure)
        return MetadataSourceOutcome(rows: found, attempted: true, available: true, failure: failure, status: 200)
    }

    private func queryMusicBrainz(
        queryTitle: String,
        baseTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        tightTimeout: Bool,
        report: (Int?, String, OnlineLookupFailure) -> Void
    ) async -> MetadataSourceOutcome {
        if await client.circuitBreaker.isDegraded(host: "musicbrainz.org") {
            return MetadataSourceOutcome()
        }
        let budgetMs = tightTimeout ? Self.degradedProviderTimeoutMs : Int64(NetworkTimeoutBudget.overseasMetadata.totalMillis)
        let dashPair = queryArtist == nil ? splitDashArtistTitle(queryTitle) : nil
        let mbTitle: String = {
            if let right = dashPair?.1 {
                let s = stripTitleBracketsAndSuffixes(right)
                return s.isEmpty ? baseTitle : s
            }
            return baseTitle
        }()
        let mbArtist = primaryArtist ?? dashPair.flatMap { primaryArtistHint($0.0) }
        func literal(_ v: String) -> String {
            "\"" + v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let expr = "recording:\(literal(mbTitle))" + (mbArtist.map { " AND artist:\(literal($0))" } ?? "")
        guard let url = URL(string: "https://musicbrainz.org/ws/2/recording/?query=\(urlEncodeQueryComponent(expr))&fmt=json&limit=18") else {
            return MetadataSourceOutcome()
        }

        let waitMs = await MusicBrainzRateGate.shared.reserveWaitMillis()
        if waitMs > 0 {
            try? await Task.sleep(nanoseconds: UInt64(waitMs) * 1_000_000)
        }
        if Task.isCancelled || !OnlineMaterialsPolicy.isEnabled() { return MetadataSourceOutcome() }
        if await client.circuitBreaker.isDegraded(host: "musicbrainz.org") { return MetadataSourceOutcome() }

        let deadline = monotonicMillis() + budgetMs
        do {
            let response = try await client.get(
                url: url,
                headers: ["Accept": "application/json"],
                timeout: .overseasMetadata,
                maxBytes: 640 * 1024,
                maxRetries: 0,
                deadlineElapsedMs: deadline
            )
            if response.status != 200 {
                let failure = onlineLookupFailure(status: response.status)
                if failure == .transient { recordProviderTransientFailure(.musicBrainz, now: monotonicMillis()) }
                report(response.status, "n/a", failure)
                return MetadataSourceOutcome(
                    attempted: true,
                    retryableFailure: metadataFailureRetryable(failure),
                    retryAfterMillis: metadataRetryAfter(status: response.status, header: response.retryAfter),
                    failure: failure,
                    status: response.status
                )
            }
            guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                  let rows = titleMetadataRows(json: json, source: .musicBrainz) else {
                report(200, "invalid", .parse)
                return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .parse, status: 200)
            }
            recordProviderSuccess(.musicBrainz)
            let failure: OnlineLookupFailure = rows.isEmpty ? .noMatch : .none
            report(200, "valid", failure)
            return MetadataSourceOutcome(rows: rows, attempted: true, available: true, failure: failure, status: 200)
        } catch is CancellationError {
            return MetadataSourceOutcome()
        } catch _ where Task.isCancelled {
            return MetadataSourceOutcome()
        } catch {
            recordProviderTransientFailure(.musicBrainz, now: monotonicMillis())
            report(nil, "n/a", .transient)
            return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .transient)
        }
    }

    private func queryDeezer(
        queryTitle: String,
        queryArtist: String?,
        queryAlbum: String?,
        tightTimeout: Bool,
        report: (Int?, String, OnlineLookupFailure) -> Void
    ) async -> MetadataSourceOutcome {
        if await client.circuitBreaker.isDegraded(host: "api.deezer.com") {
            return MetadataSourceOutcome()
        }
        let budgetMs = tightTimeout ? Self.degradedProviderTimeoutMs : Int64(NetworkTimeoutBudget.overseasMetadata.totalMillis)
        let deadline = monotonicMillis() + budgetMs
        let urls = metadataSearchTerms(title: queryTitle, artist: queryArtist, album: queryAlbum)
            .compactMap { URL(string: "https://api.deezer.com/search?q=\(urlEncodeQueryComponent($0))&limit=18") }
        let maxUrls = tightTimeout ? 1 : min(urls.count, 2)

        var found: [TrackMetadataCandidate] = []
        var seenIds: Set<String> = []
        var invalid = false

        for url in urls.prefix(maxUrls) {
            if Task.isCancelled { return MetadataSourceOutcome() }
            if remainingTimeoutBudget(base: .overseasMetadata, deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil {
                break
            }
            do {
                let response = try await client.get(
                    url: url,
                    headers: ["Accept": "application/json"],
                    timeout: .overseasMetadata,
                    maxBytes: 640 * 1024,
                    maxRetries: 0,
                    deadlineElapsedMs: deadline
                )
                if response.status != 200 {
                    let failure = onlineLookupFailure(status: response.status)
                    if failure == .transient { recordProviderTransientFailure(.deezer, now: monotonicMillis()) }
                    if !found.isEmpty { break }
                    report(response.status, "n/a", failure)
                    return MetadataSourceOutcome(
                        attempted: true,
                        retryableFailure: metadataFailureRetryable(failure),
                        retryAfterMillis: metadataRetryAfter(status: response.status, header: response.retryAfter),
                        failure: failure,
                        status: response.status
                    )
                }
                guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                      let parsed = titleMetadataRows(json: json, source: .deezer) else {
                    invalid = true
                    // Fast-degrade when Deezer returns geo-blocked empty data=[] with total>0.
                    recordProviderTransientFailure(.deezer, now: monotonicMillis())
                    break
                }
                for cand in parsed where seenIds.insert(cand.id).inserted {
                    found.append(cand)
                }
                if hasExactMetadataCandidate(title: queryTitle, artist: queryArtist, candidates: parsed) {
                    break
                }
            } catch is CancellationError {
                return MetadataSourceOutcome()
            } catch _ where Task.isCancelled {
                return MetadataSourceOutcome()
            } catch {
                recordProviderTransientFailure(.deezer, now: monotonicMillis())
                if !found.isEmpty { break }
                report(nil, "n/a", .transient)
                return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .transient)
            }
        }

        if found.isEmpty && invalid {
            report(200, "invalid", .parse)
            return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .parse, status: 200)
        }
        recordProviderSuccess(.deezer)
        let failure: OnlineLookupFailure = found.isEmpty ? .noMatch : .none
        report(200, "valid", failure)
        return MetadataSourceOutcome(rows: found, attempted: true, available: true, failure: failure, status: 200)
    }

    private func queryTheAudioDB(
        queryTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        queryAlbum: String?,
        report: (Int?, String, OnlineLookupFailure) -> Void
    ) async -> MetadataSourceOutcome {
        guard let queryArtist, let queryAlbum, OnlineMaterialsPolicy.isSupplementalArtEnabled() else {
            return MetadataSourceOutcome()
        }
        if await client.circuitBreaker.isDegraded(host: "www.theaudiodb.com") {
            return MetadataSourceOutcome()
        }
        guard await TheAudioDBRateGate.shared.permit() else {
            report(nil, "n/a", .transient)
            return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .transient)
        }
        let artist = primaryArtist ?? queryArtist
        guard let url = URL(string: "https://www.theaudiodb.com/api/v1/json/123/searchalbum.php?s=\(urlEncodeQueryComponent(artist))&a=\(urlEncodeQueryComponent(queryAlbum))") else {
            return MetadataSourceOutcome()
        }
        let deadline = monotonicMillis() + Int64(NetworkTimeoutBudget.overseasMetadata.totalMillis)
        do {
            let response = try await client.get(
                url: url,
                headers: ["Accept": "application/json"],
                timeout: .overseasMetadata,
                maxBytes: 512 * 1024,
                maxRetries: 0,
                deadlineElapsedMs: deadline
            )
            if response.status == 429 {
                await TheAudioDBRateGate.shared.markRateLimited()
            }
            if response.status != 200 {
                let failure = onlineLookupFailure(status: response.status)
                report(response.status, "n/a", failure)
                return MetadataSourceOutcome(
                    attempted: true,
                    retryableFailure: metadataFailureRetryable(failure),
                    retryAfterMillis: metadataRetryAfter(status: response.status, header: response.retryAfter),
                    failure: failure,
                    status: response.status
                )
            }
            guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
                report(200, "invalid", .parse)
                return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .parse, status: 200)
            }
            recordProviderSuccess(.theAudioDB)
            if let imageUrl = parseAudioDbImage(root: json, artist: artist, album: queryAlbum) {
                let candidate = TrackMetadataCandidate(
                    id: "audiodb-album-art",
                    title: queryTitle,
                    artist: queryArtist,
                    album: queryAlbum,
                    durationMs: 0,
                    source: .theAudioDB,
                    coverRef: imageUrl
                )
                report(200, "valid", .none)
                return MetadataSourceOutcome(rows: [candidate], attempted: true, available: true, failure: .none, status: 200)
            }
            report(200, "valid", .noMatch)
            return MetadataSourceOutcome(rows: [], attempted: true, available: true, failure: .noMatch, status: 200)
        } catch is CancellationError {
            return MetadataSourceOutcome()
        } catch _ where Task.isCancelled {
            return MetadataSourceOutcome()
        } catch {
            recordProviderTransientFailure(.theAudioDB, now: monotonicMillis())
            report(nil, "n/a", .transient)
            return MetadataSourceOutcome(attempted: true, retryableFailure: true, failure: .transient)
        }
    }

    // MARK: - China-Fast High-Res FullPlay Cover Rescue (iTunes 1200 + NetEase 1000 + QQ 800)

    public struct HighResCoverCandidate: Equatable, Sendable {
        public let url: String
        public let source: String
        public let targetEdge: Int
        public let score: Double

        public init(url: String, source: String, targetEdge: Int, score: Double) {
            self.url = url
            self.source = source
            self.targetEdge = targetEdge
            self.score = score
        }
    }

    private struct HighResCoverFetchOutcome: Sendable {
        let url: String?
        let timedOut: Bool
    }

    private enum HighResRaceEvent: Sendable {
        case source(String, HighResCoverCandidate?)
        case graceExpired
        case deadlineExpired
    }

    private static let highResRescueTimeoutMs: Int64 = 2_600
    private static let highResItunesGraceMs: Int64 = 250
    private static let highResSearchBudget = NetworkTimeoutBudget(connectMillis: 1_000, readMillis: 1_600, totalMillis: 2_300)

    /// Selects the highest-confidence Mainland-China-fast HD artwork URL (`>= 800px` target) from candidate hits.
    public static func selectBestHighResCover(from candidates: [HighResCoverCandidate]) -> String? {
        let valid: [(candidate: HighResCoverCandidate, cleanURL: String)] = candidates.compactMap { cand in
            guard cand.score >= 75.0, let clean = usableHighResChinaCoverURL(cand.url) else { return nil }
            return (cand, clean)
        }
        guard !valid.isEmpty else { return nil }
        let sorted = valid.sorted { lhs, rhs in
            let lHigh = lhs.candidate.score >= 92.0
            let rHigh = rhs.candidate.score >= 92.0
            if lHigh != rHigh { return lHigh && !rHigh }
            if lhs.candidate.targetEdge != rhs.candidate.targetEdge {
                return lhs.candidate.targetEdge > rhs.candidate.targetEdge
            }
            return lhs.candidate.score > rhs.candidate.score
        }
        return sorted.first?.cleanURL
    }

    /// Scores direct China provider search results (`netease` or `qq`) against `track` with edition/artist/duration
    /// guards and returns the best China-fast HD cover candidate (`1000px` NetEase / `800px` QQ).
    public static func bestHighResCoverCandidate(
        from hits: [DirectChinaTrack],
        for track: CatalogTrack,
        source: String,
        targetEdge: Int
    ) -> HighResCoverCandidate? {
        let cleanTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }
        let cleanArtist = usefulTag(track.artist)
        let cleanAlbum = usefulTag(track.album)
        let localWantsCover = isCoverOrTributeNoise(title: cleanTitle, album: cleanAlbum ?? "", artist: cleanArtist ?? "")
        let targetVersions = appleMusicVersionTags(cleanTitle)

        var best: HighResCoverCandidate?
        for hit in hits.prefix(8) {
            guard let usableURL = usableHighResChinaCoverURL(hit.coverUrl) else { continue }
            if !localWantsCover && isCoverOrTributeNoise(title: hit.title, album: hit.album, artist: hit.artist) {
                continue
            }
            if appleMusicVersionTags(hit.title) != targetVersions {
                continue
            }
            if track.durationMs > 10_000 && hit.durationMs > 10_000 && abs(hit.durationMs - track.durationMs) > 15_000 {
                continue
            }
            let score = appleMusicScoreCatalogEntry(
                queryTitle: cleanTitle,
                queryArtist: cleanArtist,
                queryAlbum: cleanAlbum,
                entryTitles: [hit.title],
                entryArtists: hit.artist.isEmpty ? [] : [hit.artist],
                entryAlbums: hit.album.isEmpty ? [] : [hit.album]
            )
            guard score >= 75.0 else { continue }
            if best == nil || score > best!.score {
                best = HighResCoverCandidate(url: usableURL, source: source, targetEdge: targetEdge, score: score)
            }
        }
        return best
    }

    /// Rescues blurry/overseas FullPlay covers (such as Deezer Trends thumbnails) by concurrently racing
    /// Mainland-China-fast HD artwork providers: Apple iTunes (`1200x1200bb.jpg`) + NetEase (`1000y1000`) + QQ (`800x800`).
    /// Single-flight coalesced per track with a hard `<= 2.6s` wall timeout.
    public func resolveHighResCover(for track: CatalogTrack) async -> String? {
        guard OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else { return nil }
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let cleanArtist = usefulTag(track.artist)
        let cleanAlbum = usefulTag(track.album)
        let cacheKey = "\(track.id)|\(appleMusicNormalize(title))|\(appleMusicNormalize(cleanArtist ?? ""))"

        if let cached = cachedHighResCover(for: cacheKey) {
            return cached.url
        }

        let coreTitle = appleMusicCoreTitle(title)
        let queryTitle = coreTitle.isEmpty ? title : coreTitle
        let searchQuery = [queryTitle, primaryArtistHint(cleanArtist)]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let outcome = await highResCoverCoalescer.run(key: cacheKey) { [self] in
            await self.raceHighResCoverSources(
                timeoutMs: Self.highResRescueTimeoutMs,
                itunesGraceMs: Self.highResItunesGraceMs,
                itunesLookup: { [appleMusicCatalog] in
                    // Use canonical default `"hk"` so FullPlay cover rescue coalesces & shares the exact 30-min cache
                    // entry with LyricCoordinator (AppleMusicCatalogService already races `us`+`hk` for non-CJK tracks!).
                    guard let identity = await appleMusicCatalog.resolveIdentity(
                        title: title,
                        artist: cleanArtist,
                        album: cleanAlbum,
                        durationMs: track.durationMs,
                        preferredStorefront: "hk"
                    ),
                    let hdURL = usableHighResChinaCoverURL(identity.hdArtworkUrl) else {
                        return nil
                    }
                    return HighResCoverCandidate(url: hdURL, source: "itunes", targetEdge: 1200, score: 100.0)
                },
                neteaseLookup: { [directProviders] in
                    guard !searchQuery.isEmpty else { return nil }
                    let hits = await directProviders.search(provider: "netease", query: searchQuery, timeout: Self.highResSearchBudget)
                    return Self.bestHighResCoverCandidate(from: hits, for: track, source: "netease", targetEdge: 1000)
                },
                qqLookup: { [directProviders] in
                    guard !searchQuery.isEmpty else { return nil }
                    let hits = await directProviders.search(provider: "qq", query: searchQuery, timeout: Self.highResSearchBudget)
                    return Self.bestHighResCoverCandidate(from: hits, for: track, source: "qq", targetEdge: 800)
                }
            )
        }

        if let outcome {
            if let url = outcome.url {
                storeHighResCoverCache(url: url, for: cacheKey, ttlMs: 30 * 60_000)
                return url
            } else if !outcome.timedOut {
                storeHighResCoverCache(url: nil, for: cacheKey, ttlMs: 2 * 60_000)
            }
        }
        return nil
    }

    func resolveHighResCoverForTesting(
        for track: CatalogTrack,
        timeoutMs: Int64 = 2_600,
        itunesGraceMs: Int64 = 250,
        itunesLookup: @escaping @Sendable () async -> HighResCoverCandidate?,
        neteaseLookup: @escaping @Sendable () async -> HighResCoverCandidate?,
        qqLookup: @escaping @Sendable () async -> HighResCoverCandidate?
    ) async -> String? {
        let cacheKey = "\(track.id)|\(appleMusicNormalize(track.title))|\(appleMusicNormalize(track.artist))"
        if let cached = cachedHighResCover(for: cacheKey) {
            return cached.url
        }
        let outcome = await highResCoverCoalescer.run(key: cacheKey) { [self] in
            await self.raceHighResCoverSources(
                timeoutMs: timeoutMs,
                itunesGraceMs: itunesGraceMs,
                itunesLookup: itunesLookup,
                neteaseLookup: neteaseLookup,
                qqLookup: qqLookup
            )
        }
        if let outcome, let url = outcome.url {
            storeHighResCoverCache(url: url, for: cacheKey, ttlMs: 30 * 60_000)
            return url
        }
        return nil
    }

    private func raceHighResCoverSources(
        timeoutMs: Int64,
        itunesGraceMs: Int64,
        itunesLookup: @escaping @Sendable () async -> HighResCoverCandidate?,
        neteaseLookup: @escaping @Sendable () async -> HighResCoverCandidate?,
        qqLookup: @escaping @Sendable () async -> HighResCoverCandidate?
    ) async -> HighResCoverFetchOutcome {
        if Task.isCancelled { return HighResCoverFetchOutcome(url: nil, timedOut: true) }
        return await withTaskGroup(of: HighResRaceEvent.self) { group in
            group.addTask { .source("itunes", await itunesLookup()) }
            group.addTask { .source("netease", await neteaseLookup()) }
            group.addTask { .source("qq", await qqLookup()) }
            let deadlineNs = UInt64(max(100, timeoutMs)) * 1_000_000
            group.addTask {
                try? await Task.sleep(nanoseconds: deadlineNs)
                return .deadlineExpired
            }

            var collected: [HighResCoverCandidate] = []
            var remainingSources = 3
            var itunesFinished = false
            var graceScheduled = false
            var timedOut = false

            for await event in group {
                switch event {
                case .deadlineExpired:
                    timedOut = true
                    group.cancelAll()
                    return HighResCoverFetchOutcome(url: Self.selectBestHighResCover(from: collected), timedOut: timedOut)
                case .graceExpired:
                    if let winner = Self.selectBestHighResCover(from: collected) {
                        group.cancelAll()
                        return HighResCoverFetchOutcome(url: winner, timedOut: false)
                    }
                case let .source(name, candidate):
                    remainingSources = max(0, remainingSources - 1)
                    if name == "itunes" { itunesFinished = true }
                    if let candidate, usableHighResChinaCoverURL(candidate.url) != nil {
                        collected.append(candidate)
                        // Apple iTunes 1200x1200bb.jpg with high confidence wins immediately!
                        if name == "itunes" && candidate.score >= 92.0 {
                            group.cancelAll()
                            return HighResCoverFetchOutcome(url: Self.selectBestHighResCover(from: collected), timedOut: false)
                        }
                        // Strong NetEase 1000px or QQ 800px hit: give Apple iTunes a short grace window, then return fast!
                        if candidate.score >= 92.0 && !itunesFinished && !graceScheduled {
                            graceScheduled = true
                            let graceNs = UInt64(max(20, itunesGraceMs)) * 1_000_000
                            group.addTask {
                                try? await Task.sleep(nanoseconds: graceNs)
                                return .graceExpired
                            }
                        } else if itunesFinished && candidate.score >= 92.0 {
                            group.cancelAll()
                            return HighResCoverFetchOutcome(url: Self.selectBestHighResCover(from: collected), timedOut: false)
                        }
                    } else if name == "itunes" && collected.contains(where: { $0.score >= 92.0 }) {
                        // iTunes returned nil while a high-confidence China HD cover is already waiting -> exit immediately!
                        group.cancelAll()
                        return HighResCoverFetchOutcome(url: Self.selectBestHighResCover(from: collected), timedOut: false)
                    }
                    if remainingSources == 0 {
                        group.cancelAll()
                        return HighResCoverFetchOutcome(url: Self.selectBestHighResCover(from: collected), timedOut: false)
                    }
                }
            }
            group.cancelAll()
            return HighResCoverFetchOutcome(url: Self.selectBestHighResCover(from: collected), timedOut: timedOut)
        }
    }

    private func cachedHighResCover(for key: String) -> (url: String?, expiresAtMs: Int64)? {
        lock.withLock {
            guard let entry = highResCoverCache[key] else { return nil }
            if monotonicMillis() < entry.expiresAtMs {
                return entry
            }
            highResCoverCache.removeValue(forKey: key)
            highResCoverOrder.removeAll { $0 == key }
            return nil
        }
    }

    private func storeHighResCoverCache(url: String?, for key: String, ttlMs: Int64) {
        lock.withLock {
            highResCoverCache[key] = (url, monotonicMillis() + ttlMs)
            highResCoverOrder.removeAll { $0 == key }
            highResCoverOrder.append(key)
            while highResCoverOrder.count > 256 {
                let oldest = highResCoverOrder.removeFirst()
                highResCoverCache.removeValue(forKey: oldest)
            }
        }
    }
}
