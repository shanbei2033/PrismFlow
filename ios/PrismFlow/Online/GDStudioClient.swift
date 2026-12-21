import Foundation

// MARK: - GDStudio Music API Client (Mainland China Multi-Source Search, Stream, Cover & Lyrics)

public struct GDStudioTrack: Equatable, Hashable, Sendable {
    public let provider: String
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let picId: String?
    public let lyricId: String?
    public let coverUrl: String?

    public func toCatalogTrack() -> CatalogTrack {
        CatalogTrack(
            id: "\(provider):\(id)",
            title: title,
            artist: artist,
            album: album,
            durationMs: 0,
            artworkUri: coverUrl,
            playbackUri: "online://\(normalizeOnlineProvider(provider))/\(urlEncodeQueryComponent(id))",
            provider: provider,
            providerTrackId: id,
            isLocal: false,
            sourceLabel: "GDStudio (\(provider))"
        )
    }
}

public func parseGDStudioSearchResponse(data: Data, provider: String) -> [GDStudioTrack] {
    guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        return []
    }
    var results: [GDStudioTrack] = []
    var seen = Set<String>()
    for item in array.prefix(20) {
        let urlId = jsonStringOrNumber(item["url_id"])
        let rawId = jsonStringOrNumber(item["id"])
        let id = !urlId.isEmpty ? urlId : rawId
        let title = htmlDecodeMinimal(jsonString(item["name"]))
        guard !id.isEmpty, !title.isEmpty, seen.insert(id).inserted else { continue }

        let artist: String
        if let arr = item["artist"] as? [Any] {
            artist = arr.compactMap { $0 as? String }
                .map { htmlDecodeMinimal($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        } else {
            artist = htmlDecodeMinimal(jsonString(item["artist"]))
        }

        let album = htmlDecodeMinimal(jsonString(item["album"]))
        let picId = {
            let s = jsonStringOrNumber(item["pic_id"])
            return s.isEmpty ? nil : s
        }()
        let lyricId = {
            let s = jsonStringOrNumber(item["lyric_id"])
            return s.isEmpty ? nil : s
        }()
        let rawCover = [item["pic"], item["pic_url"], item["cover"]]
            .map(jsonString)
            .first(where: { !$0.isEmpty })
        let coverUrl = normalizeOnlineMediaURL(rawCover)

        results.append(GDStudioTrack(
            provider: provider,
            id: id,
            title: title,
            artist: artist,
            album: album,
            picId: picId,
            lyricId: lyricId,
            coverUrl: coverUrl
        ))
    }
    return results
}

public func parseGDStudioURLResponse(data: Data, expectedDurationMs: Int64 = 0) -> String? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return nil
    }
    let raw = htmlDecodeMinimal(jsonString(json["url"]))
    guard let normalized = normalizeAudioStreamURL(raw) else { return nil }

    // Reject 30s VIP trial clips using GDStudio's br (kbps) and size (KB when < 200_000, bytes otherwise).
    let brKbps = jsonInt64(json["br"])
    let rawSize = jsonInt64(json["size"])
    if brKbps > 0 && rawSize > 0 && (expectedDurationMs == 0 || expectedDurationMs >= 90_000) {
        let sizeBytes = rawSize < 200_000 ? rawSize * 1_024 : rawSize
        let impliedDurationMs = (sizeBytes * 8) / brKbps
        if impliedDurationMs < 45_000 {
            return nil
        }
    }
    return normalized
}

public func parseGDStudioPicResponse(data: Data) -> String? {
    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        let raw = [json["url"], json["pic"], json["cover"]].map(jsonString).first(where: { !$0.isEmpty })
        return normalizeOnlineMediaURL(raw)
    }
    if let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
       str.hasPrefix("\"") && str.hasSuffix("\"") {
        let unquoted = String(str.dropFirst().dropLast())
        return normalizeOnlineMediaURL(unquoted)
    }
    return nil
}

public func parseGDStudioLyricResponse(data: Data) -> LocalLyricText {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return LocalLyricText()
    }
    let rawLyric = jsonString(json["lyric"])
    guard !rawLyric.isEmpty else { return LocalLyricText() }
    let cleanLyric = rawLyric
        .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }
        .joined(separator: "\n")
    let parsed = parseLocalLyricText(cleanLyric)
    let cappedLines = Array(parsed.lines.prefix(2_000))
    let cappedPlain = Array(parsed.plainLines.prefix(2_000))
    let rawTrans = jsonString(json["tlyric"])
    if !rawTrans.isEmpty && !cappedLines.isEmpty {
        let cleanTrans = rawTrans
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }
            .joined(separator: "\n")
        let transLines = parseLrc(cleanTrans)
        if !transLines.isEmpty {
            let transByStart = Dictionary(transLines.map { ($0.startMs, $0.text) }, uniquingKeysWith: { first, _ in first })
            let merged = cappedLines.map { line -> TimedLyric in
                var copy = line
                if let t = transByStart[line.startMs], !t.isEmpty {
                    copy.translation = t
                }
                return copy
            }
            return LocalLyricText(lines: merged, plainLines: cappedPlain)
        }
    }
    return LocalLyricText(lines: cappedLines, plainLines: cappedPlain)
}

public func normalizeOnlineMediaURL(_ value: String?) -> String? {
    guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return nil
    }
    var decoded = htmlDecodeMinimal(raw)
    if decoded.hasPrefix("//") {
        decoded = "https:" + decoded
    }
    let upgraded = decoded.lowercased().hasPrefix("http://")
        ? "https://" + decoded.dropFirst(7)
        : decoded
    return isPublicHTTPSURL(upgraded) ? upgraded : nil
}

/// Validates a public audio stream URL (allowing `https://` or `http://` on public hosts only; rejects private/loopback IPs).
/// Used so Chinese music CDNs (`sycdn.kuwo.cn`, `freetyst.nf.migu.cn`, `ws.stream.qqmusic.qq.com`, etc.) can try HTTPS first
/// and fall back to their original HTTP CDN URL when TLS/SNI verification fails.
public func isPublicMediaStreamURL(_ raw: String) -> Bool {
    guard let components = URLComponents(string: raw),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          components.user == nil,
          components.password == nil,
          let host = components.host?.lowercased(),
          !host.isEmpty else {
        return false
    }
    if let port = components.port, port != 80 && port != 443 {
        return false
    }
    let upgraded = scheme == "http" ? "https://" + raw.dropFirst(7) : raw
    return isPublicHTTPSURL(upgraded)
}

/// Preserves original `http://` or `https://` scheme for verified public audio CDN streams after HTML decoding (upgrades `//...` to `https://...`).
public func normalizeAudioStreamURL(_ value: String?) -> String? {
    guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return nil
    }
    var decoded = htmlDecodeMinimal(raw)
    if decoded.hasPrefix("//") {
        decoded = "https:" + decoded
    }
    return isPublicMediaStreamURL(decoded) ? decoded : nil
}

public func htmlDecodeMinimal(_ value: String) -> String {
    value
        .replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&#39;", with: "'")
        .replacingOccurrences(of: "&apos;", with: "'")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
}

public actor GDStudioClient {
    public static let shared = GDStudioClient()

    public static let baseEndpoint = "https://music-api.gdstudio.xyz/api.php"
    public static let headers: [String: String] = [
        "Referer": "https://music.gdstudio.xyz/",
        "Accept": "application/json"
    ]
    public static let defaultSearchSources: [String] = ["netease", "kuwo", "joox"]

    public enum RequestLane: Sendable {
        case playback
        case background
    }

    private let client: ChinaWeakNetworkClient
    private let playbackSlots = AsyncSemaphore(value: 6)
    private let backgroundSlots = AsyncSemaphore(value: 3)
    private var playbackRetryAfterMs: Int64 = 0
    private var backgroundRetryAfterMs: Int64 = 0
    private var deferredSources: [String: Int64] = [:]

    public init(client: ChinaWeakNetworkClient = .shared) {
        self.client = client
    }

    public func isDeferred(types: String, source: String, lane: RequestLane = .background) -> Bool {
        let now = monotonicMillis()
        if lane == .playback {
            if now < playbackRetryAfterMs { return true }
        } else {
            if now < backgroundRetryAfterMs { return true }
        }
        let key = "\(types):\(source)"
        return (deferredSources[key] ?? 0) > now
    }

    public func isBackgroundThrottled() -> Bool {
        monotonicMillis() < backgroundRetryAfterMs
    }

    private func deferSource(types: String, source: String, cooldownMs: Int64) {
        let until = monotonicMillis() + cooldownMs
        deferredSources["\(types):\(source)"] = max(deferredSources["\(types):\(source)"] ?? 0, until)
    }

    public func recordThrottle(lane: RequestLane, cooldownMs: Int64) {
        let until = monotonicMillis() + max(1_000, cooldownMs)
        if lane == .playback {
            playbackRetryAfterMs = max(playbackRetryAfterMs, until)
        } else {
            backgroundRetryAfterMs = max(backgroundRetryAfterMs, until)
        }
    }

    public func clearThrottles() {
        playbackRetryAfterMs = 0
        backgroundRetryAfterMs = 0
        deferredSources.removeAll()
    }

    private enum GDRequestOutcome {
        case data(Data)
        case throttled
        case accessDenied
        case transient
        case cancelled
    }

    private func requestOutcome(
        types: String,
        source: String,
        queryItems: [(String, String)],
        timeout: NetworkTimeoutBudget = .onlineResolve,
        lane: RequestLane = .background
    ) async -> GDRequestOutcome {
        if Task.isCancelled { return .cancelled }
        guard OnlineMaterialsPolicy.isEnabled() else { return .accessDenied }
        if isDeferred(types: types, source: source, lane: lane) { return .throttled }

        let pool = lane == .playback ? playbackSlots : backgroundSlots
        do {
            return try await pool.withPermit { [self] () async -> GDRequestOutcome in
                if Task.isCancelled { return .cancelled }
                if await self.isDeferred(types: types, source: source, lane: lane) { return .throttled }
                var pairs = [("types", types), ("source", source)]
                pairs.append(contentsOf: queryItems)
                let qs = pairs.map { "\($0.0)=\(urlEncodeQueryComponent($0.1))" }.joined(separator: "&")
                guard let url = URL(string: "\(Self.baseEndpoint)?\(qs)") else { return .transient }
                do {
                    let response = try await client.get(
                        url: url,
                        headers: Self.headers,
                        timeout: timeout,
                        maxBytes: 1_048_576,
                        maxRetries: 0
                    )
                    if response.status == 429 {
                        let fallbackWait: Int64 = lane == .playback ? 30_000 : 15_000
                        let wait = parseRetryAfterMilliseconds(response.retryAfter) ?? fallbackWait
                        await self.recordThrottle(lane: lane, cooldownMs: min(max(wait, 10_000), 180_000))
                        return .throttled
                    }
                    if response.status == 403 {
                        await self.deferSource(types: types, source: source, cooldownMs: 30_000)
                        return .accessDenied
                    }
                    if response.status == 400 {
                        // Bad query for this specific track — do NOT poison the provider for other tracks.
                        return .transient
                    }
                    guard (200...299).contains(response.status) else { return .transient }
                    return .data(response.data)
                } catch is CancellationError {
                    return .cancelled
                } catch _ where Task.isCancelled {
                    return .cancelled
                } catch {
                    return .transient
                }
            }
        } catch {
            return .cancelled
        }
    }

    private func request(
        types: String,
        source: String,
        queryItems: [(String, String)],
        timeout: NetworkTimeoutBudget = .onlineResolve,
        lane: RequestLane = .background
    ) async -> Data? {
        if case let .data(data) = await requestOutcome(types: types, source: source, queryItems: queryItems, timeout: timeout, lane: lane) {
            return data
        }
        return nil
    }

    public func search(query: String, sources: [String] = defaultSearchSources, count: Int = 10) async -> [GDStudioTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        return await withTaskGroup(of: [GDStudioTrack].self) { group in
            for source in sources {
                group.addTask { [self] in
                    await self.searchSingleSource(source: source, query: trimmed, count: count)
                }
            }
            var combined: [GDStudioTrack] = []
            var seen = Set<String>()
            for await batch in group {
                for item in batch where seen.insert("\(item.provider):\(item.id)").inserted {
                    combined.append(item)
                }
            }
            return combined
        }
    }

    public func searchSingleSource(
        source: String,
        query: String,
        count: Int = 10,
        lane: RequestLane = .background
    ) async -> [GDStudioTrack] {
        guard let data = await request(
            types: "search",
            source: source,
            queryItems: [("name", query), ("count", String(min(max(count, 1), 20))), ("pages", "1")],
            timeout: .publicSearch,
            lane: lane
        ) else {
            return []
        }
        return parseGDStudioSearchResponse(data: data, provider: source)
    }

    /// Resolves a playable audio stream URL using the requested quality preference with fast parallel bitrate fallback.
    public func resolveStreamURL(
        source: String,
        trackId: String,
        quality: OnlineQualityPreference = .high320,
        expectedDurationMs: Int64 = 0
    ) async -> String? {
        let gdSource = Self.mapProviderToGDSource(source)
        let bitrates = quality.fallbackBitrates
        guard let preferred = bitrates.first else { return nil }

        if Task.isCancelled { return nil }
        if let data = await request(
            types: "url",
            source: gdSource,
            queryItems: [("id", trackId), ("br", String(preferred))],
            timeout: .directChinaAPI,
            lane: .playback
        ), let url = parseGDStudioURLResponse(data: data, expectedDurationMs: expectedDurationMs) {
            return url
        }

        // Race remaining fallback bitrates concurrently instead of serial round-trips.
        let fallbacks = Array(bitrates.dropFirst().prefix(3))
        guard !fallbacks.isEmpty, !Task.isCancelled else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            for bitrate in fallbacks {
                group.addTask { [self] in
                    if Task.isCancelled { return nil }
                    guard let data = await self.request(
                        types: "url",
                        source: gdSource,
                        queryItems: [("id", trackId), ("br", String(bitrate))],
                        timeout: .directChinaAPI,
                        lane: .playback
                    ) else {
                        return nil
                    }
                    return parseGDStudioURLResponse(data: data, expectedDurationMs: expectedDurationMs)
                }
            }
            for await candidate in group {
                if let url = candidate {
                    group.cancelAll()
                    return url
                }
            }
            return nil
        }
    }

    public func resolveCoverURL(source: String, picOrTrackId: String) async -> String? {
        let gdSource = Self.mapProviderToGDSource(source)
        guard let data = await request(
            types: "pic",
            source: gdSource,
            queryItems: [("id", picOrTrackId), ("size", "500")],
            timeout: .publicSearch
        ) else {
            return nil
        }
        return parseGDStudioPicResponse(data: data)
    }

    public func fetchLyrics(
        for key: OnlineLyricKey,
        preferredProvider: String? = nil,
        trackId: String? = nil
    ) async -> OnlineLyricResult {
        if Task.isCancelled { return .unavailable(.timeout) }
        guard OnlineMaterialsPolicy.isEnabled() else { return .unavailable(.accessDenied) }

        if let provider = preferredProvider, let id = trackId, !id.isEmpty {
            let gdSource = Self.mapProviderToGDSource(provider)
            if case let .data(data) = await requestOutcome(types: "lyric", source: gdSource, queryItems: [("id", id)], timeout: .lyrics) {
                let parsed = parseGDStudioLyricResponse(data: data)
                if !parsed.lines.isEmpty || !parsed.plainLines.isEmpty {
                    return .found(lines: parsed.lines, plainLines: parsed.plainLines)
                }
            }
        }

        if Task.isCancelled { return .unavailable(.timeout) }

        // Build clean query for local tracks (no providerTrackId): strip track numbers, brackets, and Artist - Title duplication.
        let baseKey = key.withoutTrackNumber() ?? key
        let cleanTitle = stripTitleBracketsAndSuffixes(baseKey.title)
        let dashPair = splitDashArtistTitle(baseKey.title)
        let primaryArtist = primaryArtistHint(baseKey.artist)
        let query: String
        if let artist = primaryArtist, let (left, right) = dashPair {
            if sameArtistEntity(left, artist) {
                query = "\(stripTitleBracketsAndSuffixes(right)) \(artist)"
            } else if sameArtistEntity(right, artist) {
                query = "\(stripTitleBracketsAndSuffixes(left)) \(artist)"
            } else {
                query = "\(cleanTitle.isEmpty ? baseKey.title : cleanTitle) \(artist)"
            }
        } else if primaryArtist == nil, let (left, right) = dashPair {
            query = "\(stripTitleBracketsAndSuffixes(left)) \(stripTitleBracketsAndSuffixes(right))"
        } else {
            query = [cleanTitle.isEmpty ? baseKey.title : cleanTitle, primaryArtist].compactMap { $0 }.joined(separator: " ")
        }
        let trimmedQuery = query.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return .unavailable(.notFound) }

        // Sequential 1->2 source fallback (netease first, kuwo only if netease misses) to prevent 429 rate-limit storms.
        let searchSources = ["netease", "kuwo"]
        var hits: [GDStudioTrack] = []
        var seen = Set<String>()
        var anySucceeded = false
        var sawThrottled = false
        var sawTransient = false

        for source in searchSources {
            if Task.isCancelled { return .unavailable(.timeout) }
            let outcome = await self.requestOutcome(
                types: "search",
                source: source,
                queryItems: [("name", trimmedQuery), ("count", "6"), ("pages", "1")],
                timeout: .publicSearch,
                lane: .background
            )
            switch outcome {
            case .data(let data):
                anySucceeded = true
                for item in parseGDStudioSearchResponse(data: data, provider: source) where seen.insert("\(item.provider):\(item.id)").inserted {
                    hits.append(item)
                }
            case .throttled:
                sawThrottled = true
            case .transient, .accessDenied:
                sawTransient = true
            case .cancelled:
                return .unavailable(.timeout)
            }
            if !hits.isEmpty || sawThrottled { break }
        }

        if Task.isCancelled { return .unavailable(.timeout) }
        if !anySucceeded {
            if sawThrottled && !sawTransient { return .unavailable(.throttled) }
            if sawTransient || sawThrottled { return .unavailable(.network) }
            return .unavailable(.notFound)
        }

        let localWantsCover = isCoverOrTributeNoise(title: baseKey.title, album: baseKey.album ?? "", artist: baseKey.artist ?? "")
        let targetTitle = normalizeTrackTag(cleanTitle.isEmpty ? baseKey.title : cleanTitle)
        let dashLeftTitle = dashPair.map { normalizeTrackTag(stripTitleBracketsAndSuffixes($0.0)) }
        let dashRightTitle = dashPair.map { normalizeTrackTag(stripTitleBracketsAndSuffixes($0.1)) }

        let matched = hits.filter { hit in
            if !localWantsCover && isCoverOrTributeNoise(title: hit.title, album: hit.album, artist: hit.artist) {
                return false
            }
            let hitTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(hit.title))
            let titleOk = hitTitle == targetTitle ||
                (dashPair != nil && (hitTitle == dashRightTitle || hitTitle == dashLeftTitle))
            guard titleOk else { return false }
            if let artist = baseKey.artist {
                return sameArtistEntity(artist, hit.artist)
            }
            if let (left, right) = dashPair {
                if hitTitle == dashRightTitle { return sameArtistEntity(left, hit.artist) }
                if hitTitle == dashLeftTitle { return sameArtistEntity(right, hit.artist) }
            }
            return true
        }

        let candidatePool: [GDStudioTrack]
        if baseKey.artist == nil && dashPair == nil && matched.count > 1 {
            // Cluster by primary artist entity and require a unique or >=2x dominant cluster (avoid picking unrelated artist).
            var clusters: [[GDStudioTrack]] = []
            for item in matched {
                if let idx = clusters.firstIndex(where: { sameArtistEntity($0[0].artist, item.artist) }) {
                    clusters[idx].append(item)
                } else {
                    clusters.append([item])
                }
            }
            if clusters.count == 1 {
                candidatePool = clusters[0]
            } else {
                let sorted = clusters.sorted { $0.count > $1.count }
                if sorted[0].count >= 2 && sorted[0].count >= sorted[1].count * 2 {
                    candidatePool = sorted[0]
                } else {
                    return .unavailable(.ambiguous)
                }
            }
        } else {
            candidatePool = matched
        }

        for candidate in candidatePool.prefix(2) {
            if Task.isCancelled { return .unavailable(.timeout) }
            let id = candidate.lyricId ?? candidate.id
            if case let .data(data) = await requestOutcome(types: "lyric", source: candidate.provider, queryItems: [("id", id)], timeout: .lyrics) {
                let parsed = parseGDStudioLyricResponse(data: data)
                if !parsed.lines.isEmpty || !parsed.plainLines.isEmpty {
                    return .found(lines: parsed.lines, plainLines: parsed.plainLines)
                }
            }
        }
        return .unavailable(.notFound)
    }

    public static func mapProviderToGDSource(_ provider: String) -> String {
        switch provider.lowercased() {
        case "netease", "wy", "pyncmd", "net-ease": return "netease"
        case "kuwo", "kw": return "kuwo"
        case "joox": return "joox"
        case "kugou", "kg": return "kugou"
        case "migu", "mg": return "migu"
        case "qq", "tx", "qqmusic": return "tencent"
        default: return "netease"
        }
    }
}
