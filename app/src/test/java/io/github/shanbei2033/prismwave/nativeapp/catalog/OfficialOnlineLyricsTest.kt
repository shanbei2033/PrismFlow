package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.net.SocketTimeoutException
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.awaitCancellation
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class OfficialOnlineLyricsTest {
    private val key = requireNotNull(OnlineLyricKey.from("Prism + Echo?", "Fictional Artist", "Test Collection", 184_250))
    private fun response(
        title: String = key.title, artist: String = key.artist.orEmpty(), album: String = key.album.orEmpty(),
        duration: Double = 184.0, instrumental: Boolean = false,
        lrc: String? = "[00:01.00]synthetic one\n[00:03.45]synthetic two",
        status: Int = 200
    ) = LyricHttpResult(status, "application/json; charset=utf-8",
        JSONObject().put("id", 1).put("trackName", title).put("artistName", artist).put("albumName", album)
            .put("duration", duration).put("instrumental", instrumental)
            .put("syncedLyrics", lrc ?: JSONObject.NULL).put("plainLyrics", "synthetic prose").toString().encodeToByteArray())
    private fun failure(result: OnlineLyricResult) = (result as OnlineLyricResult.Unavailable).issue

    @Test fun keyAndOfficialUrl() {
        val url = key.requestUrl()
        assertEquals("https", url.protocol)
        assertEquals("lrclib.net", url.host)
        assertEquals("/api/get", url.path)
        assertTrue(url.query.contains("Prism+%2B+Echo%3F"))
        assertTrue(url.query.contains("duration=184.25"))
        val search = key.searchUrl()
        assertEquals("/api/search", search.path)
        assertTrue(search.query.contains("track_name=Prism+%2B+Echo%3F"))
        assertTrue(search.query.contains("artist_name=Fictional+Artist"))
        assertFalse(search.query.contains("album_name"))
        assertFalse(search.query.contains("duration"))
        assertNull(OnlineLyricKey.from("Unknown Track", "Artist", "", 1000))
        val titleOnly = requireNotNull(OnlineLyricKey.from("Song", "未知艺术家", "", 0))
        assertNull(titleOnly.artist)
        assertNull(titleOnly.durationSeconds)
        assertFalse(titleOnly.hasExactSignature)
        assertEquals("/api/search", titleOnly.searchUrl().path)
        assertEquals("track_name=Song", titleOnly.searchUrl().query)
        assertNull(OnlineLyricKey.from("content://private/song", "Artist", "", 1000))
        assertNull(OnlineLyricKey.from("C:\\Home\\Song", "Artist", "", 1000))
        assertNull(OnlineLyricKey.from("song@example.org", "Artist", "", 1000))
        assertNull(OnlineLyricKey.from("Song\r\nInjected", "Artist", "", 1000))
    }

    @Test fun exactMatchHasRealTimestampsAndTolerance() {
        val result = interpretOfficialLyric(key, response(title = "  PRISM ＋  ECHO？", duration = 186.25))
        assertEquals(listOf(1000L, 3450L), (result as OnlineLyricResult.Found).lines.map { it.startMs })
        assertEquals(OnlineLyricIssue.MISMATCH, failure(interpretOfficialLyric(key, response(duration = 186.251))))
        assertEquals(OnlineLyricIssue.MISMATCH, failure(interpretOfficialLyric(key, response(title = key.title+" (Live)"))))
        assertEquals(OnlineLyricIssue.MISMATCH, failure(interpretOfficialLyric(key, response(artist = "Other artist"))))
        assertEquals(OnlineLyricIssue.MISMATCH, failure(interpretOfficialLyric(key, response(album = "Live collection"))))
    }

    @Test fun typedProviderFailureDoesNotInventTiming() {
        val plain = interpretOfficialLyric(key, response(lrc = null)) as OnlineLyricResult.Found
        assertTrue(plain.lines.isEmpty())
        assertEquals(listOf("synthetic prose"), plain.plainLines)
        val recoverable = interpretOfficialLyric(key, response(lrc = "prose")) as OnlineLyricResult.Found
        assertTrue(recoverable.lines.isEmpty())
        assertEquals(listOf("synthetic prose"), recoverable.plainLines)
        assertEquals(OnlineLyricIssue.INSTRUMENTAL, failure(interpretOfficialLyric(key, response(instrumental = true))))
        assertEquals(OnlineLyricIssue.NOT_FOUND, failure(interpretOfficialLyric(key, response(status = 404))))
        assertEquals(OnlineLyricIssue.THROTTLED, failure(interpretOfficialLyric(key, response(status = 429))))
        assertEquals(OnlineLyricIssue.INVALID_RESPONSE, failure(interpretOfficialLyric(key,
            LyricHttpResult(200, "text/html", "wrong".encodeToByteArray()))))
        assertEquals(OnlineLyricIssue.INVALID_RESPONSE, failure(interpretOfficialLyric(key,
            LyricHttpResult(200, "application/json", ByteArray(512*1024+1)))))
        assertEquals(OnlineLyricIssue.INVALID_RESPONSE, failure(interpretOfficialLyric(key,
            LyricHttpResult(200, "application/json", byteArrayOf(0xc3.toByte(), 0x28)))))
    }

    @Test fun mockedHttpOutcomesKeepSuccessMissAndFailureCategoriesDistinct() = runBlocking<Unit> {
        assertTrue(OfficialOnlineLyrics({ response() }, { 0L }, { 0L }, { 0L }, 0).get(key) is OnlineLyricResult.Found)
        assertEquals(OnlineLyricIssue.NOT_FOUND,
            failure(OfficialOnlineLyrics({ response(status = 404) }, { 0L }, { 0L }, { 0L }, 0).get(key)))
        for (status in listOf(401, 403)) {
            assertEquals(OnlineLyricIssue.ACCESS_DENIED,
                failure(OfficialOnlineLyrics({ response(status = status) }, { 0L }, { 0L }, { 0L }, 0).get(key)))
        }
        assertEquals(OnlineLyricIssue.THROTTLED,
            failure(OfficialOnlineLyrics({ response(status = 429) }, { 0L }, { 0L }, { 0L }, 0).get(key)))
        assertEquals(OnlineLyricIssue.PROVIDER,
            failure(OfficialOnlineLyrics({ response(status = 500) }, { 0L }, { 0L }, { 0L }, 0).get(key)))
        assertEquals(OnlineLyricIssue.INVALID_RESPONSE,
            failure(OfficialOnlineLyrics({ LyricHttpResult(200, "text/html", "invalid".encodeToByteArray()) },
                { 0L }, { 0L }, { 0L }, 0).get(key)))
        assertEquals(OnlineLyricIssue.TIMEOUT,
            failure(OfficialOnlineLyrics({ throw SocketTimeoutException() }, { 0L }, { 0L }, { 0L }, 0).get(key)))
    }

    @Test fun cachedResultsAndMissesExpireWithoutWritingFiles() = runBlocking<Unit> {
        var now = 0L
        var calls = 0
        val provider = OfficialOnlineLyrics({
            calls++
            if (calls == 1) response() else response(status = 404)
        }, { now }, { 0L }, { 0L }, 0)
        assertTrue(provider.get(key) is OnlineLyricResult.Found)
        assertTrue(provider.get(key) is OnlineLyricResult.Found)
        assertEquals(1, calls)
        now = 31 * 60 * 1000L
        assertEquals(OnlineLyricIssue.NOT_FOUND, failure(provider.get(key)))
        assertEquals(OnlineLyricIssue.NOT_FOUND, failure(provider.get(key)))
        assertEquals(2, calls)
        now += 6 * 60 * 1000L
        provider.get(key)
        assertEquals(3, calls)
    }

    @Test fun throttlingHonorsNotBeforeAcrossDistinctTracks() = runBlocking<Unit> {
        var now = 0L
        var calls = 0
        val provider = OfficialOnlineLyrics({
            if (++calls == 1) LyricHttpResult(429, retryAfter = "12") else response()
        }, { now }, { 0L }, { 0L }, 0)
        assertEquals(12_000L, parseRetryAfterMilliseconds("12", 0))
        assertEquals(10_000L, parseRetryAfterMilliseconds("Thu, 1 Jan 1970 00:00:10 GMT", 0))
        assertEquals(OnlineLyricIssue.THROTTLED, failure(provider.get(key)))
        now = 11_999L
        assertEquals(OnlineLyricIssue.THROTTLED, failure(provider.get(key.copy(album = null))))
        assertEquals(1, calls)
        now = 12_000L
        assertTrue(provider.get(key) is OnlineLyricResult.Found)
        assertEquals(2, calls)
    }

    @Test fun cancellationDoesNotCacheOrBlockNextTrack() = runBlocking<Unit> {
        val started = CompletableDeferred<Unit>()
        var count = 0
        val provider = OfficialOnlineLyrics({
            if (++count == 1) { started.complete(Unit); awaitCancellation() }
            else response()
        }, { 0 }, { 0 }, { 0 }, 0)
        val old = launch { provider.get(key) }
        started.await()
        old.cancelAndJoin()
        assertTrue(provider.get(key) is OnlineLyricResult.Found)
        assertEquals(2, count)
    }

    @Test fun transientErrorsDistinctAndNotCached() = runBlocking<Unit> {
        var count = 0
        val provider = OfficialOnlineLyrics({
            when (++count) {
                1 -> throw SocketTimeoutException()
                2 -> throw IOException()
                else -> response()
            }
        }, { 0 }, { 0 }, { 0 }, 0)
        assertEquals(OnlineLyricIssue.TIMEOUT, failure(provider.get(key)))
        assertEquals(OnlineLyricIssue.NETWORK, failure(provider.get(key)))
        assertTrue(provider.get(key) is OnlineLyricResult.Found)
    }

    private fun search(vararg responses: LyricHttpResult): LyricHttpResult {
        val rows = JSONArray()
        responses.forEach { rows.put(JSONObject(it.body!!.decodeToString())) }
        return LyricHttpResult(200, "application/json", rows.toString().encodeToByteArray())
    }

    @Test fun titleOnlyCanMatchWithOrWithoutDurationWithoutSendingPlaceholders() {
        val noArtist = requireNotNull(OnlineLyricKey.from(key.title, "", "", 184_250))
        assertFalse(noArtist.hasExactSignature)
        assertFalse(noArtist.searchUrl().query.contains("artist_name"))
        assertTrue(interpretOfficialLyricSearch(noArtist, search(response(), response(duration = 320.0)))
            is OnlineLyricResult.Found)
        assertTrue(interpretOfficialLyricSearch(noArtist.copy(durationSeconds = null), search(response()))
            is OnlineLyricResult.Found)
    }

    @Test fun titleOnlyNeverChoosesWrongSingerOrLiveVersionToFillThePage() {
        val titleOnly = requireNotNull(OnlineLyricKey.from(key.title, "", "", 0))
        assertEquals(OnlineLyricIssue.AMBIGUOUS, failure(interpretOfficialLyricSearch(titleOnly,
            search(response(), response(artist = "Other singer")))))
        assertEquals(OnlineLyricIssue.AMBIGUOUS, failure(interpretOfficialLyricSearch(titleOnly,
            search(response(), response(duration = 230.0)))))
        assertEquals(OnlineLyricIssue.NOT_FOUND, failure(interpretOfficialLyricSearch(titleOnly,
            search(response(title = key.title + " (Live)")))))
    }

    @Test fun exactSearchFallbackAndDefinitiveVsTemporaryStates() = runBlocking<Unit> {
        val calls = mutableListOf<String>()
        val searchUrls = mutableListOf<java.net.URL>()
        val provider = OfficialOnlineLyrics({
            calls += "exact"
            response(status = 404)
        }, { 0L }, { 0L }, { 0L }, 0, {
            calls += "search"
            searchUrls += it.searchUrl()
            search(response())
        })
        assertTrue(provider.get(key) is OnlineLyricResult.Found)
        assertEquals(listOf("exact", "search"), calls)
        assertEquals("https://lrclib.net/api/search?track_name=Prism+%2B+Echo%3F&artist_name=Fictional+Artist",
            searchUrls.single().toExternalForm())
        calls.clear()
        assertTrue(provider.get(key.copy(artist = null)) is OnlineLyricResult.Found)
        assertEquals(listOf("search"), calls)
        val temporary = OfficialOnlineLyrics({ throw SocketTimeoutException() }, { 0L }, { 0L }, { 0L }, 0,
            { search() })
        assertEquals(OnlineLyricIssue.TIMEOUT, failure(temporary.get(key)))
    }

    @Test fun sourceChainKeepsPlainTextOrWaitsForOtherAuthorizedSource() = runBlocking<Unit> {
        val plain = OnlineLyricResult.Found(emptyList(), listOf("synthetic text"))
        val timed = OnlineLyricResult.Found(listOf(TimedLyric(100, "synthetic timing")))
        val miss = OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val retry = OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        assertEquals(plain, OnlineLyricSources(listOf({ miss }, { plain }, { retry })).get(key))
        assertEquals(timed, OnlineLyricSources(listOf({ plain }, { timed })).get(key))
        assertEquals(retry, OnlineLyricSources(listOf({ miss }, { retry })).get(key))
    }

    @Test fun localPlainTextKeepsUntimedLinesAndRejectsBinary() {
        assertEquals(listOf("甲", "乙"), parseLocalLyricText("[ar:test]\n甲\n乙").plainLines)
        assertEquals(1200L, parseLocalLyricText("[00:01.20]本地").lines.single().startMs)
        assertTrue(parseLocalLyricText("binary\u0000text").isEmpty())
        val utf16 = byteArrayOf(0xff.toByte(), 0xfe.toByte()) + "日本語\nsecond line".toByteArray(Charsets.UTF_16LE)
        assertEquals(listOf("日本語", "second line"), decodeLocalLyricText(utf16).plainLines)
    }

    @Test fun numberedFilenameUsesSecondSearchAfterMissAndPreservesNumericTitles() = runBlocking<Unit> {
        val tested = mutableListOf<String>()
        val provider = OfficialOnlineLyrics({ error("title-only shouldn't try exact") }, { 0L }, { 0L }, { 0L }, 0, {
            tested += it.title
            if (it.title == "Yellow") search(response(title = "Yellow")) else search()
        })
        val numbered = requireNotNull(OnlineLyricKey.from("03 - Yellow", "", "", 184_250))
        assertTrue(provider.get(numbered) is OnlineLyricResult.Found)
        assertEquals(listOf("03 - Yellow", "Yellow"), tested)
        assertNull(numbered.copy(title = "99 Luftballons").withoutTrackNumber())
        assertNull(numbered.copy(title = "1979").withoutTrackNumber())
        assertNull(numbered.copy(durationSeconds = null).withoutTrackNumber())
        val rawWorks = OfficialOnlineLyrics({ error("title-only shouldn't try exact") }, { 0L }, { 0L }, { 0L }, 0, {
            if (it.title != "03 - Yellow") fail("Original match must win")
            search(response(title = "03 - Yellow"))
        })
        assertTrue(rawWorks.get(numbered) is OnlineLyricResult.Found)
        val rateLimited = OfficialOnlineLyrics({ error("title-only shouldn't try exact") }, { 0L }, { 0L }, { 0L }, 0, {
            assertEquals("03 - Yellow", it.title)
            LyricHttpResult(429, retryAfter = "120")
        })
        assertEquals(OnlineLyricIssue.THROTTLED, failure(rateLimited.get(numbered)))
    }

    @Test fun oldTitleOnlyLyricNeedsRecheckAfterActualArtistAppears() {
        val old = key.copy(artist = null)
        assertTrue(old.needsRecheckWith(key))
        assertFalse(key.needsRecheckWith(key.copy(artist = "${key.artist!!.uppercase()} ")))
        assertFalse(key.needsRecheckWith(key.copy(album = null)))
        assertFalse(key.copy(album = null).needsRecheckWith(key))
    }

    @Test fun multiArtistSlashAndDecorativeBracketFallbackAndNullAlbumWork() = runBlocking<Unit> {
        val multi = requireNotNull(OnlineLyricKey.from("晴天（电影插曲）", "周杰伦 / 费玉清 / G.E.M.", "叶惠美", 269_000))
        assertEquals("周杰伦 / 费玉清 / G.E.M.", multi.artist)
        assertEquals("晴天", multi.withoutDecorativeBrackets()?.title)
        assertNull(OnlineLyricKey.from("晴天 (Live)", "周杰伦", "", 269_000)?.withoutDecorativeBrackets())

        val jsonNullAlbum = LyricHttpResult(
            200, "application/json; charset=utf-8",
            JSONObject()
                .put("id", 99)
                .put("trackName", key.title)
                .put("artistName", key.artist)
                .put("albumName", JSONObject.NULL)
                .put("duration", 184.25)
                .put("instrumental", false)
                .put("syncedLyrics", "[00:01.00]Hello world")
                .toString().encodeToByteArray(),
        )
        assertTrue(interpretOfficialLyric(key, jsonNullAlbum) is OnlineLyricResult.Found)
    }
}
