import Foundation

// MARK: - Timed & Word-by-Word Lyrics

/// Absolute media positions in milliseconds. Display timing offset is applied by the playback view.
public struct TimedLyricWord: Codable, Hashable, Sendable {
    public let startMs: Int64
    public let endMs: Int64
    public let text: String

    public init(startMs: Int64, endMs: Int64, text: String) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }
}

public struct TimedLyric: Identifiable, Codable, Hashable, Sendable {
    public let startMs: Int64
    public let text: String
    public var translation: String?
    public let words: [TimedLyricWord]

    public var id: String {
        "\(startMs)-\(text.hashValue)"
    }

    public init(
        startMs: Int64,
        text: String,
        translation: String? = nil,
        words: [TimedLyricWord] = []
    ) {
        self.startMs = startMs
        self.text = text
        self.translation = translation
        self.words = words
    }

    public var hasWordTiming: Bool {
        guard !words.isEmpty, words.count <= 1024 else { return false }
        for (index, word) in words.enumerated() {
            if word.startMs < 0 || word.endMs <= word.startMs || word.text.isEmpty {
                return false
            }
            if index > 0 && words[index - 1].startMs > word.startMs {
                return false
            }
        }
        let joined = words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return joined == text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public extension Array where Element == TimedLyric {
    var hasWordTiming: Bool {
        contains { $0.hasWordTiming }
    }
}

// MARK: - Local Sidecar / Embedded Lyric Result

public struct LocalLyricText: Equatable, Sendable {
    public let lines: [TimedLyric]
    public let plainLines: [String]

    public init(lines: [TimedLyric] = [], plainLines: [String] = []) {
        self.lines = lines
        self.plainLines = plainLines
    }

    public var isEmpty: Bool {
        lines.isEmpty && plainLines.isEmpty
    }

    /// 3 = word-timed, 2 = line-timed, 1 = plain text, 0 = empty.
    public var quality: Int {
        if lines.hasWordTiming { return 3 }
        if !lines.isEmpty { return 2 }
        if !plainLines.isEmpty { return 1 }
        return 0
    }
}

// MARK: - Online Lyrics Contracts

public enum LyricAvailability: String, Codable, Equatable, Sendable {
    case idle
    case checkingLocal
    case searching
    case offline
    case retryable
    case permissionDenied
    case rateLimited
    case parseFailure
    case ambiguous
    case notFound
}

public struct OnlineLyricCredit: Codable, Hashable, Sendable {
    public let sourceUrl: String
    public let contributor: String
    public let contributorUrl: String
    public let sourceName: String

    public init(
        sourceUrl: String,
        contributor: String,
        contributorUrl: String,
        sourceName: String = "Unison"
    ) {
        self.sourceUrl = sourceUrl
        self.contributor = contributor
        self.contributorUrl = contributorUrl
        self.sourceName = sourceName
    }
}

public enum OnlineLyricIssue: String, Codable, Equatable, Sendable {
    case notFound
    case instrumental
    case notSynchronized
    case mismatch
    case ambiguous
    case throttled
    case accessDenied
    case timeout
    case network
    case provider
    case invalidResponse

    public var isDefinitive: Bool {
        self == .notFound || self == .instrumental || self == .notSynchronized
    }
}

public enum OnlineLyricResult: Equatable, Sendable {
    case found(lines: [TimedLyric], plainLines: [String] = [], credit: OnlineLyricCredit? = nil)
    case unavailable(OnlineLyricIssue)
}

public struct OnlineLyricCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let album: String
    public let durationMs: Int64
    public let sourceName: String
    public let lines: [TimedLyric]
    public let plainLines: [String]
    public let credit: OnlineLyricCredit?

    public var hasWordTiming: Bool {
        lines.hasWordTiming
    }

    public init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        durationMs: Int64 = 0,
        sourceName: String,
        lines: [TimedLyric] = [],
        plainLines: [String] = [],
        credit: OnlineLyricCredit? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = max(0, durationMs)
        self.sourceName = sourceName
        self.lines = lines
        self.plainLines = plainLines
        self.credit = credit
    }
}

public struct OnlineLyricKey: Hashable, Sendable {
    public let title: String
    public let artist: String?
    public let album: String?
    public let durationSeconds: Double?

    public init(title: String, artist: String? = nil, album: String? = nil, durationSeconds: Double? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
    }

    public var hasExactSignature: Bool {
        artist != nil && durationSeconds != nil
    }

    private static let unknownValues: Set<String> = [
        "unknown", "unknown artist", "unknown album", "未知", "未知艺人",
        "未知艺术家", "未知专辑", "未知歌曲", "unknown track"
    ]

    public static func canonical(_ value: String) -> String {
        let folded = value
            .precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return folded.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private static func sanitizeField(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 240 else { return nil }
        guard !unknownValues.contains(canonical(trimmed)) else { return nil }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        let lower = trimmed.lowercased()
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") || trimmed.hasPrefix("\\") ||
            trimmed.contains("://") || trimmed.contains("\\") || trimmed.contains("../") ||
            trimmed.hasPrefix("./") || lower.hasPrefix("file:") || lower.hasPrefix("content:") {
            return nil
        }
        if trimmed.range(of: #"^[a-zA-Z]:[/\\]"#, options: .regularExpression) != nil { return nil }
        if trimmed.range(of: #"[^\s@]+@[^\s@]+\.[^\s@]+"#, options: .regularExpression) != nil { return nil }
        return trimmed
    }

    public static func from(title: String, artist: String, album: String, durationMs: Int64) -> OnlineLyricKey? {
        guard let cleanTitle = sanitizeField(title) else { return nil }
        let duration: Double? = (durationMs >= 1_000 && durationMs <= 3_600_000) ? Double(durationMs) / 1000.0 : nil
        return OnlineLyricKey(
            title: cleanTitle,
            artist: sanitizeField(artist),
            album: sanitizeField(album),
            durationSeconds: duration
        )
    }

    public func withoutTrackNumber() -> OnlineLyricKey? {
        guard artist != nil || durationSeconds != nil else { return nil }
        guard let range = title.range(of: #"^[0-9]{1,2}(?:\s*[-–—]\s+|[.)]\s+)"#, options: .regularExpression) else {
            return nil
        }
        let clean = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 2, clean != title else { return nil }
        return OnlineLyricKey(title: clean, artist: artist, album: album, durationSeconds: durationSeconds)
    }

    public func withoutDecorativeBrackets() -> OnlineLyricKey? {
        let pattern = #"\([^()]*\)|\[[^\[\]]*\]|（[^（）]*）|【[^【】]*】|「[^「」]*」|『[^『』]*』"#
        let stripped = title
            .replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty, Self.canonical(stripped) != Self.canonical(title) else { return nil }
        return OnlineLyricKey(title: stripped, artist: artist, album: album, durationSeconds: durationSeconds)
    }
}
