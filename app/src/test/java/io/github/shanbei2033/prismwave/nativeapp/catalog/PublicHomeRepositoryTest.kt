package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.util.Collections
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class PublicHomeRepositoryTest {
    @Test fun completeTodayRetainsMetadataOnlyRowsWithoutFabricatingAudio() {
        val rows = JSONArray()
        repeat(100) { i ->
            rows.put(JSONObject().put("title", "fixture-$i").apply {
                if (i == 99) put("audioProvider","audius").put("providerTrackId","Valid7")
                    .put("audioUrl","https://api.audius.co/v1/tracks/Valid7/stream")
            })
        }
        val root = JSONObject().put("schemaVersion",8).put("editionDate","2099-01-02")
            .put("topPlaylist",JSONObject().put("id","today").put("tracks",rows))
        val tracks = requireNotNull(parsePublicHome(root.toString(), "zh-Hans").trending).tracks
        assertEquals(100, tracks.size)
        assertEquals(99, tracks.count { it.playbackUri == null })
        assertEquals("audius:Valid7", tracks.last().id)
    }

    @Test fun validEmptyChartLeavesAnotherSectionAlone() {
        val root = """{"schemaVersion":7,"topPlaylist":{"tracks":[]},"sections":[{"id":"channel","tracks":[{"title":"test"}]}]}"""
        val feed = parsePublicHome(root,"zh-Hans")
        assertNull(feed.trending)
        assertEquals("test",feed.channels.single().tracks.single().title)
    }

    @Test fun unsupportedSchemaAndMalformedFeedRemainDistinct() {
        fun issue(payload: String): PublicHomeIssue? = try {
            parsePublicHome(payload,"zh-Hans");null
        } catch (err:Exception) { classifyPublicHomeIssue(err) }
        assertEquals(PublicHomeIssue.SCHEMA, issue("""{"schemaVersion":9,"topPlaylist":null}"""))
        assertEquals(PublicHomeIssue.FORMAT, issue("""{"schemaVersion":8,"topPlaylist":"oops"}"""))
        assertEquals(PublicHomeIssue.FORMAT, issue("<html>fake</html>"))
        assertEquals(PublicHomeIssue.TIMEOUT,classifyPublicHomeIssue(java.net.SocketTimeoutException()))
        assertEquals(PublicHomeIssue.TLS,classifyPublicHomeIssue(javax.net.ssl.SSLException("fixture")))
    }

    @Test fun chinaFastCdnLadderOrderAndFastFailoverRacingWork() = runBlocking {
        assertEquals(
            listOf(
                "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/home/latest_home.json",
                "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/home/latest_home.json",
                "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/home/latest_home.json",
                "https://api.github.com/repos/shanbei2033/prismwave-hits/contents/home/latest_home.json?ref=main",
            ),
            PublicHomeRepository.MIRROR_FEEDS,
        )
        assertEquals(650L, PublicHomeRepository.MIRROR_STAGGER_MS)
        assertEquals(12_000L, PublicHomeRepository.OVERALL_TIMEOUT_MS)

        val validPayload = """{"schemaVersion":8,"editionDate":"2026-12-22","topPlaylist":{"id":"today","tracks":[{"title":"晴天","artist":"周杰伦"}]}}"""
            .encodeToByteArray()

        // 1. Immediate failover: cdn.jsdelivr & fastly fail immediately -> raw.githubusercontent wins without waiting for stagger!
        val attempted = Collections.synchronizedList(mutableListOf<String>())
        val startMs = System.nanoTime() / 1_000_000L
        val (_, parsed) = raceOfficialHomeFeeds(
            language = "zh-Hans",
            staggerMs = 650L,
            overallTimeoutMs = 5_000L,
        ) { url ->
            attempted += url
            when (url) {
                PublicHomeRepository.CDN_FEED, PublicHomeRepository.FASTLY_CDN_FEED -> throw IOException("edge error")
                PublicHomeRepository.FEED -> validPayload
                else -> error("API mirror should not be touched after raw succeeds")
            }
        }
        val elapsedFailover = (System.nanoTime() / 1_000_000L) - startMs
        assertEquals("2026-12-22", parsed.editionDate)
        assertEquals(
            listOf(PublicHomeRepository.CDN_FEED, PublicHomeRepository.FASTLY_CDN_FEED, PublicHomeRepository.FEED),
            attempted,
        )
        assertTrue("Immediate failover should skip 650ms stagger, took ${elapsedFailover}ms", elapsedFailover < 500L)

        // 2. Slow primary stagger: cdn.jsdelivr hangs -> fastly.jsdelivr triggers after stagger and wins!
        val slowAttempted = Collections.synchronizedList(mutableListOf<String>())
        val (_, fastlyParsed) = raceOfficialHomeFeeds(
            language = "zh-Hans",
            staggerMs = 60L,
            overallTimeoutMs = 2_000L,
        ) { url ->
            slowAttempted += url
            when (url) {
                PublicHomeRepository.CDN_FEED -> {
                    delay(1_500L)
                    validPayload
                }
                PublicHomeRepository.FASTLY_CDN_FEED -> validPayload
                else -> throw IOException("unexpected mirror $url")
            }
        }
        assertEquals("2026-12-22", fastlyParsed.editionDate)
        assertEquals(listOf(PublicHomeRepository.CDN_FEED, PublicHomeRepository.FASTLY_CDN_FEED), slowAttempted)

        // 3. Strict 2 MB payload limit is enforced before JSON parsing.
        val oversizedError = runCatching {
            raceOfficialHomeFeeds(
                language = "zh-Hans",
                urls = listOf(PublicHomeRepository.CDN_FEED),
                staggerMs = 10L,
                overallTimeoutMs = 1_000L,
            ) { ByteArray(PublicHomeRepository.MAX_BYTES + 1) }
        }.exceptionOrNull()
        assertTrue(oversizedError is HomeFeedFailure)
        assertEquals(PublicHomeIssue.SIZE, (oversizedError as HomeFeedFailure).reason)
    }
}
