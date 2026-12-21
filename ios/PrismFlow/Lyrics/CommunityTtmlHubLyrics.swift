import Foundation

// MARK: - Tier-1 Public Community TTML Word-Synced Hubs (LunaBeat TTML Hub + Zennmn am-lyrics + AMLL Static DB)

public struct CommunityTtmlIndexEntry: Codable, Equatable, Sendable {
    public let path: String
    public let title: String
    public let titles: [String]
    public let artist: String
    public let artists: [String]
    public let albums: [String]
    public let appleMusicId: String?
    public let appleMusicIds: [String]
    public let durationMs: Int64?

    public init(
        path: String,
        title: String,
        artist: String,
        appleMusicId: String? = nil,
        durationMs: Int64? = nil
    ) {
        self.path = path
        self.title = title
        self.titles = title.isEmpty ? [] : [title]
        self.artist = artist
        self.artists = artist.isEmpty ? [] : [artist]
        self.albums = []
        self.appleMusicId = appleMusicId
        self.appleMusicIds = appleMusicId.flatMap { $0.isEmpty ? nil : [$0] } ?? []
        self.durationMs = durationMs
    }

    private static func deduplicateCaseInsensitive(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        out.reserveCapacity(items.count)
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                out.append(trimmed)
            }
        }
        return out
    }

    public init(
        path: String,
        titles: [String],
        artists: [String],
        albums: [String] = [],
        appleMusicIds: [String] = [],
        durationMs: Int64? = nil
    ) {
        let cleanTitles = Self.deduplicateCaseInsensitive(titles)
        let cleanArtists = Self.deduplicateCaseInsensitive(artists)
        let cleanAlbums = Self.deduplicateCaseInsensitive(albums)
        var seenIds = Set<String>()
        let cleanIds = appleMusicIds.compactMap { raw -> String? in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, t.allSatisfy({ $0 >= "0" && $0 <= "9" }), seenIds.insert(t).inserted else { return nil }
            return t
        }
        self.path = path
        self.titles = cleanTitles
        self.title = cleanTitles.first ?? ""
        self.artists = cleanArtists
        self.artist = cleanArtists.joined(separator: ", ")
        self.albums = cleanAlbums
        self.appleMusicIds = cleanIds
        self.appleMusicId = cleanIds.first
        self.durationMs = durationMs
    }
}

public struct CommunityTtmlIndex: Sendable {
    public let byAppleMusicId: [String: [CommunityTtmlIndexEntry]]
    public let byNormalizedTitle: [String: [CommunityTtmlIndexEntry]]
    public let entryCount: Int

    public init(entries: [CommunityTtmlIndexEntry]) {
        var idMap: [String: [CommunityTtmlIndexEntry]] = [:]
        var titleMap: [String: [CommunityTtmlIndexEntry]] = [:]
        idMap.reserveCapacity(entries.count)
        titleMap.reserveCapacity(entries.count)
        for entry in entries {
            for aid in entry.appleMusicIds where !aid.isEmpty {
                idMap[aid, default: []].append(entry)
            }
            var indexedKeys = Set<String>()
            for rawTitle in entry.titles where !rawTitle.isEmpty {
                let norm = Self.normalizeLookupTitle(rawTitle)
                if !norm.isEmpty, indexedKeys.insert(norm).inserted {
                    titleMap[norm, default: []].append(entry)
                }
                let core = Self.normalizeLookupTitle(appleMusicCoreTitle(rawTitle))
                if !core.isEmpty, indexedKeys.insert(core).inserted {
                    titleMap[core, default: []].append(entry)
                }
            }
        }
        self.byAppleMusicId = idMap
        self.byNormalizedTitle = titleMap
        self.entryCount = entries.count
    }

    public static func normalizeLookupTitle(_ raw: String) -> String {
        appleMusicNormalize(raw)
    }

    /// O(1) lookup by `appleMusicIds` first, then O(1) normalized/core-title bucket disambiguation with
    /// GlowMusic's 37-tag edition guard, Traditional->Simplified folding, and optional duration tolerance (`<= 15s`).
    public func findMatch(
        for key: OnlineLyricKey,
        appleMusicIds: [String],
        alternateKeys: [OnlineLyricKey] = []
    ) -> CommunityTtmlIndexEntry? {
        for aid in appleMusicIds where !aid.isEmpty {
            if let bucket = byAppleMusicId[aid], let first = bucket.first {
                return first
            }
        }

        let variants: [OnlineLyricKey] = ([key] + alternateKeys).map { $0.withoutTrackNumber() ?? $0 }
        var candidates: [CommunityTtmlIndexEntry] = []
        var seenPaths = Set<String>()
        for q in variants {
            let keys = [
                Self.normalizeLookupTitle(q.title),
                Self.normalizeLookupTitle(appleMusicCoreTitle(q.title)),
                Self.normalizeLookupTitle(stripTitleBracketsAndSuffixes(q.title))
            ]
            for titleKey in keys where !titleKey.isEmpty {
                if let bucket = byNormalizedTitle[titleKey] {
                    for entry in bucket where seenPaths.insert(entry.path).inserted {
                        candidates.append(entry)
                    }
                }
            }
        }
        guard !candidates.isEmpty else { return nil }

        let expectedMs = key.durationSeconds.map { Int64($0 * 1000.0) }
        let durationFiltered = candidates.filter { entry in
            if let expectedMs, expectedMs > 0, let dur = entry.durationMs, dur > 0, abs(dur - expectedMs) > 15_000 {
                return false
            }
            return true
        }
        guard !durationFiltered.isEmpty else { return nil }

        var bestEntry: CommunityTtmlIndexEntry?
        var bestScore: Double = 0
        var artistlessMatches: [CommunityTtmlIndexEntry] = []

        for entry in durationFiltered {
            let entryTitles = entry.titles.isEmpty ? [entry.title] : entry.titles
            let entryArtists = entry.artists.isEmpty ? (entry.artist.isEmpty ? [] : [entry.artist]) : entry.artists
            for q in variants {
                let score = appleMusicScoreCatalogEntry(
                    queryTitle: q.title,
                    queryArtist: q.artist,
                    queryAlbum: q.album,
                    entryTitles: entryTitles,
                    entryArtists: entryArtists,
                    entryAlbums: entry.albums
                )
                if q.artist == nil && score >= 82.0 {
                    artistlessMatches.append(entry)
                }
                if score > bestScore && score >= 92.0 {
                    bestScore = score
                    bestEntry = entry
                }
            }
        }

        if let bestEntry {
            return bestEntry
        }

        // Artist-less local tracks: accept only when all matching entries unambiguously share the same artist entity.
        if key.artist == nil && !artistlessMatches.isEmpty {
            let firstArtist = artistlessMatches[0].artist
            if artistlessMatches.allSatisfy({ sameArtistEntity(firstArtist, $0.artist) }) {
                return artistlessMatches[0]
            }
        }
        return nil
    }
}

// MARK: - Pure Index Parsers (Unit-Testable, Live-Verified Against LunaBeat & Zennmn Schemas)

private func isSafeRelativeTtmlPath(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains("\\") else { return false }
    let segments = trimmed.split(separator: "/")
    return !segments.contains { $0 == "." || $0 == ".." }
}

private func extractNumericIdArray(_ value: Any?) -> [String] {
    var out: [String] = []
    if let arr = value as? [Any] {
        for item in arr {
            let s = jsonStringOrNumber(item).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty && s.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
                out.append(s)
            }
        }
    } else {
        let s = jsonStringOrNumber(value).trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty && s.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
            out.append(s)
        }
    }
    return out
}

private func extractStringList(_ value: Any?) -> [String] {
    if let arr = value as? [Any] {
        return arr.map(jsonString).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    let single = jsonString(value).trimmingCharacters(in: .whitespacesAndNewlines)
    return single.isEmpty ? [] : [single]
}

/// Parses live LunaBeat TTML Hub manifest (`{"schemaVersion":2,"index":"songs.json"}`) into a path relative
/// to `https://2755337087.github.io/ttml-hub/` (resolving bare filenames like `"songs.json"` under `"api/v1/"`).
public func parseLunaBeatManifestIndexPath(data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

    func normalizeManifestPath(_ candidate: String) -> String? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased().hasSuffix(".json") else { return nil }
        if trimmed.lowercased().hasPrefix("https://") {
            return CommunityTtmlHubLyrics.isTrustedTtmlURL(trimmed) ? trimmed : nil
        }
        guard isSafeRelativeTtmlPath(trimmed) else { return nil }
        let noLeading = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if noLeading.hasPrefix("api/v1/") {
            return noLeading
        }
        return "api/v1/\(noLeading)"
    }

    // Live LunaBeat v2 manifest uses `"index": "songs.json"` (relative to `api/v1/`).
    for key in ["index", "songsIndex", "songs_index", "songsUrl", "indexPath", "songs"] {
        let candidate = jsonString(root[key])
        if let resolved = normalizeManifestPath(candidate) {
            return resolved
        }
    }
    if let files = root["files"] as? [String: Any] {
        for key in ["index", "songs", "songsIndex"] {
            let candidate = jsonString(files[key])
            if let resolved = normalizeManifestPath(candidate) {
                return resolved
            }
        }
    }
    return "api/v1/songs.json"
}

/// Parses LunaBeat `api/v1/songs.json` (`{"songs":[{"title":...,"artists":[...],"albums":[...],"path":"lyrics/...","sourceIds":{"appleMusicId":[...]}}]}`).
public func parseLunaBeatSongsIndex(data: Data) -> CommunityTtmlIndex? {
    guard let raw = try? JSONSerialization.jsonObject(with: data) else { return nil }
    let rows: [[String: Any]]
    if let arr = raw as? [[String: Any]] {
        rows = arr
    } else if let dict = raw as? [String: Any] {
        rows = (dict["songs"] as? [[String: Any]])
            ?? (dict["entries"] as? [[String: Any]])
            ?? (dict["items"] as? [[String: Any]])
            ?? (dict["data"] as? [[String: Any]])
            ?? []
    } else {
        return nil
    }
    return parseCommunityTtmlRows(rows)
}

private func parseCommunityTtmlRows(_ rows: [[String: Any]]) -> CommunityTtmlIndex? {
    guard !rows.isEmpty else { return nil }
    var entries: [CommunityTtmlIndexEntry] = []
    entries.reserveCapacity(rows.count)
    for row in rows {
        if let enabled = row["enabled"] as? Bool, !enabled { continue }
        let path = [row["path"], row["ttmlPath"], row["file"], row["ttml"], row["url"]]
            .map(jsonString)
            .first(where: { !$0.isEmpty }) ?? ""
        guard !path.isEmpty else { continue }
        if path.lowercased().hasPrefix("https://") {
            guard CommunityTtmlHubLyrics.isTrustedTtmlURL(path) else { continue }
        } else {
            guard isSafeRelativeTtmlPath(path) else { continue }
        }

        var titles: [String] = []
        for k in ["title", "name", "musicName", "trackName"] {
            titles.append(contentsOf: extractStringList(row[k]))
        }
        titles.append(contentsOf: extractStringList(row["titles"]))

        var artists: [String] = []
        artists.append(contentsOf: extractStringList(row["artists"]))
        for k in ["artist", "artistName", "singer"] {
            artists.append(contentsOf: extractStringList(row[k]))
        }

        var albums: [String] = []
        albums.append(contentsOf: extractStringList(row["album"]))
        albums.append(contentsOf: extractStringList(row["albums"]))

        var appleIds: [String] = []
        if let sourceIds = row["sourceIds"] as? [String: Any] {
            for k in ["appleMusicId", "apple_music_id", "amId", "itunesId"] {
                appleIds.append(contentsOf: extractNumericIdArray(sourceIds[k]))
            }
        }
        for k in ["appleMusicId", "apple_music_id", "amId", "trackId", "itunesId", "alternateIds"] {
            appleIds.append(contentsOf: extractNumericIdArray(row[k]))
        }

        let durMs = jsonInt64(row["durationMs"], default: jsonInt64(row["duration"]))
        let normalizedDur: Int64? = durMs > 0 ? (durMs < 10_000 ? durMs * 1_000 : durMs) : nil
        entries.append(CommunityTtmlIndexEntry(
            path: path,
            titles: titles,
            artists: artists,
            albums: albums,
            appleMusicIds: appleIds,
            durationMs: normalizedDur
        ))
    }
    return entries.isEmpty ? nil : CommunityTtmlIndex(entries: entries)
}

/// Parses live Zennmn `am-lyrics` `index.json` (`{"version":1,"entries":[{"enabled":true,"appleMusicId":...,"alternateIds":[...],"titles":[...],"artists":[...],"path":"am-lyrics/..."}]}`).
public func parseZennmnIndex(data: Data) -> CommunityTtmlIndex? {
    guard let raw = try? JSONSerialization.jsonObject(with: data) else { return nil }
    var entries: [CommunityTtmlIndexEntry] = []

    if let dict = raw as? [String: Any],
       let rows = (dict["entries"] as? [[String: Any]])
        ?? (dict["songs"] as? [[String: Any]])
        ?? (dict["items"] as? [[String: Any]])
        ?? (dict["files"] as? [[String: Any]]) {
        return parseCommunityTtmlRows(rows)
    }
    if let rows = raw as? [[String: Any]] {
        return parseCommunityTtmlRows(rows)
    }
    if let dict = raw as? [String: Any] {
        // Legacy map style `{ "<appleMusicId>": "<path>" }` or `{ "<path>": { ... } }`
        for (k, v) in dict {
            if let path = v as? String, !path.isEmpty, isSafeRelativeTtmlPath(path) {
                let isNumericId = k.allSatisfy({ $0 >= "0" && $0 <= "9" }) && !k.isEmpty
                entries.append(inferEntryFromFilename(path: path, fallbackAppleId: isNumericId ? k : nil))
            } else if let obj = v as? [String: Any] {
                if let enabled = obj["enabled"] as? Bool, !enabled { continue }
                let path = [obj["path"], obj["file"]].map(jsonString).first(where: { !$0.isEmpty }) ?? k
                guard isSafeRelativeTtmlPath(path) else { continue }
                let titles = extractStringList(obj["title"]) + extractStringList(obj["name"]) + extractStringList(obj["titles"])
                let artists = extractStringList(obj["artist"]) + extractStringList(obj["artistName"]) + extractStringList(obj["artists"])
                var aids = extractNumericIdArray(obj["appleMusicId"]) + extractNumericIdArray(obj["alternateIds"])
                if aids.isEmpty && !k.isEmpty && k.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
                    aids.append(k)
                }
                entries.append(CommunityTtmlIndexEntry(path: path, titles: titles, artists: artists, appleMusicIds: aids))
            }
        }
        return entries.isEmpty ? nil : CommunityTtmlIndex(entries: entries)
    }
    if let paths = raw as? [String] {
        entries.reserveCapacity(paths.count)
        for p in paths where p.lowercased().hasSuffix(".ttml") && isSafeRelativeTtmlPath(p) {
            entries.append(inferEntryFromFilename(path: p, fallbackAppleId: nil))
        }
        return entries.isEmpty ? nil : CommunityTtmlIndex(entries: entries)
    }
    return nil
}

private func inferEntryFromFilename(path: String, fallbackAppleId: String?) -> CommunityTtmlIndexEntry {
    let baseName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    var appleId = fallbackAppleId
    if appleId == nil, baseName.allSatisfy({ $0 >= "0" && $0 <= "9" }), !baseName.isEmpty {
        appleId = baseName
    }
    if let (left, right) = splitDashArtistTitle(baseName) {
        return CommunityTtmlIndexEntry(path: path, title: right, artist: left, appleMusicId: appleId)
    }
    return CommunityTtmlIndexEntry(path: path, title: baseName, artist: "", appleMusicId: appleId)
}

/// Parses iTunes Search results into top matching Apple Music `trackId`s using GlowMusic's fuzzy + 37-tag scorer.
public func parseITunesAppleMusicIds(data: Data, key: OnlineLyricKey) -> [String] {
    let baseKey = key.withoutTrackNumber() ?? key
    let outcome = parseITunesCatalogSearchResponse(
        data: data,
        title: baseKey.title,
        artist: baseKey.artist,
        album: baseKey.album,
        expectedDurationMs: Int64((key.durationSeconds ?? 0) * 1000.0),
        storefront: "hk"
    )
    return Array(outcome.scoredIds.sorted { $0.value > $1.value }.prefix(6).map(\.key))
}

private final class DetachedContinuationSlot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var cancelled = false

    func install(_ continuation: CheckedContinuation<T?, Never>) -> Bool {
        lock.withLock {
            if cancelled { return false }
            self.continuation = continuation
            return true
        }
    }

    func cancel() {
        let cont: CheckedContinuation<T?, Never>? = lock.withLock {
            cancelled = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: nil)
    }

    func resumeOnce(with value: T?) {
        let cont: CheckedContinuation<T?, Never>? = lock.withLock {
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: value)
    }
}

private func awaitDetachedWithoutCancelling<T: Sendable>(_ task: Task<T?, Never>) async -> T? {
    if Task.isCancelled { return nil }
    let slot = DetachedContinuationSlot<T>()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            guard slot.install(continuation) else {
                continuation.resume(returning: nil)
                return
            }
            Task.detached(priority: .utility) {
                let value = await task.value
                slot.resumeOnce(with: value)
            }
        }
    } onCancel: {
        slot.cancel()
    }
}

// MARK: - CommunityTtmlHubLyrics Actor

public actor CommunityTtmlHubLyrics {
    public static let shared = CommunityTtmlHubLyrics()

    public static let lunaBeatBaseURL = "https://2755337087.github.io/ttml-hub/"
    public static let zennmnMirrors: [String] = [
        "https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main/",
        "https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main/",
        "https://raw.githubusercontent.com/Zennmn/am-lyrics/main/"
    ]
    /// Live-verified `amll-dev/amll-ttml-db@main/` mirrors hosting `ncm-lyrics/`, `qq-lyrics/`, and `am-lyrics/`.
    /// (Note: `Steve-xmh/amll-ttml-db` redirects to `amll-dev/amll-ttml-db`, so we race `fastly`+`cdn` on `amll-dev` directly!)
    public static let amllStaticMirrorBases: [String] = [
        "https://fastly.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/",
        "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/"
    ]
    public static let trustedTtmlHosts: Set<String> = [
        "2755337087.github.io",
        "fastly.jsdelivr.net",
        "cdn.jsdelivr.net",
        "raw.githubusercontent.com"
    ]

    public static func isTrustedTtmlURL(_ raw: String) -> Bool {
        guard isPublicHTTPSURL(raw),
              let host = URL(string: raw)?.host?.lowercased() else {
            return false
        }
        return trustedTtmlHosts.contains(host)
    }

    private static let indexMaxBytes = 8 * 1024 * 1024
    private static let indexTTLSeconds: TimeInterval = 7 * 24 * 3600
    private static let hubTimeout = NetworkTimeoutBudget(connectMillis: 1_200, readMillis: 2_800, totalMillis: 4_000)
    private static let indexTimeout = NetworkTimeoutBudget(connectMillis: 2_500, readMillis: 7_000, totalMillis: 12_000)

    private let client: ChinaWeakNetworkClient
    private let catalog: AppleMusicCatalogService
    private let cacheDir: URL

    private var lunaBeatIndex: CommunityTtmlIndex?
    private var zennmnIndex: CommunityTtmlIndex?
    private var lunaBeatLoadTask: Task<CommunityTtmlIndex?, Never>?
    private var zennmnLoadTask: Task<CommunityTtmlIndex?, Never>?

    public init(
        client: ChinaWeakNetworkClient = .shared,
        catalog: AppleMusicCatalogService = .shared,
        cacheDirectory: URL? = nil
    ) {
        self.client = client
        self.catalog = catalog
        let base = cacheDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDir = base.appendingPathComponent("PrismFlow/LyricHubs", isDirectory: true)
    }

    /// Silently prewarms LunaBeat & Zennmn 7-day disk/memory indexes off-main so the first track tap hits O(1) maps in < 1ms.
    public func prewarmIndexes() async {
        guard OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else { return }
        async let lb = loadLunaBeatIndex()
        async let zm = loadZennmnIndex()
        _ = await (lb, zm)
    }

    // MARK: - Shared Apple Music ID Resolution (Delegates to Single-Flight AppleMusicCatalogService)

    public func resolveAppleMusicIds(for key: OnlineLyricKey) async -> [String] {
        guard OnlineMaterialsPolicy.isEnabled() else { return [] }
        return await catalog.resolveIdentity(for: key)?.appleMusicIds ?? []
    }

    // MARK: - AMLL Static jsDelivr DB (`ncm-lyrics` + `qq-lyrics` 0ms Fast Path + `am-lyrics`)

    public func lookupAmllStatic(
        for key: OnlineLyricKey,
        ids: AmllIds = AmllIds(),
        preResolvedIdentity: AppleMusicCatalogIdentity? = nil
    ) async -> OnlineLyricResult {
        guard OnlineMaterialsPolicy.isEnabled() else { return .unavailable(.accessDenied) }
        if Task.isCancelled { return .unavailable(.timeout) }

        let credit = OnlineLyricCredit(
            sourceUrl: "https://github.com/amll-dev/amll-ttml-db",
            contributor: "AMLL",
            contributorUrl: "https://github.com/amll-dev/amll-ttml-db",
            sourceName: "AMLL 静态库"
        )

        // 1. 0ms China & Direct-ID fast path: ncm-lyrics/{ncmId}.ttml, qq-lyrics/{qqMid}.ttml, and already-known Apple IDs!
        var immediatePaths: [String] = []
        if let ncm = ids.ncm, ncm.range(of: #"^[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil {
            immediatePaths.append("ncm-lyrics/\(ncm).ttml")
        }
        if let qqMid = ids.qqMid, qqMid.range(of: #"^[A-Za-z0-9]{8,32}$"#, options: .regularExpression) != nil {
            immediatePaths.append("qq-lyrics/\(qqMid).ttml")
        }
        for aid in ids.appleMusicIds.prefix(3) where aid.range(of: #"^[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil {
            immediatePaths.append("am-lyrics/\(aid).ttml")
        }
        if !immediatePaths.isEmpty {
            if let directHit = await fetchFirstAmllStaticPath(immediatePaths, credit: credit) {
                return directHit
            }
        }
        if Task.isCancelled { return .unavailable(.timeout) }

        // 2. Fallback to iTunes Apple Music IDs (reusing shared single-flight identity if provided).
        let identity: AppleMusicCatalogIdentity?
        if let preResolvedIdentity {
            identity = preResolvedIdentity
        } else {
            identity = await catalog.resolveIdentity(for: key)
        }
        let knownSet = Set(ids.appleMusicIds)
        let extraAppleIds = (identity?.appleMusicIds ?? [])
            .filter { !knownSet.contains($0) && $0.range(of: #"^[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil }
        guard !extraAppleIds.isEmpty else { return .unavailable(.notFound) }

        let amPaths = extraAppleIds.prefix(3).map { "am-lyrics/\($0).ttml" }
        if let amHit = await fetchFirstAmllStaticPath(amPaths, credit: credit) {
            return amHit
        }
        return .unavailable(.notFound)
    }

    private func fetchFirstAmllStaticPath(_ relativePaths: [String], credit: OnlineLyricCredit) async -> OnlineLyricResult? {
        guard !relativePaths.isEmpty else { return nil }
        return await withTaskGroup(of: OnlineLyricResult?.self) { group in
            for relPath in relativePaths {
                group.addTask { [self] in
                    let urls = Self.amllStaticMirrorBases.compactMap { URL(string: $0 + relPath) }
                    return await self.fetchTtmlFromMirrors(urls: urls, credit: credit)
                }
            }
            for await outcome in group {
                if let outcome, case .found = outcome {
                    group.cancelAll()
                    return outcome
                }
            }
            return nil
        }
    }

    // MARK: - LunaBeat TTML Hub + Zennmn am-lyrics (Gated by unisonLyricsEnabled)

    public func lookupCommunityTtmlHubs(
        for key: OnlineLyricKey,
        directAppleMusicIds: [String] = [],
        preResolvedIdentity: AppleMusicCatalogIdentity? = nil
    ) async -> OnlineLyricResult {
        guard OnlineMaterialsPolicy.isEnabled() else { return .unavailable(.accessDenied) }
        if Task.isCancelled { return .unavailable(.timeout) }

        // Start iTunes Apple Music ID resolution in parallel ONLY if caller didn't supply preResolvedIdentity or direct IDs,
        // so 0ms prewarmed RAM lookups by title+artist or direct Apple ID NEVER stall behind itunes.apple.com!
        let identityTask: Task<AppleMusicCatalogIdentity?, Never>? = (preResolvedIdentity == nil && directAppleMusicIds.isEmpty)
            ? Task { [catalog] in await catalog.resolveIdentity(for: key) }
            : nil
        defer { identityTask?.cancel() }

        let initialIds = preResolvedIdentity?.appleMusicIds ?? directAppleMusicIds
        let initialAltKeys: [OnlineLyricKey] = preResolvedIdentity?.localizedLyricKey(comparedTo: key).map { [$0] } ?? []
        let immediate = await queryHubsConcurrently(key: key, appleMusicIds: initialIds, alternateKeys: initialAltKeys)
        if case let .found(lines, _, _) = immediate, lines.hasWordTiming {
            return immediate
        }
        if Task.isCancelled { return .unavailable(.timeout) }

        // Pass 2: if immediate lookup missed (or lacked word timing) and iTunes returned new Apple Music IDs or
        // a Simplified Chinese localized key, re-check the already-loaded O(1) indexes!
        if let identity = await identityTask?.value {
            let knownSet = Set(initialIds)
            let extraIds = identity.appleMusicIds.filter { !knownSet.contains($0) }
            let extraAlts = identity.localizedLyricKey(comparedTo: key).map { [$0] } ?? []
            if !extraIds.isEmpty || !extraAlts.isEmpty {
                let enriched = await queryHubsConcurrently(key: key, appleMusicIds: extraIds, alternateKeys: extraAlts)
                if case .found = enriched {
                    return enriched
                }
            }
        }
        return immediate
    }

    private func queryHubsConcurrently(
        key: OnlineLyricKey,
        appleMusicIds: [String],
        alternateKeys: [OnlineLyricKey]
    ) async -> OnlineLyricResult {
        await withTaskGroup(of: OnlineLyricResult.self) { group in
            group.addTask { [self] in
                await self.lookupLunaBeat(key: key, appleMusicIds: appleMusicIds, alternateKeys: alternateKeys)
            }
            group.addTask { [self] in
                await self.lookupZennmn(key: key, appleMusicIds: appleMusicIds, alternateKeys: alternateKeys)
            }
            var fallback: OnlineLyricResult = .unavailable(.notFound)
            for await outcome in group {
                if case let .found(lines, _, _) = outcome, lines.hasWordTiming {
                    group.cancelAll()
                    return outcome
                }
                if case .found = outcome {
                    fallback = outcome
                }
            }
            return fallback
        }
    }

    private func lookupLunaBeat(
        key: OnlineLyricKey,
        appleMusicIds: [String],
        alternateKeys: [OnlineLyricKey]
    ) async -> OnlineLyricResult {
        guard let index = await loadLunaBeatIndex(),
              let entry = index.findMatch(for: key, appleMusicIds: appleMusicIds, alternateKeys: alternateKeys) else {
            return .unavailable(.notFound)
        }
        let targetURLString: String
        if entry.path.lowercased().hasPrefix("https://") {
            guard Self.isTrustedTtmlURL(entry.path) else { return .unavailable(.invalidResponse) }
            targetURLString = entry.path
        } else {
            let trimmed = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard isSafeRelativeTtmlPath(trimmed) else { return .unavailable(.invalidResponse) }
            targetURLString = Self.lunaBeatBaseURL + Self.encodePathSegments(trimmed)
        }
        guard let url = URL(string: targetURLString),
              let host = url.host?.lowercased(),
              !(await client.circuitBreaker.isDegraded(host: host)) else {
            return .unavailable(.timeout)
        }
        return await fetchTtmlFile(
            url: url,
            credit: OnlineLyricCredit(
                sourceUrl: "https://2755337087.github.io/ttml-hub/",
                contributor: "LunaBeat",
                contributorUrl: "https://2755337087.github.io/ttml-hub/",
                sourceName: "LunaBeat TTML"
            )
        )
    }

    private func lookupZennmn(
        key: OnlineLyricKey,
        appleMusicIds: [String],
        alternateKeys: [OnlineLyricKey]
    ) async -> OnlineLyricResult {
        guard let index = await loadZennmnIndex(),
              let entry = index.findMatch(for: key, appleMusicIds: appleMusicIds, alternateKeys: alternateKeys) else {
            return .unavailable(.notFound)
        }
        let trimmedPath = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard isSafeRelativeTtmlPath(trimmedPath) else { return .unavailable(.invalidResponse) }
        let encodedRel = Self.encodePathSegments(trimmedPath)
        let credit = OnlineLyricCredit(
            sourceUrl: "https://github.com/Zennmn/am-lyrics",
            contributor: "Zennmn",
            contributorUrl: "https://github.com/Zennmn/am-lyrics",
            sourceName: "Zennmn TTML"
        )
        let urls = Self.zennmnMirrors.compactMap { URL(string: $0 + encodedRel) }
        return await fetchTtmlFromMirrors(urls: urls, credit: credit) ?? .unavailable(.notFound)
    }

    /// Concurrently races healthy CDN mirrors for the exact same TTML file:
    /// - First HTTP 200 valid TTML cancels all sibling mirrors immediately.
    /// - HTTP 404 is treated as authoritative "not in repo" and cancels sibling CDN mirrors for the same file without tripping circuit breaker!
    private func fetchTtmlFromMirrors(urls: [URL], credit: OnlineLyricCredit) async -> OnlineLyricResult? {
        var healthy: [URL] = []
        for url in urls {
            if let host = url.host?.lowercased(), !(await client.circuitBreaker.isDegraded(host: host)) {
                healthy.append(url)
            }
        }
        guard !healthy.isEmpty else { return nil }
        if healthy.count == 1 {
            let res = await fetchTtmlFile(url: healthy[0], credit: credit)
            if case .found = res { return res }
            return nil
        }
        return await withTaskGroup(of: OnlineLyricResult.self) { group in
            for url in healthy {
                group.addTask { [self] in
                    await self.fetchTtmlFile(url: url, credit: credit)
                }
            }
            for await res in group {
                if case .found = res {
                    group.cancelAll()
                    return res
                }
                // Authoritative 404 from one jsDelivr/GitHub mirror of the exact same path -> stop redundant sibling mirrors!
                if case .unavailable(.notFound) = res {
                    group.cancelAll()
                    return nil
                }
            }
            return nil
        }
    }

    private func fetchTtmlFile(url: URL, credit: OnlineLyricCredit) async -> OnlineLyricResult {
        do {
            let resp = try await client.get(
                url: url,
                headers: ["Accept": "application/xml, text/xml, text/plain;q=0.8"],
                timeout: Self.hubTimeout,
                maxBytes: 384 * 1024,
                maxRetries: 0
            )
            // HTTP 404 is normal "not in static DB" — NEVER trip host circuit breaker!
            if resp.status == 404 { return .unavailable(.notFound) }
            guard resp.status == 200,
                  let xml = String(data: resp.data, encoding: .utf8),
                  let parsed = parseAmllTtml(xml),
                  !parsed.lines.isEmpty else {
                return .unavailable(.invalidResponse)
            }
            return .found(lines: parsed.lines, plainLines: [], credit: credit)
        } catch is CancellationError {
            return .unavailable(.timeout)
        } catch WeakNetworkError.timeout {
            return .unavailable(.timeout)
        } catch {
            return .unavailable(.network)
        }
    }

    // MARK: - Decoupled 7-Day Disk-Cached Index Loaders (Survive Track Skips & Fast NetEase Wins!)

    private func finishLunaBeatLoad(_ loaded: CommunityTtmlIndex?) {
        if let loaded { lunaBeatIndex = loaded }
        lunaBeatLoadTask = nil
    }

    private func finishZennmnLoad(_ loaded: CommunityTtmlIndex?) {
        if let loaded { zennmnIndex = loaded }
        zennmnLoadTask = nil
    }

    private func loadLunaBeatIndex() async -> CommunityTtmlIndex? {
        if let lunaBeatIndex { return lunaBeatIndex }
        let task: Task<CommunityTtmlIndex?, Never>
        if let existing = lunaBeatLoadTask {
            task = existing
        } else {
            let clientRef = client
            let dir = cacheDir
            let created = Task.detached(priority: .utility) { [weak self] () -> CommunityTtmlIndex? in
                let result = await Self.fetchOrReadLunaBeatIndex(client: clientRef, cacheDir: dir)
                await self?.finishLunaBeatLoad(result)
                return result
            }
            lunaBeatLoadTask = created
            task = created
        }
        return await awaitDetachedWithoutCancelling(task)
    }

    private func loadZennmnIndex() async -> CommunityTtmlIndex? {
        if let zennmnIndex { return zennmnIndex }
        let task: Task<CommunityTtmlIndex?, Never>
        if let existing = zennmnLoadTask {
            task = existing
        } else {
            let clientRef = client
            let dir = cacheDir
            let created = Task.detached(priority: .utility) { [weak self] () -> CommunityTtmlIndex? in
                let result = await Self.fetchOrReadZennmnIndex(client: clientRef, cacheDir: dir)
                await self?.finishZennmnLoad(result)
                return result
            }
            zennmnLoadTask = created
            task = created
        }
        return await awaitDetachedWithoutCancelling(task)
    }

    private static func fetchOrReadLunaBeatIndex(client: ChinaWeakNetworkClient, cacheDir: URL) async -> CommunityTtmlIndex? {
        if let diskData = readDiskCacheSync(cacheDir: cacheDir, fileName: "lunabeat-songs.json", allowExpired: false),
           let parsed = parseLunaBeatSongsIndex(data: diskData) {
            return parsed
        }
        if await client.circuitBreaker.isDegraded(host: "2755337087.github.io") {
            if let stale = readDiskCacheSync(cacheDir: cacheDir, fileName: "lunabeat-songs.json", allowExpired: true) {
                return parseLunaBeatSongsIndex(data: stale)
            }
            return nil
        }
        guard let manifestURL = URL(string: lunaBeatBaseURL + "api/v1/manifest.json") else { return nil }
        let relativePath: String
        if let mResp = try? await client.get(
            url: manifestURL,
            headers: ["Accept": "application/json"],
            timeout: hubTimeout,
            maxBytes: 256 * 1024,
            maxRetries: 0
        ), mResp.status == 200, let p = parseLunaBeatManifestIndexPath(data: mResp.data) {
            relativePath = p
        } else {
            // If manifest timed out, 2755337087.github.io is now degraded -> skip songs.json and fall back to stale disk cache!
            if await client.circuitBreaker.isDegraded(host: "2755337087.github.io") {
                if let stale = readDiskCacheSync(cacheDir: cacheDir, fileName: "lunabeat-songs.json", allowExpired: true) {
                    return parseLunaBeatSongsIndex(data: stale)
                }
                return nil
            }
            relativePath = "api/v1/songs.json"
        }
        let indexURLString = relativePath.lowercased().hasPrefix("https://")
            ? relativePath
            : lunaBeatBaseURL + encodePathSegments(relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        if isTrustedTtmlURL(indexURLString),
           isSafeRelativeTtmlPath(relativePath) || relativePath.lowercased().hasPrefix("https://"),
           let indexURL = URL(string: indexURLString),
           let resp = try? await client.get(
                url: indexURL,
                headers: ["Accept": "application/json"],
                timeout: indexTimeout,
                maxBytes: indexMaxBytes,
                maxRetries: 0
           ),
           resp.status == 200,
           let parsed = parseLunaBeatSongsIndex(data: resp.data) {
            writeDiskCacheSync(cacheDir: cacheDir, data: resp.data, fileName: "lunabeat-songs.json")
            return parsed
        }
        if let stale = readDiskCacheSync(cacheDir: cacheDir, fileName: "lunabeat-songs.json", allowExpired: true) {
            return parseLunaBeatSongsIndex(data: stale)
        }
        return nil
    }

    private static func fetchOrReadZennmnIndex(client: ChinaWeakNetworkClient, cacheDir: URL) async -> CommunityTtmlIndex? {
        if let diskData = readDiskCacheSync(cacheDir: cacheDir, fileName: "zennmn-index.json", allowExpired: false),
           let parsed = parseZennmnIndex(data: diskData) {
            return parsed
        }
        var healthyMirrors: [URL] = []
        for mirror in zennmnMirrors {
            if let url = URL(string: mirror + "index.json"),
               let host = url.host?.lowercased(),
               !(await client.circuitBreaker.isDegraded(host: host)) {
                healthyMirrors.append(url)
            }
        }
        if !healthyMirrors.isEmpty {
            let winner: (Data, CommunityTtmlIndex)? = await withTaskGroup(of: (Data, CommunityTtmlIndex)?.self) { group in
                for url in healthyMirrors {
                    group.addTask {
                        guard let resp = try? await client.get(
                            url: url,
                            headers: ["Accept": "application/json"],
                            timeout: indexTimeout,
                            maxBytes: indexMaxBytes,
                            maxRetries: 0
                        ),
                        resp.status == 200,
                        let parsed = parseZennmnIndex(data: resp.data) else {
                            return nil
                        }
                        return (resp.data, parsed)
                    }
                }
                for await hit in group {
                    if let hit {
                        group.cancelAll()
                        return hit
                    }
                }
                return nil
            }
            if let (data, parsed) = winner {
                writeDiskCacheSync(cacheDir: cacheDir, data: data, fileName: "zennmn-index.json")
                return parsed
            }
        }
        if let stale = readDiskCacheSync(cacheDir: cacheDir, fileName: "zennmn-index.json", allowExpired: true) {
            return parseZennmnIndex(data: stale)
        }
        return nil
    }

    private static func readDiskCacheSync(cacheDir: URL, fileName: String, allowExpired: Bool) -> Data? {
        let url = cacheDir.appendingPathComponent(fileName)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modDate = attrs[.modificationDate] as? Date,
              (allowExpired || Date().timeIntervalSince(modDate) <= indexTTLSeconds),
              let size = attrs[.size] as? NSNumber,
              size.intValue > 0 && size.intValue <= indexMaxBytes,
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return data
    }

    private static func writeDiskCacheSync(cacheDir: URL, data: Data, fileName: String) {
        guard data.count <= indexMaxBytes else { return }
        let url = cacheDir.appendingPathComponent(fileName)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private static func encodePathSegments(_ path: String) -> String {
        path.split(separator: "/").map { seg in
            urlEncodeQueryComponent(String(seg))
        }.joined(separator: "/")
    }
}
