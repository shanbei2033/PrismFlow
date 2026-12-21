package io.github.shanbei2033.prismwave.nativeapp.hits

import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry
import io.github.shanbei2033.prismwave.nativeapp.playback.NativeStation
import io.github.shanbei2033.prismwave.nativeapp.playback.ResolvedRadioStream
import io.github.shanbei2033.prismwave.nativeapp.playback.StationController
import io.github.shanbei2033.prismwave.nativeapp.playback.computeSafeRadioOffsetMs
import io.github.shanbei2033.prismwave.nativeapp.playback.isVirtualOnlineUri
import io.github.shanbei2033.prismwave.nativeapp.playback.radioCatalogTrack
import java.lang.reflect.Proxy
import java.time.Instant
import java.time.LocalDate
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.*
import org.junit.Test

class Round9HitsRadioTest {
    private val base = Instant.parse("2026-12-20T10:00:00Z")

    @Test fun parseHitsScheduleSynthesizesVirtualUriForChinaProvidersAndUpgradesHttpCover() {
        val raw = """{
            "edition_date":"2026-12-20",
            "tracks":[
              {
                "station_track_id":"cn-1",
                "start_at":"2026-12-20T10:00:00Z",
                "end_at":"2026-12-20T10:04:00Z",
                "title":"晴天",
                "artist":"周杰伦",
                "album":"叶惠美",
                "audio_provider":"netease",
                "provider_track_id":"186016",
                "cover_url":"http://p1.music.126.net/test.jpg",
                "duration_ms":269000
              }
            ]
        }"""
        val schedule = parseHitsSchedule(raw)
        val item = schedule.programs.single()
        assertEquals("186016", item.providerTrackId)
        assertTrue(isVirtualOnlineUri(item.audioUrl))
        assertEquals("https://p1.music.126.net/test.jpg", item.coverUrl)
        assertEquals(HitsStatus.LIVE, schedule.position(base.plusSeconds(10)).status)
    }

    @Test fun radioCatalogTrackNeverShortCircuitsOverseasAudiusOrLeaksStationTrackId() {
        val audiusProgram = HitsProgram(
            id = "station-slot-99",
            title = "Midnight City",
            artist = "M83",
            album = "Hurry Up",
            provider = "audius",
            audioUrl = "https://api.audius.co/v1/tracks/mRaOxp1/stream",
            coverUrl = "https://example.org/cover.jpg",
            window = HitsWindow(base, base.plusSeconds(240)),
            durationMs = 240_000L,
            providerTrackId = "mRaOxp1",
        )
        val track = radioCatalogTrack(audiusProgram)
        assertEquals("hits:station-slot-99", track.id)
        assertNull(track.playbackUri)
        assertNull(track.provider)
        assertNull(track.providerTrackId)

        val neteaseProgram = audiusProgram.copy(
            id = "slot-wy",
            provider = "netease",
            audioUrl = "online://netease/186016?tid=hits%3Aslot-wy",
            providerTrackId = "186016",
        )
        val wyTrack = radioCatalogTrack(neteaseProgram)
        assertNull(wyTrack.playbackUri)
        assertEquals("netease", wyTrack.provider)
        assertEquals("186016", wyTrack.providerTrackId)
    }

    @Test fun computeSafeRadioOffsetClampsBeforeEofAndBailsAfterWindowEnd() {
        val program = HitsProgram(
            id = "p1", title = "Song", artist = "Artist", album = "", provider = "audius",
            audioUrl = "https://api.audius.co/v1/tracks/abc/stream", coverUrl = null,
            window = HitsWindow(base, base.plusSeconds(200)), durationMs = 180_000L,
        )
        assertEquals(15_000L, computeSafeRadioOffsetMs(program, base.plusSeconds(15)))
        // Near end of window when China stream duration is 180s -> clamped to 178s
        assertEquals(178_000L, computeSafeRadioOffsetMs(program, base.plusSeconds(195)))
        // Past window end -> null
        assertNull(computeSafeRadioOffsetMs(program, base.plusSeconds(200)))
    }

    @Test fun stationControllerResolvesChinaFirstPrewarmsNextAndRetriesOnceOnError() = runBlocking(Dispatchers.Unconfined) {
        val playedOffsets = mutableListOf<Pair<String, Long>>()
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
                "getPlayWhenReady" -> false
                "getPlaybackState" -> Player.STATE_READY
                "getRepeatMode" -> Player.REPEAT_MODE_OFF
                "getShuffleModeEnabled" -> false
                "setMediaItem" -> {
                    val item = args[0] as MediaItem
                    currentMediaItem = item
                    val offset = if (args.size >= 2) (args[1] as Long) else 0L
                    playedOffsets += item.mediaId to offset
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

        val current = HitsProgram(
            id = "cur", title = "Song A", artist = "Artist A", album = "", provider = "audius",
            audioUrl = "https://api.audius.co/v1/tracks/abc/stream", coverUrl = null,
            window = HitsWindow(base, base.plusSeconds(180)), durationMs = 180_000L,
        )
        val next = HitsProgram(
            id = "nxt", title = "Song B", artist = "Artist B", album = "", provider = "audius",
            audioUrl = "https://api.audius.co/v1/tracks/def/stream", coverUrl = null,
            window = HitsWindow(base.plusSeconds(180), base.plusSeconds(360)), durationMs = 180_000L,
        )
        val schedule = HitsSchedule(LocalDate.parse("2026-12-20"), listOf(current, next))

        val excludedSeen = mutableListOf<Set<String>>()
        val invalidated = mutableListOf<String>()
        val evicted = mutableListOf<String>()
        val precachedIds = mutableListOf<String>()
        var clockNow = base.plusSeconds(12)

        val controller = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { prog, excluded ->
                if (prog.id == "cur") excludedSeen += excluded
                val url = if (excluded.isEmpty()) "https://cn.example/${prog.id}-1.mp3"
                else "https://cn.example/${prog.id}-2.mp3"
                ResolvedRadioStream(url)
            },
            isProgramCached = { false },
            invalidateProgram = { invalidated += it.id },
            evictProgramCache = { evicted += it.id },
            precacheProgram = { prog, _ -> precachedIds += prog.id },
            nowProvider = { clockNow },
            startTicker = false,
            buildMediaItem = { track -> MediaItem.Builder().setMediaId(track.id).build() },
        )
        try {
            controller.setScheduleForTest(schedule)
            controller.start()
            yield()
            assertTrue(controller.active)
            assertNotNull(OnlineQueueCatalogRegistry.get("hits:cur"))
            assertEquals(listOf("hits:cur" to 12_000L), playedOffsets)
            assertEquals(listOf("nxt"), precachedIds)

            // Simulate first stream playback error -> evicts cache & retries once with excludedUrls
            clockNow = base.plusSeconds(15)
            controller.handleActivePlaybackError()
            yield()
            assertEquals(listOf("cur"), invalidated)
            assertEquals(listOf("cur"), evicted)
            assertEquals(2, excludedSeen.size)
            assertEquals(setOf("https://cn.example/cur-1.mp3"), excludedSeen[1])
            assertEquals(2, playedOffsets.size)
            assertEquals(15_000L, playedOffsets[1].second)

            // Second error on same slot -> fails cleanly without infinite retry
            controller.handleActivePlaybackError()
            yield()
            assertEquals(HitsStatus.PLAYBACK_FAILED, NativeStation.state.value.position?.status)
        } finally {
            controller.close()
        }
    }

    @Test fun stopCancelsInFlightRadioResolutionBeforeHijackingRestoredQueue() = runBlocking(Dispatchers.Unconfined) {
        var setMediaCalls = 0
        val player = Proxy.newProxyInstance(
            Player::class.java.classLoader,
            arrayOf(Player::class.java),
        ) { _, method, _ ->
            if (method.name == "setMediaItem") setMediaCalls++
            when (method.returnType) {
                java.lang.Boolean.TYPE -> false
                java.lang.Integer.TYPE -> 0
                java.lang.Long.TYPE -> 0L
                else -> null
            }
        } as Player

        val gate = CompletableDeferred<ResolvedRadioStream?>()
        val current = HitsProgram(
            id = "slow", title = "Slow", artist = "Artist", album = "", provider = "audius",
            audioUrl = "https://api.audius.co/v1/tracks/abc/stream", coverUrl = null,
            window = HitsWindow(base, base.plusSeconds(180)), durationMs = 180_000L,
        )
        val controller = StationController(
            player = player,
            scope = this,
            beforeStart = {},
            resolveProgram = { _, _ -> gate.await() },
            isProgramCached = { false },
            nowProvider = { base.plusSeconds(5) },
            startTicker = false,
        )
        try {
            controller.setScheduleForTest(HitsSchedule(LocalDate.parse("2026-12-20"), listOf(current)))
            controller.start()
            assertTrue(NativeStation.state.value.buffering)
            controller.stop()
            gate.complete(ResolvedRadioStream("https://cn.example/late.mp3"))
            assertEquals(0, setMediaCalls)
            assertFalse(controller.active)
        } finally {
            controller.close()
        }
    }
}
