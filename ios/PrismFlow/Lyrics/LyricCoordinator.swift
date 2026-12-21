import Foundation

// MARK: - Lyric Lookup Retry Policy

public let lyricLookupTotalTimeoutMs: Int64 = 12_000
public let lyricLineGraceMs: Int64 = 3_800

/// Automatic retry helper: retries transient network/timeout/provider failures at 1.5s & 6.0s;
/// never retries rate-limit, mismatch, or definitive misses, and stops immediately on track switch.
public func lookupLyricsWithRetry(
    automatic: Bool,
    isCurrent: @escaping @Sendable () -> Bool,
    pause: @escaping @Sendable (Int64) async throws -> Void = { ms in
        try await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000)
    },
    totalTimeoutMs: Int64 = lyricLookupTotalTimeoutMs,
    lookup: @escaping @Sendable () async -> OnlineLyricResult
) async -> OnlineLyricResult? {
    let deadline = monotonicMillis() + max(1, totalTimeoutMs)
    let backoffs: [Int64] = [1_500, 6_000]
    var attempt = 0

    while true {
        if Task.isCancelled || !isCurrent() { return nil }
        if remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()) == nil {
            return .unavailable(.timeout)
        }
        let value = await lookup()
        if Task.isCancelled || !isCurrent() { return nil }
        if !automatic { return value }
        guard case let .unavailable(issue) = value,
              attempt < backoffs.count,
              issue == .network || issue == .timeout || issue == .provider else {
            return value
        }
        let delayMs = backoffs[attempt]
        attempt += 1
        guard let remaining = remainingOperationTimeout(deadlineElapsedMs: deadline, nowElapsedMs: monotonicMillis()),
              remaining > delayMs else {
            return value
        }
        do {
            try await pause(delayMs)
        } catch {
            return nil
        }
    }
}

/// Maps an OnlineLyricIssue to user-facing LyricAvailability without misreporting timeout/rate-limit/ambiguous as "not found".
public func lyricAvailability(for issue: OnlineLyricIssue) -> LyricAvailability {
    switch issue {
    case .notFound, .instrumental, .notSynchronized: return .notFound
    case .ambiguous, .mismatch: return .ambiguous
    case .throttled: return .rateLimited
    case .accessDenied: return .permissionDenied
    case .invalidResponse: return .parseFailure
    case .network, .timeout, .provider: return .retryable
    }
}

// MARK: - Lyric Source Preferences (Wired from AppSettings / LyricsSettingsView)

public struct LyricSourcePreferences: Equatable, Sendable {
    public var amll: Bool
    public var unisonTtmlHubs: Bool
    public var netEase: Bool
    public var qqPublicLrc: Bool
    public var lrclib: Bool

    public init(
        amll: Bool = true,
        unisonTtmlHubs: Bool = true,
        netEase: Bool = true,
        qqPublicLrc: Bool = true,
        lrclib: Bool = true
    ) {
        self.amll = amll
        self.unisonTtmlHubs = unisonTtmlHubs
        self.netEase = netEase
        self.qqPublicLrc = qqPublicLrc
        self.lrclib = lrclib
    }

    public init(settings: AppSettings) {
        self.amll = settings.amllLyricsEnabled
        self.unisonTtmlHubs = settings.unisonLyricsEnabled
        self.netEase = settings.netEaseLyricsEnabled
        self.qqPublicLrc = settings.qqLyricsEnabled
        self.lrclib = settings.lrcLibLyricsEnabled
    }

    public static let allEnabled = LyricSourcePreferences()
}

// MARK: - Concurrent Online Lyric Sources & Coordinator

public typealias LyricSourceLookup = @Sendable (OnlineLyricKey) async -> OnlineLyricResult

public struct LyricPickerSearchPlan: Equatable, Sendable {
    public let queryTitle: String
    public let queryArtist: String
    public let isArtistOnly: Bool
    public let key: OnlineLyricKey

    public init(queryTitle: String, queryArtist: String, isArtistOnly: Bool, key: OnlineLyricKey) {
        self.queryTitle = queryTitle
        self.queryArtist = queryArtist
        self.isArtistOnly = isArtistOnly
        self.key = key
    }
}

public final class LyricCoordinator: OnlineLyricsServiceProtocol, @unchecked Sendable {
    public static let shared = LyricCoordinator()

    private let amll: AmllOnlineLyrics
    private let ttmlHubs: CommunityTtmlHubLyrics
    private let netEase: DesktopNetEaseLyrics
    private let chinaPublicLrc: ChinaPublicLrcLyrics
    private let lrclib: OfficialOnlineLyrics
    private let gdStudio: GDStudioClient
    private let sourceTimeoutMs: Int64
    private let lineGraceMs: Int64
    private let translationBackfillGraceMs: Int64
    private let prefsLock = NSLock()
    private var _sourcePreferencesProvider: @Sendable () -> LyricSourcePreferences = { .allEnabled }

    public var sourcePreferencesProvider: @Sendable () -> LyricSourcePreferences {
        get { prefsLock.withLock { _sourcePreferencesProvider } }
        set { prefsLock.withLock { _sourcePreferencesProvider = newValue } }
    }

    public func setSourcePreferencesProvider(_ provider: @escaping @Sendable () -> LyricSourcePreferences) {
        sourcePreferencesProvider = provider
    }

    public init(
        amll: AmllOnlineLyrics = .shared,
        ttmlHubs: CommunityTtmlHubLyrics = .shared,
        netEase: DesktopNetEaseLyrics = .shared,
        chinaPublicLrc: ChinaPublicLrcLyrics = .shared,
        lrclib: OfficialOnlineLyrics = .shared,
        gdStudio: GDStudioClient = .shared,
        sourceTimeoutMs: Int64 = 8_000,
        lineGraceMs: Int64 = lyricLineGraceMs,
        translationBackfillGraceMs: Int64 = 1_200
    ) {
        self.amll = amll
        self.ttmlHubs = ttmlHubs
        self.netEase = netEase
        self.chinaPublicLrc = chinaPublicLrc
        self.lrclib = lrclib
        self.gdStudio = gdStudio
        self.sourceTimeoutMs = sourceTimeoutMs
        self.lineGraceMs = lineGraceMs
        self.translationBackfillGraceMs = translationBackfillGraceMs
    }

    /// Call immediately whenever automatic metadata enrichment or manual cover pick fills a track's artist/album.
    public func invalidateNegativeCaches() async {
        await netEase.clearNegativeCache()
        await chinaPublicLrc.clearNegativeCache()
        await lrclib.clearNegativeCache()
    }

    // MARK: - OnlineLyricsServiceProtocol

    public func fetchLyrics(
        for track: CatalogTrack,
        key: OnlineLyricKey,
        localFallback: LocalLyricText? = nil
    ) async -> OnlineLyricResult {
        await resolveLyrics(
            for: track,
            key: key,
            manualLyricContent: nil,
            localFallback: localFallback,
            isCurrent: { true },
            onProvisionalLines: nil
        ) ?? .unavailable(.timeout)
    }

    /// Full precedence coordinator:
    /// 1. Manual lyrics (if supplied)
    /// 2. Local sidecar/embedded word-timed lyrics
    /// 3. Concurrent online race (AMLL + NetEase YRC + LRCLIB + GDStudio) with 3.8s line fallback preview and instant word upgrade.
    public func resolveLyrics(
        for track: CatalogTrack,
        key: OnlineLyricKey,
        manualLyricContent: String? = nil,
        localFallback: LocalLyricText? = nil,
        automatic: Bool = true,
        isCurrent: @escaping @Sendable () -> Bool = { true },
        onProvisionalLines: (@Sendable ([TimedLyric], [String], OnlineLyricCredit?) -> Void)? = nil
    ) async -> OnlineLyricResult? {
        // 1. Manual lyrics always take absolute priority.
        if let manual = manualLyricContent, !manual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsed = parseLocalLyricText(manual)
            if !parsed.isEmpty {
                return .found(lines: parsed.lines, plainLines: parsed.plainLines)
            }
        }

        // 2. Local sidecar or embedded word-timed lyrics win immediately.
        let effectiveLocal: LocalLyricText
        if let localFallback, !localFallback.isEmpty {
            effectiveLocal = localFallback
        } else if track.isLocal, let uri = track.playbackUri, let fileURL = URL(string: uri) {
            effectiveLocal = loadLocalSidecarLyrics(forAudioURL: fileURL)
        } else {
            effectiveLocal = LocalLyricText()
        }

        if effectiveLocal.lines.hasWordTiming {
            return .found(lines: effectiveLocal.lines, plainLines: effectiveLocal.plainLines)
        }

        let localFound: OnlineLyricResult? = effectiveLocal.isEmpty
            ? nil
            : .found(lines: effectiveLocal.lines, plainLines: effectiveLocal.plainLines)

        guard OnlineMaterialsPolicy.isEnabled() else {
            return localFound ?? .unavailable(.accessDenied)
        }

        let providerTrackId = netEaseTrackId(from: track)
        let qqSongMid = (track.provider?.caseInsensitiveCompare("qq") == .orderedSame) ? track.providerTrackId : nil
        let amllIds = AmllIds.from(track: track)
        let prefs = sourcePreferencesProvider()

        var sources: [(name: String, lookup: LyricSourceLookup)] = []
        if prefs.amll {
            sources.append(("amll", { [amll] k in
                let first = await amll.get(k, ids: amllIds)
                if case .found = first { return first }
                if case let .unavailable(issue) = first,
                   issue == .throttled || issue == .accessDenied || issue == .timeout || issue == .network {
                    return first
                }
                guard amllIds.appleMusicIds.isEmpty, !Task.isCancelled else { return first }
                guard let identity = await AppleMusicCatalogService.shared.resolveIdentity(for: k),
                      !identity.appleMusicIds.isEmpty || identity.localizedLyricKey(comparedTo: k) != nil else {
                    return first
                }
                let altKeys = identity.localizedLyricKey(comparedTo: k).map { [$0] } ?? []
                return await amll.get(
                    k,
                    ids: AmllIds(appleMusicIds: identity.appleMusicIds),
                    alternateKeys: altKeys,
                    skipPrimarySearch: true
                )
            }))
            sources.append(("amll-static", { [ttmlHubs] k in
                await ttmlHubs.lookupAmllStatic(for: k, ids: amllIds)
            }))
        }
        if prefs.unisonTtmlHubs {
            sources.append(("community-ttml", { [ttmlHubs] k in
                await ttmlHubs.lookupCommunityTtmlHubs(for: k, directAppleMusicIds: amllIds.appleMusicIds)
            }))
        }
        if prefs.netEase {
            sources.append(("netease-lyrics", { [netEase] k in await netEase.lookup(k, providerTrackId: providerTrackId).result }))
        }
        if prefs.qqPublicLrc {
            sources.append(("qq-kugou-lrc", { [chinaPublicLrc] k in await chinaPublicLrc.get(k, qqSongMid: qqSongMid) }))
        }
        if prefs.lrclib {
            sources.append(("lrclib", { [lrclib] k in await lrclib.get(k) }))
        }

        if sources.isEmpty {
            return localFound ?? .unavailable(.notFound)
        }
        let activeSources = sources

        return await lookupLyricsWithRetry(automatic: automatic, isCurrent: isCurrent) { [self] in
            let primaryResult = await self.raceSources(
                sources: activeSources,
                key: key,
                localFallback: localFound,
                onProvisionalLines: onProvisionalLines
            )
            // Return immediately when primary sources produced synced lyrics (or definitive instrumental).
            if case let .found(lines, _, _) = primaryResult, !lines.isEmpty {
                return primaryResult
            }
            if case .unavailable(.instrumental) = primaryResult {
                return primaryResult
            }
            // Demote gdstudio-lyrics strictly to fallback-only (and skip silently when cooled down after HTTP 429).
            if !Task.isCancelled, isCurrent(), !(await self.gdStudio.isBackgroundThrottled()) {
                let gdOutcome = await self.runBoundedSource(
                    name: "gdstudio-lyrics",
                    lookup: { [gdStudio = self.gdStudio] k in
                        await gdStudio.fetchLyrics(for: k, preferredProvider: track.provider, trackId: track.providerTrackId)
                    },
                    key: key
                )
                if case let .found(lines, plainLines, credit) = gdOutcome, !lines.isEmpty || !plainLines.isEmpty {
                    return .found(lines: lines, plainLines: plainLines, credit: credit)
                }
            }
            return primaryResult
        }
    }

    public func searchCandidates(for track: CatalogTrack, key: OnlineLyricKey) async -> [OnlineLyricCandidate] {
        guard OnlineMaterialsPolicy.isEnabled() else { return [] }
        let prefs = sourcePreferencesProvider()
        let qqSongMid = (track.provider?.caseInsensitiveCompare("qq") == .orderedSame) ? track.providerTrackId : nil

        async let netEaseList: [OnlineLyricCandidate] = prefs.netEase ? await netEase.searchCandidates(for: key) : []
        async let lrclibList: [OnlineLyricCandidate] = prefs.lrclib ? await lrclib.searchCandidates(for: key) : []
        async let qqKugouList: [OnlineLyricCandidate] = prefs.qqPublicLrc ? await chinaPublicLrc.searchCandidates(for: key, qqSongMid: qqSongMid) : []
        async let amllSingle: OnlineLyricCandidate? = {
            guard prefs.amll else { return nil }
            let trackIds = AmllIds.from(track: track)
            var res = await amll.get(key, ids: trackIds)
            var shouldSkipPass2 = false
            switch res {
            case .found:
                shouldSkipPass2 = true
            case let .unavailable(issue):
                shouldSkipPass2 = issue == .throttled || issue == .accessDenied || issue == .timeout || issue == .network
            }
            if !shouldSkipPass2, trackIds.appleMusicIds.isEmpty,
               let identity = await AppleMusicCatalogService.shared.resolveIdentity(for: key),
               !identity.appleMusicIds.isEmpty || identity.localizedLyricKey(comparedTo: key) != nil {
                let altKeys = identity.localizedLyricKey(comparedTo: key).map { [$0] } ?? []
                res = await amll.get(
                    key,
                    ids: AmllIds(appleMusicIds: identity.appleMusicIds),
                    alternateKeys: altKeys,
                    skipPrimarySearch: true
                )
            }
            if case let .found(lines, plainLines, credit) = res, !lines.isEmpty || !plainLines.isEmpty {
                return OnlineLyricCandidate(
                    id: "amll:\(key.title):\(key.artist ?? "")",
                    title: key.title,
                    artist: key.artist ?? track.artist,
                    album: key.album ?? track.album,
                    durationMs: track.durationMs,
                    sourceName: "AMLL 逐字歌词",
                    lines: lines,
                    plainLines: plainLines,
                    credit: credit
                )
            }
            return nil
        }()
        async let communitySingle: OnlineLyricCandidate? = {
            guard prefs.unisonTtmlHubs else { return nil }
            let trackIds = AmllIds.from(track: track)
            let res = await ttmlHubs.lookupCommunityTtmlHubs(for: key, directAppleMusicIds: trackIds.appleMusicIds)
            if case let .found(lines, plainLines, credit) = res, !lines.isEmpty || !plainLines.isEmpty {
                return OnlineLyricCandidate(
                    id: "community-ttml:\(key.title):\(key.artist ?? "")",
                    title: key.title,
                    artist: key.artist ?? track.artist,
                    album: key.album ?? track.album,
                    durationMs: track.durationMs,
                    sourceName: credit?.sourceName ?? "社区 TTML 逐字歌词",
                    lines: lines,
                    plainLines: plainLines,
                    credit: credit
                )
            }
            return nil
        }()

        var combined: [OnlineLyricCandidate] = []
        if let amllHit = await amllSingle { combined.append(amllHit) }
        if let hubHit = await communitySingle { combined.append(hubHit) }
        combined.append(contentsOf: await netEaseList)
        combined.append(contentsOf: await qqKugouList)
        combined.append(contentsOf: await lrclibList)

        return Self.dedupeAndRankCandidates(combined, targetDurationMs: track.durationMs, limit: 15)
    }

    // MARK: - Editable & Artist-Only Online Lyric Picker Search (Translated-Title Rescue)

    /// Builds a deterministic search plan for `LyricPickerSheet`.
    /// When `artistOnly == true` (or `queryTitle` is empty while `queryArtist` is non-empty),
    /// produces an artist-focused key (`OnlineLyricKey(title: cleanArtist, artist: cleanArtist)`)
    /// so translated/romanized songs can be matched directly from the artist's original-language catalog.
    public static func buildSearchPlan(
        for track: CatalogTrack,
        queryTitle: String,
        queryArtist: String,
        artistOnly: Bool
    ) -> LyricPickerSearchPlan? {
        let cleanTitle = queryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = queryArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveArtistOnly = artistOnly || (cleanTitle.isEmpty && !cleanArtist.isEmpty)

        if effectiveArtistOnly {
            guard !cleanArtist.isEmpty else { return nil }
            let key = OnlineLyricKey(title: cleanArtist, artist: cleanArtist)
            return LyricPickerSearchPlan(
                queryTitle: "",
                queryArtist: cleanArtist,
                isArtistOnly: true,
                key: key
            )
        }

        let effectiveTitle = cleanTitle.isEmpty ? track.title.trimmingCharacters(in: .whitespacesAndNewlines) : cleanTitle
        guard !effectiveTitle.isEmpty else { return nil }

        let sameAsTrackTitle = OnlineLyricKey.canonical(effectiveTitle) == OnlineLyricKey.canonical(track.title)
        let albumHint: String? = (sameAsTrackTitle && !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? track.album
            : nil
        let durationSec: Double? = (sameAsTrackTitle && track.durationMs >= 1_000 && track.durationMs <= 3_600_000)
            ? Double(track.durationMs) / 1000.0
            : nil
        let key = OnlineLyricKey(
            title: effectiveTitle,
            artist: cleanArtist.isEmpty ? nil : cleanArtist,
            album: albumHint,
            durationSeconds: durationSec
        )
        return LyricPickerSearchPlan(
            queryTitle: effectiveTitle,
            queryArtist: cleanArtist,
            isArtistOnly: false,
            key: key
        )
    }

    /// Parses an LRCLIB `/api/search?artist_name=...` JSON array into `OnlineLyricCandidate` items
    /// with relaxed title-matching so an artist's original Japanese/Korean/English catalog surfaces cleanly.
    public static func parseLrclibArtistCandidates(
        data: Data,
        queryArtist: String,
        limit: Int = 10
    ) -> [OnlineLyricCandidate] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], !rows.isEmpty else {
            return []
        }
        let cleanArtist = queryArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let normQuery = normalizeTrackTag(cleanArtist)

        var matched: [OnlineLyricCandidate] = []
        var fallback: [OnlineLyricCandidate] = []
        for row in rows.prefix(24) {
            if jsonBool(row["instrumental"]) { continue }
            let id = jsonInt64(row["id"])
            let rawTitle = {
                let tn = jsonString(row["trackName"])
                return tn.isEmpty ? jsonString(row["name"]) : tn
            }()
            let rawArtist = jsonString(row["artistName"])
            let rawAlbum = jsonString(row["albumName"])
            guard id > 0, !rawTitle.isEmpty, !rawArtist.isEmpty else { continue }

            let durationSec = jsonDouble(row["duration"]) ?? 0
            let ceilingMs = durationSec > 0 ? Int64((durationSec + 2.0) * 1000.0) : 3_600_000
            let synced = (row["syncedLyrics"] as? String) ?? ""
            let plain = (row["plainLyrics"] as? String) ?? ""
            guard synced.count <= 96 * 1024, plain.count <= 96 * 1024 else { continue }

            let timedLines = Array(
                parseLrc(synced)
                    .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.startMs <= ceilingMs }
                    .prefix(2_000)
            )
            let plainLines: [String] = timedLines.isEmpty
                ? Array(
                    plain.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .prefix(2_000)
                )
                : []
            guard !timedLines.isEmpty || !plainLines.isEmpty else { continue }

            let candidate = OnlineLyricCandidate(
                id: "lrclib-artist:\(id)",
                title: rawTitle,
                artist: rawArtist,
                album: rawAlbum,
                durationMs: durationSec > 0 ? Int64(durationSec * 1000.0) : 0,
                sourceName: "LRCLIB",
                lines: timedLines,
                plainLines: plainLines,
                credit: nil
            )

            let normArtist = normalizeTrackTag(rawArtist)
            let artistMatches = cleanArtist.isEmpty
                || sameArtistEntity(cleanArtist, rawArtist)
                || (!normQuery.isEmpty && (normArtist.contains(normQuery) || normQuery.contains(normArtist)))
            if artistMatches {
                matched.append(candidate)
            } else {
                fallback.append(candidate)
            }
        }

        let selected = matched.isEmpty ? fallback : matched
        return Array(selected.prefix(max(1, limit)))
    }

    /// Deduplicates candidates across lyric sources and ranks them by:
    /// 1. Duration affinity to `targetDurationMs` (floats original-language match of a translated track to the top!)
    /// 2. Word-synced > line-synced > plain text
    /// 3. Non-empty lyric line count
    public static func dedupeAndRankCandidates(
        _ candidates: [OnlineLyricCandidate],
        targetDurationMs: Int64 = 0,
        limit: Int = 15
    ) -> [OnlineLyricCandidate] {
        guard !candidates.isEmpty, limit > 0 else { return [] }

        func qualityRank(_ cand: OnlineLyricCandidate) -> Int {
            if cand.hasWordTiming { return 3 }
            if !cand.lines.isEmpty { return 2 }
            if !cand.plainLines.isEmpty { return 1 }
            return 0
        }

        func durationAffinityBucket(_ cand: OnlineLyricCandidate) -> Int {
            guard targetDurationMs >= 30_000, cand.durationMs >= 30_000 else { return 0 }
            let delta = abs(cand.durationMs - targetDurationMs)
            if delta <= 4_000 { return 2 }
            if delta <= 10_000 { return 1 }
            return 0
        }

        var byKey: [String: OnlineLyricCandidate] = [:]
        var orderedKeys: [String] = []
        for cand in candidates {
            guard !cand.lines.isEmpty || !cand.plainLines.isEmpty else { continue }
            let normTitle = normalizeTrackTag(cand.title)
            let normArtist = normalizeTrackTag(cand.artist)
            let dedupeKey = "\(cand.sourceName.lowercased())|\(normTitle.isEmpty ? cand.id : normTitle)|\(normArtist)"
            if let existing = byKey[dedupeKey] {
                let newQ = qualityRank(cand)
                let oldQ = qualityRank(existing)
                if newQ > oldQ || (newQ == oldQ && cand.lines.count > existing.lines.count) {
                    byKey[dedupeKey] = cand
                }
            } else {
                byKey[dedupeKey] = cand
                orderedKeys.append(dedupeKey)
            }
        }

        let unique = orderedKeys.compactMap { byKey[$0] }
        let sorted = unique.sorted { lhs, rhs in
            let lDur = durationAffinityBucket(lhs)
            let rDur = durationAffinityBucket(rhs)
            if lDur != rDur { return lDur > rDur }
            let lQ = qualityRank(lhs)
            let rQ = qualityRank(rhs)
            if lQ != rQ { return lQ > rQ }
            if lhs.lines.count != rhs.lines.count { return lhs.lines.count > rhs.lines.count }
            return lhs.plainLines.count > rhs.plainLines.count
        }
        return Array(sorted.prefix(limit))
    }

    public func searchCandidates(
        for track: CatalogTrack,
        queryTitle: String,
        queryArtist: String,
        artistOnly: Bool
    ) async -> [OnlineLyricCandidate] {
        guard OnlineMaterialsPolicy.isEnabled() else { return [] }
        guard let plan = Self.buildSearchPlan(
            for: track,
            queryTitle: queryTitle,
            queryArtist: queryArtist,
            artistOnly: artistOnly
        ) else {
            return []
        }

        let prefs = sourcePreferencesProvider()
        if plan.isArtistOnly {
            return await searchArtistCatalogCandidates(
                artist: plan.queryArtist,
                targetDurationMs: track.durationMs,
                prefs: prefs
            )
        }

        // When user edited title/artist away from original track metadata, avoid stale provider IDs.
        let sameTitle = OnlineLyricKey.canonical(plan.queryTitle) == OnlineLyricKey.canonical(track.title)
        let sameArtist = plan.queryArtist.isEmpty
            || OnlineLyricKey.canonical(plan.queryArtist) == OnlineLyricKey.canonical(track.artist)
        let queryTrack: CatalogTrack
        if sameTitle && sameArtist {
            queryTrack = track
        } else {
            queryTrack = CatalogTrack(
                id: track.id,
                title: plan.queryTitle,
                artist: plan.queryArtist,
                album: "",
                durationMs: track.durationMs,
                artworkUri: track.artworkUri,
                playbackUri: nil,
                provider: nil,
                providerTrackId: nil,
                isLocal: false
            )
        }

        var combined = await searchCandidates(for: queryTrack, key: plan.key)
        if combined.count < 3 && !Task.isCancelled {
            let keyword = [plan.queryTitle, plan.queryArtist]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !keyword.isEmpty {
                let relaxed = await searchRelaxedKeywordCandidates(
                    keyword: keyword,
                    preferredArtist: plan.queryArtist,
                    targetDurationMs: track.durationMs,
                    prefs: prefs
                )
                combined.append(contentsOf: relaxed)
            }
        }
        return Self.dedupeAndRankCandidates(combined, targetDurationMs: track.durationMs, limit: 15)
    }

    private func searchArtistCatalogCandidates(
        artist: String,
        targetDurationMs: Int64,
        prefs: LyricSourcePreferences
    ) async -> [OnlineLyricCandidate] {
        async let neCandidates: [OnlineLyricCandidate] = prefs.netEase
            ? await fetchNetEaseCatalogCandidates(query: artist, preferredArtist: artist, maxFetch: 6)
            : []
        async let chinaCandidates: [OnlineLyricCandidate] = prefs.qqPublicLrc
            ? await fetchChinaPublicCatalogCandidates(query: artist, preferredArtist: artist, maxQQ: 5, maxKugou: 4)
            : []
        async let lrclibCandidates: [OnlineLyricCandidate] = prefs.lrclib
            ? await fetchLrclibArtistCandidates(artist: artist)
            : []

        var combined: [OnlineLyricCandidate] = []
        combined.append(contentsOf: await neCandidates)
        combined.append(contentsOf: await chinaCandidates)
        combined.append(contentsOf: await lrclibCandidates)
        return Self.dedupeAndRankCandidates(combined, targetDurationMs: targetDurationMs, limit: 15)
    }

    private func searchRelaxedKeywordCandidates(
        keyword: String,
        preferredArtist: String,
        targetDurationMs: Int64,
        prefs: LyricSourcePreferences
    ) async -> [OnlineLyricCandidate] {
        async let neCandidates: [OnlineLyricCandidate] = prefs.netEase
            ? await fetchNetEaseCatalogCandidates(query: keyword, preferredArtist: preferredArtist, maxFetch: 4)
            : []
        async let chinaCandidates: [OnlineLyricCandidate] = prefs.qqPublicLrc
            ? await fetchChinaPublicCatalogCandidates(query: keyword, preferredArtist: preferredArtist, maxQQ: 3, maxKugou: 2)
            : []
        async let lrclibCandidates: [OnlineLyricCandidate] = prefs.lrclib
            ? await fetchLrclibKeywordCandidates(keyword: keyword)
            : []

        var combined: [OnlineLyricCandidate] = []
        combined.append(contentsOf: await neCandidates)
        combined.append(contentsOf: await chinaCandidates)
        combined.append(contentsOf: await lrclibCandidates)
        return Self.dedupeAndRankCandidates(combined, targetDurationMs: targetDurationMs, limit: 15)
    }

    private func filterRelaxedArtistHits(_ hits: [DirectChinaTrack], preferredArtist: String) -> [DirectChinaTrack] {
        guard !hits.isEmpty else { return [] }
        let cleanArtist = preferredArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanArtist.isEmpty else { return hits }
        let normTarget = normalizeTrackTag(cleanArtist)
        let matching = hits.filter { hit in
            if sameArtistEntity(cleanArtist, hit.artist) { return true }
            let normHit = normalizeTrackTag(hit.artist)
            return !normTarget.isEmpty && (normHit.contains(normTarget) || normTarget.contains(normHit))
        }
        // Keep raw provider results when the artist name is romanized/translated (e.g. "Kenshi Yonezu" -> "米津玄師").
        return matching.isEmpty ? hits : matching
    }

    private func fetchNetEaseCatalogCandidates(
        query: String,
        preferredArtist: String,
        maxFetch: Int
    ) async -> [OnlineLyricCandidate] {
        if Task.isCancelled { return [] }
        let rawHits = await DirectChinaProviders.shared.search(
            provider: "netease",
            query: query,
            timeout: .directChinaAPI
        )
        let hits = Array(filterRelaxedArtistHits(rawHits, preferredArtist: preferredArtist).prefix(maxFetch))
        guard !hits.isEmpty else { return [] }

        return await withTaskGroup(of: OnlineLyricCandidate?.self) { group in
            for hit in hits {
                group.addTask { [netEase = self.netEase] in
                    if Task.isCancelled { return nil }
                    let durSec: Double? = hit.durationMs > 0 ? Double(hit.durationMs) / 1000.0 : nil
                    let key = OnlineLyricKey(
                        title: hit.title,
                        artist: hit.artist.isEmpty ? nil : hit.artist,
                        album: hit.album.isEmpty ? nil : hit.album,
                        durationSeconds: durSec
                    )
                    let result = await netEase.byId(key, providerTrackId: hit.id)
                    guard case let .found(lines, plainLines, credit) = result,
                          !lines.isEmpty || !plainLines.isEmpty else {
                        return nil
                    }
                    return OnlineLyricCandidate(
                        id: "netease:\(hit.id)",
                        title: hit.title,
                        artist: hit.artist,
                        album: hit.album,
                        durationMs: hit.durationMs,
                        sourceName: "网易云音乐",
                        lines: lines,
                        plainLines: plainLines,
                        credit: credit
                    )
                }
            }
            var out: [OnlineLyricCandidate] = []
            for await item in group {
                if let item { out.append(item) }
            }
            return out
        }
    }

    private func fetchChinaPublicCatalogCandidates(
        query: String,
        preferredArtist: String,
        maxQQ: Int,
        maxKugou: Int
    ) async -> [OnlineLyricCandidate] {
        if Task.isCancelled { return [] }
        async let qqRaw = DirectChinaProviders.shared.search(provider: "qq", query: query, timeout: .directChinaAPI)
        async let kgRaw = DirectChinaProviders.shared.search(provider: "kugou", query: query, timeout: .directChinaAPI)

        let qqHits = Array(filterRelaxedArtistHits(await qqRaw, preferredArtist: preferredArtist).prefix(maxQQ))
        let kgHits = Array(filterRelaxedArtistHits(await kgRaw, preferredArtist: preferredArtist).prefix(maxKugou))
        guard !qqHits.isEmpty || !kgHits.isEmpty else { return [] }

        return await withTaskGroup(of: OnlineLyricCandidate?.self) { group in
            for hit in qqHits {
                group.addTask { [chinaPublicLrc = self.chinaPublicLrc] in
                    if Task.isCancelled { return nil }
                    let durSec: Double? = hit.durationMs > 0 ? Double(hit.durationMs) / 1000.0 : nil
                    let key = OnlineLyricKey(
                        title: hit.title,
                        artist: hit.artist.isEmpty ? nil : hit.artist,
                        album: hit.album.isEmpty ? nil : hit.album,
                        durationSeconds: durSec
                    )
                    let result = await chinaPublicLrc.get(key, qqSongMid: hit.id)
                    guard case let .found(lines, plainLines, credit) = result,
                          !lines.isEmpty || !plainLines.isEmpty else {
                        return nil
                    }
                    return OnlineLyricCandidate(
                        id: "qq-lrc:\(hit.id)",
                        title: hit.title,
                        artist: hit.artist,
                        album: hit.album,
                        durationMs: hit.durationMs,
                        sourceName: "QQ 音乐 LRC",
                        lines: lines,
                        plainLines: plainLines,
                        credit: credit
                    )
                }
            }
            for hit in kgHits {
                group.addTask { [chinaPublicLrc = self.chinaPublicLrc] in
                    if Task.isCancelled { return nil }
                    let durSec: Double? = hit.durationMs > 0 ? Double(hit.durationMs) / 1000.0 : nil
                    let key = OnlineLyricKey(
                        title: hit.title,
                        artist: hit.artist.isEmpty ? nil : hit.artist,
                        album: hit.album.isEmpty ? nil : hit.album,
                        durationSeconds: durSec
                    )
                    let result = await chinaPublicLrc.get(key, qqSongMid: nil)
                    guard case let .found(lines, plainLines, credit) = result,
                          !lines.isEmpty || !plainLines.isEmpty else {
                        return nil
                    }
                    return OnlineLyricCandidate(
                        id: "kugou-lrc:\(hit.id)",
                        title: hit.title,
                        artist: hit.artist,
                        album: hit.album,
                        durationMs: hit.durationMs,
                        sourceName: "酷狗 LRC",
                        lines: lines,
                        plainLines: plainLines,
                        credit: credit
                    )
                }
            }
            var out: [OnlineLyricCandidate] = []
            for await item in group {
                if let item { out.append(item) }
            }
            return out
        }
    }

    private func fetchLrclibArtistCandidates(artist: String) async -> [OnlineLyricCandidate] {
        if Task.isCancelled { return [] }
        let client = ChinaWeakNetworkClient.shared
        if await client.circuitBreaker.isDegraded(host: "lrclib.net") { return [] }
        guard let url = URL(string: "https://lrclib.net/api/search?artist_name=\(urlEncodeQueryComponent(artist))") else {
            return []
        }
        guard let response = try? await client.get(
            url: url,
            headers: ["Accept": "application/json"],
            timeout: .overseasLyrics,
            maxBytes: 512 * 1024,
            maxRetries: 0
        ), response.status == 200 else {
            return []
        }
        return Self.parseLrclibArtistCandidates(data: response.data, queryArtist: artist, limit: 10)
    }

    private func fetchLrclibKeywordCandidates(keyword: String) async -> [OnlineLyricCandidate] {
        if Task.isCancelled { return [] }
        let client = ChinaWeakNetworkClient.shared
        if await client.circuitBreaker.isDegraded(host: "lrclib.net") { return [] }
        guard let url = URL(string: "https://lrclib.net/api/search?q=\(urlEncodeQueryComponent(keyword))") else {
            return []
        }
        guard let response = try? await client.get(
            url: url,
            headers: ["Accept": "application/json"],
            timeout: .overseasLyrics,
            maxBytes: 512 * 1024,
            maxRetries: 0
        ), response.status == 200 else {
            return []
        }
        return Self.parseLrclibArtistCandidates(data: response.data, queryArtist: "", limit: 8)
    }

    // MARK: - Concurrent Race with 3.8s Line Grace Window

    func raceSources(
        sources: [(name: String, lookup: LyricSourceLookup)],
        key: OnlineLyricKey,
        localFallback: OnlineLyricResult? = nil,
        onProvisionalLines: (@Sendable ([TimedLyric], [String], OnlineLyricCredit?) -> Void)? = nil
    ) async -> OnlineLyricResult {
        if case let .found(lines, _, _) = localFallback, lines.hasWordTiming {
            return localFallback!
        }

        var outcomes: [OnlineLyricResult?] = Array(repeating: nil, count: sources.count)
        var wordWinner: (lines: [TimedLyric], plainLines: [String], credit: OnlineLyricCredit?)?
        var bestTranslationTrack: [TimedLyric] = []

        let translatorIndices = Set(sources.enumerated().compactMap { idx, entry -> Int? in
            (entry.name == "netease-lyrics" || entry.name == "qq-kugou-lrc") ? idx : nil
        })

        await withTaskGroup(of: (Int, OnlineLyricResult?).self) { group in
            for (index, entry) in sources.enumerated() {
                group.addTask { [self] in
                    let res = await self.runBoundedSource(name: entry.name, lookup: entry.lookup, key: key)
                    return (index, res)
                }
            }

            // Provisional line preview timer (3.8s): never aborts word-timing search.
            var previewTask: Task<Void, Never>?
            var backfillTimerAdded = false
            var remainingTranslators = translatorIndices.count
            func schedulePreviewIfNeeded(_ candidate: OnlineLyricResult?) {
                guard previewTask == nil,
                      let onProvisionalLines,
                      case let .found(lines, plainLines, credit) = candidate,
                      lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    return
                }
                let graceNs = UInt64(max(0, lineGraceMs)) * 1_000_000
                previewTask = Task {
                    try? await Task.sleep(nanoseconds: graceNs)
                    if !Task.isCancelled {
                        onProvisionalLines(lines, plainLines, credit)
                    }
                }
            }

            schedulePreviewIfNeeded(localFallback)

            for await (idx, maybeValue) in group {
                if idx == -1 {
                    // Backfill grace window elapsed; stop waiting and return wordWinner immediately.
                    group.cancelAll()
                    break
                }
                if translatorIndices.contains(idx) {
                    remainingTranslators = max(0, remainingTranslators - 1)
                }
                if let value = maybeValue {
                    outcomes[idx] = value

                    if case let .found(lines, _, _) = value {
                        let extracted = extractTranslationLines(from: lines)
                        if extracted.count > bestTranslationTrack.count {
                            bestTranslationTrack = extracted
                        }
                    }

                    if wordWinner == nil, case let .found(lines, plainLines, credit) = value, lines.hasWordTiming {
                        wordWinner = (lines, plainLines, credit)
                        previewTask?.cancel()
                        if !needsChineseTranslationBackfill(lines)
                            || !bestTranslationTrack.isEmpty
                            || remainingTranslators == 0 {
                            group.cancelAll()
                            break
                        }
                        // Foreign word-synced winner lacks Chinese translations: emit immediately via onProvisionalLines
                        // and allow a bounded <= 1.2s grace for already-in-flight NetEase/QQ tasks to supply translations!
                        onProvisionalLines?(lines, plainLines, credit)
                        if !backfillTimerAdded {
                            backfillTimerAdded = true
                            let graceNs = UInt64(max(50, translationBackfillGraceMs)) * 1_000_000
                            group.addTask {
                                do {
                                    try await Task.sleep(nanoseconds: graceNs)
                                    return (-1, .unavailable(.timeout))
                                } catch {
                                    return (-1, nil)
                                }
                            }
                        }
                    } else if wordWinner == nil, case .found = value {
                        schedulePreviewIfNeeded(value)
                    }
                }

                // If a word-synced winner is already secured and either translations arrived or all translator
                // sources (NetEase + QQ/Kugou) have finished, exit immediately without waiting for other sources!
                if wordWinner != nil && (!bestTranslationTrack.isEmpty || remainingTranslators == 0) {
                    group.cancelAll()
                    break
                }
            }
            previewTask?.cancel()
        }

        if let winner = wordWinner {
            let finalLines = (!bestTranslationTrack.isEmpty && needsChineseTranslationBackfill(winner.lines))
                ? attachChineseTranslations(to: winner.lines, from: bestTranslationTrack)
                : winner.lines
            return .found(lines: finalLines, plainLines: winner.plainLines, credit: winner.credit)
        }

        var plainFallback: OnlineLyricResult?
        var uncertain: OnlineLyricResult?
        var definitive: OnlineLyricResult?
        let retryableSet: Set<OnlineLyricIssue> = [.network, .timeout, .provider]

        func collect(_ value: OnlineLyricResult) -> OnlineLyricResult? {
            switch value {
            case let .found(lines, plainLines, _):
                if lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    return value
                }
                if plainLines.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    if plainFallback == nil { plainFallback = value }
                } else if uncertain == nil {
                    uncertain = .unavailable(.invalidResponse)
                }
            case let .unavailable(issue):
                if issue.isDefinitive {
                    if definitive == nil { definitive = value }
                } else {
                    let shouldReplace: Bool
                    if case let .unavailable(prev) = uncertain {
                        shouldReplace = prev == .mismatch || prev == .ambiguous ||
                            (retryableSet.contains(issue) && !retryableSet.contains(prev) && prev != .throttled)
                    } else {
                        shouldReplace = true
                    }
                    if shouldReplace { uncertain = value }
                }
            }
            return nil
        }

        if let localFallback, let hit = collect(localFallback) { return hit }
        for outcome in outcomes.compactMap({ $0 }) {
            if let hit = collect(outcome) { return hit }
        }
        return plainFallback ?? uncertain ?? definitive ?? .unavailable(.provider)
    }

    private func runBoundedSource(
        name: String,
        lookup: @escaping LyricSourceLookup,
        key: OnlineLyricKey
    ) async -> OnlineLyricResult? {
        if Task.isCancelled { return nil }
        let startedAt = monotonicMillis()
        let timeoutNs = UInt64(max(100, sourceTimeoutMs)) * 1_000_000
        let result: OnlineLyricResult? = await withTaskGroup(of: OnlineLyricResult?.self) { group in
            group.addTask {
                if Task.isCancelled { return nil }
                let outcome = await lookup(key)
                return Task.isCancelled ? nil : outcome
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: timeoutNs)
                    return .unavailable(.timeout)
                } catch {
                    return nil
                }
            }
            var winner: OnlineLyricResult?
            for await candidate in group {
                if let candidate {
                    winner = candidate
                    group.cancelAll()
                    break
                }
            }
            group.cancelAll()
            return winner
        }

        // Never pollute OnlineLookupDiagnostics when this source was cancelled because another source won or track switched.
        if Task.isCancelled { return nil }
        guard let result else { return nil }

        let failure: OnlineLookupFailure
        let parse: String
        switch result {
        case .found:
            failure = .none
            parse = "valid"
        case .unavailable(let issue):
            parse = issue == .invalidResponse ? "invalid" : "n/a"
            switch issue {
            case .notFound, .instrumental, .notSynchronized: failure = .noMatch
            case .accessDenied: failure = .permission
            case .throttled: failure = .rateLimit
            case .invalidResponse: failure = .parse
            case .network, .timeout, .provider: failure = .transient
            case .mismatch, .ambiguous: failure = .other
            }
        }
        OnlineLookupDiagnostics.shared.record(OnlineLookupDiagnostic(
            provider: name,
            parse: parse,
            cache: "bypass",
            retry: failure == .transient ? "scheduled" : "none",
            elapsedMs: max(0, monotonicMillis() - startedAt),
            failure: failure
        ))
        return result
    }
}
