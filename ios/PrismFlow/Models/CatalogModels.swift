import Foundation

// MARK: - Sandbox Path Rebasing & Canonical File URL Helpers

/// Handles iOS container UUID rotation (`/var/mobile/Containers/Data/Application/<OLD-UUID>/...`)
/// across IPA reinstalls/updates, plus `/private/var/` symlink canonicalization and raw file path parsing.
public enum SandboxPathRebaser {
    private static let managedSubpathMarkers: [String] = [
        "/Library/Application Support/PrismFlow/",
        "/Application Support/PrismFlow/"
    ]

    public static func defaultStorageDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }

    public static func parseFileURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        if let parsed = URL(string: trimmed) {
            return parsed
        }
        if trimmed.lowercased().hasPrefix("file://") {
            let stripped = String(trimmed.dropFirst("file://".count))
            let decoded = stripped.removingPercentEncoding ?? stripped
            return URL(fileURLWithPath: decoded)
        }
        return nil
    }

    public static func canonicalFilePath(for url: URL) -> String {
        let standardized = url.standardizedFileURL.resolvingSymlinksInPath().path
        if standardized.hasPrefix("/private/var/") {
            return String(standardized.dropFirst("/private".count))
        }
        return standardized
    }

    /// If `uriString` is a `file://` URL pointing into a rotated app sandbox's `PrismFlow/` storage
    /// (e.g. `Covers/...`, `ImportedAudio/...`, `ArtworkCache/...`), rebases it to `storageDirectory`.
    public static func rebaseManagedFileURI(_ uriString: String, storageDirectory: URL? = nil) -> String {
        guard let url = parseFileURL(uriString), url.isFileURL else { return uriString }
        return rebaseManagedFileURL(url, storageDirectory: storageDirectory).absoluteString
    }

    public static func rebaseManagedFileURL(_ url: URL, storageDirectory: URL? = nil) -> URL {
        guard url.isFileURL else { return url }
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let targetBase = storageDirectory ?? defaultStorageDirectory()
        let path = url.path

        // 1. Standard iOS sandbox marker `/Library/Application Support/PrismFlow/<relative>`
        for marker in managedSubpathMarkers {
            if let range = path.range(of: marker) {
                let relative = String(path[range.upperBound...])
                if !relative.isEmpty {
                    let rebased = targetBase.appendingPathComponent(relative, isDirectory: false)
                    if FileManager.default.fileExists(atPath: rebased.path) {
                        return rebased
                    }
                }
            }
        }

        // 2. Direct subfolder markers for custom/test storage directories (`Covers/`, `ImportedAudio/`, `ArtworkCache/`, `RemoteCovers/`)
        for folder in ["Covers/", "ImportedAudio/", "ArtworkCache/", "RemoteCovers/"] {
            if let range = path.range(of: "/" + folder) {
                let relative = String(path[range.lowerBound...].dropFirst())
                if !relative.isEmpty {
                    let rebased = targetBase.appendingPathComponent(relative, isDirectory: false)
                    if FileManager.default.fileExists(atPath: rebased.path) {
                        return rebased
                    }
                }
            }
        }

        return url
    }
}

// MARK: - Catalog Track & Snapshot

public struct CatalogTrack: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var artist: String
    public var album: String
    public var durationMs: Int64
    public var artworkUri: String?
    public var playbackUri: String?
    public var provider: String?
    public var providerTrackId: String?
    public var isrc: String?
    public var isLocal: Bool
    public var embeddedArtSource: String?
    public var fileSize: Int64?
    public var modifiedAtMs: Int64?
    public var sourceLabel: String?

    public init(
        id: String,
        title: String,
        artist: String = "",
        album: String = "",
        durationMs: Int64 = 0,
        artworkUri: String? = nil,
        playbackUri: String? = nil,
        provider: String? = nil,
        providerTrackId: String? = nil,
        isrc: String? = nil,
        isLocal: Bool = false,
        embeddedArtSource: String? = nil,
        fileSize: Int64? = nil,
        modifiedAtMs: Int64? = nil,
        sourceLabel: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = max(0, durationMs)
        self.artworkUri = artworkUri
        self.playbackUri = playbackUri
        self.provider = provider
        self.providerTrackId = providerTrackId
        self.isrc = isrc
        self.isLocal = isLocal
        self.embeddedArtSource = embeddedArtSource
        self.fileSize = fileSize
        self.modifiedAtMs = modifiedAtMs
        self.sourceLabel = sourceLabel
    }

    public var isPlayable: Bool {
        guard let uri = playbackUri, !uri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return true
    }

    public var displayArtist: String {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未知艺术家" : trimmed
    }

    public var displayAlbum: String {
        let trimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未知专辑" : trimmed
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, durationMs, artworkUri, playbackUri, provider, providerTrackId, isrc, isLocal, embeddedArtSource, fileSize, modifiedAtMs, sourceLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        self.album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        self.durationMs = max(0, try c.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0)
        self.artworkUri = try c.decodeIfPresent(String.self, forKey: .artworkUri)
        self.playbackUri = try c.decodeIfPresent(String.self, forKey: .playbackUri)
        self.provider = try c.decodeIfPresent(String.self, forKey: .provider)
        self.providerTrackId = try c.decodeIfPresent(String.self, forKey: .providerTrackId)
        self.isrc = try c.decodeIfPresent(String.self, forKey: .isrc)
        self.isLocal = try c.decodeIfPresent(Bool.self, forKey: .isLocal) ?? false
        self.embeddedArtSource = try c.decodeIfPresent(String.self, forKey: .embeddedArtSource)
        self.fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        self.modifiedAtMs = try c.decodeIfPresent(Int64.self, forKey: .modifiedAtMs)
        self.sourceLabel = try c.decodeIfPresent(String.self, forKey: .sourceLabel)
    }
}

public struct CatalogSnapshot: Codable, Equatable, Sendable {
    public var tracks: [CatalogTrack]
    public var favoriteIds: Set<String>

    public init(tracks: [CatalogTrack] = [], favoriteIds: Set<String> = []) {
        self.tracks = tracks
        self.favoriteIds = favoriteIds
    }

    public var favorites: [CatalogTrack] {
        tracks.filter { favoriteIds.contains($0.id) }
    }

    public func search(_ query: String) -> [CatalogTrack] {
        let parts = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !parts.isEmpty else { return tracks }
        return tracks.filter { track in
            let haystack = "\(track.title) \(track.artist) \(track.album)".lowercased()
            return parts.allSatisfy { haystack.contains($0) }
        }
    }
}

// MARK: - Import & Scan Diagnostics

public struct CatalogMetadataStats: Codable, Equatable, Sendable {
    public var fallbackRecovered: Int
    public var noTagsDetected: Int
    public var partialTags: Int
    public var lookupIssues: Int
    public var readerIssues: Int
    public var permissionFailures: Int
    public var readFailures: Int

    public init(
        fallbackRecovered: Int = 0,
        noTagsDetected: Int = 0,
        partialTags: Int = 0,
        lookupIssues: Int = 0,
        readerIssues: Int = 0,
        permissionFailures: Int = 0,
        readFailures: Int = 0
    ) {
        self.fallbackRecovered = fallbackRecovered
        self.noTagsDetected = noTagsDetected
        self.partialTags = partialTags
        self.lookupIssues = lookupIssues
        self.readerIssues = readerIssues
        self.permissionFailures = permissionFailures
        self.readFailures = readFailures
    }

    public static func + (lhs: CatalogMetadataStats, rhs: CatalogMetadataStats) -> CatalogMetadataStats {
        CatalogMetadataStats(
            fallbackRecovered: lhs.fallbackRecovered + rhs.fallbackRecovered,
            noTagsDetected: lhs.noTagsDetected + rhs.noTagsDetected,
            partialTags: lhs.partialTags + rhs.partialTags,
            lookupIssues: lhs.lookupIssues + rhs.lookupIssues,
            readerIssues: lhs.readerIssues + rhs.readerIssues,
            permissionFailures: lhs.permissionFailures + rhs.permissionFailures,
            readFailures: lhs.readFailures + rhs.readFailures
        )
    }
}

public struct CatalogImportResult: Equatable, Sendable {
    public let snapshot: CatalogSnapshot
    public let imported: Int
    public let failed: Int
    public let warning: String?
    public let metadata: CatalogMetadataStats

    public init(
        snapshot: CatalogSnapshot,
        imported: Int,
        failed: Int,
        warning: String? = nil,
        metadata: CatalogMetadataStats = CatalogMetadataStats()
    ) {
        self.snapshot = snapshot
        self.imported = imported
        self.failed = failed
        self.warning = warning
        self.metadata = metadata
    }
}

public struct CatalogSource: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var displayName: String
    public var uri: String
    public var bookmarkData: Data?
    public var hasPermission: Bool
    public var isDirectory: Bool

    public init(
        id: String,
        displayName: String,
        uri: String,
        bookmarkData: Data? = nil,
        hasPermission: Bool = true,
        isDirectory: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.uri = uri
        self.bookmarkData = bookmarkData
        self.hasPermission = hasPermission
        self.isDirectory = isDirectory
    }
}

// MARK: - Provider Playback Entitlement

public enum ProviderPlaybackFailure: String, Codable, Equatable, Sendable {
    case signIn
    case accessDenied
    case network
    case previewOnly
    case unavailable
}

public enum ProviderPlaybackResult: Equatable, Sendable {
    case ready(mediaUri: String, headers: [String: String] = [:])
    case failed(ProviderPlaybackFailure)
}

// MARK: - Playlists & Collections

public struct PlaylistProviderIdentity: Codable, Hashable, Sendable {
    public let provider: String
    public let trackId: String

    public init(provider: String, trackId: String) {
        self.provider = provider
        self.trackId = trackId
    }

    public static func safe(provider: String?, trackId: String?) -> PlaylistProviderIdentity? {
        guard let rawProvider = provider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              let rawTrack = trackId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawProvider.isEmpty, !rawTrack.isEmpty else {
            return nil
        }
        guard rawProvider.count <= 32, rawTrack.count <= 128 else { return nil }
        let providerAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-")
        let trackAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        guard let firstP = rawProvider.unicodeScalars.first,
              CharacterSet.lowercaseLetters.union(.decimalDigits).contains(firstP),
              rawProvider.unicodeScalars.allSatisfy({ providerAllowed.contains($0) }),
              let firstT = rawTrack.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(firstT),
              rawTrack.unicodeScalars.allSatisfy({ trackAllowed.contains($0) }) else {
            return nil
        }
        return PlaylistProviderIdentity(provider: rawProvider, trackId: rawTrack)
    }
}

public struct SavedPlaylistEntry: Identifiable, Codable, Hashable, Sendable {
    public let entryId: String
    public let trackId: String
    public var title: String
    public var artist: String
    public var album: String
    public var durationMs: Int64
    public var provider: String?
    public var providerTrackId: String?

    public var id: String { entryId }

    public init(
        entryId: String = UUID().uuidString,
        trackId: String,
        title: String = "",
        artist: String = "",
        album: String = "",
        durationMs: Int64 = 0,
        provider: String? = nil,
        providerTrackId: String? = nil
    ) {
        self.entryId = entryId
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = max(0, durationMs)
        self.provider = provider
        self.providerTrackId = providerTrackId
    }

    public var identity: PlaylistProviderIdentity? {
        PlaylistProviderIdentity.safe(provider: provider, trackId: providerTrackId)
    }

    public func metadataOnly() -> CatalogTrack {
        CatalogTrack(
            id: trackId,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未找到曲目" : title,
            artist: artist,
            album: album,
            durationMs: durationMs,
            provider: provider,
            providerTrackId: providerTrackId
        )
    }

    private enum CodingKeys: String, CodingKey {
        case entryId, trackId, title, artist, album, durationMs, provider, providerTrackId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.entryId = try c.decodeIfPresent(String.self, forKey: .entryId) ?? UUID().uuidString
        self.trackId = try c.decode(String.self, forKey: .trackId)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        self.album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        self.durationMs = max(0, try c.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0)
        self.provider = try c.decodeIfPresent(String.self, forKey: .provider)
        self.providerTrackId = try c.decodeIfPresent(String.self, forKey: .providerTrackId)
    }
}

public struct SavedPlaylist: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var entries: [SavedPlaylistEntry]
    public var collageEntryIds: [String]
    public var customCoverUri: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        entries: [SavedPlaylistEntry] = [],
        collageEntryIds: [String] = [],
        customCoverUri: String? = nil
    ) {
        self.id = id
        self.name = name
        self.entries = entries
        self.collageEntryIds = collageEntryIds
        self.customCoverUri = customCoverUri
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, entries, collageEntryIds, customCoverUri
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.entries = try c.decodeIfPresent([SavedPlaylistEntry].self, forKey: .entries) ?? []
        self.collageEntryIds = try c.decodeIfPresent([String].self, forKey: .collageEntryIds) ?? []
        self.customCoverUri = try c.decodeIfPresent(String.self, forKey: .customCoverUri)
    }

    public var tracks: [String] {
        entries.map(\.trackId)
    }

    public var collageEntries: [SavedPlaylistEntry] {
        let matched = collageEntryIds.compactMap { id in
            entries.first(where: { $0.entryId == id })
        }
        return matched.count == 4 ? matched : []
    }
}

public struct ResolvedPlaylistEntry: Identifiable, Equatable, Sendable {
    public let entry: SavedPlaylistEntry
    public let track: CatalogTrack
    public let isInCurrentCatalog: Bool

    public var id: String { entry.entryId }

    public init(entry: SavedPlaylistEntry, track: CatalogTrack, isInCurrentCatalog: Bool) {
        self.entry = entry
        self.track = track
        self.isInCurrentCatalog = isInCurrentCatalog
    }
}

// MARK: - Metadata Overrides, Grouping & Sorting

public struct TrackMetadataOverride: Codable, Equatable, Sendable {
    public let trackId: String
    public var title: String?
    public var artist: String?
    public var album: String?
    public var coverUri: String?
    public var isManualCover: Bool
    public var isManualMetadata: Bool
    public var manualLyricContent: String?
    public var manualLyricSourceName: String?
    public var updatedAtMs: Int64

    public init(
        trackId: String,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        coverUri: String? = nil,
        isManualCover: Bool = false,
        isManualMetadata: Bool = false,
        manualLyricContent: String? = nil,
        manualLyricSourceName: String? = nil,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.trackId = trackId
        self.title = title
        self.artist = artist
        self.album = album
        self.coverUri = coverUri
        self.isManualCover = isManualCover
        self.isManualMetadata = isManualMetadata
        self.manualLyricContent = manualLyricContent
        self.manualLyricSourceName = manualLyricSourceName
        self.updatedAtMs = updatedAtMs
    }

    public var hasManualSelection: Bool {
        isManualCover || isManualMetadata || (manualLyricContent?.isEmpty == false)
    }

    private enum CodingKeys: String, CodingKey {
        case trackId, title, artist, album, coverUri, isManualCover, isManualMetadata, manualLyricContent, manualLyricSourceName, updatedAtMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.trackId = try c.decode(String.self, forKey: .trackId)
        self.title = try c.decodeIfPresent(String.self, forKey: .title)
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist)
        self.album = try c.decodeIfPresent(String.self, forKey: .album)
        self.coverUri = try c.decodeIfPresent(String.self, forKey: .coverUri)
        self.isManualCover = try c.decodeIfPresent(Bool.self, forKey: .isManualCover) ?? false
        self.isManualMetadata = try c.decodeIfPresent(Bool.self, forKey: .isManualMetadata) ?? false
        self.manualLyricContent = try c.decodeIfPresent(String.self, forKey: .manualLyricContent)
        self.manualLyricSourceName = try c.decodeIfPresent(String.self, forKey: .manualLyricSourceName)
        self.updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
    }
}

public struct ArtistGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let tracks: [CatalogTrack]
    public var portraitUri: String?
    public var fallbackArtworkUri: String?

    public init(
        id: String,
        name: String,
        tracks: [CatalogTrack],
        portraitUri: String? = nil,
        fallbackArtworkUri: String? = nil
    ) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.portraitUri = portraitUri
        self.fallbackArtworkUri = fallbackArtworkUri
    }
}

public struct AlbumGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let artist: String
    public let tracks: [CatalogTrack]
    public var artworkUri: String?

    public init(
        id: String,
        title: String,
        artist: String,
        tracks: [CatalogTrack],
        artworkUri: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.tracks = tracks
        self.artworkUri = artworkUri
    }
}

public enum TrackSortOrder: String, CaseIterable, Codable, Sendable {
    case titleAscending
    case artistAscending
    case albumAscending
    case durationDescending
    case recentlyAdded
}

public struct EmbeddedAudioTagData: Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var durationMs: Int64?
    public var artworkData: Data?
    public var artworkMimeType: String?
    public var unsyncedLyrics: String?
    public var syncedLyrics: [TimedLyric]

    public init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        durationMs: Int64? = nil,
        artworkData: Data? = nil,
        artworkMimeType: String? = nil,
        unsyncedLyrics: String? = nil,
        syncedLyrics: [TimedLyric] = []
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.artworkData = artworkData
        self.artworkMimeType = artworkMimeType
        self.unsyncedLyrics = unsyncedLyrics
        self.syncedLyrics = syncedLyrics
    }

    public var hasAnyMetadata: Bool {
        title != nil || artist != nil || album != nil
    }
}
