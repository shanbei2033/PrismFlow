import Combine
import XCTest
@testable import PrismFlow

final class CollectionsAndStorageTests: XCTestCase {

    private var tempDir: URL!
    private var cancellables: Set<AnyCancellable> = []

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowStorageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        cancellables.removeAll()
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    // MARK: - CollectionsStore & 2x2 Mosaic Policy

    func testPlaylistMosaicRequiresFourUniqueEntriesAndResetsOnRemoval() throws {
        let store = CollectionsStore(storageDirectory: tempDir)
        let playlist = try XCTUnwrap(store.createPlaylist(name: "Night Vibes"))

        let tracks = (1...5).map { i in
            CatalogTrack(
                id: "local-\(i)",
                title: "Track \(i)",
                artist: "Artist \(i)",
                album: "Album",
                durationMs: 180_000,
                artworkUri: "file:///art/\(i).jpg",
                playbackUri: "file:///music/\(i).mp3",
                isLocal: true
            )
        }
        for track in tracks {
            XCTAssertTrue(store.append(track: track, to: playlist.id))
        }
        // Duplicate append should not duplicate entry
        XCTAssertTrue(store.append(track: tracks[0], to: playlist.id))
        let saved = try XCTUnwrap(store.playlists.first { $0.id == playlist.id })
        XCTAssertEqual(saved.entries.count, 5)

        // Auto collage returns first 4 distinct covers
        let autoArt = store.resolveCollageArtwork(for: saved, local: tracks, online: [])
        XCTAssertEqual(autoArt, ["file:///art/1.jpg", "file:///art/2.jpg", "file:///art/3.jpg", "file:///art/4.jpg"])

        // Invalid collage selections rejected (3 items, duplicate items, unknown ID)
        let ids = saved.entries.map(\.entryId)
        XCTAssertFalse(store.setCollage(for: playlist.id, entryIds: Array(ids.prefix(3))))
        XCTAssertFalse(store.setCollage(for: playlist.id, entryIds: [ids[0], ids[0], ids[1], ids[2]]))
        XCTAssertFalse(store.setCollage(for: playlist.id, entryIds: [ids[0], ids[1], ids[2], "unknown"]))

        // Valid 4-track manual mosaic selection in custom order
        let chosen = [ids[4], ids[2], ids[0], ids[1]]
        XCTAssertTrue(store.setCollage(for: playlist.id, entryIds: chosen))
        let withCollage = try XCTUnwrap(store.playlists.first { $0.id == playlist.id })
        let manualArt = store.resolveCollageArtwork(for: withCollage, local: tracks, online: [])
        XCTAssertEqual(manualArt, ["file:///art/5.jpg", "file:///art/3.jpg", "file:///art/1.jpg", "file:///art/2.jpg"])

        // Removing one of the 4 mosaic entries resets manual collage cleanly
        XCTAssertTrue(store.removeEntry(entryId: ids[4], from: playlist.id))
        let afterRemoval = try XCTUnwrap(store.playlists.first { $0.id == playlist.id })
        XCTAssertTrue(afterRemoval.collageEntryIds.isEmpty)

        // Verify persistence across reload
        let reloaded = CollectionsStore(storageDirectory: tempDir)
        XCTAssertEqual(reloaded.playlists.first?.entries.count, 4)
    }

    func testFavoritesAndRecentsLruOrder() {
        let store = CollectionsStore(storageDirectory: tempDir)
        XCTAssertTrue(store.toggleFavorite("t1"))
        XCTAssertTrue(store.isFavorite("t1"))
        XCTAssertFalse(store.toggleFavorite("t1"))
        XCTAssertFalse(store.isFavorite("t1"))

        let t1 = CatalogTrack(id: "t1", title: "One")
        let t2 = CatalogTrack(id: "t2", title: "Two")
        store.recordRecent(t1)
        store.recordRecent(t2)
        store.recordRecent(t1)
        XCTAssertEqual(store.recentTracks.map(\.id), ["t1", "t2"])
    }

    func testOnlineFavoritesAndPlaylistsPersistPlayableSnapshotsAcrossRestart() throws {
        let store = CollectionsStore(storageDirectory: tempDir)
        let localTrack = CatalogTrack(
            id: "local-1",
            title: "Local Song",
            artist: "Local Artist",
            album: "Local Album",
            durationMs: 200_000,
            playbackUri: "file:///music/local.m4a",
            isLocal: true
        )
        let onlineTrack = CatalogTrack(
            id: "netease:65528",
            title: "十年",
            artist: "陈奕迅",
            album: "黑白灰",
            durationMs: 205_000,
            artworkUri: "https://p1.music.126.net/abc/123.jpg",
            playbackUri: "https://m8.music.126.net/expiring-signed-token.mp3",
            provider: "netease",
            providerTrackId: "65528",
            isLocal: false
        )

        XCTAssertTrue(store.toggleFavorite(track: localTrack))
        XCTAssertTrue(store.toggleFavorite(track: onlineTrack))

        let playlist = try XCTUnwrap(store.createPlaylist(name: "Online Mix"))
        XCTAssertTrue(store.append(track: onlineTrack, to: playlist.id))

        // Reload fresh CollectionsStore simulating cold app restart (online search list empty!)
        let reloaded = CollectionsStore(storageDirectory: tempDir)
        let favorites = reloaded.resolvedFavoriteTracks(library: [localTrack], online: [])
        XCTAssertEqual(favorites.map(\.id), ["netease:65528", "local-1"])

        // When localTrack is deleted from the catalog, it must NOT reappear as an unplayable ghost favorite
        let afterLocalDeleted = reloaded.resolvedFavoriteTracks(library: [], online: [])
        XCTAssertEqual(afterLocalDeleted.map(\.id), ["netease:65528"])

        let favOnline = try XCTUnwrap(favorites.first(where: { $0.id == "netease:65528" }))
        XCTAssertEqual(favOnline.title, "十年")
        XCTAssertEqual(favOnline.artist, "陈奕迅")
        XCTAssertEqual(favOnline.artworkUri, "https://p1.music.126.net/abc/123.jpg")
        // Expiring signed CDN URL normalized to stable online:// URI for fresh resolution
        XCTAssertEqual(favOnline.playbackUri, "online://netease/65528")
        XCTAssertTrue(favOnline.isPlayable)

        // Playlist online entry also restores http:// cover art & playable online:// URI after restart
        let httpOnline = CatalogTrack(
            id: "kuwo:999",
            title: "Http Cover Song",
            artist: "Singer",
            album: "Album",
            durationMs: 180_000,
            artworkUri: "http://img1.kuwo.cn/star/albumcover/300/12.jpg",
            provider: "kuwo",
            providerTrackId: "999",
            isLocal: false
        )
        XCTAssertTrue(reloaded.append(track: httpOnline, to: playlist.id))
        let savedPlaylist = try XCTUnwrap(reloaded.playlists.first { $0.id == playlist.id })
        let resolvedEntries = reloaded.resolveEntries(for: savedPlaylist, local: [localTrack], online: [])
        XCTAssertEqual(resolvedEntries.count, 2)
        XCTAssertEqual(resolvedEntries[0].track.artworkUri, "https://p1.music.126.net/abc/123.jpg")
        XCTAssertEqual(resolvedEntries[0].track.playbackUri, "online://netease/65528")
        XCTAssertEqual(resolvedEntries[1].track.artworkUri, "http://img1.kuwo.cn/star/albumcover/300/12.jpg")
        XCTAssertTrue(resolvedEntries[0].isInCurrentCatalog)
        // Removing non-existent track returns false
        XCTAssertFalse(reloaded.remove(trackId: "non-existent", from: playlist.id))
    }

    // MARK: - AppSettingsStore

    func testAppSettingsClampsBoundsAndPublishesChanges() {
        let suiteName = "PrismFlowSettingsTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppSettingsStore(userDefaults: defaults)
        var emitted: [AppSettings] = []
        store.settingsPublisher.sink { emitted.append($0) }.store(in: &cancellables)

        store.update { s in
            s.lyricFontSizePt = 99
            s.lyricOffsetMs = -99_999
            s.liquidGlassEnabled = false
            s.onlineQuality = .losslessFlac
        }

        XCTAssertEqual(store.settings.lyricFontSizePt, LyricSizeConstraints.maxPt)
        XCTAssertEqual(store.settings.lyricOffsetMs, -15_000)
        XCTAssertFalse(store.settings.liquidGlassEnabled)
        XCTAssertEqual(store.settings.onlineQuality, .losslessFlac)
        XCTAssertEqual(emitted.count, 2)

        // Reload from same UserDefaults
        let reloaded = AppSettingsStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.settings.lyricFontSizePt, 44)
        XCTAssertEqual(reloaded.settings.onlineQuality, .losslessFlac)
    }

    // MARK: - MetadataOverridesStore

    func testOverridesPreserveManualChoicesAcrossAutoCacheClear() {
        let store = MetadataOverridesStore(storageDirectory: tempDir)

        // Track 1: manual cover (real file on disk) + manual metadata + manual lyrics
        let manualCoverURL = tempDir.appendingPathComponent("manual-cover1.jpg")
        try? Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: manualCoverURL)
        store.setManualCover(trackId: "t1", coverUri: manualCoverURL.absoluteString)
        store.setManualMetadata(trackId: "t1", title: "Custom Title", artist: "Avicii", album: "True")
        store.setManualLyrics(trackId: "t1", content: "[00:01.00]Manual lyric", sourceName: "Manual")

        // Auto enrichment must NOT clobber manual choices on t1
        store.setAutoEnrichedMetadata(trackId: "t1", patch: TrackMetadataPatch(
            title: "Auto Title", artist: "Wrong Artist", album: "Wrong Album", coverUri: "https://auto.example/x.jpg"
        ))

        // Track 2: purely auto-enriched
        store.setAutoEnrichedMetadata(trackId: "t2", patch: TrackMetadataPatch(
            artist: "Auto Artist", album: "Auto Album", coverUri: "file:///auto/cover2.jpg"
        ))

        store.clearAutoEnrichedKeepingManual()

        // t1 manual picks survive; t2 auto picks cleared
        let ov1 = store.override(for: "t1")
        XCTAssertEqual(ov1?.coverUri, manualCoverURL.absoluteString)
        XCTAssertEqual(ov1?.artist, "Avicii")
        XCTAssertEqual(ov1?.manualLyricContent, "[00:01.00]Manual lyric")
        XCTAssertNil(store.override(for: "t2"))

        // apply(to:) overlays cleanly onto rescanned track
        let rescanned = CatalogTrack(id: "t1", title: "RawFilename", artist: "", album: "")
        let applied = store.apply(to: rescanned)
        XCTAssertEqual(applied.title, "Custom Title")
        XCTAssertEqual(applied.artist, "Avicii")
        XCTAssertEqual(applied.artworkUri, manualCoverURL.absoluteString)

        // Stale non-existent file:// override cover must NOT mask a valid local cover
        store.setManualCover(trackId: "t3", coverUri: "file:///nonexistent/stale-cover.jpg")
        let validLocal = CatalogTrack(id: "t3", title: "Song", artworkUri: manualCoverURL.absoluteString)
        XCTAssertEqual(store.apply(to: validLocal).artworkUri, manualCoverURL.absoluteString)
    }

    // MARK: - MusicSourcesStore

    func testMusicSourcesValidationToggleAndPersistence() {
        let store = MusicSourcesStore(storageDirectory: tempDir)
        XCTAssertEqual(store.groups.count, MusicSourcesStore.builtInDefaults.count)
        XCTAssertFalse(store.enabledGroups(for: "netease").isEmpty)

        // Built-ins cannot be deleted
        XCTAssertFalse(store.removeGroup(id: "builtin-gdstudio"))

        // Invalid custom source (non-HTTPS or missing {id}) rejected
        let badGroup = SourceGroup(
            name: "Bad Source",
            sources: [MusicSource(name: "Bad", provider: "netease", url: "http://localhost:8080/song?id={id}")]
        )
        XCTAssertFalse(store.upsertCustomGroup(badGroup))

        // Valid custom LX JS script source accepted and persisted
        let lxGroup = SourceGroup(
            id: "custom-lx-1",
            name: "My LX Source",
            sources: [MusicSource(name: "LX NetEase", provider: "netease", url: "")],
            enabled: true,
            script: "globalThis.lx.on('request', () => {});"
        )
        XCTAssertTrue(store.upsertCustomGroup(lxGroup))

        let reloaded = MusicSourcesStore(storageDirectory: tempDir)
        XCTAssertTrue(reloaded.groups.contains(where: { $0.id == "custom-lx-1" && $0.isLxScript }))
        XCTAssertTrue(reloaded.removeGroup(id: "custom-lx-1"))
    }

    func testMusicSourcesUpgradePreservesEnabledStatesAndCustomGroups() throws {
        // Simulate a v1 persisted file with only 3 legacy built-ins (gdstudio disabled) + 1 custom group
        let legacyGroups: [SourceGroup] = [
            SourceGroup(
                id: "builtin-gdstudio",
                name: "GDStudio · 多源聚合",
                sources: [MusicSource(name: "GDStudio NetEase", provider: "netease", url: "https://music-api.gdstudio.xyz/api.php?types=url&source=netease&id={id}&br=320")],
                enabled: false,
                builtIn: true
            ),
            SourceGroup(
                id: "builtin-oiapi-netease",
                name: "溯音 · NetEase",
                sources: [MusicSource(name: "OIAPI", provider: "netease", url: "https://oiapi.net/api/Music_163?id={id}")],
                enabled: false,
                builtIn: true
            ),
            SourceGroup(
                id: "custom-saved-1",
                name: "Saved LX",
                sources: [MusicSource(name: "LX QQ", provider: "qq", url: "")],
                enabled: true,
                builtIn: false,
                script: "globalThis.lx.on('request', () => {});"
            )
        ]
        let fileURL = tempDir.appendingPathComponent("music-sources-v1.json")
        try JSONEncoder().encode(legacyGroups).write(to: fileURL)

        let upgraded = MusicSourcesStore(storageDirectory: tempDir)
        // All 8 built-ins + 1 preserved custom group
        XCTAssertEqual(upgraded.groups.count, MusicSourcesStore.builtInDefaults.count + 1)
        XCTAssertEqual(upgraded.groups.first(where: { $0.id == "builtin-netease-direct" })?.enabled, true)
        XCTAssertEqual(upgraded.groups.first(where: { $0.id == "builtin-gdstudio" })?.enabled, false)
        XCTAssertEqual(upgraded.groups.first(where: { $0.id == "builtin-gdstudio-intl" })?.enabled, false)
        XCTAssertEqual(upgraded.groups.first(where: { $0.id == "builtin-gdstudio-migu" })?.enabled, false)
        XCTAssertEqual(upgraded.groups.first(where: { $0.id == "builtin-china-direct" })?.enabled, true)
        XCTAssertEqual(upgraded.groups.first(where: { $0.id == "builtin-oiapi-netease" })?.enabled, false)
        XCTAssertEqual(upgraded.groups.first(where: { $0.id == "builtin-meting-fallback" })?.enabled, true)
        XCTAssertTrue(upgraded.groups.contains(where: { $0.id == "custom-saved-1" && $0.enabled }))

        // Verify SourceCheckResult matchedProvider & effectiveProvider
        let check = SourceCheckResult(
            title: "十年",
            provider: "netease / kuwo",
            outcome: "ok",
            httpStatus: 200,
            elapsedMs: 142,
            matchedProvider: "netease"
        )
        XCTAssertTrue(check.isSuccess)
        XCTAssertEqual(check.effectiveProvider, "netease")
    }

    // MARK: - AudioCacheManager & DiagnosticsStore

    func testAudioCacheBudgetPruningAndLeaseProtection() throws {
        let cacheDir = tempDir.appendingPathComponent("audio-cache", isDirectory: true)
        let cache = AudioCacheManager(directory: cacheDir, limitBytes: AudioCacheManager.minimumLimitBytes)

        let url1 = URL(string: "https://cdn.example.com/song1.mp3")!
        let url2 = URL(string: "https://cdn.example.com/song2.mp3")!
        XCTAssertTrue(AudioCacheManager.canCache(url: url1))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "https://cdn.example.com/live.m3u8")!))
        XCTAssertFalse(AudioCacheManager.responseAllowsPrivateReplay(headers: ["Cache-Control": "private, no-store"]))
        XCTAssertTrue(AudioCacheManager.responseAllowsPrivateReplay(headers: ["Cache-Control": "max-age=3600"]))

        let storedURL1 = try cache.store(data: Data(repeating: 0xAA, count: 4096), for: url1, fileExtension: "mp3")
        let storedURL2 = try cache.store(data: Data(repeating: 0xBB, count: 4096), for: url2, fileExtension: "mp3")
        XCTAssertEqual(cache.currentUsageBytes(), 8192)
        XCTAssertNotNil(cache.cachedURL(for: url1))

        // Leased url1 stays on disk during clearAll (for active AVPlayer) while not handed out as a new hit;
        // unleased url2 is deleted immediately; url1 is deleted once its lease is released.
        cache.acquireLease(for: url1)
        cache.clearAll()
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedURL1.path))
        XCTAssertNil(cache.cachedURL(for: url1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: storedURL2.path))
        XCTAssertNil(cache.cachedURL(for: url2))

        cache.releaseLease(for: url1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storedURL1.path))
        XCTAssertNil(cache.cachedURL(for: url1))
    }

    func testDiagnosticsStoreRedactsUrlsAndExportsFile() throws {
        let diag = DiagnosticsStore()
        diag.record(.started)
        diag.recordMessage(category: "Net", message: "Failed https://secret.example.com/token=abc")
        let text = diag.exportLogText()
        XCTAssertTrue(text.contains("[redacted-url]"))
        XCTAssertFalse(text.contains("token=abc"))

        let exported = try diag.exportLogToTempFile()
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.path))
        try? FileManager.default.removeItem(at: exported)
    }

    func testReentrantSubscribersDoNotDeadlockAndCodableDecodeIfPresentBackwardsCompatibility() throws {
        // 1. Re-entrant AppSettingsStore subscriber reading `.settings` synchronously must not deadlock
        let suiteName = "PrismFlowReentrant-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsStore = AppSettingsStore(userDefaults: defaults)
        var reentrantReads = 0
        settingsStore.settingsPublisher.sink { _ in
            _ = settingsStore.settings.lyricFontSizePt
            reentrantReads += 1
        }.store(in: &cancellables)
        settingsStore.update { $0.lyricFontSizePt = 36 }
        XCTAssertEqual(reentrantReads, 2)

        // 2. Re-entrant MusicSourcesStore subscriber reading `.groups` synchronously must not deadlock
        let sourcesStore = MusicSourcesStore(storageDirectory: tempDir)
        var groupReads = 0
        sourcesStore.groupsPublisher.sink { _ in
            _ = sourcesStore.groups.count
            groupReads += 1
        }.store(in: &cancellables)
        sourcesStore.toggleGroup(id: "builtin-gdstudio")
        XCTAssertEqual(groupReads, 2)

        // 3. Codable decodeIfPresent backwards compatibility on legacy minimal JSON + provider lowercasing
        let legacySettings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacySettings.lyricFontSizePt, LyricSizeConstraints.defaultPt)
        XCTAssertEqual(legacySettings.onlineQuality, .high320)

        let legacyTrack = try JSONDecoder().decode(CatalogTrack.self, from: Data(#"{"id":"old-1"}"#.utf8))
        XCTAssertEqual(legacyTrack.id, "old-1")
        XCTAssertEqual(legacyTrack.title, "")

        let mixedCaseSource = try JSONDecoder().decode(
            MusicSource.self,
            from: Data(#"{"name":"Test","provider":"NetEase","url":"https://example.com/{id}"}"#.utf8)
        )
        XCTAssertEqual(mixedCaseSource.provider, "netease")
    }
}
