import Foundation

/// Persistent store for favorites, user playlists (with 4-track 2x2 mosaic cover policy & custom covers),
/// and recently played tracks.
public final class CollectionsStore: CollectionsStoreProtocol, @unchecked Sendable {
    public static let maxRecentTracks: Int = 100

    private struct PersistedState: Codable {
        var version: Int = 2
        var favoriteIds: Set<String> = []
        var playlists: [SavedPlaylist] = []
        var recents: [CatalogTrack] = []
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var state: PersistedState

    public var favoriteIds: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return state.favoriteIds
    }

    public var playlists: [SavedPlaylist] {
        lock.lock()
        defer { lock.unlock() }
        return state.playlists
    }

    public var recentTracks: [CatalogTrack] {
        lock.lock()
        defer { lock.unlock() }
        return state.recents
    }

    public init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("collections-v2.json")
        self.state = Self.loadFromDisk(url: self.fileURL) ?? PersistedState()
    }

    // MARK: - Favorites

    public func isFavorite(_ trackId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.favoriteIds.contains(trackId)
    }

    @discardableResult
    public func toggleFavorite(_ trackId: String) -> Bool {
        let clean = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        let nowFav: Bool
        if state.favoriteIds.contains(clean) {
            state.favoriteIds.remove(clean)
            nowFav = false
        } else {
            state.favoriteIds.insert(clean)
            nowFav = true
        }
        saveLocked()
        return nowFav
    }

    public func setFavorite(_ trackId: String, enabled: Bool) {
        let clean = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if enabled {
            state.favoriteIds.insert(clean)
        } else {
            state.favoriteIds.remove(clean)
        }
        saveLocked()
    }

    // MARK: - Playlists

    @discardableResult
    public func createPlaylist(name: String) -> SavedPlaylist? {
        guard let cleanName = Self.cleanPlaylistName(name) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let created = SavedPlaylist(id: UUID().uuidString, name: cleanName, entries: [], collageEntryIds: [])
        state.playlists.append(created)
        saveLocked()
        return created
    }

    @discardableResult
    public func renamePlaylist(id: String, name: String) -> Bool {
        guard let cleanName = Self.cleanPlaylistName(name) else { return false }
        return updatePlaylist(id: id) { playlist in
            var copy = playlist
            copy.name = cleanName
            return copy
        }
    }

    @discardableResult
    public func deletePlaylist(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let before = state.playlists.count
        state.playlists.removeAll { $0.id == id }
        guard state.playlists.count != before else { return false }
        saveLocked()
        return true
    }

    @discardableResult
    public func append(track: CatalogTrack, to playlistId: String) -> Bool {
        guard let entry = Self.makeEntry(from: track) else { return false }
        return updatePlaylist(id: playlistId) { playlist in
            Self.adding(entry, to: playlist)
        }
    }

    @discardableResult
    public func remove(trackId: String, from playlistId: String) -> Bool {
        updatePlaylist(id: playlistId) { playlist in
            Self.removing(from: playlist) { $0.trackId == trackId }
        }
    }

    @discardableResult
    public func removeEntry(entryId: String, from playlistId: String) -> Bool {
        updatePlaylist(id: playlistId) { playlist in
            Self.removing(from: playlist) { $0.entryId == entryId }
        }
    }

    @discardableResult
    public func moveEntry(in playlistId: String, from: Int, to: Int) -> Bool {
        updatePlaylist(id: playlistId) { playlist in
            guard from >= 0 && from < playlist.entries.count,
                  to >= 0 && to < playlist.entries.count else {
                return nil
            }
            if from == to { return playlist }
            var copy = playlist
            let item = copy.entries.remove(at: from)
            copy.entries.insert(item, at: to)
            return copy
        }
    }

    /// Sets an explicit 4-track 2x2 mosaic cover (nil restores auto-generated 2x2 mosaic).
    @discardableResult
    public func setCollage(for playlistId: String, entryIds: [String]?) -> Bool {
        updatePlaylist(id: playlistId) { playlist in
            var copy = playlist
            guard let entryIds else {
                copy.collageEntryIds = []
                return copy
            }
            // Must be exactly 4 unique entry IDs belonging to this playlist
            guard entryIds.count == 4, Set(entryIds).count == 4 else { return nil }
            let validIds = Set(playlist.entries.map(\.entryId))
            guard entryIds.allSatisfy({ validIds.contains($0) }) else { return nil }
            copy.collageEntryIds = entryIds
            copy.customCoverUri = nil
            return copy
        }
    }

    @discardableResult
    public func setCustomCover(for playlistId: String, coverUri: String?) -> Bool {
        updatePlaylist(id: playlistId) { playlist in
            var copy = playlist
            let trimmed = coverUri?.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.customCoverUri = (trimmed?.isEmpty == false) ? trimmed : nil
            return copy
        }
    }

    // MARK: - Resolution & 2x2 Mosaic Artwork

    public func resolveEntries(
        for playlist: SavedPlaylist,
        local: [CatalogTrack],
        online: [CatalogTrack] = []
    ) -> [ResolvedPlaylistEntry] {
        let localById = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let onlineById = Dictionary(online.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var onlineByProvider: [PlaylistProviderIdentity: CatalogTrack] = [:]
        for track in online {
            if let identity = PlaylistProviderIdentity.safe(provider: track.provider, trackId: track.providerTrackId) {
                onlineByProvider[identity] = track
            }
        }

        return playlist.entries.map { entry in
            let fresh: CatalogTrack?
            if let remoteId = entry.identity {
                fresh = onlineByProvider[remoteId] ?? onlineById[entry.trackId]
            } else {
                fresh = localById[entry.trackId] ?? onlineById[entry.trackId]
            }
            return ResolvedPlaylistEntry(
                entry: entry,
                track: fresh ?? entry.metadataOnly(),
                isInCurrentCatalog: fresh != nil
            )
        }
    }

    /// Returns up to 4 positional artwork URIs for the 2x2 playlist mosaic cover.
    /// If the user explicitly selected 4 collage entries, uses those in order (nil for missing artwork);
    /// otherwise picks up to 4 distinct artwork URIs from resolved playlist tracks.
    public func resolveCollageArtwork(
        for playlist: SavedPlaylist,
        local: [CatalogTrack],
        online: [CatalogTrack] = []
    ) -> [String?] {
        let resolved = resolveEntries(for: playlist, local: local, online: online)
        let byEntryId = Dictionary(resolved.map { ($0.entry.entryId, $0.track) }, uniquingKeysWith: { first, _ in first })

        let explicit = playlist.collageEntries
        if explicit.count == 4 {
            return explicit.map { byEntryId[$0.entryId]?.artworkUri }
        }

        var result: [String?] = []
        var seen = Set<String>()
        for item in resolved {
            if let art = item.track.artworkUri, !art.isEmpty, seen.insert(art).inserted {
                result.append(art)
                if result.count == 4 { break }
            }
        }
        return result
    }

    // MARK: - Recently Played

    public func recordRecent(_ track: CatalogTrack) {
        lock.lock()
        defer { lock.unlock() }
        state.recents.removeAll { $0.id == track.id }
        state.recents.insert(track, at: 0)
        if state.recents.count > Self.maxRecentTracks {
            state.recents = Array(state.recents.prefix(Self.maxRecentTracks))
        }
        saveLocked()
    }

    // MARK: - Internal Helpers

    private func updatePlaylist(id: String, mutate: (SavedPlaylist) -> SavedPlaylist?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let index = state.playlists.firstIndex(where: { $0.id == id }) else { return false }
        guard let updated = mutate(state.playlists[index]) else { return false }
        state.playlists[index] = updated
        saveLocked()
        return true
    }

    private static func cleanPlaylistName(_ raw: String) -> String? {
        let cleaned = raw
            .unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(80))
    }

    private static func cleanSavedText(_ raw: String) -> String {
        let noControls = raw
            .unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
        let noUrls = noControls.replacingOccurrences(
            of: #"(?i)\b(?:https?|content|file|ftp)://\S+"#,
            with: "",
            options: .regularExpression
        )
        return String(noUrls.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
    }

    private static func makeEntry(from track: CatalogTrack) -> SavedPlaylistEntry? {
        let id = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 220 else { return nil }
        let identity = PlaylistProviderIdentity.safe(provider: track.provider, trackId: track.providerTrackId)
        return SavedPlaylistEntry(
            entryId: UUID().uuidString,
            trackId: id,
            title: cleanSavedText(track.title),
            artist: cleanSavedText(track.artist),
            album: cleanSavedText(track.album),
            durationMs: max(0, track.durationMs),
            provider: identity?.provider,
            providerTrackId: identity?.trackId
        )
    }

    private static func adding(_ entry: SavedPlaylistEntry, to playlist: SavedPlaylist) -> SavedPlaylist {
        var copy = playlist
        if let existingIndex = copy.entries.firstIndex(where: { existing in
            existing.trackId == entry.trackId ||
                (entry.identity != nil && existing.identity == entry.identity)
        }) {
            let prev = copy.entries[existingIndex]
            let merged = SavedPlaylistEntry(
                entryId: prev.entryId,
                trackId: prev.trackId,
                title: entry.title.isEmpty ? prev.title : entry.title,
                artist: entry.artist.isEmpty ? prev.artist : entry.artist,
                album: entry.album.isEmpty ? prev.album : entry.album,
                durationMs: entry.durationMs > 0 ? entry.durationMs : prev.durationMs,
                provider: prev.provider ?? entry.provider,
                providerTrackId: prev.providerTrackId ?? entry.providerTrackId
            )
            copy.entries[existingIndex] = merged
            return copy
        }
        copy.entries.append(entry)
        return copy
    }

    private static func removing(from playlist: SavedPlaylist, where shouldRemove: (SavedPlaylistEntry) -> Bool) -> SavedPlaylist {
        let remaining = playlist.entries.filter { !shouldRemove($0) }
        if remaining.count == playlist.entries.count { return playlist }
        var copy = playlist
        copy.entries = remaining
        let survivingIds = Set(remaining.map(\.entryId))
        if !copy.collageEntryIds.allSatisfy({ survivingIds.contains($0) }) {
            copy.collageEntryIds = []
        }
        return copy
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }

    private static func loadFromDisk(url: URL) -> PersistedState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedState.self, from: data)
    }

    private func saveLocked() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
