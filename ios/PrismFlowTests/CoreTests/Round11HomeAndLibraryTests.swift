import Foundation
import XCTest
@testable import PrismFlow

final class Round11HomeAndLibraryTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowRound11Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Fix 1: 「为你推荐」"换一批" Full-Batch Rotation

    func testMixHomeRecommendationsRotatesFullBatchAcrossConsecutiveRefreshesEvenWithStrongTasteScores() {
        // Seed local library with 6 distinct artists at DIFFERENT track counts so every online taste-matched
        // candidate gets a distinct `50 + fit` score (the exact regression case where `/ 5` pinned slots 1..6!).
        var localTracks: [CatalogTrack] = []
        for artistIdx in 0..<6 {
            let count = artistIdx + 1
            for songIdx in 0..<count {
                localTracks.append(CatalogTrack(
                    id: "local:\(artistIdx):\(songIdx)",
                    title: "Local Song \(artistIdx)-\(songIdx)",
                    artist: "FavArtist\(artistIdx)",
                    album: "LocalAlbum\(artistIdx)",
                    durationMs: 200_000,
                    playbackUri: "file:///tmp/local_\(artistIdx)_\(songIdx).mp3",
                    isLocal: true
                ))
            }
        }
        let library = CatalogSnapshot(tracks: localTracks, favoriteIds: Set(localTracks.prefix(4).map(\.id)))

        // Build 28 distinct online discovery tracks (12 taste-matched with different scores + 16 general discovery)
        var exploreTracks: [CatalogTrack] = []
        for i in 0..<12 {
            let artistIdx = i % 6
            exploreTracks.append(CatalogTrack(
                id: "online:taste:\(i)",
                title: "Taste Track \(i)",
                artist: "FavArtist\(artistIdx)",
                album: "OnlineAlbum\(i)",
                durationMs: 210_000,
                playbackUri: "online://netease/\(1000 + i)",
                provider: "netease",
                providerTrackId: "\(1000 + i)",
                isLocal: false
            ))
        }
        for i in 0..<16 {
            exploreTracks.append(CatalogTrack(
                id: "online:gen:\(i)",
                title: "Discovery Track \(i)",
                artist: "NewArtist\(i)",
                album: "GenAlbum\(i)",
                durationMs: 195_000,
                playbackUri: "online://netease/\(2000 + i)",
                provider: "netease",
                providerTrackId: "\(2000 + i)",
                isLocal: false
            ))
        }
        let feed = PublicHomeFeed(
            editionDate: "2026-12-21",
            trending: nil,
            channels: [],
            explore: [PublicHomeSection(id: "sec-1", title: "Explore", tracks: exploreTracks)],
            albums: []
        )

        var rollingHistory = Set<String>()
        var batches: [[String]] = []
        for batchIdx in 0..<4 {
            let recs = mixHomeRecommendations(
                feed: feed,
                library: library,
                history: [],
                online: true,
                batch: batchIdx,
                previous: rollingHistory,
                limit: 7
            )
            XCTAssertEqual(recs.tracks.count, 7)
            let ids = recs.tracks.map(\.id)
            if batchIdx > 0 {
                // Every single track in batches 1, 2, 3 must be completely fresh (0 overlap with prior batches!)
                let overlap = Set(ids).intersection(rollingHistory)
                XCTAssertTrue(overlap.isEmpty, "Batch \(batchIdx) unexpectedly repeated tracks: \(overlap)")
            }
            batches.append(ids)
            rollingHistory.formUnion(ids)
        }

        // Across 4 batches of 7 tracks we must have surfaced 28 distinct tracks (zero pinning, zero ping-pong!)
        XCTAssertEqual(rollingHistory.count, 28)
        XCTAssertNotEqual(batches[0], batches[1])
        XCTAssertNotEqual(batches[1], batches[2])
        XCTAssertNotEqual(batches[2], batches[3])
    }

    func testMixHomeRecommendationsSmallPoolGracefullyFillsAndNeverPingPongs() {
        let tracks = (0..<10).map { i in
            CatalogTrack(
                id: "online:small:\(i)",
                title: "Small Track \(i)",
                artist: "Artist \(i)",
                durationMs: 180_000,
                playbackUri: "online://qq/\(500 + i)",
                provider: "qq",
                providerTrackId: "\(500 + i)",
                isLocal: false
            )
        }
        let feed = PublicHomeFeed(
            editionDate: "2026-12-21",
            explore: [PublicHomeSection(id: "small", title: "Small", tracks: tracks)]
        )

        let b0 = mixHomeRecommendations(feed: feed, library: CatalogSnapshot(), history: [], online: true, batch: 0, previous: [], limit: 7)
        let b0Ids = Set(b0.tracks.map(\.id))
        XCTAssertEqual(b0.tracks.count, 7)

        // Batch 1 must place all 3 remaining unseen tracks FIRST and fill the remaining 4 cleanly to keep count == 7
        let b1 = mixHomeRecommendations(feed: feed, library: CatalogSnapshot(), history: [], online: true, batch: 1, previous: b0Ids, limit: 7)
        XCTAssertEqual(b1.tracks.count, 7)
        let firstThree = Set(b1.tracks.prefix(3).map(\.id))
        XCTAssertTrue(firstThree.isDisjoint(with: b0Ids))
    }

    // MARK: - Fix 2: Persistent Online Tracks Added to Library

    func testSavedOnlineTracksPersistenceDedupSanitizationAndRemoval() throws {
        let store = CollectionsStore(storageDirectory: tempDir)
        XCTAssertTrue(store.savedOnlineTracks.isEmpty)

        // 1. Local tracks, ephemeral Apple Music companion sessions, and live HITS Radio items are rejected
        let localTrack = CatalogTrack(id: "local:1", title: "Local", artist: "A", playbackUri: "file:///tmp/a.mp3", isLocal: true)
        let companionTrack = CatalogTrack(
            id: "apple_music:99",
            title: "Companion",
            artist: "B",
            playbackUri: "applemusic://companion/12345",
            provider: AppleMusicConstants.providerId,
            isLocal: false
        )
        let radioTrack = CatalogTrack(
            id: "hits:prog-999",
            title: "Live Radio Program",
            artist: "DJ",
            playbackUri: "https://cdn.example.com/live.mp3",
            isLocal: false
        )
        XCTAssertFalse(store.addOnlineTrackToLibrary(localTrack))
        XCTAssertFalse(store.addOnlineTrackToLibrary(companionTrack))
        XCTAssertFalse(store.addOnlineTrackToLibrary(radioTrack))
        XCTAssertTrue(store.savedOnlineTracks.isEmpty)

        // 2. Adding a provider-backed online track with a signed CDN URL persists as durable `online://provider/id`
        let netEaseTrack = CatalogTrack(
            id: "netease:1859245776",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            durationMs: 269_000,
            artworkUri: "https://p2.music.126.net/cover.jpg?param=1000y1000",
            playbackUri: "https://m701.music.126.net/expired-token/song.mp3?auth_key=abc",
            provider: "netease",
            providerTrackId: "1859245776",
            isLocal: false
        )
        XCTAssertTrue(store.addOnlineTrackToLibrary(netEaseTrack))
        XCTAssertTrue(store.isSavedOnlineTrack("netease:1859245776"))
        XCTAssertEqual(store.savedOnlineTracks.count, 1)
        XCTAssertEqual(store.savedOnlineTracks[0].playbackUri, "online://netease/1859245776")

        // 3. Duplicate by provider identity (even with different track id) returns false without duplicating
        let duplicateSameProvider = CatalogTrack(
            id: "search:dup-999",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            durationMs: 269_000,
            provider: "netease",
            providerTrackId: "1859245776",
            isLocal: false
        )
        XCTAssertFalse(store.addOnlineTrackToLibrary(duplicateSameProvider))
        XCTAssertTrue(store.isSavedOnlineTrack(track: duplicateSameProvider))
        XCTAssertEqual(store.savedOnlineTracks.count, 1)

        // 4. Adding an editorial/Trends track with nil playbackUri assigns virtual online:// URI so isPlayable == true
        let editorialTrack = CatalogTrack(
            id: "trends:42",
            title: "All I Want for Christmas Is You",
            artist: "Mariah Carey",
            album: "Merry Christmas",
            durationMs: 241_000,
            artworkUri: "https://is1-ssl.mzstatic.com/image/thumb/1200x1200bb.jpg",
            playbackUri: nil,
            isLocal: false
        )
        XCTAssertTrue(store.addOnlineTrackToLibrary(editorialTrack))
        XCTAssertEqual(store.savedOnlineTracks.count, 2)
        XCTAssertEqual(store.savedOnlineTracks[0].id, "trends:42") // most-recently-added first
        XCTAssertTrue(store.savedOnlineTracks[0].isPlayable)

        // 5. Artwork upgrade + deterministic persistence across reload (saved-online-tracks-v1.json)
        store.updateSavedOnlineTrackArtwork(id: "trends:42", artworkUri: "https://is1-ssl.mzstatic.com/image/thumb/hd/1200x1200bb.jpg")
        let reloaded = CollectionsStore(storageDirectory: tempDir)
        XCTAssertEqual(reloaded.savedOnlineTracks.count, 2)
        XCTAssertEqual(reloaded.savedOnlineTracks[0].id, "trends:42")
        XCTAssertEqual(reloaded.savedOnlineTracks[0].artworkUri, "https://is1-ssl.mzstatic.com/image/thumb/hd/1200x1200bb.jpg")
        XCTAssertEqual(reloaded.savedOnlineTracks[1].playbackUri, "online://netease/1859245776")

        // 6. Path-signed Kugou/Migu URLs without query params normalize to durable online://
        let kugouTrack = CatalogTrack(
            id: "kugou:abc",
            title: "Kugou Path Signed",
            artist: "Singer",
            playbackUri: "https://fs.open.kugou.com/signedpath/token123/song.mp3",
            isLocal: false
        )
        XCTAssertTrue(reloaded.addOnlineTrackToLibrary(kugouTrack))
        XCTAssertTrue(reloaded.savedOnlineTracks[0].playbackUri?.hasPrefix("online://") == true)
        XCTAssertTrue(reloaded.removeOnlineTrackFromLibrary(id: "kugou:abc"))

        // 7. Removal by id AND removal by alternate-id track sharing provider+providerTrackId persist cleanly
        XCTAssertTrue(reloaded.removeOnlineTrackFromLibrary(id: "trends:42"))
        XCTAssertFalse(reloaded.removeOnlineTrackFromLibrary(id: "trends:42"))
        XCTAssertFalse(reloaded.isSavedOnlineTrack("trends:42"))
        XCTAssertTrue(reloaded.removeOnlineTrackFromLibrary(track: duplicateSameProvider))
        XCTAssertFalse(reloaded.isSavedOnlineTrack("netease:1859245776"))

        let reloadedAfterRemove = CollectionsStore(storageDirectory: tempDir)
        XCTAssertTrue(reloadedAfterRemove.savedOnlineTracks.isEmpty)
    }
}
