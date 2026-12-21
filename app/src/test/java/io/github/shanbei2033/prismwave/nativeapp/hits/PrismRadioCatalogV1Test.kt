package io.github.shanbei2033.prismwave.nativeapp.hits

import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import io.github.shanbei2033.prismwave.nativeapp.catalog.DesktopNetEaseLyrics
import io.github.shanbei2033.prismwave.nativeapp.catalog.LyricHttpResult
import io.github.shanbei2033.prismwave.nativeapp.catalog.OfficialOnlineLyrics
import io.github.shanbei2033.prismwave.nativeapp.catalog.OnlineLyricCandidate
import io.github.shanbei2033.prismwave.nativeapp.catalog.OnlineLyricSources
import io.github.shanbei2033.prismwave.nativeapp.catalog.PublicKugouLrcLyrics
import io.github.shanbei2033.prismwave.nativeapp.catalog.PublicQqLrcLyrics
import io.github.shanbei2033.prismwave.nativeapp.catalog.PublicSearchResponse
import io.github.shanbei2033.prismwave.nativeapp.catalog.mergeCustomLyricCandidates
import io.github.shanbei2033.prismwave.nativeapp.catalog.parseLrclibCustomCandidates
import io.github.shanbei2033.prismwave.nativeapp.playback.NativeStation
import io.github.shanbei2033.prismwave.nativeapp.playback.ResolvedRadioStream
import io.github.shanbei2033.prismwave.nativeapp.playback.StationController
import io.github.shanbei2033.prismwave.nativeapp.ui.PrismAppLanguage
import io.github.shanbei2033.prismwave.nativeapp.ui.prismLanguageOptionLabel
import io.github.shanbei2033.prismwave.nativeapp.ui.prismLyricSourceDisplayLabel
import java.io.File
import java.lang.reflect.Proxy
import java.time.Instant
import java.time.LocalDate
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismRadioCatalogV1Test {

    private fun readCatalogAssetJson(): String {
        val candidates = listOf(
            File("app/src/main/assets/radio-catalog-v1.json"),
            File("src/main/assets/radio-catalog-v1.json"),
        )
        val file = candidates.firstOrNull { it.isFile }
            ?: error("Could not locate radio-catalog-v1.json from ${File(".").absolutePath}")
        return file.readText(Charsets.UTF_8)
    }

    @Test
    fun catalogAssetMatchesSchemaChannelsDaypartsAndZeroAudiusUrls() {
        val raw = readCatalogAssetJson()
        assertFalse("Catalog must never include dead audius links", raw.contains("audius", ignoreCase = true))
        assertFalse("Catalog must not embed http/https stream URLs", raw.contains("http://", ignoreCase = true))
        assertFalse("Catalog must not embed https stream URLs", raw.contains("https://", ignoreCase = true))

        val catalog = parsePrismRadioCatalog(raw)
        assertEquals(1, catalog.schemaVersion)
        assertEquals("prism-radio-v1", catalog.scheduleAlgorithm)
        assertEquals("Asia/Shanghai", catalog.timezone)

        val expectedChannelIds = listOf("curated-fm", "cpop-fm", "western-fm", "night-citypop-fm")
        assertEquals(expectedChannelIds, catalog.channels.map { it.id })
        assertTrue(catalog.channels.first { it.id == "curated-fm" }.usesDayparts)
        catalog.channels.forEach { ch ->
            assertTrue("Missing zh-Hans name for ${ch.id}", ch.nameZhHans.isNotBlank())
            assertTrue("Missing zh-Hant name for ${ch.id}", ch.nameZhHant.isNotBlank())
            assertTrue("Missing en name for ${ch.id}", ch.nameEn.isNotBlank())
            assertTrue("Missing zh-Hans tagline for ${ch.id}", ch.taglineZhHans.isNotBlank())
            assertTrue("Missing zh-Hant tagline for ${ch.id}", ch.taglineZhHant.isNotBlank())
            assertTrue("Missing en tagline for ${ch.id}", ch.taglineEn.isNotBlank())
        }

        val uniqueIds = catalog.tracks.map { it.id }.toSet()
        assertEquals("Catalog tracks must have unique IDs", catalog.tracks.size, uniqueIds.size)

        for (channelId in expectedChannelIds) {
            val count = catalog.tracks.count { channelId in it.channels }
            assertTrue("Channel $channelId must have >= 50 tracks (got $count)", count >= 50)
        }

        val curatedTracks = catalog.tracks.filter { "curated-fm" in it.channels }
        for (dp in PrismRadioDaypart.entries) {
            val count = curatedTracks.count { dp.key in it.dayparts }
            assertTrue("curated-fm daypart '${dp.key}' must have >= 30 tracks (got $count)", count >= 30)
        }
    }

    @Test
    fun prismRadioV1ScheduleIsDeterministicCoversFullBeijingDayAndEnforcesArtistSpacing() {
        val raw = readCatalogAssetJson()
        val catalog = parsePrismRadioCatalog(raw)
        val engine = PrismRadioCatalogEngine.fromJson(raw)
        val trackMap = catalog.tracks.associateBy { it.id }

        // Bit-exact Golden Cross-Platform Test Vectors from PRISM-RADIO-V1-SPEC.md §5 (2026-12-21, Asia/Shanghai).
        assertEquals(0xcbf29ce484222325uL, prismRadioFnv1a64(""))
        assertEquals(0x3CDBB6DF07048C0DuL, prismRadioFnv1a64("curated-fm:2026-12-21"))
        assertEquals(0x5086F05D7C359365uL, prismRadioFnv1a64("cpop-fm:2026-12-21"))
        assertEquals(0xD544439962B28449uL, prismRadioFnv1a64("western-fm:2026-12-21"))
        assertEquals(0x03B2486AD2E5742EuL, prismRadioFnv1a64("night-citypop-fm:2026-12-21"))

        val curatedRng = PrismRadioSplitMix64(0x3CDBB6DF07048C0DuL)
        assertEquals(0xCA2795A48E2CBA56uL, curatedRng.nextULong())
        assertEquals(0xA41627672F43843BuL, curatedRng.nextULong())
        assertEquals(0xA4D6E250EFB51151uL, curatedRng.nextULong())

        val cpopRng = PrismRadioSplitMix64(0x5086F05D7C359365uL)
        assertEquals(0x96428A1394C55A2BuL, cpopRng.nextULong())
        assertEquals(0x586D7FA05161512EuL, cpopRng.nextULong())
        assertEquals(0x1F55E63B8A604A69uL, cpopRng.nextULong())

        val westernRng = PrismRadioSplitMix64(0xD544439962B28449uL)
        assertEquals(0xCAE6EA898C1FA627uL, westernRng.nextULong())
        assertEquals(0x6475DE094367DBC6uL, westernRng.nextULong())
        assertEquals(0x51526E448EEAAE12uL, westernRng.nextULong())

        val nightRng = PrismRadioSplitMix64(0x03B2486AD2E5742EuL)
        assertEquals(0x2091E134EBCE752CuL, nightRng.nextULong())
        assertEquals(0x62A5E1EEBD9FF255uL, nightRng.nextULong())
        assertEquals(0xAFA89448D2C6A0F9uL, nightRng.nextULong())

        // Verify exact slot counts, first 5 emitted tracks per channel, and curated-fm daypart first slots.
        val day1 = LocalDate.of(2026, 12, 21)
        val curatedGolden = engine.generateScheduleForDate("curated-fm", day1)
        assertEquals(339, curatedGolden.programs.size)
        assertEquals(
            listOf(
                "cpop-eason-tuofeilun",
                "cpop-jjlin-tashuo",
                "cpop-davidtao-liusha",
                "west-cas-apocalypse",
                "night-utada-first-love",
            ),
            curatedGolden.programs.take(5).map { it.id },
        )
        assertEquals("west-bruno-locked-out-of-heaven", curatedGolden.programs[81].id)
        assertEquals("cpop-jay-feng", curatedGolden.programs[162].id)
        assertEquals("night-anri-remember-summer-days", curatedGolden.programs[257].id)
        assertEquals("west-bruno-leave-the-door-open", curatedGolden.programs[318].id)

        val cpopGolden = engine.generateScheduleForDate("cpop-fm", day1)
        assertEquals(329, cpopGolden.programs.size)
        assertEquals(
            listOf(
                "cpop-stefanie-yujian",
                "cpop-faye-congcongnanian",
                "cpop-jjlin-jiangnan",
                "cpop-jacky-wenbie",
                "cpop-khalil-sanrenyou",
            ),
            cpopGolden.programs.take(5).map { it.id },
        )

        val westernGolden = engine.generateScheduleForDate("western-fm", day1)
        assertEquals(351, westernGolden.programs.size)
        assertEquals(
            listOf(
                "west-daftpunk-instant-crush",
                "west-wham-last-christmas",
                "west-harrystyles-watermelon-sugar",
                "west-billie-bad-guy",
                "west-adele-easy-on-me",
            ),
            westernGolden.programs.take(5).map { it.id },
        )
        assertEquals(180_000L, westernGolden.programs[2].durationMs)

        val nightGolden = engine.generateScheduleForDate("night-citypop-fm", day1)
        assertEquals(337, nightGolden.programs.size)
        assertEquals(
            listOf(
                "night-sza-good-days",
                "night-nujabes-aruarian-dance",
                "night-yoasobi-idol",
                "night-lamp-yume-utsutsu",
                "night-anri-shyness-boy",
            ),
            nightGolden.programs.take(5).map { it.id },
        )

        // Daypart boundary mapping across Beijing 24h clock.
        assertEquals(PrismRadioDaypart.LATENIGHT, PrismRadioDaypart.forBeijingMinutesOfDay(0))
        assertEquals(PrismRadioDaypart.LATENIGHT, PrismRadioDaypart.forBeijingMinutesOfDay(5 * 60 + 59))
        assertEquals(PrismRadioDaypart.MORNING, PrismRadioDaypart.forBeijingMinutesOfDay(6 * 60))
        assertEquals(PrismRadioDaypart.MORNING, PrismRadioDaypart.forBeijingMinutesOfDay(11 * 60 + 29))
        assertEquals(PrismRadioDaypart.AFTERNOON, PrismRadioDaypart.forBeijingMinutesOfDay(11 * 60 + 30))
        assertEquals(PrismRadioDaypart.AFTERNOON, PrismRadioDaypart.forBeijingMinutesOfDay(17 * 60 + 59))
        assertEquals(PrismRadioDaypart.EVENING, PrismRadioDaypart.forBeijingMinutesOfDay(18 * 60))
        assertEquals(PrismRadioDaypart.EVENING, PrismRadioDaypart.forBeijingMinutesOfDay(22 * 60 + 29))
        assertEquals(PrismRadioDaypart.LATENIGHT, PrismRadioDaypart.forBeijingMinutesOfDay(22 * 60 + 30))
        assertEquals(PrismRadioDaypart.LATENIGHT, PrismRadioDaypart.forBeijingMinutesOfDay(23 * 60 + 59))

        val day2 = LocalDate.of(2026, 12, 22)
        val day1Start = day1.atStartOfDay().toInstant(PRISM_RADIO_BEIJING_OFFSET)
        val day1End = day2.atStartOfDay().toInstant(PRISM_RADIO_BEIJING_OFFSET)

        for (channel in catalog.channels) {
            val s1a = engine.generateScheduleForDate(channel.id, day1)
            val s1b = engine.generateScheduleForDate(channel.id, day1)
            val s2 = engine.generateScheduleForDate(channel.id, day2)

            assertEquals("Schedule must be deterministic for ${channel.id}", s1a.programs, s1b.programs)
            assertNotEquals(
                "Adjacent Beijing dates must rotate order for ${channel.id}",
                s1a.programs.take(15).map { it.id },
                s2.programs.take(15).map { it.id },
            )
            assertTrue("Schedule for ${channel.id} must be non-empty", s1a.programs.isNotEmpty())
            assertEquals(day1Start, s1a.programs.first().window.start)
            assertEquals(day1End, s1a.programs.last().window.end)

            // Contiguous 24h windows, PRISM-FM provider, online://radio/ URI, duration floor >= 180s, 0 audius.
            for (i in s1a.programs.indices) {
                val p = s1a.programs[i]
                assertEquals(PRISM_FM_PROVIDER, p.provider)
                assertEquals("online://radio/${channel.id}/${p.id}", p.audioUrl)
                assertFalse(p.audioUrl.orEmpty().contains("audius", ignoreCase = true))
                assertTrue("Duration floor >= 180s failed for ${p.id}", p.durationMs >= PRISM_RADIO_MIN_DURATION_MS)
                if (i > 0) {
                    assertEquals(s1a.programs[i - 1].window.end, p.window.start)
                }
            }

            // 3-track artist spacing rule (no artist repeats within the previous 3 tracks).
            val artists = s1a.programs.map { it.artist.trim().lowercase(Locale.ROOT) }
            for (i in artists.indices) {
                val windowStart = (i - PRISM_RADIO_ARTIST_SPACING).coerceAtLeast(0)
                for (prev in windowStart until i) {
                    assertNotEquals(
                        "Artist spacing violated on ${channel.id} at index $i (${artists[i]})",
                        artists[prev],
                        artists[i],
                    )
                }
            }

            // Daypart consistency for curated-fm.
            if (channel.usesDayparts) {
                for (program in s1a.programs) {
                    val expectedDaypart = PrismRadioDaypart.forInstant(program.window.start)
                    val catalogTrack = trackMap[program.id]
                    assertNotNull("Unknown track ${program.id}", catalogTrack)
                    assertTrue(
                        "curated-fm emitted ${program.id} at ${program.window.start} outside daypart ${expectedDaypart.key}",
                        expectedDaypart.key in catalogTrack!!.dayparts,
                    )
                }
            }

            // Beijing midnight rollover expires previous Beijing schedule cleanly even though UTC date is still day1.
            assertEquals(HitsStatus.LIVE, s1a.position(day1Start.plusSeconds(30)).status)
            assertEquals(HitsStatus.SCHEDULE_EXPIRED, s1a.position(day1End.plusSeconds(1)).status)
        }
    }

    @Test
    fun stationControllerAutoSkipsBadPrismFmTracksUpToSixAndSwitchesChannelsCleanly() = runBlocking(Dispatchers.Unconfined) {
        val playedIds = mutableListOf<String>()
        var currentMediaItem: MediaItem? = null
        val player = Proxy.newProxyInstance(
            Player::class.java.classLoader,
            arrayOf(Player::class.java),
        ) { _, method, args ->
            when (method.name) {
                "getMediaItemCount" -> if (currentMediaItem == null) 0 else 1
                "getMediaItemAt" -> currentMediaItem
                "getCurrentMediaItem" -> currentMediaItem
                "getCurrentMediaItemIndex" -> 0
                "getCurrentPosition" -> 0L
                "getPlayWhenReady" -> true
                "getPlaybackState" -> Player.STATE_READY
                "getRepeatMode" -> Player.REPEAT_MODE_OFF
                "getShuffleModeEnabled" -> false
                "setMediaItem" -> {
                    val item = args[0] as MediaItem
                    currentMediaItem = item
                    playedIds += item.mediaId
                    null
                }
                "clearMediaItems" -> {
                    currentMediaItem = null
                    null
                }
                else -> when (method.returnType) {
                    java.lang.Boolean.TYPE -> false
                    java.lang.Integer.TYPE -> 0
                    java.lang.Long.TYPE -> 0L
                    else -> null
                }
            }
        } as Player

        val raw = readCatalogAssetJson()
        val engine = PrismRadioCatalogEngine.fromJson(raw)
        val base = Instant.parse("2026-12-21T06:00:00Z") // 14:00 Beijing afternoon
        val programs = (1..9).map { idx ->
            HitsProgram(
                id = "track-$idx",
                title = "Song $idx",
                artist = "Artist $idx",
                album = "Album $idx",
                provider = PRISM_FM_PROVIDER,
                audioUrl = "online://radio/curated-fm/track-$idx",
                coverUrl = null,
                window = HitsWindow(base.plusSeconds((idx - 1) * 180L), base.plusSeconds(idx * 180L)),
                durationMs = 180_000L,
                providerTrackId = "track-$idx",
            )
        }
        val testSchedule = HitsSchedule(
            date = LocalDate.of(2026, 12, 21),
            programs = programs,
            zoneOffset = PRISM_RADIO_BEIJING_OFFSET,
        )

        // Part 1: track-1 and track-2 fail resolution -> auto-skips silently to track-3 and prewarms track-4 cover + audio.
        val resolvedCalls = mutableListOf<String>()
        val precachedIds = mutableListOf<String>()
        val coverResolvedIds = mutableListOf<String>()
        val controller = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { prog, _ ->
                resolvedCalls += prog.id
                if (prog.id == "track-1" || prog.id == "track-2") null
                else ResolvedRadioStream("https://cn.example/${prog.id}.mp3")
            },
            isProgramCached = { false },
            precacheProgram = { prog, _ -> precachedIds += prog.id },
            nowProvider = { base.plusSeconds(10) },
            startTicker = false,
            buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
            radioCatalog = engine,
            resolveProgramCover = { prog ->
                coverResolvedIds += prog.id
                "https://covers.example/${prog.id}.jpg"
            },
        )
        try {
            controller.setScheduleForTest(testSchedule)
            controller.start()
            repeat(3) { yield() }
            assertTrue(controller.active)
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            assertEquals("track-3", NativeStation.state.value.position?.current?.id)
            assertTrue("Expected track-3 to play after auto-skipping 1 & 2", "hits:track-3" in playedIds)
            assertTrue("Expected track-4 audio to be prewarmed", "track-4" in precachedIds)
            assertTrue("Expected track-4 cover to be pre-resolved", "track-4" in coverResolvedIds)
            // Failed tracks 1 & 2 must never reappear in upcoming while auto-skip override is active.
            val upcomingIds = NativeStation.state.value.upcoming.map { it.id }
            assertFalse("Failed track-1 must be excluded from upcoming", "track-1" in upcomingIds)
            assertFalse("Failed track-2 must be excluded from upcoming", "track-2" in upcomingIds)
            // Redundant start() while active must preserve auto-skip override without wiping state.
            controller.start()
            assertEquals("track-3", NativeStation.state.value.position?.current?.id)

            // Switching channels while active cancels any in-flight refresh, regenerates live schedule, and stays active.
            controller.refresh()
            controller.selectChannel("cpop-fm")
            repeat(3) { yield() }
            assertTrue(controller.active)
            assertEquals("cpop-fm", controller.currentChannelId)
            assertEquals("cpop-fm", NativeStation.state.value.channelId)
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            assertEquals(4, NativeStation.state.value.channels.size)
        } finally {
            controller.close()
        }

        // Part 2: Every track fails -> capped strictly at 6 consecutive auto-skips (7 total attempts), then PLAYBACK_FAILED.
        val allFailAttempts = mutableListOf<String>()
        val failingController = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { prog, _ ->
                allFailAttempts += prog.id
                null
            },
            isProgramCached = { false },
            nowProvider = { base.plusSeconds(10) },
            startTicker = false,
            buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
            radioCatalog = engine,
            resolveProgramCover = { null },
            maxConsecutiveAutoSkips = 6,
        )
        try {
            failingController.setScheduleForTest(testSchedule)
            failingController.start()
            repeat(3) { yield() }
            assertEquals(
                "Expected initial attempt + 6 auto-skips = 7 resolution attempts",
                listOf("track-1", "track-2", "track-3", "track-4", "track-5", "track-6", "track-7"),
                allFailAttempts,
            )
            assertEquals(HitsStatus.PLAYBACK_FAILED, NativeStation.state.value.position?.status)
        } finally {
            failingController.close()
        }
    }

    @Test
    fun artistOnlyLyricSearchSurfacesOriginalJapaneseTitlesAcrossProviders() = runBlocking {
        val lrclibJson = """[
          {
            "id": 1001,
            "trackName": "夜に駆ける",
            "artistName": "YOASOBI",
            "albumName": "THE BOOK",
            "duration": 261.0,
            "instrumental": false,
            "syncedLyrics": "[00:01.00]沈むように溶けてゆくように"
          },
          {
            "id": 1002,
            "trackName": "アイドル",
            "artistName": "YOASOBI",
            "albumName": "THE BOOK 3",
            "duration": 213.0,
            "instrumental": false,
            "syncedLyrics": "[00:01.00]無敵の笑顔で荒らすメディア"
          }
        ]"""
        val lrclibCandidates = parseLrclibCustomCandidates(
            body = lrclibJson.toByteArray(Charsets.UTF_8),
            queryTitle = null,
            queryArtist = "YOASOBI",
            artistOnly = true,
        )
        assertEquals(2, lrclibCandidates.size)
        assertEquals("夜に駆ける", lrclibCandidates[0].title)
        assertTrue(lrclibCandidates[0].synced)

        val netEaseJson = """{
          "code": 200,
          "result": {
            "songs": [
              {
                "id": 1409311773,
                "name": "夜に駆ける",
                "ar": [{"name": "YOASOBI"}],
                "al": {"name": "夜に駆ける"},
                "dt": 261000
              },
              {
                "id": 1472480890,
                "name": "群青",
                "ar": [{"name": "YOASOBI"}],
                "al": {"name": "群青"},
                "dt": 248000
              }
            ]
          }
        }"""
        val qqJson = """{
          "code": 0,
          "data": {
            "song": {
              "list": [
                {
                  "mid": "001YOASOBI01",
                  "name": "夜に駆ける",
                  "singer": [{"name": "YOASOBI"}],
                  "album": {"name": "THE BOOK"},
                  "interval": 261
                }
              ]
            }
          }
        }"""
        val kugouJson = """{
          "data": {
            "lists": [
              {
                "FileHash": "0123456789ABCDEF0123456789ABCDEF",
                "SongName": "怪獣の花唄",
                "SingerName": "YOASOBI",
                "Duration": 225
              }
            ]
          }
        }"""

        var capturedLrclibUrl = ""
        val mockLrclib = OfficialOnlineLyrics(
            rawSearchTransport = { url ->
                capturedLrclibUrl = url.toString()
                LyricHttpResult(200, "application/json", lrclibJson.toByteArray(Charsets.UTF_8))
            },
            clientSpacingMs = 0L,
        )
        val mockNetEase = DesktopNetEaseLyrics(
            request = { LyricHttpResult(200, "application/json", netEaseJson.toByteArray(Charsets.UTF_8)) },
            spacingMs = 0L,
        )
        val mockQq = PublicQqLrcLyrics(
            transport = { _, _ -> PublicSearchResponse(200, qqJson) },
        )
        val mockKugou = PublicKugouLrcLyrics(
            transport = { _, _ -> PublicSearchResponse(200, kugouJson) },
        )

        val results = OnlineLyricSources.searchCustomCandidates(
            title = "Racing into the Night", // Translated title ignored when artistOnly = true!
            artist = "YOASOBI",
            artistOnly = true,
            netEase = mockNetEase,
            qqPublicLrc = mockQq,
            kugouPublicLrc = mockKugou,
            lrclib = mockLrclib,
        )
        assertTrue("Artist-only LRCLIB URL must query by artist_name", capturedLrclibUrl.contains("artist_name=YOASOBI"))
        assertFalse("Artist-only LRCLIB URL must not constrain translated track_name", capturedLrclibUrl.contains("track_name="))
        assertTrue("Original Japanese title 夜に駆ける must appear", results.any { it.title == "夜に駆ける" })
        assertTrue("Cross-source results must include multiple providers", results.map { it.source }.distinct().size >= 3)

        // Deduplication check on mergeCustomLyricCandidates.
        val deduped = mergeCustomLyricCandidates(
            batches = listOf(
                listOf(
                    OnlineLyricCandidate("a1", "夜に駆ける", "YOASOBI", source = "网易云音乐"),
                    OnlineLyricCandidate("a2", "夜に駆ける", "YOASOBI", source = "网易云音乐"),
                ),
            ),
            queryTitle = "",
            queryArtist = "YOASOBI",
            artistOnly = true,
        )
        assertEquals(1, deduped.size)
    }

    @Test
    fun listStyleLanguagePickerLabelsLocalizeCleanly() {
        assertEquals("跟随系统", prismLanguageOptionLabel(PrismAppLanguage.System, PrismAppLanguage.ZhHans))
        assertEquals("跟隨系統", prismLanguageOptionLabel(PrismAppLanguage.System, PrismAppLanguage.ZhHant))
        assertEquals("System", prismLanguageOptionLabel(PrismAppLanguage.System, PrismAppLanguage.En))
        assertEquals("简体中文", prismLanguageOptionLabel(PrismAppLanguage.ZhHans, PrismAppLanguage.En))
        assertEquals("繁體中文", prismLanguageOptionLabel(PrismAppLanguage.ZhHant, PrismAppLanguage.ZhHans))
        assertEquals("English", prismLanguageOptionLabel(PrismAppLanguage.En, PrismAppLanguage.ZhHans))

        assertEquals("NetEase Cloud Music", prismLyricSourceDisplayLabel("网易云音乐", PrismAppLanguage.En))
        assertEquals("網易雲音樂", prismLyricSourceDisplayLabel("网易云音乐", PrismAppLanguage.ZhHant))
        assertEquals("QQ Music", prismLyricSourceDisplayLabel("QQ 音乐", PrismAppLanguage.En))
        assertEquals("Kugou Music", prismLyricSourceDisplayLabel("酷狗音乐", PrismAppLanguage.En))
        assertEquals("LRCLIB", prismLyricSourceDisplayLabel("LRCLIB", PrismAppLanguage.En))
    }
}
