import Foundation

// MARK: - Portrait Sources & Backoff Coordination

public enum PortraitSource: String, CaseIterable, Sendable, Equatable, Hashable {
    case netEase = "netease-portrait"
    case qqMusic = "qqmusic-portrait"
    case deezer = "deezer-portrait"
    case theAudioDB = "audiodb-portrait"

    public var metadataSource: MetadataSource {
        switch self {
        case .netEase: return .netEase
        case .qqMusic: return .qqMusic
        case .deezer: return .deezer
        case .theAudioDB: return .theAudioDB
        }
    }
}

public enum PortraitBackoffKind: String, Sendable, Equatable {
    case transientPending
    case noMatchCooldown
    case permanent
}

public struct PortraitLookupOutcome: Sendable, Equatable {
    public let failure: OnlineLookupFailure
    public let status: Int?
    public let retryAfterMillis: Int64?
    public let retryable: Bool

    public init(
        failure: OnlineLookupFailure,
        status: Int? = nil,
        retryAfterMillis: Int64? = nil,
        retryable: Bool? = nil
    ) {
        self.failure = failure
        self.status = status
        self.retryAfterMillis = retryAfterMillis
        self.retryable = retryable ?? (failure == .rateLimit || failure == .parse || failure == .transient)
    }
}

public struct PortraitBackoffState: Sendable, Equatable {
    public let attempts: Int
    public let cooldownDeadlineElapsedMs: Int64
    public let failure: OnlineLookupFailure
    public let retryable: Bool
    public let kind: PortraitBackoffKind
}

public let portraitRetryBaseDelayMs: Int64 = 45_000
public let portraitRetryNoMatchCooldownMs: Int64 = 15 * 60_000
public let portraitRetryMaxDelayMs: Int64 = 24 * 60 * 60_000
public let portraitRetryMaxAttempts = 4
public let portraitBackoffMaxEntries = 256

public func portraitRetryDelay(
    retryNumber: Int,
    retryAfterMillis: Int64? = nil,
    random: () -> Double = { Double.random(in: 0.0...1.0) }
) -> Int64 {
    let exponent = min(max(retryNumber, 1) - 1, 20)
    let exponential = min(portraitRetryBaseDelayMs << exponent, portraitRetryMaxDelayMs)
    let clampedRandom = min(max(random(), 0.0), 1.0)
    let factor = 1.0 - retryJitterFraction + 2.0 * retryJitterFraction * clampedRandom
    let jittered = min(Int64(Double(exponential) * factor), portraitRetryMaxDelayMs)
    let floor = max(retryAfterMillis ?? 0, 0)
    return min(max(jittered, floor), portraitRetryMaxDelayMs)
}

public final class PortraitBackoffCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: PortraitBackoffState] = [:]
    private var order: [String] = []
    private let clock: @Sendable () -> Int64
    private let maxAttempts: Int
    private let maxEntries: Int
    private let random: @Sendable () -> Double

    public init(
        clock: @escaping @Sendable () -> Int64 = { monotonicMillis() },
        maxAttempts: Int = portraitRetryMaxAttempts,
        maxEntries: Int = portraitBackoffMaxEntries,
        random: @escaping @Sendable () -> Double = { Double.random(in: 0.0...1.0) }
    ) {
        self.clock = clock
        self.maxAttempts = maxAttempts
        self.maxEntries = maxEntries
        self.random = random
    }

    public func isDue(_ key: String, force: Bool = false) -> Bool {
        if force { return true }
        lock.lock()
        defer { lock.unlock() }
        guard let state = entries[key] else { return true }
        switch state.kind {
        case .transientPending: return state.attempts <= maxAttempts && clock() >= state.cooldownDeadlineElapsedMs
        case .noMatchCooldown: return clock() >= state.cooldownDeadlineElapsedMs
        case .permanent: return false
        }
    }

    @discardableResult
    public func record(key: String, outcome: PortraitLookupOutcome) -> PortraitBackoffState {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        if outcome.failure == .none {
            entries.removeValue(forKey: key)
            order.removeAll { $0 == key }
            return PortraitBackoffState(attempts: 0, cooldownDeadlineElapsedMs: now, failure: .none, retryable: false, kind: .permanent)
        }
        if entries[key] == nil && order.count >= maxEntries, let oldest = order.first {
            order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        let previousAttempts = entries[key]?.attempts ?? 0
        func boundedDeadline(_ delay: Int64) -> Int64 {
            now > Int64.max - delay ? Int64.max : now + delay
        }
        let state: PortraitBackoffState
        if outcome.failure == .permission {
            state = PortraitBackoffState(attempts: previousAttempts, cooldownDeadlineElapsedMs: Int64.max, failure: outcome.failure, retryable: false, kind: .permanent)
        } else if outcome.failure == .noMatch {
            state = PortraitBackoffState(attempts: previousAttempts, cooldownDeadlineElapsedMs: boundedDeadline(portraitRetryNoMatchCooldownMs), failure: outcome.failure, retryable: false, kind: .noMatchCooldown)
        } else if outcome.retryable && previousAttempts >= maxAttempts {
            state = PortraitBackoffState(attempts: maxAttempts + 1, cooldownDeadlineElapsedMs: Int64.max, failure: outcome.failure, retryable: false, kind: .permanent)
        } else if outcome.retryable {
            let attempts = previousAttempts + 1
            let delay = portraitRetryDelay(retryNumber: attempts, retryAfterMillis: outcome.retryAfterMillis, random: random)
            state = PortraitBackoffState(attempts: attempts, cooldownDeadlineElapsedMs: boundedDeadline(delay), failure: outcome.failure, retryable: true, kind: .transientPending)
        } else {
            state = PortraitBackoffState(attempts: previousAttempts, cooldownDeadlineElapsedMs: Int64.max, failure: outcome.failure, retryable: false, kind: .permanent)
        }
        entries[key] = state
        order.removeAll { $0 == key }
        order.append(key)
        return state
    }

    public func clear(_ key: String) {
        lock.lock()
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
        lock.unlock()
    }

    public func clearAll() {
        lock.lock()
        entries.removeAll()
        order.removeAll()
        lock.unlock()
    }

    public func state(for key: String) -> PortraitBackoffState? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }
}

// MARK: - Normalization, Source Ordering & Anti-Spam Portrait Disambiguation

private enum PortraitPatterns {
    static let bracketAlias = try! NSRegularExpression(pattern: #"[\(\[【]([^\(\)\[\]【】]{1,60})[\)\]】]"#)
    static let compactNoise = try! NSRegularExpression(pattern: #"[\s·•・.．\-–—_'’"&,，/]+"#)
    static let cjkRun = try! NSRegularExpression(pattern: #"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]+"#)
    static let latinRun = try! NSRegularExpression(pattern: #"[a-z0-9]+(?:[\s.\-'][a-z0-9]+)*"#)
    static let qqSize = try! NSRegularExpression(pattern: #"/music/photo_new/T001R\d+x\d+M000"#)
    static let qqRevision = try! NSRegularExpression(pattern: #"_([0-9]+)\.(?:jpe?g|png|webp)$"#, options: .caseInsensitive)
    static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)
}

private func pMatches(_ regex: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
    regex.matches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
}

private func pReplace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
    regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: template)
}

public func orderedPortraitSources(
    key: String,
    country: String? = Locale.current.region?.identifier
) -> [PortraitSource] {
    let isCN = (country ?? "").caseInsensitiveCompare("CN") == .orderedSame
    let hasNonASCII = key.unicodeScalars.contains { $0.value > 127 }
    if isCN || hasNonASCII {
        return [.netEase, .qqMusic, .deezer]
    } else {
        return [.deezer, .netEase, .qqMusic]
    }
}

public func artistPortraitKey(_ name: String) -> String {
    let nfkc = name.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
    return pReplace(PortraitPatterns.whitespace, in: nfkc, with: " ").lowercased()
}

private func artistDirectKeys(_ name: String) -> Set<String> {
    let base = artistPortraitKey(name)
    guard !base.isEmpty else { return [] }
    let folded = foldChineseToSimplified(base)
    var out: Set<String> = [folded]
    let compact = pReplace(PortraitPatterns.compactNoise, in: folded, with: "")
    if compact.count >= 2 { out.insert(compact) }

    let bracketMatches = pMatches(PortraitPatterns.bracketAlias, in: folded)
    if !bracketMatches.isEmpty {
        let outside = pReplace(PortraitPatterns.whitespace, in: pReplace(PortraitPatterns.bracketAlias, in: folded, with: " "), with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !outside.isEmpty {
            out.insert(outside)
            let compactOut = pReplace(PortraitPatterns.compactNoise, in: outside, with: "")
            if compactOut.count >= 2 { out.insert(compactOut) }
        }
        for match in bracketMatches {
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: folded) else { continue }
            let inside = String(folded[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if inside.count >= 2 {
                out.insert(inside)
                let compactIn = pReplace(PortraitPatterns.compactNoise, in: inside, with: "")
                if compactIn.count >= 2 { out.insert(compactIn) }
            }
        }
    }
    return out
}

public func artistPortraitMatchKeys(_ name: String) -> Set<String> {
    let base = artistPortraitKey(name)
    guard !base.isEmpty else { return [] }
    var keys = Set<String>()
    func addKey(_ raw: String) {
        let k = foldChineseToSimplified(artistPortraitKey(raw))
        guard !k.isEmpty else { return }
        keys.insert(k)
        let compact = pReplace(PortraitPatterns.compactNoise, in: k, with: "")
        if compact.count >= 2 { keys.insert(compact) }
    }
    addKey(base)
    let bracketMatches = pMatches(PortraitPatterns.bracketAlias, in: base)
    if !bracketMatches.isEmpty {
        let outside = pReplace(PortraitPatterns.whitespace, in: pReplace(PortraitPatterns.bracketAlias, in: base, with: " "), with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !outside.isEmpty { addKey(outside) }
        for match in bracketMatches {
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: base) else { continue }
            let inside = String(base[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if inside.count >= 2 { addKey(inside) }
        }
    }
    let foldedBase = foldChineseToSimplified(base)
    let cjkPart = pMatches(PortraitPatterns.cjkRun, in: foldedBase)
        .compactMap { Range($0.range, in: foldedBase).map { String(foldedBase[$0]) } }
        .joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let latinPart = pMatches(PortraitPatterns.latinRun, in: foldedBase)
        .compactMap { Range($0.range, in: foldedBase).map { String(foldedBase[$0]) } }
        .joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if cjkPart.count >= 2 && latinPart.count >= 2 {
        addKey(cjkPart)
        addKey(latinPart)
    }
    return keys
}

public func artistPortraitQueries(_ name: String) -> [String] {
    guard let safe = networkHint(name) else { return [] }
    let normalized = pReplace(PortraitPatterns.whitespace, in: safe.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines), with: " ")
    guard !normalized.isEmpty else { return [] }
    var queries: [String] = []
    let bracketMatches = pMatches(PortraitPatterns.bracketAlias, in: normalized)
    if !bracketMatches.isEmpty {
        let outside = pReplace(PortraitPatterns.whitespace, in: pReplace(PortraitPatterns.bracketAlias, in: normalized, with: " "), with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !outside.isEmpty { queries.append(outside) }
        for match in bracketMatches {
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: normalized) else { continue }
            let inside = String(normalized[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if inside.count >= 2 { queries.append(inside) }
        }
    } else {
        queries.append(normalized)
        let simplified = foldChineseToSimplified(normalized)
        if simplified != normalized && !simplified.isEmpty { queries.append(simplified) }
        let lower = simplified.lowercased()
        let cjkPart = pMatches(PortraitPatterns.cjkRun, in: lower)
            .compactMap { Range($0.range, in: lower).map { String(lower[$0]) } }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let latinPart = pMatches(PortraitPatterns.latinRun, in: lower)
            .compactMap { Range($0.range, in: lower).map { String(lower[$0]) } }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cjkPart.count >= 2 && latinPart.count >= 2 && normalized.contains(" ") {
            queries.append(cjkPart)
        }
    }
    return Array(deduplicatedOrdered(queries.compactMap(networkHint)).prefix(2))
}

public func portraitUrl(_ value: String, source: PortraitSource) -> String? {
    if source == .theAudioDB {
        return publicImageUrl(value, audioDb: true)
    }
    guard let components = URLComponents(string: value),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          components.user == nil,
          components.password == nil,
          components.port == nil || components.port == 80 || components.port == 443,
          let host = components.host?.lowercased() else {
        return nil
    }
    let domain: String
    switch source {
    case .netEase: domain = "music.126.net"
    case .qqMusic: domain = "y.gtimg.cn"
    case .deezer: domain = "dzcdn.net"
    case .theAudioDB: return nil
    }
    guard host == domain || host.hasSuffix(".\(domain)") else { return nil }

    var path = components.percentEncodedPath
    if path.isEmpty || path == "/" || path.contains("/artist//") ||
        path.contains("/d41d8cd98f00b204e9800998ecf8427e/") ||
        path.hasSuffix("/18686200114669622.jpg") || path.hasSuffix("/5639395138885805.jpg") {
        return nil
    }
    if source == .qqMusic {
        let lowerPath = path.lowercased()
        if !path.hasPrefix("/music/photo_new/T001R") ||
            lowerPath.hasSuffix("_0.jpg") ||
            lowerPath.hasSuffix("_0.png") ||
            lowerPath.hasSuffix("_0.webp") {
            return nil
        }
        if let first = PortraitPatterns.qqSize.firstMatch(in: path, range: NSRange(path.startIndex..<path.endIndex, in: path)),
           let r = Range(first.range, in: path) {
            path.replaceSubrange(r, with: "/music/photo_new/T001R500x500M000")
        }
    }
    let query = components.percentEncodedQuery ?? (source == .netEase ? "param=480y480" : nil)
    return "https://\(host)\(path)" + (query.map { "?\($0)" } ?? "")
}

private struct ScoredPortraitCandidate {
    let id: String
    let tier: Int // 0 = exact name, 1 = editorial trans/tns, 2 = mixed CJK/Latin core, 3 = alias
    let prominence: Int64
    let urls: [String]
}

private func pickAutoPortraitUrls(
    _ candidates: [ScoredPortraitCandidate],
    dominanceRatio: Int64 = 4,
    minProminenceForTieBreak: Int64 = 1
) -> [String] {
    if candidates.isEmpty { return [] }
    if candidates.count == 1 { return candidates[0].urls }
    let sorted = candidates.sorted { $0.prominence > $1.prominence }
    let top = sorted[0]
    let second = sorted[1]
    if top.prominence >= minProminenceForTieBreak &&
        (second.prominence == 0 || top.prominence >= second.prominence * dominanceRatio) {
        return top.urls
    }
    return []
}

private func matchesNetEaseTrans(_ artist: [String: Any], queryKeys: Set<String>) -> Bool {
    let trans = jsonString(artist["trans"])
    if !trans.isEmpty && !artistDirectKeys(trans).isDisjoint(with: queryKeys) { return true }
    guard let tns = artist["tns"] as? [Any] else { return false }
    for item in tns.prefix(8) {
        let entry = jsonString(item)
        if !entry.isEmpty && !artistDirectKeys(entry).isDisjoint(with: queryKeys) { return true }
    }
    return false
}

private func matchesNetEaseAlias(
    _ artist: [String: Any],
    queryKeys: Set<String>,
    albumSize: Int64,
    mvSize: Int64,
    manual: Bool
) -> Bool {
    guard let aliases = artist["alias"] as? [Any], !aliases.isEmpty else { return false }
    // Anti-spam guard: reject marketing accounts stuffing celebrity aliases with mvSize == 0.
    if !manual && aliases.count > 4 && mvSize == 0 { return false }
    if !manual && mvSize == 0 && albumSize < 5 { return false }
    for item in aliases.prefix(10) {
        let entry = jsonString(item)
        if !entry.isEmpty && !artistDirectKeys(entry).isDisjoint(with: queryKeys) { return true }
    }
    return false
}

/// Returns `nil` for transport/schema corruption, empty array for no defensible match, or ranked portrait URLs.
public func extractArtistPortraits(
    json: [String: Any],
    normalizedArtist: String,
    source: PortraitSource,
    manual: Bool = false
) -> [String]? {
    if source == .theAudioDB {
        return parseAudioDbImage(root: json, artist: normalizedArtist, album: nil).map { [$0] } ?? []
    }

    let artists: [[String: Any]]
    switch source {
    case .netEase:
        guard jsonInt(json["code"], default: 200) == 200,
              let result = json["result"] as? [String: Any] else { return nil }
        artists = (result["artists"] as? [[String: Any]]) ?? []
    case .qqMusic:
        guard jsonInt(json["code"], default: -1) == 0 else { return nil }
        let data = json["data"] as? [String: Any]
        let singer = data?["singer"] as? [String: Any]
        artists = (singer?["itemlist"] as? [[String: Any]]) ?? []
    case .deezer:
        guard let arr = json["data"] as? [[String: Any]] else { return nil }
        artists = arr
    case .theAudioDB:
        return nil
    }

    let directQueryKeys = artistDirectKeys(normalizedArtist)
    let allQueryKeys = artistPortraitMatchKeys(normalizedArtist)
    guard !directQueryKeys.isEmpty else { return [] }

    var matched: [ScoredPortraitCandidate] = []
    var seenIds: Set<String> = []

    for artist in artists.prefix(20) {
        let rawId = jsonStringOrNumber(artist["id"])
        let rawMid = jsonString(artist["mid"])
        let id = !rawId.isEmpty ? rawId : (!rawMid.isEmpty ? rawMid : UUID().uuidString)
        guard seenIds.insert(id).inserted else { continue }

        let urls: [String]
        switch source {
        case .netEase:
            urls = deduplicatedOrdered(
                ["picUrl", "img1v1Url"].compactMap { portraitUrl(jsonString(artist[$0]), source: .netEase) }
            )
        case .qqMusic:
            let mid = rawMid
            let rawPic = jsonString(artist["pic"])
            let lowerPic = rawPic.lowercased()
            if lowerPic.hasSuffix("_0.jpg") || lowerPic.hasSuffix("_0.png") || lowerPic.hasSuffix("_0.webp") ||
                (!mid.isEmpty && !rawPic.contains(mid)) {
                urls = []
            } else if let upgraded = portraitUrl(rawPic, source: .qqMusic) {
                urls = [upgraded]
            } else {
                urls = []
            }
        case .deezer:
            urls = deduplicatedOrdered(
                ["picture_big", "picture_medium"].compactMap { portraitUrl(jsonString(artist[$0]), source: .deezer) }
            )
        case .theAudioDB:
            urls = []
        }
        guard !urls.isEmpty else { continue }

        let rawName = jsonString(artist["name"])
        let nameDirectKeys = artistDirectKeys(rawName)
        let nameAllKeys = artistPortraitMatchKeys(rawName)
        let albumSize = max(0, jsonInt64(artist["albumSize"]))
        let mvSize = max(0, jsonInt64(artist["mvSize"]))
        let prominence: Int64
        switch source {
        case .netEase:
            prominence = albumSize * 4 + mvSize * 5
        case .qqMusic:
            let firstURL = urls[0]
            if let match = PortraitPatterns.qqRevision.firstMatch(in: firstURL, range: NSRange(firstURL.startIndex..<firstURL.endIndex, in: firstURL)),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: firstURL),
               let rev = Int64(firstURL[r]) {
                prominence = rev
            } else {
                prominence = 0
            }
        case .deezer:
            prominence = max(0, jsonInt64(artist["nb_fan"])) + max(0, jsonInt64(artist["nb_album"])) * 100
        case .theAudioDB:
            prominence = 0
        }

        let tier: Int
        if !nameDirectKeys.isDisjoint(with: directQueryKeys) {
            tier = 0
        } else if source == .netEase && matchesNetEaseTrans(artist, queryKeys: directQueryKeys) {
            tier = 1
        } else if !nameAllKeys.isDisjoint(with: allQueryKeys) {
            tier = 2
        } else if source == .netEase && matchesNetEaseAlias(artist, queryKeys: directQueryKeys, albumSize: albumSize, mvSize: mvSize, manual: manual) {
            tier = 3
        } else {
            tier = -1
        }

        if tier >= 0 {
            matched.append(ScoredPortraitCandidate(id: id, tier: tier, prominence: prominence, urls: urls))
        }
    }

    if matched.isEmpty { return [] }
    if manual {
        return deduplicatedOrdered(
            matched.sorted { lhs, rhs in
                if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
                return lhs.prominence > rhs.prominence
            }.flatMap(\.urls)
        )
    }

    let exact = matched.filter { $0.tier == 0 }
    let trans = matched.filter { $0.tier == 1 }
    let core = matched.filter { $0.tier == 2 }
    let alias = matched.filter { $0.tier == 3 }

    // On NetEase, low-album squatter accounts may hold an exact English/short name while the canonical artist sits in trans/core/alias.
    if source == .netEase && !exact.isEmpty {
        let bestExact = exact.map(\.prominence).max() ?? 0
        let canonicalAlts = (trans + core + alias).filter { $0.prominence >= 80 }
        let bestAlt = canonicalAlts.map(\.prominence).max() ?? 0
        if bestExact <= 16 && bestAlt >= max(1, bestExact) * 5 {
            return pickAutoPortraitUrls(canonicalAlts, dominanceRatio: 4)
        }
    }

    let activePool: [ScoredPortraitCandidate]
    if !exact.isEmpty { activePool = exact }
    else if !trans.isEmpty { activePool = trans }
    else if !core.isEmpty { activePool = core }
    else { activePool = alias }

    if source == .qqMusic {
        return pickAutoPortraitUrls(activePool, dominanceRatio: 2, minProminenceForTieBreak: 4)
    } else {
        return pickAutoPortraitUrls(activePool, dominanceRatio: 4, minProminenceForTieBreak: 1)
    }
}

// MARK: - ArtistPortraitRepository

public final class ArtistPortraitRepository: ArtistPortraitServiceProtocol, @unchecked Sendable {
    public static let shared = ArtistPortraitRepository()

    private static let jsonLimit = 512 * 1024
    private static let imageLimit = 4 * 1024 * 1024
    private static let skippedKeys: Set<String> = ["群星", "various artists", "unknown artist", "未知艺术家", "未知艺人"]

    private let client: ChinaWeakNetworkClient
    private let artworkCache: ArtworkCacheManager
    private let backoff: PortraitBackoffCoordinator
    private let permits = AsyncSemaphore(value: 6)
    private let lock = NSLock()
    private var backoffEpoch: Int = 0

    public init(
        client: ChinaWeakNetworkClient = .shared,
        artworkCache: ArtworkCacheManager = .shared,
        backoff: PortraitBackoffCoordinator = PortraitBackoffCoordinator()
    ) {
        self.client = client
        self.artworkCache = artworkCache
        self.backoff = backoff
    }

    public func imageVersion(for uri: String?) -> Int {
        artworkCache.imageVersion(for: uri)
    }

    public func manualPortraitURI(for artist: String) -> String? {
        artworkCache.manualPortraitURI(artistKey: artistPortraitKey(artist))
    }

    public func replaceFromPhotoData(_ data: Data, for artist: String) throws -> String {
        try artworkCache.storeManualPortrait(data: data, artistKey: artistPortraitKey(artist))
    }

    public func replaceFromCandidate(_ candidate: ArtistPortraitCandidate, for artist: String) async throws -> String {
        if let url = URL(string: candidate.imageUrl), url.isFileURL,
           let data = try? Data(contentsOf: url) {
            return try artworkCache.storeManualPortrait(data: data, artistKey: artistPortraitKey(artist))
        }
        guard let remoteURL = URL(string: candidate.imageUrl), remoteURL.scheme == "https" else {
            throw NSError(domain: "PrismFlow.Portrait", code: 1, userInfo: [NSLocalizedDescriptionKey: "艺人头像不可用。"])
        }
        let source: PortraitSource
        switch candidate.source {
        case .netEase: source = .netEase
        case .qqMusic: source = .qqMusic
        case .deezer: source = .deezer
        default: source = .theAudioDB
        }
        let data = try await fetchImageBytes(url: remoteURL, source: source, deadlineElapsedMs: monotonicMillis() + artistPortraitLookupTimeoutMs)
        return try artworkCache.storeManualPortrait(data: data, artistKey: artistPortraitKey(artist))
    }

    public func discardManual(for artist: String) {
        artworkCache.discardManualPortrait(artistKey: artistPortraitKey(artist))
    }

    public func resetBackoff() {
        lock.lock()
        backoffEpoch += 1
        lock.unlock()
        backoff.clearAll()
    }

    private func currentEpoch() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return backoffEpoch
    }

    // MARK: - Zero-Flash Synchronous Disk Cache Lookup (Frame 0)

    /// Pure synchronous O(1) lookup from the eager disk portrait index (manual > auto). Safe to call on main thread Frame 0.
    public func cachedPortraitURLSync(for artistName: String) -> URL? {
        let key = artistPortraitKey(artistName)
        guard !key.isEmpty else { return nil }
        return artworkCache.cachedPortraitURLSync(artistKey: key)
    }

    /// Synchronous URI string helper for views holding `[String: String]` portrait URI dictionaries.
    public func cachedPortraitURIStringSync(for artistName: String) -> String? {
        cachedPortraitURLSync(for: artistName)?.absoluteString
    }

    /// Batch synchronous preload for all artists on cold start so ArtistsView renders cached portraits on Frame 0 with zero flash.
    public func preloadCachedPortraits(for artists: [String]) -> [String: URL] {
        let pairs = artists.map { ($0, artistPortraitKey($0)) }
        return artworkCache.preloadCachedPortraits(artistKeys: pairs)
    }

    // MARK: - ArtistPortraitServiceProtocol

    public func cachedPortraitURL(for artist: String) async -> String? {
        if let syncURL = cachedPortraitURLSync(for: artist) {
            return syncURL.absoluteString
        }
        let key = artistPortraitKey(artist)
        guard !key.isEmpty else { return nil }
        return artworkCache.manualPortraitURI(artistKey: key) ?? artworkCache.autoPortraitURI(artistKey: key)
    }

    public func fetchPortrait(for artist: String, forceRefresh: Bool = false) async -> String? {
        let key = artistPortraitKey(artist)
        guard (1...120).contains(key.count), !Self.skippedKeys.contains(key) else { return nil }

        if let manual = artworkCache.manualPortraitURI(artistKey: key) {
            return manual
        }
        if !forceRefresh, let cached = artworkCache.autoPortraitURI(artistKey: key) {
            return cached
        }
        guard OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else {
            return artworkCache.autoPortraitURI(artistKey: key)
        }

        let queries = artistPortraitQueries(artist)
        guard !queries.isEmpty else { return artworkCache.autoPortraitURI(artistKey: key) }

        return (try? await permits.withPermit { [self] () async -> String? in
            if !forceRefresh, let cached = artworkCache.autoPortraitURI(artistKey: key) {
                return cached
            }
            let deadline = monotonicMillis() + artistPortraitLookupTimeoutMs
            let epoch = currentEpoch()
            let sources = orderedPortraitSources(key: key) +
                (OnlineMaterialsPolicy.isSupplementalArtEnabled() ? [.theAudioDB] : [])

            for source in sources {
                if Task.isCancelled || !OnlineMaterialsPolicy.isEnabled() { break }
                if remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil { break }

                // Immediately skip circuit-broken slow overseas hosts (e.g. api.deezer.com after 1 timeout in China).
                if let host = Self.searchHost(for: source), isSlowOverseasHost(host),
                   await client.circuitBreaker.isDegraded(host: host) {
                    continue
                }

                let backoffKey = "\(key)|\(source.rawValue)"
                if !backoff.isDue(backoffKey, force: forceRefresh) { continue }

                let startedAt = monotonicMillis()
                let (storedURI, outcome) = await attemptSource(
                    source: source,
                    queries: queries,
                    key: key,
                    deadlineElapsedMs: deadline
                )
                if Task.isCancelled { break }
                var retryTag = "none"
                if epoch == currentEpoch() {
                    let state = backoff.record(key: backoffKey, outcome: outcome)
                    if state.kind == .transientPending { retryTag = "scheduled" }
                    else if outcome.retryable { retryTag = "exhausted" }
                }
                OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
                    provider: source.rawValue,
                    status: outcome.status,
                    parse: outcome.failure == .parse ? "invalid" : (storedURI != nil ? "valid" : "n/a"),
                    cache: "miss",
                    retry: retryTag,
                    elapsedMs: max(0, monotonicMillis() - startedAt),
                    failure: outcome.failure
                ))
                if let storedURI { return storedURI }
            }
            return artworkCache.autoPortraitURI(artistKey: key)
        }) ?? artworkCache.autoPortraitURI(artistKey: key)
    }

    public func searchPortraits(for artist: String) async -> [ArtistPortraitCandidate] {
        let queries = artistPortraitQueries(artist)
        guard !queries.isEmpty, OnlineMaterialsPolicy.isEnabled(), client.connectivity.isOnline else { return [] }
        let key = artistPortraitKey(artist)
        let sources = orderedPortraitSources(key: key) +
            (OnlineMaterialsPolicy.isSupplementalArtEnabled() ? [.theAudioDB] : [])

        return (try? await permits.withPermit { [self] () async -> [ArtistPortraitCandidate] in
            let deadline = monotonicMillis() + artistPortraitLookupTimeoutMs
            var found: [ArtistPortraitCandidate] = []
            var seenURIs: Set<String> = []

            for source in sources {
                if Task.isCancelled || !OnlineMaterialsPolicy.isEnabled() { break }
                if remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil { break }
                if let host = Self.searchHost(for: source),
                   isSlowOverseasHost(host),
                   await client.circuitBreaker.isDegraded(host: host) {
                    continue
                }

                let urls = (try? await queryPortraitURLs(
                    queries: queries,
                    key: key,
                    source: source,
                    manual: true,
                    deadlineElapsedMs: deadline
                )) ?? []

                for remoteURLString in urls.prefix(4) {
                    if Task.isCancelled { break }
                    if remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil { break }
                    let optionFile = artworkCache.optionPortraitFileURL(remoteURL: remoteURLString)
                    if ArtworkCacheManager.usableArtworkFile(at: optionFile) {
                        let uri = optionFile.absoluteString
                        if seenURIs.insert(uri).inserted {
                            found.append(ArtistPortraitCandidate(
                                id: sha256Hex(uri),
                                artistName: artist,
                                imageUrl: uri,
                                source: source.metadataSource
                            ))
                        }
                        continue
                    }
                    guard let remoteURL = URL(string: remoteURLString),
                          let data = try? await fetchImageBytes(url: remoteURL, source: source, deadlineElapsedMs: deadline),
                          let storedURI = artworkCache.storeAutoPortrait(data: data, to: optionFile) else {
                        continue
                    }
                    if seenURIs.insert(storedURI).inserted {
                        found.append(ArtistPortraitCandidate(
                            id: sha256Hex(storedURI),
                            artistName: artist,
                            imageUrl: storedURI,
                            source: source.metadataSource
                        ))
                    }
                }
            }
            return found
        }) ?? []
    }

    public func resetBackoffAndRefresh(artists: [String]) async -> [String: String] {
        resetBackoff()
        let unique = deduplicatedOrdered(artists.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        var results: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for artist in unique {
                group.addTask { [self] in
                    let uri = await self.fetchPortrait(for: artist, forceRefresh: true)
                    return (artist, uri)
                }
            }
            for await (artist, uri) in group {
                if let uri { results[artist] = uri }
            }
        }
        return results
    }

    public func clearAutoCache() async {
        artworkCache.clearAutoPortraitCache()
    }

    // MARK: - Internal Network Execution

    private func attemptSource(
        source: PortraitSource,
        queries: [String],
        key: String,
        deadlineElapsedMs: Int64
    ) async -> (String?, PortraitLookupOutcome) {
        do {
            let urls = try await queryPortraitURLs(
                queries: queries,
                key: key,
                source: source,
                manual: false,
                deadlineElapsedMs: deadlineElapsedMs
            )
            if urls.isEmpty {
                return (nil, PortraitLookupOutcome(failure: .noMatch))
            }
            let targetFile = artworkCache.autoPortraitFileURL(artistKey: key)
            var lastOutcome = PortraitLookupOutcome(failure: .parse)
            for urlString in urls.prefix(2) {
                if Task.isCancelled { return (nil, PortraitLookupOutcome(failure: .transient)) }
                if remainingOperationTimeout(deadlineElapsedMs: deadlineElapsedMs, nowElapsedMs: monotonicMillis()) == nil {
                    lastOutcome = PortraitLookupOutcome(failure: .transient)
                    break
                }
                guard let url = URL(string: urlString) else { continue }
                do {
                    let bytes = try await fetchImageBytes(url: url, source: source, deadlineElapsedMs: deadlineElapsedMs)
                    if let stored = artworkCache.storeAutoPortrait(data: bytes, to: targetFile) {
                        return (stored, PortraitLookupOutcome(failure: .none, status: 200))
                    }
                    lastOutcome = PortraitLookupOutcome(failure: .parse, status: 200)
                } catch let WeakNetworkError.httpStatus(status, failure, retryAfterMs, _) {
                    lastOutcome = PortraitLookupOutcome(failure: failure, status: status, retryAfterMillis: retryAfterMs)
                } catch {
                    lastOutcome = PortraitLookupOutcome(failure: .transient)
                }
            }
            return (nil, lastOutcome)
        } catch let WeakNetworkError.httpStatus(status, failure, retryAfterMs, _) {
            return (nil, PortraitLookupOutcome(failure: failure, status: status, retryAfterMillis: retryAfterMs))
        } catch is CancellationError {
            return (nil, PortraitLookupOutcome(failure: .transient))
        } catch {
            return (nil, PortraitLookupOutcome(failure: .transient))
        }
    }

    public static func portraitTimeoutBudget(for source: PortraitSource) -> NetworkTimeoutBudget {
        switch source {
        case .deezer, .theAudioDB:
            return .overseasPortrait // 2.2s cap — never stall 8s on blocked/slow Deezer in Mainland China.
        case .netEase, .qqMusic:
            return .artistPortrait
        }
    }

    private static func searchHost(for source: PortraitSource) -> String? {
        switch source {
        case .netEase: return "music.163.com"
        case .qqMusic: return "c.y.qq.com"
        case .deezer: return "api.deezer.com"
        case .theAudioDB: return "www.theaudiodb.com"
        }
    }

    private func queryPortraitURLs(
        queries: [String],
        key: String,
        source: PortraitSource,
        manual: Bool,
        deadlineElapsedMs: Int64
    ) async throws -> [String] {
        var collected: [String] = []
        var sawSuccess = false
        var lastError: Error?
        let sourceTimeout = Self.portraitTimeoutBudget(for: source)
        let sourceDeadline = min(deadlineElapsedMs, monotonicMillis() + Int64(sourceTimeout.totalMillis))

        for query in queries {
            try Task.checkCancellation()
            if remainingOperationTimeout(deadlineElapsedMs: sourceDeadline, nowElapsedMs: monotonicMillis()) == nil {
                break
            }
            let encoded = urlEncodeQueryComponent(query)
            let urlString: String
            var headers = ["Accept": "application/json"]
            switch source {
            case .netEase:
                urlString = "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=100&limit=10&offset=0"
                headers["Referer"] = "https://music.163.com/"
            case .qqMusic:
                urlString = "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=\(encoded)&format=json"
                headers["Referer"] = "https://y.qq.com/"
            case .deezer:
                urlString = "https://api.deezer.com/search/artist?q=\(encoded)&limit=10"
            case .theAudioDB:
                guard OnlineMaterialsPolicy.isSupplementalArtEnabled() else {
                    throw WeakNetworkError.httpStatus(status: 403, failure: .permission, retryAfterMs: nil, redirectHost: nil)
                }
                urlString = "https://www.theaudiodb.com/api/v1/json/123/search.php?s=\(encoded)"
            }
            guard let url = URL(string: urlString) else { continue }

            do {
                let response = try await client.get(
                    url: url,
                    headers: headers,
                    timeout: sourceTimeout,
                    maxBytes: Self.jsonLimit,
                    maxRetries: 0,
                    deadlineElapsedMs: sourceDeadline
                )
                if response.status != 200 {
                    let failure = onlineLookupFailure(status: response.status)
                    let err = WeakNetworkError.httpStatus(
                        status: response.status,
                        failure: failure,
                        retryAfterMs: metadataRetryAfter(status: response.status, header: response.retryAfter),
                        redirectHost: response.redirectHost
                    )
                    lastError = err
                    if failure == .rateLimit || failure == .permission { break }
                    continue
                }
                guard let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                      let matched = extractArtistPortraits(json: json, normalizedArtist: key, source: source, manual: manual) else {
                    lastError = WeakNetworkError.httpStatus(status: 200, failure: .parse, retryAfterMs: nil, redirectHost: nil)
                    continue
                }
                sawSuccess = true
                if !matched.isEmpty {
                    collected.append(contentsOf: matched)
                    if !manual { return deduplicatedOrdered(collected) }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        if !collected.isEmpty { return deduplicatedOrdered(collected) }
        if sawSuccess { return [] }
        throw lastError ?? WeakNetworkError.transport("Portrait search failed")
    }

    private func fetchImageBytes(url: URL, source: PortraitSource, deadlineElapsedMs: Int64) async throws -> Data {
        var headers = ["Accept": "image/*"]
        if source == .qqMusic { headers["Referer"] = "https://y.qq.com/" }
        if source == .netEase { headers["Referer"] = "https://music.163.com/" }
        let response = try await client.get(
            url: url,
            headers: headers,
            timeout: Self.portraitTimeoutBudget(for: source),
            maxBytes: Self.imageLimit,
            maxRetries: 0,
            followSafeRedirects: { _, target in
                portraitUrl(target.absoluteString, source: source) != nil
            },
            deadlineElapsedMs: deadlineElapsedMs
        )
        if response.status != 200 {
            throw WeakNetworkError.httpStatus(
                status: response.status,
                failure: onlineLookupFailure(status: response.status),
                retryAfterMs: metadataRetryAfter(status: response.status, header: response.retryAfter),
                redirectHost: response.redirectHost
            )
        }
        return response.data
    }
}
