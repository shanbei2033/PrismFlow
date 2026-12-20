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
    }

    private struct PersistedCatalog: Codable {
        var version: Int = 1
        var tracks: [CatalogTrack] = []
        var favoriteIds: Set<String> = []
        var sources: [String: StoredSource] = [:]
        var fileStamps: [String: TrackFileStamp] = [:]
    }

    private let stateFileURL: URL
    private let coverCacheDir: URL
    private let overridesStore: MetadataOverridesStoreProtocol
    private let diagnostics: DiagnosticsStoreProtocol?
    private let actorQueue = DispatchQueue(label: "io.prismflow.localcatalog", qos: .userInitiated)
    private var state: PersistedCatalog

    public init(
        storageDirectory: URL? = nil,
        cacheDirectory: URL? = nil,
        overridesStore: MetadataOverridesStoreProtocol = MetadataOverridesStore(),
        diagnostics: DiagnosticsStoreProtocol? = nil
    ) {
        let appSupport = storageDirectory ?? Self.defaultStorageDirectory()
        let caches = cacheDirectory ?? Self.defaultCacheDirectory()
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        self.coverCacheDir = caches.appendingPathComponent("catalog-cover-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.coverCacheDir, withIntermediateDirectories: true)

        self.stateFileURL = appSupport.appendingPathComponent("catalog-v1.json")
        self.overridesStore = overridesStore
        self.diagnostics = diagnostics
        self.state = Self.loadPersisted(url: self.stateFileURL) ?? PersistedCatalog()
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

        var discoveredAudio: [(url: URL, sourceId: String)] = []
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
                    discoveredAudio.append((file, sourceId))
                }
            } else if Self.isSupportedAudioFile(url) {
                let trackId = Self.stableId(for: url)
                newSources.append(StoredSource(
                    id: sourceId,
                    displayName: url.lastPathComponent,
                    uri: url.absoluteString,
                    bookmarkData: bookmark,
                    isDirectory: false,
                    trackIds: [trackId]
                ))
                discoveredAudio.append((url, sourceId))
            } else {
                failedCount += 1
                stats.lookupIssues += 1
            }
        }

        let scanOutcome = await scanDiscoveredFiles(discoveredAudio, updatedSources: newSources)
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

        var discovered: [(url: URL, sourceId: String)] = []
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
            guard let resolvedURL = Self.resolveBookmark(source.bookmarkData) ?? URL(string: source.uri) else {
                failedCount += 1
                stats.permissionFailures += 1
                continue
            }
            if resolvedURL.startAccessingSecurityScopedResource() {
                activeScopedRoots.append(resolvedURL)
            }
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
                    discovered.append((file, source.id))
                }
            } else {
                let trackId = Self.stableId(for: resolvedURL)
                source.trackIds = [trackId]
                updatedSources.append(source)
                discovered.append((resolvedURL, source.id))
            }
        }

        let scanOutcome = await scanDiscoveredFiles(discovered, updatedSources: updatedSources)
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
                self.state.tracks.removeAll { exclusive.contains($0.id) }
                self.state.favoriteIds.subtract(exclusive)
                for trackId in exclusive {
                    self.state.fileStamps.removeValue(forKey: trackId)
                    try? FileManager.default.removeItem(at: self.coverFileURL(for: trackId))
                }
                self.saveLocked()
                continuation.resume(returning: self.buildSnapshotLocked())
            }
        }
    }

    public func removeTrack(id: String) async -> CatalogSnapshot {
        await withCheckedContinuation { continuation in
            actorQueue.async {
                self.state.tracks.removeAll { $0.id == id }
                self.state.favoriteIds.remove(id)
                self.state.fileStamps.removeValue(forKey: id)
                for key in self.state.sources.keys {
                    self.state.sources[key]?.trackIds.remove(id)
                }
                try? FileManager.default.removeItem(at: self.coverFileURL(for: id))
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

        guard let uriStr = track.playbackUri, let url = URL(string: uriStr), url.isFileURL else {
            return LocalLyricText()
        }

        return await withScopedAccess(for: url) {
            // 2. Sidecar lyrics (YRC > QRC > LRC > TXT)
            let sidecar = LocalSidecarLyricsReader.loadSidecarLyrics(for: url)
            if sidecar.lines.hasWordTiming { return sidecar }

            // 3. Embedded audio tags (SYLT > USLT/Vorbis/MP4)
            let tags = EmbeddedAudioTagParser.parse(url: url)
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
        if let cachedCover = try? Data(contentsOf: coverFileURL(for: track.id)), !cachedCover.isEmpty {
            return cachedCover
        }
        guard let uriStr = track.playbackUri, let url = URL(string: uriStr), url.isFileURL else {
            return nil
        }
        return await withScopedAccess(for: url) {
            let tags = EmbeddedAudioTagParser.parse(url: url)
            if let data = tags.artworkData, !data.isEmpty {
                try? data.write(to: self.coverFileURL(for: track.id), options: .atomic)
                return data
            }
            if let sidecarArt = LocalSidecarLyricsReader.discoverSidecarArtwork(for: url),
               let data = try? Data(contentsOf: sidecarArt), !data.isEmpty {
                return data
            }
            return nil
        }
    }

    public func clearAutoCachedArtworkKeepingManual() async {
        overridesStore.clearAutoEnrichedKeepingManual()
        await withCheckedContinuation { continuation in
            actorQueue.async {
                if let files = try? FileManager.default.contentsOfDirectory(at: self.coverCacheDir, includingPropertiesForKeys: nil) {
                    for file in files {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
                // Clear cached cover URIs on tracks unless a manual cover override exists
                for idx in self.state.tracks.indices {
                    let id = self.state.tracks[idx].id
                    if self.overridesStore.override(for: id)?.isManualCover != true {
                        if let uri = self.state.tracks[idx].artworkUri,
                           uri.contains("catalog-cover-v1") {
                            self.state.tracks[idx].artworkUri = nil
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
        _ files: [(url: URL, sourceId: String)],
        updatedSources: [StoredSource]
    ) async -> ScanOutcome {
        let (existingById, existingStamps): ([String: CatalogTrack], [String: TrackFileStamp]) = await withCheckedContinuation { continuation in
            actorQueue.async {
                let byId = Dictionary(uniqueKeysWithValues: self.state.tracks.map { ($0.id, $0) })
                continuation.resume(returning: (byId, self.state.fileStamps))
            }
        }

        // Deduplicate by stable trackId
        var seen = Set<String>()
        let uniqueFiles = files.filter { seen.insert(Self.stableId(for: $0.url)).inserted }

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
                    let trackId = Self.stableId(for: item.url)
                    let prevTrack = existingById[trackId]
                    let prevStamp = existingStamps[trackId]

                    group.addTask { [coverCacheDir = self.coverCacheDir] in
                        await Self.scanSingleFile(
                            url: item.url,
                            trackId: trackId,
                            previousTrack: prevTrack,
                            previousStamp: prevStamp,
                            coverCacheDir: coverCacheDir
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
                for src in updatedSources {
                    self.state.sources[src.id] = src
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
        previousTrack: CatalogTrack?,
        previousStamp: TrackFileStamp?,
        coverCacheDir: URL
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

        // Incremental fast-path: skip re-reading tags when size + mtime fingerprint matches.
        if let currentStamp, let previousStamp, currentStamp == previousStamp, var reused = previousTrack {
            reused.playbackUri = url.absoluteString
            if let art = reused.artworkUri, art.hasPrefix("file://"),
               let artURL = URL(string: art), !FileManager.default.fileExists(atPath: artURL.path) {
                reused.artworkUri = nil
            }
            return SingleFileResult(track: reused, stamp: currentStamp, stats: CatalogMetadataStats(), failed: false)
        }

        var stats = CatalogMetadataStats()
        let pureTags = EmbeddedAudioTagParser.parse(url: url)

        var title = pureTags.title
        var artist = pureTags.artist
        var album = pureTags.album
        var durationMs = pureTags.durationMs ?? 0
        var artworkData = pureTags.artworkData

        // Fallback to AVURLAsset for duration or missing metadata tags
        if title == nil || artist == nil || album == nil || durationMs <= 0 {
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
            : url.deletingPathExtension().lastPathComponent

        var artworkUri: String?
        if let art = artworkData, !art.isEmpty, art.count <= EmbeddedAudioTagParser.maxArtworkBytes {
            let coverURL = coverCacheDir.appendingPathComponent("\(trackId).img")
            if (try? art.write(to: coverURL, options: .atomic)) != nil {
                artworkUri = coverURL.absoluteString
            }
        }
        if artworkUri == nil, let sidecarArt = LocalSidecarLyricsReader.discoverSidecarArtwork(for: url) {
            artworkUri = sidecarArt.absoluteString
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
        let appliedTracks = state.tracks.map { track -> CatalogTrack in
            var copy = track
            if let art = copy.artworkUri, art.hasPrefix("file://"),
               let artURL = URL(string: art), !FileManager.default.fileExists(atPath: artURL.path) {
                copy.artworkUri = nil
            }
            return overridesStore.apply(to: copy)
        }
        return CatalogSnapshot(tracks: appliedTracks, favoriteIds: state.favoriteIds)
    }

    /// Resolves persisted security-scoped folder/file bookmarks covering `url` and starts access.
    /// Caller MUST call `stopAccessingSecurityScopedResource()` on every returned URL when finished.
    public func acquireScopedAccess(for url: URL) -> [URL] {
        guard url.isFileURL else { return [] }
        let bookmarkURLs: [URL] = actorQueue.sync {
            self.state.sources.values.compactMap { Self.resolveBookmark($0.bookmarkData) }
        }
        return Self.startScopedAccess(for: url, bookmarkRoots: bookmarkURLs)
    }

    private func withScopedAccess<T>(for url: URL, _ body: () -> T) async -> T {
        let bookmarkURLs: [URL] = await withCheckedContinuation { continuation in
            actorQueue.async {
                let resolved = self.state.sources.values.compactMap { Self.resolveBookmark($0.bookmarkData) }
                continuation.resume(returning: resolved)
            }
        }
        let started = Self.startScopedAccess(for: url, bookmarkRoots: bookmarkURLs)
        defer {
            for s in started { s.stopAccessingSecurityScopedResource() }
        }
        return body()
    }

    private static func startScopedAccess(for url: URL, bookmarkRoots: [URL]) -> [URL] {
        var started: [URL] = []
        if url.startAccessingSecurityScopedResource() {
            started.append(url)
        }
        let targetPath = url.standardizedFileURL.path
        for root in bookmarkRoots {
            let rootPath = root.standardizedFileURL.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            if (targetPath == rootPath || targetPath.hasPrefix(prefix)),
               root.startAccessingSecurityScopedResource() {
                started.append(root)
            }
        }
        return started
    }

    private func coverFileURL(for trackId: String) -> URL {
        coverCacheDir.appendingPathComponent("\(trackId).img")
    }

    private func canResolveSource(_ source: StoredSource) -> Bool {
        if let resolved = Self.resolveBookmark(source.bookmarkData) {
            return FileManager.default.fileExists(atPath: resolved.path)
        }
        if let url = URL(string: source.uri), url.isFileURL {
            return FileManager.default.fileExists(atPath: url.path)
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
        guard let data else { return nil }
        var isStale = false
        return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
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
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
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
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateFileURL, options: .atomic)
    }
}
