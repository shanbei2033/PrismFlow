import XCTest
import Combine
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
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

    func testDashSplitUnderscoreAndKnownArtistCoverMatching() {
        let candidate = TrackMetadataCandidate(
            id: "ne-levels",
            title: "Levels",
            artist: "Avicii",
            album: "Levels - Single",
            durationMs: 199_000,
            source: .netEase,
            coverRef: "https://p1.music.126.net/abc+def==/109951163012345678.jpg"
        )

        // Matches "Artist - Title" even when artist is ALSO populated on the track.
        let dashMatches = matchingTracks(
            title: "01. Avicii - Levels",
            artist: "Avicii",
            album: nil,
            durationMs: 0,
            candidates: [candidate]
        )
        XCTAssertEqual(dashMatches.count, 1)

        // Underscores normalize to spaces instead of collapsing words together.
        XCTAssertEqual(normalizeTrackTag("Wake_Me_Up"), normalizeTrackTag("Wake Me Up"))
        XCTAssertEqual(networkTitle("01、晴天.flac"), "晴天")

        // Known artist with durationMs == 0 and multiple collaboration editions auto-picks a cover-bearing match immediately.
        let collabCandidates: [TrackMetadataCandidate] = [
            TrackMetadataCandidate(
                id: "ne-no-cover",
                title: "晴天",
                artist: "周杰伦",
                album: "叶惠美",
                durationMs: 269_000,
                source: .netEase,
                coverRef: nil
            ),
            TrackMetadataCandidate(
                id: "ne-with-cover",
                title: "晴天",
                artist: "周杰伦",
                album: "叶惠美",
                durationMs: 269_000,
                source: .netEase,
                coverRef: "http://p2.music.126.net/xyz+123==/99887766.jpg?param=300y300"
            ),
            TrackMetadataCandidate(
                id: "ne-collab",
                title: "晴天",
                artist: "周杰伦, 费玉清",
                album: "演唱会",
                durationMs: 270_000,
                source: .netEase,
                coverRef: "https://p1.music.126.net/other.jpg"
            )
        ]
        let best = bestAutomaticMatch(
            title: "晴天",
            artist: "周杰伦",
            album: nil,
            durationMs: 0,
            rows: collabCandidates
        )
        XCTAssertEqual(best?.id, "ne-with-cover")
    }

    func testPublicImageUrlAndAllowedMetadataUrlWhitelistAndHttpUpgrade() {
        let upgradedNetEase = publicImageUrl("http://p1.music.126.net/ab+cd==/109951165555555555.jpg?param=800y800")
        XCTAssertEqual(upgradedNetEase, "https://p1.music.126.net/ab+cd==/109951165555555555.jpg?param=800y800")
        XCTAssertNotNil(allowedMetadataUrl("http://p2.music.126.net/ab+cd==/12345.jpg?param=300y300", image: true))
        XCTAssertNotNil(allowedMetadataUrl("http://y.gtimg.cn/music/photo_new/T002R300x300M000abc.jpg", image: true))
        XCTAssertNotNil(allowedMetadataUrl("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/600x600bb.jpg", image: true))
        XCTAssertNotNil(allowedMetadataUrl("http://img1.kuwo.cn/star/albumcover/500/12/34/56.jpg", image: true))
        XCTAssertNotNil(allowedMetadataUrl("https://music-api.gdstudio.xyz/cover/123.jpg", image: true))
        XCTAssertNil(publicImageUrl("https://p1.music.126.net/x/18686200114669622.jpg"))
    }

    func testArtworkCachePersistsUnderApplicationSupportAndDetectsMagicBytes() {
        let tempSupport = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismflow-support-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempSupport) }

        let cache = ArtworkCacheManager(cachesBase: nil, supportBase: tempSupport)
        XCTAssertTrue(cache.autoAlbumDirectory.path.contains("PrismFlow/ArtworkCache/album-art-auto"))
        XCTAssertTrue(cache.manualAlbumDirectory.path.contains("PrismFlow/ArtworkCache/album-art-manual"))
        XCTAssertTrue(cache.autoPortraitDirectory.path.contains("PrismFlow/ArtworkCache/artist-portraits-auto"))
        XCTAssertTrue(cache.manualPortraitDirectory.path.contains("PrismFlow/ArtworkCache/artist-portraits-manual"))

        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpgHeader = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let webpHeader = Data([0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50])
        XCTAssertEqual(ArtworkCacheManager.imageExtension(from: pngHeader), "png")
        XCTAssertEqual(ArtworkCacheManager.imageExtension(from: jpgHeader), "jpg")
        XCTAssertEqual(ArtworkCacheManager.imageExtension(from: webpHeader), "webp")

        // Verify RemoteCovers persistent disk cache survives cold restart via O(1) index & clears on clearAllAutoCachesKeepingManual.
        let samplePNG = Self.makeTinyTestJPEG()
        let remoteURL = "http://p1.music.126.net/trends-hero-cover.jpg"
        let stored = cache.storeRemoteCover(samplePNG, for: remoteURL)
        XCTAssertNotNil(stored)
        XCTAssertTrue(stored?.path.contains("PrismFlow/RemoteCovers/") == true)
        XCTAssertEqual(cache.cachedRemoteCoverURLSync(for: "https://p1.music.126.net/trends-hero-cover.jpg"), stored)
        XCTAssertEqual(cache.cachedRemoteCoverURLSync(for: "//p1.music.126.net/trends-hero-cover.jpg"), stored)

        // Cold-start instance must hit the persisted cover synchronously on Frame 0.
        let coldStartCache = ArtworkCacheManager(cachesBase: nil, supportBase: tempSupport)
        XCTAssertEqual(coldStartCache.cachedRemoteCoverURLSync(for: remoteURL), stored)

        coldStartCache.clearAllAutoCachesKeepingManual()
        XCTAssertNil(coldStartCache.cachedRemoteCoverURLSync(for: remoteURL))
    }

    private static func makeTinyTestJPEG() -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let cgImage = ctx.makeImage()!
        let output = NSMutableData()
        let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
        return output as Data
    }

    func testFiveWorkerEnrichmentQueueProcessesEntireLibraryWithoutCancellingInFlightWorkers() async {
        let tracker = EnrichmentConcurrencyTracker()
        let retryCoordinator = MetadataRetryCoordinator()

        let queue = TrackEnrichmentCoordinator(
            repository: TitleMetadataRepository(),
            retryCoordinator: retryCoordinator,
            enricher: { track in
                tracker.enter(track.id)
                defer { tracker.leave(track.id) }
                do {
                    try await Task.sleep(nanoseconds: 25_000_000)
                } catch {
                    tracker.recordCancellation(track.id)
                    return TrackEnrichmentOutcome(disposition: .clear)
                }
                if track.id == "track-transient" {
                    return TrackEnrichmentOutcome(
                        patch: nil,
                        disposition: .transientRetry,
                        failure: .transient
                    )
                }
                return TrackEnrichmentOutcome(
                    patch: TrackMetadataPatch(
                        artist: "Artist \(track.id)",
                        album: "Album \(track.id)",
                        coverUri: "https://p1.music.126.net/\(track.id).jpg"
                    ),
                    disposition: .clear
                )
            }
        )

        var cancellables = Set<AnyCancellable>()
        let streamedIds = LockedStringArray()
        queue.patchPublisher.sink { item in
            streamedIds.append(item.trackId)
        }.store(in: &cancellables)

        // Enqueue 30 tracks (> 24 legacy cap) including 1 transient failure track.
        var tracks: [CatalogTrack] = (0..<29).map { idx in
            CatalogTrack(
                id: "track-\(idx)",
                title: "Song \(idx)",
                artist: "",
                album: "",
                durationMs: 180_000,
                artworkUri: nil,
                playbackUri: "file:///music/\(idx).mp3",
                isLocal: true
            )
        }
        tracks.append(CatalogTrack(
            id: "track-transient",
            title: "Flaky Song",
            artist: "",
            album: "",
            durationMs: 180_000,
            artworkUri: nil,
            playbackUri: "file:///music/flaky.mp3",
            isLocal: true
        ))

        queue.enqueue(tracks: tracks, currentId: "track-0", visibleIds: ["track-1", "track-2"])

        // Mid-flight prioritize tail tracks — MUST NOT cancel any in-flight workers!
        try? await Task.sleep(nanoseconds: 15_000_000)
        queue.prioritize(trackIds: ["track-28", "track-27"])

        // Wait for queue completion (bounded 5s timeout).
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if case .completed = queue.currentStatus { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(tracker.cancellations, 0, "prioritize(trackIds:) must NEVER cancel in-flight workers")
        XCTAssertLessThanOrEqual(tracker.peakConcurrency, MetadataEnrichmentQueue.maxConcurrentWorkers)
        XCTAssertGreaterThan(tracker.peakConcurrency, 1)
        XCTAssertEqual(streamedIds.count, 29, "All 29 non-transient tracks (>24 cap) must complete and stream patches")
        XCTAssertEqual(retryCoordinator.state(for: "track-transient"), .transientPending, "Transient failure must NOT be permanently skipped")
        queue.stop()
        _ = cancellables
    }
}

private final class EnrichmentConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var peak = 0
    private var cancelledCount = 0

    func enter(_ id: String) {
        lock.lock()
        active += 1
        if active > peak { peak = active }
        lock.unlock()
    }

    func leave(_ id: String) {
        lock.lock()
        active = max(0, active - 1)
        lock.unlock()
    }

    func recordCancellation(_ id: String) {
        lock.lock()
        cancelledCount += 1
        lock.unlock()
    }

    var peakConcurrency: Int { lock.lock(); defer { lock.unlock() }; return peak }
    var cancellations: Int { lock.lock(); defer { lock.unlock() }; return cancelledCount }
}

private final class LockedStringArray: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ value: String) { lock.lock(); items.append(value); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
}

private final class TestLockedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    init(initial: Int64) { self.current = initial }
    var now: Int64 { lock.lock(); defer { lock.unlock() }; return current }
    func advance(by delta: Int64) { lock.lock(); current += delta; lock.unlock() }
}
