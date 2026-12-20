import XCTest
@testable import PrismFlow

final class TitleMetadataPolicyTests: XCTestCase {

    func testTraditionalToSimplifiedFoldingIncludesShinjitai() {
        XCTAssertEqual(foldChineseToSimplified("周杰倫"), "周杰伦")
        XCTAssertEqual(foldChineseToSimplified("葉惠美"), "叶惠美")
        XCTAssertEqual(foldChineseToSimplified("譲"), "让")
        XCTAssertEqual(foldChineseToSimplified("讓風繼續吹"), "让风继续吹")
        XCTAssertEqual(foldChineseToSimplified("Hello World"), "Hello World")
    }

    func testNestedBracketAndVersionStripping() {
        XCTAssertEqual(stripTitleBracketsAndSuffixes("晴天（无损音质）【官方版】"), "晴天")
        XCTAssertEqual(stripTitleBracketsAndSuffixes("Levels (Original Version)"), "Levels")
        XCTAssertEqual(stripTitleBracketsAndSuffixes("Levels - Radio Edit"), "Levels")
        XCTAssertEqual(stripTitleBracketsAndSuffixes("Levels - Extended Mix"), "Levels")
        XCTAssertEqual(stripTitleBracketsAndSuffixes("Wake Me Up (Club Mix) [Radio Mix]"), "Wake Me Up")
        XCTAssertEqual(stripTitleBracketsAndSuffixes("Song (feat. Guest) (2023 Remastered)"), "Song")
    }

    func testSmartDashSplitting() {
        let spaced = splitDashArtistTitle("Avicii - Levels - Radio Edit")
        XCTAssertEqual(spaced?.0, "Avicii")
        XCTAssertEqual(spaced?.1, "Levels - Radio Edit")

        let tight = splitDashArtistTitle("Avicii-Levels")
        XCTAssertEqual(tight?.0, "Avicii")
        XCTAssertEqual(tight?.1, "Levels")

        // Must NOT split edition suffixes or invalid single-char/numeric tokens.
        XCTAssertNil(splitDashArtistTitle("Levels - Live"))
        XCTAssertNil(splitDashArtistTitle("Levels - Remastered"))
        XCTAssertNil(splitDashArtistTitle("A-B"))
        XCTAssertNil(splitDashArtistTitle("2020-2021"))
    }

    func testBilingualAndCollaborationArtistMatching() {
        XCTAssertTrue(sameArtistEntity("Avicii", "Avicii, Audra Mae"))
        XCTAssertTrue(sameArtistEntity("Avicii feat. Audra Mae", "Avicii"))
        XCTAssertTrue(sameArtistEntity("G.E.M. 邓紫棋", "邓紫棋"))
        XCTAssertTrue(sameArtistEntity("周杰伦 (Jay Chou)", "Jay Chou"))
        XCTAssertTrue(sameArtistEntity("周杰倫", "周杰伦"))
        XCTAssertEqual(primaryArtistKey("Avicii, Audra Mae"), "avicii")
    }

    /// Real-device regression: "Long Road To Hell" (3:42, blank artist) with 3 Avicii results + 1 Charlie Wang (Avicii cover).
    func testLongRoadToHellAutoMatchesAviciiAndRejectsCoverNoise() {
        let candidates: [TrackMetadataCandidate] = [
            TrackMetadataCandidate(
                id: "1",
                title: "Long Road To Hell",
                artist: "Avicii, Audra Mae",
                album: "True",
                durationMs: 222_000,
                source: .netEase,
                coverRef: "https://p1.music.126.net/avicii-true-1.jpg"
            ),
            TrackMetadataCandidate(
                id: "2",
                title: "Long Road To Hell",
                artist: "Avicii",
                album: "True (Bonus Track Version)",
                durationMs: 222_500,
                source: .netEase,
                coverRef: "https://p1.music.126.net/avicii-true-2.jpg"
            ),
            TrackMetadataCandidate(
                id: "3",
                title: "Long Road To Hell",
                artist: "Avicii, Audra Mae",
                album: "True",
                durationMs: 221_800,
                source: .itunes,
                coverRef: "https://is1-ssl.mzstatic.com/image/thumb/Music/600x600bb.jpg"
            ),
            TrackMetadataCandidate(
                id: "4",
                title: "Long Road To Hell",
                artist: "Charlie Wang",
                album: "Avicii cover",
                durationMs: 222_000,
                source: .netEase,
                coverRef: "https://p1.music.126.net/charlie-cover.jpg"
            )
        ]

        let matched = matchingTracks(
            title: "Long Road To Hell",
            artist: nil,
            album: nil,
            durationMs: 222_000,
            candidates: candidates
        )
        XCTAssertFalse(matched.contains(where: { $0.artist == "Charlie Wang" }))

        let best = bestAutomaticMatch(
            title: "Long Road To Hell",
            artist: nil,
            album: nil,
            durationMs: 222_000,
            rows: candidates
        )
        XCTAssertNotNil(best)
        XCTAssertTrue(sameArtistEntity(best?.artist ?? "", "Avicii"))
    }

    func testMultiSourceConsensusDisambiguation() {
        let rows: [TrackMetadataCandidate] = [
            TrackMetadataCandidate(
                id: "ne-1", title: "Paradise", artist: "Coldplay", album: "Mylo Xyloto",
                durationMs: 278_000, source: .netEase, coverRef: "https://p1.music.126.net/a.jpg"
            ),
            TrackMetadataCandidate(
                id: "it-1", title: "Paradise", artist: "Coldplay", album: "Mylo Xyloto",
                durationMs: 278_700, source: .itunes, coverRef: "https://is1-ssl.mzstatic.com/image/thumb/Music/600x600bb.jpg"
            ),
            TrackMetadataCandidate(
                id: "mb-2", title: "Paradise", artist: "Other Band", album: "Other",
                durationMs: 277_900, source: .musicBrainz, coverRef: nil
            )
        ]

        let best = bestAutomaticMatch(title: "Paradise", artist: nil, album: nil, durationMs: 278_500, rows: rows)
        XCTAssertEqual(best?.artist, "Coldplay")
    }

    func testITunesRowParsingUpgradesArtworkUrls() {
        let json: [String: Any] = [
            "results": [
                [
                    "trackId": 123456,
                    "trackName": "晴天",
                    "artistName": "周杰伦",
                    "collectionName": "叶惠美",
                    "trackTimeMillis": 269000,
                    "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music115/v4/aa/bb/cc/source/100x100bb.jpg"
                ]
            ]
        ]

        let rows = titleMetadataRows(json: json, source: .itunes)
        XCTAssertEqual(rows?.count, 1)
        XCTAssertEqual(rows?[0].coverRef, "https://is1-ssl.mzstatic.com/image/thumb/Music115/v4/aa/bb/cc/source/600x600bb.jpg")
        XCTAssertTrue(rows?[0].alternateCovers.contains("https://is1-ssl.mzstatic.com/image/thumb/Music115/v4/aa/bb/cc/source/1200x1200bb.jpg") == true)
        XCTAssertNotNil(allowedMetadataUrl(rows![0].coverRef!, image: true))
    }

    func testDeezerGeoBlockedEmptyDataReturnsNil() {
        let geoBlocked: [String: Any] = ["data": [], "total": 42]
        XCTAssertNil(titleMetadataRows(json: geoBlocked, source: .deezer))

        let genuineEmpty: [String: Any] = ["data": [], "total": 0]
        XCTAssertEqual(titleMetadataRows(json: genuineEmpty, source: .deezer)?.count, 0)
    }

    func testRetryCoordinatorLateDurationClearsNoMatchCooldown() {
        let clock = TestLockedClock(initial: 10_000)
        let coord = MetadataRetryCoordinator(clock: { clock.now })
        coord.deferWithoutRetry(key: "track-1")
        XCTAssertEqual(coord.state(for: "track-1"), .noMatchCooldown)
        XCTAssertFalse(coord.isDue("track-1"))

        coord.clearNoMatchCooldownIfPresent(key: "track-1")
        XCTAssertNil(coord.state(for: "track-1"))
        XCTAssertTrue(coord.isDue("track-1"))

        // Permanent deferrals must NOT be cleared by late duration.
        coord.deferPermanently(key: "track-2")
        coord.clearNoMatchCooldownIfPresent(key: "track-2")
        XCTAssertEqual(coord.state(for: "track-2"), .permanent)
        clock.advance(by: 100)
    }

    func testMetadataQueuePrioritizesPlayingThenVisibleThenCatalog() {
        let picked = nextAutomaticMetadataTracks(
            catalogOrder: ["a", "b", "c", "d", "e"],
            currentId: "d",
            visibleIds: ["c", "e"],
            dueIds: ["a", "b", "c", "d", "e"],
            limit: 4
        )
        XCTAssertEqual(picked, ["d", "c", "e", "a"])
    }
}

private final class TestLockedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    init(initial: Int64) { self.current = initial }
    var now: Int64 { lock.lock(); defer { lock.unlock() }; return current }
    func advance(by delta: Int64) { lock.lock(); current += delta; lock.unlock() }
}
