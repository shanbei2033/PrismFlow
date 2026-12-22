import Combine
import Foundation
import XCTest
@testable import PrismFlow

final class Round14RadioAndLyricTests: XCTestCase {

    // MARK: - 1. Catalog Integrity & Bit-Exact PRISM-RADIO-V1 Golden Vectors

    func testRadioCatalogBundleIntegrityChannelsDaypartsAndZeroAudius() throws {
        let engine = PrismRadioCatalogEngine.loadFromBundle()
        XCTAssertTrue(engine.loadedFromBundle, "radio-catalog-v1.json must be bundled inside PrismFlow.app")

        let catalog = engine.catalog
        XCTAssertEqual(catalog.schemaVersion, 1)
        XCTAssertEqual(catalog.scheduleAlgorithm, "prism-radio-v1")
        XCTAssertEqual(catalog.timezone, "Asia/Shanghai")

        let expectedChannelIds = ["curated-fm", "cpop-fm", "western-fm", "night-citypop-fm"]
        XCTAssertEqual(catalog.channels.map(\.id), expectedChannelIds)
        XCTAssertTrue(engine.channel(for: "curated-fm").usesDayparts)
        XCTAssertFalse(engine.channel(for: "cpop-fm").usesDayparts)
        XCTAssertFalse(engine.channel(for: "western-fm").usesDayparts)
        XCTAssertFalse(engine.channel(for: "night-citypop-fm").usesDayparts)

        // Zero duplicate track IDs & >= 50 tracks per channel.
        let uniqueIds = Set(catalog.tracks.map(\.id))
        XCTAssertEqual(uniqueIds.count, catalog.tracks.count, "Catalog track IDs must be globally unique")

        for channelId in expectedChannelIds {
            let pool = catalog.tracks.filter { $0.channels.contains(channelId) }
            XCTAssertGreaterThanOrEqual(pool.count, 50, "Channel \(channelId) must contain >= 50 tracks")
        }

        // curated-fm must have >= 30 tracks per Beijing daypart.
        let curatedPool = catalog.tracks.filter { $0.channels.contains("curated-fm") }
        for dp in PrismRadioDaypart.allCases {
            let dpPool = curatedPool.filter { $0.dayparts.contains(dp.rawValue) }
            XCTAssertGreaterThanOrEqual(dpPool.count, 30, "curated-fm daypart '\(dp.rawValue)' must have >= 30 tracks")
        }

        // Verify localized names for zh-Hans, zh-Hant, and en.
        let curated = engine.channel(for: "curated-fm")
        XCTAssertEqual(curated.localizedName(for: .zhHans), "精选综合 FM")
        XCTAssertEqual(curated.localizedName(for: .zhHant), "精選綜合 FM")
        XCTAssertEqual(curated.localizedName(for: .en), "Curated FM")
    }

    func testPrismRadioV1BitExactGoldenVectorsDeterminismRotationAndArtistSpacing() throws {
        let engine = PrismRadioCatalogEngine.loadFromBundle()
        XCTAssertTrue(engine.loadedFromBundle)

        // Verify exact FNV-1a 64-bit seeds & SplitMix64[0..2] outputs from PRISM-RADIO-V1-SPEC.md §5.1.
        let seedVectors: [(channel: String, seed: UInt64, s0: UInt64, s1: UInt64, s2: UInt64, slots: Int)] = [
            ("curated-fm", 0x3CDB_B6DF_0704_8C0D, 0xCA27_95A4_8E2C_BA56, 0xA416_2767_2F43_843B, 0xA4D6_E250_EFB5_1151, 339),
            ("cpop-fm", 0x5086_F05D_7C35_9365, 0x9642_8A13_94C5_5A2B, 0x586D_7FA0_5161_512E, 0x1F55_E63B_8A60_4A69, 329),
            ("western-fm", 0xD544_4399_62B2_8449, 0xCAE6_EA89_8C1F_A627, 0x6475_DE09_4367_DBC6, 0x5152_6E44_8EEA_AE12, 351),
            ("night-citypop-fm", 0x03B2_486A_D2E5_742E, 0x2091_E134_EBCE_752C, 0x62A5_E1EE_BD9F_F255, 0xAFA8_9448_D2C6_A0F9, 337),
        ]

        for vec in seedVectors {
            let computedSeed = PrismRadioSplitMix64.fnv1a64("\(vec.channel):2026-12-21")
            XCTAssertEqual(computedSeed, vec.seed, "FNV-1a seed mismatch for \(vec.channel)")
            var rng = PrismRadioSplitMix64(seed: computedSeed)
            XCTAssertEqual(rng.next(), vec.s0)
            XCTAssertEqual(rng.next(), vec.s1)
            XCTAssertEqual(rng.next(), vec.s2)

            let scheduleA = engine.generateSchedule(channelId: vec.channel, beijingDate: "2026-12-21")
            let scheduleB = engine.generateSchedule(channelId: vec.channel, beijingDate: "2026-12-21")
            let nextDaySchedule = engine.generateSchedule(channelId: vec.channel, beijingDate: "2026-12-22")

            XCTAssertEqual(scheduleA, scheduleB, "Same (channel, date) must produce bit-identical schedule")
            XCTAssertEqual(scheduleA.programs.count, vec.slots, "Slot count mismatch for \(vec.channel)")
            XCTAssertNotEqual(
                scheduleA.programs.prefix(5).map(\.title),
                nextDaySchedule.programs.prefix(5).map(\.title),
                "Different Beijing dates must rotate track sequence"
            )

            // Every program must use online://radio/<channelId>/<trackId>, PRISM-FM, >= 180_000ms, ZERO audius URLs.
            for program in scheduleA.programs {
                XCTAssertEqual(program.provider, "PRISM-FM")
                XCTAssertGreaterThanOrEqual(program.durationMs, 180_000)
                let audio = try XCTUnwrap(program.audioUrl)
                XCTAssertTrue(audio.hasPrefix("online://radio/\(vec.channel)/"), "Unexpected audioUrl: \(audio)")
                XCTAssertFalse(audio.lowercased().contains("audius"))
                XCTAssertFalse(audio.lowercased().contains("http"))
            }

            // Strict 3-track artist-spacing invariant: no artist repeats within 3 consecutive tracks.
            let artists = scheduleA.programs.map { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            for idx in 0..<artists.count {
                let lowerBound = max(0, idx - PrismRadioCatalogEngine.artistSpacingWindow)
                for prev in lowerBound..<idx {
                    XCTAssertNotEqual(
                        artists[idx],
                        artists[prev],
                        "Artist spacing violation in \(vec.channel) between slots \(prev + 1) and \(idx + 1): \(artists[idx])"
                    )
                }
            }
        }

        // Verify exact first 5 slots & curated-fm daypart boundary slots from PRISM-RADIO-V1-SPEC.md §5.2.
        let curated = engine.generateSchedule(channelId: "curated-fm", beijingDate: "2026-12-21")
        XCTAssertEqual(
            curated.programs.prefix(5).map(\.id),
            [
                "curated-fm:2026-12-21:001:cpop-eason-tuofeilun",
                "curated-fm:2026-12-21:002:cpop-jjlin-tashuo",
                "curated-fm:2026-12-21:003:cpop-davidtao-liusha",
                "curated-fm:2026-12-21:004:west-cas-apocalypse",
                "curated-fm:2026-12-21:005:night-utada-first-love",
            ]
        )
        XCTAssertEqual(curated.programs[81].id, "curated-fm:2026-12-21:082:west-bruno-locked-out-of-heaven")
        XCTAssertEqual(curated.programs[162].id, "curated-fm:2026-12-21:163:cpop-jay-feng")
        XCTAssertEqual(curated.programs[257].id, "curated-fm:2026-12-21:258:night-anri-remember-summer-days")
        XCTAssertEqual(curated.programs[318].id, "curated-fm:2026-12-21:319:west-bruno-leave-the-door-open")

        let cpop = engine.generateSchedule(channelId: "cpop-fm", beijingDate: "2026-12-21")
        XCTAssertEqual(
            cpop.programs.prefix(5).map(\.id),
            [
                "cpop-fm:2026-12-21:001:cpop-stefanie-yujian",
                "cpop-fm:2026-12-21:002:cpop-faye-congcongnanian",
                "cpop-fm:2026-12-21:003:cpop-jjlin-jiangnan",
                "cpop-fm:2026-12-21:004:cpop-jacky-wenbie",
                "cpop-fm:2026-12-21:005:cpop-khalil-sanrenyou",
            ]
        )

        let western = engine.generateSchedule(channelId: "western-fm", beijingDate: "2026-12-21")
        XCTAssertEqual(
            western.programs.prefix(5).map(\.id),
            [
                "western-fm:2026-12-21:001:west-daftpunk-instant-crush",
                "western-fm:2026-12-21:002:west-wham-last-christmas",
                "western-fm:2026-12-21:003:west-harrystyles-watermelon-sugar",
                "western-fm:2026-12-21:004:west-billie-bad-guy",
                "western-fm:2026-12-21:005:west-adele-easy-on-me",
            ]
        )
        XCTAssertEqual(western.programs[2].durationMs, 180_000, "Tracks shorter than 180s must clamp durationMs to 180_000")

        let night = engine.generateSchedule(channelId: "night-citypop-fm", beijingDate: "2026-12-21")
        XCTAssertEqual(
            night.programs.prefix(5).map(\.id),
            [
                "night-citypop-fm:2026-12-21:001:night-sza-good-days",
                "night-citypop-fm:2026-12-21:002:night-nujabes-aruarian-dance",
                "night-citypop-fm:2026-12-21:003:night-yoasobi-idol",
                "night-citypop-fm:2026-12-21:004:night-lamp-yume-utsutsu",
                "night-citypop-fm:2026-12-21:005:night-anri-shyness-boy",
            ]
        )
    }

    func testBeijingDaypartBoundariesAndSchedulePosition() async throws {
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 0), .latenight)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 359), .latenight)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 360), .morning)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 689), .morning)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 690), .afternoon)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 1_079), .afternoon)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 1_080), .evening)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 1_349), .evening)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 1_350), .latenight)
        XCTAssertEqual(PrismRadioDaypart.from(beijingMinutesOfDay: 1_439), .latenight)

        // Verify instant 0ms HitsScheduleRepository.fetchSchedule(channelId:date:forceRefresh:)
        let iso = ISO8601DateFormatter()
        let middayBeijing = try XCTUnwrap(iso.date(from: "2026-12-21T04:00:00Z")) // 12:00 +08:00
        let nextDayBeijing = try XCTUnwrap(iso.date(from: "2026-12-21T16:05:00Z")) // 2026-12-22 00:05 +08:00
        let repo = HitsScheduleRepository()
        let fetched = await repo.fetchSchedule(channelId: "curated-fm", date: middayBeijing, forceRefresh: false)
        let schedule = try XCTUnwrap(fetched)
        XCTAssertEqual(schedule.dateString, "2026-12-21")
        XCTAssertEqual(schedule.position(at: middayBeijing).status, .live)
        XCTAssertEqual(schedule.position(at: nextDayBeijing).status, .scheduleExpired)
    }

    // MARK: - 2. Settings Backward Compatibility & No-Auto-Skip Live Radio Policy

    func testAppSettingsRadioChannelIdDefaultAndBackwardCompatibility() throws {
        let fresh = AppSettings()
        XCTAssertEqual(fresh.radioChannelId, "curated-fm")

        // Legacy JSON without radioChannelId decodes cleanly to "curated-fm".
        let legacyDecoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacyDecoded.radioChannelId, "curated-fm")

        // Round-trip persistence of selected channel.
        let encoded = try JSONEncoder().encode(AppSettings(radioChannelId: "night-citypop-fm"))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertEqual(decoded.radioChannelId, "night-citypop-fm")

        // RadioState defaults compile & initialize cleanly.
        let radio = RadioState()
        XCTAssertEqual(radio.channelId, "curated-fm")
        XCTAssertEqual(radio.channelName, "")
        XCTAssertNil(radio.daypartLabel)
    }

    @MainActor
    func testRadioSkipPolicyDisablesFailureAutoSkipAndSurfacesLocalizedError() {
        let originalLang = PrismL10n.language
        defer { PrismL10n.setLanguage(originalLang, persist: false) }

        let base = Date()
        let programs: [HitsProgram] = (0..<10).map { i in
            HitsProgram(
                id: "slot-\(i)",
                title: "Song \(i)",
                artist: "Artist \(i)",
                album: "Album",
                provider: "PRISM-FM",
                audioUrl: "online://radio/curated-fm/t-\(i)",
                coverUrl: nil,
                window: HitsWindow(
                    start: base.addingTimeInterval(Double(i * 200)),
                    end: base.addingTimeInterval(Double((i + 1) * 200))
                ),
                durationMs: 200_000
            )
        }

        // Failure auto-skip is strictly disabled (0 skips) so Radio stays cleanly on the failed live slot.
        XCTAssertFalse(PrismRadioSkipPolicy.autoSkipOnFailureEnabled)
        XCTAssertEqual(PrismRadioSkipPolicy.maxConsecutiveSkips, 0)
        XCTAssertEqual(PrismAppState.maxConsecutiveRadioSkips, 0)

        let skipped = PrismRadioSkipPolicy.nextPlayableProgram(
            after: programs[0],
            in: programs,
            failedIds: ["slot-0"],
            consecutiveSkips: 0
        )
        XCTAssertNil(skipped)

        let forcedSkipped = PrismRadioSkipPolicy.nextPlayableProgram(
            after: programs[0],
            in: programs,
            failedIds: ["slot-0"],
            consecutiveSkips: 0,
            maxSkips: 6
        )
        XCTAssertNil(forcedSkipped)

        PrismL10n.setLanguage(.zhHans, persist: false)
        XCTAssertEqual(
            PrismRadioSkipPolicy.trackUnavailableErrorMessage,
            "当前曲目暂无可用音源，可点击重试或等待下一首节目"
        )
        PrismL10n.setLanguage(.en, persist: false)
        XCTAssertEqual(
            PrismRadioSkipPolicy.trackUnavailableErrorMessage,
            "Track unavailable — tap Retry or wait for the next program"
        )
    }

    private final class MutableClockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date

        init(_ initial: Date) {
            self.current = initial
        }

        func now() -> Date {
            lock.withLock { current }
        }

        func set(_ next: Date) {
            lock.withLock { current = next }
        }
    }

    private struct StaticRadioScheduleService: HitsRadioServiceProtocol {
        let schedule: HitsSchedule

        func fetchSchedule(forceRefresh: Bool) async -> HitsSchedule? {
            schedule
        }
    }

    private final class ControlledRadioResolver: OnlinePlaybackResolverProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var resolutionsByTitle: [String: OnlinePlaybackResolution] = [:]

        func setResolution(_ resolution: OnlinePlaybackResolution?, forTitle title: String) {
            lock.withLock {
                resolutionsByTitle[title] = resolution
            }
        }

        func resolve(track: CatalogTrack, quality: OnlineQualityPreference) async -> OnlinePlaybackResolution? {
            lock.withLock {
                resolutionsByTitle[track.title]
            }
        }

        func checkSourceGroup(_ group: SourceGroup, sampleTrack: CatalogTrack?) async -> SourceCheckResult {
            SourceCheckResult(title: group.name, provider: "test", outcome: "ok")
        }

        func importSource(data: Data, subscriptionUrl: String?) async throws -> SourceGroup {
            SourceGroup(name: "test", sources: [])
        }

        func subscribeSource(url: URL) async throws -> SourceGroup {
            SourceGroup(name: "test", sources: [])
        }
    }

    private final class RecordingRadioAudioCache: AudioCacheManagerProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _limitBytes: Int64 = 100 * 1024 * 1024
        private var evictedKeys: [String] = []

        var limitBytes: Int64 {
            get { lock.withLock { _limitBytes } }
            set { lock.withLock { _limitBytes = newValue } }
        }

        func snapshotEvictedKeys() -> [String] {
            lock.withLock { evictedKeys }
        }

        func cachedURL(for remoteURL: URL) -> URL? { nil }
        func store(data: Data, for remoteURL: URL, fileExtension: String?) throws -> URL {
            FileManager.default.temporaryDirectory
        }
        func evict(key: String) {
            lock.withLock { evictedKeys.append(key) }
        }
        func currentUsageBytes() -> Int64 { 0 }
        func formattedUsageText() -> String { "0 B" }
        func pruneToBudget() {}
        func clearAll() {}
    }

    @MainActor
    private final class RecordingRadioPlaybackEngine: PlaybackEngineProtocol {
        private let stateSubject = CurrentValueSubject<PlaybackState, Never>(PlaybackState())
        var state: PlaybackState { stateSubject.value }
        var statePublisher: AnyPublisher<PlaybackState, Never> { stateSubject.eraseToAnyPublisher() }
        var availableOutputs: [AudioOutputRoute] { [] }
        var playedTrackIds: [String] = []
        var pauseCallCount: Int = 0

        func play(track: PlaybackTrack) {
            playStream(track: track, offsetMs: 0, headers: track.headers)
        }

        func playQueue(_ tracks: [PlaybackTrack], startIndex: Int, autoPlay: Bool) {
            var next = state
            next.queue = tracks
            next.currentIndex = tracks.isEmpty ? -1 : min(max(0, startIndex), tracks.count - 1)
            next.isPlaying = autoPlay && !tracks.isEmpty
            stateSubject.send(next)
        }

        func playStream(track: PlaybackTrack, offsetMs: Int64) {
            playStream(track: track, offsetMs: offsetMs, headers: track.headers)
        }

        func playStream(track: PlaybackTrack, offsetMs: Int64, headers: [String: String]) {
            playedTrackIds.append(track.id)
            var next = state
            next.queue = [track]
            next.currentIndex = 0
            next.positionMs = offsetMs
            next.durationMs = track.durationMs
            next.isPlaying = true
            next.isBuffering = false
            next.error = nil
            stateSubject.send(next)
        }

        func togglePlayPause() {}
        func play() {}
        func pause() {
            pauseCallCount += 1
            var next = state
            next.isPlaying = false
            stateSubject.send(next)
        }
        func stop() {
            pauseCallCount += 1
            stateSubject.send(PlaybackState())
        }
        func seek(to positionMs: Int64) {}
        func next() {}
        func previous() {}
        func playQueueIndex(_ index: Int) {}
        func playNext(_ track: PlaybackTrack) {}
        func addToQueue(_ track: PlaybackTrack) {}
        func removeFromQueue(at index: Int) {}
        func moveQueueItem(from source: Int, to destination: Int) {}
        func setPlaybackMode(_ mode: PlaybackMode) {}
        func cyclePlaybackMode() {}
        func toggleShuffle() {}
        func cycleRepeatMode() {}
        func updateTrackMetadata(_ track: PlaybackTrack) {}
        func saveSnapshot() {}
        func restoreSnapshot() -> Bool { false }
    }

    @MainActor
    func testStationControllerFailureStaysOnSlotAllowsRetryAndRollsOverAtWindowEnd() async throws {
        let originalLang = PrismL10n.language
        defer { PrismL10n.setLanguage(originalLang, persist: false) }
        PrismL10n.setLanguage(.zhHans, persist: false)

        let iso = ISO8601DateFormatter()
        let t0 = try XCTUnwrap(iso.date(from: "2026-12-21T04:00:00Z")) // 12:00 Beijing
        let t1 = t0.addingTimeInterval(200)
        let t2 = t1.addingTimeInterval(200)

        let slot1 = HitsProgram(
            id: "slot-1",
            title: "Slot 1 Track",
            artist: "Artist One",
            album: "Album One",
            provider: "PRISM-FM",
            audioUrl: "online://radio/curated-fm/slot-1",
            coverUrl: nil,
            window: HitsWindow(start: t0, end: t1),
            durationMs: 200_000
        )
        let slot2 = HitsProgram(
            id: "slot-2",
            title: "Slot 2 Track",
            artist: "Artist Two",
            album: "Album Two",
            provider: "PRISM-FM",
            audioUrl: "online://radio/curated-fm/slot-2",
            coverUrl: nil,
            window: HitsWindow(start: t1, end: t2),
            durationMs: 200_000
        )
        let schedule = HitsSchedule(
            dateString: "2026-12-21",
            programs: [slot1, slot2],
            offAir: [],
            timeZoneOffsetSeconds: PrismRadioCatalogEngine.beijingTimeZoneOffsetSeconds
        )

        let clock = MutableClockBox(t0.addingTimeInterval(15))
        let resolver = ControlledRadioResolver()
        let engine = RecordingRadioPlaybackEngine()
        let audioCache = RecordingRadioAudioCache()
        let controller = StationController(
            repository: StaticRadioScheduleService(schedule: schedule),
            resolver: resolver,
            playbackEngine: engine,
            audioCache: audioCache,
            connectivity: ConnectivityMonitor(),
            nowProvider: { clock.now() }
        )
        defer { controller.stop() }

        func waitUntil(timeoutMs: Int = 1_500, _ predicate: () -> Bool) async {
            let steps = max(1, timeoutMs / 10)
            for _ in 0..<steps {
                if predicate() { return }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        // 1. Start while a prior track was playing and Slot 1 cannot resolve:
        // must stay strictly on Slot 1 (0 auto-skips to Slot 2), surface the exact localized error message,
        // and stop/pause playback cleanly.
        engine.playQueue(
            [PlaybackTrack(id: "local-prior", title: "Prior Song", artist: "Local", uri: "file:///prior.mp3", isLocal: true)],
            startIndex: 0,
            autoPlay: true
        )
        controller.start()
        await waitUntil { controller.state.phase == .playbackFailed }

        XCTAssertTrue(controller.isActive)
        XCTAssertEqual(controller.state.phase, .playbackFailed)
        XCTAssertEqual(controller.state.title, "Slot 1 Track")
        XCTAssertEqual(
            controller.state.errorMessage,
            "当前曲目暂无可用音源，可点击重试或等待下一首节目"
        )
        XCTAssertFalse(controller.state.buffering)
        XCTAssertFalse(engine.state.isPlaying, "Failed Radio slot must stop/pause playback cleanly")
        XCTAssertGreaterThan(engine.pauseCallCount, 0)
        XCTAssertTrue(engine.playedTrackIds.isEmpty, "Failed Radio slot must NEVER auto-skip to Slot 2")

        // 2. Further live ticks inside Slot 1's window keep staying on Slot 1 without skipping.
        clock.set(t0.addingTimeInterval(90))
        controller.tick()
        XCTAssertEqual(controller.state.phase, .playbackFailed)
        XCTAssertEqual(controller.state.title, "Slot 1 Track")
        XCTAssertTrue(engine.playedTrackIds.isEmpty)

        // 3. Manual retry() within Slot 1 evicts any stale cache for Slot 1, re-attempts Slot 1, and resumes live playback.
        let expectedSlot1CacheKey = AudioCacheManager.trackCacheKey(trackId: "hits:slot-1", qualityTag: engine.cacheQualityTag)
        resolver.setResolution(
            OnlinePlaybackResolution(
                playbackUrl: "https://cdn.example.com/slot-1.mp3",
                provider: "netease",
                durationMs: 200_000
            ),
            forTitle: "Slot 1 Track"
        )
        clock.set(t0.addingTimeInterval(120))
        controller.retry()
        await waitUntil { engine.playedTrackIds.count == 1 }

        XCTAssertTrue(audioCache.snapshotEvictedKeys().contains(expectedSlot1CacheKey))
        XCTAssertEqual(controller.state.phase, .live)
        XCTAssertEqual(controller.state.title, "Slot 1 Track")
        XCTAssertNil(controller.state.errorMessage)
        XCTAssertEqual(engine.playedTrackIds, ["hits:slot-1"])

        // 4. Mid-track playback failure evicts stale cache, stays cleanly on Slot 1 (no auto-skip) and pauses playback.
        let pausesBefore = engine.pauseCallCount
        let evictionsBefore = audioCache.snapshotEvictedKeys().count
        controller.handlePlaybackFailure(forTrackId: "hits:slot-1")
        XCTAssertEqual(controller.state.phase, .playbackFailed)
        XCTAssertEqual(controller.state.title, "Slot 1 Track")
        XCTAssertEqual(
            controller.state.errorMessage,
            "当前曲目暂无可用音源，可点击重试或等待下一首节目"
        )
        XCTAssertGreaterThan(audioCache.snapshotEvictedKeys().count, evictionsBefore)
        XCTAssertGreaterThan(engine.pauseCallCount, pausesBefore)
        XCTAssertEqual(engine.playedTrackIds, ["hits:slot-1"])

        // 5. Natural live-schedule rollover: once now >= slot1.window.end, automatically advances and plays Slot 2!
        resolver.setResolution(
            OnlinePlaybackResolution(
                playbackUrl: "https://cdn.example.com/slot-2.mp3",
                provider: "netease",
                durationMs: 200_000
            ),
            forTitle: "Slot 2 Track"
        )
        clock.set(t1.addingTimeInterval(5))
        controller.tick()
        await waitUntil { engine.playedTrackIds.count == 2 }

        XCTAssertEqual(controller.state.phase, .live)
        XCTAssertEqual(controller.state.title, "Slot 2 Track")
        XCTAssertNil(controller.state.errorMessage)
        XCTAssertEqual(engine.playedTrackIds, ["hits:slot-1", "hits:slot-2"])
    }

    // MARK: - 3. Artist-Only Lyric Query Plan, Relaxed Parsing & Duration-Boosted Ranking

    func testArtistOnlyLyricSearchPlanAndTranslatedTitleRescue() throws {
        let translatedTrack = CatalogTrack(
            id: "local-jp-1",
            title: "Racing into the Night",
            artist: "YOASOBI",
            album: "THE BOOK",
            durationMs: 261_000,
            isLocal: true
        )

        // 1. Explicit artistOnly == true clears title constraint and constructs artist-focused OnlineLyricKey.
        let artistPlan = try XCTUnwrap(
            LyricCoordinator.buildSearchPlan(
                for: translatedTrack,
                queryTitle: "Racing into the Night",
                queryArtist: "YOASOBI",
                artistOnly: true
            )
        )
        XCTAssertTrue(artistPlan.isArtistOnly)
        XCTAssertEqual(artistPlan.queryTitle, "")
        XCTAssertEqual(artistPlan.queryArtist, "YOASOBI")
        XCTAssertEqual(artistPlan.key.title, "YOASOBI")
        XCTAssertEqual(artistPlan.key.artist, "YOASOBI")

        // 2. Empty queryTitle with non-empty queryArtist automatically enables artistOnly mode.
        let emptyTitlePlan = try XCTUnwrap(
            LyricCoordinator.buildSearchPlan(
                for: translatedTrack,
                queryTitle: "   ",
                queryArtist: "YOASOBI",
                artistOnly: false
            )
        )
        XCTAssertTrue(emptyTitlePlan.isArtistOnly)
        XCTAssertEqual(emptyTitlePlan.key.artist, "YOASOBI")

        // 3. Edited original Japanese title keeps non-artistOnly mode with edited title & artist.
        let editedPlan = try XCTUnwrap(
            LyricCoordinator.buildSearchPlan(
                for: translatedTrack,
                queryTitle: "夜に駆ける",
                queryArtist: "YOASOBI",
                artistOnly: false
            )
        )
        XCTAssertFalse(editedPlan.isArtistOnly)
        XCTAssertEqual(editedPlan.key.title, "夜に駆ける")
        XCTAssertEqual(editedPlan.key.artist, "YOASOBI")

        // 4. LRCLIB artist parser returns original Japanese songs without strict title rejection,
        // and dedupeAndRankCandidates floats the duration-matched original song (#1) + caps at 15!
        let rows: [[String: Any]] = [
            [
                "id": 9001,
                "trackName": "アイドル",
                "artistName": "YOASOBI",
                "albumName": "THE BOOK 3",
                "duration": 213.0,
                "syncedLyrics": "[00:01.00]無敵の笑顔で荒らすメディア\n[00:05.00]知りたいその秘密ミステリアス"
            ],
            [
                "id": 9002,
                "trackName": "夜に駆ける",
                "artistName": "YOASOBI",
                "albumName": "THE BOOK",
                "duration": 261.0,
                "syncedLyrics": "[00:01.00]沈むように溶けてゆくように\n[00:05.00]二人だけの空が広がる夜に"
            ],
            [
                "id": 9003,
                "trackName": "群青",
                "artistName": "YOASOBI",
                "albumName": "THE BOOK",
                "duration": 248.0,
                "syncedLyrics": "[00:01.00]嗚呼いつもの様に\n[00:05.00]過ぎる日々にあくびが出る"
            ]
        ]
        let payload = try JSONSerialization.data(withJSONObject: rows)
        let parsed = LyricCoordinator.parseLrclibArtistCandidates(data: payload, queryArtist: "YOASOBI")
        XCTAssertEqual(parsed.count, 3)

        let ranked = LyricCoordinator.dedupeAndRankCandidates(
            parsed,
            targetDurationMs: translatedTrack.durationMs,
            limit: 15
        )
        XCTAssertEqual(ranked.first?.title, "夜に駆ける", "Duration-matched original Japanese track must rank #1")

        // Verify deduplication and strict 15-candidate cap.
        var many: [OnlineLyricCandidate] = []
        for idx in 0..<25 {
            many.append(
                OnlineLyricCandidate(
                    id: "cand-\(idx)",
                    title: "Track \(idx)",
                    artist: "YOASOBI",
                    durationMs: 200_000,
                    sourceName: "网易云音乐",
                    lines: [TimedLyric(startMs: 1_000, text: "Line \(idx)")]
                )
            )
        }
        // Duplicate of Track 0 with same source should collapse cleanly.
        many.append(
            OnlineLyricCandidate(
                id: "cand-dup",
                title: "Track 0",
                artist: "YOASOBI",
                durationMs: 200_000,
                sourceName: "网易云音乐",
                lines: [TimedLyric(startMs: 1_000, text: "Line 0")]
            )
        )
        let capped = LyricCoordinator.dedupeAndRankCandidates(many, targetDurationMs: 0, limit: 15)
        XCTAssertEqual(capped.count, 15)
    }

    // MARK: - 4. Cloud-First + Local-Fallback Catalog Sync (`shanbei2033/prismwave-hits`)

    private final class CloudFetchRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [String] = []
        private var count: Int = 0
        private var enabled: Bool = true

        func setEnabled(_ value: Bool) {
            lock.lock()
            enabled = value
            lock.unlock()
        }

        func isEnabled() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return enabled
        }

        func record(_ url: URL) -> Int {
            lock.lock()
            defer { lock.unlock() }
            urls.append(url.absoluteString)
            count += 1
            return count
        }

        func snapshotURLs() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }

        func snapshotCount() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func reset() {
            lock.lock()
            urls.removeAll()
            count = 0
            lock.unlock()
        }
    }

    private func makeSyntheticCloudCatalogData(
        trackPrefix: String = "cloud-track",
        schemaVersion: Int = 1,
        algorithm: String = "prism-radio-v1",
        channelCount: Int = 4,
        trackCount: Int = 60,
        overrideFirstTrackId: String? = nil
    ) throws -> Data {
        let allChannels = Array(PrismRadioCatalogEngine.emergencyFallbackCatalog.channels.prefix(channelCount))
        let channelIds = allChannels.map(\.id)
        let dayparts = ["morning", "afternoon", "evening", "latenight"]
        let tracks: [PrismRadioCatalogTrack] = (0..<trackCount).map { idx in
            let id = (idx == 0 && overrideFirstTrackId != nil)
                ? overrideFirstTrackId!
                : "\(trackPrefix)-\(String(format: "%03d", idx))"
            return PrismRadioCatalogTrack(
                id: id,
                title: "Cloud Song \(idx)",
                artist: "Cloud Artist \(idx % 20)",
                album: "Cloud Edition",
                durationMs: 210_000,
                channels: channelIds.isEmpty ? ["curated-fm"] : channelIds,
                dayparts: dayparts
            )
        }
        let catalog = PrismRadioCatalog(
            schemaVersion: schemaVersion,
            scheduleAlgorithm: algorithm,
            timezone: "Asia/Shanghai",
            channels: allChannels,
            tracks: tracks
        )
        return try JSONEncoder().encode(catalog)
    }

    func testCloudCatalogSyncParsesPersistsOverridesBundledRespectsTTLAndDeduplicates() async throws {
        // Verify exact 3 China-fast CDN endpoints in race order.
        let endpoints = HitsScheduleRepository.radioCatalogMirrorEndpoints
        XCTAssertEqual(endpoints.count, 3)
        XCTAssertEqual(
            endpoints[0].url,
            "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json"
        )
        XCTAssertEqual(
            endpoints[1].url,
            "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json"
        )
        XCTAssertEqual(
            endpoints[2].url,
            "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/radio/radio-catalog-v1.json"
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prism-radio-cloud-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cacheURL = tempDir
            .appendingPathComponent("PrismRadio", isDirectory: true)
            .appendingPathComponent("radio-catalog-v1.json")

        let cloudData = try makeSyntheticCloudCatalogData(trackPrefix: "cloud-v1", trackCount: 64)
        let recorder = CloudFetchRecorder()
        recorder.setEnabled(false)

        let bundledEngine = PrismRadioCatalogEngine.loadFromBundle()
        XCTAssertTrue(bundledEngine.loadedFromBundle)

        let repo = HitsScheduleRepository(
            storageDirectory: tempDir,
            catalogEngine: bundledEngine,
            cloudCatalogCacheURL: cacheURL,
            cloudFetch: { url in
                guard recorder.isEnabled() else {
                    throw URLError(.notConnectedToInternet)
                }
                _ = recorder.record(url)
                if url.host == "cdn.jsdelivr.net" {
                    throw URLError(.timedOut)
                }
                if url.host == "fastly.jsdelivr.net" {
                    return cloudData
                }
                try await Task.sleep(nanoseconds: 500_000_000)
                return cloudData
            }
        )

        // Warm schedule cache before cloud sync: must serve bundled catalog synchronously.
        let iso = ISO8601DateFormatter()
        let midday = try XCTUnwrap(iso.date(from: "2026-12-21T04:00:00Z"))
        let beforeSchedule = await repo.fetchSchedule(channelId: "curated-fm", date: midday, forceRefresh: false)
        let firstBundledProgram = try XCTUnwrap(beforeSchedule?.programs.first)
        XCTAssertFalse(firstBundledProgram.id.contains("cloud-v1-"))
        // Drain any background refresh triggered by fetchSchedule while mock is still offline.
        let initialOfflineSync = await repo.refreshCloudCatalogIfNeeded(force: false)
        XCTAssertFalse(initialOfflineSync)

        // Enable cloud mock: sync succeeds via fastly fallback, persists UTF-8 JSON to disk, hot-swaps engine & clears schedule cache.
        recorder.setEnabled(true)
        let didSync = await repo.refreshCloudCatalogIfNeeded(force: false)
        XCTAssertTrue(didSync)
        XCTAssertTrue(repo.catalogEngine.loadedFromCloudCache)
        XCTAssertFalse(repo.catalogEngine.loadedFromBundle)
        XCTAssertEqual(repo.catalogEngine.catalog.tracks.count, 64)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))
        XCTAssertTrue(recorder.snapshotURLs().contains(where: { $0.contains("fastly.jsdelivr.net") }))

        let persistedData = try Data(contentsOf: cacheURL)
        let persistedEngine = try PrismRadioCatalogEngine.parse(data: persistedData, loadedFromCloudCache: true)
        XCTAssertEqual(persistedEngine.catalog.tracks.count, 64)

        let afterSchedule = await repo.fetchSchedule(channelId: "curated-fm", date: midday, forceRefresh: false)
        let firstCloudProgram = try XCTUnwrap(afterSchedule?.programs.first)
        XCTAssertTrue(
            firstCloudProgram.id.contains("cloud-v1-"),
            "Next schedule read must reflect hot-swapped cloud tracks immediately: \(firstCloudProgram.id)"
        )

        // Cold-start boot engine prioritizes valid cached cloud file ahead of bundled JSON.
        let booted = PrismRadioCatalogEngine.loadBootEngine(cacheURL: cacheURL)
        XCTAssertTrue(booted.loadedFromCloudCache)
        XCTAssertEqual(booted.catalog.tracks.count, 64)

        // 6-hour freshness TTL skips redundant refresh when force == false.
        recorder.reset()
        let skippedByTTL = await repo.refreshCloudCatalogIfNeeded(force: false)
        XCTAssertFalse(skippedByTTL)
        XCTAssertEqual(recorder.snapshotCount(), 0)

        // Concurrent force refreshes deduplicate into a single in-flight fetch wave.
        let dedupeRecorder = CloudFetchRecorder()
        let dedupeRepo = HitsScheduleRepository(
            storageDirectory: tempDir,
            catalogEngine: bundledEngine,
            cloudCatalogCacheURL: cacheURL,
            cloudFetch: { url in
                _ = dedupeRecorder.record(url)
                try await Task.sleep(nanoseconds: 80_000_000)
                return cloudData
            }
        )
        async let r1 = dedupeRepo.refreshCloudCatalogIfNeeded(force: true)
        async let r2 = dedupeRepo.refreshCloudCatalogIfNeeded(force: true)
        let (res1, res2) = await (r1, r2)
        XCTAssertTrue(res1)
        XCTAssertTrue(res2)
        XCTAssertLessThanOrEqual(dedupeRecorder.snapshotCount(), 3)
    }

    func testCloudCatalogSyncRejectsMalformedWrongSchemaAndAudiusWithoutOverwritingCache() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prism-radio-invalid-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let cacheURL = tempDir
            .appendingPathComponent("PrismRadio", isDirectory: true)
            .appendingPathComponent("radio-catalog-v1.json")

        let validData = try makeSyntheticCloudCatalogData(trackPrefix: "valid-cached", trackCount: 56)
        try FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try validData.write(to: cacheURL, options: .atomic)

        let invalidPayloads: [(label: String, data: Data)] = [
            ("empty", Data()),
            ("truncated", Data("{\"schema_version\":1,\"schedule_algorithm\":\"prism-radio-v1\",\"tracks\":[".utf8)),
            ("wrong_schema", try makeSyntheticCloudCatalogData(schemaVersion: 2, trackCount: 60)),
            ("wrong_algorithm", try makeSyntheticCloudCatalogData(algorithm: "legacy-hits-v0", trackCount: 60)),
            ("too_few_channels", try makeSyntheticCloudCatalogData(channelCount: 3, trackCount: 60)),
            ("too_few_tracks", try makeSyntheticCloudCatalogData(trackCount: 49)),
            ("audius_track_id", try makeSyntheticCloudCatalogData(trackCount: 60, overrideFirstTrackId: "audius-dead-999")),
        ]

        for entry in invalidPayloads {
            XCTAssertThrowsError(
                try PrismRadioCatalogEngine.parse(data: entry.data),
                "parse(data:) must reject invalid payload: \(entry.label)"
            )

            let payload = entry.data
            let repo = HitsScheduleRepository(
                storageDirectory: tempDir,
                cloudCatalogCacheURL: cacheURL,
                cloudFetch: { _ in payload }
            )
            XCTAssertTrue(repo.catalogEngine.loadedFromCloudCache)
            XCTAssertEqual(repo.catalogEngine.catalog.tracks.first?.id, "valid-cached-000")

            let updated = await repo.refreshCloudCatalogIfNeeded(force: true)
            XCTAssertFalse(updated, "refreshCloudCatalogIfNeeded must reject invalid payload: \(entry.label)")
            XCTAssertEqual(
                repo.catalogEngine.catalog.tracks.first?.id,
                "valid-cached-000",
                "Invalid cloud payload (\(entry.label)) must not overwrite active engine"
            )
            let onDisk = try Data(contentsOf: cacheURL)
            XCTAssertEqual(
                onDisk,
                validData,
                "Invalid cloud payload (\(entry.label)) must not overwrite valid disk cache"
            )
        }
    }

    func testCloudCatalogSyncOfflineAndFailedFetchPreservesBundledOrCachedEngine() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prism-radio-offline-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let missingCacheURL = tempDir
            .appendingPathComponent("PrismRadio", isDirectory: true)
            .appendingPathComponent("radio-catalog-v1.json")

        // 1. Offline cold start with no disk cache falls back to bundled catalog cleanly.
        let repo = HitsScheduleRepository(
            storageDirectory: tempDir,
            cloudCatalogCacheURL: missingCacheURL,
            cloudFetch: { _ in throw URLError(.notConnectedToInternet) }
        )
        XCTAssertTrue(repo.catalogEngine.loadedFromBundle)
        XCTAssertFalse(repo.catalogEngine.loadedFromCloudCache)

        let updated = await repo.refreshCloudCatalogIfNeeded(force: true)
        XCTAssertFalse(updated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingCacheURL.path))
        XCTAssertTrue(repo.catalogEngine.loadedFromBundle)

        let iso = ISO8601DateFormatter()
        let midday = try XCTUnwrap(iso.date(from: "2026-12-21T04:00:00Z"))
        let schedule = await repo.fetchSchedule(channelId: "curated-fm", date: midday, forceRefresh: false)
        let unwrapped = try XCTUnwrap(schedule)
        XCTAssertEqual(unwrapped.programs.count, 339)

        // 2. Offline refresh when valid disk cache exists preserves cached engine with zero crash.
        let validData = try makeSyntheticCloudCatalogData(trackPrefix: "offline-cached", trackCount: 55)
        try FileManager.default.createDirectory(
            at: missingCacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try validData.write(to: missingCacheURL, options: .atomic)

        let cachedRepo = HitsScheduleRepository(
            storageDirectory: tempDir,
            cloudCatalogCacheURL: missingCacheURL,
            cloudFetch: { _ in throw URLError(.notConnectedToInternet) }
        )
        XCTAssertTrue(cachedRepo.usesCuratedRadioCatalog)
        XCTAssertTrue(cachedRepo.catalogEngine.loadedFromCloudCache)
        let cachedRefresh = await cachedRepo.refreshCloudCatalogIfNeeded(force: true)
        XCTAssertFalse(cachedRefresh)
        XCTAssertEqual(cachedRepo.catalogEngine.catalog.tracks.first?.id, "offline-cached-000")

        // 3. Cold-start repository backed by a fresh valid cache honors 6h TTL (skips CDN when force == false),
        // and legacy customFetch repositories opt out of curated cloud catalog sync.
        let coldRecorder = CloudFetchRecorder()
        let coldTtlRepo = HitsScheduleRepository(
            storageDirectory: tempDir,
            cloudCatalogCacheURL: missingCacheURL,
            cloudFetch: { url in
                _ = coldRecorder.record(url)
                return validData
            }
        )
        let skippedOnColdBoot = await coldTtlRepo.refreshCloudCatalogIfNeeded(force: false)
        XCTAssertFalse(skippedOnColdBoot)
        XCTAssertEqual(coldRecorder.snapshotCount(), 0)

        let legacyRepo = HitsScheduleRepository(
            storageDirectory: tempDir,
            fetch: { _ in "{}" }
        )
        XCTAssertFalse(legacyRepo.usesCuratedRadioCatalog)
    }
}
