import Combine
import XCTest
@testable import PrismFlow

final class PlaybackQueueTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowQueueTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    private func makeTrack(_ index: Int, local: Bool = true) -> PlaybackTrack {
        PlaybackTrack(
            id: "track-\(index)",
            title: "Song \(index)",
            artist: "Artist \(index)",
            album: "Album",
            uri: local ? "file:///music/\(index).mp3" : "https://cdn.example.com/\(index).mp3",
            artworkUri: local ? "file:///covers/\(index).jpg" : "https://cdn.example.com/signed-\(index).jpg",
            durationMs: 180_000,
            isLocal: local
        )
    }

    func testSequentialRepeatAllAndRepeatOneNavigation() {
        let mgr = PlaybackQueueManager(storageDirectory: tempDir)
        mgr.setQueue([makeTrack(1), makeTrack(2), makeTrack(3)], startIndex: 0)

        // Sequential: stops after last track
        XCTAssertEqual(mgr.nextIndex(manual: false), 1)
        XCTAssertEqual(mgr.advanceNext(manual: false)?.id, "track-2")
        XCTAssertEqual(mgr.advanceNext(manual: false)?.id, "track-3")
        XCTAssertNil(mgr.nextIndex(manual: false))

        // Repeat all: wraps from end to 0 and 0 to end
        mgr.setMode(.repeatAll)
        XCTAssertEqual(mgr.nextIndex(manual: false), 0)
        XCTAssertEqual(mgr.advanceNext(manual: false)?.id, "track-1")
        XCTAssertEqual(mgr.previousIndex(), 2)

        // Repeat one: repeats on natural end, advances on manual next; single-track manual next restarts at 0
        mgr.setMode(.repeatOne)
        XCTAssertEqual(mgr.nextIndex(manual: false), 0)
        XCTAssertEqual(mgr.nextIndex(manual: true), 1)

        // Sequential previousIndex at index 0 returns nil (so engine seeks to 0 instead of reloading)
        mgr.setMode(.sequential)
        XCTAssertNil(mgr.previousIndex())

        // Single-track Repeat One manual next returns 0 instead of pausing
        mgr.setQueue([makeTrack(1)], startIndex: 0)
        mgr.setMode(.repeatOne)
        XCTAssertEqual(mgr.nextIndex(manual: true), 0)
    }

    func testPlayNextAddToQueueRemoveAndMove() {
        let mgr = PlaybackQueueManager(storageDirectory: tempDir)
        mgr.setQueue([makeTrack(1), makeTrack(2), makeTrack(3)], startIndex: 0)

        mgr.playNext(makeTrack(99))
        XCTAssertEqual(mgr.queue.map(\.id), ["track-1", "track-99", "track-2", "track-3"])
        XCTAssertEqual(mgr.currentIndex, 0)

        mgr.addToQueue(makeTrack(100))
        XCTAssertEqual(mgr.queue.last?.id, "track-100")

        // Move current track from 0 to 2
        mgr.move(from: 0, to: 2)
        XCTAssertEqual(mgr.currentIndex, 2)
        XCTAssertEqual(mgr.currentTrack?.id, "track-1")

        // Remove an item before current index -> currentIndex shifts down
        let removedCurrent = mgr.remove(at: 0)
        XCTAssertFalse(removedCurrent)
        XCTAssertEqual(mgr.currentIndex, 1)
        XCTAssertEqual(mgr.currentTrack?.id, "track-1")
    }

    func testShuffleAnchorsCurrentTrackAndVisitsAll() {
        let mgr = PlaybackQueueManager(storageDirectory: tempDir)
        let tracks = (0..<10).map { makeTrack($0) }
        mgr.setQueue(tracks, startIndex: 4)
        mgr.setMode(.shuffle)

        var visited = [mgr.currentTrack!.id]
        for _ in 0..<9 {
            if let next = mgr.advanceNext(manual: true) {
                visited.append(next.id)
            }
        }
        XCTAssertEqual(visited.first, "track-4")
        XCTAssertEqual(Set(visited).count, 10)
        // Wraps back to start of shuffle order under shuffle mode (repeatAll)
        XCTAssertEqual(mgr.advanceNext(manual: true)?.id, "track-4")
    }

    func testSnapshotPersistsLocalOnlyStripsRemoteArtAndCapsAt250() {
        let mgr = PlaybackQueueManager(storageDirectory: tempDir)
        var mixed: [PlaybackTrack] = (0..<260).map { makeTrack($0, local: true) }
        mixed.insert(makeTrack(999, local: false), at: 5)
        mgr.setQueue(mixed, startIndex: 255)
        mgr.setMode(.repeatAll)

        mgr.saveSnapshot(positionMs: 42_000)

        let restoredMgr = PlaybackQueueManager(storageDirectory: tempDir)
        let loaded = restoredMgr.loadSnapshot()
        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.tracks.count, PlaybackQueueManager.maxRememberedTracks)
        XCTAssertFalse(loaded!.tracks.contains(where: { !$0.isLocal }))
        XCTAssertEqual(loaded?.positionMs, 42_000)
        XCTAssertEqual(loaded?.repeatMode, .all)

        restoredMgr.restore(from: loaded!)
        XCTAssertEqual(restoredMgr.currentTrack?.id, "track-254")
    }

    func testContextPlaybackQueueFiltersUnplayableAndFailsIfSelectedUnavailable() {
        let playable1 = makeTrack(1)
        let playable3 = makeTrack(3)
        let map: [String: PlaybackTrack] = ["track-1": playable1, "track-3": playable3]

        let valid = PlaybackQueueManager.contextPlaybackQueue(
            orderedTrackIds: ["track-1", "missing-2", "track-3"],
            selectedId: "track-3",
            resolveTrack: { map[$0] }
        )
        XCTAssertEqual(valid?.tracks.map(\.id), ["track-1", "track-3"])
        XCTAssertEqual(valid?.startIndex, 1)

        let missingSelected = PlaybackQueueManager.contextPlaybackQueue(
            orderedTrackIds: ["track-1", "missing-2", "track-3"],
            selectedId: "missing-2",
            resolveTrack: { map[$0] }
        )
        XCTAssertNil(missingSelected)
    }

    func testPlaybackTrackHeadersBackwardsCompatibleDecodingAndSnapshotStripping() throws {
        // Legacy JSON without `headers` field decodes cleanly with empty headers
        let legacyJson = #"{"id":"t1","title":"Legacy","artist":"A","album":"B","uri":"file:///a.mp3","durationMs":1000,"isLocal":true}"#
        let decoded = try JSONDecoder().decode(PlaybackTrack.self, from: Data(legacyJson.utf8))
        XCTAssertEqual(decoded.headers, [:])

        // Snapshot strips custom HTTP headers before persisting
        var withHeaders = makeTrack(1, local: true)
        withHeaders.headers = ["Referer": "https://music.gdstudio.xyz/"]
        let snap = PlaybackQueueManager.makeLocalSnapshot(
            queue: [withHeaders],
            currentIndex: 0,
            positionMs: 1200,
            shuffle: false,
            repeatMode: .off
        )
        XCTAssertEqual(snap.tracks.first?.headers, [:])
    }

    func testLocalSingleFileM4AImportMirrorsIntoSandboxAndFolderResolvesChineseChild() async throws {
        let storageDir = tempDir.appendingPathComponent("catalog-storage", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("catalog-cache", isDirectory: true)
        let externalDir = tempDir.appendingPathComponent("external-picker", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        // Create a dummy .m4a file with Chinese filename outside the sandbox
        let externalM4A = externalDir.appendingPathComponent("周杰伦 - 晴天.m4a")
        try Data("ftypM4A ".utf8).write(to: externalM4A)

        let repo = LocalCatalogRepository(storageDirectory: storageDir, cacheDirectory: cacheDir)
        let result = await repo.importURLs([externalM4A])
        XCTAssertEqual(result.imported, 1)
        let importedTrack = try XCTUnwrap(result.snapshot.tracks.first)
        // Single-file untagged import must preserve the original filename stem, never `local-<hex>`
        XCTAssertEqual(importedTrack.title, "周杰伦 - 晴天")
        let playbackURL = try XCTUnwrap(importedTrack.playbackUri.flatMap(URL.init(string:)))
        XCTAssertEqual(playbackURL.pathExtension.lowercased(), "m4a")
        XCTAssertTrue(playbackURL.path.contains("ImportedAudio"))

        // Even if iOS deletes the temporary picker inbox file, the sandbox mirror remains playable!
        try FileManager.default.removeItem(at: externalM4A)
        let resolved = repo.resolveAccessibleURL(for: playbackURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolved.url.path))
    }

    @MainActor
    func testPlaybackEngineProgressPublisherDecoupledAndDiagnosticsOnMissingFile() {
        let diag = DiagnosticsStore()
        var resolvedCalls = 0
        let engine = PlaybackEngine(
            queueManager: PlaybackQueueManager(storageDirectory: tempDir),
            diagnostics: diag,
            resolvedAccessProvider: { url in
                resolvedCalls += 1
                return (url, [])
            }
        )

        var progressUpdates: [PlaybackProgressSnapshot] = []
        let cancellable = engine.progressPublisher.sink { progressUpdates.append($0) }
        defer { cancellable.cancel() }

        let missing = PlaybackTrack(
            id: "missing-m4a",
            title: "Missing Track",
            artist: "Test",
            album: "Album",
            uri: tempDir.appendingPathComponent("does-not-exist.m4a").absoluteString,
            durationMs: 120_000,
            isLocal: true
        )
        engine.play(track: missing)
        XCTAssertEqual(resolvedCalls, 1)
        XCTAssertNotNil(engine.state.error)
        XCTAssertTrue(diag.exportLogText().contains("Local file missing"))
        XCTAssertFalse(progressUpdates.isEmpty)
    }

    func testDetectImageExtensionAndPersistentCoversSurviveReloadAndAutoClear() async throws {
        // Magic-byte format detection
        XCTAssertEqual(LocalCatalogRepository.detectImageExtension(for: Data([0xFF, 0xD8, 0xFF, 0xE0])), "jpg")
        XCTAssertEqual(LocalCatalogRepository.detectImageExtension(for: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])), "png")
        XCTAssertEqual(LocalCatalogRepository.detectImageExtension(for: Data("RIFF\u{00}\u{00}\u{00}\u{00}WEBP".utf8)), "webp")
        XCTAssertEqual(LocalCatalogRepository.detectImageExtension(for: Data([0x01, 0x02, 0x03])), "jpg")

        let storageDir = tempDir.appendingPathComponent("cover-storage", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("cover-cache", isDirectory: true)
        let folderDir = tempDir.appendingPathComponent("music-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderDir, withIntermediateDirectories: true)

        // Create an audio file + sidecar cover.png inside a folder
        let songURL = folderDir.appendingPathComponent("Evening Walk.mp3")
        try Data("not-an-id3-tag".utf8).write(to: songURL)
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        let sidecarURL = folderDir.appendingPathComponent("cover.png")
        try pngBytes.write(to: sidecarURL)

        let repo = LocalCatalogRepository(storageDirectory: storageDir, cacheDirectory: cacheDir)
        let importResult = await repo.importURLs([folderDir])
        XCTAssertEqual(importResult.imported, 1)
        let track = try XCTUnwrap(importResult.snapshot.tracks.first)
        let coverURI = try XCTUnwrap(track.artworkUri)
        let coverURL = try XCTUnwrap(URL(string: coverURI))

        // Must be mirrored into persistent Covers/ with real `.png` extension (never `.img` or `catalog-cover-v1`)
        XCTAssertEqual(coverURL.pathExtension.lowercased(), "png")
        XCTAssertTrue(coverURL.path.contains("/Covers/"))
        XCTAssertFalse(coverURL.path.contains("catalog-cover-v1"))

        // Even after deleting original sidecar & clearing auto-cached online art, mirrored local cover survives reload!
        try FileManager.default.removeItem(at: sidecarURL)
        await repo.clearAutoCachedArtworkKeepingManual()
        let reloaded = LocalCatalogRepository(storageDirectory: storageDir, cacheDirectory: cacheDir)
        let reloadedSnap = await reloaded.loadSnapshot()
        let reloadedArt = try XCTUnwrap(reloadedSnap.tracks.first?.artworkUri)
        let reloadedArtURL = try XCTUnwrap(URL(string: reloadedArt))
        XCTAssertTrue(FileManager.default.fileExists(atPath: reloadedArtURL.path))
        XCTAssertEqual(try Data(contentsOf: reloadedArtURL), pngBytes)
    }

    func testMagicByteSniffingDetectsMismatchedM4AContainersAndProducesCorrectedURL() throws {
        // 1. MP3 bytes inside a misnamed `.m4a` file -> detected as `.mp3` and linked/copied with `.mp3` ext
        let fakeM4A = tempDir.appendingPathComponent("misnamed_mp3.m4a")
        try (Data("ID3".utf8) + Data([0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFB])).write(to: fakeM4A)
        let mp3Info = PlaybackEngine.inspectLocalAudioContainer(at: fakeM4A)
        XCTAssertEqual(mp3Info.detectedExtension, "mp3")
        XCTAssertTrue(mp3Info.magicHex.hasPrefix("494433"))
        let correctedMp3 = PlaybackEngine.resolveFormatCorrectedURL(for: fakeM4A, info: mp3Info)
        XCTAssertEqual(correctedMp3.correctedFrom, "m4a")
        XCTAssertEqual(correctedMp3.correctedTo, "mp3")
        XCTAssertEqual(correctedMp3.url.pathExtension.lowercased(), "mp3")
        XCTAssertTrue(FileManager.default.fileExists(atPath: correctedMp3.url.path))

        // 2. FLAC bytes inside a misnamed `.m4a` file -> detected as `.flac`
        let flacHeader = Data("fLaC\u{00}\u{00}\u{00}\u{22}".utf8)
        XCTAssertEqual(PlaybackEngine.detectContainer(from: flacHeader).extension, "flac")

        // 3. Genuine M4A `ftypM4A ` -> no rewrite needed, captures ftyp brand
        let realM4A = tempDir.appendingPathComponent("genuine.m4a")
        try Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20]).write(to: realM4A)
        let m4aInfo = PlaybackEngine.inspectLocalAudioContainer(at: realM4A)
        XCTAssertEqual(m4aInfo.detectedExtension, "m4a")
        XCTAssertEqual(m4aInfo.ftypBrand, "M4A ")
        let unchanged = PlaybackEngine.resolveFormatCorrectedURL(for: realM4A, info: m4aInfo)
        XCTAssertNil(unchanged.correctedFrom)
        XCTAssertEqual(unchanged.url, realM4A)
        XCTAssertEqual(PlaybackEngine.remotePreferredForwardBufferDuration, 1.5, accuracy: 0.001)

        // 4. WAV `RIFF....WAVE` misnamed as `.m4a` -> detected as `.wav`
        let wavMisnamed = tempDir.appendingPathComponent("wave_inside.m4a")
        try Data("RIFF\u{24}\u{00}\u{00}\u{00}WAVEfmt ".utf8).write(to: wavMisnamed)
        let wavInfo = PlaybackEngine.inspectLocalAudioContainer(at: wavMisnamed)
        XCTAssertEqual(wavInfo.detectedExtension, "wav")
        let wavFixed = PlaybackEngine.resolveFormatCorrectedURL(for: wavMisnamed, info: wavInfo)
        XCTAssertEqual(wavFixed.correctedFrom, "m4a")
        XCTAssertEqual(wavFixed.correctedTo, "wav")

        // 5. ID3v2-prefixed FLAC misnamed as `.m4a` -> skips ID3v2 tag and detects `.flac` (NOT `.mp3`!)
        let id3Flac = tempDir.appendingPathComponent("id3_prefixed_flac.m4a")
        var id3FlacBytes = Data("ID3".utf8)
        id3FlacBytes.append(contentsOf: [0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0A]) // syncsafe size = 10
        id3FlacBytes.append(Data(repeating: 0x00, count: 10))
        id3FlacBytes.append(Data("fLaC\u{00}\u{00}\u{00}\u{22}".utf8))
        try id3FlacBytes.write(to: id3Flac)
        let id3FlacInfo = PlaybackEngine.inspectLocalAudioContainer(at: id3Flac)
        XCTAssertEqual(id3FlacInfo.detectedExtension, "flac")
    }

    func testSandboxContainerUUIDRotationRebasesCoversAndImportedAudio() throws {
        let liveStorage = tempDir.appendingPathComponent("LiveSandbox", isDirectory: true)
        let coversDir = liveStorage.appendingPathComponent("Covers", isDirectory: true)
        let audioDir = liveStorage.appendingPathComponent("ImportedAudio", isDirectory: true)
        try FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)

        let liveCover = coversDir.appendingPathComponent("local-abc.jpg")
        let liveAudio = audioDir.appendingPathComponent("local-abc.m4a")
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: liveCover)
        try Data("ftypM4A ".utf8).write(to: liveAudio)

        let oldCoverURI = "file:///var/mobile/Containers/Data/Application/OLD-UUID-1111/Library/Application%20Support/PrismFlow/Covers/local-abc.jpg"
        let oldAudioURI = "file:///var/mobile/Containers/Data/Application/OLD-UUID-1111/Library/Application%20Support/PrismFlow/ImportedAudio/local-abc.m4a"

        let rebasedCover = SandboxPathRebaser.rebaseManagedFileURI(oldCoverURI, storageDirectory: liveStorage)
        let rebasedAudio = SandboxPathRebaser.rebaseManagedFileURI(oldAudioURI, storageDirectory: liveStorage)
        XCTAssertEqual(rebasedCover, liveCover.absoluteString)
        XCTAssertEqual(rebasedAudio, liveAudio.absoluteString)
    }
}
