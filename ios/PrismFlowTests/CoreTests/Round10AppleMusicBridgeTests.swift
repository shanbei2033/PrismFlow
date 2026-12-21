import Combine
import Foundation
import XCTest
@testable import PrismFlow

// MARK: - Deterministic Mock Apple Music Transport (Zero Real Music Daemon Dependency)

private final class MockAppleMusicTransport: AppleMusicTransportProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _authStatus: AppleMusicAuthorizationStatus = .authorized
    private var _requestAuthResult: AppleMusicAuthorizationStatus = .authorized
    private var _prepareOutcome: AppleMusicPrepareOutcome = .ready(durationMs: 215_000)
    private var _prepareDelayNs: UInt64 = 0
    private var _snapshot: SystemAppleMusicSnapshot?
    private var _onChange: (@Sendable () -> Void)?

    private var _enqueueCalls: [(storeId: String?, title: String)] = []
    private var _playCount: Int = 0
    private var _pauseCount: Int = 0
    private var _pauseIfPlayingCount: Int = 0
    private var _seekTargets: [Double] = []
    private var _skipNextCount: Int = 0
    private var _skipPrevCount: Int = 0
    private var _beginNotifCount: Int = 0
    private var _endNotifCount: Int = 0

    func configure(
        authStatus: AppleMusicAuthorizationStatus? = nil,
        requestAuthResult: AppleMusicAuthorizationStatus? = nil,
        prepareOutcome: AppleMusicPrepareOutcome? = nil,
        prepareDelayNs: UInt64? = nil,
        snapshot: SystemAppleMusicSnapshot?? = nil
    ) {
        lock.lock()
        if let authStatus { _authStatus = authStatus }
        if let requestAuthResult { _requestAuthResult = requestAuthResult }
        if let prepareOutcome { _prepareOutcome = prepareOutcome }
        if let prepareDelayNs { _prepareDelayNs = prepareDelayNs }
        if let snapshot { _snapshot = snapshot }
        lock.unlock()
    }

    func emitChangeNotification() {
        lock.lock()
        let cb = _onChange
        lock.unlock()
        cb?()
    }

    func stats() -> (
        enqueues: [(storeId: String?, title: String)],
        plays: Int,
        pauses: Int,
        pausesIfPlaying: Int,
        seeks: [Double],
        skipNexts: Int,
        skipPrevs: Int,
        begins: Int,
        ends: Int
    ) {
        lock.lock()
        defer { lock.unlock() }
        return (
            _enqueueCalls,
            _playCount,
            _pauseCount,
            _pauseIfPlayingCount,
            _seekTargets,
            _skipNextCount,
            _skipPrevCount,
            _beginNotifCount,
            _endNotifCount
        )
    }

    private func readPrepareConfig() -> (AppleMusicPrepareOutcome, UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (_prepareOutcome, _prepareDelayNs)
    }

    private func recordEnqueue(storeId: String?, title: String) {
        lock.lock()
        _enqueueCalls.append((storeId, title))
        lock.unlock()
    }

    private func readCurrentSnapshot(fetchArtwork: Bool) -> SystemAppleMusicSnapshot? {
        lock.lock()
        let snap = _snapshot
        lock.unlock()
        guard let snap else { return nil }
        if fetchArtwork { return snap }
        return SystemAppleMusicSnapshot(
            hasSession: snap.hasSession,
            isPlaying: snap.isPlaying,
            playbackState: snap.playbackState,
            identity: snap.identity,
            persistentID: snap.persistentID,
            storeID: snap.storeID,
            title: snap.title,
            artist: snap.artist,
            album: snap.album,
            positionMs: snap.positionMs,
            durationMs: snap.durationMs,
            artworkData: nil
        )
    }

    func authorizationStatus() -> AppleMusicAuthorizationStatus {
        lock.lock()
        defer { lock.unlock() }
        return _authStatus
    }

    func requestAuthorization() async -> AppleMusicAuthorizationStatus {
        let next = readRequestAuthResult()
        applyAuthStatus(next)
        return next
    }

    private func readRequestAuthResult() -> AppleMusicAuthorizationStatus {
        lock.lock()
        defer { lock.unlock() }
        return _requestAuthResult
    }

    private func applyAuthStatus(_ status: AppleMusicAuthorizationStatus) {
        lock.lock()
        _authStatus = status
        lock.unlock()
    }

    func enqueueAndPrepare(
        storeId: String?,
        persistentId: String?,
        title: String,
        artist: String
    ) async -> AppleMusicPrepareOutcome {
        recordEnqueue(storeId: storeId, title: title)
        let (outcome, delayNs) = readPrepareConfig()
        if delayNs > 0 {
            try? await Task.sleep(nanoseconds: delayNs)
        }
        return outcome
    }

    func play() {
        lock.lock()
        _playCount += 1
        lock.unlock()
    }

    func pause() {
        lock.lock()
        _pauseCount += 1
        lock.unlock()
    }

    func pauseIfPlaying() {
        lock.lock()
        _pauseIfPlayingCount += 1
        lock.unlock()
    }

    func seek(toSeconds seconds: Double) {
        lock.lock()
        _seekTargets.append(seconds)
        lock.unlock()
    }

    func skipNext() {
        lock.lock()
        _skipNextCount += 1
        lock.unlock()
    }

    func skipPrevious() {
        lock.lock()
        _skipPrevCount += 1
        lock.unlock()
    }

    func readSnapshot(fetchArtwork: Bool) async -> SystemAppleMusicSnapshot? {
        readCurrentSnapshot(fetchArtwork: fetchArtwork)
    }

    func beginNotifications(onChange: @escaping @Sendable () -> Void) {
        lock.lock()
        _beginNotifCount += 1
        _onChange = onChange
        lock.unlock()
    }

    func endNotifications() {
        lock.lock()
        _endNotifCount += 1
        _onChange = nil
        lock.unlock()
    }
}

// MARK: - Round 10 Apple Music System Playback & Companion Linkage Tests

final class Round10AppleMusicBridgeTests: XCTestCase {
    private var tempDir: URL!
    private var cancellables: Set<AnyCancellable> = []

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowRound10Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        cancellables.removeAll()
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testAppleMusicSettingsPersistenceAndBackwardCompatibleDecode() throws {
        let suiteName = "io.prismflow.tests.round10.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Both Apple Music flags default to false (opt-in, never surprise-prompting TCC)
        let store = AppSettingsStore(userDefaults: defaults)
        XCTAssertFalse(store.settings.appleMusicSourceEnabled)
        XCTAssertFalse(store.settings.appleMusicCompanionSyncEnabled)

        // 2. Round-trip persistence
        store.update { s in
            s.appleMusicSourceEnabled = true
            s.appleMusicCompanionSyncEnabled = true
        }
        let reloaded = AppSettingsStore(userDefaults: defaults)
        XCTAssertTrue(reloaded.settings.appleMusicSourceEnabled)
        XCTAssertTrue(reloaded.settings.appleMusicCompanionSyncEnabled)

        // 3. Legacy JSON lacking Apple Music keys decodes cleanly with false defaults
        let legacyJSON = Data("""
        {
          "themeMode": "dark",
          "liquidGlassEnabled": true,
          "onlineMaterialsEnabled": true
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertFalse(decoded.appleMusicSourceEnabled)
        XCTAssertFalse(decoded.appleMusicCompanionSyncEnabled)
    }

    func testAppleMusicURIParsingAudioCacheExclusionAndSnapshotExclusion() {
        let uri = PlaybackTrack.appleMusicURI(storeId: "1440935467")
        XCTAssertEqual(uri, "applemusic://track/1440935467")

        let amTrack = PlaybackTrack(
            id: "am:1",
            title: "晴天",
            artist: "周杰伦",
            uri: uri,
            durationMs: 269_000,
            isLocal: false,
            provider: AppleMusicConstants.providerId,
            providerTrackId: "1440935467"
        )
        XCTAssertTrue(amTrack.isAppleMusicURI)
        XCTAssertEqual(amTrack.appleMusicStoreID, "1440935467")

        // Also tolerates "applemusic" and "itunes" provider aliases with numeric providerTrackId
        let aliasTrack = PlaybackTrack(
            id: "am:2",
            title: "稻香",
            artist: "周杰伦",
            uri: "online://applemusic/987654",
            isLocal: false,
            provider: "applemusic",
            providerTrackId: "987654"
        )
        XCTAssertFalse(aliasTrack.isAppleMusicURI)
        XCTAssertEqual(aliasTrack.appleMusicStoreID, "987654")

        // Companion URI must NOT leak persistentID into appleMusicStoreID!
        let companionTrack = PlaybackTrack(
            id: "apple_music:999",
            title: "Companion Song",
            uri: "applemusic://companion/18446744073709551",
            isLocal: false,
            provider: AppleMusicConstants.providerId,
            providerTrackId: nil
        )
        XCTAssertTrue(companionTrack.isAppleMusicURI)
        XCTAssertNil(companionTrack.appleMusicStoreID)
        XCTAssertEqual(companionTrack.appleMusicPersistentID, "18446744073709551")

        // AudioCacheManager strictly excludes applemusic:// URIs
        let parsedURL = URL(string: uri)!
        XCTAssertFalse(AudioCacheManager.canCache(url: parsedURL))

        // PlaybackQueueManager.makeLocalSnapshot strictly excludes applemusic:// tracks
        let localTrack = PlaybackTrack(
            id: "local:1",
            title: "Local Song",
            uri: "file:///tmp/local.mp3",
            isLocal: true
        )
        let snap = PlaybackQueueManager.makeLocalSnapshot(
            queue: [amTrack, localTrack],
            currentIndex: 0,
            positionMs: 12_000,
            shuffle: false,
            repeatMode: .off
        )
        XCTAssertEqual(snap.tracks.map(\.id), ["local:1"])
    }

    @MainActor
    func testAppleMusicMode1PlaybackAutoAdvanceOnStoppedAtZeroAndMutualExclusion() async throws {
        let transport = MockAppleMusicTransport()
        transport.configure(
            authStatus: .authorized,
            prepareOutcome: .ready(durationMs: 200_000)
        )
        let coversDir = tempDir.appendingPathComponent("AppleMusicCovers", isDirectory: true)
        let bridge = AppleMusicBridge(
            transport: transport,
            artworkCacheDirectory: coversDir,
            prepareFallbackDelayNs: 10_000_000,
            playGuardDurationSec: 0
        )

        let localFile = tempDir.appendingPathComponent("song2.mp3")
        try Data("ID3\u{03}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}".utf8).write(to: localFile)

        let track1 = PlaybackTrack(
            id: "am:101",
            title: "Track One",
            artist: "Artist A",
            uri: PlaybackTrack.appleMusicURI(storeId: "101010"),
            durationMs: 200_000,
            isLocal: false,
            provider: AppleMusicConstants.providerId,
            providerTrackId: "101010"
        )
        let track2 = PlaybackTrack(
            id: "local:202",
            title: "Track Two",
            artist: "Artist B",
            uri: localFile.absoluteString,
            durationMs: 180_000,
            isLocal: true
        )

        let qm = PlaybackQueueManager(storageDirectory: tempDir)
        let engine = PlaybackEngine(queueManager: qm, appleMusicBridge: bridge)
        engine.playQueue([track1, track2], startIndex: 0, autoPlay: true)

        try? await Task.sleep(nanoseconds: 60_000_000)

        XCTAssertEqual(engine.state.playbackBackend, .appleMusic)
        XCTAssertFalse(engine.state.isAppleMusicCompanion)
        XCTAssertTrue(engine.state.isPlaying)
        XCTAssertEqual(engine.state.durationMs, 200_000)
        XCTAssertEqual(transport.stats().enqueues.first?.storeId, "101010")
        XCTAssertEqual(transport.stats().plays, 1)

        // Simulate playing near the end (197s / 200s) then iOS systemMusicPlayer flipping .stopped with position reset to 0!
        transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
            hasSession: true,
            isPlaying: true,
            playbackState: .playing,
            identity: "101|Track One|Artist A|200",
            storeID: "101010",
            title: "Track One",
            artist: "Artist A",
            positionMs: 197_000,
            durationMs: 200_000
        )))
        bridge.requestCoalescedPoll()
        try? await Task.sleep(nanoseconds: 40_000_000)

        transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
            hasSession: true,
            isPlaying: false,
            playbackState: .stopped,
            identity: "101|Track One|Artist A|200",
            storeID: "101010",
            title: "Track One",
            artist: "Artist A",
            positionMs: 0,
            durationMs: 200_000
        )))
        bridge.requestCoalescedPoll()
        try? await Task.sleep(nanoseconds: 60_000_000)

        // Must auto-advance PrismFlow's queue to track2 (local AVPlayer) and pause systemMusicPlayer!
        XCTAssertEqual(engine.state.currentTrack?.id, "local:202")
        XCTAssertEqual(engine.state.playbackBackend, .avPlayer)
        XCTAssertGreaterThanOrEqual(transport.stats().pausesIfPlaying, 1)
    }

    @MainActor
    func testAppleMusicMode1PrepareFallbackUnauthorizedAndSessionCancellation() async {
        let transport = MockAppleMusicTransport()
        let bridge = AppleMusicBridge(
            transport: transport,
            artworkCacheDirectory: tempDir.appendingPathComponent("covers-2", isDirectory: true),
            prepareFallbackDelayNs: 10_000_000,
            playGuardDurationSec: 0
        )

        // 1. Unauthorized returns .unauthorized cleanly
        transport.configure(authStatus: .denied)
        let unauth = await bridge.playTrack(
            storeId: "12345",
            persistentId: nil,
            title: "Denied Song",
            artist: "Artist",
            fallbackDurationMs: 180_000
        )
        XCTAssertEqual(unauth, .unauthorized)

        // 2. prepareToPlay throws -> play() + short compensation succeeds when snapshot reports .playing
        transport.configure(
            authStatus: .authorized,
            prepareOutcome: .prepareFailed("temporary prepare error"),
            snapshot: .some(SystemAppleMusicSnapshot(
                hasSession: true,
                isPlaying: true,
                playbackState: .playing,
                identity: "99|Fallback Song|Artist|210",
                storeID: "12345",
                title: "Fallback Song",
                artist: "Artist",
                positionMs: 500,
                durationMs: 210_000
            ))
        )
        let recovered = await bridge.playTrack(
            storeId: "12345",
            persistentId: nil,
            title: "Fallback Song",
            artist: "Artist",
            fallbackDurationMs: 180_000
        )
        XCTAssertEqual(recovered, .started(durationMs: 210_000))

        // 3. prepareToPlay throws & system remains stopped (e.g. no active subscription) -> .unavailable
        transport.configure(
            prepareOutcome: .prepareFailed("no subscription"),
            snapshot: .some(SystemAppleMusicSnapshot(
                hasSession: true,
                isPlaying: false,
                playbackState: .stopped,
                identity: "other|Old Song|Old|100",
                title: "Old Song",
                artist: "Old",
                positionMs: 0,
                durationMs: 100_000
            ))
        )
        let failed = await bridge.playTrack(
            storeId: "54321",
            persistentId: nil,
            title: "Subscribed Only",
            artist: "Artist",
            fallbackDurationMs: 200_000
        )
        XCTAssertEqual(failed, .unavailable("no subscription"))

        // 4. Rapid skip invalidates stale sessionGeneration -> returns .cancelled AND pauses system music to prevent dual audio
        transport.configure(
            prepareOutcome: .ready(durationMs: 190_000),
            prepareDelayNs: 80_000_000
        )
        let pausesBeforeCancel = transport.stats().pausesIfPlaying
        let slowTask = Task {
            await bridge.playTrack(
                storeId: "777",
                persistentId: nil,
                title: "Slow Track",
                artist: "Artist",
                fallbackDurationMs: 190_000
            )
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        bridge.deactivateForLocalPlayback(pauseSystemMusic: true)
        let cancelledResult = await slowTask.value
        XCTAssertEqual(cancelledResult, .cancelled)
        XCTAssertGreaterThan(transport.stats().pausesIfPlaying, pausesBeforeCancel)
    }

    @MainActor
    func testAppleMusicColdStartRestoreRepeatOnePauseDuringPrepareAndLocalTakeoverSuppression() async throws {
        // 1. Cold-start restore (autoPlay: false) NEVER pauses or enqueues running Music.app
        let transport = MockAppleMusicTransport()
        transport.configure(authStatus: .authorized, prepareOutcome: .ready(durationMs: 180_000))
        let bridge = AppleMusicBridge(
            transport: transport,
            artworkCacheDirectory: tempDir.appendingPathComponent("covers-reg", isDirectory: true),
            prepareFallbackDelayNs: 10_000_000,
            playGuardDurationSec: 0,
            seekGuardDurationSec: 0,
            deactivateSuppressionDurationSec: 1.5
        )
        let qm = PlaybackQueueManager(storageDirectory: tempDir)
        let engine = PlaybackEngine(queueManager: qm, appleMusicBridge: bridge)
        engine.setAppleMusicCompanionEnabled(true)

        let localFile = tempDir.appendingPathComponent("cold_local.mp3")
        try Data("ID3\u{03}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}".utf8).write(to: localFile)
        let localTrack = PlaybackTrack(id: "local:cold", title: "Cold Local", uri: localFile.absoluteString, durationMs: 120_000, isLocal: true)
        let amTrack = PlaybackTrack(
            id: "am:cold",
            title: "Cold AM",
            artist: "Artist",
            uri: PlaybackTrack.appleMusicURI(storeId: "333444"),
            durationMs: 180_000,
            isLocal: false,
            provider: AppleMusicConstants.providerId,
            providerTrackId: "333444"
        )

        engine.playQueue([localTrack], startIndex: 0, autoPlay: false)
        XCTAssertEqual(transport.stats().pausesIfPlaying, 0)
        engine.playQueue([amTrack], startIndex: 0, autoPlay: false)
        XCTAssertEqual(transport.stats().enqueues.count, 0)
        XCTAssertEqual(transport.stats().pausesIfPlaying, 0)
        XCTAssertEqual(engine.state.playbackBackend, .avPlayer)

        // 2. Pause during enqueueAndPrepare honors isUserPlayingIntent == false (never calls transport.play())
        transport.configure(prepareOutcome: .ready(durationMs: 180_000), prepareDelayNs: 70_000_000)
        let playsBeforePausePrepare = transport.stats().plays
        engine.playQueue([amTrack], startIndex: 0, autoPlay: true)
        try? await Task.sleep(nanoseconds: 20_000_000)
        engine.pause()
        try? await Task.sleep(nanoseconds: 90_000_000)
        XCTAssertEqual(transport.stats().plays, playsBeforePausePrepare)
        XCTAssertFalse(engine.state.isPlaying)

        // 3. Mode 1 durationMs == 0 buffering .stopped does NOT false-trigger end; repeatMode == .one repeats TWICE cleanly
        transport.configure(prepareOutcome: .ready(durationMs: 0), prepareDelayNs: 0)
        let zeroDurTrack = PlaybackTrack(
            id: "am:zero",
            title: "Zero Dur",
            artist: "Artist",
            uri: PlaybackTrack.appleMusicURI(storeId: "555666"),
            durationMs: 0,
            isLocal: false,
            provider: AppleMusicConstants.providerId,
            providerTrackId: "555666"
        )
        engine.playQueue([zeroDurTrack, localTrack], startIndex: 0, autoPlay: true)
        try? await Task.sleep(nanoseconds: 50_000_000)
        transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
            hasSession: true,
            isPlaying: false,
            playbackState: .stopped,
            identity: "555|Zero Dur|Artist|0",
            storeID: "555666",
            title: "Zero Dur",
            artist: "Artist",
            positionMs: 0,
            durationMs: 0
        )))
        bridge.requestCoalescedPoll()
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(engine.state.currentTrack?.id, "am:zero")

        // Repeat One fires end TWICE cleanly
        transport.configure(prepareOutcome: .ready(durationMs: 180_000), prepareDelayNs: 0)
        engine.playQueue([amTrack, localTrack], startIndex: 0, autoPlay: true)
        engine.setPlaybackMode(.repeatOne)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let seeksBeforeRepeat = transport.stats().seeks.count

        for _ in 0..<2 {
            transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
                hasSession: true,
                isPlaying: true,
                playbackState: .playing,
                identity: "333|Cold AM|Artist|180",
                storeID: "333444",
                title: "Cold AM",
                artist: "Artist",
                positionMs: 178_000,
                durationMs: 180_000
            )))
            bridge.requestCoalescedPoll()
            try? await Task.sleep(nanoseconds: 40_000_000)

            transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
                hasSession: true,
                isPlaying: false,
                playbackState: .stopped,
                identity: "333|Cold AM|Artist|180",
                storeID: "333444",
                title: "Cold AM",
                artist: "Artist",
                positionMs: 0,
                durationMs: 180_000
            )))
            bridge.requestCoalescedPoll()
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertEqual(engine.state.currentTrack?.id, "am:cold")
        XCTAssertGreaterThanOrEqual(transport.stats().seeks.count, seeksBeforeRepeat + 2)

        // 4. Local takeover suppresses stale .playing XPC poll from re-adopting Companion Mode
        transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
            hasSession: true,
            isPlaying: true,
            playbackState: .playing,
            identity: "333|Cold AM|Artist|180",
            storeID: "333444",
            title: "Cold AM",
            artist: "Artist",
            positionMs: 40_000,
            durationMs: 180_000
        )))
        engine.playQueue([localTrack], startIndex: 0, autoPlay: true)
        bridge.requestCoalescedPoll()
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(engine.state.playbackBackend, .avPlayer)
        XCTAssertFalse(engine.state.isAppleMusicCompanion)
        XCTAssertEqual(engine.state.currentTrack?.id, "local:cold")
    }

    @MainActor
    func testAppleMusicMode2CompanionNonIntrusionSnapshotPreservationAndControls() async throws {
        let transport = MockAppleMusicTransport()
        transport.configure(authStatus: .authorized)

        let coversDir = tempDir.appendingPathComponent("CompanionCovers", isDirectory: true)
        let bridge = AppleMusicBridge(
            transport: transport,
            artworkCacheDirectory: coversDir,
            prepareFallbackDelayNs: 10_000_000,
            playGuardDurationSec: 0,
            seekGuardDurationSec: 1.35
        )
        let qm = PlaybackQueueManager(storageDirectory: tempDir)
        let localFile = tempDir.appendingPathComponent("saved_local.mp3")
        try Data("ID3\u{03}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}".utf8).write(to: localFile)
        let localTrack = PlaybackTrack(
            id: "local:saved",
            title: "Saved Local Song",
            artist: "Local Artist",
            uri: localFile.absoluteString,
            durationMs: 150_000,
            isLocal: true
        )

        let engine = PlaybackEngine(queueManager: qm, appleMusicBridge: bridge)
        var radioStopCount = 0
        engine.onExternalAppleMusicActivated = { radioStopCount += 1 }

        engine.playQueue([localTrack], startIndex: 0, autoPlay: false)
        engine.saveSnapshot()
        engine.setAppleMusicCompanionEnabled(true)

        // 1. Paused external Apple Music NEVER hijacks PrismFlow's local queue!
        transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
            hasSession: true,
            isPlaying: false,
            playbackState: .paused,
            identity: "55|Paused AM Song|AM Artist|240",
            persistentID: "55",
            storeID: "998877",
            title: "Paused AM Song",
            artist: "AM Artist",
            positionMs: 10_000,
            durationMs: 240_000
        )))
        bridge.requestCoalescedPoll()
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(engine.state.playbackBackend, .avPlayer)
        XCTAssertFalse(engine.state.isAppleMusicCompanion)
        XCTAssertEqual(engine.state.currentTrack?.id, "local:saved")
        XCTAssertEqual(radioStopCount, 0)

        // 2. Actively playing external Apple Music takes over cleanly, fires onExternalAppleMusicActivated,
        //    writes companion artwork JPEG off-main, and NEVER mutates queueManager or saved snapshot!
        let fakeJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
            hasSession: true,
            isPlaying: true,
            playbackState: .playing,
            identity: "88|Live AM Song|Taylor|230",
            persistentID: "88",
            storeID: "1440935467",
            title: "Live AM Song",
            artist: "Taylor",
            album: "Lover",
            positionMs: 32_000,
            durationMs: 230_000,
            artworkData: fakeJpeg
        )))
        transport.emitChangeNotification()
        for _ in 0..<80 {
            if engine.state.isAppleMusicCompanion,
               engine.state.currentTrack?.artworkUri?.hasPrefix("file://") == true {
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertEqual(engine.state.playbackBackend, .appleMusic)
        XCTAssertTrue(engine.state.isAppleMusicCompanion)
        XCTAssertTrue(engine.state.isPlaying)
        XCTAssertEqual(engine.state.currentTrack?.title, "Live AM Song")
        XCTAssertEqual(engine.state.currentTrack?.provider, AppleMusicConstants.providerId)
        XCTAssertEqual(engine.state.currentTrack?.providerTrackId, "1440935467")
        XCTAssertTrue(engine.state.currentTrack?.artworkUri?.hasPrefix("file://") == true)
        XCTAssertEqual(radioStopCount, 1)

        // Saved PrismFlow queue & snapshot remain 100% untouched!
        engine.saveSnapshot()
        XCTAssertEqual(qm.queue.map(\.id), ["local:saved"])
        XCTAssertEqual(qm.loadSnapshot()?.tracks.map(\.id), ["local:saved"])

        // 3. Steady-state position poll emits ZERO statePublisher invalidations (120Hz isolation!)
        var stateChangesDuringSteadyPoll = 0
        engine.statePublisher
            .dropFirst()
            .sink { _ in stateChangesDuringSteadyPoll += 1 }
            .store(in: &cancellables)

        transport.configure(snapshot: .some(SystemAppleMusicSnapshot(
            hasSession: true,
            isPlaying: true,
            playbackState: .playing,
            identity: "88|Live AM Song|Taylor|230",
            persistentID: "88",
            storeID: "1440935467",
            title: "Live AM Song",
            artist: "Taylor",
            album: "Lover",
            positionMs: 33_200,
            durationMs: 230_000
        )))
        bridge.requestCoalescedPoll()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(stateChangesDuringSteadyPoll, 0)

        // 4. Bidirectional transport controls forward to Apple Music transport + 1.35s seek guard protects stale reads
        engine.seek(to: 90_000)
        XCTAssertEqual(transport.stats().seeks.last ?? -1, 90.0, accuracy: 0.01)

        // Stale XPC poll right after seek (still reporting 33s) is absorbed by 1.35s seek guard!
        bridge.requestCoalescedPoll()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertGreaterThanOrEqual(engine.progress.positionMs, 89_500)

        engine.next()
        XCTAssertEqual(transport.stats().skipNexts, 1)
        engine.seek(to: 1_000)
        engine.previous()
        XCTAssertEqual(transport.stats().skipPrevs, 1)
        engine.pause()
        XCTAssertEqual(transport.stats().pauses, 1)
        XCTAssertFalse(engine.state.isPlaying)
        XCTAssertTrue(engine.state.isAppleMusicCompanion) // stays in companion mode when paused
    }

    func testAppleMusicProgressAnchorDeadbandSoftBlendAndHardSnap() {
        let base = AppleMusicProgressAnchor(
            positionSec: 10.0,
            hostTimeSec: 100.0,
            durationSec: 200.0,
            isAdvancing: true,
            generation: 1
        )
        XCTAssertEqual(base.interpolatedSeconds(at: 102.5), 12.5, accuracy: 0.001)

        // 1. Within 140ms deadband -> anchor stays untouched (strict 1.000s/s progression)
        let withinDeadband = base.reconciled(
            reportedPosSec: 12.60, // predicted 12.50, drift +0.10 <= 0.14
            durationSec: 200.0,
            isAdvancing: true,
            hostNow: 102.5,
            discontinuity: false
        )
        XCTAssertEqual(withinDeadband, base)

        // 2. Mild negative drift (140ms..650ms) -> gentle convergence without crossing whole second backward
        let mildBack = base.reconciled(
            reportedPosSec: 12.00, // predicted 12.50, drift -0.50 -> blended 12.325 (>= floor 12.0)
            durationSec: 200.0,
            isAdvancing: true,
            hostNow: 102.5,
            discontinuity: false
        )
        XCTAssertGreaterThanOrEqual(mildBack.positionSec, 12.0)
        XCTAssertLessThan(mildBack.positionSec, 12.5)

        // 3. Large external jump (>650ms) -> immediate hard snap with incremented generation
        let hardSnap = base.reconciled(
            reportedPosSec: 65.0,
            durationSec: 200.0,
            isAdvancing: true,
            hostNow: 102.5,
            discontinuity: false
        )
        XCTAssertEqual(hardSnap.positionSec, 65.0, accuracy: 0.001)
        XCTAssertEqual(hardSnap.generation, base.generation + 1)
    }
}
