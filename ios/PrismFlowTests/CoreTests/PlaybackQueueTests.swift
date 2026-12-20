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

        // Repeat one: repeats on natural end, advances on manual next
        mgr.setMode(.repeatOne)
        XCTAssertEqual(mgr.nextIndex(manual: false), 0)
        XCTAssertEqual(mgr.nextIndex(manual: true), 1)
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
}
