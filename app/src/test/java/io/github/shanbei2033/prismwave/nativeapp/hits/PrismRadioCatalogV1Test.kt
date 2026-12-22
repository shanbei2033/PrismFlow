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
import java.io.IOException
import java.lang.reflect.Proxy
import java.nio.file.Files
import java.time.Instant
import java.time.LocalDate
import java.util.Locale
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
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
    fun stationControllerDoesNotAutoSkipOnFailureSupportsRetryRollsOverNaturallyAndSwitchesChannels() = runBlocking(Dispatchers.Unconfined) {
        val playedIds = mutableListOf<String>()
        var currentMediaItem: MediaItem? = null
        var pauseCalls = 0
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
                "pause" -> {
                    pauseCalls++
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
        val programs = (1..5).map { idx ->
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

        var clockNow = base.plusSeconds(10)
        var track1Available = false
        var track1Gate: CompletableDeferred<ResolvedRadioStream?>? = null
        val resolvedCalls = mutableListOf<String>()
        val precachedIds = mutableListOf<String>()
        val coverResolvedIds = mutableListOf<String>()
        val controller = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { prog, excluded ->
                resolvedCalls += prog.id
                if (prog.id == "track-1") {
                    val gate = track1Gate
                    if (gate != null) {
                        gate.await()
                    } else if (!track1Available || excluded.isNotEmpty()) {
                        null
                    } else {
                        ResolvedRadioStream("https://cn.example/${prog.id}.mp3")
                    }
                } else {
                    ResolvedRadioStream("https://cn.example/${prog.id}.mp3")
                }
            },
            isProgramCached = { false },
            precacheProgram = { prog, _ -> precachedIds += prog.id },
            nowProvider = { clockNow },
            startTicker = false,
            buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
            radioCatalog = engine,
            resolveProgramCover = { prog ->
                coverResolvedIds += prog.id
                "https://covers.example/${prog.id}.jpg"
            },
        )
        try {
            // Part 1: Current scheduled live track fails to resolve -> MUST NOT auto-skip to track-2!
            controller.setScheduleForTest(testSchedule)
            controller.start()
            repeat(3) { yield() }
            assertTrue("Station should remain active waiting for Retry or next program", controller.active)
            assertEquals("Must only attempt the current scheduled track, never auto-skip", listOf("track-1"), resolvedCalls)
            assertTrue("Must not start playback of any subsequent track", playedIds.isEmpty())
            assertTrue("Player must be paused cleanly on failure", pauseCalls >= 1)
            assertEquals(null, currentMediaItem)
            assertEquals(HitsStatus.PLAYBACK_FAILED, NativeStation.state.value.position?.status)
            assertEquals("track-1", NativeStation.state.value.position?.current?.id)
            assertFalse("Failed state must not stay stuck in buffering", NativeStation.state.value.buffering)
            assertTrue(
                "Upcoming list should still show subsequent scheduled programs",
                NativeStation.state.value.upcoming.any { it.id == "track-2" },
            )

            // Subsequent ticks within track-1's window must keep PLAYBACK_FAILED on track-1 without skipping.
            clockNow = base.plusSeconds(60)
            controller.tickNow()
            repeat(2) { yield() }
            assertEquals(listOf("track-1"), resolvedCalls)
            assertEquals(HitsStatus.PLAYBACK_FAILED, NativeStation.state.value.position?.status)
            assertEquals("track-1", NativeStation.state.value.position?.current?.id)

            // Part 2: Manual retry() clears error state immediately while resolving, then plays track-1 when available.
            val retryGate = CompletableDeferred<ResolvedRadioStream?>()
            track1Gate = retryGate
            controller.retry()
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            assertTrue("Retry should indicate buffering while resolving", NativeStation.state.value.buffering)
            retryGate.complete(ResolvedRadioStream("https://cn.example/track-1.mp3"))
            track1Gate = null
            track1Available = true
            repeat(3) { yield() }
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            assertEquals("track-1", NativeStation.state.value.position?.current?.id)
            assertEquals(listOf("hits:track-1"), playedIds)
            assertTrue("Expected track-2 audio to be prewarmed once track-1 is live", "track-2" in precachedIds)

            // Part 3: Playback error on track-1 when alternate URL fails -> pauses cleanly & stays on track-1 (NO auto-skip!).
            val pauseBeforeError = pauseCalls
            controller.handleActivePlaybackError()
            repeat(3) { yield() }
            assertTrue("Player must be paused on unrecoverable playback error", pauseCalls > pauseBeforeError)
            assertEquals(null, currentMediaItem)
            assertEquals(HitsStatus.PLAYBACK_FAILED, NativeStation.state.value.position?.status)
            assertEquals("track-1", NativeStation.state.value.position?.current?.id)
            assertEquals("Playback error must NOT auto-skip to track-2", listOf("hits:track-1"), playedIds)

            // Part 4: Natural live-window rollover (now >= track-1.window.end) automatically advances to & plays track-2!
            clockNow = base.plusSeconds(181)
            controller.tickNow()
            repeat(3) { yield() }
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            assertEquals("track-2", NativeStation.state.value.position?.current?.id)
            assertEquals(listOf("hits:track-1", "hits:track-2"), playedIds)
            assertTrue("Expected track-3 audio to be prewarmed", "track-3" in precachedIds)
            assertTrue("Expected track-3 cover to be pre-resolved", "track-3" in coverResolvedIds)

            // Part 5: Switching channels while active cancels in-flight refresh, regenerates live schedule, and stays active.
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
    }

    @Test
    fun stationControllerClearsGhostAudioOnRolloverIgnoresStaleTrackErrorAndInvalidatesCacheOnFailureAndRetry() = runBlocking(Dispatchers.Unconfined) {
        val playedIds = mutableListOf<String>()
        var currentMediaItem: MediaItem? = null
        var pauseCalls = 0
        var clearCalls = 0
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
                "pause" -> {
                    pauseCalls++
                    null
                }
                "clearMediaItems" -> {
                    clearCalls++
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

        val base = Instant.parse("2026-12-21T06:00:00Z")
        val programs = (1..3).map { idx ->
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

        var clockNow = base.plusSeconds(10)
        var track2Gate: CompletableDeferred<ResolvedRadioStream?>? = null
        var isCachedReturn = false
        val invalidatedIds = mutableListOf<String>()
        val evictedIds = mutableListOf<String>()
        val controller = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { prog, excluded ->
                if (prog.id == "track-2") {
                    track2Gate?.await() ?: ResolvedRadioStream("https://cn.example/track-2-${excluded.size}.mp3")
                } else {
                    ResolvedRadioStream("https://cn.example/${prog.id}-${excluded.size}.mp3")
                }
            },
            isProgramCached = { isCachedReturn },
            invalidateProgram = { invalidatedIds += it.id },
            evictProgramCache = { evictedIds += it.id },
            precacheProgram = { _, _ -> },
            nowProvider = { clockNow },
            startTicker = false,
            buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
            resolveProgramCover = { null },
        )
        try {
            // 1. Start track-1 -> plays cleanly.
            controller.setScheduleForTest(testSchedule)
            controller.start()
            repeat(3) { yield() }
            assertEquals("hits:track-1", currentMediaItem?.mediaId)

            // 2. Roll over to track-2 while track-2 resolution suspends -> old track-1 audio MUST pause & clear immediately!
            val pendingTrack2 = CompletableDeferred<ResolvedRadioStream?>()
            track2Gate = pendingTrack2
            val pausesBeforeRollover = pauseCalls
            val clearsBeforeRollover = clearCalls
            clockNow = base.plusSeconds(181)
            controller.tickNow()
            assertTrue("Must pause previous radio track immediately on slot switch", pauseCalls > pausesBeforeRollover)
            assertTrue("Must clear previous radio MediaItem immediately on slot switch", clearCalls > clearsBeforeRollover)
            assertEquals("Ghost audio item must be cleared while track-2 resolves", null, currentMediaItem)
            assertTrue("Station should show buffering while track-2 resolves", NativeStation.state.value.buffering)

            // 3. Stale async playback error from track-1 while track-2 is active MUST be ignored.
            currentMediaItem = MediaItem.Builder().setMediaId("hits:track-1").build()
            controller.handleActivePlaybackError()
            assertFalse("Stale track-1 error must NOT invalidate track-2", "track-2" in invalidatedIds)
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            currentMediaItem = null

            // Complete track-2 resolution -> track-2 plays.
            pendingTrack2.complete(ResolvedRadioStream("https://cn.example/track-2-primary.mp3"))
            track2Gate = null
            repeat(3) { yield() }
            assertEquals("hits:track-2", currentMediaItem?.mediaId)

            // 4. First error on track-2 invalidates & retries fallback; second (terminal) error MUST invalidate cache again before failing.
            controller.handleActivePlaybackError()
            repeat(3) { yield() }
            assertEquals(listOf("track-2"), invalidatedIds)
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            assertEquals("hits:track-2", currentMediaItem?.mediaId)

            controller.handleActivePlaybackError()
            repeat(3) { yield() }
            assertEquals("Terminal playback error must invalidate resolver cache so Retry fetches fresh URL", listOf("track-2", "track-2"), invalidatedIds)
            assertEquals(HitsStatus.PLAYBACK_FAILED, NativeStation.state.value.position?.status)
            assertEquals(null, currentMediaItem)

            // 5. Manual retry() must invalidate resolver cache AND evict disk cache (bypassing stale cached audio).
            isCachedReturn = true
            evictedIds.clear()
            controller.retry()
            repeat(3) { yield() }
            assertEquals(listOf("track-2", "track-2", "track-2"), invalidatedIds)
            assertEquals("Manual retry must evict disk cache before re-resolving", listOf("track-2"), evictedIds)
            assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
            assertEquals("hits:track-2", currentMediaItem?.mediaId)
        } finally {
            controller.close()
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

    private fun buildSyntheticCloudCatalogJson(
        trackPrefix: String = "cloud-track",
        schemaVersion: Int = 1,
        algorithm: String = "prism-radio-v1",
        channelCount: Int = 4,
        trackCount: Int = 60,
        overrideFirstTrackId: String? = null,
    ): String {
        val channels = JSONArray()
        val channelIds = mutableListOf<String>()
        PrismRadioCatalogEngine.DefaultFallbackChannels.take(channelCount).forEach { ch ->
            channelIds += ch.id
            channels.put(
                JSONObject()
                    .put("id", ch.id)
                    .put("name_zh_hans", ch.nameZhHans)
                    .put("name_zh_hant", ch.nameZhHant)
                    .put("name_en", ch.nameEn)
                    .put("tagline_zh_hans", ch.taglineZhHans)
                    .put("tagline_zh_hant", ch.taglineZhHant)
                    .put("tagline_en", ch.taglineEn)
                    .put("uses_dayparts", ch.usesDayparts),
            )
        }
        val effectiveChannels = if (channelIds.isEmpty()) listOf("curated-fm") else channelIds
        val dayparts = listOf("morning", "afternoon", "evening", "latenight")
        val tracks = JSONArray()
        for (i in 0 until trackCount) {
            val id = if (i == 0 && overrideFirstTrackId != null) {
                overrideFirstTrackId
            } else {
                "$trackPrefix-${i.toString().padStart(3, '0')}"
            }
            tracks.put(
                JSONObject()
                    .put("id", id)
                    .put("title", "Cloud Song $i")
                    .put("artist", "Cloud Artist ${i % 20}")
                    .put("album", "Cloud Edition")
                    .put("duration_ms", 210_000L)
                    .put("channels", JSONArray(effectiveChannels))
                    .put("dayparts", JSONArray(dayparts)),
            )
        }
        return JSONObject()
            .put("schema_version", schemaVersion)
            .put("schedule_algorithm", algorithm)
            .put("timezone", "Asia/Shanghai")
            .put("channels", channels)
            .put("tracks", tracks)
            .toString()
    }

    @Test
    fun cloudCatalogSyncOverridesBundledPersistsAtomicallyRespectsTtlAndDeduplicates() = runBlocking {
        // Exact 3 China-fast CDN endpoints in race order.
        assertEquals(
            listOf(
                "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json",
                "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/radio/radio-catalog-v1.json",
                "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/radio/radio-catalog-v1.json",
            ),
            RadioCatalogCloudEndpoints.map { it.url },
        )

        val tempDir = Files.createTempDirectory("prism-radio-cloud-android").toFile()
        try {
            val cacheFile = File(File(tempDir, RadioCatalogCacheDirName), RadioCatalogAssetName)
            val bundledRaw = readCatalogAssetJson()
            val engine = PrismRadioCatalogEngine.fromBootLoader(cacheFile) { bundledRaw }
            assertFalse(engine.loadedFromCloudCache)

            val clockMs = AtomicLong(1_700_000_000_000L)
            val requestedUrls = CopyOnWriteArrayList<String>()
            val cloudJson = buildSyntheticCloudCatalogJson(trackPrefix = "cloud-v1", trackCount = 64)
            val cloudBytes = cloudJson.toByteArray(Charsets.UTF_8)

            val repo = HitsScheduleRepository(
                fetch = { error("Legacy schedule endpoint must not be called") },
                catalogEngine = engine,
                cloudCacheFile = cacheFile,
                cloudFetch = { url ->
                    requestedUrls += url
                    when {
                        url.contains("cdn.jsdelivr.net") -> throw IOException("CDN edge timeout")
                        url.contains("fastly.jsdelivr.net") -> cloudBytes
                        else -> {
                            delay(500L)
                            cloudBytes
                        }
                    }
                },
                nowEpochMs = { clockMs.get() },
                ttlMs = RadioCatalogFreshnessTtlMs,
                raceTimeoutMs = RadioCatalogRaceTimeoutMs,
            )

            // 1. Before cloud sync, schedule serves bundled catalog synchronously (0ms).
            val midday = Instant.parse("2026-12-21T04:00:00Z")
            val beforeSchedule = repo.fetchSchedule("curated-fm", midday)
            assertNotNull(beforeSchedule)
            assertFalse(beforeSchedule!!.programs.first().id.startsWith("cloud-v1-"))

            // 2. Cloud sync races fastly fallback, writes disk cache atomically, hot-swaps engine & clears schedule cache.
            assertTrue(repo.refreshCloudCatalogIfNeeded(force = false))
            assertTrue(engine.loadedFromCloudCache)
            assertTrue(cacheFile.isFile)
            assertEquals(64, engine.catalog.tracks.size)
            assertTrue(requestedUrls.any { it.contains("fastly.jsdelivr.net") })

            val afterSchedule = repo.fetchSchedule("curated-fm", midday)
            assertNotNull(afterSchedule)
            assertTrue(
                "Hot-swapped engine must immediately serve new cloud tracks",
                afterSchedule!!.programs.first().id.startsWith("cloud-v1-"),
            )

            // 3. Cold-start boot prioritizes valid disk cache ahead of bundled asset.
            val rebooted = PrismRadioCatalogEngine.fromBootLoader(cacheFile) { bundledRaw }
            assertEquals(64, rebooted.catalog.tracks.size)
            assertTrue(rebooted.loadedFromCloudCache)

            // 4. 6-hour freshness TTL skips redundant network calls unless force = true or TTL expires.
            requestedUrls.clear()
            assertFalse(repo.refreshCloudCatalogIfNeeded(force = false))
            assertTrue(requestedUrls.isEmpty())

            clockMs.addAndGet(RadioCatalogFreshnessTtlMs + 1_000L)
            assertTrue(repo.refreshCloudCatalogIfNeeded(force = false))
            assertTrue(requestedUrls.isNotEmpty())

            // 5. Concurrent force refreshes deduplicate into a single in-flight fetch wave.
            val dedupeCalls = AtomicInteger(0)
            val dedupeRepo = HitsScheduleRepository(
                fetch = { error("Unused") },
                catalogEngine = engine,
                cloudCacheFile = cacheFile,
                cloudFetch = {
                    dedupeCalls.incrementAndGet()
                    delay(80L)
                    cloudBytes
                },
                nowEpochMs = { clockMs.get() },
                ttlMs = RadioCatalogFreshnessTtlMs,
                raceTimeoutMs = RadioCatalogRaceTimeoutMs,
            )
            val d1 = async { dedupeRepo.refreshCloudCatalogIfNeeded(force = true) }
            val d2 = async { dedupeRepo.refreshCloudCatalogIfNeeded(force = true) }
            assertTrue(d1.await())
            assertTrue(d2.await())
            assertTrue("Concurrent refresh calls must deduplicate (got ${dedupeCalls.get()})", dedupeCalls.get() <= 3)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun cloudCatalogSyncRejectsCorruptedWrongSchemaAndAudiusWithoutOverwritingValidCache() = runBlocking {
        val tempDir = Files.createTempDirectory("prism-radio-invalid-android").toFile()
        try {
            val cacheFile = File(File(tempDir, RadioCatalogCacheDirName), RadioCatalogAssetName)
            cacheFile.parentFile?.mkdirs()
            val validBytes = buildSyntheticCloudCatalogJson(trackPrefix = "valid-cached", trackCount = 56)
                .toByteArray(Charsets.UTF_8)
            cacheFile.writeBytes(validBytes)

            val invalidPayloads = listOf(
                "empty" to ByteArray(0),
                "truncated" to "{\"schema_version\":1,\"schedule_algorithm\":\"prism-radio-v1\",\"tracks\":[".toByteArray(Charsets.UTF_8),
                "wrong_schema" to buildSyntheticCloudCatalogJson(schemaVersion = 2, trackCount = 60).toByteArray(Charsets.UTF_8),
                "wrong_algorithm" to buildSyntheticCloudCatalogJson(algorithm = "legacy-v0", trackCount = 60).toByteArray(Charsets.UTF_8),
                "too_few_channels" to buildSyntheticCloudCatalogJson(channelCount = 3, trackCount = 60).toByteArray(Charsets.UTF_8),
                "too_few_tracks" to buildSyntheticCloudCatalogJson(trackCount = 49).toByteArray(Charsets.UTF_8),
                "audius_track" to buildSyntheticCloudCatalogJson(trackCount = 60, overrideFirstTrackId = "audius-bad-1").toByteArray(Charsets.UTF_8),
            )

            for ((label, badBytes) in invalidPayloads) {
                assertTrue(
                    "parseValidatedCloudRadioCatalog must reject $label",
                    runCatching { parseValidatedCloudRadioCatalog(badBytes) }.isFailure,
                )
                val engine = PrismRadioCatalogEngine.fromBootLoader(cacheFile) { readCatalogAssetJson() }
                assertEquals("valid-cached-000", engine.catalog.tracks.first().id)

                val repo = HitsScheduleRepository(
                    fetch = { error("Unused") },
                    catalogEngine = engine,
                    cloudCacheFile = cacheFile,
                    cloudFetch = { badBytes },
                    nowEpochMs = System::currentTimeMillis,
                    ttlMs = RadioCatalogFreshnessTtlMs,
                    raceTimeoutMs = RadioCatalogRaceTimeoutMs,
                )
                assertFalse("refreshCloudCatalogIfNeeded must reject $label", repo.refreshCloudCatalogIfNeeded(force = true))
                assertEquals("valid-cached-000", engine.catalog.tracks.first().id)
                assertTrue("Valid disk cache must remain untouched for $label", validBytes.contentEquals(cacheFile.readBytes()))
            }
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun cloudCatalogSyncOfflineFailurePreservesBundledAndCachedEnginesAndNeverBlocksStationController() = runBlocking(Dispatchers.Unconfined) {
        val tempDir = Files.createTempDirectory("prism-radio-offline-android").toFile()
        try {
            val missingCache = File(File(tempDir, RadioCatalogCacheDirName), RadioCatalogAssetName)
            val bundledRaw = readCatalogAssetJson()

            // 1. Offline cold start falls back cleanly to bundled catalog and creates no corrupt cache file.
            val bundledEngine = PrismRadioCatalogEngine.fromBootLoader(missingCache) { bundledRaw }
            assertEquals(206, bundledEngine.catalog.tracks.size)
            assertFalse(bundledEngine.loadedFromCloudCache)

            val offlineRepo = HitsScheduleRepository(
                fetch = { error("Unused") },
                catalogEngine = bundledEngine,
                cloudCacheFile = missingCache,
                cloudFetch = { throw IOException("Offline") },
                nowEpochMs = System::currentTimeMillis,
                ttlMs = RadioCatalogFreshnessTtlMs,
                raceTimeoutMs = RadioCatalogRaceTimeoutMs,
            )
            assertFalse(offlineRepo.refreshCloudCatalogIfNeeded(force = true))
            assertFalse(missingCache.exists())
            assertEquals(206, bundledEngine.catalog.tracks.size)

            // 2. StationController.refresh() serves schedule immediately and triggers non-blocking cloud sync.
            val player = Proxy.newProxyInstance(
                Player::class.java.classLoader,
                arrayOf(Player::class.java),
            ) { _, method, _ ->
                when (method.returnType) {
                    java.lang.Boolean.TYPE -> false
                    java.lang.Integer.TYPE -> 0
                    java.lang.Long.TYPE -> 0L
                    else -> null
                }
            } as Player

            NativeStation.publish(io.github.shanbei2033.prismwave.nativeapp.playback.StationState())
            val syncForceFlags = CopyOnWriteArrayList<Boolean>()
            val controller = StationController(
                player = player,
                scope = this,
                beforeStart = {},
                nowProvider = { Instant.parse("2026-12-21T06:00:00Z") },
                startTicker = false,
                radioCatalog = bundledEngine,
                resolveProgramCover = { null },
                radioCatalogSync = { force ->
                    syncForceFlags += force
                    offlineRepo.refreshCloudCatalogIfNeeded(force = force)
                },
            )
            try {
                controller.refresh(forceCloudRefresh = false)
                val deadline = System.nanoTime() + 3_000_000_000L
                while (
                    (NativeStation.state.value.position?.status != HitsStatus.LIVE || syncForceFlags.isEmpty()) &&
                    System.nanoTime() < deadline
                ) {
                    delay(10L)
                }
                assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
                assertEquals(listOf(false), syncForceFlags)
            } finally {
                controller.close()
            }

            // 3. Offline refresh when valid disk cache exists preserves cached engine safely.
            missingCache.parentFile?.mkdirs()
            val cachedBytes = buildSyntheticCloudCatalogJson(trackPrefix = "offline-cached", trackCount = 55)
                .toByteArray(Charsets.UTF_8)
            missingCache.writeBytes(cachedBytes)
            val cachedEngine = PrismRadioCatalogEngine.fromBootLoader(missingCache) { bundledRaw }
            assertEquals("offline-cached-000", cachedEngine.catalog.tracks.first().id)
            assertTrue(cachedEngine.loadedFromCloudCache)

            val cachedOfflineRepo = HitsScheduleRepository(
                fetch = { error("Unused") },
                catalogEngine = cachedEngine,
                cloudCacheFile = missingCache,
                cloudFetch = { throw IOException("Offline") },
                nowEpochMs = System::currentTimeMillis,
                ttlMs = RadioCatalogFreshnessTtlMs,
                raceTimeoutMs = RadioCatalogRaceTimeoutMs,
            )
            assertFalse(cachedOfflineRepo.refreshCloudCatalogIfNeeded(force = true))
            assertEquals("offline-cached-000", cachedEngine.catalog.tracks.first().id)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun cloudCatalogSyncHonorsSixHourTtlAcrossColdStartsWithLazyBootEngine() = runBlocking {
        val tempDir = Files.createTempDirectory("prism-radio-cold-ttl-android").toFile()
        try {
            val cacheFile = File(File(tempDir, RadioCatalogCacheDirName), RadioCatalogAssetName)
            cacheFile.parentFile?.mkdirs()
            val cachedBytes = buildSyntheticCloudCatalogJson(trackPrefix = "cold-cached", trackCount = 58)
                .toByteArray(Charsets.UTF_8)
            val freshBytes = buildSyntheticCloudCatalogJson(trackPrefix = "cold-fresh", trackCount = 62)
                .toByteArray(Charsets.UTF_8)
            cacheFile.writeBytes(cachedBytes)

            val nowMs = System.currentTimeMillis()
            // 1. Fresh disk cache (10 min old) + brand-new lazy boot engine -> MUST honor 6h TTL (0 CDN calls).
            assertTrue(cacheFile.setLastModified(nowMs - 10 * 60_000L))
            val lazyFreshEngine = PrismRadioCatalogEngine.fromBootLoader(cacheFile) { readCatalogAssetJson() }
            assertFalse("Engine must remain lazy before first catalog access", lazyFreshEngine.loadedFromCloudCache)

            val freshCalls = AtomicInteger(0)
            val freshRepo = HitsScheduleRepository(
                fetch = { error("Unused") },
                catalogEngine = lazyFreshEngine,
                cloudCacheFile = cacheFile,
                cloudFetch = {
                    freshCalls.incrementAndGet()
                    freshBytes
                },
                nowEpochMs = { nowMs },
                ttlMs = RadioCatalogFreshnessTtlMs,
                raceTimeoutMs = RadioCatalogRaceTimeoutMs,
            )
            assertFalse(freshRepo.refreshCloudCatalogIfNeeded(force = false))
            assertEquals("Fresh disk cache must skip CDN on cold start", 0, freshCalls.get())
            assertTrue(lazyFreshEngine.loadedFromCloudCache)
            assertEquals("cold-cached-000", lazyFreshEngine.catalog.tracks.first().id)

            // 2. Stale disk cache (7h old) + brand-new lazy boot engine -> MUST refresh even when force == false.
            assertTrue(cacheFile.setLastModified(nowMs - 7 * 60 * 60_000L))
            val lazyStaleEngine = PrismRadioCatalogEngine.fromBootLoader(cacheFile) { readCatalogAssetJson() }
            val staleCalls = AtomicInteger(0)
            val staleRepo = HitsScheduleRepository(
                fetch = { error("Unused") },
                catalogEngine = lazyStaleEngine,
                cloudCacheFile = cacheFile,
                cloudFetch = {
                    staleCalls.incrementAndGet()
                    freshBytes
                },
                nowEpochMs = { nowMs },
                ttlMs = RadioCatalogFreshnessTtlMs,
                raceTimeoutMs = RadioCatalogRaceTimeoutMs,
            )
            assertTrue(staleRepo.refreshCloudCatalogIfNeeded(force = false))
            assertTrue(staleCalls.get() > 0)
            assertEquals("cold-fresh-000", lazyStaleEngine.catalog.tracks.first().id)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun stationControllerCloudHotSwapPreservesPlayingTrackAndCannotClobberChannelSwitch() = runBlocking(Dispatchers.Unconfined) {
        val playedIds = CopyOnWriteArrayList<String>()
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

        val tempDir = Files.createTempDirectory("prism-radio-hotswap-ctrl").toFile()
        try {
            val cacheFile = File(File(tempDir, RadioCatalogCacheDirName), RadioCatalogAssetName)
            val bundledRaw = readCatalogAssetJson()
            val engine = PrismRadioCatalogEngine.fromBootLoader(cacheFile) { bundledRaw }
            val hotSwapBytes = buildSyntheticCloudCatalogJson(trackPrefix = "cloud-hotswap", trackCount = 64)
                .toByteArray(Charsets.UTF_8)
            val repo = HitsScheduleRepository(
                fetch = { error("Unused") },
                catalogEngine = engine,
                cloudCacheFile = cacheFile,
                cloudFetch = { hotSwapBytes },
                nowEpochMs = System::currentTimeMillis,
                ttlMs = RadioCatalogFreshnessTtlMs,
                raceTimeoutMs = RadioCatalogRaceTimeoutMs,
            )

            var clockNow = Instant.parse("2026-12-21T06:00:30Z")
            val initialSchedule = engine.generateSchedule("curated-fm", clockNow)
            val initialPlaying = initialSchedule.position(clockNow).current
            assertNotNull(initialPlaying)

            val syncGate = CompletableDeferred<Boolean>()
            var useGatedSync = false
            NativeStation.publish(io.github.shanbei2033.prismwave.nativeapp.playback.StationState())
            val controller = StationController(
                player = player,
                scope = this,
                beforeStart = {},
                resolveProgram = { prog, _ -> ResolvedRadioStream("https://cn.example/${prog.id}.mp3") },
                isProgramCached = { false },
                precacheProgram = { _, _ -> },
                nowProvider = { clockNow },
                startTicker = false,
                buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
                radioCatalog = engine,
                resolveProgramCover = { null },
                radioCatalogSync = { force ->
                    if (useGatedSync) {
                        syncGate.await()
                    } else {
                        repo.refreshCloudCatalogIfNeeded(force = force)
                    }
                },
            )
            try {
                // Part 1: Start live playback, then trigger cloud hot-swap via ensureSchedule() ->
                // currently playing audio & metadata MUST NOT cut off mid-song, while upcoming immediately reflects cloud tracks!
                controller.setScheduleForTest(initialSchedule)
                controller.start()
                repeat(3) { yield() }
                assertTrue(controller.active)
                assertEquals(1, playedIds.size)
                assertEquals("hits:${initialPlaying!!.id}", playedIds[0])

                controller.ensureSchedule()
                val deadline = System.nanoTime() + 3_000_000_000L
                while (
                    NativeStation.state.value.upcoming.none { it.id.startsWith("cloud-hotswap-") } &&
                    System.nanoTime() < deadline
                ) {
                    delay(10L)
                }
                assertEquals("Hot-swap must NOT cut off currently playing track mid-song", 1, playedIds.size)
                assertEquals(
                    "Now-playing metadata must stay pinned to the currently playing track",
                    initialPlaying.id,
                    NativeStation.state.value.position?.current?.id,
                )
                assertTrue(
                    "Upcoming schedule must immediately reflect freshly synced cloud tracks",
                    NativeStation.state.value.upcoming.any { it.id.startsWith("cloud-hotswap-") },
                )

                // Part 1b: Once the pinned track's window naturally ends, tickNow() transitions cleanly into the cloud schedule!
                clockNow = initialPlaying.window.end.plusSeconds(1)
                controller.tickNow()
                repeat(3) { yield() }
                assertEquals("Pinned track rollover should play next cloud schedule program", 2, playedIds.size)
                assertTrue(
                    "After pinned track ends, live program should come from cloud catalog",
                    NativeStation.state.value.position?.current?.id?.startsWith("cloud-hotswap-") == true,
                )

                // Part 2: Channel switch while a cloud sync is in flight cancels/ignores stale sync for the old channel.
                useGatedSync = true
                controller.refresh(forceCloudRefresh = true)
                controller.selectChannel("cpop-fm")
                syncGate.complete(true)
                delay(40L)
                assertEquals("cpop-fm", controller.currentChannelId)
                assertEquals("cpop-fm", NativeStation.state.value.channelId)
            } finally {
                controller.close()
            }
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun stationControllerStartsImmediatelyFromCatalogWhileCloudSyncRunsInBackground() = runBlocking(Dispatchers.Unconfined) {
        val playedIds = CopyOnWriteArrayList<String>()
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

        val tempDir = Files.createTempDirectory("prism-radio-instant-start").toFile()
        try {
            val cacheFile = File(File(tempDir, RadioCatalogCacheDirName), RadioCatalogAssetName)
            val engine = PrismRadioCatalogEngine.fromBootLoader(cacheFile) { readCatalogAssetJson() }
            val cloudJson = buildSyntheticCloudCatalogJson(trackPrefix = "cloud-bg", trackCount = 64)
            val cloudCatalog = parseValidatedCloudRadioCatalog(cloudJson)
            val clockNow = Instant.parse("2026-12-21T06:00:30Z")
            val expectedBundledCurrent = engine.generateSchedule("curated-fm", clockNow).position(clockNow).current
            assertNotNull(expectedBundledCurrent)

            val cloudSyncGate = CompletableDeferred<Boolean>()
            val syncForceFlags = CopyOnWriteArrayList<Boolean>()
            NativeStation.publish(io.github.shanbei2033.prismwave.nativeapp.playback.StationState())
            val controller = StationController(
                player = player,
                scope = this,
                beforeStart = {},
                resolveProgram = { prog, _ -> ResolvedRadioStream("https://cn.example/${prog.id}.mp3") },
                isProgramCached = { false },
                precacheProgram = { _, _ -> },
                nowProvider = { clockNow },
                startTicker = false,
                buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
                radioCatalog = engine,
                resolveProgramCover = { null },
                radioCatalogSync = { force ->
                    syncForceFlags += force
                    val updated = cloudSyncGate.await()
                    if (updated) engine.updateCatalog(cloudCatalog, fromCloudCache = true)
                    updated
                },
            )
            try {
                // Cold start() with schedule == null must start playing immediately from bundled/cached catalog
                // WITHOUT waiting for cloud sync to finish!
                controller.start()
                repeat(2) { yield() }
                assertTrue("Station must become active immediately on cold start", controller.active)
                assertEquals(HitsStatus.LIVE, NativeStation.state.value.position?.status)
                assertEquals(listOf("hits:${expectedBundledCurrent!!.id}"), playedIds)
                assertEquals("Non-forced background cloud refresh must be triggered", listOf(false), syncForceFlags)

                // When cloud sync later completes mid-song, current track stays pinned while upcoming updates!
                cloudSyncGate.complete(true)
                val deadline = System.nanoTime() + 3_000_000_000L
                while (
                    NativeStation.state.value.upcoming.none { it.id.startsWith("cloud-bg-") } &&
                    System.nanoTime() < deadline
                ) {
                    delay(10L)
                }
                assertEquals("Mid-song cloud sync must keep current track playing uninterrupted", 1, playedIds.size)
                assertEquals(expectedBundledCurrent.id, NativeStation.state.value.position?.current?.id)
                assertTrue(NativeStation.state.value.upcoming.any { it.id.startsWith("cloud-bg-") })
            } finally {
                controller.close()
            }
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun stationControllerPreviewPreResolvesLiveSlotWithoutAutoPlayCoalescesOnStartAndCancelsOnChannelSwitch() = runBlocking(Dispatchers.Unconfined) {
        val playedIds = CopyOnWriteArrayList<String>()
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

        val engine = PrismRadioCatalogEngine.fromJson(readCatalogAssetJson())
        val clockNow = Instant.parse("2026-12-21T06:00:30Z")
        val curatedCurrent = engine.generateSchedule("curated-fm", clockNow).position(clockNow).current!!
        val cpopCurrent = engine.generateSchedule("cpop-fm", clockNow).position(clockNow).current!!
        val westernCurrent = engine.generateSchedule("western-fm", clockNow).position(clockNow).current!!
        val nightCurrent = engine.generateSchedule("night-citypop-fm", clockNow).position(clockNow).current!!

        val resolvedIds = CopyOnWriteArrayList<String>()
        val precachedIds = CopyOnWriteArrayList<String>()
        var activeGateTargetId: String? = null
        var activeGate: CompletableDeferred<ResolvedRadioStream?>? = null

        NativeStation.publish(io.github.shanbei2033.prismwave.nativeapp.playback.StationState())
        val controller = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { prog, _ ->
                resolvedIds += prog.id
                if (prog.id == activeGateTargetId) {
                    activeGate?.await()
                } else {
                    ResolvedRadioStream(
                        url = "https://cn.example/${prog.id}.mp3",
                        coverUrl = "https://covers.example/${prog.id}.jpg",
                    )
                }
            },
            isProgramCached = { false },
            precacheProgram = { prog, _ -> precachedIds += prog.id },
            nowProvider = { clockNow },
            startTicker = false,
            buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
            radioCatalog = engine,
            resolveProgramCover = { null },
        )
        try {
            // 1. Home preview() pre-resolves live slot URL lightly without auto-playing or downloading audio bytes.
            controller.preview()
            repeat(2) { yield() }
            assertFalse("Preview must never auto-start radio playback", controller.active)
            assertTrue("Preview must never touch Player.setMediaItem", playedIds.isEmpty())
            assertTrue("Preview must not run heavy audio disk precache", precachedIds.isEmpty())
            assertEquals(listOf(curatedCurrent.id), resolvedIds)
            assertEquals(
                "Preview resolve cover should enrich HomeRadioCard immediately",
                "https://covers.example/${curatedCurrent.id}.jpg",
                NativeStation.state.value.position?.current?.coverUrl,
            )

            // Repeated ensureSchedule() on same slot must deduplicate (0 extra resolve calls).
            controller.ensureSchedule()
            repeat(2) { yield() }
            assertEquals(listOf(curatedCurrent.id), resolvedIds)

            // 2. Idle channel switch starts preview pre-resolve for cpop-fm; tapping start() while in-flight coalesces onto it!
            val cpopGate = CompletableDeferred<ResolvedRadioStream?>()
            activeGateTargetId = cpopCurrent.id
            activeGate = cpopGate
            controller.selectChannel("cpop-fm")
            assertFalse(controller.active)
            assertTrue(playedIds.isEmpty())
            assertEquals(listOf(curatedCurrent.id, cpopCurrent.id), resolvedIds)

            controller.start()
            assertTrue(controller.active)
            assertTrue("Should show buffering while awaiting coalesced preview resolve", NativeStation.state.value.buffering)
            assertEquals("start() must coalesce onto in-flight preview without duplicate resolve", listOf(curatedCurrent.id, cpopCurrent.id), resolvedIds)

            activeGateTargetId = null
            activeGate = null
            cpopGate.complete(ResolvedRadioStream("https://cn.example/${cpopCurrent.id}.mp3"))
            repeat(3) { yield() }
            assertEquals(listOf("hits:${cpopCurrent.id}"), playedIds)
            assertFalse(NativeStation.state.value.buffering)

            // 3. Rapid channel switch while idle cancels stale in-flight preview cleanly.
            controller.stop()
            val westernGate = CompletableDeferred<ResolvedRadioStream?>()
            activeGateTargetId = westernCurrent.id
            activeGate = westernGate
            controller.selectChannel("western-fm")
            activeGateTargetId = null
            activeGate = null
            controller.selectChannel("night-citypop-fm")
            westernGate.complete(ResolvedRadioStream("https://cn.example/${westernCurrent.id}.mp3"))
            repeat(2) { yield() }
            assertFalse(controller.active)
            assertEquals("night-citypop-fm", controller.currentChannelId)
            assertEquals(nightCurrent.id, NativeStation.state.value.position?.current?.id)
            assertTrue("New channel live slot must be pre-resolved", nightCurrent.id in resolvedIds)
            assertEquals("Stale preview completion must never start audio", 1, playedIds.size)
        } finally {
            controller.close()
        }
    }

    @Test
    fun stationControllerDefersUpcomingPrewarmUntilPlayerReadyThenPrewarmsNextTwoSlotsForZeroMsRollover() = runBlocking(Dispatchers.Unconfined) {
        val playedIds = CopyOnWriteArrayList<String>()
        var currentMediaItem: MediaItem? = null
        var playbackState = Player.STATE_BUFFERING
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
                "getPlaybackState" -> playbackState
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

        val base = Instant.parse("2026-12-21T06:00:00Z")
        val programs = (1..5).map { idx ->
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

        var clockNow = base.plusSeconds(10)
        val resolvedIds = CopyOnWriteArrayList<String>()
        val precachedIds = CopyOnWriteArrayList<String>()
        val cachedDiskIds = HashSet<String>()
        val invalidatedIds = CopyOnWriteArrayList<String>()
        val evictedIds = CopyOnWriteArrayList<String>()

        NativeStation.publish(io.github.shanbei2033.prismwave.nativeapp.playback.StationState())
        val controller = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { prog, _ ->
                resolvedIds += prog.id
                ResolvedRadioStream("https://cn.example/${prog.id}.mp3")
            },
            isProgramCached = { prog -> prog.id in cachedDiskIds },
            invalidateProgram = { invalidatedIds += it.id },
            evictProgramCache = { prog ->
                evictedIds += prog.id
                cachedDiskIds.remove(prog.id)
            },
            precacheProgram = { prog, _ ->
                precachedIds += prog.id
                cachedDiskIds += prog.id
            },
            nowProvider = { clockNow },
            startTicker = false,
            buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
            resolveProgramCover = { null },
        )
        try {
            // 1. Start track-1 while ExoPlayer is in STATE_BUFFERING -> MUST NOT steal bandwidth with upcoming prewarm yet!
            controller.setScheduleForTest(testSchedule)
            controller.start()
            repeat(3) { yield() }
            assertEquals(listOf("hits:track-1"), playedIds)
            assertTrue("Station should reflect ExoPlayer buffering state", NativeStation.state.value.buffering)
            assertEquals("Only track-1 may resolve while player is still buffering", listOf("track-1"), resolvedIds)
            assertTrue("Heavy audio precache must wait for Player.STATE_READY", precachedIds.isEmpty())

            // 2. ExoPlayer reaches STATE_READY -> immediately prewarms BOTH upcoming slots (track-2 and track-3)!
            playbackState = Player.STATE_READY
            controller.onPlaybackStateChanged(Player.STATE_READY)
            repeat(3) { yield() }
            assertFalse(NativeStation.state.value.buffering)
            assertEquals("Must prewarm next 2 slots sequentially once STATE_READY", listOf("track-2", "track-3"), precachedIds)
            assertFalse("Must not over-prewarm beyond 2 upcoming slots", "track-4" in precachedIds)

            // 3. Natural rollover to track-2 hits NativeAudioCache in 0ms (0 extra resolve calls for track-2) and prewarms track-4!
            val track2ResolvesBeforeRollover = resolvedIds.count { it == "track-2" }
            clockNow = base.plusSeconds(181)
            controller.tickNow()
            repeat(3) { yield() }
            assertEquals(listOf("hits:track-1", "hits:track-2"), playedIds)
            assertEquals("Rollover to precached track-2 must hit disk cache with 0 extra resolve calls", track2ResolvesBeforeRollover, resolvedIds.count { it == "track-2" })
            assertTrue("After rollover to track-2, track-4 should be prewarmed as new Slot +2", "track-4" in precachedIds)

            // 4. Manual retry() still invalidates resolver cache AND evicts disk cache cleanly (Round 16 invariant).
            controller.retry()
            repeat(3) { yield() }
            assertTrue("track-2" in invalidatedIds)
            assertTrue("track-2" in evictedIds)
            assertEquals("Retry must bypass evicted disk cache and resolve fresh URL", track2ResolvesBeforeRollover + 1, resolvedIds.count { it == "track-2" })
        } finally {
            controller.close()
        }
    }
}
