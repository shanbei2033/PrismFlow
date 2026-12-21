import Foundation

// MARK: - Playback Track & Modes

public struct PlaybackTrack: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var artist: String
    public var album: String
    public var uri: String
    public var artworkUri: String?
    public var durationMs: Int64
    public var isLocal: Bool
    public var provider: String?
    public var providerTrackId: String?
    public var embeddedArtSource: String?
    public var headers: [String: String]

    public init(
        id: String,
        title: String,
        artist: String = "",
        album: String = "",
        uri: String,
        artworkUri: String? = nil,
        durationMs: Int64 = 0,
        isLocal: Bool = false,
        provider: String? = nil,
        providerTrackId: String? = nil,
        embeddedArtSource: String? = nil,
        headers: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.uri = uri
        self.artworkUri = artworkUri
        self.durationMs = max(0, durationMs)
        self.isLocal = isLocal
        self.provider = provider
        self.providerTrackId = providerTrackId
        self.embeddedArtSource = embeddedArtSource
        self.headers = headers
    }

    public static func virtualOnlineURI(for catalogTrack: CatalogTrack) -> String {
        let provider = (catalogTrack.provider ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let trackId = (catalogTrack.providerTrackId ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var segmentAllowed = CharacterSet.urlPathAllowed
        segmentAllowed.remove(charactersIn: "/?#")
        if !provider.isEmpty && !trackId.isEmpty {
            let encodedId = trackId.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? trackId
            return "online://\(provider)/\(encodedId)"
        }
        let safeId = catalogTrack.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawId = safeId.isEmpty ? UUID().uuidString : safeId
        let encodedId = rawId.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? rawId
        return "online://resolve/\(encodedId)"
    }

    public var isVirtualOnlineURI: Bool {
        uri.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("online://")
    }

    public static func appleMusicURI(storeId: String) -> String {
        let digits = storeId.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(AppleMusicConstants.uriScheme)://track/\(digits)"
    }

    public var isAppleMusicURI: Bool {
        uri.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("\(AppleMusicConstants.uriScheme)://")
    }

    public var appleMusicStoreID: String? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let prefix = "\(AppleMusicConstants.uriScheme)://"
        if lower.hasPrefix(prefix) {
            let remainder = String(trimmed.dropFirst(prefix.count))
            let parts = remainder.split(separator: "/").map(String.init)
            if parts.first?.lowercased() == "companion" {
                return nil
            }
            if parts.count == 1, !parts[0].isEmpty, parts[0].allSatisfy(\.isNumber) {
                return parts[0]
            }
            if parts.count == 2,
               ["track", "store"].contains(parts[0].lowercased()),
               !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) {
                return parts[1]
            }
            return nil
        }
        let normProvider = (provider ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normProvider == AppleMusicConstants.providerId ||
            normProvider == "applemusic" ||
            normProvider == "apple music" ||
            normProvider == "itunes" {
            let pid = (providerTrackId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !pid.isEmpty, pid.allSatisfy(\.isNumber) {
                return pid
            }
        }
        return nil
    }

    public var appleMusicPersistentID: String? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let prefix = "\(AppleMusicConstants.uriScheme)://companion/"
        guard lower.hasPrefix(prefix) else { return nil }
        let remainder = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remainder.isEmpty, remainder != "0", remainder.allSatisfy(\.isNumber) else { return nil }
        return remainder
    }

    public init?(
        catalogTrack: CatalogTrack,
        headers: [String: String] = [:],
        allowVirtualOnline: Bool = true
    ) {
        let trimmedURI = catalogTrack.playbackUri?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedURI: String
        if !trimmedURI.isEmpty {
            resolvedURI = trimmedURI
        } else if allowVirtualOnline && !catalogTrack.isLocal {
            resolvedURI = Self.virtualOnlineURI(for: catalogTrack)
        } else {
            return nil
        }
        self.id = catalogTrack.id
        self.title = catalogTrack.title
        self.artist = catalogTrack.artist
        self.album = catalogTrack.album
        self.uri = resolvedURI
        self.artworkUri = catalogTrack.artworkUri
        self.durationMs = catalogTrack.durationMs
        self.isLocal = catalogTrack.isLocal
        self.provider = catalogTrack.provider
        self.providerTrackId = catalogTrack.providerTrackId
        self.embeddedArtSource = catalogTrack.embeddedArtSource
        self.headers = headers
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, uri, artworkUri, durationMs, isLocal, provider, providerTrackId, embeddedArtSource, headers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? ""
        self.album = try container.decodeIfPresent(String.self, forKey: .album) ?? ""
        self.uri = try container.decode(String.self, forKey: .uri)
        self.artworkUri = try container.decodeIfPresent(String.self, forKey: .artworkUri)
        self.durationMs = max(0, try container.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0)
        self.isLocal = try container.decodeIfPresent(Bool.self, forKey: .isLocal) ?? false
        self.provider = try container.decodeIfPresent(String.self, forKey: .provider)
        self.providerTrackId = try container.decodeIfPresent(String.self, forKey: .providerTrackId)
        self.embeddedArtSource = try container.decodeIfPresent(String.self, forKey: .embeddedArtSource)
        self.headers = try container.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
    }

    public func toCatalogTrack() -> CatalogTrack {
        CatalogTrack(
            id: id,
            title: title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            artworkUri: artworkUri,
            playbackUri: uri,
            provider: provider,
            providerTrackId: providerTrackId,
            isLocal: isLocal,
            embeddedArtSource: embeddedArtSource
        )
    }
}

public enum PlaybackRepeatMode: Int, Codable, CaseIterable, Sendable {
    case off = 0
    case all = 1
    case one = 2

    public func next() -> PlaybackRepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

public enum PlaybackMode: String, Codable, CaseIterable, Sendable {
    case sequential
    case repeatAll
    case repeatOne
    case shuffle

    public var repeatMode: PlaybackRepeatMode {
        switch self {
        case .sequential: return .off
        case .repeatAll: return .all
        case .repeatOne: return .one
        case .shuffle: return .all
        }
    }

    public var isShuffle: Bool {
        self == .shuffle
    }

    public func next() -> PlaybackMode {
        switch self {
        case .sequential: return .repeatAll
        case .repeatAll: return .repeatOne
        case .repeatOne: return .shuffle
        case .shuffle: return .sequential
        }
    }

    public static func from(repeatMode: PlaybackRepeatMode, shuffle: Bool) -> PlaybackMode {
        if shuffle { return .shuffle }
        switch repeatMode {
        case .off: return .sequential
        case .all: return .repeatAll
        case .one: return .repeatOne
        }
    }
}

// MARK: - High-Frequency Playback Progress (Decoupled for 120Hz ProMotion)

public struct PlaybackProgressSnapshot: Equatable, Sendable {
    public let positionMs: Int64
    public let durationMs: Int64
    public let isPlaying: Bool

    public init(positionMs: Int64 = 0, durationMs: Int64 = 0, isPlaying: Bool = false) {
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.isPlaying = isPlaying
    }
}

// MARK: - Playback State & Snapshots

public struct PlaybackState: Equatable, Sendable {
    public var queue: [PlaybackTrack]
    public var currentIndex: Int
    public var positionMs: Int64
    public var durationMs: Int64
    public var isPlaying: Bool
    public var isBuffering: Bool
    public var shuffleEnabled: Bool
    public var repeatMode: PlaybackRepeatMode
    public var error: String?
    public var canSeek: Bool
    public var canSkipPrevious: Bool
    public var canSkipNext: Bool
    public var playbackBackend: PlaybackBackendKind
    public var isAppleMusicCompanion: Bool

    public init(
        queue: [PlaybackTrack] = [],
        currentIndex: Int = -1,
        positionMs: Int64 = 0,
        durationMs: Int64 = 0,
        isPlaying: Bool = false,
        isBuffering: Bool = false,
        shuffleEnabled: Bool = false,
        repeatMode: PlaybackRepeatMode = .off,
        error: String? = nil,
        canSeek: Bool = false,
        canSkipPrevious: Bool = false,
        canSkipNext: Bool = false,
        playbackBackend: PlaybackBackendKind = .avPlayer,
        isAppleMusicCompanion: Bool = false
    ) {
        self.queue = queue
        self.currentIndex = currentIndex
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.shuffleEnabled = shuffleEnabled
        self.repeatMode = repeatMode
        self.error = error
        self.canSeek = canSeek
        self.canSkipPrevious = canSkipPrevious
        self.canSkipNext = canSkipNext
        self.playbackBackend = playbackBackend
        self.isAppleMusicCompanion = isAppleMusicCompanion
    }

    public var currentTrack: PlaybackTrack? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    public var mode: PlaybackMode {
        PlaybackMode.from(repeatMode: repeatMode, shuffle: shuffleEnabled)
    }
}

public struct PlaybackSnapshot: Codable, Equatable, Sendable {
    public let tracks: [PlaybackTrack]
    public let index: Int
    public let positionMs: Int64
    public let shuffle: Bool
    public let repeatMode: PlaybackRepeatMode

    public init(
        tracks: [PlaybackTrack],
        index: Int,
        positionMs: Int64,
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode
    ) {
        self.tracks = tracks
        self.index = index
        self.positionMs = max(0, positionMs)
        self.shuffle = shuffle
        self.repeatMode = repeatMode
    }

    private enum CodingKeys: String, CodingKey {
        case tracks, index, positionMs, shuffle, repeatMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tracks = try c.decodeIfPresent([PlaybackTrack].self, forKey: .tracks) ?? []
        self.index = max(0, try c.decodeIfPresent(Int.self, forKey: .index) ?? 0)
        self.positionMs = max(0, try c.decodeIfPresent(Int64.self, forKey: .positionMs) ?? 0)
        self.shuffle = try c.decodeIfPresent(Bool.self, forKey: .shuffle) ?? false
        self.repeatMode = try c.decodeIfPresent(PlaybackRepeatMode.self, forKey: .repeatMode) ?? .off
    }
}

public struct PlaybackContextEntry: Equatable, Sendable {
    public let entryId: String
    public let trackId: String

    public init(entryId: String, trackId: String) {
        self.entryId = entryId
        self.trackId = trackId
    }
}

public struct ContextPlaybackQueue: Equatable, Sendable {
    public let tracks: [PlaybackTrack]
    public let startIndex: Int

    public init(tracks: [PlaybackTrack], startIndex: Int) {
        self.tracks = tracks
        self.startIndex = startIndex
    }
}

public struct AudioOutputRoute: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let portType: String
    public let isSelected: Bool

    public init(id: String, name: String, portType: String, isSelected: Bool = false) {
        self.id = id
        self.name = name
        self.portType = portType
        self.isSelected = isSelected
    }
}
