import CoreFoundation
import Foundation

// MARK: - Monotonic O(L + T) Chinese Translation Backfill (±1.35s Alignment)

/// Returns `true` when `lines` are predominantly non-Chinese foreign lyrics (`>= 24` Latin/Kana/Hangul chars,
/// `< 25%` Han characters) and have not yet received Chinese translations.
public func needsChineseTranslationBackfill(_ lines: [TimedLyric]) -> Bool {
    guard !lines.isEmpty else { return false }
    let alreadyTranslated = lines.filter { !($0.translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }.count
    if alreadyTranslated >= max(2, lines.count / 4) {
        return false
    }
    var hanCount = 0
    var foreignCount = 0
    for line in lines {
        for scalar in line.text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0xF900...0xFAFF).contains(v) {
                hanCount += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
                || (0x00C0...0x024F).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v) {
                foreignCount += 1
            }
        }
    }
    let total = hanCount + foreignCount
    guard foreignCount >= 24, total > 0 else { return false }
    return (Double(hanCount) / Double(total)) < 0.25
}

/// Cleans common QQ/TME/NetEase copyright boilerplate and placeholder `"//"` lines out of translation tracks.
public func cleanChineseTranslationLine(_ raw: String) -> String? {
    let trimmed = htmlDecodeMinimal(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != "//", trimmed != "-", trimmed != "..." else { return nil }
    if trimmed.contains("QQ音乐享有本翻译作品的著作权") ||
        trimmed.contains("TME享有本翻译作品的著作权") ||
        trimmed.contains("腾讯音乐享有本翻译作品的著作权") ||
        trimmed.contains("网易云音乐享有本翻译作品的著作权") {
        return nil
    }
    return trimmed
}

/// Attaches Chinese translations from `translationLines` onto `lines` in O(L + T) time using monotonic
/// two-pointer timestamp matching within `±maxDeltaMs` (default `1,350ms`). Preserves all word timings on `lines`.
public func attachChineseTranslations(
    to lines: [TimedLyric],
    from translationLines: [TimedLyric],
    maxDeltaMs: Int64 = 1_350
) -> [TimedLyric] {
    guard !lines.isEmpty, !translationLines.isEmpty else { return lines }
    let cleanedTrans: [(startMs: Int64, text: String)] = translationLines
        .compactMap { row -> (Int64, String)? in
            guard let clean = cleanChineseTranslationLine(row.text) else { return nil }
            return (row.startMs, clean)
        }
        .sorted { $0.0 < $1.0 }
    guard !cleanedTrans.isEmpty else { return lines }

    var out: [TimedLyric] = []
    out.reserveCapacity(lines.count)
    var tIdx = 0

    for line in lines {
        var copy = line
        if !(copy.translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            out.append(copy)
            continue
        }
        let target = line.startMs
        while tIdx + 1 < cleanedTrans.count && cleanedTrans[tIdx + 1].startMs <= target {
            tIdx += 1
        }

        var bestIdx: Int?
        var bestDelta = maxDeltaMs + 1
        for candidateIdx in [tIdx - 1, tIdx, tIdx + 1] where candidateIdx >= 0 && candidateIdx < cleanedTrans.count {
            let delta = abs(cleanedTrans[candidateIdx].startMs - target)
            if delta <= maxDeltaMs && delta < bestDelta {
                bestDelta = delta
                bestIdx = candidateIdx
            }
        }
        if let bestIdx {
            copy.translation = cleanedTrans[bestIdx].text
        }
        out.append(copy)
    }
    return out
}

/// Extracts a `(startMs, translation)` track from any `TimedLyric` array that already carries `.translation` (e.g. NetEase `tlyric` or QQ `trans`).
public func extractTranslationLines(from lines: [TimedLyric]) -> [TimedLyric] {
    lines.compactMap { line -> TimedLyric? in
        guard let tr = line.translation, let clean = cleanChineseTranslationLine(tr) else { return nil }
        return TimedLyric(startMs: line.startMs, text: clean)
    }
}

// MARK: - Shared China JSONP / GB18030 / HTML Entity Decoders

public func decodeChinaJSONData(_ data: Data) -> Any? {
    guard !data.isEmpty else { return nil }
    if let obj = try? JSONSerialization.jsonObject(with: data) {
        return obj
    }
    let text: String?
    if let utf8 = String(data: data, encoding: .utf8) {
        text = utf8
    } else {
        let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let gbEnc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
        text = String(data: data, encoding: gbEnc)
    }
    guard var raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    // Strip JSONP wrapper such as `MusicJsonCallback({...})` or `callback({...});`
    if !raw.hasPrefix("{") && !raw.hasPrefix("[") {
        if let open = raw.firstIndex(of: "("), let close = raw.lastIndex(of: ")"), open < close {
            raw = String(raw[raw.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    guard let cleanedData = raw.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: cleanedData)
}

public func decodeQQHtmlEntities(_ value: String) -> String {
    htmlDecodeMinimal(value)
        .replacingOccurrences(of: "&#10;", with: "\n")
        .replacingOccurrences(of: "&#13;", with: "\r")
        .replacingOccurrences(of: "&#32;", with: " ")
        .replacingOccurrences(of: "&#40;", with: "(")
        .replacingOccurrences(of: "&#41;", with: ")")
        .replacingOccurrences(of: "&#45;", with: "-")
        .replacingOccurrences(of: "&#58;", with: ":")
        .replacingOccurrences(of: "&nbsp;", with: " ")
}

// MARK: - QQ Public Plain LRC Pure Parser (Zero Proprietary Keys)

public func parseQQPublicLyricResponse(data: Data) -> OnlineLyricResult {
    guard let root = decodeChinaJSONData(data) as? [String: Any] else {
        return .unavailable(.invalidResponse)
    }
    let retcode = jsonInt(root["retcode"], default: 0)
    let code = jsonInt(root["code"], default: 0)

    let rawLyric = decodeQQHtmlEntities(jsonString(root["lyric"]))
    let rawTrans = decodeQQHtmlEntities(jsonString(root["trans"]))

    if rawLyric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        // Non-zero retcode/code (e.g. -1310 Referer block) is a provider error, NEVER definitive .notFound.
        if retcode != 0 || code != 0 {
            return .unavailable(.provider)
        }
        return .unavailable(.notFound)
    }

    let parsedMain = parseLocalLyricText(rawLyric)
    let nonEmptyMain = parsedMain.lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    if nonEmptyMain.isEmpty {
        let joined = parsedMain.plainLines.joined(separator: " ")
        if joined.contains("纯音乐") || joined.contains("没有填词") {
            return .unavailable(.instrumental)
        }
        return parsedMain.plainLines.isEmpty ? .unavailable(.notFound) : .found(lines: [], plainLines: parsedMain.plainLines)
    }
    if nonEmptyMain.count <= 2 {
        let joined = nonEmptyMain.map(\.text).joined(separator: " ")
        if joined.contains("纯音乐") || joined.contains("没有填词") {
            return .unavailable(.instrumental)
        }
    }

    let transLines = parseLrc(rawTrans)
    let merged = transLines.isEmpty ? nonEmptyMain : attachChineseTranslations(to: nonEmptyMain, from: transLines)
    return .found(lines: merged)
}

// MARK: - Kugou Public Plain LRC Pure Parser (Zero Proprietary Keys)

public struct KugouLyricCandidate: Equatable, Sendable {
    public let id: String
    public let accesskey: String
    public let durationMs: Int64
    public let song: String
    public let singer: String

    public init(id: String, accesskey: String, durationMs: Int64, song: String = "", singer: String = "") {
        self.id = id
        self.accesskey = accesskey
        self.durationMs = durationMs
        self.song = song
        self.singer = singer
    }
}

public func parseKugouLyricSearchCandidates(data: Data) -> [KugouLyricCandidate] {
    guard let root = decodeChinaJSONData(data) as? [String: Any],
          let candidates = root["candidates"] as? [[String: Any]] else {
        return []
    }
    var out: [KugouLyricCandidate] = []
    for row in candidates.prefix(8) {
        let id = jsonStringOrNumber(row["id"])
        let accesskey = jsonString(row["accesskey"])
        let durationMs = max(0, jsonInt64(row["duration"]))
        let song = jsonString(row["song"])
        let singer = jsonString(row["singer"])
        guard !id.isEmpty, !accesskey.isEmpty else { continue }
        out.append(KugouLyricCandidate(id: id, accesskey: accesskey, durationMs: durationMs, song: song, singer: singer))
    }
    return out
}

public func parseKugouPublicLrcDownloadResponse(data: Data) -> OnlineLyricResult {
    guard let root = decodeChinaJSONData(data) as? [String: Any] else {
        return .unavailable(.invalidResponse)
    }
    let contentB64 = jsonString(root["content"])
    guard !contentB64.isEmpty, contentB64.count <= 512 * 1024 else {
        return .unavailable(.notFound)
    }
    guard let decodedData = Data(base64Encoded: contentB64, options: .ignoreUnknownCharacters),
          decodedData.count <= maxLyricBytes else {
        return .unavailable(.invalidResponse)
    }
    let parsed = decodeLocalLyricText(decodedData)
    let timed = parsed.lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    if !timed.isEmpty {
        return .found(lines: timed)
    }
    if !parsed.plainLines.isEmpty {
        return .found(lines: [], plainLines: parsed.plainLines)
    }
    return .unavailable(.notFound)
}

// MARK: - ChinaPublicLrcLyrics Actor (QQ Public LRC + Kugou Public LRC)

public actor ChinaPublicLrcLyrics {
    public static let shared = ChinaPublicLrcLyrics()

    private static let qqLyricHeaders: [String: String] = [
        "Referer": "https://y.qq.com/",
        "Origin": "https://y.qq.com",
        "Accept": "application/json, text/plain, */*",
        "User-Agent": DirectChinaProviders.desktopUserAgent
    ]
    private static let kugouLyricHeaders: [String: String] = [
        "Referer": "https://m.kugou.com/",
        "Accept": "application/json, text/plain, */*",
        "User-Agent": DirectChinaProviders.desktopUserAgent
    ]

    private struct CacheEntry {
        let result: OnlineLyricResult
        let expiresAtMs: Int64
    }

    private let client: ChinaWeakNetworkClient
    private let directProviders: DirectChinaProviders
    private var cache: [OnlineLyricKey: CacheEntry] = [:]
    private var cacheOrder: [OnlineLyricKey] = []

    public init(
        client: ChinaWeakNetworkClient = .shared,
        directProviders: DirectChinaProviders = .shared
    ) {
        self.client = client
        self.directProviders = directProviders
    }

    public func clearNegativeCache() {
        let keysToDrop = cache.compactMap { (k, v) -> OnlineLyricKey? in
            if case .unavailable = v.result { return k }
            return nil
        }
        for k in keysToDrop {
            cache.removeValue(forKey: k)
            cacheOrder.removeAll { $0 == k }
        }
    }

    public func get(_ key: OnlineLyricKey, qqSongMid: String? = nil) async -> OnlineLyricResult {
        guard OnlineMaterialsPolicy.isEnabled() else { return .unavailable(.accessDenied) }
        if Task.isCancelled { return .unavailable(.timeout) }

        let now = monotonicMillis()
        if let cached = cache[key], now < cached.expiresAtMs {
            return cached.result
        }
        cache.removeValue(forKey: key)

        // Race QQ Public Plain LRC and Kugou Public Plain LRC concurrently; prefer whichever carries Chinese translations.
        let result: OnlineLyricResult = await withTaskGroup(of: (String, OnlineLyricResult).self) { group in
            group.addTask { [self] in
                ("qq", await self.lookupQQPublicLrc(key: key, directSongMid: qqSongMid))
            }
            group.addTask { [self] in
                ("kugou", await self.lookupKugouPublicLrc(key: key))
            }

            var bestFound: OnlineLyricResult?
            var fallbackFailure: OnlineLyricResult?
            for await (_, outcome) in group {
                switch outcome {
                case .found(let lines, _, _):
                    let hasTrans = lines.contains { !($0.translation?.isEmpty ?? true) }
                    if hasTrans {
                        group.cancelAll()
                        return outcome
                    }
                    if bestFound == nil {
                        bestFound = outcome
                    }
                case .unavailable(let issue):
                    if fallbackFailure == nil || !issue.isDefinitive {
                        fallbackFailure = outcome
                    }
                }
            }
            return bestFound ?? fallbackFailure ?? .unavailable(.notFound)
        }

        if Task.isCancelled { return .unavailable(.timeout) }

        let ttl: Int64
        switch result {
        case .found: ttl = 15 * 60_000
        case .unavailable(let issue): ttl = issue.isDefinitive ? 3 * 60_000 : 0
        }
        if ttl > 0 {
            cache[key] = CacheEntry(result: result, expiresAtMs: monotonicMillis() + ttl)
            cacheOrder.removeAll { $0 == key }
            cacheOrder.append(key)
            while cacheOrder.count > 32 {
                let oldest = cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        return result
    }

    public func searchCandidates(for key: OnlineLyricKey, qqSongMid: String? = nil) async -> [OnlineLyricCandidate] {
        guard OnlineMaterialsPolicy.isEnabled() else { return [] }
        async let qqHit = lookupQQPublicLrc(key: key, directSongMid: qqSongMid)
        async let kgHit = lookupKugouPublicLrc(key: key)
        var out: [OnlineLyricCandidate] = []
        if case let .found(lines, plainLines, credit) = await qqHit, !lines.isEmpty || !plainLines.isEmpty {
            out.append(OnlineLyricCandidate(
                id: "qq-lrc:\(key.title):\(key.artist ?? "")",
                title: key.title,
                artist: key.artist ?? "",
                album: key.album ?? "",
                durationMs: Int64((key.durationSeconds ?? 0) * 1000.0),
                sourceName: "QQ 音乐 LRC",
                lines: lines,
                plainLines: plainLines,
                credit: credit
            ))
        }
        if case let .found(lines, plainLines, credit) = await kgHit, !lines.isEmpty || !plainLines.isEmpty {
            out.append(OnlineLyricCandidate(
                id: "kugou-lrc:\(key.title):\(key.artist ?? "")",
                title: key.title,
                artist: key.artist ?? "",
                album: key.album ?? "",
                durationMs: Int64((key.durationSeconds ?? 0) * 1000.0),
                sourceName: "酷狗 LRC",
                lines: lines,
                plainLines: plainLines,
                credit: credit
            ))
        }
        return out
    }

    // MARK: - QQ Public LRC

    private func lookupQQPublicLrc(key: OnlineLyricKey, directSongMid: String?) async -> OnlineLyricResult {
        if Task.isCancelled { return .unavailable(.timeout) }
        if let mid = directSongMid?.trimmingCharacters(in: .whitespacesAndNewlines),
           mid.range(of: #"^[A-Za-z0-9]{8,32}$"#, options: .regularExpression) != nil {
            let direct = await fetchQQPublicLrc(songMid: mid)
            if case .found = direct { return direct }
        }

        let query = buildCleanSearchQuery(for: key)
        guard !query.isEmpty else { return .unavailable(.notFound) }
        let hits = await directProviders.search(provider: "qq", query: query, timeout: .directChinaAPI)
        guard !hits.isEmpty else { return .unavailable(.notFound) }

        let matched = filterMatchedChinaTracks(hits, for: key)
        guard !matched.isEmpty else { return .unavailable(.notFound) }

        var lastUnavailable: OnlineLyricResult = .unavailable(.notFound)
        for cand in matched.prefix(2) {
            if Task.isCancelled { return .unavailable(.timeout) }
            let res = await fetchQQPublicLrc(songMid: cand.id)
            if case .found = res { return res }
            lastUnavailable = res
        }
        return lastUnavailable
    }

    private func fetchQQPublicLrc(songMid: String) async -> OnlineLyricResult {
        guard let url = URL(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(urlEncodeQueryComponent(songMid))&format=json&nobase64=1&trans=1") else {
            return .unavailable(.invalidResponse)
        }
        do {
            let response = try await client.get(
                url: url,
                headers: Self.qqLyricHeaders,
                timeout: .directChinaAPI,
                maxBytes: 512 * 1024,
                maxRetries: 0
            )
            guard (200...299).contains(response.status) else {
                return .unavailable(response.status == 429 ? .throttled : .provider)
            }
            return parseQQPublicLyricResponse(data: response.data)
        } catch is CancellationError {
            return .unavailable(.timeout)
        } catch WeakNetworkError.timeout {
            return .unavailable(.timeout)
        } catch {
            return .unavailable(.network)
        }
    }

    // MARK: - Kugou Public LRC

    private func lookupKugouPublicLrc(key: OnlineLyricKey) async -> OnlineLyricResult {
        if Task.isCancelled { return .unavailable(.timeout) }
        let query = buildCleanSearchQuery(for: key)
        guard !query.isEmpty else { return .unavailable(.notFound) }

        let hits = await directProviders.search(provider: "kugou", query: query, timeout: .directChinaAPI)
        let matched = filterMatchedChinaTracks(hits, for: key)

        let searchURL: URL?
        if let best = matched.first {
            let dur = best.durationMs > 0 ? best.durationMs : Int64((key.durationSeconds ?? 0) * 1000.0)
            searchURL = URL(string: "https://krcs.kugou.com/search?ver=1&man=yes&client=mobi&keyword=\(urlEncodeQueryComponent(query))&duration=\(max(0, dur))&hash=\(urlEncodeQueryComponent(best.id))")
        } else {
            let dur = Int64((key.durationSeconds ?? 0) * 1000.0)
            searchURL = URL(string: "https://krcs.kugou.com/search?ver=1&man=yes&client=mobi&keyword=\(urlEncodeQueryComponent(query))&duration=\(max(0, dur))")
        }
        guard let searchURL else { return .unavailable(.invalidResponse) }

        do {
            let searchResp = try await client.get(
                url: searchURL,
                headers: Self.kugouLyricHeaders,
                timeout: .directChinaAPI,
                maxBytes: 512 * 1024,
                maxRetries: 0
            )
            guard (200...299).contains(searchResp.status) else {
                return .unavailable(.provider)
            }
            let candidates = parseKugouLyricSearchCandidates(data: searchResp.data)
            guard !candidates.isEmpty else { return .unavailable(.notFound) }

            let expectedMs = key.durationSeconds.map { Int64($0 * 1000.0) }
            let baseKey = key.withoutTrackNumber() ?? key
            let targetTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(baseKey.title))
            let hasVerifiedHash = !matched.isEmpty

            let filtered = candidates.filter { cand in
                if let expectedMs, expectedMs > 0, cand.durationMs > 0, abs(cand.durationMs - expectedMs) > 15_000 {
                    return false
                }
                if !hasVerifiedHash {
                    let candTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(cand.song))
                    guard !candTitle.isEmpty, candTitle == targetTitle else { return false }
                    if let artist = baseKey.artist {
                        guard !cand.singer.isEmpty, sameArtistEntity(artist, cand.singer) else { return false }
                    }
                }
                return true
            }
            guard let top = filtered.first else {
                return .unavailable(.notFound)
            }
            guard let downloadURL = URL(string: "https://lyrics.kugou.com/download?ver=1&client=pc&id=\(urlEncodeQueryComponent(top.id))&accesskey=\(urlEncodeQueryComponent(top.accesskey))&fmt=lrc&charset=utf8") else {
                return .unavailable(.invalidResponse)
            }
            let dlResp = try await client.get(
                url: downloadURL,
                headers: Self.kugouLyricHeaders,
                timeout: .directChinaAPI,
                maxBytes: 512 * 1024,
                maxRetries: 0
            )
            guard (200...299).contains(dlResp.status) else {
                return .unavailable(.provider)
            }
            return parseKugouPublicLrcDownloadResponse(data: dlResp.data)
        } catch is CancellationError {
            return .unavailable(.timeout)
        } catch WeakNetworkError.timeout {
            return .unavailable(.timeout)
        } catch {
            return .unavailable(.network)
        }
    }

    // MARK: - Matching Helpers

    private func buildCleanSearchQuery(for key: OnlineLyricKey) -> String {
        let baseKey = key.withoutTrackNumber() ?? key
        let cleanTitle = stripTitleBracketsAndSuffixes(baseKey.title)
        let titlePart = cleanTitle.isEmpty ? baseKey.title : cleanTitle
        return [titlePart, primaryArtistHint(baseKey.artist)]
            .compactMap { $0 }
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func filterMatchedChinaTracks(_ hits: [DirectChinaTrack], for key: OnlineLyricKey) -> [DirectChinaTrack] {
        let baseKey = key.withoutTrackNumber() ?? key
        let targetTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(baseKey.title))
        guard !targetTitle.isEmpty else { return [] }
        let localWantsCover = isCoverOrTributeNoise(title: baseKey.title, album: baseKey.album ?? "", artist: baseKey.artist ?? "")
        let expectedMs = key.durationSeconds.map { Int64($0 * 1000.0) }

        return hits.filter { hit in
            if !localWantsCover && isCoverOrTributeNoise(title: hit.title, album: hit.album, artist: hit.artist) {
                return false
            }
            let hitTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(hit.title))
            guard hitTitle == targetTitle else { return false }
            if let artist = baseKey.artist, !sameArtistEntity(artist, hit.artist) {
                return false
            }
            if let expectedMs, expectedMs > 0, hit.durationMs > 0, abs(hit.durationMs - expectedMs) > 12_000 {
                return false
            }
            return true
        }
    }
}
