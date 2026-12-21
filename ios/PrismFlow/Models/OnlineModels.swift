import Foundation

// MARK: - Online Lookup Diagnostics

public enum OnlineLookupFailure: String, Codable, Equatable, Sendable {
    case none
    case noMatch = "no_match"
    case permission
    case rateLimit = "rate_limit"
    case parse
    case transient
    case other

    public static func classify(
        status: Int?,
        parseFailed: Bool = false,
        transientFailure: Bool = false,
        noMatch: Bool = false
    ) -> OnlineLookupFailure {
        if status == 429 { return .rateLimit }
        if status == 401 || status == 403 { return .permission }
        if noMatch || status == 404 { return .noMatch }
        if parseFailed { return .parse }
        if transientFailure || (status.map { (500...599).contains($0) } ?? false) { return .transient }
        if let s = status, (200...299).contains(s) { return .none }
        if let s = status, (400...499).contains(s) { return .other }
        return .transient
    }
}

public struct OnlineLookupDiagnostic: Codable, Equatable, Sendable {
    public let provider: String
    public let status: Int?
    public let redirectHost: String?
    public let parse: String
    public let cache: String
    public let retry: String
    public let elapsedMs: Int64
    public let failure: OnlineLookupFailure
    public let phase: String

    public init(
        provider: String,
        status: Int? = nil,
        redirectHost: String? = nil,
        parse: String = "n/a",
        cache: String = "bypass",
        retry: String = "none",
        elapsedMs: Int64 = 0,
        failure: OnlineLookupFailure = .none,
        phase: String = "result"
    ) {
        self.provider = provider
        self.status = status
        self.redirectHost = redirectHost
        self.parse = parse
        self.cache = cache
        self.retry = retry
        self.elapsedMs = elapsedMs
        self.failure = failure
        self.phase = phase
    }

    public func toSanitizedLine() -> String {
        let lowerProvider = provider.lowercased()
        let safeProvider = lowerProvider.range(of: "^[a-z0-9_-]{1,32}$", options: .regularExpression) != nil
            ? lowerProvider : "unknown"
        let safeHost: String = {
            guard let host = redirectHost?.lowercased(),
                  host.count <= 253,
                  !host.hasPrefix("."), !host.hasSuffix("."),
                  host.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil else {
                return "none"
            }
            return host
        }()
        let safeStatus = status.flatMap { (100...599).contains($0) ? String($0) : nil } ?? "none"
        let safeParse = ["valid", "invalid", "n/a"].contains(parse) ? parse : "n/a"
        let safeCache = ["hit", "miss", "bypass"].contains(cache) ? cache : "bypass"
        let safeRetry = ["none", "scheduled", "exhausted", "rate-limited"].contains(retry) ? retry : "none"
        let safePhase = ["transport", "result"].contains(phase) ? phase : "result"
        let clampedElapsed = min(max(elapsedMs, 0), 300_000)
        return "OnlineLookup phase=\(safePhase) provider=\(safeProvider) status=\(safeStatus) " +
            "redirectHost=\(safeHost) parse=\(safeParse) cache=\(safeCache) retry=\(safeRetry) " +
            "elapsedMs=\(clampedElapsed) failure=\(failure.rawValue)"
    }
}

// MARK: - Metadata & Portrait Enrichment

public enum MetadataSource: String, Codable, CaseIterable, Sendable {
    case musicBrainz
    case deezer
    case itunes
    case netEase
    case qqMusic
    case theAudioDB

    public var displayName: String {
        switch self {
        case .musicBrainz: return "MusicBrainz"
        case .deezer: return "Deezer"
        case .itunes: return "iTunes"
        case .netEase: return "NetEase"
        case .qqMusic: return "QQ Music"
        case .theAudioDB: return "TheAudioDB"
        }
    }
}

public struct TrackMetadataCandidate: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let durationMs: Int64
    public let source: MetadataSource
    public let coverRef: String?
    public let alternateCovers: [String]

    public init(
        id: String,
        title: String,
        artist: String,
        album: String,
        durationMs: Int64 = 0,
        source: MetadataSource,
        coverRef: String? = nil,
        alternateCovers: [String] = []
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = max(0, durationMs)
        self.source = source
        self.coverRef = coverRef
        self.alternateCovers = alternateCovers
    }
}

public struct TrackMetadataPatch: Codable, Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var coverUri: String?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil, coverUri: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.coverUri = coverUri
    }

    public var isEmpty: Bool {
        title == nil && artist == nil && album == nil && coverUri == nil
    }
}

public struct ArtistPortraitCandidate: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let artistName: String
    public let imageUrl: String
    public let source: MetadataSource
    public let width: Int?
    public let height: Int?

    public init(
        id: String,
        artistName: String,
        imageUrl: String,
        source: MetadataSource,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.id = id
        self.artistName = artistName
        self.imageUrl = imageUrl
        self.source = source
        self.width = width
        self.height = height
    }
}

public enum EnrichmentStatus: Equatable, Sendable {
    case idle
    case running(completed: Int, total: Int)
    case completed(updated: Int)
    case failed(String)
}

// MARK: - Home Discovery & Public Feed

public struct PublicHomeSection: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var tracks: [CatalogTrack]

    public init(id: String, title: String, subtitle: String = "", tracks: [CatalogTrack] = []) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.tracks = tracks
    }
}

public struct PublicHomeAlbum: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let coverUri: String?

    public init(id: String, title: String, artist: String, coverUri: String? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.coverUri = coverUri
    }
}

public struct HomeRecommendations: Equatable, Sendable {
    public let tracks: [CatalogTrack]
    public let fromLibrary: Bool

    public init(tracks: [CatalogTrack], fromLibrary: Bool) {
        self.tracks = tracks
        self.fromLibrary = fromLibrary
    }
}

public struct HomeRails: Equatable, Sendable {
    public let channels: [PublicHomeSection]
    public let explore: [PublicHomeSection]

    public init(channels: [PublicHomeSection], explore: [PublicHomeSection]) {
        self.channels = channels
        self.explore = explore
    }
}

public struct PublicHomeFeed: Codable, Equatable, Sendable {
    public let editionDate: String
    public let trending: PublicHomeSection?
    public let channels: [PublicHomeSection]
    public let explore: [PublicHomeSection]
    public let albums: [PublicHomeAlbum]

    public init(
        editionDate: String,
        trending: PublicHomeSection? = nil,
        channels: [PublicHomeSection] = [],
        explore: [PublicHomeSection] = [],
        albums: [PublicHomeAlbum] = []
    ) {
        self.editionDate = editionDate
        self.trending = trending
        self.channels = channels
        self.explore = explore
        self.albums = albums
    }

    public func recommendFrom(seeds: [CatalogTrack], limit: Int = 15) -> [CatalogTrack] {
        func normalize(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let separators = CharacterSet(charactersIn: ",，、/;；&＆")
        let unknownArtists: Set<String> = ["", "未知艺术家", "未知藝術家", "未知藝人", "unknown artist"]
        let unknownAlbums: Set<String> = ["", "未知专辑", "未知專輯", "unknown album"]

        func artists(_ text: String) -> [String] {
            text.components(separatedBy: separators)
                .map(normalize)
                .filter { !unknownArtists.contains($0) }
        }

        var artistWeights: [String: Int] = [:]
        var albums = Set<String>()
        var known = Set<String>()
        for seed in seeds {
            for a in artists(seed.artist) {
                artistWeights[a, default: 0] += 1
            }
            let normAlbum = normalize(seed.album)
            if !unknownAlbums.contains(normAlbum) {
                albums.insert(normAlbum)
            }
            known.insert("\(normalize(seed.title))|\(normalize(seed.artist))")
        }

        var allCandidates: [CatalogTrack] = []
        if let trending { allCandidates.append(contentsOf: trending.tracks) }
        for section in channels + explore { allCandidates.append(contentsOf: section.tracks) }

        var seen = Set<String>()
        var scored: [(CatalogTrack, Int)] = []
        for track in allCandidates {
            guard track.isPlayable else { continue }
            let key = "\(normalize(track.title))|\(normalize(track.artist))"
            guard !known.contains(key), seen.insert(key).inserted else { continue }
            let artistScore = artists(track.artist).reduce(0) { $0 + (artistWeights[$1] ?? 0) } * 3
            let albumScore = albums.contains(normalize(track.album)) ? 1 : 0
            let total = artistScore + albumScore
            if total > 0 {
                scored.append((track, total))
            }
        }
        scored.sort { $0.1 > $1.1 }
        return Array(scored.prefix(min(max(limit, 0), 50)).map(\.0))
    }
}

public enum PublicHomeIssue: String, Codable, Equatable, Sendable {
    case timeout
    case http
    case tls
    case network
    case format
    case schema
    case size
}

public enum PublicHomeResult: Equatable, Sendable {
    case loaded(data: PublicHomeFeed, fromCache: Bool, issue: PublicHomeIssue? = nil)
    case offline
    case unavailable(PublicHomeIssue)
}

public struct DailyAlbumEdition: Codable, Equatable, Sendable {
    public let day: String
    public let album: PublicHomeAlbum
    public let tracks: [CatalogTrack]

    public init(day: String, album: PublicHomeAlbum, tracks: [CatalogTrack]) {
        self.day = day
        self.album = album
        self.tracks = tracks
    }
}

// MARK: - Curated 4-Channel FM Radio Catalog (`PRISM-RADIO-V1`)

public enum PrismRadioDaypart: String, Codable, CaseIterable, Sendable {
    case morning
    case afternoon
    case evening
    case latenight

    /// Resolves Beijing (`UTC+8`) daypart from minutes elapsed since midnight `[0, 1440)`:
    /// `00:00–06:00` latenight, `06:00–11:30` morning, `11:30–18:00` afternoon,
    /// `18:00–22:30` evening, `22:30–24:00` latenight.
    public static func from(beijingMinutesOfDay minutes: Int) -> PrismRadioDaypart {
        let clamped = ((minutes % 1_440) + 1_440) % 1_440
        switch clamped {
        case 360..<690: return .morning
        case 690..<1_080: return .afternoon
        case 1_080..<1_350: return .evening
        default: return .latenight
        }
    }

    public func localizedLabel(for language: PrismAppLanguage = PrismL10n.resolvedLanguage) -> String {
        switch (self, language.resolved) {
        case (.morning, .zhHans): return "早安时段"
        case (.morning, .zhHant): return "早安時段"
        case (.morning, _): return "Morning"
        case (.afternoon, .zhHans): return "午后时段"
        case (.afternoon, .zhHant): return "午後時段"
        case (.afternoon, _): return "Afternoon"
        case (.evening, .zhHans): return "傍晚通勤"
        case (.evening, .zhHant): return "傍晚通勤"
        case (.evening, _): return "Evening"
        case (.latenight, .zhHans): return "深夜时段"
        case (.latenight, .zhHant): return "深夜時段"
        case (.latenight, _): return "Late Night"
        }
    }
}

public struct PrismRadioChannel: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let nameZhHans: String
    public let nameZhHant: String
    public let nameEn: String
    public let taglineZhHans: String
    public let taglineZhHant: String
    public let taglineEn: String
    public let usesDayparts: Bool

    public init(
        id: String,
        nameZhHans: String,
        nameZhHant: String,
        nameEn: String,
        taglineZhHans: String,
        taglineZhHant: String,
        taglineEn: String,
        usesDayparts: Bool
    ) {
        self.id = id
        self.nameZhHans = nameZhHans
        self.nameZhHant = nameZhHant
        self.nameEn = nameEn
        self.taglineZhHans = taglineZhHans
        self.taglineZhHant = taglineZhHant
        self.taglineEn = taglineEn
        self.usesDayparts = usesDayparts
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case nameZhHans = "name_zh_hans"
        case nameZhHant = "name_zh_hant"
        case nameEn = "name_en"
        case taglineZhHans = "tagline_zh_hans"
        case taglineZhHant = "tagline_zh_hant"
        case taglineEn = "tagline_en"
        case usesDayparts = "uses_dayparts"
    }

    public func localizedName(for language: PrismAppLanguage = PrismL10n.resolvedLanguage) -> String {
        switch language.resolved {
        case .zhHans: return nameZhHans
        case .zhHant: return nameZhHant
        case .en, .system: return nameEn
        }
    }

    public func localizedTagline(for language: PrismAppLanguage = PrismL10n.resolvedLanguage) -> String {
        switch language.resolved {
        case .zhHans: return taglineZhHans
        case .zhHant: return taglineZhHant
        case .en, .system: return taglineEn
        }
    }
}

public struct PrismRadioCatalogTrack: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let durationMs: Int64
    public let channels: [String]
    public let dayparts: [String]

    public init(
        id: String,
        title: String,
        artist: String,
        album: String,
        durationMs: Int64,
        channels: [String],
        dayparts: [String]
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = max(0, durationMs)
        self.channels = channels
        self.dayparts = dayparts
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, channels, dayparts
        case durationMs = "duration_ms"
    }
}

public struct PrismRadioCatalog: Codable, Equatable, Sendable {
    public static let defaultChannelId = "curated-fm"

    public let schemaVersion: Int
    public let scheduleAlgorithm: String
    public let timezone: String
    public let channels: [PrismRadioChannel]
    public let tracks: [PrismRadioCatalogTrack]

    public init(
        schemaVersion: Int = 1,
        scheduleAlgorithm: String = "prism-radio-v1",
        timezone: String = "Asia/Shanghai",
        channels: [PrismRadioChannel],
        tracks: [PrismRadioCatalogTrack]
    ) {
        self.schemaVersion = schemaVersion
        self.scheduleAlgorithm = scheduleAlgorithm
        self.timezone = timezone
        self.channels = channels
        self.tracks = tracks
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case scheduleAlgorithm = "schedule_algorithm"
        case timezone
        case channels
        case tracks
    }
}

// MARK: - HITS Radio Schedule & State

public struct HitsWindow: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public func contains(_ now: Date) -> Bool {
        now >= start && now < end
    }
}

public struct HitsProgram: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let provider: String
    public let audioUrl: String?
    public let coverUrl: String?
    public let window: HitsWindow
    public let durationMs: Int64

    public init(
        id: String,
        title: String,
        artist: String,
        album: String,
        provider: String,
        audioUrl: String? = nil,
        coverUrl: String? = nil,
        window: HitsWindow,
        durationMs: Int64
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.provider = provider
        self.audioUrl = audioUrl
        self.coverUrl = coverUrl
        self.window = window
        self.durationMs = max(0, durationMs)
    }
}

public enum HitsStatus: String, Codable, Equatable, Sendable {
    case live
    case sourceUnavailable = "source_unavailable"
    case standby
    case offAir = "off_air"
    case scheduleExpired = "schedule_expired"
    case playbackFailed = "playback_failed"
}

public struct HitsPosition: Equatable, Sendable {
    public let status: HitsStatus
    public let current: HitsProgram?
    public let next: HitsProgram?
    public let elapsedMs: Int64

    public init(
        status: HitsStatus,
        current: HitsProgram? = nil,
        next: HitsProgram? = nil,
        elapsedMs: Int64 = 0
    ) {
        self.status = status
        self.current = current
        self.next = next
        self.elapsedMs = max(0, elapsedMs)
    }
}

public struct HitsSchedule: Codable, Equatable, Sendable {
    /// YYYY-MM-DD in the schedule's reference timezone (UTC by default, or Asia/Shanghai UTC+8 for PRISM-RADIO-V1).
    public let dateString: String
    public let programs: [HitsProgram]
    public let offAir: [HitsWindow]
    /// Optional timezone offset in seconds from GMT (`nil` = UTC `0`, `28_800` = `Asia/Shanghai`).
    public let timeZoneOffsetSeconds: Int?

    public init(
        dateString: String,
        programs: [HitsProgram],
        offAir: [HitsWindow] = [],
        timeZoneOffsetSeconds: Int? = nil
    ) {
        self.dateString = dateString
        self.programs = programs
        self.offAir = offAir
        self.timeZoneOffsetSeconds = timeZoneOffsetSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case dateString, programs, offAir, timeZoneOffsetSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.dateString = try c.decode(String.self, forKey: .dateString)
        self.programs = try c.decodeIfPresent([HitsProgram].self, forKey: .programs) ?? []
        self.offAir = try c.decodeIfPresent([HitsWindow].self, forKey: .offAir) ?? []
        self.timeZoneOffsetSeconds = try c.decodeIfPresent(Int.self, forKey: .timeZoneOffsetSeconds)
    }

    public func position(at now: Date) -> HitsPosition {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: timeZoneOffsetSeconds ?? 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let todayRef = formatter.string(from: now)
        if todayRef > dateString {
            return HitsPosition(status: .scheduleExpired)
        }
        let current = programs.first { $0.window.contains(now) }
        let next = programs.filter { $0.window.start > now }.min { $0.window.start < $1.window.start }
        let status: HitsStatus
        if let current {
            status = current.audioUrl != nil ? .live : .sourceUnavailable
        } else if offAir.contains(where: { $0.contains(now) }) {
            status = .offAir
        } else {
            status = .standby
        }
        let elapsedMs: Int64 = current.map {
            max(0, Int64((now.timeIntervalSince($0.window.start)) * 1000.0))
        } ?? 0
        return HitsPosition(status: status, current: current, next: next, elapsedMs: elapsedMs)
    }
}

public enum RadioPhase: String, Codable, Equatable, Sendable {
    case idle
    case loading
    case offline
    case error
    case live
    case unavailable
    case standby
    case offAir = "off_air"
    case expired
    case playbackFailed = "playback_failed"
}

public struct RadioState: Equatable, Sendable {
    public var phase: RadioPhase
    public var title: String?
    public var subtitle: String?
    public var nextTitle: String?
    public var active: Bool
    public var canStart: Bool
    public var artworkUri: String?
    public var elapsedMs: Int64
    public var durationMs: Int64
    public var buffering: Bool
    public var schedule: HitsSchedule?
    public var errorMessage: String?
    public var channelId: String
    public var channelName: String
    public var daypartLabel: String?

    public init(
        phase: RadioPhase = .idle,
        title: String? = nil,
        subtitle: String? = nil,
        nextTitle: String? = nil,
        active: Bool = false,
        canStart: Bool = false,
        artworkUri: String? = nil,
        elapsedMs: Int64 = 0,
        durationMs: Int64 = 0,
        buffering: Bool = false,
        schedule: HitsSchedule? = nil,
        errorMessage: String? = nil,
        channelId: String = PrismRadioCatalog.defaultChannelId,
        channelName: String = "",
        daypartLabel: String? = nil
    ) {
        self.phase = phase
        self.title = title
        self.subtitle = subtitle
        self.nextTitle = nextTitle
        self.active = active
        self.canStart = canStart
        self.artworkUri = artworkUri
        self.elapsedMs = max(0, elapsedMs)
        self.durationMs = max(0, durationMs)
        self.buffering = buffering
        self.schedule = schedule
        self.errorMessage = errorMessage
        self.channelId = channelId
        self.channelName = channelName
        self.daypartLabel = daypartLabel
    }

    public var progress: Double? {
        guard phase == .live, durationMs > 0, let title, !title.isEmpty else { return nil }
        return min(max(Double(elapsedMs) / Double(durationMs), 0.0), 1.0)
    }

    public var canRetry: Bool {
        phase == .error || phase == .playbackFailed || phase == .expired || phase == .offline
    }

    public var showSchedule: Bool {
        [.live, .unavailable, .playbackFailed, .standby, .offAir].contains(phase)
    }
}

// MARK: - Online Music Sources, LX Scripts & Playback Resolution

public enum OnlineQualityPreference: String, Codable, CaseIterable, Sendable {
    case standard128 = "128k"
    case high320 = "320k"
    case losslessFlac = "flac"

    public var gdStudioBitrate: Int {
        switch self {
        case .standard128: return 128
        case .high320: return 320
        case .losslessFlac: return 999
        }
    }

    public var fallbackBitrates: [Int] {
        switch self {
        case .losslessFlac: return [999, 320, 192, 128]
        case .high320: return [320, 192, 128]
        case .standard128: return [128, 192]
        }
    }

    public var lxQualityCode: String {
        rawValue
    }

    public var displayName: String {
        switch self {
        case .standard128: return "标准 128k"
        case .high320: return "高品 320k"
        case .losslessFlac: return "无损 FLAC"
        }
    }
}

public struct MusicSource: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(provider):\(name):\(url)" }
    public let name: String
    public let provider: String
    public let url: String
    public let urlPath: String
    public let titlePath: String?
    public let idPath: String?

    public init(
        name: String,
        provider: String,
        url: String,
        urlPath: String = "url",
        titlePath: String? = nil,
        idPath: String? = nil
    ) {
        self.name = name
        self.provider = provider.lowercased()
        self.url = url
        self.urlPath = urlPath
        self.titlePath = titlePath
        self.idPath = idPath
    }

    private enum CodingKeys: String, CodingKey {
        case name, provider, url, urlPath, titlePath, idPath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.provider = (try c.decodeIfPresent(String.self, forKey: .provider) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        self.urlPath = try c.decodeIfPresent(String.self, forKey: .urlPath) ?? "url"
        self.titlePath = try c.decodeIfPresent(String.self, forKey: .titlePath)
        self.idPath = try c.decodeIfPresent(String.self, forKey: .idPath)
    }
}

public struct SourceGroup: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var sources: [MusicSource]
    public var enabled: Bool
    public var subscription: String?
    public let builtIn: Bool
    public var script: String?

    public var isLxScript: Bool {
        guard let script else { return false }
        return !script.isEmpty
    }

    public var isGdStudioGroup: Bool {
        id == "builtin-gdstudio" || id.hasPrefix("builtin-gdstudio-")
    }

    public var providers: [String] {
        var seen = Set<String>()
        return sources.map(\.provider).filter { seen.insert($0).inserted }
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        sources: [MusicSource],
        enabled: Bool = false,
        subscription: String? = nil,
        builtIn: Bool = false,
        script: String? = nil
    ) {
        self.id = id
        self.name = name
        self.sources = sources
        self.enabled = enabled
        self.subscription = subscription
        self.builtIn = builtIn
        self.script = script
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, sources, enabled, subscription, builtIn, script
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.sources = try c.decodeIfPresent([MusicSource].self, forKey: .sources) ?? []
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.subscription = try c.decodeIfPresent(String.self, forKey: .subscription)
        self.builtIn = try c.decodeIfPresent(Bool.self, forKey: .builtIn) ?? false
        self.script = try c.decodeIfPresent(String.self, forKey: .script)
    }
}

public struct OnlinePlaybackResolution: Equatable, Sendable {
    public let playbackUrl: String
    public let provider: String
    public let headers: [String: String]
    public let coverUrl: String?
    public let durationMs: Int64?
    public let candidateKey: String?
    public let attempt: Int
    public let backupSourceName: String?

    public init(
        playbackUrl: String,
        provider: String,
        headers: [String: String] = [:],
        coverUrl: String? = nil,
        durationMs: Int64? = nil,
        candidateKey: String? = nil,
        attempt: Int = 1,
        backupSourceName: String? = nil
    ) {
        self.playbackUrl = playbackUrl
        self.provider = provider
        self.headers = headers
        self.coverUrl = coverUrl
        self.durationMs = durationMs
        self.candidateKey = candidateKey
        self.attempt = max(1, attempt)
        self.backupSourceName = backupSourceName
    }
}

public struct SourceCheckResult: Equatable, Sendable {
    public let title: String
    public let provider: String
    public let outcome: String
    public let httpStatus: Int?
    public let elapsedMs: Int64
    public let matchedProvider: String?

    public var isSuccess: Bool {
        outcome == "ok" || outcome == "ready"
    }

    public var effectiveProvider: String {
        if let matchedProvider, !matchedProvider.isEmpty { return matchedProvider }
        return provider
    }

    public init(
        title: String,
        provider: String,
        outcome: String,
        httpStatus: Int? = nil,
        elapsedMs: Int64 = 0,
        matchedProvider: String? = nil
    ) {
        self.title = title
        self.provider = provider
        self.outcome = outcome
        self.httpStatus = httpStatus
        self.elapsedMs = max(0, elapsedMs)
        self.matchedProvider = matchedProvider
    }
}
