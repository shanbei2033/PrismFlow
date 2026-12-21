import Combine
import Foundation
import XCTest
@testable import PrismFlow

// MARK: - Deterministic Mock URLProtocol for AudioCacheManager Streaming Precache Tests

private final class MockAudioDownloadProtocol: URLProtocol, @unchecked Sendable {
    struct StubResponse: Sendable {
        let statusCode: Int
        let headers: [String: String]
        let body: Data
        let declaredContentLength: Int64?
    }

    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var stubs: [String: StubResponse] = [:]
        var requestCounts: [String: Int] = [:]
    }

    private static let registry = Registry()

    static func register(url: URL, response: StubResponse) {
        registry.lock.lock()
        registry.stubs[url.absoluteString] = response
        registry.requestCounts[url.absoluteString] = 0
        registry.lock.unlock()
    }

    static func requestCount(for url: URL) -> Int {
        registry.lock.lock()
        defer { registry.lock.unlock() }
        return registry.requestCounts[url.absoluteString] ?? 0
    }

    static func reset() {
        registry.lock.lock()
        registry.stubs.removeAll()
        registry.requestCounts.removeAll()
        registry.lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.registry.lock.lock()
        let stub = Self.registry.stubs[url.absoluteString]
        Self.registry.requestCounts[url.absoluteString, default: 0] += 1
        Self.registry.lock.unlock()

        guard let stub else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        var headers = stub.headers
        if let declared = stub.declaredContentLength {
            headers["Content-Length"] = "\(declared)"
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

// MARK: - Round 9 Audio Cache, Cache-First Replay & 120Hz Core Perf Tests

final class Round9AudioCacheAndPerfTests: XCTestCase {

    private var tempDir: URL!
    private var cancellables: Set<AnyCancellable> = []

    override func setUpWithError() throws {
        MockAudioDownloadProtocol.reset()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowRound9Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        cancellables.removeAll()
        MockAudioDownloadProtocol.reset()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.protocolClasses = [MockAudioDownloadProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeValidMp3Payload(byteCount: Int) -> Data {
        var data = Data("ID3".utf8)
        data.append(contentsOf: [0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        if byteCount > data.count {
            data.append(Data(repeating: 0xAA, count: byteCount - data.count))
        }
        return data
    }

    func testAudioCacheDualKeyLookupEvictAndLiveUsagePublisher() throws {
        let cacheDir = tempDir.appendingPathComponent("dual-key-cache", isDirectory: true)
        let cache = AudioCacheManager(directory: cacheDir, limitBytes: AudioCacheManager.minimumLimitBytes)

        var emittedUsage: [Int64] = []
        cache.usageBytesPublisher.sink { emittedUsage.append($0) }.store(in: &cancellables)

        // Track keys are immutable across provider shifts and scoped by qualityTag (incl. VIP state)
        let key320 = AudioCacheManager.trackCacheKey(trackId: "netease:65528", qualityTag: "320k")
        let keyVip = AudioCacheManager.trackCacheKey(trackId: "netease:65528", qualityTag: "320k-vip")
        XCTAssertEqual(key320, AudioCacheManager.trackCacheKey(trackId: "  NETEASE:65528 ", qualityTag: "320K"))
        XCTAssertNotEqual(key320, keyVip)

        // Store file under logical track key
        let tempFile = tempDir.appendingPathComponent("incoming.mp3")
        let bytes = makeValidMp3Payload(byteCount: 64_000)
        try bytes.write(to: tempFile)
        let stored = try cache.storeFile(at: tempFile, forKey: keyVip, fileExtension: "mp3")
        XCTAssertEqual(stored.pathExtension, "mp3")
        XCTAssertEqual(cache.currentUsageBytes(), 64_000)
        XCTAssertEqual(emittedUsage.last, 64_000)

        // Lookup hits via trackKey even when signed CDN URL rotated!
        let rotatedURL = URL(string: "https://m701.music.126.net/rotated-token-999/song.mp3?e=1999999")!
        let hit = cache.cachedEntry(for: rotatedURL, trackKey: keyVip)
        XCTAssertEqual(hit?.key, keyVip)
        XCTAssertEqual(hit?.url, stored)

        // Evict respects active lease and publishes 0 bytes immediately while deferring disk unlink until release
        cache.acquireLease(forKey: keyVip)
        cache.evict(key: keyVip)
        XCTAssertNil(cache.cachedEntry(forKey: keyVip))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
        XCTAssertEqual(cache.currentUsageBytes(), 0)
        XCTAssertEqual(emittedUsage.last, 0)

        cache.releaseLease(forKey: keyVip)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.path))
    }

    func testAudioCacheSecurityTrialSizeAndResponseValidationPolicies() {
        // SSRF & protocol guards
        XCTAssertTrue(AudioCacheManager.canCache(url: URL(string: "https://m701.music.126.net/track.mp3")!))
        XCTAssertTrue(AudioCacheManager.canCache(url: URL(string: "http://sycdn.kuwo.cn/track.mp3")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "http://localhost/track.mp3")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "http://127.0.0.1/track.mp3")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "http://10.0.0.5/track.mp3")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "http://192.168.1.10/track.mp3")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "http://172.16.0.9/track.mp3")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "http://169.254.169.254/latest")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "https://user:pass@cdn.example.com/a.mp3")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "https://cdn.example.com/stream.m3u8")!))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "https://cdn.example.com/a.mp3")!, headers: ["Cookie": "MUSIC_U=secret"]))
        XCTAssertFalse(AudioCacheManager.canCache(url: URL(string: "https://cdn.example.com/a.mp3")!, headers: ["Authorization": "Bearer abc"]))

        // Signed China CDN response rules
        XCTAssertTrue(AudioCacheManager.responseAllowsAudioCaching(headers: ["Cache-Control": "no-cache, max-age=0", "Content-Type": "audio/mpeg"]))
        XCTAssertFalse(AudioCacheManager.responseAllowsAudioCaching(headers: ["Cache-Control": "private, no-store", "Content-Type": "audio/mpeg"]))
        XCTAssertFalse(AudioCacheManager.responseAllowsAudioCaching(headers: ["Content-Type": "text/html; charset=utf-8"]))
        XCTAssertFalse(AudioCacheManager.responseAllowsAudioCaching(headers: ["Content-Type": "application/json"]))

        // 30s VIP trial blocking (including 1.2 MB 320 kbps trials on 4-minute tracks!)
        XCTAssertFalse(AudioCacheManager.isValidCachedAudioSize(10_000, expectedDurationMs: 0))
        XCTAssertFalse(AudioCacheManager.isValidCachedAudioSize(480_000, expectedDurationMs: 0))
        XCTAssertFalse(AudioCacheManager.isValidCachedAudioSize(1_200_000, expectedDurationMs: 240_000))
        XCTAssertTrue(AudioCacheManager.isValidCachedAudioSize(2_400_000, expectedDurationMs: 240_000))
        XCTAssertTrue(AudioCacheManager.isValidCachedAudioSize(200_000, expectedDurationMs: 40_000))
    }

    func testAudioCachePrecacheRejectsBadResponsesAndStoresValidMp3() async throws {
        let cacheDir = tempDir.appendingPathComponent("precache-stream", isDirectory: true)
        let cache = AudioCacheManager(
            directory: cacheDir,
            limitBytes: AudioCacheManager.minimumLimitBytes,
            urlSession: makeMockSession()
        )

        // 1. HTTP 206 Partial Content rejected
        let url206 = URL(string: "https://cdn.example.com/partial.mp3")!
        MockAudioDownloadProtocol.register(
            url: url206,
            response: .init(statusCode: 206, headers: ["Content-Type": "audio/mpeg"], body: makeValidMp3Payload(byteCount: 600_000), declaredContentLength: 600_000)
        )
        let res206 = await cache.precache(url: url206, expectedDurationMs: 0)
        XCTAssertNil(res206)

        // 2. HTTP 200 HTML soft-error rejected
        let urlHtml = URL(string: "https://cdn.example.com/forbidden.mp3")!
        MockAudioDownloadProtocol.register(
            url: urlHtml,
            response: .init(statusCode: 200, headers: ["Content-Type": "text/html"], body: Data(repeating: 0x3C, count: 600_000), declaredContentLength: 600_000)
        )
        let resHtml = await cache.precache(url: urlHtml, expectedDurationMs: 0)
        XCTAssertNil(resHtml)

        // 3. HTTP 200 JSON masquerading as application/octet-stream rejected by magic-byte sniff
        let urlJson = URL(string: "https://cdn.example.com/json.mp3")!
        let fakeJson = Data(("{\"code\":403}" + String(repeating: " ", count: 600_000)).utf8)
        MockAudioDownloadProtocol.register(
            url: urlJson,
            response: .init(statusCode: 200, headers: ["Content-Type": "application/octet-stream"], body: fakeJson, declaredContentLength: Int64(fakeJson.count))
        )
        let resJson = await cache.precache(url: urlJson, expectedDurationMs: 0)
        XCTAssertNil(resJson)

        // 4. Truncated transfer (actual < Content-Length) rejected
        let urlTrunc = URL(string: "https://cdn.example.com/trunc.mp3")!
        MockAudioDownloadProtocol.register(
            url: urlTrunc,
            response: .init(statusCode: 200, headers: ["Content-Type": "audio/mpeg"], body: makeValidMp3Payload(byteCount: 600_000), declaredContentLength: 1_000_000)
        )
        let resTrunc = await cache.precache(url: urlTrunc, expectedDurationMs: 0)
        XCTAssertNil(resTrunc)

        // 5. 30s VIP trial clip (~600 KB on 240s track) rejected
        let urlTrial = URL(string: "https://cdn.example.com/trial.mp3")!
        MockAudioDownloadProtocol.register(
            url: urlTrial,
            response: .init(statusCode: 200, headers: ["Content-Type": "audio/mpeg"], body: makeValidMp3Payload(byteCount: 600_000), declaredContentLength: 600_000)
        )
        let resTrial = await cache.precache(url: urlTrial, expectedDurationMs: 240_000)
        XCTAssertNil(resTrial)
        XCTAssertEqual(cache.currentUsageBytes(), 0)

        // 6. Valid full MP3 (2.2 MB for 240s track) stored cleanly under logical trackKey
        let urlValid = URL(string: "https://cdn.example.com/full-song?id=123")!
        let fullPayload = makeValidMp3Payload(byteCount: 2_200_000)
        MockAudioDownloadProtocol.register(
            url: urlValid,
            response: .init(statusCode: 200, headers: ["Content-Type": "audio/mpeg", "Cache-Control": "max-age=0"], body: fullPayload, declaredContentLength: Int64(fullPayload.count))
        )
        let logicalKey = AudioCacheManager.trackCacheKey(trackId: "netease:123", qualityTag: "320k")
        let storedOpt = await cache.precache(url: urlValid, trackKey: logicalKey, expectedDurationMs: 240_000)
        let stored = try XCTUnwrap(storedOpt)
        XCTAssertEqual(stored.pathExtension, "mp3")
        XCTAssertEqual(cache.currentUsageBytes(), 2_200_000)
        XCTAssertEqual(cache.cachedEntry(forKey: logicalKey)?.url, stored)

        // Second precache call hits disk immediately without hitting network
        let cachedAgain = await cache.precache(url: urlValid, trackKey: logicalKey, expectedDurationMs: 240_000)
        XCTAssertEqual(cachedAgain, stored)
        XCTAssertEqual(MockAudioDownloadProtocol.requestCount(for: urlValid), 1)

        // 7. isOnlineAllowed == false blocks precache cleanly
        cache.isOnlineAllowed = { false }
        let urlBlocked = URL(string: "https://cdn.example.com/offline-blocked.mp3")!
        MockAudioDownloadProtocol.register(
            url: urlBlocked,
            response: .init(statusCode: 200, headers: ["Content-Type": "audio/mpeg"], body: fullPayload, declaredContentLength: Int64(fullPayload.count))
        )
        let resBlocked = await cache.precache(url: urlBlocked, expectedDurationMs: 240_000)
        XCTAssertNil(resBlocked)
        XCTAssertEqual(MockAudioDownloadProtocol.requestCount(for: urlBlocked), 0)
    }

    @MainActor
    func testPlaybackEngineCacheFirstBeforeVirtualOnlineResolutionPlaysOfflineInZeroMs() throws {
        let cacheDir = tempDir.appendingPathComponent("engine-cache-first", isDirectory: true)
        let cache = AudioCacheManager(directory: cacheDir, limitBytes: AudioCacheManager.minimumLimitBytes)

        let trackId = "netease:65528"
        let qualityTag = "320k-vip"
        let key = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: qualityTag)
        let tempMp3 = tempDir.appendingPathComponent("cached_shinian.mp3")
        try makeValidMp3Payload(byteCount: 64_000).write(to: tempMp3)
        _ = try cache.storeFile(at: tempMp3, forKey: key, fileExtension: "mp3")

        let resolverHits = CallCounter()
        let engine = PlaybackEngine(
            queueManager: PlaybackQueueManager(storageDirectory: tempDir),
            audioCache: cache,
            onlineStreamResolver: { _ in
                resolverHits.increment()
                return nil
            }
        )
        engine.cacheQualityTag = qualityTag

        let virtualCatalog = CatalogTrack(
            id: trackId,
            title: "十年",
            artist: "陈奕迅",
            album: "黑白灰",
            durationMs: 205_000,
            playbackUri: nil,
            provider: "netease",
            providerTrackId: "65528",
            isLocal: false
        )
        let virtualTrack = try XCTUnwrap(PlaybackTrack(catalogTrack: virtualCatalog))
        XCTAssertTrue(virtualTrack.isVirtualOnlineURI)

        engine.playQueue([virtualTrack], startIndex: 0, autoPlay: false)
        // Must hit local disk cache immediately WITHOUT invoking network onlineStreamResolver!
        XCTAssertFalse(engine.state.isBuffering)
        XCTAssertNil(engine.state.error)
        XCTAssertEqual(engine.state.currentTrack?.id, trackId)
        XCTAssertEqual(resolverHits.syncValue, 0)
    }

    func testCoalescedOffMainStoresAndFastPathArtworkCacheResolve() throws {
        // 1. Burst auto-enrichment writes in MetadataOverridesStore flush deterministically on reload
        let ovStore = MetadataOverridesStore(storageDirectory: tempDir)
        for i in 0..<25 {
            ovStore.setAutoEnrichedMetadata(
                trackId: "track-\(i)",
                patch: TrackMetadataPatch(title: "Title \(i)", artist: "Artist \(i)", album: "Album \(i)")
            )
        }
        let reloadedOv = MetadataOverridesStore(storageDirectory: tempDir)
        XCTAssertEqual(reloadedOv.override(for: "track-0")?.artist, "Artist 0")
        XCTAssertEqual(reloadedOv.override(for: "track-24")?.artist, "Artist 24")

        // 2. CollectionsStore off-main coalesced writes flush deterministically on reload
        let colStore = CollectionsStore(storageDirectory: tempDir)
        for i in 0..<10 {
            colStore.recordRecent(CatalogTrack(id: "rec-\(i)", title: "Song \(i)"))
        }
        XCTAssertTrue(colStore.toggleFavorite("fav-1"))
        let reloadedCol = CollectionsStore(storageDirectory: tempDir)
        XCTAssertTrue(reloadedCol.isFavorite("fav-1"))
        XCTAssertEqual(reloadedCol.recentTracks.first?.id, "rec-9")

        // 3. LocalCatalogRepository fast-paths ArtworkCache & RemoteCovers + SandboxPathRebaser rebases RemoteCovers
        let storageDir = tempDir.appendingPathComponent("PrismFlowStorage", isDirectory: true)
        let cacheDir = tempDir.appendingPathComponent("PrismFlowCaches", isDirectory: true)
        let portraitDir = storageDir.appendingPathComponent("ArtworkCache", isDirectory: true)
        let remoteCoversDir = storageDir.appendingPathComponent("RemoteCovers", isDirectory: true)
        try FileManager.default.createDirectory(at: portraitDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteCoversDir, withIntermediateDirectories: true)

        let portraitFile = portraitDir.appendingPathComponent("eason.jpg")
        let remoteCoverFile = remoteCoversDir.appendingPathComponent("abc123.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: portraitFile)
        try Data([0xFF, 0xD8, 0xFF, 0xE0]).write(to: remoteCoverFile)

        let repo = LocalCatalogRepository(storageDirectory: storageDir, cacheDirectory: cacheDir)
        let resolvedPortrait = repo.resolveAccessibleURL(for: portraitFile)
        XCTAssertEqual(resolvedPortrait.url, portraitFile)
        XCTAssertTrue(resolvedPortrait.scopedRoots.isEmpty)

        let oldRemoteCoverURI = "file:///var/mobile/Containers/Data/Application/OLD-UUID-9999/Library/Application%20Support/PrismFlow/RemoteCovers/abc123.jpg"
        let rebased = SandboxPathRebaser.rebaseManagedFileURI(oldRemoteCoverURI, storageDirectory: storageDir)
        XCTAssertEqual(rebased, remoteCoverFile.absoluteString)
    }
}

private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0
    var syncValue: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
