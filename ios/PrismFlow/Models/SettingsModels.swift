import Foundation

// MARK: - Theme, Navigation & Settings

public enum PrismThemeMode: String, Codable, CaseIterable, Sendable {
    case system
    case dark
    case light
}

public enum PrismAppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"

    public var id: String { rawValue }

    /// Parses canonical and legacy language identifiers (e.g. `"system"`, `"zh-Hans"`, `"zh-Hant"`,
    /// `"zh-TW"`, `"zh-HK"`, `"zh-MO"`, `"zh-CN"`, `"en"`, `"en-US"`), safely defaulting to `.system`.
    public static func parse(_ raw: String) -> PrismAppLanguage {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if normalized.isEmpty || normalized == "system" || normalized == "auto" {
            return .system
        }
        if normalized == "en" || normalized.hasPrefix("en-") {
            return .en
        }
        if normalized == "zh" || normalized.hasPrefix("zh-") {
            let tokens = normalized.split(separator: "-")
            if tokens.contains("hant") {
                return .zhHant
            }
            if tokens.contains("hans") {
                return .zhHans
            }
            if tokens.contains("tw") || tokens.contains("hk") || tokens.contains("mo") {
                return .zhHant
            }
            return .zhHans
        }
        return .system
    }

    /// Resolves `.system` against an ordered list of BCP-47 preferred language tags.
    public static func resolveSystem(preferredLanguages: [String] = Locale.preferredLanguages) -> PrismAppLanguage {
        guard let first = preferredLanguages.first else { return .en }
        let normalized = first
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard normalized == "zh" || normalized.hasPrefix("zh-") else {
            return .en
        }
        let tokens = normalized.split(separator: "-")
        if tokens.contains("hant") {
            return .zhHant
        }
        if tokens.contains("hans") {
            return .zhHans
        }
        if tokens.contains("tw") || tokens.contains("hk") || tokens.contains("mo") {
            return .zhHant
        }
        return .zhHans
    }

    /// Concrete display language (never `.system`).
    public var resolved: PrismAppLanguage {
        self == .system ? Self.resolveSystem() : self
    }

    public var isChinese: Bool {
        let concrete = resolved
        return concrete == .zhHans || concrete == .zhHant
    }

    /// Language tag expected by `PublicHomeRepository` and `PublicHomeFeed.distinctRails(language:)`.
    public var feedLanguageTag: String {
        switch resolved {
        case .zhHans: return "zh-Hans"
        case .zhHant: return "zh-Hant"
        case .en, .system: return "en-US"
        }
    }

    /// Endonym shown for concrete languages (or resolved endonym when `.system`).
    public var nativeDisplayName: String {
        switch resolved {
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en, .system: return "English"
        }
    }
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
    public var appleMusicSourceEnabled: Bool
    public var appleMusicCompanionSyncEnabled: Bool
    public var radioChannelId: String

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
        preferredLanguage: String = PrismAppLanguage.system.rawValue,
        onlineQuality: OnlineQualityPreference = .high320,
        appleMusicSourceEnabled: Bool = false,
        appleMusicCompanionSyncEnabled: Bool = false,
        radioChannelId: String = "curated-fm"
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
        self.appleMusicSourceEnabled = appleMusicSourceEnabled
        self.appleMusicCompanionSyncEnabled = appleMusicCompanionSyncEnabled
        let trimmedChannel = radioChannelId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.radioChannelId = trimmedChannel.isEmpty ? "curated-fm" : trimmedChannel
    }

    private enum CodingKeys: String, CodingKey {
        case themeMode, liquidGlassEnabled, reduceAnimations, onlineMaterialsEnabled, autoEnrichmentEnabled
        case amllLyricsEnabled, netEaseLyricsEnabled, qqLyricsEnabled, lrcLibLyricsEnabled, unisonLyricsEnabled
        case lyricFontSizePt, lyricOffsetMs, audioCacheLimitGB, preferredLanguage, onlineQuality
        case appleMusicSourceEnabled, appleMusicCompanionSyncEnabled, radioChannelId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.themeMode = try c.decodeIfPresent(PrismThemeMode.self, forKey: .themeMode) ?? .dark
        self.liquidGlassEnabled = try c.decodeIfPresent(Bool.self, forKey: .liquidGlassEnabled) ?? true
        self.reduceAnimations = try c.decodeIfPresent(Bool.self, forKey: .reduceAnimations) ?? false
        self.onlineMaterialsEnabled = try c.decodeIfPresent(Bool.self, forKey: .onlineMaterialsEnabled) ?? true
        self.autoEnrichmentEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoEnrichmentEnabled) ?? true
        self.amllLyricsEnabled = try c.decodeIfPresent(Bool.self, forKey: .amllLyricsEnabled) ?? true
        self.netEaseLyricsEnabled = try c.decodeIfPresent(Bool.self, forKey: .netEaseLyricsEnabled) ?? true
        self.qqLyricsEnabled = try c.decodeIfPresent(Bool.self, forKey: .qqLyricsEnabled) ?? true
        self.lrcLibLyricsEnabled = try c.decodeIfPresent(Bool.self, forKey: .lrcLibLyricsEnabled) ?? true
        self.unisonLyricsEnabled = try c.decodeIfPresent(Bool.self, forKey: .unisonLyricsEnabled) ?? true
        self.lyricFontSizePt = LyricSizeConstraints.clamp(try c.decodeIfPresent(Int.self, forKey: .lyricFontSizePt) ?? LyricSizeConstraints.defaultPt)
        self.lyricOffsetMs = min(max(try c.decodeIfPresent(Int64.self, forKey: .lyricOffsetMs) ?? 0, -15_000), 15_000)
        self.audioCacheLimitGB = min(max(try c.decodeIfPresent(Double.self, forKey: .audioCacheLimitGB) ?? 2.0, 0.25), 16.0)
        self.preferredLanguage = try c.decodeIfPresent(String.self, forKey: .preferredLanguage) ?? PrismAppLanguage.system.rawValue
        self.onlineQuality = try c.decodeIfPresent(OnlineQualityPreference.self, forKey: .onlineQuality) ?? .high320
        self.appleMusicSourceEnabled = try c.decodeIfPresent(Bool.self, forKey: .appleMusicSourceEnabled) ?? false
        self.appleMusicCompanionSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .appleMusicCompanionSyncEnabled) ?? false
        let decodedChannel = (try c.decodeIfPresent(String.self, forKey: .radioChannelId) ?? "curated-fm")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.radioChannelId = decodedChannel.isEmpty ? "curated-fm" : decodedChannel
    }

    public var appLanguage: PrismAppLanguage {
        PrismAppLanguage.parse(preferredLanguage)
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
