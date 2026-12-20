import XCTest
import CoreGraphics
import ImageIO
@testable import PrismFlow

final class ArtistPortraitRepositoryTests: XCTestCase {

    func testOrderedPortraitSourcesForCNAndNonASCII() {
        XCTAssertEqual(orderedPortraitSources(key: "周杰伦", country: "US"), [.netEase, .qqMusic, .deezer])
        XCTAssertEqual(orderedPortraitSources(key: "avicii", country: "CN"), [.netEase, .qqMusic, .deezer])
        XCTAssertEqual(orderedPortraitSources(key: "avicii", country: "US"), [.deezer, .netEase, .qqMusic])
    }

    func testPortraitUrlPlaceholderFilteringAndQQUpgrade() {
        // NetEase default placeholders rejected
        XCTAssertNil(portraitUrl("https://p1.music.126.net/abc/18686200114669622.jpg", source: .netEase))
        XCTAssertNil(portraitUrl("https://p2.music.126.net/xyz/5639395138885805.jpg", source: .netEase))
        // Valid NetEase portrait upgraded to HTTPS + param=480y480
        XCTAssertEqual(
            portraitUrl("http://p1.music.126.net/abc/999999999.jpg", source: .netEase),
            "https://p1.music.126.net/abc/999999999.jpg?param=480y480"
        )

        // Deezer empty MD5 placeholder rejected
        XCTAssertNil(portraitUrl("https://e-cdns-images.dzcdn.net/images/artist/d41d8cd98f00b204e9800998ecf8427e/500x500.jpg", source: .deezer))
        XCTAssertNotNil(portraitUrl("https://e-cdns-images.dzcdn.net/images/artist/1234567890abcdef/500x500.jpg", source: .deezer))

        // QQ Music _0.jpg rejected and valid pic upgraded to T001R500x500M000
        XCTAssertNil(portraitUrl("https://y.gtimg.cn/music/photo_new/T001R150x150M0000025NhlN2yWrP4_0.jpg", source: .qqMusic))
        XCTAssertEqual(
            portraitUrl("http://y.gtimg.cn/music/photo_new/T001R150x150M0000025NhlN2yWrP4_8.jpg", source: .qqMusic),
            "https://y.gtimg.cn/music/photo_new/T001R500x500M0000025NhlN2yWrP4_8.jpg"
        )
        // Strict host/path whitelist on QQ
        XCTAssertNil(portraitUrl("https://evil.example.com/music/photo_new/T001R150x150M000abc_5.jpg", source: .qqMusic))
        XCTAssertNil(portraitUrl("https://y.gtimg.cn/other/path/abc_5.jpg", source: .qqMusic))
    }

    func testQQSmartboxRejectsMismatchedMidAndZeroPlaceholder() {
        let json: [String: Any] = [
            "code": 0,
            "data": [
                "singer": [
                    "itemlist": [
                        [
                            "id": "1",
                            "mid": "0025NhlN2yWrP4",
                            "name": "周杰伦",
                            "pic": "https://y.gtimg.cn/music/photo_new/T001R150x150M000WRONGMID_9.jpg"
                        ],
                        [
                            "id": "2",
                            "mid": "0025NhlN2yWrP4",
                            "name": "周杰伦",
                            "pic": "https://y.gtimg.cn/music/photo_new/T001R150x150M0000025NhlN2yWrP4_0.jpg"
                        ],
                        [
                            "id": "3",
                            "mid": "0025NhlN2yWrP4",
                            "name": "周杰伦",
                            "pic": "https://y.gtimg.cn/music/photo_new/T001R150x150M0000025NhlN2yWrP4_12.jpg"
                        ]
                    ]
                ]
            ]
        ]

        let urls = extractArtistPortraits(json: json, normalizedArtist: "周杰倫", source: .qqMusic, manual: false)
        XCTAssertEqual(urls, ["https://y.gtimg.cn/music/photo_new/T001R500x500M0000025NhlN2yWrP4_12.jpg"])
    }

    func testNetEaseAntiSpamAliasGuardAndWeightedDominance() {
        // Marketing spam account stuffing >4 celebrity names into alias with mvSize == 0 must be rejected.
        let spamJson: [String: Any] = [
            "code": 200,
            "result": [
                "artists": [
                    [
                        "id": 999,
                        "name": "热歌推荐号",
                        "albumSize": 10,
                        "mvSize": 0,
                        "alias": ["周杰伦", "林俊杰", "陈奕迅", "邓紫棋", "薛之谦"],
                        "picUrl": "https://p1.music.126.net/spam/123456.jpg"
                    ]
                ]
            ]
        ]
        let spamUrls = extractArtistPortraits(json: spamJson, normalizedArtist: "周杰伦", source: .netEase, manual: false)
        XCTAssertEqual(spamUrls, [])

        // Real dominant artist (>=4x prominence) wins over small duplicate account.
        let dominantJson: [String: Any] = [
            "code": 200,
            "result": [
                "artists": [
                    [
                        "id": 1,
                        "name": "Jay Chou",
                        "albumSize": 1,
                        "mvSize": 0,
                        "picUrl": "https://p1.music.126.net/squatter/111.jpg"
                    ],
                    [
                        "id": 6452,
                        "name": "周杰伦",
                        "trans": "Jay Chou",
                        "albumSize": 45,
                        "mvSize": 120,
                        "picUrl": "https://p1.music.126.net/official/6452.jpg"
                    ]
                ]
            ]
        ]
        let resolved = extractArtistPortraits(json: dominantJson, normalizedArtist: "Jay Chou", source: .netEase, manual: false)
        XCTAssertEqual(resolved, ["https://p1.music.126.net/official/6452.jpg?param=480y480"])
    }

    func testAutoCacheClearPreservesManualPortrait() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("prismflow-art-test-\(UUID().uuidString)")
        let cacheManager = ArtworkCacheManager(
            cachesBase: tempRoot.appendingPathComponent("caches"),
            supportBase: tempRoot.appendingPathComponent("support")
        )
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Create a valid 64x64 JPEG image in memory using CoreGraphics
        let jpegData = makeTestJPEG(width: 64, height: 64)
        let autoFile = cacheManager.autoPortraitFileURL(artistKey: "avicii")
        XCTAssertNotNil(cacheManager.storeAutoPortrait(data: jpegData, to: autoFile))
        let manualURI = try cacheManager.storeManualPortrait(data: jpegData, artistKey: "coldplay")

        XCTAssertNotNil(cacheManager.autoPortraitURI(artistKey: "avicii"))
        XCTAssertEqual(cacheManager.manualPortraitURI(artistKey: "coldplay"), manualURI)

        cacheManager.clearAllAutoCachesKeepingManual()

        XCTAssertNil(cacheManager.autoPortraitURI(artistKey: "avicii"))
        XCTAssertEqual(cacheManager.manualPortraitURI(artistKey: "coldplay"), manualURI)
    }

    func testZeroFlashSynchronousPortraitIndexSurvivesColdRestart() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("prismflow-sync-portrait-\(UUID().uuidString)")
        let cachesDir = tempRoot.appendingPathComponent("caches")
        let supportDir = tempRoot.appendingPathComponent("support")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let jpegData = makeTestJPEG(width: 64, height: 64)
        let firstCache = ArtworkCacheManager(cachesBase: cachesDir, supportBase: supportDir)
        let autoFile = firstCache.autoPortraitFileURL(artistKey: artistPortraitKey("周杰伦"))
        XCTAssertNotNil(firstCache.storeAutoPortrait(data: jpegData, to: autoFile))
        let manualURI = try firstCache.storeManualPortrait(data: jpegData, artistKey: artistPortraitKey("Coldplay"))

        // Simulate cold app restart with brand-new ArtworkCacheManager & ArtistPortraitRepository instances.
        let coldCache = ArtworkCacheManager(cachesBase: cachesDir, supportBase: supportDir)
        let coldRepo = ArtistPortraitRepository(artworkCache: coldCache)

        XCTAssertEqual(coldRepo.cachedPortraitURLSync(for: "周杰伦")?.absoluteString, autoFile.absoluteString)
        XCTAssertEqual(coldRepo.cachedPortraitURLSync(for: "Coldplay")?.absoluteString, manualURI)

        let preloaded = coldRepo.preloadCachedPortraits(for: ["周杰伦", "Coldplay", "Unknown Artist"])
        XCTAssertEqual(preloaded.count, 2)
        XCTAssertEqual(preloaded["周杰伦"]?.absoluteString, autoFile.absoluteString)
        XCTAssertEqual(preloaded["Coldplay"]?.absoluteString, manualURI)

        // Clearing auto cache must clear auto entry from sync index while preserving manual entry.
        coldCache.clearAutoPortraitCache()
        XCTAssertNil(coldRepo.cachedPortraitURLSync(for: "周杰伦"))
        XCTAssertEqual(coldRepo.cachedPortraitURLSync(for: "Coldplay")?.absoluteString, manualURI)
    }

    func testSizedArtworkURLAndOverseasDeezerShortTimeout() async {
        // NetEase thumbnail vs Full Play sizing
        XCTAssertEqual(
            sizedArtworkURL("https://p1.music.126.net/abc/123.jpg", targetPixels: 200),
            "https://p1.music.126.net/abc/123.jpg?param=300y300"
        )
        XCTAssertEqual(
            sizedArtworkURL("https://p1.music.126.net/abc/123.jpg?param=480y480", targetPixels: 1024),
            "https://p1.music.126.net/abc/123.jpg?param=800y800"
        )
        XCTAssertNotNil(allowedMetadataUrl("https://p1.music.126.net/abc/123.jpg?param=800y800", image: true))

        // QQ Music album & portrait sizing
        XCTAssertEqual(
            sizedArtworkURL("https://y.gtimg.cn/music/photo_new/T002R500x500M000abc.jpg", targetPixels: 240),
            "https://y.gtimg.cn/music/photo_new/T002R300x300M000abc.jpg"
        )
        XCTAssertEqual(
            sizedArtworkURL("https://y.gtimg.cn/music/photo_new/T001R500x500M000abc.jpg", targetPixels: 800),
            "https://y.gtimg.cn/music/photo_new/T001R800x800M000abc.jpg"
        )

        // Apple mzstatic sizing
        XCTAssertEqual(
            sizedArtworkURL("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/1200x1200bb.jpg", targetPixels: 180),
            "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/300x300bb.jpg"
        )
        XCTAssertEqual(
            sizedArtworkURL("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/100x100bb.jpg", targetPixels: 900),
            "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/800x800bb.jpg"
        )

        // Deezer portrait timeout capped <= 2.5s (never stalls 8s) and trips circuit breaker after 1 failure
        XCTAssertLessThanOrEqual(ArtistPortraitRepository.portraitTimeoutBudget(for: .deezer).totalMillis, 2_500)
        let breaker = HostCircuitBreaker()
        await breaker.recordTransientFailure(host: "api.deezer.com")
        let deezerDegraded = await breaker.isDegraded(host: "api.deezer.com")
        XCTAssertTrue(deezerDegraded)
        // China-fast NetEase requires >= 2 consecutive failures before tripping
        await breaker.recordTransientFailure(host: "music.163.com")
        let neDegraded = await breaker.isDegraded(host: "music.163.com")
        XCTAssertFalse(neDegraded)
    }

    private func makeTestJPEG(width: Int, height: Int) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        let mutable = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutable, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }
}
