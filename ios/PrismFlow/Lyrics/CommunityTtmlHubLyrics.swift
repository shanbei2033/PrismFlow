import Foundation

// MARK: - Tier-1 Public Community TTML Word-Synced Hubs (LunaBeat TTML Hub + Zennmn am-lyrics + AMLL Static jsDelivr)

public struct CommunityTtmlIndexEntry: Codable, Equatable, Sendable {
    public let path: String
    public let title: String
    public let artist: String
    public let appleMusicId: String?
    public let durationMs: Int64?

    public init(path: String, title: String, artist: String, appleMusicId: String? = nil, durationMs: Int64? = nil) {
        self.path = path
        self.title = title
        self.artist = artist
        self.appleMusicId = appleMusicId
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
        idMap.reserveCapacity(entries.count / 2)
        titleMap.reserveCapacity(entries.count / 2)
        for entry in entries {
            if let aid = entry.appleMusicId, !aid.isEmpty {
                idMap[aid, default: []].append(entry)
            }
            let titleKey = Self.normalizeLookupTitle(entry.title)
            if !titleKey.isEmpty {
                titleMap[titleKey, default: []].append(entry)
            }
        }
        self.byAppleMusicId = idMap
        self.byNormalizedTitle = titleMap
        self.entryCount = entries.count
    }

    public static func normalizeLookupTitle(_ raw: String) -> String {
        normalizeTrackTag(stripTitleBracketsAndSuffixes(raw))
    }

    /// O(1) lookup by `appleMusicIds` first, then normalized `(title, artist)` + optional duration tolerance (`<= 15s`).
    public func findMatch(for key: OnlineLyricKey, appleMusicIds: [String]) -> CommunityTtmlIndexEntry? {
        for aid in appleMusicIds {
            if let bucket = byAppleMusicId[aid], let first = bucket.first {
                return first
            }
        }
        let baseKey = key.withoutTrackNumber() ?? key
        let titleKey = Self.normalizeLookupTitle(baseKey.title)
        guard !titleKey.isEmpty, let bucket = byNormalizedTitle[titleKey], !bucket.isEmpty else {
            return nil
        }
        let expectedMs = key.durationSeconds.map { Int64($0 * 1000.0) }
        let matched = bucket.filter { entry in
            if let artist = baseKey.artist, !entry.artist.isEmpty, !sameArtistEntity(artist, entry.artist) {
                return false
            }
            if let expectedMs, expectedMs > 0, let dur = entry.durationMs, dur > 0, abs(dur - expectedMs) > 15_000 {
                return false
            }
            return true
        }
        if matched.count == 1 { return matched[0] }
        if baseKey.artist == nil && matched.count > 1 {
            // Avoid picking wrong artist when local artist is blank unless all entries share the same artist.
            let firstArtist = matched[0].artist
            if matched.allSatisfy({ sameArtistEntity(firstArtist, $0.artist) }) {
                return matched[0]
            }
            return nil
        }
        return matched.first
    }
}

// MARK: - Pure Index Parsers (Unit-Testable)

/// Parses LunaBeat TTML Hub manifest (`{"songsIndex": "..."}` / `{"files": {"songs": "..."}}`) into a relative index path.
public func parseLunaBeatManifestIndexPath(data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    for key in ["songsIndex", "songs_index", "indexPath", "songs"] {
        let candidate = jsonString(root[key])
        if !candidate.isEmpty && candidate.hasSuffix(".json") {
            return candidate
        }
    }
    if let files = root["files"] as? [String: Any] {
        for key in ["songs", "index", "songsIndex"] {
            let candidate = jsonString(files[key])
            if !candidate.isEmpty && candidate.hasSuffix(".json") {
                return candidate
            }
        }
    }
    return "api/v1/lunabeat-songs.json"
}

/// Parses LunaBeat `lunabeat-songs.json` (array or `{"songs":[...]}` / `{"items":[...]}`) into an O(1) lookup index.
public func parseLunaBeatSongsIndex(data: Data) -> CommunityTtmlIndex? {
    guard let raw = try? JSONSerialization.jsonObject(with: data) else { return nil }
    let rows: [[String: Any]]
    if let arr = raw as? [[String: Any]] {
        rows = arr
    } else if let dict = raw as? [String: Any] {
        rows = (dict["songs"] as? [[String: Any]])
            ?? (dict["items"] as? [[String: Any]])
            ?? (dict["data"] as? [[String: Any]])
            ?? []
    } else {
        return nil
    }
    guard !rows.isEmpty else { return nil }
    var entries: [CommunityTtmlIndexEntry] = []
    entries.reserveCapacity(rows.count)
    for row in rows {
        let path = [row["path"], row["ttmlPath"], row["file"], row["ttml"], row["url"]]
            .map(jsonString)
            .first(where: { !$0.isEmpty }) ?? ""
        guard !path.isEmpty else { continue }
        let title = [row["title"], row["name"], row["musicName"], row["trackName"]]
            .map(jsonString)
            .first(where: { !$0.isEmpty }) ?? ""
        let artist: String = {
            if let arr = row["artists"] as? [Any] {
                let joined = arr.map(jsonString).filter { !$0.isEmpty }.joined(separator: ", ")
                if !joined.isEmpty { return joined }
            }
            return [row["artist"], row["artistName"], row["singer"]]
                .map(jsonString)
                .first(where: { !$0.isEmpty }) ?? ""
        }()
        let appleId: String? = {
            for k in ["appleMusicId", "apple_music_id", "amId", "trackId", "itunesId"] {
                let v = jsonStringOrNumber(row[k])
                if !v.isEmpty && v.allSatisfy({ $0 >= "0" && $0 <= "9" }) { return v }
            }
            return nil
        }()
        let durMs = jsonInt64(row["durationMs"], default: jsonInt64(row["duration"]))
        let normalizedDur: Int64? = durMs > 0 ? (durMs < 10_000 ? durMs * 1_000 : durMs) : nil
        entries.append(CommunityTtmlIndexEntry(
            path: path,
            title: title,
            artist: artist,
            appleMusicId: appleId,
            durationMs: normalizedDur
        ))
    }
    return entries.isEmpty ? nil : CommunityTtmlIndex(entries: entries)
}

/// Parses Zennmn `am-lyrics` `index.json` (array of song objects or string paths like `Artist - Title [123456].ttml`).
public func parseZennmnIndex(data: Data) -> CommunityTtmlIndex? {
    guard let raw = try? JSONSerialization.jsonObject(with: data) else { return nil }
    var entries: [CommunityTtmlIndexEntry] = []

    if let dict = raw as? [String: Any],
       let songs = (dict["songs"] as? [[String: Any]]) ?? (dict["items"] as? [[String: Any]]) ?? (dict["files"] as? [[String: Any]]) {
        return parseLunaBeatSongsIndex(data: (try? JSONSerialization.data(withJSONObject: songs)) ?? data)
    }
    if raw is [[String: Any]] {
        return parseLunaBeatSongsIndex(data: data)
    }
    if let dict = raw as? [String: Any] {
        // Map style `{ "<appleMusicId>": "<path>" }` or `{ "<path>": { ... } }`
        for (k, v) in dict {
            if let path = v as? String, !path.isEmpty {
                let isNumericId = k.allSatisfy({ $0 >= "0" && $0 <= "9" }) && !k.isEmpty
                let parsed = inferEntryFromFilename(path: path, fallbackAppleId: isNumericId ? k : nil)
                entries.append(parsed)
            } else if let obj = v as? [String: Any] {
                let path = [obj["path"], obj["file"]].map(jsonString).first(where: { !$0.isEmpty }) ?? k
                let title = [obj["title"], obj["name"]].map(jsonString).first(where: { !$0.isEmpty }) ?? ""
                let artist = [obj["artist"], obj["artistName"]].map(jsonString).first(where: { !$0.isEmpty }) ?? ""
                let aid = jsonStringOrNumber(obj["appleMusicId"]).isEmpty
                    ? (k.allSatisfy({ $0 >= "0" && $0 <= "9" }) ? k : nil)
                    : jsonStringOrNumber(obj["appleMusicId"])
                entries.append(CommunityTtmlIndexEntry(path: path, title: title, artist: artist, appleMusicId: aid))
            }
        }
        return entries.isEmpty ? nil : CommunityTtmlIndex(entries: entries)
    }
    if let paths = raw as? [String] {
        entries.reserveCapacity(paths.count)
        for p in paths where p.lowercased().hasSuffix(".ttml") {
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

/// Parses iTunes Search results (`hk`/`tw`/`us`) into top matching Apple Music `trackId`s (never `country=cn`!).
public func parseITunesAppleMusicIds(data: Data, key: OnlineLyricKey) -> [String] {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rows = root["results"] as? [[String: Any]] else {
        return []
    }
    let baseKey = key.withoutTrackNumber() ?? key
    let targetTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(baseKey.title))
    guard !targetTitle.isEmpty else { return [] }
    let expectedMs = key.durationSeconds.map { Int64($0 * 1000.0) }

    var scored: [(id: String, score: Int)] = []
    var seen = Set<String>()
    for row in rows.prefix(12) {
        let id = jsonStringOrNumber(row["trackId"])
        guard !id.isEmpty, id.allSatisfy({ $0 >= "0" && $0 <= "9" }), seen.insert(id).inserted else { continue }
        let title = jsonString(row["trackName"])
        let artist = jsonString(row["artistName"])
        let durMs = jsonInt64(row["trackTimeMillis"])
        let candTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(title))
        guard candTitle == targetTitle else { continue }
        var score = 20
        if let artistHint = baseKey.artist {
            guard sameArtistEntity(artistHint, artist) else { continue }
            score += 20
        }
        if let expectedMs, expectedMs > 0, durMs > 0 {
            let diff = abs(durMs - expectedMs)
            if diff > 15_000 { continue }
            if diff <= 3_500 { score += 15 }
        }
        scored.append((id, score))
    }
    return scored.sorted { $0.score > $1.score }.prefix(2).map(\.id)
}

// MARK: - CommunityTtmlHubLyrics Actor

public actor CommunityTtmlHubLyrics {
    public static let shared = CommunityTtmlHubLyrics()

    public static let lunaBeatBaseURL = "https://2755337087.github.io/ttml-hub/"
    public static let zennmnMirrors: [String] = [
        "https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main/",
        "https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main/",
        "https://raw.githubusercontent.com/Zennmn/am-lyrics/main/"
    ]
    public static let amllStaticRepoMirrors: [[String]] = [
        [
            "https://fastly.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/am-lyrics/",
            "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/am-lyrics/"
        ],
        [
            "https://fastly.jsdelivr.net/gh/Steve-xmh/amll-ttml-db@main/am-lyrics/"
        ]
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
    private static let hubTimeout = NetworkTimeoutBudget(connectMillis: 1_400, readMillis: 2_600, totalMillis: 4_000)

    private let client: ChinaWeakNetworkClient
    private let cacheDir: URL
    private let indexCoalescer = InFlightRequestCoalescer<String, CommunityTtmlIndex>()
    private let itunesCoalescer = InFlightRequestCoalescer<OnlineLyricKey, [String]>()

    private var lunaBeatIndex: CommunityTtmlIndex?
    private var zennmnIndex: CommunityTtmlIndex?
    private var itunesIdCache: [OnlineLyricKey: [String]] = [:]
    private var itunesIdOrder: [OnlineLyricKey] = []

    public init(
        client: ChinaWeakNetworkClient = .shared,
        cacheDirectory: URL? = nil
    ) {
        self.client = client
        let base = cacheDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDir = base.appendingPathComponent("PrismFlow/LyricHubs", isDirectory: true)
    }

    // MARK: - Shared iTunes Apple Music ID Lookup (HK -> TW -> US, NEVER country=CN)

    public func resolveAppleMusicIds(for key: OnlineLyricKey) async -> [String] {
        guard OnlineMaterialsPolicy.isEnabled() else { return [] }
        if let cached = itunesIdCache[key] { return cached }

        let ids = await itunesCoalescer.run(key: key) { [self] in
            await self.fetchAppleMusicIdsUncached(for: key)
        } ?? []

        if !ids.isEmpty {
            itunesIdCache[key] = ids
            itunesIdOrder.removeAll { $0 == key }
            itunesIdOrder.append(key)
            while itunesIdOrder.count > 128 {
                let oldest = itunesIdOrder.removeFirst()
                itunesIdCache.removeValue(forKey: oldest)
            }
        }
        return ids
    }

    private func fetchAppleMusicIdsUncached(for key: OnlineLyricKey) async -> [String] {
        let baseKey = key.withoutTrackNumber() ?? key
        let cleanTitle = stripTitleBracketsAndSuffixes(baseKey.title)
        let term = [cleanTitle.isEmpty ? baseKey.title : cleanTitle, primaryArtistHint(baseKey.artist)]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }

        let isCjk = containsCjk(term)
        let countries = isCjk ? ["HK", "TW", "US"] : ["US", "HK"]
        for country in countries.prefix(2) {
            if Task.isCancelled { return [] }
            guard let url = URL(string: "https://itunes.apple.com/search?term=\(urlEncodeQueryComponent(term))&country=\(country)&media=music&entity=song&limit=10") else {
                continue
            }
            do {
                let resp = try await client.get(
                    url: url,
                    headers: ["Accept": "application/json"],
                    timeout: Self.hubTimeout,
                    maxBytes: 512 * 1024,
                    maxRetries: 0
                )
                guard resp.status == 200 else { continue }
                let ids = parseITunesAppleMusicIds(data: resp.data, key: key)
                if !ids.isEmpty { return ids }
            } catch {
                continue
            }
        }
        return []
    }

    // MARK: - AMLL Static jsDelivr Fallback (Gated by amllLyricsEnabled)

    public func lookupAmllStatic(for key: OnlineLyricKey) async -> OnlineLyricResult {
        guard OnlineMaterialsPolicy.isEnabled() else { return .unavailable(.accessDenied) }
        if Task.isCancelled { return .unavailable(.timeout) }
        let ids = await resolveAppleMusicIds(for: key)
        guard !ids.isEmpty else { return .unavailable(.notFound) }

        for aid in ids.prefix(2) {
            for repoMirrors in Self.amllStaticRepoMirrors {
                for mirrorBase in repoMirrors {
                    if Task.isCancelled { return .unavailable(.timeout) }
                    guard let url = URL(string: "\(mirrorBase)\(aid).ttml"),
                          let host = url.host?.lowercased() else { continue }
                    if await client.circuitBreaker.isDegraded(host: host) { continue }
                    do {
                        let resp = try await client.get(
                            url: url,
                            headers: ["Accept": "application/xml, text/xml, text/plain;q=0.8"],
                            timeout: Self.hubTimeout,
                            maxBytes: 384 * 1024,
                            maxRetries: 0
                        )
                        // HTTP 404 is normal "not in static DB" — NEVER trip host circuit breaker,
                        // and skip sibling CDN mirrors for the exact same repo+ID!
                        if resp.status == 404 { break }
                        guard resp.status == 200,
                              let xml = String(data: resp.data, encoding: .utf8),
                              let parsed = parseAmllTtml(xml),
                              !parsed.lines.isEmpty else { continue }
                        let credit = OnlineLyricCredit(
                            sourceUrl: "https://github.com/amll-dev/amll-ttml-db",
                            contributor: "AMLL",
                            contributorUrl: "https://github.com/amll-dev/amll-ttml-db",
                            sourceName: "AMLL 静态库"
                        )
                        return .found(lines: parsed.lines, plainLines: [], credit: credit)
                    } catch is CancellationError {
                        return .unavailable(.timeout)
                    } catch {
                        // Only transport/timeout errors trip 180s host cooldown; try next CDN mirror for this repo.
                        continue
                    }
                }
            }
        }
        return .unavailable(.notFound)
    }

    // MARK: - LunaBeat TTML Hub + Zennmn am-lyrics (Gated by unisonLyricsEnabled)

    public func lookupCommunityTtmlHubs(for key: OnlineLyricKey) async -> OnlineLyricResult {
        guard OnlineMaterialsPolicy.isEnabled() else { return .unavailable(.accessDenied) }
        if Task.isCancelled { return .unavailable(.timeout) }

        let appleIds = await resolveAppleMusicIds(for: key)
        if Task.isCancelled { return .unavailable(.timeout) }

        return await withTaskGroup(of: OnlineLyricResult.self) { group in
            group.addTask { [self] in
                await self.lookupLunaBeat(key: key, appleMusicIds: appleIds)
            }
            group.addTask { [self] in
                await self.lookupZennmn(key: key, appleMusicIds: appleIds)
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

    private func lookupLunaBeat(key: OnlineLyricKey, appleMusicIds: [String]) async -> OnlineLyricResult {
        guard let index = await loadLunaBeatIndex(),
              let entry = index.findMatch(for: key, appleMusicIds: appleMusicIds) else {
            return .unavailable(.notFound)
        }
        let targetURLString: String
        if entry.path.lowercased().hasPrefix("https://") {
            guard Self.isTrustedTtmlURL(entry.path) else { return .unavailable(.invalidResponse) }
            targetURLString = entry.path
        } else {
            let trimmed = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty, !trimmed.contains("..") else { return .unavailable(.invalidResponse) }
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

    private func lookupZennmn(key: OnlineLyricKey, appleMusicIds: [String]) async -> OnlineLyricResult {
        guard let index = await loadZennmnIndex(),
              let entry = index.findMatch(for: key, appleMusicIds: appleMusicIds) else {
            return .unavailable(.notFound)
        }
        let trimmedPath = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedPath.isEmpty, !trimmedPath.contains("..") else { return .unavailable(.invalidResponse) }
        let encodedRel = Self.encodePathSegments(trimmedPath)
        let credit = OnlineLyricCredit(
            sourceUrl: "https://github.com/Zennmn/am-lyrics",
            contributor: "Zennmn",
            contributorUrl: "https://github.com/Zennmn/am-lyrics",
            sourceName: "Zennmn TTML"
        )
        for mirror in Self.zennmnMirrors {
            if Task.isCancelled { return .unavailable(.timeout) }
            guard let url = URL(string: mirror + encodedRel),
                  let host = url.host?.lowercased(),
                  !(await client.circuitBreaker.isDegraded(host: host)) else {
                continue
            }
            let hit = await fetchTtmlFile(url: url, credit: credit)
            if case .found = hit { return hit }
        }
        return .unavailable(.notFound)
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

    // MARK: - Single-Flight 7-Day Disk-Cached Index Loaders (Off-Main Atomic I/O)

    private func loadLunaBeatIndex() async -> CommunityTtmlIndex? {
        if let lunaBeatIndex { return lunaBeatIndex }
        let loaded = await indexCoalescer.run(key: "lunabeat") { [self] in
            if let diskData = await self.readDiskCache(fileName: "lunabeat-songs.json"),
               let parsed = parseLunaBeatSongsIndex(data: diskData) {
                return parsed
            }
            if await self.client.circuitBreaker.isDegraded(host: "2755337087.github.io") {
                return nil
            }
            guard let manifestURL = URL(string: Self.lunaBeatBaseURL + "api/v1/manifest.json") else { return nil }
            let relativePath: String
            if let mResp = try? await self.client.get(
                url: manifestURL,
                headers: ["Accept": "application/json"],
                timeout: Self.hubTimeout,
                maxBytes: 256 * 1024,
                maxRetries: 0
            ), mResp.status == 200, let p = parseLunaBeatManifestIndexPath(data: mResp.data) {
                relativePath = p
            } else {
                relativePath = "api/v1/lunabeat-songs.json"
            }
            let indexURLString = relativePath.lowercased().hasPrefix("https://")
                ? relativePath
                : Self.lunaBeatBaseURL + Self.encodePathSegments(relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            guard Self.isTrustedTtmlURL(indexURLString),
                  !relativePath.contains(".."),
                  let indexURL = URL(string: indexURLString),
                  let resp = try? await self.client.get(
                    url: indexURL,
                    headers: ["Accept": "application/json"],
                    timeout: Self.hubTimeout,
                    maxBytes: Self.indexMaxBytes,
                    maxRetries: 0
                  ),
                  resp.status == 200,
                  let parsed = parseLunaBeatSongsIndex(data: resp.data) else {
                return nil
            }
            await self.writeDiskCache(data: resp.data, fileName: "lunabeat-songs.json")
            return parsed
        }
        if let loaded { lunaBeatIndex = loaded }
        return loaded
    }

    private func loadZennmnIndex() async -> CommunityTtmlIndex? {
        if let zennmnIndex { return zennmnIndex }
        let loaded = await indexCoalescer.run(key: "zennmn") { [self] in
            if let diskData = await self.readDiskCache(fileName: "zennmn-index.json"),
               let parsed = parseZennmnIndex(data: diskData) {
                return parsed
            }
            for mirror in Self.zennmnMirrors {
                if Task.isCancelled { return nil }
                guard let url = URL(string: mirror + "index.json"),
                      let host = url.host?.lowercased(),
                      !(await self.client.circuitBreaker.isDegraded(host: host)) else { continue }
                guard let resp = try? await self.client.get(
                    url: url,
                    headers: ["Accept": "application/json"],
                    timeout: Self.hubTimeout,
                    maxBytes: Self.indexMaxBytes,
                    maxRetries: 0
                ), resp.status == 200,
                let parsed = parseZennmnIndex(data: resp.data) else { continue }
                await self.writeDiskCache(data: resp.data, fileName: "zennmn-index.json")
                return parsed
            }
            return nil
        }
        if let loaded { zennmnIndex = loaded }
        return loaded
    }

    private func readDiskCache(fileName: String) async -> Data? {
        let url = cacheDir.appendingPathComponent(fileName)
        let maxBytes = Self.indexMaxBytes
        let ttl = Self.indexTTLSeconds
        return await Task.detached(priority: .utility) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modDate = attrs[.modificationDate] as? Date,
                  Date().timeIntervalSince(modDate) <= ttl,
                  let size = attrs[.size] as? NSNumber,
                  size.intValue > 0 && size.intValue <= maxBytes,
                  let data = try? Data(contentsOf: url) else {
                return nil
            }
            return data
        }.value
    }

    private func writeDiskCache(data: Data, fileName: String) async {
        guard data.count <= Self.indexMaxBytes else { return }
        let dir = cacheDir
        let url = dir.appendingPathComponent(fileName)
        await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }.value
    }

    private static func encodePathSegments(_ path: String) -> String {
        path.split(separator: "/").map { seg in
            urlEncodeQueryComponent(String(seg))
        }.joined(separator: "/")
    }
}
