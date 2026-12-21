import Foundation

/// Preserves manual cover, artist/album/title metadata, lyric picks, and manual artist portraits
/// across catalog rescans and automatic cache clears.
public final class MetadataOverridesStore: MetadataOverridesStoreProtocol, @unchecked Sendable {
    private struct PersistedState: Codable, Sendable {
        var version: Int = 1
        var trackOverrides: [String: TrackMetadataOverride] = [:]
        var manualArtistPortraits: [String: String] = [:]

        enum CodingKeys: String, CodingKey {
            case version, trackOverrides, manualArtistPortraits
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            self.trackOverrides = try c.decodeIfPresent([String: TrackMetadataOverride].self, forKey: .trackOverrides) ?? [:]
            self.manualArtistPortraits = try c.decodeIfPresent([String: String].self, forKey: .manualArtistPortraits) ?? [:]
        }
    }

    private let storageDirectory: URL
    private let fileURL: URL
    private let lock = NSLock()
    private var state: PersistedState

    public init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? Self.defaultDirectory()
        self.storageDirectory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("metadata-overrides-v1.json")
        self.state = Self.loadFromDisk(url: self.fileURL) ?? PersistedState()
    }

    public func override(for trackId: String) -> TrackMetadataOverride? {
        lock.lock()
        defer { lock.unlock() }
        return state.trackOverrides[trackId]
    }

    public func allOverrides() -> [String: TrackMetadataOverride] {
        lock.lock()
        defer { lock.unlock() }
        return state.trackOverrides
    }

    public func setManualMetadata(trackId: String, title: String?, artist: String?, album: String?) {
        lock.lock()
        defer { lock.unlock() }
        var current = state.trackOverrides[trackId] ?? TrackMetadataOverride(trackId: trackId)
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            current.title = trimmed.isEmpty ? nil : trimmed
        }
        if let artist {
            let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            current.artist = trimmed.isEmpty ? nil : trimmed
        }
        if let album {
            let trimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
            current.album = trimmed.isEmpty ? nil : trimmed
        }
        current.isManualMetadata = true
        current.updatedAtMs = Self.nowMs()
        state.trackOverrides[trackId] = current
        saveLocked()
    }

    public func setManualCover(trackId: String, coverUri: String?) {
        lock.lock()
        defer { lock.unlock() }
        var current = state.trackOverrides[trackId] ?? TrackMetadataOverride(trackId: trackId)
        let trimmed = coverUri?.trimmingCharacters(in: .whitespacesAndNewlines)
        current.coverUri = (trimmed?.isEmpty == false) ? trimmed : nil
        current.isManualCover = current.coverUri != nil
        current.updatedAtMs = Self.nowMs()
        if !current.hasManualSelection && current.coverUri == nil && current.title == nil && current.artist == nil && current.album == nil {
            state.trackOverrides.removeValue(forKey: trackId)
        } else {
            state.trackOverrides[trackId] = current
        }
        saveLocked()
    }

    public func setAutoEnrichedMetadata(trackId: String, patch: TrackMetadataPatch) {
        guard !patch.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var current = state.trackOverrides[trackId] ?? TrackMetadataOverride(trackId: trackId)
        // Never overwrite user's manual metadata or manual cover selection.
        if !current.isManualMetadata {
            if let title = patch.title, !title.isEmpty, current.title == nil {
                current.title = title
            }
            if let artist = patch.artist, !artist.isEmpty {
                current.artist = artist
            }
            if let album = patch.album, !album.isEmpty {
                current.album = album
            }
        }
        if !current.isManualCover, let cover = patch.coverUri, !cover.isEmpty {
            current.coverUri = cover
        }
        current.updatedAtMs = Self.nowMs()
        state.trackOverrides[trackId] = current
        saveLocked()
    }

    public func setManualLyrics(trackId: String, content: String, sourceName: String) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var current = state.trackOverrides[trackId] ?? TrackMetadataOverride(trackId: trackId)
        current.manualLyricContent = trimmed
        current.manualLyricSourceName = sourceName
        current.updatedAtMs = Self.nowMs()
        state.trackOverrides[trackId] = current
        saveLocked()
    }

    public func clearManualLyrics(trackId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard var current = state.trackOverrides[trackId] else { return }
        current.manualLyricContent = nil
        current.manualLyricSourceName = nil
        current.updatedAtMs = Self.nowMs()
        if !current.hasManualSelection && current.coverUri == nil && current.title == nil && current.artist == nil && current.album == nil {
            state.trackOverrides.removeValue(forKey: trackId)
        } else {
            state.trackOverrides[trackId] = current
        }
        saveLocked()
    }

    /// Clears all auto-enriched artwork/metadata while strictly keeping manual user choices.
    public func clearAutoEnrichedKeepingManual() {
        lock.lock()
        defer { lock.unlock() }
        var retained: [String: TrackMetadataOverride] = [:]
        for (trackId, existing) in state.trackOverrides {
            guard existing.hasManualSelection else { continue }
            var kept = existing
            if !kept.isManualCover {
                kept.coverUri = nil
            }
            if !kept.isManualMetadata {
                kept.title = nil
                kept.artist = nil
                kept.album = nil
            }
            retained[trackId] = kept
        }
        state.trackOverrides = retained
        saveLocked()
    }

    public func removeOverride(for trackId: String) {
        lock.lock()
        defer { lock.unlock() }
        state.trackOverrides.removeValue(forKey: trackId)
        saveLocked()
    }

    public func apply(to track: CatalogTrack) -> CatalogTrack {
        guard let ov = override(for: track.id) else { return track }
        var updated = track
        if let title = ov.title, !title.isEmpty { updated.title = title }
        if let artist = ov.artist, !artist.isEmpty { updated.artist = artist }
        if let album = ov.album, !album.isEmpty { updated.album = album }
        if let coverUri = ov.coverUri, !coverUri.isEmpty {
            let rebased = SandboxPathRebaser.rebaseManagedFileURI(coverUri, storageDirectory: storageDirectory)
            if let fileURL = SandboxPathRebaser.parseFileURL(rebased), fileURL.isFileURL {
                // Skip stale/purged file:// override covers so they never hide a valid local cover
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    updated.artworkUri = fileURL.absoluteString
                }
            } else {
                updated.artworkUri = rebased
            }
        }
        return updated
    }

    // MARK: - Manual Artist Portraits

    public func manualArtistPortrait(for artistName: String) -> String? {
        let key = Self.normalizeArtistKey(artistName)
        guard !key.isEmpty else { return nil }
        lock.lock()
        let raw = state.manualArtistPortraits[key]
        lock.unlock()
        guard let raw else { return nil }
        return SandboxPathRebaser.rebaseManagedFileURI(raw, storageDirectory: storageDirectory)
    }

    public func setManualArtistPortrait(artistName: String, portraitUri: String?) {
        let key = Self.normalizeArtistKey(artistName)
        guard !key.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let uri = portraitUri?.trimmingCharacters(in: .whitespacesAndNewlines), !uri.isEmpty {
            state.manualArtistPortraits[key] = uri
        } else {
            state.manualArtistPortraits.removeValue(forKey: key)
        }
        saveLocked()
    }

    public func allManualArtistPortraits() -> [String: String] {
        lock.lock()
        let snapshot = state.manualArtistPortraits
        lock.unlock()
        let dir = storageDirectory
        return snapshot.mapValues { SandboxPathRebaser.rebaseManagedFileURI($0, storageDirectory: dir) }
    }

    // MARK: - Persistence Helpers

    private static func normalizeArtistKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func defaultDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("PrismFlow", isDirectory: true)
    }

    private final class CoalescedWriteBox: @unchecked Sendable {
        let lock = NSLock()
        var pending: [String: PersistedState] = [:]
    }

    private static let writeQueue = DispatchQueue(label: "io.prismflow.overrides.write", qos: .utility)
    private static let coalescedWrites = CoalescedWriteBox()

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
