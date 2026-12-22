package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PublicSearchRepositoryTest {

    private val netEaseJson = """
        {"code":200,"result":{"songs":[
            {"id":186016,"name":"晴天","dt":269000,"ar":[{"name":"周杰伦"}],"al":{"name":"叶惠美","picUrl":"https://p1.music.126.net/qingtian.jpg"}},
            {"id":186017,"name":"以父之名","dt":339000,"ar":[{"name":"周杰伦"}],"al":{"name":"叶惠美","picUrl":"https://p1.music.126.net/yifuzhiming.jpg"}}
        ]}}
    """.trimIndent()

    private val qqSmartboxJson = """
        {"code":0,"data":{"song":{"itemlist":[
            {"mid":"0039MnYb0qxYhV","name":"晴天","singer":"周杰伦"}
        ]}}}
    """.trimIndent()

    private val qqRichJson = """
        {"code":0,"data":{"song":{"list":[
            {"mid":"0039MnYb0qxYhV","name":"晴天","singer":[{"name":"周杰伦"}],"album":{"name":"叶惠美","mid":"000MkMni19ClKG"},"interval":269},
            {"mid":"001OyHbk2MSIi4","name":"十年","singer":[{"name":"陈奕迅"}],"album":{"name":"黑白灰","mid":"002alb"},"interval":205}
        ]}}}
    """.trimIndent()

    private val kuwoJson = """
        {"abslist":[
            {"MUSICRID":"MUSIC_324244","SONGNAME":"晴天","ARTIST":"周杰伦","ALBUM":"叶惠美","DURATION":"269","hts_MVPIC":"https://img4.kuwo.cn/star/albumcover/500/12/34/56.jpg"}
        ]}
    """.trimIndent()

    private val gdStudioJson = """
        [
            {"id":186016,"url_id":186016,"name":"晴天","artist":["周杰伦"],"album":"叶惠美"},
            {"id":999001,"url_id":999001,"name":"七里香","artist":["周杰伦"],"album":"七里香"}
        ]
    """.trimIndent()

    @Test
    fun searchStreamingEmitsChinaTracksImmediatelyWhileAudiusStallsAndGdStudioReturns521() = runBlocking {
        val rateLimitTripped = AtomicInteger(0)
        val firstEmissionMs = java.util.concurrent.atomic.AtomicLong(-1L)
        val startedMs = System.nanoTime() / 1_000_000L

        val repo = PublicSearchRepository(
            transport = { url ->
                when {
                    url.contains("music.163.com") -> {
                        delay(20L)
                        PublicSearchResponse(200, netEaseJson)
                    }
                    url.contains("smartbox_new.fcg") -> {
                        delay(10L)
                        PublicSearchResponse(200, qqSmartboxJson)
                    }
                    url.contains("shc6.y.qq.com") -> {
                        delay(70L)
                        PublicSearchResponse(200, qqRichJson)
                    }
                    url.contains("search.kuwo.cn") -> {
                        delay(40L)
                        PublicSearchResponse(200, kuwoJson)
                    }
                    url.contains("music-api.gdstudio.xyz") -> {
                        delay(15L)
                        PublicSearchResponse(521, "")
                    }
                    url.contains("api.audius.co") -> {
                        // Simulate mainland China overseas stall well beyond audiusTimeoutMs
                        delay(5_000L)
                        PublicSearchResponse(200, """{"data":[]}""")
                    }
                    else -> PublicSearchResponse(404, "")
                }
            },
            isGdStudioRateLimited = { false },
            onGdStudioOutage = { status, _ ->
                assertEquals(521, status)
                rateLimitTripped.incrementAndGet()
            },
            isNetEaseVip = { false },
            audiusTimeoutMs = 220L,
            gdStudioTimeoutMs = 250L,
            chinaSourceTimeoutMs = 1_500L,
        )

        val emissions = mutableListOf<PublicSearchResult>()
        repo.searchStreaming("晴天", debounceMs = 0L).collect { batch ->
            if (firstEmissionMs.get() < 0L && batch.items.isNotEmpty()) {
                firstEmissionMs.set((System.nanoTime() / 1_000_000L) - startedMs)
            }
            emissions += batch
        }
        val totalElapsedMs = (System.nanoTime() / 1_000_000L) - startedMs

        assertTrue("Expected progressive multi-batch emissions, got ${emissions.size}", emissions.size >= 2)
        assertTrue(
            "First China emission must arrive immediately before Audius stalls (got ${firstEmissionMs.get()}ms)",
            firstEmissionMs.get() in 0L..180L,
        )
        assertTrue(
            "Stream must finish promptly via Audius timeout instead of hanging 5s (got ${totalElapsedMs}ms)",
            totalElapsedMs < 1_000L,
        )
        assertEquals("HTTP 521 on GDStudio must trip cooldown callback", 1, rateLimitTripped.get())

        val finalItems = emissions.last().items
        val ids = finalItems.map { it.track.id }
        assertEquals("All emitted track IDs must be strictly deduplicated", ids.size, ids.toSet().size)
        assertTrue("netease:186016" in ids)
        assertTrue("qq:0039MnYb0qxYhV" in ids)
        assertTrue("qq:001OyHbk2MSIi4" in ids)
        assertTrue("kuwo:324244" in ids)

        // QQ smartbox fast track must be enriched with shc6 album, duration, and HD cover once shc6 arrives
        val qqTrack = finalItems.first { it.track.id == "qq:0039MnYb0qxYhV" }.track
        assertEquals("叶惠美", qqTrack.album)
        assertEquals(269_000L, qqTrack.durationMs)
        assertEquals("https://y.gtimg.cn/music/photo_new/T002R800x800M000000MkMni19ClKG.jpg", qqTrack.artworkUri)
    }

    @Test
    fun searchStreamingSkipsRateLimitedGdStudioInZeroCallsAndHandles429Cleanly() = runBlocking {
        val gdCalls = AtomicInteger(0)
        val rateLimitedRepo = PublicSearchRepository(
            transport = { url ->
                when {
                    url.contains("music-api.gdstudio.xyz") -> {
                        gdCalls.incrementAndGet()
                        PublicSearchResponse(200, gdStudioJson)
                    }
                    url.contains("music.163.com") -> PublicSearchResponse(200, netEaseJson)
                    else -> PublicSearchResponse(404, "")
                }
            },
            isGdStudioRateLimited = { true },
            onGdStudioOutage = { _, _ -> },
            isNetEaseVip = { false },
            audiusTimeoutMs = 150L,
            gdStudioTimeoutMs = 200L,
            chinaSourceTimeoutMs = 1_000L,
        )

        val result = rateLimitedRepo.searchStreaming("晴天", debounceMs = 0L).toList().last()
        assertEquals("Rate-limited GDStudio must make 0 HTTP calls", 0, gdCalls.get())
        assertTrue(result.items.any { it.track.id == "netease:186016" })

        // Verify 429 on active GDStudio trips cooldown and never stalls NetEase
        val cooldownCalls = AtomicInteger(0)
        val activeRepo = PublicSearchRepository(
            transport = { url ->
                when {
                    url.contains("music-api.gdstudio.xyz") -> PublicSearchResponse(429, "", retryAfter = "30")
                    url.contains("music.163.com") -> PublicSearchResponse(200, netEaseJson)
                    else -> PublicSearchResponse(404, "")
                }
            },
            isGdStudioRateLimited = { false },
            onGdStudioOutage = { status, retryAfter ->
                assertEquals(429, status)
                assertEquals("30", retryAfter)
                cooldownCalls.incrementAndGet()
            },
            isNetEaseVip = { false },
            audiusTimeoutMs = 150L,
            gdStudioTimeoutMs = 200L,
            chinaSourceTimeoutMs = 1_000L,
        )
        val activeResult = activeRepo.searchStreaming("晴天", debounceMs = 0L).toList().last()
        assertEquals(1, cooldownCalls.get())
        assertTrue(activeResult.items.any { it.track.id == "netease:186016" })
    }

    @Test
    fun netEaseVipPrioritizesDirectNetEaseFirstAndDeduplicatesWithMetadataEnrichment() = runBlocking {
        fun buildRepo(isVip: Boolean) = PublicSearchRepository(
            transport = { url ->
                when {
                    url.contains("music.163.com") -> PublicSearchResponse(200, netEaseJson)
                    url.contains("music-api.gdstudio.xyz") -> PublicSearchResponse(200, gdStudioJson)
                    url.contains("smartbox_new.fcg") -> PublicSearchResponse(200, qqSmartboxJson)
                    url.contains("search.kuwo.cn") -> PublicSearchResponse(200, kuwoJson)
                    else -> PublicSearchResponse(404, "")
                }
            },
            isGdStudioRateLimited = { false },
            onGdStudioOutage = { _, _ -> },
            isNetEaseVip = { isVip },
            audiusTimeoutMs = 150L,
            gdStudioTimeoutMs = 300L,
            chinaSourceTimeoutMs = 1_000L,
        )

        val vipFinal = buildRepo(isVip = true).searchStreaming("晴天", debounceMs = 0L).toList().last()
        val vipIds = vipFinal.items.map { it.track.id }
        assertEquals("VIP results must deduplicate shared netease:186016", vipIds.size, vipIds.toSet().size)
        // NetEase VIP places direct NetEase items ahead of GDStudio, QQ, and Kuwo
        assertEquals(PublicSource.NETEASE, vipFinal.items[0].source)
        assertEquals("netease:186016", vipFinal.items[0].track.id)
        assertEquals("netease:186017", vipFinal.items[1].track.id)
        assertEquals("netease:999001", vipFinal.items[2].track.id)
        assertEquals(PublicSource.GDSTUDIO, vipFinal.items[2].source)
        assertTrue(vipIds.indexOf("netease:186016") < vipIds.indexOf("qq:0039MnYb0qxYhV"))
        assertTrue(vipIds.indexOf("qq:0039MnYb0qxYhV") < vipIds.indexOf("kuwo:324244"))

        // Non-VIP keeps GDStudio first while enriching cover & duration from direct NetEase onto shared ID
        val nonVipFinal = buildRepo(isVip = false).searchStreaming("晴天", debounceMs = 0L).toList().last()
        assertEquals(PublicSource.GDSTUDIO, nonVipFinal.items[0].source)
        assertEquals("netease:186016", nonVipFinal.items[0].track.id)
        assertEquals("https://p1.music.126.net/qingtian.jpg", nonVipFinal.items[0].track.artworkUri)
        assertEquals(269_000L, nonVipFinal.items[0].track.durationMs)
    }

    @Test
    fun legacySearchBoundsAudiusTimeoutAndBlankQueryMakesZeroCalls() = runBlocking {
        val calls = AtomicInteger(0)
        val repo = PublicSearchRepository(
            transport = { url ->
                calls.incrementAndGet()
                when {
                    url.contains("music.163.com") -> PublicSearchResponse(200, netEaseJson)
                    url.contains("api.audius.co") -> {
                        delay(5_000L)
                        PublicSearchResponse(200, """{"data":[]}""")
                    }
                    else -> PublicSearchResponse(404, "")
                }
            },
            isGdStudioRateLimited = { true },
            onGdStudioOutage = { _, _ -> },
            isNetEaseVip = { true },
            audiusTimeoutMs = 180L,
            gdStudioTimeoutMs = 200L,
            chinaSourceTimeoutMs = 1_000L,
        )

        val emptyStream = repo.searchStreaming("   ", debounceMs = 0L).toList()
        assertEquals(1, emptyStream.size)
        assertTrue(emptyStream.single().items.isEmpty())
        assertEquals(0, calls.get())

        val startMs = System.nanoTime() / 1_000_000L
        val res = repo.search("晴天", debounceMs = 0L)
        val elapsedMs = (System.nanoTime() / 1_000_000L) - startMs
        assertTrue("Legacy search() must bound Audius stall (got ${elapsedMs}ms)", elapsedMs < 1_000L)
        assertNotNull(res.items.firstOrNull { it.track.id == "netease:186016" })
        assertFalse(res.items.isEmpty())
    }

    @Test
    fun searchStreamingEmitsStrictlyMonotonicNonShrinkingSnapshotsUnderConcurrentCompletion() = runBlocking {
        val audiusJson = """
            {"data":[
                {"id":"Aud123","title":"Sunny","duration":200,"is_streamable":true,"is_stream_gated":false,"is_unlisted":false,"is_delete":false,"is_scheduled_release":false,"access":{"stream":true},"user":{"name":"Artist"}}
            ]}
        """.trimIndent()
        val expectedFinalIds = setOf(
            "netease:186016",
            "netease:186017",
            "netease:999001",
            "qq:0039MnYb0qxYhV",
            "qq:001OyHbk2MSIi4",
            "kuwo:324244",
            "audius:Aud123",
        )

        repeat(40) { round ->
            val repo = PublicSearchRepository(
                transport = { url ->
                    withContext(Dispatchers.Default) {
                        val jitterMs = ((url.hashCode() + round) and 3).toLong()
                        if (jitterMs > 0L) delay(jitterMs)
                        when {
                            url.contains("music.163.com") -> PublicSearchResponse(200, netEaseJson)
                            url.contains("smartbox_new.fcg") -> PublicSearchResponse(200, qqSmartboxJson)
                            url.contains("shc6.y.qq.com") -> PublicSearchResponse(200, qqRichJson)
                            url.contains("search.kuwo.cn") -> PublicSearchResponse(200, kuwoJson)
                            url.contains("music-api.gdstudio.xyz") -> PublicSearchResponse(200, gdStudioJson)
                            url.contains("api.audius.co") -> PublicSearchResponse(200, audiusJson)
                            else -> PublicSearchResponse(404, "")
                        }
                    }
                },
                isGdStudioRateLimited = { false },
                onGdStudioOutage = { _, _ -> },
                isNetEaseVip = { round % 2 == 0 },
                audiusTimeoutMs = 1_000L,
                gdStudioTimeoutMs = 1_000L,
                chinaSourceTimeoutMs = 1_000L,
            )

            val emissions = repo.searchStreaming("晴天", debounceMs = 0L)
                .flowOn(Dispatchers.Default)
                .toList()
            assertTrue("Expected at least one emission in round $round", emissions.isNotEmpty())

            var prevIds = emptySet<String>()
            var prevSize = 0
            for (batch in emissions) {
                val ids = batch.items.map { it.track.id }
                assertEquals("Every emission must be deduplicated (round $round)", ids.size, ids.toSet().size)
                assertTrue(
                    "Emitted snapshot must never shrink (prev=$prevSize, cur=${ids.size}, round $round)",
                    ids.size >= prevSize,
                )
                assertTrue(
                    "Emitted snapshot must never drop previously emitted IDs (prev=$prevIds, cur=$ids, round $round)",
                    ids.toSet().containsAll(prevIds),
                )
                prevIds = ids.toSet()
                prevSize = ids.size
            }
            assertEquals("Final emission must contain all tracks (round $round)", expectedFinalIds, emissions.last().items.map { it.track.id }.toSet())
        }
    }

    @Test
    fun gdStudioOutageStatuses502To504And520To526TripSharedOutageCooldown() = runBlocking {
        var now = 10_000L
        var gdStatus = 521
        val gdCalls = AtomicInteger(0)
        val gdApi = GdStudioApi(nowMs = { now }) { PublicSearchResponse(200, "[]") }

        val repo = PublicSearchRepository(
            transport = { url ->
                when {
                    url.contains("music-api.gdstudio.xyz") -> {
                        gdCalls.incrementAndGet()
                        PublicSearchResponse(gdStatus, "")
                    }
                    url.contains("music.163.com") -> PublicSearchResponse(200, netEaseJson)
                    else -> PublicSearchResponse(404, "")
                }
            },
            isGdStudioRateLimited = { gdApi.isRateLimitedNow() },
            onGdStudioOutage = { status, retryAfter -> gdApi.noteOutage(status, retryAfter) },
            isNetEaseVip = { false },
            audiusTimeoutMs = 150L,
            gdStudioTimeoutMs = 200L,
            chinaSourceTimeoutMs = 1_000L,
        )

        // 1. HTTP 521 trips 30s outage cooldown and subsequent searches short-circuit with 0 GDStudio HTTP calls.
        repo.searchStreaming("晴天", debounceMs = 0L).toList()
        assertEquals(1, gdCalls.get())
        assertTrue(gdApi.isRateLimitedNow())

        now += 29_999L
        repo.searchStreaming("晴天", debounceMs = 0L).toList()
        assertEquals("GDStudio must stay skipped during 30s 521 cooldown", 1, gdCalls.get())

        // 2. After 30s, HTTP 502 escalates outage cooldown to 60s.
        now += 1L
        gdStatus = 502
        repo.searchStreaming("晴天", debounceMs = 0L).toList()
        assertEquals(2, gdCalls.get())
        assertTrue(gdApi.isRateLimitedNow())
        now += 59_999L
        assertTrue(gdApi.isRateLimitedNow())

        // 3. After 60s, HTTP 503 escalates outage cooldown to 120s.
        now += 1L
        gdStatus = 503
        repo.searchStreaming("晴天", debounceMs = 0L).toList()
        assertEquals(3, gdCalls.get())
        assertTrue(gdApi.isRateLimitedNow())
        now += 119_999L
        assertTrue(gdApi.isRateLimitedNow())

        // 4. After 120s, HTTP 504 and HTTP 522 also trip outage cooldown cleanly.
        now += 1L
        gdStatus = 504
        repo.searchStreaming("晴天", debounceMs = 0L).toList()
        assertEquals(4, gdCalls.get())
        assertTrue(gdApi.isRateLimitedNow())

        now += 120_000L
        gdStatus = 522
        repo.searchStreaming("晴天", debounceMs = 0L).toList()
        assertEquals(5, gdCalls.get())
        assertTrue(gdApi.isRateLimitedNow())
    }
}
