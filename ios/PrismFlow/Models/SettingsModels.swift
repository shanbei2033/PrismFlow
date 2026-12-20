import Foundation

// MARK: - Theme, Navigation & Settings

public enum PrismThemeMode: String, Codable, CaseIterable, Sendable {
    case system
    case dark
    case light
}

public enum PrismPage: String, Codable, CaseIterable, Identifiable, Sendable {
    case home
    case search
    case library
    case playlists
    case more
    case settings
    case radio
    case favorites
    case albums
    case artists

    public var id: String { rawValue }
}

public enum LyricSizeConstraints {
    public static let minPt: Int = 20
    public static let maxPt: Int = 44
    public static let defaultPt: Int = 30
    public static let stepPt: Int = 2

    public static func clamp(_ value: Int) -> Int {
        min(max(value, minPt), maxPt)
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var themeMode: PrismThemeMode
    public var liquidGlassEnabled: Bool
    public var reduceAnimations: Bool
    public var onlineMaterialsEnabled: Bool
    public var autoEnrichmentEnabled: Bool
    public var amllLyricsEnabled: Bool
    public var netEaseLyricsEnabled: Bool
    public var qqLyricsEnabled: Bool
    public var lrcLibLyricsEnabled: Bool
    public var unisonLyricsEnabled: Bool
    public var lyricFontSizePt: Int
    public var lyricOffsetMs: Int64
    public var audioCacheLimitGB: Double
    public var preferredLanguage: String
    public var onlineQuality: OnlineQualityPreference

    public init(
        themeMode: PrismThemeMode = .dark,
        liquidGlassEnabled: Bool = true,
        reduceAnimations: Bool = false,
        onlineMaterialsEnabled: Bool = true,
        autoEnrichmentEnabled: Bool = true,
        amllLyricsEnabled: Bool = true,
        netEaseLyricsEnabled: Bool = true,
        qqLyricsEnabled: Bool = true,
        lrcLibLyricsEnabled: Bool = true,
        unisonLyricsEnabled: Bool = true,
        lyricFontSizePt: Int = LyricSizeConstraints.defaultPt,
        lyricOffsetMs: Int64 = 0,
        audioCacheLimitGB: Double = 2.0,
        preferredLanguage: String = "zh-Hans",
        onlineQuality: OnlineQualityPreference = .high320
    ) {
        self.themeMode = themeMode
        self.liquidGlassEnabled = liquidGlassEnabled
        self.reduceAnimations = reduceAnimations
        self.onlineMaterialsEnabled = onlineMaterialsEnabled
        self.autoEnrichmentEnabled = autoEnrichmentEnabled
        self.amllLyricsEnabled = amllLyricsEnabled
        self.netEaseLyricsEnabled = netEaseLyricsEnabled
        self.qqLyricsEnabled = qqLyricsEnabled
        self.lrcLibLyricsEnabled = lrcLibLyricsEnabled
        self.unisonLyricsEnabled = unisonLyricsEnabled
        self.lyricFontSizePt = LyricSizeConstraints.clamp(lyricFontSizePt)
        self.lyricOffsetMs = min(max(lyricOffsetMs, -15_000), 15_000)
        self.audioCacheLimitGB = min(max(audioCacheLimitGB, 0.25), 16.0)
        self.preferredLanguage = preferredLanguage
        self.onlineQuality = onlineQuality
    }
}

// MARK: - Diagnostics Models

public enum DiagnosticEvent: String, Codable, Sendable {
    case started
    case localRoute
    case connectedRoute
    case catalogImported
    case catalogImportError
    case mediaUnavailable
    case logExported
    case homeOffline
    case homeTimeout
    case homeHttp
    case homeTls
    case homeNetwork
    case homeFormat
    case homeSchema
    case homeSize
    case homeEmpty
    case homeCached
    case homeLoaded
    case playbackStarted
    case playbackError
    case radioStarted
    case radioStopped
    case cacheCleared
}

public struct DiagnosticEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestampMs: Int64
    public let category: String
    public let message: String

    public init(
        id: UUID = UUID(),
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        category: String,
        message: String
    ) {
        self.id = id
        self.timestampMs = timestampMs
        self.category = category
        self.message = message
    }
}
