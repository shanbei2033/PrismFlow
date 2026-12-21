import Foundation

// MARK: - Keyless Public Apple Music / iTunes Catalog Identity & Cross-Storefront Localization Service
// Strictly Tier-1 public/keyless (itunes.apple.com/search & /lookup — ZERO MusicKit/StoreKit entitlements or keys).
// Powers:
//   1. Multi-storefront Apple Music storeId resolution (HK+US / US+HK race, TW/CN fallback if score < 82)
//      feeding AMLL API, AMLL Static DB, LunaBeat TTML Hub, and Zennmn am-lyrics.
//   2. Cross-storefront Simplified Chinese localization (/lookup?id=...&country=cn&lang=zh_cn + hk)
//      so English/romanized tracks match Chinese TTML & NetEase/QQ lyrics cleanly.
//   3. 1200x1200bb.jpg HD artwork upgrade & optional Apple Music catalog playback fallback (`applemusic://track/<id>`).

public struct AppleMusicCatalogIdentity: Equatable, Sendable {
    public let appleMusicIds: [String]
    public let title: String
    public let artist: String
    public let album: String
    public let storefront: String
    public let durationMs: Int64
    public let hdArtworkUrl: String?
    public let localizedTitle: String?
    public let localizedArtist: String?
    public let localizedAlbum: String?

    public var primaryStoreId: String? { appleMusicIds.first }

    public init(
        appleMusicIds: [String],
        title: String = "",
        artist: String = "",
        album: String = "",
        storefront: String = "",
        durationMs: Int64 = 0,
        hdArtworkUrl: String? = nil,
        localizedTitle: String? = nil,
        localizedArtist: String? = nil,
        localizedAlbum: String? = nil
    ) {
        self.appleMusicIds = appleMusicIds
        self.title = title
        self.artist = artist
        self.album = album
        self.storefront = storefront
        self.durationMs = durationMs
        self.hdArtworkUrl = hdArtworkUrl
        self.localizedTitle = localizedTitle
        self.localizedArtist = localizedArtist
        self.localizedAlbum = localizedAlbum
    }

    /// Returns a simplified Chinese `OnlineLyricKey` when cross-storefront localization discovered a
    /// distinct Chinese title or artist compared to `original`.
    public func localizedLyricKey(comparedTo original: OnlineLyricKey) -> OnlineLyricKey? {
        let locTitle = foldChineseToSimplified(localizedTitle ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
        let locArtist = foldChineseToSimplified(localizedArtist ?? artist).trimmingCharacters(in: .whitespacesAndNewlines)
        let locAlbum = foldChineseToSimplified(localizedAlbum ?? album).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !locTitle.isEmpty else { return nil }
        let origTitleTrimmed = original.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let origArtistTrimmed = original.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleScriptConverted = foldChineseToSimplified(origTitleTrimmed) != origTitleTrimmed && locTitle != origTitleTrimmed
        let artistScriptConverted = !origArtistTrimmed.isEmpty && !locArtist.isEmpty
            && foldChineseToSimplified(origArtistTrimmed) != origArtistTrimmed
            && locArtist != origArtistTrimmed
        let titleDiffers = titleScriptConverted || appleMusicNormalize(locTitle) != appleMusicNormalize(origTitleTrimmed)
        let artistDiffers = artistScriptConverted || (!locArtist.isEmpty && (
            original.artist == nil || appleMusicNormalize(locArtist) != appleMusicNormalize(origArtistTrimmed)
        ))
        guard titleDiffers || artistDiffers else { return nil }
        return OnlineLyricKey(
            title: locTitle,
            artist: locArtist.isEmpty ? original.artist : locArtist,
            album: locAlbum.isEmpty ? original.album : locAlbum,
            durationSeconds: original.durationSeconds ?? (durationMs > 0 ? Double(durationMs) / 1000.0 : nil)
        )
    }
}

// MARK: - GlowMusic-Parity 37-Tag Edition Guard, Traditional->Simplified Folding & Fuzzy Catalog Scorer

private enum AppleMusicMatcherPatterns {
    static let bracketVersion = try! NSRegularExpression(
        pattern: #"[（(\[][^）)\]]*?(?:live|remaster|版|伴奏|纯音乐|翻唱)[^）)\]]*?[）)\]]"#,
        options: .caseInsensitive
    )
    static let nonAlnum = try! NSRegularExpression(pattern: #"[^\p{L}\p{N}]"#)
    static let parens = try! NSRegularExpression(pattern: #"\s*[（(][^）)]*[）)]\s*"#)
    static let squareBrackets = try! NSRegularExpression(pattern: #"\s*[【\[].*?[】\]]\s*"#)
    static let trailingFeat = try! NSRegularExpression(
        pattern: #"\s*(?:-|/)?\s*(?:feat\.?|ft\.?|with)\s+.+$"#,
        options: .caseInsensitive
    )
    static let artistSplit = try! NSRegularExpression(
        pattern: #"\s+(?:feat\.?|ft\.?|featuring|with|x)\s+|[、,;/\\&]"#,
        options: .caseInsensitive
    )
    static let liveCjk = try! NSRegularExpression(pattern: #"现场|演唱会|音乐节|ライヴ|ライブ"#)
    static let instCjk = try! NSRegularExpression(pattern: #"伴奏|纯音乐|純音楽|纯伴奏"#)
    static let remixCjk = try! NSRegularExpression(pattern: #"混音|リミックス"#)
    static let acousticCjk = try! NSRegularExpression(pattern: #"不插电|アコースティック"#)
    static let coverCjk = try! NSRegularExpression(pattern: #"翻唱|翻奏"#)
    static let altCjk = try! NSRegularExpression(pattern: #"加速|加快|降调|慢速|片段|串烧|铃声|纯享"#)

    static let timingShiftEditionTags: [String] = [
        "live", "现场", "演唱会", "音乐节", "concert", "remix", "伴奏",
        "instrumental", "karaoke", "off vocal", "less vocal", "backing track",
        "cover", "翻唱", "acoustic", "unplugged", "demo", "radio edit",
        "extended", "tv size", "tv-size", "tv ver", "short ver", "movie ver",
        "sped up", "slowed", "加快", "慢速", "dj版", "dj ", "nightcore",
        "1.2x", "0.8x", "片段", "串烧", "铃声", "纯享"
    ]
}

public func appleMusicNormalize(_ value: String) -> String {
    let simp = foldChineseToSimplified(value)
        .precomposedStringWithCompatibilityMapping
        .lowercased()
    let r1 = NSRange(simp.startIndex..<simp.endIndex, in: simp)
    let stripped = AppleMusicMatcherPatterns.bracketVersion.stringByReplacingMatches(in: simp, range: r1, withTemplate: "")
    let r2 = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
    return AppleMusicMatcherPatterns.nonAlnum.stringByReplacingMatches(in: stripped, range: r2, withTemplate: "")
}

public func appleMusicCoreTitle(_ value: String) -> String {
    var out = value
    let r1 = NSRange(out.startIndex..<out.endIndex, in: out)
    out = AppleMusicMatcherPatterns.parens.stringByReplacingMatches(in: out, range: r1, withTemplate: " ")
    let r2 = NSRange(out.startIndex..<out.endIndex, in: out)
    out = AppleMusicMatcherPatterns.squareBrackets.stringByReplacingMatches(in: out, range: r2, withTemplate: " ")
    let r3 = NSRange(out.startIndex..<out.endIndex, in: out)
    out = AppleMusicMatcherPatterns.trailingFeat.stringByReplacingMatches(in: out, range: r3, withTemplate: " ")
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func isAsciiAlphaNum(_ ch: Character) -> Bool {
    guard let v = ch.asciiValue else { return false }
    return (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v)
}

public func appleMusicContainsEditionKeyword(_ haystackLower: String, _ keyword: String) -> Bool {
    guard !haystackLower.isEmpty, !keyword.isEmpty else { return false }
    let hay = Array(haystackLower)
    let needle = Array(keyword)
    guard hay.count >= needle.count else { return false }

    let checkLeft = isAsciiAlphaNum(needle[0])
    let checkRight = isAsciiAlphaNum(needle[needle.count - 1])

    var start = 0
    while start <= hay.count - needle.count {
        var matched = true
        for k in 0..<needle.count where hay[start + k] != needle[k] {
            matched = false
            break
        }
        if matched {
            let end = start + needle.count
            let leftOk = !checkLeft || start == 0 || !isAsciiAlphaNum(hay[start - 1])
            if leftOk {
                var rightOk = false
                if !checkRight || end == hay.count || !isAsciiAlphaNum(hay[end]) {
                    rightOk = true
                } else if keyword == "remaster", end + 2 <= hay.count, hay[end] == "e", hay[end + 1] == "d" {
                    rightOk = (end + 2 == hay.count) || !isAsciiAlphaNum(hay[end + 2])
                } else if keyword.hasSuffix(" ver"), end + 4 <= hay.count,
                          hay[end] == "s", hay[end + 1] == "i", hay[end + 2] == "o", hay[end + 3] == "n" {
                    rightOk = (end + 4 == hay.count) || !isAsciiAlphaNum(hay[end + 4])
                }
                if rightOk { return true }
            }
        }
        start += 1
    }
    return false
}

public func appleMusicVersionTags(_ value: String) -> Set<String> {
    let norm = foldChineseToSimplified(value)
        .precomposedStringWithCompatibilityMapping
        .lowercased()
    let fullRange = NSRange(norm.startIndex..<norm.endIndex, in: norm)
    var tags = Set<String>()
    if appleMusicContainsEditionKeyword(norm, "live") || appleMusicContainsEditionKeyword(norm, "concert")
        || AppleMusicMatcherPatterns.liveCjk.firstMatch(in: norm, range: fullRange) != nil {
        tags.insert("live")
    }
    if appleMusicContainsEditionKeyword(norm, "instrumental") || appleMusicContainsEditionKeyword(norm, "off vocal")
        || appleMusicContainsEditionKeyword(norm, "less vocal") || appleMusicContainsEditionKeyword(norm, "backing track")
        || AppleMusicMatcherPatterns.instCjk.firstMatch(in: norm, range: fullRange) != nil {
        tags.insert("instrumental")
    }
    if appleMusicContainsEditionKeyword(norm, "remix")
        || AppleMusicMatcherPatterns.remixCjk.firstMatch(in: norm, range: fullRange) != nil {
        tags.insert("remix")
    }
    if appleMusicContainsEditionKeyword(norm, "acoustic") || appleMusicContainsEditionKeyword(norm, "unplugged")
        || AppleMusicMatcherPatterns.acousticCjk.firstMatch(in: norm, range: fullRange) != nil {
        tags.insert("acoustic")
    }
    if appleMusicContainsEditionKeyword(norm, "karaoke") || norm.contains("カラオケ") {
        tags.insert("karaoke")
    }
    if appleMusicContainsEditionKeyword(norm, "cover")
        || AppleMusicMatcherPatterns.coverCjk.firstMatch(in: norm, range: fullRange) != nil {
        tags.insert("cover")
    }
    if appleMusicContainsEditionKeyword(norm, "tv size") || appleMusicContainsEditionKeyword(norm, "tv-size")
        || appleMusicContainsEditionKeyword(norm, "tv ver") || appleMusicContainsEditionKeyword(norm, "short ver")
        || appleMusicContainsEditionKeyword(norm, "movie ver") || appleMusicContainsEditionKeyword(norm, "radio edit")
        || appleMusicContainsEditionKeyword(norm, "extended") || appleMusicContainsEditionKeyword(norm, "demo") {
        tags.insert("cut")
    }
    if appleMusicContainsEditionKeyword(norm, "dj") || appleMusicContainsEditionKeyword(norm, "dj版")
        || appleMusicContainsEditionKeyword(norm, "sped up") || appleMusicContainsEditionKeyword(norm, "slowed")
        || appleMusicContainsEditionKeyword(norm, "nightcore") || appleMusicContainsEditionKeyword(norm, "1.2x")
        || appleMusicContainsEditionKeyword(norm, "0.8x")
        || AppleMusicMatcherPatterns.altCjk.firstMatch(in: norm, range: fullRange) != nil {
        tags.insert("alt")
    }
    return tags
}

public func appleMusicHasMismatchedEditionTag(trackTitle: String, trackAlbum: String, candidateMeta: String) -> Bool {
    let refLow = foldChineseToSimplified("\(trackTitle) \(trackAlbum)")
        .precomposedStringWithCompatibilityMapping
        .lowercased()
    let candLow = foldChineseToSimplified(candidateMeta)
        .precomposedStringWithCompatibilityMapping
        .lowercased()
    return AppleMusicMatcherPatterns.timingShiftEditionTags.contains { tag in
        appleMusicContainsEditionKeyword(candLow, tag) && !appleMusicContainsEditionKeyword(refLow, tag)
    }
}

private func levenshteinDistance(_ first: String, _ second: String) -> Int {
    let a = Array(first)
    let b = Array(second)
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    if a.count > 160 || b.count > 160 {
        return abs(a.count - b.count) + max(a.count, b.count) / 2
    }
    var prev = Array(0...b.count)
    for i in 0..<a.count {
        var cur = [Int](repeating: 0, count: b.count + 1)
        cur[0] = i + 1
        for j in 0..<b.count {
            let cost = (a[i] == b[j]) ? 0 : 1
            cur[j + 1] = min(cur[j] + 1, prev[j + 1] + 1, prev[j] + cost)
        }
        prev = cur
    }
    return prev[b.count]
}

public func appleMusicTextSimilarity(_ first: String, _ second: String) -> Double {
    guard !first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !second.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
    let left = appleMusicNormalize(first)
    let right = appleMusicNormalize(second)
    guard !left.isEmpty, !right.isEmpty else { return 0 }
    if left == right { return 1.0 }
    if left.contains(right) || right.contains(left) {
        return Double(min(left.count, right.count)) / Double(max(left.count, right.count))
    }
    return 1.0 - Double(levenshteinDistance(left, right)) / Double(max(left.count, right.count))
}

public func appleMusicDurationScore(expectedMs: Int64, candidateMs: Int64) -> Double {
    guard expectedMs > 0, candidateMs > 0 else { return 0 }
    let delta = abs(expectedMs - candidateMs)
    if delta <= 3_000 { return 14 }
    if delta <= 8_000 { return 8 }
    if delta <= 15_000 { return 3 }
    if delta <= 30_000 { return -8 }
    return -30
}

private func splitAppleMusicArtistTokens(_ value: String) -> [String] {
    let compat = value.precomposedStringWithCompatibilityMapping
    let range = NSRange(compat.startIndex..<compat.endIndex, in: compat)
    let replaced = AppleMusicMatcherPatterns.artistSplit.stringByReplacingMatches(in: compat, range: range, withTemplate: "\u{001F}")
    return replaced.split(separator: "\u{001F}").map { appleMusicNormalize(String($0)) }.filter { !$0.isEmpty }
}

public func appleMusicArtistsCompatible(rawWanted: String, rawFound: String) -> Bool {
    let wanted = appleMusicNormalize(rawWanted)
    let found = appleMusicNormalize(rawFound)
    if wanted.isEmpty || found.isEmpty { return true }
    if wanted == found || found.contains(wanted) || wanted.contains(found) { return true }
    if sameArtistEntity(rawWanted, rawFound) { return true }
    let wTokens = splitAppleMusicArtistTokens(rawWanted)
    let fTokens = splitAppleMusicArtistTokens(rawFound)
    return wTokens.contains { wt in
        wt.count >= 2 && fTokens.contains { ft in ft == wt || ft.contains(wt) || wt.contains(ft) }
    }
}

/// GlowMusic `scoreCatalogEntry` port for TTML Hub O(1) title-bucket disambiguation (`>= 92` threshold).
public func appleMusicScoreCatalogEntry(
    queryTitle: String,
    queryArtist: String?,
    queryAlbum: String?,
    entryTitles: [String],
    entryArtists: [String],
    entryAlbums: [String]
) -> Double {
    let qCore = appleMusicCoreTitle(queryTitle)
    let qVersions = appleMusicVersionTags(queryTitle)
    var bestTitleScore: Double = 0
    for entryTitle in entryTitles where !entryTitle.isEmpty {
        if qVersions != appleMusicVersionTags(entryTitle) { continue }
        let candMeta = "\(entryTitle) \(entryAlbums.joined(separator: " "))"
        if appleMusicHasMismatchedEditionTag(trackTitle: queryTitle, trackAlbum: queryAlbum ?? "", candidateMeta: candMeta) {
            continue
        }
        let eCore = appleMusicCoreTitle(entryTitle)
        let sim = max(
            appleMusicTextSimilarity(queryTitle, entryTitle),
            appleMusicTextSimilarity(qCore.isEmpty ? queryTitle : qCore, eCore.isEmpty ? entryTitle : eCore)
        )
        if sim > bestTitleScore { bestTitleScore = sim }
    }
    guard bestTitleScore >= 0.85 else { return 0 }

    let artistStr = entryArtists.joined(separator: ", ")
    var artistScore: Double = 0
    if let qArtist = queryArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !qArtist.isEmpty {
        guard !artistStr.isEmpty else { return 0 }
        let qa = appleMusicNormalize(qArtist)
        let ea = appleMusicNormalize(artistStr)
        if qa == ea {
            artistScore = 1.0
        } else if !qa.isEmpty && !ea.isEmpty && (qa.contains(ea) || ea.contains(qa)) {
            artistScore = 0.92
        } else if appleMusicArtistsCompatible(rawWanted: qArtist, rawFound: artistStr) {
            artistScore = max(0.82, appleMusicTextSimilarity(qArtist, artistStr))
        } else {
            artistScore = appleMusicTextSimilarity(qArtist, artistStr)
        }
        guard artistScore >= 0.65 else { return 0 }
    } else {
        artistScore = 0.70
    }

    var albumBonus: Double = 0
    if let qAlbum = queryAlbum?.trimmingCharacters(in: .whitespacesAndNewlines), !qAlbum.isEmpty, !entryAlbums.isEmpty {
        let bestAlb = entryAlbums.map { appleMusicTextSimilarity(qAlbum, $0) }.max() ?? 0
        if bestAlb >= 0.80 { albumBonus = 15 }
    }
    return bestTitleScore * 65.0 + artistScore * 35.0 + albumBonus
}

// MARK: - Pure iTunes Search & Localization Parsers (Unit-Testable)

public struct ITunesCatalogSearchOutcome: Sendable {
    public let scoredIds: [String: Double]
    public let bestScore: Double
    public let bestIdentity: AppleMusicCatalogIdentity?

    public init(scoredIds: [String: Double] = [:], bestScore: Double = 0, bestIdentity: AppleMusicCatalogIdentity? = nil) {
        self.scoredIds = scoredIds
        self.bestScore = bestScore
        self.bestIdentity = bestIdentity
    }
}

public func parseITunesCatalogSearchResponse(
    data: Data,
    title: String,
    artist: String?,
    album: String?,
    expectedDurationMs: Int64,
    storefront: String
) -> ITunesCatalogSearchOutcome {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rows = root["results"] as? [[String: Any]] else {
        return ITunesCatalogSearchOutcome()
    }
    let cleanArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let inputVersions = appleMusicVersionTags(title)
    let searchCore = appleMusicCoreTitle(title)

    var scoredIds: [String: Double] = [:]
    var bestScore: Double = 0
    var bestMatch: AppleMusicCatalogIdentity?

    for (idx, row) in rows.prefix(12).enumerated() {
        if let kind = row["kind"] as? String, !kind.isEmpty, kind != "song" { continue }
        let id = jsonStringOrNumber(row["trackId"])
        guard !id.isEmpty, id.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { continue }
        let cTitle = jsonString(row["trackName"])
        let cArtist = jsonString(row["artistName"])
        let cAlbum = jsonString(row["collectionName"])
        let cMs = jsonInt64(row["trackTimeMillis"])
        guard !cTitle.isEmpty else { continue }

        if appleMusicVersionTags(cTitle) != inputVersions { continue }
        if expectedDurationMs > 10_000 && cMs > 10_000 && abs(expectedDurationMs - cMs) > 12_000 { continue }

        let cCore = appleMusicCoreTitle(cTitle)
        let tSim = max(
            appleMusicTextSimilarity(title, cTitle),
            appleMusicTextSimilarity(searchCore.isEmpty ? title : searchCore, cCore.isEmpty ? cTitle : cCore)
        )
        guard tSim >= 0.65 else { continue }

        let aSim: Double
        if cleanArtist.isEmpty {
            aSim = 0.70
        } else {
            let sim = appleMusicTextSimilarity(cleanArtist, cArtist)
            let compat = appleMusicArtistsCompatible(rawWanted: cleanArtist, rawFound: cArtist)
            guard sim >= 0.45 || compat else { continue }
            aSim = compat ? max(sim, 0.78) : sim
        }

        let albSim = (!cleanAlbum.isEmpty && !cAlbum.isEmpty) ? appleMusicTextSimilarity(cleanAlbum, cAlbum) : 0
        let durBonus = (expectedDurationMs > 0 && cMs > 0)
            ? appleMusicDurationScore(expectedMs: expectedDurationMs, candidateMs: cMs)
            : 0
        let score = tSim * 50.0 + aSim * 25.0 + albSim * 15.0 + durBonus + Double(max(0, 8 - idx))
        guard score >= 58.0 else { continue }

        if score > (scoredIds[id] ?? -1) {
            scoredIds[id] = score
        }
        if score > bestScore {
            bestScore = score
            let rawArtwork = jsonString(row["artworkUrl100"])
            let hdCover = normalizeOnlineMediaURL(rawArtwork).map { sizedArtworkURL($0, targetPixels: 1200) }
            bestMatch = AppleMusicCatalogIdentity(
                appleMusicIds: [id],
                title: cTitle,
                artist: cArtist,
                album: cAlbum,
                storefront: storefront,
                durationMs: cMs > 0 ? cMs : expectedDurationMs,
                hdArtworkUrl: hdCover
            )
        }
    }

    return ITunesCatalogSearchOutcome(scoredIds: scoredIds, bestScore: bestScore, bestIdentity: bestMatch)
}

public func parseITunesLocalizationResponse(
    data: Data,
    orderedIds: [String],
    expectedVersions: Set<String>,
    expectedDurationMs: Int64
) -> (title: String, artist: String, album: String)? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rows = root["results"] as? [[String: Any]] else {
        return nil
    }
    let songs = rows.filter { row in
        let kind = jsonString(row["kind"])
        return (kind.isEmpty || kind == "song") && !jsonStringOrNumber(row["trackId"]).isEmpty
    }
    guard !songs.isEmpty else { return nil }

    var byId: [String: [String: Any]] = [:]
    for song in songs {
        let tid = jsonStringOrNumber(song["trackId"])
        if !tid.isEmpty { byId[tid] = song }
    }
    var picked: [String: Any]?
    for id in orderedIds {
        guard let cand = byId[id] else { continue }
        let cMs = jsonInt64(cand["trackTimeMillis"])
        if expectedDurationMs > 10_000 && cMs > 10_000 && abs(expectedDurationMs - cMs) > 12_000 { continue }
        let cName = jsonString(cand["trackName"])
        if appleMusicVersionTags(cName) != expectedVersions { continue }
        picked = cand
        break
    }
    guard let chosen = picked else { return nil }
    let lt = foldChineseToSimplified(jsonString(chosen["trackName"])).trimmingCharacters(in: .whitespacesAndNewlines)
    let la = foldChineseToSimplified(jsonString(chosen["artistName"])).trimmingCharacters(in: .whitespacesAndNewlines)
    let lAlb = foldChineseToSimplified(jsonString(chosen["collectionName"])).trimmingCharacters(in: .whitespacesAndNewlines)
    if containsCjk(lt) || containsCjk(la) {
        return (lt, la, lAlb)
    }
    return nil
}

// MARK: - AppleMusicCatalogService Actor (Single-Flight Coalesced, 200-Entry LRU)

public actor AppleMusicCatalogService {
    public static let shared = AppleMusicCatalogService()

    private static let storefrontLangs: [String: String] = [
        "hk": "zh_cn",
        "tw": "zh_cn",
        "us": "en_us",
        "cn": "zh_cn",
        "jp": "ja_jp",
        "kr": "ko_kr",
        "gb": "en_gb",
        "sg": "zh_cn"
    ]
    private static let searchTimeout = NetworkTimeoutBudget(connectMillis: 1_000, readMillis: 2_200, totalMillis: 2_800)

    private struct CachedIdentityEntry: Sendable {
        let identity: AppleMusicCatalogIdentity?
        let expiresAtMs: Int64
    }

    private struct FetchOutcome: Sendable {
        let identity: AppleMusicCatalogIdentity?
        let sawHttp200: Bool
    }

    private let client: ChinaWeakNetworkClient
    private let coalescer = InFlightRequestCoalescer<String, FetchOutcome>()
    private var cache: [String: CachedIdentityEntry] = [:]
    private var cacheOrder: [String] = []

    public init(client: ChinaWeakNetworkClient = .shared) {
        self.client = client
    }

    public func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    public func resolveIdentity(
        for key: OnlineLyricKey,
        preferredStorefront: String = "hk"
    ) async -> AppleMusicCatalogIdentity? {
        let baseKey = key.withoutTrackNumber() ?? key
        return await resolveIdentity(
            title: baseKey.title,
            artist: baseKey.artist,
            album: baseKey.album,
            durationMs: Int64((baseKey.durationSeconds ?? 0) * 1000.0),
            preferredStorefront: preferredStorefront
        )
    }

    public func resolveIdentity(
        title rawTitle: String,
        artist rawArtist: String?,
        album rawAlbum: String? = nil,
        durationMs: Int64 = 0,
        preferredStorefront: String = "hk"
    ) async -> AppleMusicCatalogIdentity? {
        guard OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else { return nil }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = rawArtist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let album = rawAlbum?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let pref = Self.storefrontLangs[preferredStorefront.lowercased()] != nil ? preferredStorefront.lowercased() : "hk"
        let durBucket = durationMs > 0 ? Int(durationMs / 2_000) : 0
        let cacheKey = "\(pref)|\(appleMusicNormalize(title))|\(appleMusicNormalize(artist))|\(durBucket)"
        let now = monotonicMillis()
        if let entry = cache[cacheKey], now < entry.expiresAtMs {
            return entry.identity
        }
        if await client.circuitBreaker.isDegraded(host: "itunes.apple.com") {
            return nil
        }

        let outcome = await coalescer.run(key: cacheKey) { [self] in
            await self.fetchIdentityUncached(
                title: title,
                artist: artist,
                album: album,
                durationMs: durationMs,
                preferredStorefront: pref
            )
        }

        if let outcome {
            if let identity = outcome.identity {
                storeInCache(key: cacheKey, value: identity, ttlMs: 30 * 60_000)
                return identity
            } else if outcome.sawHttp200 {
                // Only negative-cache when at least one storefront returned HTTP 200 (never cache transport timeouts).
                storeInCache(key: cacheKey, value: nil, ttlMs: 3 * 60_000)
            }
        }
        return nil
    }

    private func storeInCache(key: String, value: AppleMusicCatalogIdentity?, ttlMs: Int64) {
        cache[key] = CachedIdentityEntry(identity: value, expiresAtMs: monotonicMillis() + ttlMs)
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > 200 {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private struct StorefrontFetchResult: Sendable {
        let outcome: ITunesCatalogSearchOutcome
        let gotHttp200: Bool
    }

    private func fetchIdentityUncached(
        title: String,
        artist: String,
        album: String,
        durationMs: Int64,
        preferredStorefront: String
    ) async -> FetchOutcome {
        let isCjk = containsCjk(title) || containsCjk(artist)
        // Guard against degraded `country=cn` search: always race HK + US (or US + HK) first,
        // and only try TW / CN as optional secondary fallback when bestScore < 82!
        var storefronts: [(country: String, lang: String)] = []
        var seen = Set<String>()
        func addSf(_ code: String) {
            let lc = code.lowercased()
            if seen.insert(lc).inserted, let lang = Self.storefrontLangs[lc] {
                storefronts.append((lc, lang))
            }
        }
        if isCjk {
            if preferredStorefront != "cn" { addSf(preferredStorefront) }
            addSf("hk")
            addSf("us")
            addSf("tw")
            if preferredStorefront == "cn" { addSf("cn") }
        } else {
            addSf("us")
            addSf("hk")
            if preferredStorefront == "cn" { addSf("cn") }
        }

        var scoredIds: [String: Double] = [:]
        var bestScore: Double = 0
        var bestMatch: AppleMusicCatalogIdentity?
        var anyHttp200 = false

        func merge(_ result: StorefrontFetchResult) {
            if result.gotHttp200 { anyHttp200 = true }
            for (k, v) in result.outcome.scoredIds {
                if v > (scoredIds[k] ?? -1) { scoredIds[k] = v }
            }
            if result.outcome.bestScore > bestScore, let bm = result.outcome.bestIdentity {
                bestScore = result.outcome.bestScore
                bestMatch = bm
            }
        }

        // Race top 2 storefronts concurrently (cuts iTunes RTT in half!).
        let primaryBatch = Array(storefronts.prefix(2))
        await withTaskGroup(of: StorefrontFetchResult.self) { group in
            for sf in primaryBatch {
                group.addTask { [self] in
                    await self.searchOneStorefront(
                        country: sf.country,
                        lang: sf.lang,
                        searchTitle: title,
                        searchArtist: artist,
                        album: album,
                        durationMs: durationMs
                    )
                }
            }
            for await res in group {
                merge(res)
            }
        }

        if anyHttp200 && bestScore < 82.0 && storefronts.count > 2 && !Task.isCancelled {
            let extra = await searchOneStorefront(
                country: storefronts[2].country,
                lang: storefronts[2].lang,
                searchTitle: title,
                searchArtist: artist,
                album: album,
                durationMs: durationMs
            )
            merge(extra)
        }

        var locTitle: String?
        var locArtist: String?
        var locAlbum: String?

        // Romanized/English artist fallback (e.g. "瞬 | Zheng Runze" -> resolve "郑润泽" via iTunes artist lookup)
        if anyHttp200 && scoredIds.isEmpty && !artist.isEmpty && !containsCjk(artist) && !Task.isCancelled {
            if let cnArtist = await resolveChineseArtistName(artist: artist), !cnArtist.isEmpty {
                let hkFallback = await searchOneStorefront(
                    country: "hk",
                    lang: "zh_cn",
                    searchTitle: foldChineseToSimplified(title),
                    searchArtist: cnArtist,
                    album: album,
                    durationMs: durationMs
                )
                merge(hkFallback)
                if let bm = bestMatch {
                    locTitle = foldChineseToSimplified(bm.title)
                    locArtist = foldChineseToSimplified(bm.artist)
                    locAlbum = foldChineseToSimplified(bm.album)
                } else {
                    locTitle = foldChineseToSimplified(title)
                    locArtist = cnArtist
                    locAlbum = album.isEmpty ? nil : foldChineseToSimplified(album)
                }
            }
        }

        let orderedIds = Array(scoredIds.sorted { $0.value > $1.value }.map(\.key).prefix(6))

        // Cross-storefront CN/HK Track-ID localization (English US title -> official Simplified Chinese title)
        let needsChineseLocalization = !orderedIds.isEmpty && locTitle == nil && (
            bestMatch == nil
                || !containsCjk(bestMatch?.title ?? "")
                || (!artist.isEmpty && !containsCjk(bestMatch?.artist ?? ""))
        )
        if needsChineseLocalization && !Task.isCancelled {
            if let cn = await localizeTrackIdsToChinese(
                orderedIds: orderedIds,
                expectedVersions: appleMusicVersionTags(title),
                expectedDurationMs: durationMs
            ) {
                locTitle = cn.title
                locArtist = cn.artist
                locAlbum = cn.album
            }
        }

        guard bestMatch != nil || !orderedIds.isEmpty || locTitle != nil else {
            return FetchOutcome(identity: nil, sawHttp200: anyHttp200)
        }

        let identity = AppleMusicCatalogIdentity(
            appleMusicIds: orderedIds,
            title: bestMatch?.title ?? title,
            artist: bestMatch?.artist ?? artist,
            album: bestMatch?.album ?? album,
            storefront: bestMatch?.storefront ?? preferredStorefront,
            durationMs: (bestMatch?.durationMs ?? 0) > 0 ? (bestMatch?.durationMs ?? 0) : durationMs,
            hdArtworkUrl: bestMatch?.hdArtworkUrl,
            localizedTitle: locTitle,
            localizedArtist: locArtist,
            localizedAlbum: locAlbum
        )
        return FetchOutcome(identity: identity, sawHttp200: true)
    }

    private func searchOneStorefront(
        country: String,
        lang: String,
        searchTitle: String,
        searchArtist: String,
        album: String,
        durationMs: Int64
    ) async -> StorefrontFetchResult {
        if Task.isCancelled { return StorefrontFetchResult(outcome: ITunesCatalogSearchOutcome(), gotHttp200: false) }
        let core = appleMusicCoreTitle(searchTitle)
        let cleanTitle = core.isEmpty ? searchTitle : core
        let term = [cleanTitle, primaryArtistHint(searchArtist)]
            .compactMap { $0 }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty,
              let url = URL(string: "https://itunes.apple.com/search?term=\(urlEncodeQueryComponent(term))&media=music&entity=song&limit=12&country=\(country)&lang=\(lang)") else {
            return StorefrontFetchResult(outcome: ITunesCatalogSearchOutcome(), gotHttp200: false)
        }
        do {
            let resp = try await client.get(
                url: url,
                headers: ["Accept": "application/json"],
                timeout: Self.searchTimeout,
                maxBytes: 512 * 1024,
                maxRetries: 0
            )
            guard resp.status == 200 else {
                return StorefrontFetchResult(outcome: ITunesCatalogSearchOutcome(), gotHttp200: false)
            }
            let outcome = parseITunesCatalogSearchResponse(
                data: resp.data,
                title: searchTitle,
                artist: searchArtist.isEmpty ? nil : searchArtist,
                album: album.isEmpty ? nil : album,
                expectedDurationMs: durationMs,
                storefront: country
            )
            return StorefrontFetchResult(outcome: outcome, gotHttp200: true)
        } catch {
            return StorefrontFetchResult(outcome: ITunesCatalogSearchOutcome(), gotHttp200: false)
        }
    }

    private func resolveChineseArtistName(artist: String) async -> String? {
        guard let url = URL(string: "https://itunes.apple.com/search?term=\(urlEncodeQueryComponent(artist))&media=music&entity=musicArtist&limit=5&country=us&lang=en_us"),
              let resp = try? await client.get(
                url: url,
                headers: ["Accept": "application/json"],
                timeout: Self.searchTimeout,
                maxBytes: 256 * 1024,
                maxRetries: 0
              ),
              resp.status == 200,
              let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let rows = root["results"] as? [[String: Any]] else {
            return nil
        }

        let ids: [String] = rows.compactMap { row -> String? in
            let aid = jsonStringOrNumber(row["artistId"])
            let name = jsonString(row["artistName"])
            guard !aid.isEmpty, !name.isEmpty else { return nil }
            return appleMusicArtistsCompatible(rawWanted: artist, rawFound: name) ? aid : nil
        }.prefix(3).map { $0 }
        guard !ids.isEmpty else { return nil }

        async let cnArtist = lookupArtistName(ids: ids, country: "cn")
        async let hkArtist = lookupArtistName(ids: ids, country: "hk")
        let (cnHit, hkHit) = await (cnArtist, hkArtist)
        return cnHit ?? hkHit
    }

    private func lookupArtistName(ids: [String], country: String) async -> String? {
        guard !Task.isCancelled,
              let luURL = URL(string: "https://itunes.apple.com/lookup?id=\(ids.joined(separator: ","))&country=\(country)&lang=zh_cn"),
              let luResp = try? await client.get(
                url: luURL,
                headers: ["Accept": "application/json"],
                timeout: Self.searchTimeout,
                maxBytes: 256 * 1024,
                maxRetries: 0
              ),
              luResp.status == 200,
              let luRoot = try? JSONSerialization.jsonObject(with: luResp.data) as? [String: Any],
              let items = luRoot["results"] as? [[String: Any]] else {
            return nil
        }
        if let name = items.map({ jsonString($0["artistName"]) }).first(where: { containsCjk($0) }) {
            return foldChineseToSimplified(name)
        }
        return nil
    }

    private func localizeTrackIdsToChinese(
        orderedIds: [String],
        expectedVersions: Set<String>,
        expectedDurationMs: Int64
    ) async -> (title: String, artist: String, album: String)? {
        let ids = Array(orderedIds.prefix(6))
        guard !ids.isEmpty else { return nil }

        async let cn = lookupLocalization(ids: ids, country: "cn", expectedVersions: expectedVersions, expectedDurationMs: expectedDurationMs)
        async let hk = lookupLocalization(ids: ids, country: "hk", expectedVersions: expectedVersions, expectedDurationMs: expectedDurationMs)
        let (cnHit, hkHit) = await (cn, hk)
        return cnHit ?? hkHit
    }

    private func lookupLocalization(
        ids: [String],
        country: String,
        expectedVersions: Set<String>,
        expectedDurationMs: Int64
    ) async -> (title: String, artist: String, album: String)? {
        guard !Task.isCancelled,
              let url = URL(string: "https://itunes.apple.com/lookup?id=\(ids.joined(separator: ","))&country=\(country)&lang=zh_cn"),
              let resp = try? await client.get(
                url: url,
                headers: ["Accept": "application/json"],
                timeout: Self.searchTimeout,
                maxBytes: 256 * 1024,
                maxRetries: 0
              ),
              resp.status == 200 else {
            return nil
        }
        return parseITunesLocalizationResponse(
            data: resp.data,
            orderedIds: ids,
            expectedVersions: expectedVersions,
            expectedDurationMs: expectedDurationMs
        )
    }
}
