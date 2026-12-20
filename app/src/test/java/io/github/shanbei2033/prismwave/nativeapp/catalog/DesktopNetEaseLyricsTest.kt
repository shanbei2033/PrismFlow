package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.net.SocketTimeoutException
import java.net.URL
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class DesktopNetEaseLyricsTest {
    private val key = OnlineLyricKey("Project + One", "Cloud & Prism", "Trial", 60.0)

    private fun provider(request: suspend (URL) -> LyricHttpResult) =
        DesktopNetEaseLyrics(request, spacingMs = 0)

    private fun json(root: JSONObject) = LyricHttpResult(200, "application/json; charset=UTF-8",
        root.put("code", 200).toString().encodeToByteArray())

    private fun song(id: Long = 42, artist: String = "Prism / Cloud", seconds: Int = 60): JSONObject =
        JSONObject().put("id", id).put("name", key.title)
            .put("ar", JSONArray().put(JSONObject().put("name", artist)))
            .put("al", JSONObject().put("name", "Trial")).put("dt", 1000 * seconds)

    private fun search(vararg songs: JSONObject) = json(JSONObject().put("result",
        JSONObject().put("songs", JSONArray(songs.toList())).put("songCount", songs.size)))

    private fun payload(yrc: String = "", lrc: String = "") =
        json(JSONObject().put("yrc", JSONObject().put("lyric", yrc))
            .put("lrc", JSONObject().put("lyric", lrc)))

    private fun problem(result: OnlineLyricResult) = (result as OnlineLyricResult.Unavailable).issue

    @Test fun desktopIdentityAndWordTimesPreserved() = runBlocking {
        val paths = mutableListOf<URL>()
        val source = provider { url ->
            paths += url
            if (url.path == "/api/cloudsearch/pc") search(song(1, seconds = 71), song(42), song(7, "Others"))
            else payload("[1000,900](1000,200,0)One (1250,650,0)two", "[00:02]line fallback")
        }
        val hit = source.lookup(key)
        assertTrue(hit.wordSynced)
        val line = (hit.result as OnlineLyricResult.Found).lines.single()
        assertEquals(1_000L, line.startMs)
        assertEquals("One two", line.text)
        assertEquals(listOf(TimedLyricWord(1000, 1200, "One "), TimedLyricWord(1250, 1900, "two")), line.words)
        assertTrue(paths.all { it.protocol == "https" && it.host == "music.163.com" && it.userInfo == null })
        assertTrue(paths[0].query.contains("s=Project%20%2B%20One%20Cloud%20%26%20Prism&"))
        assertTrue(paths[1].query.startsWith("id=42&"))
        assertEquals(hit.result, source.get(key))
        assertEquals(2, paths.size)
        source.clear()
        source.lookup(key)
        assertEquals(4, paths.size)
    }

    @Test fun directIdAvoidsSearchAndMalformedYrcFallsBackToLrc() = runBlocking {
        val source = provider { url ->
            assertEquals("/api/song/lyric/v1", url.path)
            payload("[123,234]not timed", "[00:04.56]line")
        }
        val hit = source.lookup(key, "42")
        assertFalse(hit.wordSynced)
        assertEquals(TimedLyric(4_560, "line"), (hit.result as OnlineLyricResult.Found).lines.single())
        assertEquals(OnlineLyricIssue.MISMATCH, problem(source.byId(key, "123&another=1")))
    }

    @Test fun malformedWordTimesRejectedAndElrcPreserved() = runBlocking {
        assertTrue(parsePlainYrc("[0,1500](200,20,0)A(10,400,0)B").isEmpty())
        assertTrue(parsePlainYrc("[0,400](100,9900000,0)A").isEmpty())
        val source = provider { payload(lrc = "[00:01.00]<00:01.00>One <00:01.20>two<00:01.60>") }
        val hit = source.lookup(key, "42")
        assertTrue(hit.wordSynced)
        assertEquals(2, (hit.result as OnlineLyricResult.Found).lines.single().words.size)
    }

    @Test fun titleOnlyRejectsAmbiguousArtists() = runBlocking {
        val source = provider { url ->
            assertEquals("/api/cloudsearch/pc", url.path)
            search(song(), song(56, "Other"))
        }
        assertEquals(OnlineLyricIssue.AMBIGUOUS, problem(source.get(key.copy(artist = null))))
    }

    @Test fun filenameRecoveryAndPlainFallback() = runBlocking {
        var queries = 0
        val source = provider { url ->
            when {
                url.path == "/api/cloudsearch/pc" && queries++ == 0 -> search()
                url.path == "/api/cloudsearch/pc" -> {
                    assertFalse(url.query.contains("03"))
                    search(song())
                }
                else -> payload(lrc = "Plain one\nPlain two")
            }
        }
        val found = source.get(key.copy(artist = null, title = "03 - Project + One")) as OnlineLyricResult.Found
        assertTrue(found.lines.isEmpty())
        assertEquals(listOf("Plain one", "Plain two"), found.plainLines)
        assertEquals(2, queries)
    }

    @Test fun doNotTreatHttpDenialTimeoutOrMalformedResponseAsMissing() = runBlocking {
        for (code in listOf(401, 403)) {
            assertEquals(OnlineLyricIssue.ACCESS_DENIED, problem(provider { LyricHttpResult(code) }.get(key)))
        }
        assertEquals(OnlineLyricIssue.NOT_FOUND, problem(provider { LyricHttpResult(404) }.get(key)))
        for (code in listOf(500)) {
            assertEquals(OnlineLyricIssue.PROVIDER, problem(provider { LyricHttpResult(code) }.get(key)))
        }
        assertEquals(OnlineLyricIssue.INVALID_RESPONSE,
            problem(provider { LyricHttpResult(200, "text/html", byteArrayOf(1)) }.get(key)))
        assertEquals(OnlineLyricIssue.TIMEOUT, problem(provider { throw SocketTimeoutException() }.get(key)))
        assertEquals(OnlineLyricIssue.NOT_FOUND, problem(provider { search() }.get(key)))
        assertEquals(OnlineLyricIssue.INSTRUMENTAL,
            problem(provider { json(JSONObject().put("nolyric", true)) }.byId(key, "42")))
    }

    @Test fun backoffAndPrivacy() = runBlocking {
        var calls = 0
        val source = provider { calls++; LyricHttpResult(429, retryAfter = "300") }
        assertEquals(OnlineLyricIssue.MISMATCH, problem(source.get(key.copy(title = "file:///private"))))
        assertEquals(0, calls)
        repeat(2) { assertEquals(OnlineLyricIssue.THROTTLED, problem(source.get(key))) }
        assertEquals(1, calls)
    }

    @Test fun preserveCancellation() = runBlocking {
        var observed = false
        try {
            provider { throw CancellationException() }.get(key)
        } catch (_: CancellationException) { observed = true }
        assertTrue(observed)
    }

    @Test fun knownArtistMatchesRadioEditTitleWithoutMixingRemixOrLive() = runBlocking {
        val levelsKey = OnlineLyricKey("Levels", "Avicii", "", 201.0)
        val radioEdit = JSONObject().put("id", 16345145).put("name", "Levels (Radio Edit)")
            .put("ar", JSONArray().put(JSONObject().put("name", "Avicii")))
            .put("al", JSONObject().put("name", "Levels")).put("dt", 199_906)
        val remix = JSONObject().put("id", 16345149).put("name", "Levels (Skrillex Remix)")
            .put("ar", JSONArray().put(JSONObject().put("name", "Avicii")))
            .put("al", JSONObject().put("name", "Levels (Remixes)")).put("dt", 201_000)
        val source = provider { url ->
            if (url.path == "/api/cloudsearch/pc") search(remix, radioEdit)
            else payload("[1000,900](1000,400,0)Oh (1400,500,0)sometimes", "[00:01]Oh sometimes")
        }
        val hit = source.lookup(levelsKey)
        assertTrue(hit.wordSynced)
        assertTrue(hit.result is OnlineLyricResult.Found)
    }
}
