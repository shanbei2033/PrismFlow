import Foundation

// MARK: - Desktop-Compatible NetEase Lyrics (YRC Word-Synced > LRC > Plain)

public struct DesktopNetEaseHit: Equatable, Sendable {
    public let result: OnlineLyricResult
    public let wordSynced: Bool

    public init(result: OnlineLyricResult, wordSynced: Bool = false) {
        self.result = result
        self.wordSynced = wordSynced
    }
}

public func netEaseTrackId(from track: CatalogTrack?) -> String? {
    guard let track,
          track.provider?.caseInsensitiveCompare("netease") == .orderedSame,
          let id = track.providerTrackId,
          (1...20).contains(id.count),
          id.first != "0",
          id.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
        return nil
    }
    return id
}

private enum NetEaseLyricPatterns {
    static let validId = try! NSRegularExpression(pattern: #"^[1-9][0-9]{0,19}$"#)
    static let feat = try! NSRegularExpression(pattern: #"\b(?:feat(?:uring)?|ft)\b\.?"#, options: .caseInsensitive)
    static let hardVersion = try! NSRegularExpression(
        pattern: #"(?:(?<![a-z0-9])(?:live|karaoke|instrumental|remix(?:ed)?|sped\s*up|slowed|acoustic|cover|tribute|demo|dj)(?![a-z0-9])|伴奏|纯音乐|消音|翻唱|致敬|现场版?|演唱版?|原声伴奏)"#,
        options: .caseInsensitive
    )
}

private func neIdentity(_ value: String) -> String {
    let folded = foldChineseToSimplified(OnlineLyricKey.canonical(value))
    return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
}

private func neArtists(_ value: String) -> Set<String> {
    let canonical = foldChineseToSimplified(OnlineLyricKey.canonical(value))
    let replaced = NetEaseLyricPatterns.feat.stringByReplacingMatches(
        in: canonical,
        range: NSRange(canonical.startIndex..<canonical.endIndex, in: canonical),
        withTemplate: "&"
    )
    let separators = CharacterSet(charactersIn: "&/\\,，、;；·~")
    return Set(replaced.components(separatedBy: separators).map(neIdentity).filter { !$0.isEmpty })
}

private func neHardVersionSet(_ value: String) -> Set<String> {
    let c = OnlineLyricKey.canonical(value)
    let matches = NetEaseLyricPatterns.hardVersion.matches(in: c, range: NSRange(c.startIndex..<c.endIndex, in: c))
    var out: Set<String> = []
    for m in matches {
        guard let r = Range(m.range, in: c) else { continue }
        let token = String(c[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        switch token {
        case "现场", "现场版", "演唱", "演唱版": out.insert("live")
        case "伴奏", "纯音乐", "消音", "原声伴奏", "karaoke": out.insert("instrumental")
        case "翻唱", "致敬", "tribute": out.insert("cover")
        default: out.insert(token)
        }
    }
    return out
}

struct NetEaseSongCandidate: Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let seconds: Double?

    func accepts(_ key: OnlineLyricKey) -> Bool {
        let targetId = neIdentity(key.title)
        let candId = neIdentity(title)
        guard !candId.isEmpty, !targetId.isEmpty else { return false }

        // Reject cover/tribute noise when the local track didn't request a cover.
        let localWantsCover = isCoverOrTributeNoise(title: key.title, album: key.album ?? "", artist: key.artist ?? "")
        if !localWantsCover && isCoverOrTributeNoise(title: title, album: album, artist: artist) {
            return false
        }

        let exactTitle = candId == targetId
        var dashArtistMatched = false
        if !exactTitle {
            let baseCand = neIdentity(stripTitleBracketsAndSuffixes(title))
            let baseTarget = neIdentity(stripTitleBracketsAndSuffixes(key.title))
            if !baseCand.isEmpty && baseCand == baseTarget {
                if neHardVersionSet(title) != neHardVersionSet(key.title) { return false }
            } else if key.artist == nil, let (left, right) = splitDashArtistTitle(key.title) {
                let leftId = neIdentity(stripTitleBracketsAndSuffixes(left))
                let rightId = neIdentity(stripTitleBracketsAndSuffixes(right))
                if !rightId.isEmpty && baseCand == rightId && sameArtistEntity(left, artist) {
                    if neHardVersionSet(title) != neHardVersionSet(right) { return false }
                    dashArtistMatched = true
                } else if !leftId.isEmpty && baseCand == leftId && sameArtistEntity(right, artist) {
                    if neHardVersionSet(title) != neHardVersionSet(left) { return false }
                    dashArtistMatched = true
                } else {
                    return false
                }
            } else {
                return false
            }
        }
        if let known = key.artist {
            // Treat solo vs collab credits ("Avicii" vs "Avicii, Audra Mae") as compatible!
            let exactName = !neIdentity(known).isEmpty && neIdentity(known) == neIdentity(artist)
            let knownSet = neArtists(known)
            let candSet = neArtists(artist)
            let compatible = exactName ||
                (!knownSet.isEmpty && (knownSet == candSet || knownSet.isSuperset(of: candSet) || candSet.isSuperset(of: knownSet))) ||
                sameArtistEntity(known, artist)
            if !compatible { return false }
        }
        guard let hint = key.durationSeconds else { return true }
        guard let actual = seconds else { return key.artist != nil || dashArtistMatched }
        return abs(hint - actual) <= ((key.artist == nil && !dashArtistMatched) ? 3.5 : 10.0)
    }

    func score(_ key: OnlineLyricKey) -> Int {
        let delta: Double
        if let hint = key.durationSeconds, let actual = seconds {
            delta = abs(hint - actual)
        } else {
            delta = Double.greatestFiniteMagnitude
        }
        let titlePoints = neIdentity(title) == neIdentity(key.title) ? 10 : 0
        let albumPoints: Int = {
            guard let albumKey = key.album, !neIdentity(albumKey).isEmpty else { return 0 }
            return neIdentity(albumKey) == neIdentity(album) ? 12 : 0
        }()
        let durationPoints: Int
        if delta <= 2 { durationPoints = 16 }
        else if delta <= 5 { durationPoints = 10 }
        else if delta <= 10 { durationPoints = 5 }
        else { durationPoints = 0 }
        return titlePoints + albumPoints + durationPoints
    }
}

public func parseNetEaseSearchSelections(root: [String: Any], key: OnlineLyricKey) throws -> [String] {
    try decodeNetEaseCandidates(root: root, key: key).map(\.id)
}

func decodeNetEaseCandidates(root: [String: Any], key: OnlineLyricKey) throws -> [NetEaseSongCandidate] {
    guard let result = root["result"] as? [String: Any] else {
        throw NetEaseLyricError(.invalidResponse)
    }
    // NetEase /api/cloudsearch/pc returns `{"code":200,"result":{}}` (no `songs`, no `songCount`) on 0-hit overseas/Radio queries.
    guard let rows = result["songs"] as? [[String: Any]] else {
        return []
    }

    var decoded: [NetEaseSongCandidate] = []
    for row in rows.prefix(30) {
        let id = jsonStringOrNumber(row["id"])
        guard NetEaseLyricPatterns.validId.firstMatch(in: id, range: NSRange(id.startIndex..<id.endIndex, in: id)) != nil else {
            continue
        }
        let title = jsonString(row["name"])
        guard (1...512).contains(title.count) else { continue }
        guard let group = (row["artists"] as? [[String: Any]]) ?? (row["ar"] as? [[String: Any]]),
              (1...64).contains(group.count) else { continue }
        let artist = group.compactMap { item -> String? in
            let n = jsonString(item["name"])
            return (1...512).contains(n.count) ? n : nil
        }.joined(separator: " / ")
        guard !artist.isEmpty else { continue }
        let albumObj = (row["album"] as? [String: Any]) ?? (row["al"] as? [String: Any])
        let album = jsonString(albumObj?["name"])
        let ms = jsonDouble(row["duration"]).flatMap { $0 > 0 ? $0 : nil } ?? jsonDouble(row["dt"])
        if let ms, ms > 3_600_000 { continue }
        let seconds = ms.flatMap { $0 > 0 ? $0 / 1000.0 : nil }
        decoded.append(NetEaseSongCandidate(id: id, title: title, artist: artist, album: album, seconds: seconds))
    }

    if decoded.isEmpty {
        return []
    }

    var seenIds: Set<String> = []
    let matches = decoded.filter { $0.accepts(key) && seenIds.insert($0.id).inserted }
    if matches.isEmpty { return [] }

    // If local artist is blank, cluster by primary artist ("Avicii" & "Avicii, Audra Mae" merge into ONE cluster!).
    // Never falsely fail with AMBIGUOUS across multiple editions/credits of the same primary artist.
    if key.artist == nil {
        var clusters: [[NetEaseSongCandidate]] = []
        for cand in matches {
            if let idx = clusters.firstIndex(where: { sameArtistEntity($0[0].artist, cand.artist) }) {
                clusters[idx].append(cand)
            } else {
                clusters.append([cand])
            }
        }
        if clusters.count > 1 {
            // If one primary artist cluster clearly dominates (e.g. >= 2x hits of the second cluster), pick it!
            let sortedClusters = clusters.sorted { $0.count > $1.count }
            if sortedClusters[0].count >= 2 && sortedClusters[0].count >= sortedClusters[1].count * 2 {
                let winner = sortedClusters[0]
                return Array(winner.sorted { lhs, rhs in
                    let ls = lhs.score(key)
                    let rs = rhs.score(key)
                    if ls != rs { return ls > rs }
                    return abs((lhs.seconds ?? 0) - (key.durationSeconds ?? 0)) < abs((rhs.seconds ?? 0) - (key.durationSeconds ?? 0))
                }.prefix(3))
            }
            throw NetEaseLyricError(.ambiguous)
        }
    }

    return Array(matches.sorted { lhs, rhs in
        let ls = lhs.score(key)
        let rs = rhs.score(key)
        if ls != rs { return ls > rs }
        return abs((lhs.seconds ?? 0) - (key.durationSeconds ?? 0)) < abs((rhs.seconds ?? 0) - (key.durationSeconds ?? 0))
    }.prefix(3))
}

private func stripNetEaseJsonCreditLines(_ raw: String) -> String {
    raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }
        .joined(separator: "\n")
}

private func isNetEaseInstrumentalOnly(_ lines: [TimedLyric], plainLines: [String]) -> Bool {
    let texts: [String] = !lines.isEmpty ? lines.map(\.text) : plainLines
    let nonEmpty = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    guard !nonEmpty.isEmpty && nonEmpty.count <= 3 else { return false }
    let joined = nonEmpty.joined(separator: " ")
    return joined.contains("纯音乐") || joined.contains("请欣赏") || joined.lowercased().contains("pure music")
}

private func parseNetEaseTranslationLines(from root: [String: Any]) -> [TimedLyric] {
    let ytlrc = stripNetEaseJsonCreditLines(jsonString((root["ytlrc"] as? [String: Any])?["lyric"]))
    let tlyric = stripNetEaseJsonCreditLines(jsonString((root["tlyric"] as? [String: Any])?["lyric"]))
    let raw = !ytlrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ytlrc : tlyric
    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    return parseLrc(raw).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

public func parseNetEaseLyricsPayload(root: [String: Any], durationSeconds: Double?) throws -> DesktopNetEaseHit {
    let limit = Int64((durationSeconds ?? 3600.0) * 1000.0) + 15_000
    let transLines = parseNetEaseTranslationLines(from: root)

    let rawYrc = jsonString((root["yrc"] as? [String: Any])?["lyric"])
    let cleanYrc = stripNetEaseJsonCreditLines(rawYrc)
    var words = parsePlainYrc(cleanYrc, maxMs: limit)
    if words.isEmpty && !cleanYrc.isEmpty && durationSeconds != nil {
        words = parsePlainYrc(cleanYrc, maxMs: 3_600_000)
    }
    if !words.isEmpty {
        if isNetEaseInstrumentalOnly(words, plainLines: []) {
            return DesktopNetEaseHit(result: .unavailable(.instrumental))
        }
        let merged = transLines.isEmpty ? words : attachChineseTranslations(to: words, from: transLines)
        return DesktopNetEaseHit(result: .found(lines: merged), wordSynced: true)
    }

    let rawLrc = jsonString((root["lrc"] as? [String: Any])?["lyric"])
    if rawLrc.count > 96 * 1024 { throw NetEaseLyricError(.invalidResponse) }
    if !rawLrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let clean = stripNetEaseJsonCreditLines(rawLrc)
        if clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return DesktopNetEaseHit(result: .unavailable(.notFound))
        }
        let parsed = parseLocalLyricText(clean)
        var timed = Array(parsed.lines.filter { $0.startMs <= limit }.prefix(2_000))
        if timed.isEmpty && !parsed.lines.isEmpty {
            timed = Array(parsed.lines.prefix(2_000))
        }
        if !timed.isEmpty {
            if isNetEaseInstrumentalOnly(timed, plainLines: []) {
                return DesktopNetEaseHit(result: .unavailable(.instrumental))
            }
            let merged = transLines.isEmpty ? timed : attachChineseTranslations(to: timed, from: transLines)
            return DesktopNetEaseHit(
                result: .found(lines: merged),
                wordSynced: merged.hasWordTiming
            )
        }
        if !parsed.plainLines.isEmpty {
            if isNetEaseInstrumentalOnly([], plainLines: parsed.plainLines) {
                return DesktopNetEaseHit(result: .unavailable(.instrumental))
            }
            return DesktopNetEaseHit(result: .found(lines: [], plainLines: Array(parsed.plainLines.prefix(2_000))))
        }
        return DesktopNetEaseHit(result: .unavailable(.notFound))
    }

    if jsonBool(root["nolyric"]) { return DesktopNetEaseHit(result: .unavailable(.instrumental)) }
    if jsonBool(root["uncollected"]) { return DesktopNetEaseHit(result: .unavailable(.notFound)) }
    // Valid code=200 payload with empty lrc/yrc is simply "no lyrics available", never a parse error!
    return DesktopNetEaseHit(result: .unavailable(.notFound))
}

private struct NetEaseLyricError: Error {
    let issue: OnlineLyricIssue
    init(_ issue: OnlineLyricIssue) { self.issue = issue }
}

public actor DesktopNetEaseLyrics {
    public static let shared = DesktopNetEaseLyrics()

    private struct QueryKey: Hashable {
        let key: OnlineLyricKey
        let directId: String?
    }
    private struct CacheEntry {
        let hit: DesktopNetEaseHit
        let expiresAtMs: Int64
    }

    private let client: ChinaWeakNetworkClient
    private let spacingMs: Int64
    private var cache: [QueryKey: CacheEntry] = [:]
    private var cacheOrder: [QueryKey] = []
    private var retryAtMs: Int64?
    private var nextAtMs: Int64?

    public init(client: ChinaWeakNetworkClient = .shared, spacingMs: Int64 = 300) {
        self.client = client
        self.spacingMs = spacingMs
    }

    public func clear() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    public func clearNegativeCache() {
        let keysToDrop = cache.compactMap { (k, v) -> QueryKey? in
            if case .unavailable = v.hit.result { return k }
            return nil
        }
        for k in keysToDrop {
            cache.removeValue(forKey: k)
            cacheOrder.removeAll { $0 == k }
        }
    }

    public func get(_ key: OnlineLyricKey) async -> OnlineLyricResult {
        await lookup(key, providerTrackId: nil).result
    }

    public func byId(_ key: OnlineLyricKey, providerTrackId: String) async -> OnlineLyricResult {
        await lookup(key, providerTrackId: providerTrackId).result
    }

    public func lookup(_ key: OnlineLyricKey, providerTrackId: String? = nil) async -> DesktopNetEaseHit {
        if let pid = providerTrackId,
           NetEaseLyricPatterns.validId.firstMatch(in: pid, range: NSRange(pid.startIndex..<pid.endIndex, in: pid)) == nil {
            return DesktopNetEaseHit(result: .unavailable(.mismatch))
        }
        let queryKey = QueryKey(key: key, directId: providerTrackId)
        let now = monotonicMillis()
        if let entry = cache[queryKey], now < entry.expiresAtMs {
            return entry.hit
        }
        cache.removeValue(forKey: queryKey)

        let outcome: DesktopNetEaseHit
        do {
            if let pid = providerTrackId {
                outcome = try await fetch(id: pid, durationSeconds: key.durationSeconds)
            } else {
                outcome = try await find(key: key)
            }
        } catch is CancellationError {
            return DesktopNetEaseHit(result: .unavailable(.timeout))
        } catch _ where Task.isCancelled {
            return DesktopNetEaseHit(result: .unavailable(.timeout))
        } catch let e as NetEaseLyricError {
            outcome = DesktopNetEaseHit(result: .unavailable(e.issue))
        } catch WeakNetworkError.timeout {
            outcome = DesktopNetEaseHit(result: .unavailable(.timeout))
        } catch {
            outcome = DesktopNetEaseHit(result: .unavailable(.network))
        }

        let ttl: Int64
        switch outcome.result {
        case .found: ttl = 15 * 60_000
        case .unavailable(let issue): ttl = issue.isDefinitive ? 60_000 : 0
        }
        if ttl > 0 {
            cache[queryKey] = CacheEntry(hit: outcome, expiresAtMs: monotonicMillis() + ttl)
            cacheOrder.removeAll { $0 == queryKey }
            cacheOrder.append(queryKey)
            while cacheOrder.count > 16 {
                let oldest = cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        return outcome
    }

    public func searchCandidates(for key: OnlineLyricKey) async -> [OnlineLyricCandidate] {
        guard let candidates = try? await search(key: key) else { return [] }
        var out: [OnlineLyricCandidate] = []
        for cand in candidates.prefix(5) {
            if Task.isCancelled { break }
            guard let hit = try? await fetch(id: cand.id, durationSeconds: key.durationSeconds ?? cand.seconds),
                  case let .found(lines, plainLines, credit) = hit.result else { continue }
            out.append(OnlineLyricCandidate(
                id: "netease:\(cand.id)",
                title: cand.title,
                artist: cand.artist,
                album: cand.album,
                durationMs: Int64((cand.seconds ?? 0) * 1000.0),
                sourceName: "网易云音乐",
                lines: lines,
                plainLines: plainLines,
                credit: credit
            ))
        }
        return out
    }

    private func find(key: OnlineLyricKey) async throws -> DesktopNetEaseHit {
        var choices = try await search(key: key)
        let numbered = choices.isEmpty ? key.withoutTrackNumber() : nil
        if let numbered { choices = try await search(key: numbered) }
        if choices.isEmpty, let unbracketed = (numbered ?? key).withoutDecorativeBrackets() {
            choices = try await search(key: unbracketed)
        }
        if choices.isEmpty { return DesktopNetEaseHit(result: .unavailable(.notFound)) }

        var best: DesktopNetEaseHit?
        var firstError: Error?
        for cand in choices {
            try Task.checkCancellation()
            let hasFoundLyrics: Bool = {
                if case .found = best?.result { return true }
                return false
            }()
            // Cap candidate 2/3 fetches to 2s once synced lyrics are already in hand (matches DesktopNetEaseLyrics.kt).
            let budget = hasFoundLyrics
                ? NetworkTimeoutBudget(connectMillis: 1_000, readMillis: 1_500, totalMillis: 2_000)
                : .lyrics
            do {
                let hit = try await fetch(id: cand.id, durationSeconds: key.durationSeconds ?? cand.seconds, timeout: budget)
                if hit.wordSynced { return hit }
                if case let .found(lines, _, _) = hit.result {
                    if let prev = best, case let .found(prevLines, _, _) = prev.result {
                        if prevLines.isEmpty && !lines.isEmpty { best = hit }
                    } else {
                        best = hit
                    }
                } else if best == nil {
                    best = hit
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let e as NetEaseLyricError where e.issue == .throttled || e.issue == .accessDenied {
                if let best, case .found = best.result { return best }
                throw e
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if let best { return best }
        if let firstError { throw firstError }
        return DesktopNetEaseHit(result: .unavailable(.notFound))
    }

    private func search(key: OnlineLyricKey) async throws -> [NetEaseSongCandidate] {
        guard let sanitized = OnlineLyricKey.from(title: key.title, artist: key.artist ?? "", album: "", durationMs: 0) else {
            throw NetEaseLyricError(.mismatch)
        }
        let query = [sanitized.title, sanitized.artist].compactMap { $0 }.joined(separator: " ")
        let encoded = urlEncodeQueryComponent(query)
        let root = try await readJSON(path: "/api/cloudsearch/pc?s=\(encoded)&type=1&limit=30&offset=0")
        return try decodeNetEaseCandidates(root: root, key: key)
    }

    private func fetch(id: String, durationSeconds: Double?, timeout: NetworkTimeoutBudget = .lyrics) async throws -> DesktopNetEaseHit {
        let v1Root = try await readJSON(path: "/api/song/lyric/v1?id=\(id)&cp=false&tv=-1&lv=-1&rv=-1&kv=-1&yv=-1&ytv=-1&yrv=-1", timeout: timeout)
        let v1Hit = try parseNetEaseLyricsPayload(root: v1Root, durationSeconds: durationSeconds)
        if case .found = v1Hit.result {
            return v1Hit
        }
        if case .unavailable(.instrumental) = v1Hit.result {
            return v1Hit
        }
        // Fallback to classic /api/song/lyric?os=pc endpoint when /v1 returns empty.
        if !Task.isCancelled,
           let legacyRoot = try? await readJSON(path: "/api/song/lyric?os=pc&id=\(id)&lv=-1&kv=-1&tv=-1&yv=-1&rv=-1", timeout: NetworkTimeoutBudget(connectMillis: 1_200, readMillis: 1_800, totalMillis: 2_500)),
           let legacyHit = try? parseNetEaseLyricsPayload(root: legacyRoot, durationSeconds: durationSeconds),
           case .found = legacyHit.result {
            return legacyHit
        }
        return v1Hit
    }

    private func readJSON(path: String, timeout: NetworkTimeoutBudget = .lyrics) async throws -> [String: Any] {
        let now = monotonicMillis()
        if let retryAtMs, retryAtMs > now { throw NetEaseLyricError(.throttled) }
        if let nextAtMs, nextAtMs > now {
            try await Task.sleep(nanoseconds: UInt64(nextAtMs - now) * 1_000_000)
        }
        try Task.checkCancellation()
        defer { nextAtMs = monotonicMillis() + min(max(spacingMs, 0), 2_000) }

        guard let url = URL(string: "https://music.163.com\(path)") else {
            throw NetEaseLyricError(.invalidResponse)
        }
        let response = try await client.get(
            url: url,
            headers: [
                "Accept": "application/json",
                "Referer": "https://music.163.com/"
            ],
            timeout: timeout,
            maxBytes: 512 * 1024,
            maxRetries: 0
        )
        if response.status == 429 || response.status == 503 {
            let wait = parseRetryAfterMilliseconds(response.retryAfter) ?? 60_000
            retryAtMs = monotonicMillis() + min(wait, 3_600_000)
            throw NetEaseLyricError(.throttled)
        }
        if response.status == 401 || response.status == 403 { throw NetEaseLyricError(.accessDenied) }
        if response.status == 404 { throw NetEaseLyricError(.notFound) }
        if response.status != 200 { throw NetEaseLyricError(.provider) }
        guard let root = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
            throw NetEaseLyricError(.invalidResponse)
        }
        let code = jsonInt(root["code"], default: -1)
        if code == 200 { return root }
        if code == 429 || code == 503 {
            retryAtMs = monotonicMillis() + 60_000
            throw NetEaseLyricError(.throttled)
        }
        if code == -1 { throw NetEaseLyricError(.invalidResponse) }
        throw NetEaseLyricError(.provider)
    }
}
