import AVFoundation
import CryptoKit
import Foundation

/// Local file & folder catalog repository for iOS Files (UIDocumentPickerViewController).
/// Uses security-scoped bookmarks, bounded concurrent scanning, size+mtime incremental fingerprints,
/// embedded tag + artwork extraction, sidecar cover & lyrics discovery, and MetadataOverridesStore overlay.
public final class LocalCatalogRepository: LocalCatalogRepositoryProtocol, @unchecked Sendable {
    public static let allowedAudioExtensions: Set<String> = [
        "mp3", "flac", "m4a", "mp4", "aac", "ogg", "opus", "wav",
        "mka", "wma", "aiff", "aif", "caf", "alac", "ape", "dsf", "dff"
    ]
    public static let maxTracks: Int = 20_000
    public static let maxScanConcurrency: Int = 4

    private struct TrackFileStamp: Codable, Equatable {
        let sizeBytes: Int64
        let modifiedAtMs: Int64
    }

    private struct StoredSource: Codable {
        let id: String
        var displayName: String
        var uri: String
        var bookmarkData: Data?
        var isDirectory: Bool
        var trackIds: Set<String>

        init(
            id: String,
            displayName: String,
            uri: String,
            bookmarkData: Data?,
            isDirectory: Bool,
            trackIds: Set<String>
        ) {
            self.id = id
            self.displayName = displayName
            self.uri = uri
            self.bookmarkData = bookmarkData
            self.isDirectory = isDirectory
            self.trackIds = trackIds
        }

        enum CodingKeys: String, CodingKey {
            case id, displayName, uri, bookmarkData, isDirectory, trackIds
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try c.decode(String.self, forKey: .id)
            self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
            self.uri = try c.decodeIfPresent(String.self, forKey: .uri) ?? ""
            self.bookmarkData = try c.decodeIfPresent(Data.self, forKey: .bookmarkData)
            self.isDirectory = try c.decodeIfPresent(Bool.self, forKey: .isDirectory) ?? true
            self.trackIds = try c.decodeIfPresent(Set<String>.self, forKey: .trackIds) ?? []
        }
    }

    private struct PersistedCatalog: Codable {
        var version: Int = 1
        var tracks: [CatalogTrack] = []
        var favoriteIds: Set<String> = []
        var sources: [String: StoredSource] = [:]
        var fileStamps: [String: TrackFileStamp] = [:]

        init() {}

        enum CodingKeys: String, CodingKey {
            case version, tracks, favoriteIds, sources, fileStamps
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
            self.tracks = try c.decodeIfPresent([CatalogTrack].self, forKey: .tracks) ?? []
            self.favoriteIds = try c.decodeIfPresent(Set<String>.self, forKey: .favoriteIds) ?? []
            self.sources = try c.decodeIfPresent([String: StoredSource].self, forKey: .sources) ?? [:]
            self.fileStamps = try c.decodeIfPresent([String: TrackFileStamp].self, forKey: .fileStamps) ?? [:]
        }
    }

    private let storageDirectory: URL
    private let storageDirPrefix: String
    private let cacheDirPrefix: String
    private let stateFileURL: URL
    private let legacyCoverCacheDir: URL
    private let persistentCoversDir: URL
    private let importedAudioDir: URL
    private let overridesStore: MetadataOverridesStoreProtocol
    private let diagnostics: DiagnosticsStoreProtocol?
    private let actorQueue = DispatchQueue(label: "io.prismflow.localcatalog", qos: .userInitiated)
    private let sourcesLock = NSLock()
    private var sourcesMirror: [StoredSource]
    private var state: PersistedCatalog

    public init(
        storageDirectory: URL? = nil,
        cacheDirectory: URL? = nil,
        overridesStore: MetadataOverridesStoreProtocol = MetadataOverridesStore(),
        diagnostics: DiagnosticsStoreProtocol? = nil
    ) {
        let appSupport = storageDirectory ?? Self.defaultStorageDirectory()
        let caches = cacheDirectory ?? Self.defaultCacheDirectory()
        self.storageDirectory = appSupport
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let normStorage = Self.cheapNormalizedPath(Self.canonicalPath(for: appSupport))
        self.storageDirPrefix = normStorage.hasSuffix("/") ? normStorage : normStorage + "/"
        let normCache = Self.cheapNormalizedPath(Self.canonicalPath(for: caches))
        self.cacheDirPrefix = normCache.hasSuffix("/") ? normCache : normCache + "/"
        self.legacyCoverCacheDir = caches.appendingPathComponent("catalog-cover-v1", isDirectory: true)
        self.persistentCoversDir = appSupport.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.persistentCoversDir, withIntermediateDirectories: true)
        self.importedAudioDir = appSupport.appendingPathComponent("ImportedAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.importedAudioDir, withIntermediateDirectories: true)

        self.stateFileURL = appSupport.appendingPathComponent("catalog-v1.json")
        self.overridesStore = overridesStore
        self.diagnostics = diagnostics
        let loaded = Self.loadPersisted(url: self.stateFileURL) ?? PersistedCatalog()
        self.state = loaded
        self.sourcesMirror = Array(loaded.sources.values)
    }

    // MARK: - LocalCatalogRepositoryProtocol

    public func loadSnapshot() async -> CatalogSnapshot {
        await withCheckedContinuation { continuation in
            actorQueue.async {
                continuation.resume(returning: self.buildSnapshotLocked())
            }
        }
    }

    public func listSources() async -> [CatalogSource] {
        await withCheckedContinuation { continuation in
            actorQueue.async {
                let sources = self.state.sources.values.map { src in
                    CatalogSource(
                        id: src.id,
                        displayName: src.displayName,
                        uri: src.uri,
                        bookmarkData: src.bookmarkData,
                        hasPermission: self.canResolveSource(src),
                        isDirectory: src.isDirectory
                    )
                }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
                continuation.resume(returning: sources)
            }
        }
    }

    public func importURLs(_ urls: [URL]) async -> CatalogImportResult {
        guard !urls.isEmpty else {
            let snap = await loadSnapshot()
            return CatalogImportResult(snapshot: snap, imported: 0, failed: 0)
        }

        var discoveredAudio: [(url: URL, trackId: String, sourceId: String, fallbackTitle: String)] = []
        var newSources: [StoredSource] = []
        var activeScopedRoots: [URL] = []
        var failedCount = 0
        var stats = CatalogMetadataStats()

        defer {
            for root in activeScopedRoots {
                root.stopAccessingSecurityScopedResource()
            }
        }

        for url in urls {
            if url.startAccessingSecurityScopedResource() {
                activeScopedRoots.append(url)
            }

            // Trigger iCloud download if file is an unmaterialized ubiquitous item
            Self.triggerUbiquitousDownloadIfNeeded(for: url)

            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let sourceId = Self.stableId(for: url)
            let bookmark = Self.createBookmark(for: url)

            if isDir {
                let files = Self.enumerateAudioFiles(in: url, limit: Self.maxTracks)
                let trackIds = Set(files.map { Self.stableId(for: $0) })
                newSources.append(StoredSource(
                    id: sourceId,
                    displayName: url.lastPathComponent.isEmpty ? "已授权文件夹" : url.lastPathComponent,
                    uri: url.absoluteString,
                    bookmarkData: bookmark,
                    isDirectory: true,
                    trackIds: trackIds
                ))
                for file in files {
                    Self.triggerUbiquitousDownloadIfNeeded(for: file)
                    let stem = file.deletingPathExtension().lastPathComponent
                    discoveredAudio.append((file, Self.stableId(for: file), sourceId, stem))
                }
            } else if Self.isSupportedAudioFile(url) {
                let trackId = Self.stableId(for: url)
                let originalStem = url.deletingPathExtension().lastPathComponent
                // Copy external single-file picks into app sandbox so iOS never revokes access after picker dismissal.
                let playableURL = mirrorImportToSandboxIfNeeded(sourceURL: url, trackId: trackId)
                let storedBookmark = playableURL == url ? bookmark : nil
                newSources.append(StoredSource(
                    id: sourceId,
                    displayName: url.lastPathComponent,
                    uri: playableURL.absoluteString,
                    bookmarkData: storedBookmark,
                    isDirectory: false,
                    trackIds: [trackId]
                ))
                discoveredAudio.append((playableURL, trackId, sourceId, originalStem))
            } else {
                failedCount += 1
                stats.lookupIssues += 1
            }
        }

        let scanOutcome = await scanDiscoveredFiles(discoveredAudio, updatedSources: newSources, pruneRescannedSources: false)
        let totalFailed = failedCount + scanOutcome.failed
        let combinedStats = stats + scanOutcome.stats
        diagnostics?.recordCatalogMetadata(combinedStats)
        diagnostics?.record(totalFailed > 0 && scanOutcome.imported == 0 ? .catalogImportError : .catalogImported)

        let warning: String? = totalFailed > 0 ? "部分文件无法读取，已跳过。" : nil
        return CatalogImportResult(
            snapshot: scanOutcome.snapshot,
            imported: scanOutcome.imported,
            failed: totalFailed,
            warning: warning,
            metadata: combinedStats
        )
    }

    public func rescanAll() async -> CatalogImportResult {
        let currentSources: [StoredSource] = await withCheckedContinuation { continuation in
            actorQueue.async {
                continuation.resume(returning: Array(self.state.sources.values))
            }
        }

        var discovered: [(url: URL, trackId: String, sourceId: String, fallbackTitle: String)] = []
        var updatedSources: [StoredSource] = []
        var activeScopedRoots: [URL] = []
        var failedCount = 0
        var stats = CatalogMetadataStats()

        defer {
            for root in activeScopedRoots {
                root.stopAccessingSecurityScopedResource()
            }
        }

        for var source in currentSources {
            let resolvedURL: URL
            if let bookmarkResult = Self.resolveBookmarkWithStaleness(source.bookmarkData) {
                resolvedURL = bookmarkResult.url
                if resolvedURL.startAccessingSecurityScopedResource() {
                    activeScopedRoots.append(resolvedURL)
                }
                if bookmarkResult.isStale, let refreshed = Self.createBookmark(for: resolvedURL) {
                    source.bookmarkData = refreshed
                    source.uri = resolvedURL.absoluteString
                }
            } else if let parsed = SandboxPathRebaser.parseFileURL(source.uri) {
                let rebased = SandboxPathRebaser.rebaseManagedFileURL(parsed, storageDirectory: storageDirectory)
                resolvedURL = rebased
                if rebased.absoluteString != source.uri {
                    source.uri = rebased.absoluteString
                }
                if resolvedURL.startAccessingSecurityScopedResource() {
                    activeScopedRoots.append(resolvedURL)
                }
            } else {
                failedCount += 1
                stats.permissionFailures += 1
                continue
            }

            Self.triggerUbiquitousDownloadIfNeeded(for: resolvedURL)
            guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
                failedCount += 1
                stats.permissionFailures += 1
                continue
            }

            if source.isDirectory {
                let files = Self.enumerateAudioFiles(in: resolvedURL, limit: Self.maxTracks)
                source.trackIds = Set(files.map { Self.stableId(for: $0) })
                updatedSources.append(source)
                for file in files {
                    Self.triggerUbiquitousDownloadIfNeeded(for: file)
                    let stem = file.deletingPathExtension().lastPathComponent
                    discovered.append((file, Self.stableId(for: file), source.id, stem))
                }
            } else {
                let existingTrackId = source.trackIds.first ?? Self.stableId(for: resolvedURL)
                source.trackIds = [existingTrackId]
                updatedSources.append(source)
                let fallbackStem = URL(fileURLWithPath: source.displayName).deletingPathExtension().lastPathComponent
                let stem = fallbackStem.isEmpty ? resolvedURL.deletingPathExtension().lastPathComponent : fallbackStem
                discovered.append((resolvedURL, existingTrackId, source.id, stem))
            }
        }

        let scanOutcome = await scanDiscoveredFiles(discovered, updatedSources: updatedSources, pruneRescannedSources: true)
        let totalFailed = failedCount + scanOutcome.failed
        let combinedStats = stats + scanOutcome.stats
        diagnostics?.recordCatalogMetadata(combinedStats)

        let warning: String? = totalFailed > 0 ? "部分来源无法读取；已有记录保留，请检查文件或文件夹授权。" : nil
        return CatalogImportResult(
            snapshot: scanOutcome.snapshot,
            imported: scanOutcome.imported,
            failed: totalFailed,
            warning: warning,
            metadata: combinedStats
        )
    }

    public func removeSource(id: String) async -> CatalogSnapshot {
        await withCheckedContinuation { continuation in
            actorQueue.async {
                guard let removed = self.state.sources.removeValue(forKey: id) else {
                    continuation.resume(returning: self.buildSnapshotLocked())
                    return
                }
                let retainedTrackIds = self.state.sources.values.reduce(into: Set<String>()) { $0.formUnion($1.trackIds) }
                let exclusive = removed.trackIds.subtracting(retainedTrackIds)
                let removedTracks = self.state.tracks.filter { exclusive.contains($0.id) }
                self.state.tracks.removeAll { exclusive.contains($0.id) }
                self.state.favoriteIds.subtract(exclusive)
                for track in removedTracks {
                    self.removeMirroredAudioIfOwned(track: track)
                }
                for trackId in exclusive {
                    self.state.fileStamps.removeValue(forKey: trackId)
                    self.removeStoredCovers(for: trackId)
                }
                self.saveLocked()
                continuation.resume(returning: self.buildSnapshotLocked())
            }
        }
    }

    public func removeTrack(id: String) async -> CatalogSnapshot {
        await withCheckedContinuation { continuation in
            actorQueue.async {
                if let removed = self.state.tracks.first(where: { $0.id == id }) {
                    self.removeMirroredAudioIfOwned(track: removed)
                }
                self.state.tracks.removeAll { $0.id == id }
                self.state.favoriteIds.remove(id)
                self.state.fileStamps.removeValue(forKey: id)
                for key in self.state.sources.keys {
                    self.state.sources[key]?.trackIds.remove(id)
                }
                self.removeStoredCovers(for: id)
                self.saveLocked()
                continuation.resume(returning: self.buildSnapshotLocked())
            }
        }
    }

    public func toggleFavorite(trackId: String) async -> CatalogSnapshot {
        await withCheckedContinuation { continuation in
            actorQueue.async {
                if self.state.favoriteIds.contains(trackId) {
                    self.state.favoriteIds.remove(trackId)
                } else {
                    self.state.favoriteIds.insert(trackId)
                }
                self.saveLocked()
                continuation.resume(returning: self.buildSnapshotLocked())
            }
        }
    }

    public func readLocalLyrics(for track: CatalogTrack) async -> LocalLyricText {
        // 1. User's manual lyric choice always wins.
        if let manual = overridesStore.override(for: track.id)?.manualLyricContent {
            let parsed = LyricParser.parseLocalLyricText(manual)
            if !parsed.isEmpty { return parsed }
        }

        guard let uriStr = track.playbackUri,
              let parsed = SandboxPathRebaser.parseFileURL(uriStr),
              parsed.isFileURL else {
            return LocalLyricText()
        }
        let url = SandboxPathRebaser.rebaseManagedFileURL(parsed, storageDirectory: storageDirectory)

        return await withScopedAccess(for: url) { resolvedURL in
            // 2. Sidecar lyrics (YRC > QRC > LRC > TXT)
            let sidecar = LocalSidecarLyricsReader.loadSidecarLyrics(for: resolvedURL)
            if sidecar.lines.hasWordTiming { return sidecar }

            // 3. Embedded audio tags (SYLT > USLT/Vorbis/MP4)
            let tags = EmbeddedAudioTagParser.parse(url: resolvedURL)
            var embedded = LocalLyricText()
            if !tags.syncedLyrics.isEmpty {
                embedded = LocalLyricText(lines: tags.syncedLyrics)
            } else if let unsynced = tags.unsyncedLyrics {
                embedded = LyricParser.parseLocalLyricText(unsynced)
            }

            return embedded.quality > sidecar.quality ? embedded : sidecar
        }
    }

    public func extractEmbeddedArtwork(for track: CatalogTrack) async -> Data? {
        if let existingCoverURL = findStoredCoverURL(for: track.id),
           let cachedCover = try? Data(contentsOf: existingCoverURL), !cachedCover.isEmpty {
            return cachedCover
        }
        guard let uriStr = track.playbackUri,
              let parsed = SandboxPathRebaser.parseFileURL(uriStr),
              parsed.isFileURL else {
            return nil
        }
        let url = SandboxPathRebaser.rebaseManagedFileURL(parsed, storageDirectory: storageDirectory)
        return await withScopedAccess(for: url) { resolvedURL in
            let tags = EmbeddedAudioTagParser.parse(url: resolvedURL)
            if let data = tags.artworkData, !data.isEmpty {
                _ = Self.writePersistentCover(data, trackId: track.id, directory: self.persistentCoversDir)
                return data
            }
            // Fallback to AVURLAsset commonKeyArtwork (handles M4A/ALAC/MP3 variants)
            let asset = AVURLAsset(url: resolvedURL)
            if let common = try? await asset.load(.commonMetadata) {
                for item in common where item.commonKey == .commonKeyArtwork {
                    if let data = try? await item.load(.dataValue), !data.isEmpty {
                        _ = Self.writePersistentCover(data, trackId: track.id, directory: self.persistentCoversDir)
                        return data
                    }
                }
            }
            if let sidecarArt = LocalSidecarLyricsReader.discoverSidecarArtwork(for: resolvedURL),
               let data = try? Data(contentsOf: sidecarArt), !data.isEmpty {
                _ = Self.writePersistentCover(data, trackId: track.id, directory: self.persistentCoversDir, preferredExtension: sidecarArt.pathExtension)
                return data
            }
            return nil
        }
    }

    public func clearAutoCachedArtworkKeepingManual() async {
        overridesStore.clearAutoEnrichedKeepingManual()
        await withCheckedContinuation { continuation in
            actorQueue.async {
                if let files = try? FileManager.default.contentsOfDirectory(at: self.legacyCoverCacheDir, includingPropertiesForKeys: nil) {
                    for file in files {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                // Only clear legacy volatile cache URIs; keep persistent offline embedded/sidecar covers in Covers/
                for idx in self.state.tracks.indices {
                    let id = self.state.tracks[idx].id
                    if self.overridesStore.override(for: id)?.isManualCover != true {
                        if let uri = self.state.tracks[idx].artworkUri,
                           uri.contains("catalog-cover-v1") {
                            self.state.tracks[idx].artworkUri = self.findStoredCoverURL(for: id)?.absoluteString
                        }
                    }
                }
                self.saveLocked()
                continuation.resume()
            }
        }
    }

    // MARK: - Bounded Concurrent Scanning

    private struct ScanOutcome {
        let snapshot: CatalogSnapshot
        let imported: Int
        let failed: Int
        let stats: CatalogMetadataStats
    }

    private struct SingleFileResult: Sendable {
        let track: CatalogTrack?
        let stamp: TrackFileStamp?
        let stats: CatalogMetadataStats
        let failed: Bool
    }

    private func scanDiscoveredFiles(
        _ files: [(url: URL, trackId: String, sourceId: String, fallbackTitle: String)],
        updatedSources: [StoredSource],
        pruneRescannedSources: Bool
    ) async -> ScanOutcome {
        let (existingById, existingStamps): ([String: CatalogTrack], [String: TrackFileStamp]) = await withCheckedContinuation { continuation in
            actorQueue.async {
                let byId = Dictionary(uniqueKeysWithValues: self.state.tracks.map { ($0.id, $0) })
                continuation.resume(returning: (byId, self.state.fileStamps))
            }
        }

        // Deduplicate by stable trackId
        var seen = Set<String>()
        let uniqueFiles = files.filter { seen.insert($0.trackId).inserted }

        var scannedTracks: [CatalogTrack] = []
        var newStamps: [String: TrackFileStamp] = [:]
        var imported = 0
        var failed = 0
        var stats = CatalogMetadataStats()

        await withTaskGroup(of: SingleFileResult.self) { group in
            var active = 0
            var index = 0

            while index < uniqueFiles.count || active > 0 {
                while active < Self.maxScanConcurrency && index < uniqueFiles.count {
                    let item = uniqueFiles[index]
                    index += 1
                    active += 1
                    let trackId = item.trackId
                    let prevTrack = existingById[trackId]
                    let prevStamp = existingStamps[trackId]

                    group.addTask { [persistentCoversDir = self.persistentCoversDir, storageDirectory = self.storageDirectory] in
                        await Self.scanSingleFile(
                            url: item.url,
                            trackId: trackId,
                            fallbackTitle: item.fallbackTitle,
                            previousTrack: prevTrack,
                            previousStamp: prevStamp,
                            persistentCoversDir: persistentCoversDir,
                            storageDirectory: storageDirectory
                        )
                    }
                }

                if let result = await group.next() {
                    active -= 1
                    stats = stats + result.stats
                    if result.failed {
                        failed += 1
                    } else if let track = result.track {
                        imported += 1
                        scannedTracks.append(track)
                        if let stamp = result.stamp {
                            newStamps[track.id] = stamp
                        }
                    }
                }
            }
        }

        let snapshot: CatalogSnapshot = await withCheckedContinuation { continuation in
            actorQueue.async {
                var droppedTrackIds = Set<String>()
                if pruneRescannedSources {
                    for updated in updatedSources {
                        if let old = self.state.sources[updated.id] {
                            droppedTrackIds.formUnion(old.trackIds.subtracting(updated.trackIds))
                        }
                    }
                }
                for src in updatedSources {
                    self.state.sources[src.id] = src
                }
                if pruneRescannedSources && !droppedTrackIds.isEmpty {
                    let stillOwned = self.state.sources.values.reduce(into: Set<String>()) { $0.formUnion($1.trackIds) }
                    let orphans = droppedTrackIds.subtracting(stillOwned)
                    if !orphans.isEmpty {
                        let removedTracks = self.state.tracks.filter { orphans.contains($0.id) }
                        self.state.tracks.removeAll { orphans.contains($0.id) }
                        self.state.favoriteIds.subtract(orphans)
                        for track in removedTracks {
                            self.removeMirroredAudioIfOwned(track: track)
                        }
                        for orphanId in orphans {
                            self.state.fileStamps.removeValue(forKey: orphanId)
                            self.removeStoredCovers(for: orphanId)
                        }
                    }
                }
                var mergedById = Dictionary(uniqueKeysWithValues: self.state.tracks.map { ($0.id, $0) })
                for track in scannedTracks {
                    mergedById[track.id] = track
                }
                for (k, v) in newStamps {
                    self.state.fileStamps[k] = v
                }
                self.state.tracks = Array(mergedById.values).sorted {
                    $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
                self.saveLocked()
                continuation.resume(returning: self.buildSnapshotLocked())
            }
        }

        return ScanOutcome(snapshot: snapshot, imported: imported, failed: failed, stats: stats)
    }

    private static func scanSingleFile(
        url: URL,
        trackId: String,
        fallbackTitle: String,
        previousTrack: CatalogTrack?,
        previousStamp: TrackFileStamp?,
        persistentCoversDir: URL,
        storageDirectory: URL
    ) async -> SingleFileResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }

        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fileSize = Int64(values?.fileSize ?? 0)
        let modMs = Int64((values?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        let currentStamp: TrackFileStamp? = (fileSize > 0 && modMs > 0)
            ? TrackFileStamp(sizeBytes: fileSize, modifiedAtMs: modMs)
            : nil

        // Incremental fast-path: skip re-reading tags when size + mtime fingerprint matches AND
        // the track already has a valid persistent non-.img cover.
        if let currentStamp, let previousStamp, currentStamp == previousStamp, var reused = previousTrack {
            reused.playbackUri = url.absoluteString
            let hasValidPersistentCover: Bool = {
                guard let art = reused.artworkUri, art.hasPrefix("file://"),
                      !art.hasSuffix(".img"), !art.contains("catalog-cover-v1"),
                      let parsed = SandboxPathRebaser.parseFileURL(art) else {
                    return false
                }
                let rebased = SandboxPathRebaser.rebaseManagedFileURL(parsed, storageDirectory: storageDirectory)
                if rebased.absoluteString != art {
                    reused.artworkUri = rebased.absoluteString
                }
                return FileManager.default.fileExists(atPath: rebased.path)
            }()
            if hasValidPersistentCover {
                return SingleFileResult(track: reused, stamp: currentStamp, stats: CatalogMetadataStats(), failed: false)
            }
        }

        var stats = CatalogMetadataStats()
        let pureTags = EmbeddedAudioTagParser.parse(url: url)

        var title = pureTags.title
        var artist = pureTags.artist
        var album = pureTags.album
        var durationMs = pureTags.durationMs ?? 0
        var artworkData = pureTags.artworkData

        // Fallback to AVURLAsset for duration, missing metadata tags, OR missing embedded artwork!
        if title == nil || artist == nil || album == nil || durationMs <= 0 || artworkData == nil {
            let asset = AVURLAsset(url: url)
            if durationMs <= 0 {
                if let cmDuration = try? await asset.load(.duration), cmDuration.isNumeric {
                    let seconds = CMTimeGetSeconds(cmDuration)
                    if seconds.isFinite && seconds > 0 {
                        durationMs = Int64(seconds * 1000.0)
                    }
                }
            }
            if title == nil || artist == nil || album == nil || artworkData == nil {
                if let common = try? await asset.load(.commonMetadata) {
                    for item in common {
                        guard let key = item.commonKey else { continue }
                        switch key {
                        case .commonKeyTitle where title == nil:
                            title = try? await item.load(.stringValue)
                        case .commonKeyArtist where artist == nil:
                            artist = try? await item.load(.stringValue)
                        case .commonKeyAlbumName where album == nil:
                            album = try? await item.load(.stringValue)
                        case .commonKeyArtwork where artworkData == nil:
                            artworkData = try? await item.load(.dataValue)
                        default:
                            break
                        }
                    }
                }
            }
        }

        if pureTags.hasAnyMetadata {
            stats.fallbackRecovered += 1
        }
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if (cleanTitle?.isEmpty ?? true) && cleanArtist.isEmpty && cleanAlbum.isEmpty {
            stats.noTagsDetected += 1
        } else if (cleanTitle?.isEmpty ?? true) || cleanArtist.isEmpty || cleanAlbum.isEmpty {
            stats.partialTags += 1
        }

        let resolvedTitle = (cleanTitle?.isEmpty == false)
            ? cleanTitle!
            : (fallbackTitle.isEmpty ? url.deletingPathExtension().lastPathComponent : fallbackTitle)

        var artworkUri: String?
        if let art = artworkData, !art.isEmpty, art.count <= EmbeddedAudioTagParser.maxArtworkBytes {
            if let coverURL = writePersistentCover(art, trackId: trackId, directory: persistentCoversDir) {
                artworkUri = coverURL.absoluteString
            }
        }
        // Mirror-copy sidecar cover into Application Support/PrismFlow/Covers/ so it survives restarts without external folder scope!
        if artworkUri == nil, let sidecarArt = LocalSidecarLyricsReader.discoverSidecarArtwork(for: url) {
            if let data = try? Data(contentsOf: sidecarArt), !data.isEmpty,
               data.count <= EmbeddedAudioTagParser.maxArtworkBytes,
               let mirrored = writePersistentCover(data, trackId: trackId, directory: persistentCoversDir, preferredExtension: sidecarArt.pathExtension) {
                artworkUri = mirrored.absoluteString
            } else {
                artworkUri = sidecarArt.absoluteString
            }
        }

        let track = CatalogTrack(
            id: trackId,
            title: resolvedTitle,
            artist: cleanArtist,
            album: cleanAlbum,
            durationMs: durationMs,
            artworkUri: artworkUri,
            playbackUri: url.absoluteString,
            isLocal: true,
            embeddedArtSource: artworkData != nil ? url.absoluteString : nil,
            fileSize: fileSize > 0 ? fileSize : nil,
            modifiedAtMs: modMs > 0 ? modMs : nil,
            sourceLabel: "本地"
        )
        return SingleFileResult(track: track, stamp: currentStamp, stats: stats, failed: false)
    }

    // MARK: - Helpers

    private func buildSnapshotLocked() -> CatalogSnapshot {
        var migratedAny = false
        let coversPrefix = Self.canonicalPath(for: persistentCoversDir) + "/"
        let legacyPrefix = Self.canonicalPath(for: legacyCoverCacheDir) + "/"

        let appliedTracks = state.tracks.indices.map { idx -> CatalogTrack in
            var copy = state.tracks[idx]

            // Rebase sandbox-mirrored ImportedAudio playback URI if iOS container UUID rotated
            if let playUri = copy.playbackUri, playUri.lowercased().hasPrefix("file://") {
                let rebasedPlay = SandboxPathRebaser.rebaseManagedFileURI(playUri, storageDirectory: storageDirectory)
                if rebasedPlay != playUri {
                    copy.playbackUri = rebasedPlay
                    state.tracks[idx].playbackUri = rebasedPlay
                    migratedAny = true
                }
            }

            if let art = copy.artworkUri, art.lowercased().hasPrefix("file://"),
               let parsedArtURL = SandboxPathRebaser.parseFileURL(art) {
                let artURL = SandboxPathRebaser.rebaseManagedFileURL(parsedArtURL, storageDirectory: storageDirectory)
                if artURL.absoluteString != art {
                    copy.artworkUri = artURL.absoluteString
                    state.tracks[idx].artworkUri = artURL.absoluteString
                    migratedAny = true
                }
                let artCanonical = Self.canonicalPath(for: artURL)
                if artCanonical.hasPrefix(legacyPrefix) || artURL.pathExtension.lowercased() == "img" {
                    // Auto-migrate legacy `.img` / volatile Caches cover into persistent Covers/<trackId>.<realExt>
                    if let healed = migrateLegacyCoverIfPresent(for: copy.id, legacyURL: artURL) {
                        copy.artworkUri = healed.absoluteString
                        state.tracks[idx].artworkUri = healed.absoluteString
                        migratedAny = true
                    } else if let existing = findStoredCoverURL(for: copy.id) {
                        copy.artworkUri = existing.absoluteString
                        state.tracks[idx].artworkUri = existing.absoluteString
                        migratedAny = true
                    } else if artCanonical.hasPrefix(legacyPrefix) {
                        copy.artworkUri = nil
                    }
                } else if artCanonical.hasPrefix(coversPrefix), !FileManager.default.fileExists(atPath: artURL.path) {
                    // Only clear if a cover inside our own Covers/ directory is genuinely missing
                    copy.artworkUri = findStoredCoverURL(for: copy.id)?.absoluteString
                }
                // External sidecar URIs outside our sandbox are NOT wiped blindly when scope isn't active.
            } else if copy.artworkUri == nil, let existing = findStoredCoverURL(for: copy.id) {
                copy.artworkUri = existing.absoluteString
                state.tracks[idx].artworkUri = existing.absoluteString
                migratedAny = true
            }
            return overridesStore.apply(to: copy)
        }
        if migratedAny {
            saveLocked()
        }
        return CatalogSnapshot(tracks: appliedTracks, favoriteIds: state.favoriteIds)
    }

    /// Resolves persisted security-scoped folder/file bookmarks covering `url`, starts access,
    /// and returns a freshly constructed accessible child URL alongside all started scoped roots.
    /// Uses a lightweight NSLock-guarded sources mirror so calling from `@MainActor` never blocks on catalog scans.
    public func resolveAccessibleURL(for url: URL) -> (url: URL, scopedRoots: [URL]) {
        guard url.isFileURL else { return (url, []) }

        // Zero-syscall fast path: standardized live sandbox paths inside our own storageDirectory or
        // cacheDirectory need NO `fileExists`, NO symlink resolution, NO bookmark lookup, and NO iCloud queries.
        let cheapInputPath = Self.cheapNormalizedPath(url.standardizedFileURL.path)
        if cheapInputPath.hasPrefix(storageDirPrefix) || cheapInputPath.hasPrefix(cacheDirPrefix) {
            return (url, [])
        }

        // Rebase rotated iOS container UUIDs for sandbox-managed PrismFlow files
        // (`ImportedAudio/`, `Covers/`, `ArtworkCache/`, `RemoteCovers/`).
        let rebased = SandboxPathRebaser.rebaseManagedFileURL(url, storageDirectory: storageDirectory)
        let cheapRebasedPath = Self.cheapNormalizedPath(rebased.standardizedFileURL.path)
        if cheapRebasedPath.hasPrefix(storageDirPrefix) || cheapRebasedPath.hasPrefix(cacheDirPrefix) {
            return (rebased, [])
        }

        sourcesLock.lock()
        let sources = sourcesMirror
        sourcesLock.unlock()
        return Self.resolveScopedFileURL(rebased, sources: sources)
    }

    private static func cheapNormalizedPath(_ path: String) -> String {
        if path.hasPrefix("/private/var/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    public func acquireScopedAccess(for url: URL) -> [URL] {
        resolveAccessibleURL(for: url).scopedRoots
    }

    private func withScopedAccess<T>(for url: URL, _ body: (URL) async -> T) async -> T {
        let sources: [StoredSource] = await withCheckedContinuation { continuation in
            actorQueue.async {
                continuation.resume(returning: Array(self.state.sources.values))
            }
        }
        let resolved = Self.resolveScopedFileURL(url, sources: sources)
        defer {
            for s in resolved.scopedRoots { s.stopAccessingSecurityScopedResource() }
        }
        return await body(resolved.url)
    }

    private static func resolveScopedFileURL(_ url: URL, sources: [StoredSource]) -> (url: URL, scopedRoots: [URL]) {
        var started: [URL] = []
        var bestURL = url
        let targetCanonical = canonicalPath(for: url)

        // 1. Check bookmarked directory & file sources first so AVPlayer receives a freshly minted URL
        //    descended from the newly resolved security-scoped bookmark URL.
        for source in sources {
            guard let resolvedBookmark = resolveBookmark(source.bookmarkData) else { continue }
            let bookmarkCanonical = canonicalPath(for: resolvedBookmark)

            if source.isDirectory {
                // Match against either the freshly resolved bookmark path OR the stored original folder URI path
                var candidateRoots: [String] = [bookmarkCanonical]
                if let storedRoot = URL(string: source.uri) {
                    let storedCanonical = canonicalPath(for: storedRoot)
                    if storedCanonical != bookmarkCanonical {
                        candidateRoots.append(storedCanonical)
                    }
                }
                for rootPath in candidateRoots {
                    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
                    if targetCanonical.hasPrefix(prefix) {
                        let relativePath = String(targetCanonical.dropFirst(prefix.count))
                        if resolvedBookmark.startAccessingSecurityScopedResource() {
                            started.append(resolvedBookmark)
                        }
                        if !relativePath.isEmpty {
                            let rebuilt = buildChildURL(base: resolvedBookmark, relativePath: relativePath)
                            triggerUbiquitousDownloadIfNeeded(for: rebuilt)
                            if FileManager.default.fileExists(atPath: rebuilt.path) {
                                bestURL = rebuilt
                            }
                        }
                        return (bestURL, started)
                    }
                }
            } else {
                let storedCanonical = URL(string: source.uri).map { canonicalPath(for: $0) }
                if targetCanonical == bookmarkCanonical || targetCanonical == storedCanonical {
                    if resolvedBookmark.startAccessingSecurityScopedResource() {
                        started.append(resolvedBookmark)
                    }
                    triggerUbiquitousDownloadIfNeeded(for: resolvedBookmark)
                    if FileManager.default.fileExists(atPath: resolvedBookmark.path) {
                        bestURL = resolvedBookmark
                    }
                    return (bestURL, started)
                }
            }
        }

        // 2. Fallback to direct security-scoped access on the URL itself.
        if url.startAccessingSecurityScopedResource() {
            started.append(url)
        }
        triggerUbiquitousDownloadIfNeeded(for: url)
        return (bestURL, started)
    }

    private func mirrorImportToSandboxIfNeeded(sourceURL: URL, trackId: String) -> URL {
        let srcCanonical = Self.canonicalPath(for: sourceURL)
        let importedCanonical = Self.canonicalPath(for: importedAudioDir)
        let prefix = importedCanonical.hasSuffix("/") ? importedCanonical : importedCanonical + "/"
        if srcCanonical.hasPrefix(prefix) {
            return sourceURL
        }

        let ext = sourceURL.pathExtension.lowercased()
        let filename = ext.isEmpty ? trackId : "\(trackId).\(ext)"
        let destination = importedAudioDir.appendingPathComponent(filename, isDirectory: false)

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            let srcSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let dstSize = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
            if srcSize > 0 && srcSize == dstSize {
                return destination
            }
            try? fm.removeItem(at: destination)
        }

        do {
            try fm.createDirectory(at: importedAudioDir, withIntermediateDirectories: true)
            // Use NSFileCoordinator for safe reading from iCloud / external File Providers
            var coordinatorError: NSError?
            var copyError: Error?
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinatorError) { coordinatedURL in
                do {
                    try fm.copyItem(at: coordinatedURL, to: destination)
                } catch {
                    copyError = error
                }
            }
            if copyError == nil && coordinatorError == nil && fm.fileExists(atPath: destination.path) {
                return destination
            }
            // Fallback direct copy if coordinator declined
            try fm.copyItem(at: sourceURL, to: destination)
            return destination
        } catch {
            diagnostics?.recordMessage(category: "Catalog", message: "Sandbox copy fallback: \(error.localizedDescription)")
            return sourceURL
        }
    }

    private static func buildChildURL(base: URL, relativePath: String) -> URL {
        let components = relativePath.split(separator: "/").map(String.init)
        var current = base
        for (idx, component) in components.enumerated() {
            let isDir = idx < components.count - 1
            current = current.appendingPathComponent(component, isDirectory: isDir)
        }
        return current
    }

    private static func canonicalPath(for url: URL) -> String {
        let standardized = url.standardizedFileURL.resolvingSymlinksInPath().path
        if standardized.hasPrefix("/private/var/") {
            return String(standardized.dropFirst("/private".count))
        }
        return standardized
    }

    private static func triggerUbiquitousDownloadIfNeeded(for url: URL) {
        guard url.isFileURL else { return }
        if let vals = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           vals.isUbiquitousItem == true,
           vals.ubiquitousItemDownloadingStatus != .current {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
    }

    public static func detectImageExtension(for data: Data, fallback: String? = nil) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 { return "jpg" }
        if bytes.count >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return "png" }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
            bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 { return "webp" }
        if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return "gif" }
        if bytes.count >= 12 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if brand == "avif" || brand == "avis" { return "avif" }
            if brand == "heic" || brand == "heix" || brand == "mif1" { return "heic" }
        }
        if let fb = fallback?.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(),
           ["jpg", "jpeg", "png", "webp", "gif", "heic", "avif", "bmp"].contains(fb) {
            return fb == "jpeg" ? "jpg" : fb
        }
        return "jpg"
    }

    @discardableResult
    private static func writePersistentCover(
        _ data: Data,
        trackId: String,
        directory: URL,
        preferredExtension: String? = nil
    ) -> URL? {
        guard !data.isEmpty, data.count <= EmbeddedAudioTagParser.maxArtworkBytes else { return nil }
        let ext = detectImageExtension(for: data, fallback: preferredExtension)
        let target = directory.appendingPathComponent("\(trackId).\(ext)", isDirectory: false)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Clean up any stale sibling extension (e.g. legacy `.img` or `.png` replaced by `.jpg`)
        for oldExt in ["img", "jpg", "jpeg", "png", "webp", "gif", "heic", "avif", "bmp"] where oldExt != ext {
            let sibling = directory.appendingPathComponent("\(trackId).\(oldExt)", isDirectory: false)
            if FileManager.default.fileExists(atPath: sibling.path) {
                try? FileManager.default.removeItem(at: sibling)
            }
        }
        do {
            try data.write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }

    private func findStoredCoverURL(for trackId: String) -> URL? {
        for ext in ["jpg", "png", "webp", "heic", "gif", "avif", "jpeg", "bmp"] {
            let candidate = persistentCoversDir.appendingPathComponent("\(trackId).\(ext)", isDirectory: false)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private func migrateLegacyCoverIfPresent(for trackId: String, legacyURL: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: legacyURL.path),
              let data = try? Data(contentsOf: legacyURL), !data.isEmpty,
              let migrated = Self.writePersistentCover(data, trackId: trackId, directory: persistentCoversDir) else {
            return nil
        }
        if migrated.standardizedFileURL != legacyURL.standardizedFileURL {
            try? FileManager.default.removeItem(at: legacyURL)
        }
        return migrated
    }

    private func removeStoredCovers(for trackId: String) {
        for ext in ["img", "jpg", "jpeg", "png", "webp", "gif", "heic", "avif", "bmp"] {
            try? FileManager.default.removeItem(at: persistentCoversDir.appendingPathComponent("\(trackId).\(ext)"))
            try? FileManager.default.removeItem(at: legacyCoverCacheDir.appendingPathComponent("\(trackId).\(ext)"))
        }
    }

    private func removeMirroredAudioIfOwned(track: CatalogTrack) {
        guard let uri = track.playbackUri,
              let parsed = SandboxPathRebaser.parseFileURL(uri),
              parsed.isFileURL else { return }
        let url = SandboxPathRebaser.rebaseManagedFileURL(parsed, storageDirectory: storageDirectory)
        let targetCanonical = Self.canonicalPath(for: url)
        let importedCanonical = Self.canonicalPath(for: importedAudioDir)
        let prefix = importedCanonical.hasSuffix("/") ? importedCanonical : importedCanonical + "/"
        if targetCanonical.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func canResolveSource(_ source: StoredSource) -> Bool {
        if let resolved = Self.resolveBookmark(source.bookmarkData) {
            let scoped = resolved.startAccessingSecurityScopedResource()
            defer { if scoped { resolved.stopAccessingSecurityScopedResource() } }
            return FileManager.default.fileExists(atPath: resolved.path)
        }
        if let parsed = SandboxPathRebaser.parseFileURL(source.uri), parsed.isFileURL {
            let rebased = SandboxPathRebaser.rebaseManagedFileURL(parsed, storageDirectory: storageDirectory)
            return FileManager.default.fileExists(atPath: rebased.path)
        }
        return false
    }

    private static func createBookmark(for url: URL) -> Data? {
        #if os(iOS)
        return try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    private static func resolveBookmark(_ data: Data?) -> URL? {
        resolveBookmarkWithStaleness(data)?.url
    }

    private static func resolveBookmarkWithStaleness(_ data: Data?) -> (url: URL, isStale: Bool)? {
        guard let data else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        return (url, isStale)
    }

    private static func isSupportedAudioFile(_ url: URL) -> Bool {
        allowedAudioExtensions.contains(url.pathExtension.lowercased())
    }

    private static func enumerateAudioFiles(in directory: URL, limit: Int) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            if results.count >= limit { break }
            let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isFile && isSupportedAudioFile(fileURL) {
                results.append(fileURL)
            }
        }
        return results
    }

    public static func stableId(for url: URL) -> String {
        let canonical = SandboxPathRebaser.canonicalFilePath(for: url)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return "local-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func defaultStorageDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }

    private static func defaultCacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }

    private static func loadPersisted(url: URL) -> PersistedCatalog? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedCatalog.self, from: data)
    }

    private func saveLocked() {
        let snapshotSources = Array(state.sources.values)
        sourcesLock.lock()
        sourcesMirror = snapshotSources
        sourcesLock.unlock()
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateFileURL, options: .atomic)
    }
}
