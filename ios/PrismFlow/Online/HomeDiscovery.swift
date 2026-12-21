import Foundation

// MARK: - Home Recommendations Mixer & Distinct Discovery Rails

private func normalizedDiscoveryText(_ text: String) -> String {
    text.precomposedStringWithCompatibilityMapping
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
}

private let unknownDiscoveryArtists: Set<String> = [
    "", "未知艺术家", "未知藝術家", "未知藝人", "unknown artist"
]

private let unknownDiscoveryAlbums: Set<String> = [
    "", "未知专辑", "未知專輯", "unknown album"
]

private func discoveryArtistNames(_ text: String) -> Set<String> {
    let sep = CharacterSet(charactersIn: ",，、/;；&＆")
    return Set(
        text.components(separatedBy: sep)
            .map(normalizedDiscoveryText)
            .filter { !unknownDiscoveryArtists.contains($0) }
    )
}

private func discoveryTrackKeys(_ track: CatalogTrack) -> Set<String> {
    var keys = Set<String>()
    let title = normalizedDiscoveryText(track.title)
    let people = discoveryArtistNames(track.artist)
    if !title.isEmpty && !people.isEmpty {
        keys.insert("song:\(title):\(people.sorted().joined(separator: "|"))")
    }
    if let p = track.provider.map(normalizedDiscoveryText), !p.isEmpty,
       let pid = track.providerTrackId, !pid.isEmpty {
        keys.insert("provider:\(p):\(pid)")
    }
    if keys.isEmpty {
        keys.insert("id:\(track.id)")
    }
    return keys
}

private func discoveryRichnessScore(_ track: CatalogTrack) -> Int {
    var score = 0
    if track.isLocal { score += 4 }
    let normalizedProvider = normalizeOnlineProvider(track.provider)
    let hasPinnedProvider = normalizedProvider != "online" &&
        !(track.providerTrackId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    if hasPinnedProvider { score += 4 }
    if let uri = track.playbackUri?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
       uri.hasPrefix("https://") || uri.hasPrefix("http://") || uri.hasPrefix("file://") {
        score += 2
    }
    if !(track.artworkUri?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
        score += 2
    }
    if track.durationMs > 0 { score += 1 }
    return score
}

private func distinctDiscoverySongs(_ items: [CatalogTrack]) -> [CatalogTrack] {
    var seenKeyToIndex: [String: Int] = [:]
    var out: [CatalogTrack] = []
    for item in items {
        let keys = discoveryTrackKeys(item)
        if let existingIdx = keys.compactMap({ seenKeyToIndex[$0] }).first {
            if discoveryRichnessScore(item) > discoveryRichnessScore(out[existingIdx]) {
                out[existingIdx] = item
                for k in keys { seenKeyToIndex[k] = existingIdx }
            }
        } else {
            let idx = out.count
            out.append(item)
            for k in keys { seenKeyToIndex[k] = idx }
        }
    }
    return out
}

private func discoveryAlbumName(_ track: CatalogTrack) -> String? {
    let norm = normalizedDiscoveryText(track.album)
    return unknownDiscoveryAlbums.contains(norm) ? nil : norm
}

private struct HomeCandidate {
    let track: CatalogTrack
    let score: Int
    let fromLibrary: Bool
}

public func mixHomeRecommendations(
    feed: PublicHomeFeed?,
    library: CatalogSnapshot,
    history: [CatalogTrack],
    online: Bool,
    batch: Int = 0,
    previous: Set<String> = [],
    limit: Int = 7
) -> HomeRecommendations {
    let count = min(max(limit, 0), 15)
    let playableLibrary = distinctDiscoverySongs(library.tracks.filter { $0.isLocal && $0.isPlayable })

    var taste: [String: Int] = [:]
    var albums = Set<String>()
    func seed(_ tracks: [CatalogTrack], weight: Int) {
        for track in tracks {
            for a in discoveryArtistNames(track.artist) {
                taste[a] = min(80, (taste[a] ?? 0) + weight)
            }
            if let al = discoveryAlbumName(track) { albums.insert(al) }
        }
    }
    if !playableLibrary.isEmpty {
        seed(playableLibrary, weight: 1)
        seed(library.favorites, weight: 3)
        seed(Array(history.prefix(20)), weight: 2)
    }

    let known = Set(playableLibrary.flatMap(discoveryTrackKeys))
    let chart = feed?.trending?.tracks ?? []
    let chartKeys = Set(chart.flatMap(discoveryTrackKeys))

    let discovery: [CatalogTrack]
    if online {
        let pool = ((feed?.explore ?? []) + (feed?.channels ?? []))
            .flatMap(\.tracks)
            .filter(\.isPlayable)
        discovery = distinctDiscoverySongs(pool).filter { row in
            discoveryTrackKeys(row).allSatisfy { !chartKeys.contains($0) && !known.contains($0) }
        }
    } else {
        discovery = []
    }

    let recent = Set(history.prefix(15).flatMap(discoveryTrackKeys))
    var candidates: [HomeCandidate] = discovery.map { track in
        let fit = discoveryArtistNames(track.artist).reduce(0) { $0 + (taste[$1] ?? 0) } * 3 +
            (discoveryAlbumName(track).map { albums.contains($0) ? 1 : 0 } ?? 0)
        return HomeCandidate(track: track, score: fit > 0 ? 50 + fit : 0, fromLibrary: fit > 0)
    } + playableLibrary.map { track in
        let favBonus = library.favoriteIds.contains(track.id) ? 2 : 0
        let recentPenalty = discoveryTrackKeys(track).contains(where: { recent.contains($0) }) ? 5 : 0
        return HomeCandidate(track: track, score: 12 + favBonus - recentPenalty, fromLibrary: true)
    }

    if online && candidates.count < count {
        var seenKeys = Set(candidates.flatMap { discoveryTrackKeys($0.track) })
        seenKeys.formUnion(known)
        let extra = distinctDiscoverySongs(chart.filter(\.isPlayable))
            .filter { discoveryTrackKeys($0).isDisjoint(with: seenKeys) }
            .map { HomeCandidate(track: $0, score: -1, fromLibrary: false) }
        candidates.append(contentsOf: extra)
    }

    func deterministicTieHash(_ id: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for byte in "\(id):\(batch)".utf8 {
            h ^= UInt64(byte)
            h &*= 1099511628211
        }
        // SplitMix64 finalizer ensures full bit avalanche across batch = 0, 1, 2, 3...
        h ^= h >> 33
        h &*= 0xff51afd7ed558ccd
        h ^= h >> 33
        h &*= 0xc4ceb9fe1a85ec53
        h ^= h >> 33
        return h
    }

    func broadTasteBand(_ score: Int) -> Int {
        if score >= 50 { return 2 }
        if score > 0 { return 1 }
        if score == 0 { return 0 }
        return -1
    }

    let ranked = candidates.sorted { lhs, rhs in
        if batch > 0 {
            // "换一批": ALWAYS rank unseen tracks strictly before previously shown tracks so
            // personalized taste scores never pin slots 1..6 across refreshes!
            if !previous.isEmpty {
                let lPrev = previous.contains(lhs.track.id)
                let rPrev = previous.contains(rhs.track.id)
                if lPrev != rPrev { return !lPrev && rPrev }
            }
            let lBand = broadTasteBand(lhs.score)
            let rBand = broadTasteBand(rhs.score)
            if lBand != rBand { return lBand > rBand }
            return deterministicTieHash(lhs.track.id) < deterministicTieHash(rhs.track.id)
        }

        // Initial Home load (batch == 0): crisp taste-weighted personalization
        let lBucket = Int(floor(Double(lhs.score) / 5.0))
        let rBucket = Int(floor(Double(rhs.score) / 5.0))
        if lBucket != rBucket { return lBucket > rBucket }
        let lPrev = previous.contains(lhs.track.id)
        let rPrev = previous.contains(rhs.track.id)
        if lPrev != rPrev { return !lPrev && rPrev }
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return deterministicTieHash(lhs.track.id) < deterministicTieHash(rhs.track.id)
    }

    var chosen: [HomeCandidate] = []
    var seen = Set<String>()
    var artistCounts: [String: Int] = [:]

    for maxPerArtist in [2, Int.max] {
        for cand in ranked {
            if chosen.count == count { break }
            let keys = discoveryTrackKeys(cand.track)
            let names = discoveryArtistNames(cand.track.artist)
            if !keys.isDisjoint(with: seen) || names.contains(where: { (artistCounts[$0] ?? 0) >= maxPerArtist }) {
                continue
            }
            chosen.append(cand)
            seen.formUnion(keys)
            for n in names { artistCounts[n, default: 0] += 1 }
        }
    }

    return HomeRecommendations(tracks: chosen.map(\.track), fromLibrary: chosen.contains(where: \.fromLibrary))
}

private struct ChannelTheme {
    let zh: String
    let tw: String
    let en: String
    let detailZh: String
    let detailTw: String
    let detailEn: String

    func title(language: String) -> String {
        switch language {
        case "zh-Hans": return zh
        case "zh-Hant": return tw
        default: return en
        }
    }

    func detail(language: String) -> String {
        switch language {
        case "zh-Hans": return detailZh
        case "zh-Hant": return detailTw
        default: return detailEn
        }
    }
}

private let homeChannelThemes: [String: ChannelTheme] = [
    "style-ambient": ChannelTheme(zh: "留白时刻", tw: "留白時刻", en: "Quiet Corner", detailZh: "氛围音乐，给自己一点留白", detailTw: "氛圍音樂，給自己一點留白", detailEn: "Ambient tracks with room to breathe"),
    "style-electronic": ChannelTheme(zh: "电子夜航", tw: "電子夜航", en: "Night Drive", detailZh: "电子和合成器节拍", detailTw: "電子與合成器節拍", detailEn: "Electronic music and synth-driven rhythms"),
    "style-hiphop": ChannelTheme(zh: "街头节拍", tw: "街頭節拍", en: "Street Rhythms", detailZh: "说唱与嘻哈节拍", detailTw: "說唱與嘻哈節拍", detailEn: "Rap and hip-hop beats"),
    "style-indie": ChannelTheme(zh: "独立放映室", tw: "獨立放映室", en: "Indie Corner", detailZh: "探索独立音乐人的声音", detailTw: "探索獨立音樂人的聲音", detailEn: "Discover independent voices"),
    "style-jazz": ChannelTheme(zh: "爵士小馆", tw: "爵士小館", en: "Jazz Room", detailZh: "爵士与即兴", detailTw: "爵士與即興", detailEn: "Jazz and improvisation")
]

public extension PublicHomeFeed {
    func distinctRails(language: String = "zh-Hans") -> HomeRails {
        var claimed = Set<String>()
        var playableByKey: [String: CatalogTrack] = [:]
        for track in (explore + channels).flatMap(\.tracks) where track.isPlayable {
            for key in discoveryTrackKeys(track) {
                if let existing = playableByKey[key] {
                    if discoveryRichnessScore(track) > discoveryRichnessScore(existing) {
                        playableByKey[key] = track
                    }
                } else {
                    playableByKey[key] = track
                }
            }
        }

        func take(_ section: PublicHomeSection) -> PublicHomeSection? {
            let rows = section.tracks.map { row -> CatalogTrack in
                let best = discoveryTrackKeys(row)
                    .compactMap { playableByKey[$0] }
                    .max { discoveryRichnessScore($0) < discoveryRichnessScore($1) }
                if let best, row.playbackUri == nil || discoveryRichnessScore(best) > discoveryRichnessScore(row) {
                    return best
                }
                return row
            }
            let unique = distinctDiscoverySongs(rows).filter { discoveryTrackKeys($0).isDisjoint(with: claimed) }
            guard !unique.isEmpty else { return nil }
            for item in unique { claimed.formUnion(discoveryTrackKeys(item)) }
            return PublicHomeSection(id: section.id, title: section.title, subtitle: section.subtitle, tracks: unique)
        }

        let themedSources = explore.filter { source in
            homeChannelThemes[source.id] != nil &&
                distinctDiscoverySongs(source.tracks.filter(\.isPlayable)).count >= 2
        }
        let themedIds = Set(themedSources.map(\.id))

        let newChannels: [PublicHomeSection] = themedSources.compactMap { source in
            guard let theme = homeChannelThemes[source.id], var taken = take(source) else { return nil }
            taken.title = theme.title(language: language)
            taken.subtitle = theme.detail(language: language)
            return taken
        }
        let restExplore = explore.filter { !themedIds.contains($0.id) }.compactMap(take)
        let originalById = Dictionary(
            uniqueKeysWithValues: channels.sorted { $0.tracks.count < $1.tracks.count }.compactMap(take).map { ($0.id, $0) }
        )
        let orderedOriginal = channels.compactMap { originalById[$0.id] }
        return HomeRails(channels: newChannels + orderedOriginal, explore: restExplore)
    }
}
