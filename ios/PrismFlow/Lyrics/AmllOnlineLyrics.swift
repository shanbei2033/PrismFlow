import Foundation

// MARK: - AMLL Community TTML Word-by-Word Lyrics

public struct AmllIds: Hashable, Sendable {
    public let qqMid: String?
    public let ncm: String?
    public let isrc: String?
    public let appleMusicIds: [String]

    public init(qqMid: String? = nil, ncm: String? = nil, isrc: String? = nil, appleMusicIds: [String] = []) {
        self.qqMid = qqMid
        self.ncm = ncm
        self.isrc = isrc
        self.appleMusicIds = appleMusicIds
    }

    public static func from(track: CatalogTrack?) -> AmllIds {
        let qqMid = (track?.provider?.caseInsensitiveCompare("qq") == .orderedSame) ? track?.providerTrackId : nil
        var amIds: [String] = []
        if let track {
            let normProvider = normalizeOnlineProvider(track.provider)
            if normProvider == AppleMusicProviderID,
               let pid = track.providerTrackId?.trimmingCharacters(in: .whitespacesAndNewlines),
               pid.range(of: #"^[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil {
                amIds.append(pid)
            } else if let uri = track.playbackUri,
                      let range = uri.range(of: #"^applemusic://track/([1-9][0-9]{0,19})$"#, options: .regularExpression) {
                let idPart = String(uri[range].dropFirst("applemusic://track/".count))
                if !idPart.isEmpty { amIds.append(idPart) }
            }
        }
        return AmllIds(qqMid: qqMid, ncm: netEaseTrackId(from: track), isrc: track?.isrc, appleMusicIds: amIds)
    }

    public func withAppleMusicIds(_ extraIds: [String]) -> AmllIds {
        var merged = appleMusicIds
        for id in extraIds where !merged.contains(id) {
            merged.append(id)
        }
        return AmllIds(qqMid: qqMid, ncm: ncm, isrc: isrc, appleMusicIds: merged)
    }

    public func lookups() -> [(String, String)] {
        var pairs: [(String, String)] = []
        if let qqMid, qqMid.range(of: #"^[A-Za-z0-9]{14}$"#, options: .regularExpression) != nil {
            pairs.append(("qqMusicId", qqMid))
        }
        if let ncm, ncm.range(of: #"^[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil {
            pairs.append(("ncmMusicId", ncm))
        }
        for aid in appleMusicIds.prefix(3) where aid.range(of: #"^[1-9][0-9]{0,19}$"#, options: .regularExpression) != nil {
            pairs.append(("appleMusicId", aid))
        }
        if let isrc {
            let cleaned = isrc.replacingOccurrences(of: "-", with: "").uppercased()
            if cleaned.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options: .regularExpression) != nil {
                pairs.append(("isrc", cleaned))
            }
        }
        return pairs
    }
}

private let amllHost = "api.amll.dev"
private let amllMaxId: Int64 = 9_007_199_254_740_991

private struct AmllFault: Error {
    let issue: OnlineLyricIssue
    init(_ issue: OnlineLyricIssue = .invalidResponse) { self.issue = issue }
}

private func amllNames(in dict: [String: Any], field: String) -> [String] {
    guard let array = dict[field] as? [Any] else { return [] }
    return array.prefix(128).compactMap { item -> String? in
        guard let str = item as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...300).contains(trimmed.count),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return trimmed
    }
}

private func amllAccepts(_ dict: [String: Any], key: OnlineLyricKey) -> Bool {
    let musicNames = amllNames(in: dict, field: "musicNames")
    let foldedTitle = foldChineseToSimplified(key.title)
    let targetTitle = OnlineLyricKey.canonical(foldedTitle)
    let targetNorm = appleMusicNormalize(foldedTitle)
    let targetCore = appleMusicNormalize(appleMusicCoreTitle(foldedTitle))
    let targetVersions = appleMusicVersionTags(foldedTitle)
    let titleOk = musicNames.contains { name in
        let foldedName = foldChineseToSimplified(name)
        if OnlineLyricKey.canonical(foldedName) == targetTitle { return true }
        if appleMusicVersionTags(foldedName) != targetVersions { return false }
        let nameNorm = appleMusicNormalize(foldedName)
        let nameCore = appleMusicNormalize(appleMusicCoreTitle(foldedName))
        return (!targetNorm.isEmpty && nameNorm == targetNorm)
            || (!targetCore.isEmpty && !nameCore.isEmpty && nameCore == targetCore)
    }
    guard titleOk else { return false }

    let artistNames = amllNames(in: dict, field: "artistNames")
    guard !artistNames.isEmpty else { return false }
    guard let artist = key.artist else { return true }

    let foldedArtist = foldChineseToSimplified(artist)
    let joinedArtist = foldChineseToSimplified(artistNames.joined(separator: ", "))
    return artistNames.contains { rawArtist in
        let fa = foldChineseToSimplified(rawArtist)
        return OnlineLyricKey.canonical(fa) == OnlineLyricKey.canonical(foldedArtist)
            || sameArtistEntity(fa, foldedArtist)
            || appleMusicArtistsCompatible(rawWanted: foldedArtist, rawFound: fa)
    } || sameArtistEntity(foldedArtist, joinedArtist) || appleMusicArtistsCompatible(rawWanted: foldedArtist, rawFound: joinedArtist)
}

public actor AmllOnlineLyrics {
    public static let shared = AmllOnlineLyrics()

    private struct CacheKey: Hashable {
        let key: OnlineLyricKey
        let ids: AmllIds
        let alternateKeys: [OnlineLyricKey]
        let skipPrimarySearch: Bool
    }
    private struct CacheEntry {
        let expiresAtMs: Int64
        let result: OnlineLyricResult
    }

    private let client: ChinaWeakNetworkClient
    private var cache: [CacheKey: CacheEntry] = [:]
    private var cacheOrder: [CacheKey] = []
    private var nextRequestMs: Int64?
    private var blockedUntilMs: Int64?

    public init(client: ChinaWeakNetworkClient = .shared) {
        self.client = client
    }

    public func clear() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    public func get(
        _ key: OnlineLyricKey,
        ids: AmllIds = AmllIds(),
        alternateKeys: [OnlineLyricKey] = [],
        skipPrimarySearch: Bool = false
    ) async -> OnlineLyricResult {
        let cacheKey = CacheKey(key: key, ids: ids, alternateKeys: alternateKeys, skipPrimarySearch: skipPrimarySearch)
        if let cached = cache[cacheKey], monotonicMillis() < cached.expiresAtMs {
            return cached.result
        }

        func remember(_ result: OnlineLyricResult) -> OnlineLyricResult {
            cache[cacheKey] = CacheEntry(expiresAtMs: monotonicMillis() + 15 * 60_000, result: result)
            cacheOrder.removeAll { $0 == cacheKey }
            cacheOrder.append(cacheKey)
            while cacheOrder.count > 12 {
                let oldest = cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
            return result
        }

        do {
            var idFault: AmllFault?
            for pair in ids.lookups() {
                do {
                    if let hit = try await byId(pair: pair, key: key) {
                        return remember(hit)
                    }
                } catch let fault as AmllFault {
                    if fault.issue == .throttled || fault.issue == .accessDenied { throw fault }
                    if idFault == nil { idFault = fault }
                }
            }

            if !skipPrimarySearch {
                if let hit = try await search(key: key) { return remember(hit) }
                let numbered = key.withoutTrackNumber()
                if let numbered, let hit = try await search(key: numbered) { return remember(hit) }
                if let unbracketed = (numbered ?? key).withoutDecorativeBrackets(),
                   let hit = try await search(key: unbracketed) {
                    return remember(hit)
                }
            }
            for alt in alternateKeys.prefix(2) {
                if let hit = try await search(key: alt) { return remember(hit) }
            }
            return .unavailable(idFault?.issue ?? .notFound)
        } catch is CancellationError {
            return .unavailable(.timeout)
        } catch _ where Task.isCancelled {
            return .unavailable(.timeout)
        } catch let fault as AmllFault {
            return .unavailable(fault.issue)
        } catch WeakNetworkError.timeout {
            return .unavailable(.timeout)
        } catch {
            return .unavailable(.network)
        }
    }

    private func byId(pair: (String, String), key: OnlineLyricKey) async throws -> OnlineLyricResult? {
        guard let item = try await readData(route: "get", arguments: [pair]) else { return nil }
        let internalId = jsonInt64(item["id"], default: -1)
        guard (1...amllMaxId).contains(internalId), jsonString(item["format"]) == "ttml" else {
            throw AmllFault(.invalidResponse)
        }
        if pair.0 == "id" {
            if String(internalId) != pair.1 || !amllAccepts(item, key: key) {
                throw AmllFault(.mismatch)
            }
        } else {
            let expectedIds = amllNames(in: item, field: pair.0 + "s").map {
                pair.0 == "isrc" ? $0.replacingOccurrences(of: "-", with: "").uppercased() : $0
            }
            if !expectedIds.contains(pair.1) { throw AmllFault(.mismatch) }
        }
        guard let payload = item["lyrics"] as? String, let parsed = parseAmllTtml(payload) else {
            throw AmllFault(.invalidResponse)
        }
        let expectedMs = key.durationSeconds.map { Int64($0 * 1000.0) }
        if let expectedMs, let lastStart = parsed.lines.last?.startMs, lastStart > expectedMs + 15_000 {
            throw AmllFault(.mismatch)
        }
        if pair.0 == "id" && key.artist == nil {
            if let duration = parsed.durationMs, let expectedMs, abs(duration - expectedMs) > 3_500 {
                throw AmllFault(.ambiguous)
            }
        }
        let authors = String(amllNames(in: item, field: "authorUsernames").joined(separator: ", ").prefix(240))
        let credit = OnlineLyricCredit(
            sourceUrl: "https://github.com/amll-dev/amll-ttml-db",
            contributor: authors.isEmpty ? "AMLL" : authors,
            contributorUrl: "https://github.com/amll-dev/amll-ttml-db/graphs/contributors",
            sourceName: "AMLL"
        )
        return .found(lines: parsed.lines, plainLines: [], credit: credit)
    }

    private func search(key: OnlineLyricKey) async throws -> OnlineLyricResult? {
        var args: [(String, String)] = [("musicName", key.title)]
        if let artist = primaryArtistHint(key.artist) {
            args.append(("artistName", artist))
        }
        args.append(("pageSize", "20"))
        guard let data = try await readData(route: "search", arguments: args) else {
            throw AmllFault(.provider)
        }
        guard let items = data["items"] as? [[String: Any]],
              let page = data["pagination"] as? [String: Any] else {
            throw AmllFault(.invalidResponse)
        }
        let total = jsonInt(page["total"], default: -1)
        guard (0...20).contains(items.count), total >= items.count else {
            throw AmllFault(.invalidResponse)
        }
        if total == 0 { return nil }
        let matches = items.filter { amllAccepts($0, key: key) }
        if matches.isEmpty {
            if jsonBool(page["hasMore"]) || total > items.count { throw AmllFault(.ambiguous) }
            return nil
        }
        let albumMatches: [[String: Any]]
        if let album = key.album {
            albumMatches = matches.filter { row in
                amllNames(in: row, field: "albumNames").contains { OnlineLyricKey.canonical($0) == OnlineLyricKey.canonical(album) }
            }
        } else {
            albumMatches = []
        }
        let pool = albumMatches.isEmpty ? matches : albumMatches
        guard let best = pool.max(by: { jsonInt64($0["createdAt"]) < jsonInt64($1["createdAt"]) }) else {
            return nil
        }
        let id = jsonInt64(best["id"], default: -1)
        guard (1...amllMaxId).contains(id) else { throw AmllFault(.invalidResponse) }
        return try await byId(pair: ("id", String(id)), key: key)
    }

    private func readData(route: String, arguments: [(String, String)]) async throws -> [String: Any]? {
        try Task.checkCancellation()
        if await client.circuitBreaker.isDegraded(host: amllHost) {
            throw AmllFault(.timeout)
        }
        let now = monotonicMillis()
        if let blockedUntilMs, now < blockedUntilMs { throw AmllFault(.throttled) }
        if let nextRequestMs, now < nextRequestMs {
            try await Task.sleep(nanoseconds: UInt64(nextRequestMs - now) * 1_000_000)
        }
        nextRequestMs = monotonicMillis() + 250

        let query = arguments.map { "\($0.0)=\(urlEncodeQueryComponent($0.1))" }.joined(separator: "&")
        guard let url = URL(string: "https://\(amllHost)/v1/lyrics/\(route)?\(query)") else {
            throw AmllFault(.invalidResponse)
        }
        let response = try await client.get(
            url: url,
            headers: ["Accept": "application/json"],
            timeout: .overseasLyrics,
            maxBytes: 512 * 1024,
            maxRetries: 0
        )
        switch response.status {
        case 404: return nil
        case 429:
            let retry = min(max(parseRetryAfterMilliseconds(response.retryAfter) ?? 60_000, 1_000), 3_600_000)
            blockedUntilMs = monotonicMillis() + retry
            throw AmllFault(.throttled)
        case 401, 403: throw AmllFault(.accessDenied)
        case 200: break
        default: throw AmllFault(.provider)
        }
        guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              jsonInt(root["status"]) == 200,
              let data = root["data"] as? [String: Any] else {
            throw AmllFault(.invalidResponse)
        }
        return data
    }
}
