import Foundation

// MARK: - LRCLIB Official Online Lyrics

private let lrclibMaxResponseBytes = 512 * 1024
private let lrclibMaxLyricChars = 96 * 1024
private let lrclibMaxLines = 2_000

private struct LrclibCandidate {
    let row: [String: Any]
    let id: Int64
    let rawTitle: String
    let rawArtist: String
    let rawAlbum: String
    let title: String
    let artist: String
    let album: String
    let duration: Double

    static func decode(_ row: [String: Any]) -> LrclibCandidate? {
        let id = jsonInt64(row["id"])
        let rawTitle = {
            let tn = jsonString(row["trackName"])
            return tn.isEmpty ? jsonString(row["name"]) : tn
        }()
        let rawArtist = jsonString(row["artistName"])
        let rawAlbum = jsonString(row["albumName"])
        let title = OnlineLyricKey.canonical(rawTitle)
        let artist = OnlineLyricKey.canonical(rawArtist)
        let album = OnlineLyricKey.canonical(rawAlbum)
        guard id > 0, !title.isEmpty, !artist.isEmpty,
              let duration = jsonDouble(row["duration"]),
              duration >= 1.0 && duration <= 3600.0 else {
            return nil
        }
        return LrclibCandidate(
            row: row, id: id, rawTitle: rawTitle, rawArtist: rawArtist, rawAlbum: rawAlbum,
            title: title, artist: artist, album: album, duration: duration
        )
    }

    func matches(_ key: OnlineLyricKey) -> Bool {
        let localWantsCover = isCoverOrTributeNoise(title: key.title, album: key.album ?? "", artist: key.artist ?? "")
        if !localWantsCover && isCoverOrTributeNoise(title: rawTitle, album: rawAlbum, artist: rawArtist) {
            return false
        }
        let targetTitle = OnlineLyricKey.canonical(key.title)
        let titleMatches = title == targetTitle ||
            normalizeTrackTag(stripTitleBracketsAndSuffixes(rawTitle)) == normalizeTrackTag(stripTitleBracketsAndSuffixes(key.title))
        guard titleMatches else { return false }

        if let keyArtist = key.artist {
            let artistMatches = artist == OnlineLyricKey.canonical(keyArtist) || sameArtistEntity(keyArtist, rawArtist)
            if !artistMatches { return false }
        }
        if let dur = key.durationSeconds, abs(duration - dur) > 3.5 {
            return false
        }
        return true
    }

    func read() -> OnlineLyricResult {
        if jsonBool(row["instrumental"]) { return .unavailable(.instrumental) }
        let synced = (row["syncedLyrics"] as? String) ?? ""
        let plain = (row["plainLyrics"] as? String) ?? ""
        if synced.count > lrclibMaxLyricChars || plain.count > lrclibMaxLyricChars {
            return .unavailable(.invalidResponse)
        }
        let ceilingMs = Int64((duration + 2.0) * 1000.0)
        let lines = Array(
            parseLrc(synced)
                .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.startMs <= ceilingMs }
                .prefix(lrclibMaxLines)
        )
        if !lines.isEmpty { return .found(lines: lines) }
        let plainLines = Array(
            plain.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(lrclibMaxLines)
        )
        if !plainLines.isEmpty { return .found(lines: [], plainLines: plainLines) }
        return .unavailable(synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .notSynchronized : .invalidResponse)
    }
}

public func interpretOfficialLyric(key: OnlineLyricKey, status: Int, data: Data?) -> OnlineLyricResult {
    if let issue = httpStatusProblem(status: status, data: data) { return .unavailable(issue) }
    guard let data,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let candidate = LrclibCandidate.decode(json) else {
        return .unavailable(.invalidResponse)
    }
    return candidate.matches(key) ? candidate.read() : .unavailable(.mismatch)
}

public func interpretOfficialLyricSearch(key: OnlineLyricKey, status: Int, data: Data?) -> OnlineLyricResult {
    if let issue = httpStatusProblem(status: status, data: data) { return .unavailable(issue) }
    guard let data,
          let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        return .unavailable(.invalidResponse)
    }
    let decoded = rows.prefix(20).compactMap(LrclibCandidate.decode)
    if !rows.isEmpty && decoded.isEmpty { return .unavailable(.invalidResponse) }
    let matches = decoded.filter { $0.matches(key) }
    if matches.isEmpty { return .unavailable(.notFound) }

    // Group by primary artist entity so multiple editions/collaborations of the same artist never falsely report AMBIGUOUS.
    var clusters: [[LrclibCandidate]] = []
    for cand in matches {
        if let idx = clusters.firstIndex(where: { sameArtistEntity($0[0].rawArtist, cand.rawArtist) }) {
            clusters[idx].append(cand)
        } else {
            clusters.append([cand])
        }
    }

    let activeMatches: [LrclibCandidate]
    if clusters.count > 1 {
        let sortedClusters = clusters.sorted { $0.count > $1.count }
        if sortedClusters[0].count >= 2 && sortedClusters[0].count >= sortedClusters[1].count * 2 {
            activeMatches = sortedClusters[0]
        } else {
            return .unavailable(.ambiguous)
        }
    } else {
        activeMatches = clusters[0]
    }

    let albumKey = key.album.map(OnlineLyricKey.canonical)
    let ranked = activeMatches.sorted { lhs, rhs in
        let lAlbum = (albumKey != nil && lhs.album == albumKey) ? 0 : 1
        let rAlbum = (albumKey != nil && rhs.album == albumKey) ? 0 : 1
        if lAlbum != rAlbum { return lAlbum < rAlbum }
        let lDiff = abs(lhs.duration - (key.durationSeconds ?? lhs.duration))
        let rDiff = abs(rhs.duration - (key.durationSeconds ?? rhs.duration))
        return lDiff < rDiff
    }

    let results = ranked.map { $0.read() }
    if let wordHit = results.first(where: { if case let .found(lines, _, _) = $0 { return lines.hasWordTiming }; return false }) {
        return wordHit
    }
    if let syncedHit = results.first(where: { if case let .found(lines, _, _) = $0 { return !lines.isEmpty }; return false }) {
        return syncedHit
    }
    if let plainHit = results.first(where: { if case .found = $0 { return true }; return false }) {
        return plainHit
    }
    if let retryable = results.first(where: { if case let .unavailable(issue) = $0 { return !issue.isDefinitive }; return false }) {
        return retryable
    }
    return results.first ?? .unavailable(.notFound)
}

private func httpStatusProblem(status: Int, data: Data?) -> OnlineLyricIssue? {
    switch status {
    case 404: return .notFound
    case 401, 403: return .accessDenied
    case 429: return .throttled
    case 200:
        guard let data, data.count <= lrclibMaxResponseBytes else { return .invalidResponse }
        return nil
    default: return .provider
    }
}

public actor OfficialOnlineLyrics {
    public static let shared = OfficialOnlineLyrics()

    private struct CacheEntry {
        let result: OnlineLyricResult
        let expiresAtMs: Int64
    }

    private let client: ChinaWeakNetworkClient
    private let spacingMs: Int64
    private var cache: [OnlineLyricKey: CacheEntry] = [:]
    private var cacheOrder: [OnlineLyricKey] = []
    private var nextRequestAtMs: Int64?
    private var backoffUntilMs: Int64?

    public init(client: ChinaWeakNetworkClient = .shared, spacingMs: Int64 = 350) {
        self.client = client
        self.spacingMs = spacingMs
    }

    public func clearNegativeCache() {
        let toDrop = cache.compactMap { (k, v) -> OnlineLyricKey? in
            if case .unavailable = v.result { return k }
            return nil
        }
        for k in toDrop {
            cache.removeValue(forKey: k)
            cacheOrder.removeAll { $0 == k }
        }
    }

    public func get(_ key: OnlineLyricKey) async -> OnlineLyricResult {
        let now = monotonicMillis()
        if let cached = cache[key], now < cached.expiresAtMs {
            OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
                provider: "lrclib", parse: "valid", cache: "hit", failure: failureFor(cached.result)
            ))
            return cached.result
        }
        cache.removeValue(forKey: key)

        var exact: OnlineLyricResult?
        if key.hasExactSignature {
            exact = await fetchEndpoint(url: exactURL(for: key), key: key, decode: interpretOfficialLyric)
        }

        let finalResult: OnlineLyricResult
        if case let .found(lines, _, _) = exact {
            if lines.hasWordTiming {
                finalResult = exact!
            } else {
                // Attempt quick search upgrade for enhanced LRC word timing.
                let searchResult = await fetchEndpoint(url: searchURL(for: key), key: key, decode: interpretOfficialLyricSearch)
                if case let .found(sLines, _, _) = searchResult, sLines.hasWordTiming {
                    finalResult = searchResult
                } else if lines.isEmpty, case let .found(sLines, _, _) = searchResult, !sLines.isEmpty {
                    finalResult = searchResult
                } else {
                    finalResult = exact!
                }
            }
        } else if case .unavailable(.throttled) = exact {
            finalResult = exact!
        } else {
            let direct = await fetchEndpoint(url: searchURL(for: key), key: key, decode: interpretOfficialLyricSearch)
            var fallback = direct
            if case .unavailable(.notFound) = fallback, let numbered = key.withoutTrackNumber() {
                fallback = await fetchEndpoint(url: searchURL(for: numbered), key: numbered, decode: interpretOfficialLyricSearch)
                if case .unavailable(.notFound) = fallback, let unbracketed = numbered.withoutDecorativeBrackets() {
                    fallback = await fetchEndpoint(url: searchURL(for: unbracketed), key: unbracketed, decode: interpretOfficialLyricSearch)
                }
            } else if case .unavailable(.notFound) = fallback, let unbracketed = key.withoutDecorativeBrackets() {
                fallback = await fetchEndpoint(url: searchURL(for: unbracketed), key: unbracketed, decode: interpretOfficialLyricSearch)
            }
            if case let .unavailable(fIssue) = fallback, fIssue.isDefinitive,
               case let .unavailable(eIssue) = exact, !eIssue.isDefinitive, eIssue != .mismatch {
                finalResult = exact!
            } else {
                finalResult = fallback
            }
        }

        let ttl: Int64
        switch finalResult {
        case .found: ttl = 30 * 60_000
        case .unavailable(let issue):
            ttl = issue.isDefinitive ? 5 * 60_000 : 0
        }
        if ttl > 0 {
            cache[key] = CacheEntry(result: finalResult, expiresAtMs: monotonicMillis() + ttl)
            cacheOrder.removeAll { $0 == key }
            cacheOrder.append(key)
            while cacheOrder.count > 32 {
                let oldest = cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        return finalResult
    }

    public func searchCandidates(for key: OnlineLyricKey) async -> [OnlineLyricCandidate] {
        guard OnlineMaterialsPolicy.isEnabled() else { return [] }
        if let backoffUntilMs, monotonicMillis() < backoffUntilMs { return [] }
        if await client.circuitBreaker.isDegraded(host: "lrclib.net") { return [] }
        guard let url = searchURL(for: key) else { return [] }
        guard let response = try? await client.get(
            url: url,
            headers: ["Accept": "application/json"],
            timeout: .overseasLyrics,
            maxBytes: lrclibMaxResponseBytes,
            maxRetries: 0
        ), response.status == 200,
        let rows = try? JSONSerialization.jsonObject(with: response.data) as? [[String: Any]] else {
            return []
        }
        var out: [OnlineLyricCandidate] = []
        for cand in rows.prefix(10).compactMap(LrclibCandidate.decode) {
            if case let .found(lines, plainLines, credit) = cand.read() {
                out.append(OnlineLyricCandidate(
                    id: "lrclib:\(cand.id)",
                    title: cand.rawTitle,
                    artist: cand.rawArtist,
                    album: cand.rawAlbum,
                    durationMs: Int64(cand.duration * 1000.0),
                    sourceName: "LRCLIB",
                    lines: lines,
                    plainLines: plainLines,
                    credit: credit
                ))
            }
        }
        return out
    }

    private func fetchEndpoint(
        url: URL?,
        key: OnlineLyricKey,
        decode: (OnlineLyricKey, Int, Data?) -> OnlineLyricResult
    ) async -> OnlineLyricResult {
        guard let url else { return .unavailable(.invalidResponse) }
        if await client.circuitBreaker.isDegraded(host: "lrclib.net") {
            return .unavailable(.timeout)
        }
        let now = monotonicMillis()
        if let backoffUntilMs, now < backoffUntilMs { return .unavailable(.throttled) }
        if let nextRequestAtMs, now < nextRequestAtMs {
            try? await Task.sleep(nanoseconds: UInt64(nextRequestAtMs - now) * 1_000_000)
        }
        defer { nextRequestAtMs = monotonicMillis() + max(0, spacingMs) }

        if Task.isCancelled { return .unavailable(.timeout) }
        let startedAt = monotonicMillis()
        do {
            let response = try await client.get(
                url: url,
                headers: ["Accept": "application/json"],
                timeout: .overseasLyrics,
                maxBytes: lrclibMaxResponseBytes,
                maxRetries: 0
            )
            if Task.isCancelled { return .unavailable(.timeout) }
            if response.status == 429 || response.status == 503 {
                let advised = parseRetryAfterMilliseconds(response.retryAfter) ?? (response.status == 429 ? 60_000 : 3_000)
                let jitter = Int64.random(in: 0...max(1, min(advised / 5, 3_000)))
                backoffUntilMs = monotonicMillis() + advised + jitter
            }
            let result = decode(key, response.status, response.data)
            let failure = onlineLookupFailure(
                status: response.status,
                parseFailed: { if case .unavailable(.invalidResponse) = result { return true }; return false }(),
                noMatch: failureFor(result) == .noMatch
            )
            OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
                provider: "lrclib",
                status: response.status,
                redirectHost: response.redirectHost,
                parse: response.status == 200 ? (failure == .parse ? "invalid" : "valid") : "n/a",
                cache: "miss",
                retry: response.status == 429 ? "rate-limited" : ((500...599).contains(response.status) ? "scheduled" : "none"),
                elapsedMs: max(0, monotonicMillis() - startedAt),
                failure: failure
            ))
            return result
        } catch is CancellationError {
            return .unavailable(.timeout)
        } catch _ where Task.isCancelled {
            return .unavailable(.timeout)
        } catch WeakNetworkError.timeout {
            return .unavailable(.timeout)
        } catch {
            return .unavailable(.network)
        }
    }

    private func exactURL(for key: OnlineLyricKey) -> URL? {
        guard let artist = key.artist, let duration = key.durationSeconds else { return nil }
        var items: [(String, String)] = [
            ("track_name", key.title),
            ("artist_name", artist),
            ("duration", String(duration))
        ]
        if let album = key.album { items.append(("album_name", album)) }
        let query = items.map { "\($0.0)=\(urlEncodeQueryComponent($0.1))" }.joined(separator: "&")
        return URL(string: "https://lrclib.net/api/get?\(query)")
    }

    private func searchURL(for key: OnlineLyricKey) -> URL? {
        var items: [(String, String)] = [("track_name", key.title)]
        if let artist = key.artist { items.append(("artist_name", artist)) }
        let query = items.map { "\($0.0)=\(urlEncodeQueryComponent($0.1))" }.joined(separator: "&")
        return URL(string: "https://lrclib.net/api/search?\(query)")
    }

    private func failureFor(_ result: OnlineLyricResult) -> OnlineLookupFailure {
        switch result {
        case .found: return .none
        case .unavailable(let issue):
            switch issue {
            case .notFound, .instrumental, .notSynchronized: return .noMatch
            case .throttled: return .rateLimit
            case .accessDenied: return .permission
            case .invalidResponse: return .parse
            case .network, .timeout, .provider: return .transient
            case .mismatch, .ambiguous: return .other
            }
        }
    }
}
