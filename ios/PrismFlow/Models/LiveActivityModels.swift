import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Shared ActivityKit attributes compiled into BOTH `PrismFlow` and `PrismFlowLiveActivity`.
/// Intentionally has ZERO UIKit or app-internal dependencies and embeds tiny JPEG artwork bytes
/// (`<= 2,400` raw bytes = `<= 3,200` Base64URL bytes) directly so encoded JSON stays safely under
/// ActivityKit's 4,096-byte hard payload limit with ZERO App Groups entitlement.
public struct PrismLiveActivityAttributes: ActivityAttributes, Hashable, Sendable {
    public var trackId: String

    public init(trackId: String) {
        self.trackId = trackId
    }

    public struct ContentState: Codable, Hashable, Sendable {
        /// Safe raw JPEG byte cap (`2,400` bytes -> `3,200` Base64URL bytes, zero `/` escapes) so full JSON
        /// payload including worst-case 3-byte CJK metadata stays strictly under ActivityKit's 4,096-byte limit.
        public static let maxCoverJPEGBytes: Int = 2_400
        public static let maxTitleCharacters: Int = 64
        public static let maxArtistCharacters: Int = 48
        public static let maxLyricCharacters: Int = 80
        private static let maxTitleUTF8Bytes: Int = 192
        private static let maxArtistUTF8Bytes: Int = 144
        private static let maxLyricUTF8Bytes: Int = 240

        public var trackTitle: String
        public var artist: String
        public var isPlaying: Bool
        public var coverJPEGData: Data?
        public var accentHex: UInt32
        public var lyricLine: String?
        public var elapsedSeconds: Double
        public var durationSeconds: Double
        public var updatedAt: Date

        public init(
            trackTitle: String,
            artist: String,
            isPlaying: Bool,
            coverJPEGData: Data? = nil,
            accentHex: UInt32 = 0x7C6FF6,
            lyricLine: String? = nil,
            elapsedSeconds: Double = 0,
            durationSeconds: Double = 0,
            updatedAt: Date = Date()
        ) {
            self.trackTitle = Self.clampText(trackTitle, maxCharacters: Self.maxTitleCharacters, maxUTF8Bytes: Self.maxTitleUTF8Bytes)
            self.artist = Self.clampText(artist, maxCharacters: Self.maxArtistCharacters, maxUTF8Bytes: Self.maxArtistUTF8Bytes)
            self.isPlaying = isPlaying
            if let data = coverJPEGData, !data.isEmpty, data.count <= Self.maxCoverJPEGBytes {
                self.coverJPEGData = data
            } else {
                self.coverJPEGData = nil
            }
            self.accentHex = accentHex
            self.lyricLine = Self.normalizeLyric(lyricLine)
            self.elapsedSeconds = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0
            self.durationSeconds = durationSeconds.isFinite ? max(0, durationSeconds) : 0
            self.updatedAt = updatedAt
        }

        private enum CodingKeys: String, CodingKey {
            case trackTitle, artist, isPlaying, coverJPEGData, accentHex, lyricLine, elapsedSeconds, durationSeconds, updatedAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let rawTitle = try c.decodeIfPresent(String.self, forKey: .trackTitle) ?? ""
            let rawArtist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
            self.trackTitle = Self.clampText(rawTitle, maxCharacters: Self.maxTitleCharacters, maxUTF8Bytes: Self.maxTitleUTF8Bytes)
            self.artist = Self.clampText(rawArtist, maxCharacters: Self.maxArtistCharacters, maxUTF8Bytes: Self.maxArtistUTF8Bytes)
            self.isPlaying = try c.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
            if let rawCoverString = try c.decodeIfPresent(String.self, forKey: .coverJPEGData),
               let decodedCover = Self.decodeBase64Flexible(rawCoverString),
               !decodedCover.isEmpty,
               decodedCover.count <= Self.maxCoverJPEGBytes {
                self.coverJPEGData = decodedCover
            } else {
                self.coverJPEGData = nil
            }
            self.accentHex = try c.decodeIfPresent(UInt32.self, forKey: .accentHex) ?? 0x7C6FF6
            self.lyricLine = Self.normalizeLyric(try c.decodeIfPresent(String.self, forKey: .lyricLine))
            let rawElapsed = try c.decodeIfPresent(Double.self, forKey: .elapsedSeconds) ?? 0
            let rawDuration = try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 0
            self.elapsedSeconds = rawElapsed.isFinite ? max(0, rawElapsed) : 0
            self.durationSeconds = rawDuration.isFinite ? max(0, rawDuration) : 0
            self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        }

        /// Encodes `coverJPEGData` as a Base64URL string (`+` -> `-`, `/` -> `_`, no `=` padding) so
        /// Apple's default `JSONEncoder` (used internally by ActivityKit) never escapes `/` as `\/`,
        /// guaranteeing worst-case JSON size stays strictly <= 4,096 bytes for ANY byte pattern.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(trackTitle, forKey: .trackTitle)
            try c.encode(artist, forKey: .artist)
            try c.encode(isPlaying, forKey: .isPlaying)
            if let data = coverJPEGData, !data.isEmpty, data.count <= Self.maxCoverJPEGBytes {
                try c.encode(Self.encodeBase64URL(data), forKey: .coverJPEGData)
            }
            try c.encode(accentHex, forKey: .accentHex)
            try c.encodeIfPresent(lyricLine, forKey: .lyricLine)
            try c.encode(elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0, forKey: .elapsedSeconds)
            try c.encode(durationSeconds.isFinite ? max(0, durationSeconds) : 0, forKey: .durationSeconds)
            try c.encode(updatedAt, forKey: .updatedAt)
        }

        public var progressFraction: Double {
            progressFraction(at: Date())
        }

        public func progressFraction(at referenceDate: Date) -> Double {
            guard durationSeconds > 0 else { return 0 }
            let liveElapsed: Double
            if isPlaying {
                liveElapsed = elapsedSeconds + max(0, referenceDate.timeIntervalSince(updatedAt))
            } else {
                liveElapsed = elapsedSeconds
            }
            return min(max(liveElapsed / durationSeconds, 0), 1)
        }

        private static func encodeBase64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }

        private static func decodeBase64Flexible(_ string: String) -> Data? {
            var base64 = string
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            let remainder = base64.count % 4
            if remainder == 2 {
                base64.append("==")
            } else if remainder == 3 {
                base64.append("=")
            } else if remainder == 1 {
                return nil
            }
            return Data(base64Encoded: base64)
        }

        private static func normalizeLyric(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return clampText(trimmed, maxCharacters: maxLyricCharacters, maxUTF8Bytes: maxLyricUTF8Bytes)
        }

        private static func clampText(_ text: String, maxCharacters: Int, maxUTF8Bytes: Int) -> String {
            if text.count <= maxCharacters && text.utf8.count <= maxUTF8Bytes {
                return text
            }
            var result = ""
            var charCount = 0
            var byteCount = 0
            for ch in text {
                let chBytes = ch.utf8.count
                if charCount + 1 > maxCharacters || byteCount + chBytes > maxUTF8Bytes {
                    break
                }
                result.append(ch)
                charCount += 1
                byteCount += chBytes
            }
            return result
        }
    }
}
#endif
