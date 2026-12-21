import Foundation

/// Persistent store for favorites (including full online track snapshots!), user playlists
/// (with 4-track 2x2 mosaic cover policy, custom covers, and online artwork hints), and recently played tracks.
public final class CollectionsStore: CollectionsStoreProtocol, @unchecked Sendable {
    public static let maxRecentTracks: Int = 100

    private struct PersistedState: Codable, Sendable {
        var version: Int = 3
        var favoriteIds: Set<String> = []
        var favoriteOrder: [String] = []
        var favoriteSnapshots: [String: CatalogTrack] = [:]
        var playlists: [SavedPlaylist] = []
        var entryArtworkHints: [String: String] = [:]
        var recents: [CatalogTrack] = []

        enum CodingKeys: String, CodingKey {
            case version, favoriteIds, favoriteOrder, favoriteSnapshots, playlists, entryArtworkHints, recents
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
            self.favoriteIds = try c.decodeIfPresent(Set<String>.self, forKey: .favoriteIds) ?? []
            self.favoriteOrder = try c.decodeIfPresent([String].self, forKey: .favoriteOrder) ?? []
            self.favoriteSnapshots = try c.decodeIfPresent([String: CatalogTrack].self, forKey: .favoriteSnapshots) ?? [:]
            self.playlists = try c.decodeIfPresent([SavedPlaylist].self, forKey: .playlists) ?? []
            self.entryArtworkHints = try c.decodeIfPresent([String: String].self, forKey: .entryArtworkHints) ?? [:]
            self.recents = try c.decodeIfPresent([CatalogTrack].self, forKey: .recents) ?? []
        }
    }

    private struct SavedOnlineTracksFile: Codable, Sendable {
        var version: Int = 1
        var tracks: [CatalogTrack] = []

        enum CodingKeys: String, CodingKey {
            case version, tracks
        }

        init(tracks: [CatalogTrack] = []) {
            self.version = 1
            self.tracks = tracks
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            self.tracks = try c.decodeIfPresent([CatalogTrack].self, forKey: .tracks) ?? []
        }
    }

    private final class CoalescedWriteBox: @unchecked Sendable {
        let lock = NSLock()
        var pending: [String: PersistedState] = [:]
        var pendingSavedOnline: [String: SavedOnlineTracksFile] = [:]
    }

    private static let writeQueue = DispatchQueue(label: "io.prismflow.collections.write", qos: .utility)
    private static let coalescedWrites = CoalescedWriteBox()

    private let storageDirectory: URL
    private let fileURL: URL
    private let savedOnlineFileURL: URL
    private let lock = NSLock()
    private var state: PersistedState
    private var _savedOnlineTracks: [CatalogTrack]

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

    public var savedOnlineTracks: [CatalogTrack] {
        lock.lock()
        defer { lock.unlock() }
        return _savedOnlineTracks
    }

    public init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? Self.defaultDirectory()
        self.storageDirectory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("collections-v2.json")
        self.savedOnlineFileURL = dir.appendingPathComponent("saved-online-tracks-v1.json")
        var loaded = Self.loadFromDisk(url: self.fileURL) ?? PersistedState()
        for i in loaded.playlists.indices {
            if let cover = loaded.playlists[i].customCoverUri {
                loaded.playlists[i].customCoverUri = SandboxPathRebaser.rebaseManagedFileURI(cover, storageDirectory: dir)
            }
        }
        for i in loaded.recents.indices {
            if let art = loaded.recents[i].artworkUri {
                loaded.recents[i].artworkUri = SandboxPathRebaser.rebaseManagedFileURI(art, storageDirectory: dir)
            }
            if let play = loaded.recents[i].playbackUri {
                loaded.recents[i].playbackUri = SandboxPathRebaser.rebaseManagedFileURI(play, storageDirectory: dir)
            }
        }
        self.state = loaded

        var loadedOnline = Self.loadSavedOnlineFromDisk(url: self.savedOnlineFileURL)?.tracks ?? []
        for i in loadedOnline.indices {
            loadedOnline[i].isLocal = false
            if let art = loadedOnline[i].artworkUri {
                loadedOnline[i].artworkUri = SandboxPathRebaser.rebaseManagedFileURI(art, storageDirectory: dir)
            }
        }
        self._savedOnlineTracks = loadedOnline.filter { !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    // MARK: - Favorites (Local + Persistent Online Snapshots)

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
            state.favoriteOrder.removeAll { $0 == clean }
            state.favoriteSnapshots.removeValue(forKey: clean)
            nowFav = false
        } else {
            state.favoriteIds.insert(clean)
            state.favoriteOrder.removeAll { $0 == clean }
            state.favoriteOrder.insert(clean, at: 0)
            nowFav = true
        }
        saveLocked()
        return nowFav
    }

    @discardableResult
    public func toggleFavorite(track: CatalogTrack) -> Bool {
        let clean = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        let nowFav: Bool
        if state.favoriteIds.contains(clean) {
            state.favoriteIds.remove(clean)
            state.favoriteOrder.removeAll { $0 == clean }
            state.favoriteSnapshots.removeValue(forKey: clean)
            nowFav = false
        } else {
            state.favoriteIds.insert(clean)
            state.favoriteOrder.removeAll { $0 == clean }
            state.favoriteOrder.insert(clean, at: 0)
            // Only persist standalone snapshots for online tracks; local tracks resolve from the live catalog
            // so deleted local files never reappear as unplayable ghost favorites.
            if !track.isLocal {
                state.favoriteSnapshots[clean] = Self.sanitizedSnapshot(from: track)
            } else {
                state.favoriteSnapshots.removeValue(forKey: clean)
            }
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
            if !state.favoriteOrder.contains(clean) {
                state.favoriteOrder.insert(clean, at: 0)
            }
        } else {
            state.favoriteIds.remove(clean)
            state.favoriteOrder.removeAll { $0 == clean }
            state.favoriteSnapshots.removeValue(forKey: clean)
        }
        saveLocked()
    }

    public func favoriteTrackSnapshot(for trackId: String) -> CatalogTrack? {
        lock.lock()
        defer { lock.unlock() }
        return state.favoriteSnapshots[trackId]
    }

    /// Resolves all favorited tracks (local library tracks + persisted online favorite snapshots),
    /// ordered most-recently-favorited first. Online tracks remain playable via `online://provider/id`.
    public func resolvedFavoriteTracks(
        library: [CatalogTrack],
        online: [CatalogTrack] = []
    ) -> [CatalogTrack] {
        lock.lock()
        let ids = state.favoriteIds
        let order = state.favoriteOrder
        let snapshots = state.favoriteSnapshots
        lock.unlock()

        guard !ids.isEmpty else { return [] }

        let localById = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let onlineById = Dictionary(online.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var onlineByProvider: [PlaylistProviderIdentity: CatalogTrack] = [:]
        for track in online {
            if let identity = PlaylistProviderIdentity.safe(provider: track.provider, trackId: track.providerTrackId) {
                onlineByProvider[identity] = track
            }
        }

        // Preserve explicit favorite order first, then any legacy favoriteIds without an order entry
        var orderedIds: [String] = []
        var seenIds = Set<String>()
        for id in order where ids.contains(id) && seenIds.insert(id).inserted {
            orderedIds.append(id)
        }
        for track in library + online where ids.contains(track.id) && seenIds.insert(track.id).inserted {
            orderedIds.append(track.id)
        }
        for id in ids where seenIds.insert(id).inserted {
            orderedIds.append(id)
        }

        return orderedIds.compactMap { id -> CatalogTrack? in
            if let local = localById[id] {
                return local
            }
            if let freshOnline = onlineById[id] {
                return freshOnline
            }
            if var snap = snapshots[id], !snap.isLocal {
                if let identity = PlaylistProviderIdentity.safe(provider: snap.provider, trackId: snap.providerTrackId),
                   let fresh = onlineByProvider[identity] {
                    return fresh
                }
                if let art = snap.artworkUri {
                    snap.artworkUri = SandboxPathRebaser.rebaseManagedFileURI(art, storageDirectory: storageDirectory)
                }
                return snap
            }
            return nil
        }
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
        let safeArtwork = Self.safeArtworkHint(track.artworkUri)
        lock.lock()
        defer { lock.unlock() }
        guard let index = state.playlists.firstIndex(where: { $0.id == playlistId }) else { return false }
        state.playlists[index] = Self.adding(entry, to: state.playlists[index])
        if let safeArtwork {
            state.entryArtworkHints[track.id] = safeArtwork
        }
        saveLocked()
        return true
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
        lock.lock()
        let artworkHints = state.entryArtworkHints
        let favoriteSnaps = state.favoriteSnapshots
        lock.unlock()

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
            if let fresh {
                return ResolvedPlaylistEntry(entry: entry, track: fresh, isInCurrentCatalog: true)
            }
            // Reconstruct playable online descriptor + artwork hint so online playlist entries survive restarts
            var fallback = entry.metadataOnly()
            if let remoteId = entry.identity {
                fallback.playbackUri = "online://\(remoteId.provider)/\(remoteId.trackId)"
            }
            if let art = artworkHints[entry.trackId] ?? favoriteSnaps[entry.trackId]?.artworkUri {
                fallback.artworkUri = SandboxPathRebaser.rebaseManagedFileURI(art, storageDirectory: storageDirectory)
            }
            return ResolvedPlaylistEntry(
                entry: entry,
                track: fallback,
                isInCurrentCatalog: fallback.isPlayable
            )
        }
    }

    /// Returns up to 4 positional artwork URIs for the 2x2 playlist mosaic cover.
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
        let safe = Self.sanitizedSnapshot(from: track)
        state.recents.removeAll { $0.id == safe.id }
        state.recents.insert(safe, at: 0)
        if state.recents.count > Self.maxRecentTracks {
            state.recents = Array(state.recents.prefix(Self.maxRecentTracks))
        }
        saveLocked()
        lock.unlock()
    }

    // MARK: - Persistent Saved Online Tracks (User Library · Survives Local Rescans)

    public func isSavedOnlineTrack(_ id: String) -> Bool {
        let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return _savedOnlineTracks.contains { $0.id == clean }
    }

    public func isSavedOnlineTrack(track: CatalogTrack) -> Bool {
        let clean = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        let identity = PlaylistProviderIdentity.safe(provider: track.provider, trackId: track.providerTrackId)
        lock.lock()
        defer { lock.unlock() }
        return _savedOnlineTracks.contains { existing in
            existing.id == clean ||
                (identity != nil &&
                    PlaylistProviderIdentity.safe(provider: existing.provider, trackId: existing.providerTrackId) == identity)
        }
    }

    @discardableResult
    public func addOnlineTrackToLibrary(_ track: CatalogTrack) -> Bool {
        let cleanId = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, cleanId.count <= 220, !track.isLocal else { return false }
        let rawUriLower = (track.playbackUri ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Never persist ephemeral Mode 2 Apple Music companion sessions or live HITS Radio schedule items into Library
        if rawUriLower.hasPrefix("applemusic://companion/") || cleanId.lowercased().hasPrefix("hits:") {
            return false
        }

        var snapshot = Self.sanitizedSnapshot(from: track)
        snapshot.isLocal = false
        snapshot.title = Self.cleanSavedText(snapshot.title)
        snapshot.artist = Self.cleanSavedText(snapshot.artist)
        snapshot.album = Self.cleanSavedText(snapshot.album)
        snapshot.artworkUri = Self.safeArtworkHint(snapshot.artworkUri)
        if snapshot.title.isEmpty {
            snapshot.title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !snapshot.title.isEmpty else { return false }

        // Ensure every saved online track stays durably playable via virtual online:// URI
        // (never leaving playbackUri nil or freezing an expiring signed CDN token on disk; keeps applemusic://track/<id> intact).
        let trimmedPlayURI = snapshot.playbackUri?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lowerPlayURI = trimmedPlayURI.lowercased()
        let hasProvider = !(snapshot.provider?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let isExpiringHTTPStream = lowerPlayURI.hasPrefix("http") && (
            hasProvider ||
                lowerPlayURI.contains("?") ||
                lowerPlayURI.contains("music.126.net") ||
                lowerPlayURI.contains("qq.com") ||
                lowerPlayURI.contains("kuwo.cn") ||
                lowerPlayURI.contains("kugou.com") ||
                lowerPlayURI.contains("migu.cn") ||
                lowerPlayURI.contains(".m3u8")
        )
        if trimmedPlayURI.isEmpty || lowerPlayURI.hasPrefix("file://") || isExpiringHTTPStream {
            snapshot.playbackUri = PlaybackTrack.virtualOnlineURI(for: snapshot)
        }

        let incomingIdentity = PlaylistProviderIdentity.safe(provider: snapshot.provider, trackId: snapshot.providerTrackId)

        lock.lock()
        defer { lock.unlock() }
        if let existingIdx = _savedOnlineTracks.firstIndex(where: { existing in
            existing.id == cleanId ||
                (incomingIdentity != nil &&
                    PlaylistProviderIdentity.safe(provider: existing.provider, trackId: existing.providerTrackId) == incomingIdentity)
        }) {
            var merged = _savedOnlineTracks[existingIdx]
            if (merged.artworkUri?.isEmpty ?? true), let art = snapshot.artworkUri {
                merged.artworkUri = art
            }
            if merged.durationMs <= 0 && snapshot.durationMs > 0 {
                merged.durationMs = snapshot.durationMs
            }
            if merged != _savedOnlineTracks[existingIdx] {
                _savedOnlineTracks[existingIdx] = merged
                saveSavedOnlineLocked()
            }
            return false
        }

        _savedOnlineTracks.insert(snapshot, at: 0)
        saveSavedOnlineLocked()
        return true
    }

    @discardableResult
    public func removeOnlineTrackFromLibrary(id: String) -> Bool {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        let before = _savedOnlineTracks.count
        _savedOnlineTracks.removeAll { $0.id == cleanId }
        guard _savedOnlineTracks.count != before else { return false }
        saveSavedOnlineLocked()
        return true
    }

    @discardableResult
    public func removeOnlineTrackFromLibrary(track: CatalogTrack) -> Bool {
        let cleanId = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = PlaylistProviderIdentity.safe(provider: track.provider, trackId: track.providerTrackId)
        guard !cleanId.isEmpty || identity != nil else { return false }
        lock.lock()
        defer { lock.unlock() }
        let before = _savedOnlineTracks.count
        _savedOnlineTracks.removeAll { existing in
            (!cleanId.isEmpty && existing.id == cleanId) ||
                (identity != nil &&
                    PlaylistProviderIdentity.safe(provider: existing.provider, trackId: existing.providerTrackId) == identity)
        }
        guard _savedOnlineTracks.count != before else { return false }
        saveSavedOnlineLocked()
        return true
    }

    public func updateSavedOnlineTrackArtwork(id: String, artworkUri: String) {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, let safeArt = Self.safeArtworkHint(artworkUri) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let idx = _savedOnlineTracks.firstIndex(where: { $0.id == cleanId }),
              _savedOnlineTracks[idx].artworkUri != safeArt else {
            return
        }
        _savedOnlineTracks[idx].artworkUri = safeArt
        saveSavedOnlineLocked()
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

    private static func sanitizedSnapshot(from track: CatalogTrack) -> CatalogTrack {
        var copy = track
        // Never persist ephemeral signed CDN playback URLs for provider-backed online tracks;
        // store stable `online://provider/id` so OnlinePlaybackResolver fetches a fresh stream on play.
        if !copy.isLocal,
           let identity = PlaylistProviderIdentity.safe(provider: copy.provider, trackId: copy.providerTrackId) {
            copy.playbackUri = "online://\(identity.provider)/\(identity.trackId)"
        }
        return copy
    }

    private static func safeArtworkHint(_ uri: String?) -> String? {
        guard let trimmed = uri?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= 1024 else {
            return nil
        }
        let lower = trimmed.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("file://") else {
            return nil
        }
        return trimmed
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

    private static func removing(from playlist: SavedPlaylist, where shouldRemove: (SavedPlaylistEntry) -> Bool) -> SavedPlaylist? {
        let remaining = playlist.entries.filter { !shouldRemove($0) }
        if remaining.count == playlist.entries.count { return nil }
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

    private static func loadSavedOnlineFromDisk(url: URL) -> SavedOnlineTracksFile? {
        let data: Data? = Self.writeQueue.sync {
            Self.flushPendingSavedOnlineWrite(for: url)
            return try? Data(contentsOf: url)
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode(SavedOnlineTracksFile.self, from: data)
    }

    private static func flushPendingSavedOnlineWrite(for targetURL: URL) {
        let key = SandboxPathRebaser.canonicalFilePath(for: targetURL)
        coalescedWrites.lock.lock()
        let snapshot = coalescedWrites.pendingSavedOnline.removeValue(forKey: key)
        coalescedWrites.lock.unlock()
        guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: targetURL, options: .atomic)
    }

    private func saveSavedOnlineLocked() {
        let snapshot = SavedOnlineTracksFile(tracks: _savedOnlineTracks)
        let targetURL = savedOnlineFileURL
        let key = SandboxPathRebaser.canonicalFilePath(for: targetURL)
        Self.coalescedWrites.lock.lock()
        let needsSchedule = (Self.coalescedWrites.pendingSavedOnline[key] == nil)
        Self.coalescedWrites.pendingSavedOnline[key] = snapshot
        Self.coalescedWrites.lock.unlock()
        if needsSchedule {
            Self.writeQueue.async {
                Self.flushPendingSavedOnlineWrite(for: targetURL)
            }
        }
    }

    private static func loadFromDisk(url: URL) -> PersistedState? {
        let data: Data? = Self.writeQueue.sync {
            Self.flushPendingWrite(for: url)
            return try? Data(contentsOf: url)
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode(PersistedState.self, from: data)
    }

    private static func flushPendingWrite(for targetURL: URL) {
        let key = SandboxPathRebaser.canonicalFilePath(for: targetURL)
        coalescedWrites.lock.lock()
        let snapshot = coalescedWrites.pending.removeValue(forKey: key)
        coalescedWrites.lock.unlock()
        guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: targetURL, options: .atomic)
    }

    private func saveLocked() {
        let snapshot = state
        let targetURL = fileURL
        let key = SandboxPathRebaser.canonicalFilePath(for: targetURL)
        Self.coalescedWrites.lock.lock()
        let needsSchedule = (Self.coalescedWrites.pending[key] == nil)
        Self.coalescedWrites.pending[key] = snapshot
        Self.coalescedWrites.lock.unlock()
        if needsSchedule {
            Self.writeQueue.async {
                Self.flushPendingWrite(for: targetURL)
            }
        }
    }
}
