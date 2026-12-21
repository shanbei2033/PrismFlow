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

    // MARK: - 2. Settings Backward Compatibility & Auto-Skip Cap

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

    func testAutoSkipPolicyAdvancesCleanlyAndStopsAtMaxConsecutiveSkips() {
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

        var failed: Set<String> = ["slot-0"]
        let firstSkip = PrismRadioSkipPolicy.nextPlayableProgram(
            after: programs[0],
            in: programs,
            failedIds: failed,
            consecutiveSkips: 0
        )
        XCTAssertEqual(firstSkip?.id, "slot-1")

        // Skip wraps cleanly from last slot back to first non-failed slot.
        failed.insert("slot-9")
        let wrappedSkip = PrismRadioSkipPolicy.nextPlayableProgram(
            after: programs[9],
            in: programs,
            failedIds: failed,
            consecutiveSkips: 5
        )
        XCTAssertEqual(wrappedSkip?.id, "slot-1")

        // Halts strictly at maxConsecutiveSkips == 6 to prevent offline infinite loops.
        XCTAssertEqual(PrismRadioSkipPolicy.maxConsecutiveSkips, 6)
        let capped = PrismRadioSkipPolicy.nextPlayableProgram(
            after: programs[1],
            in: programs,
            failedIds: failed,
            consecutiveSkips: 6
        )
        XCTAssertNil(capped)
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
}
