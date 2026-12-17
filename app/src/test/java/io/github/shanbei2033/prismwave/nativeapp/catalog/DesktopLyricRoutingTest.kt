package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class DesktopLyricRoutingTest {
    private val key = OnlineLyricKey("Example", "Artist", null, 120.0)
    private val line = OnlineLyricResult.Found(listOf(TimedLyric(1000, "One two")))
    private val word = OnlineLyricResult.Found(listOf(TimedLyric(1000, "One two", listOf(
        TimedLyricWord(1000, 1200, "One "), TimedLyricWord(1200, 1600, "two")
    ))))
    private val missing = OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)

    @Test fun localWordsDoNotLeaveDevice() = runBlocking<Unit> {
        var contacted = false
        val group = OnlineLyricSources(listOf({ contacted = true; missing }))
        assertSame(word, group.get(key, word))
        assertFalse(contacted)
    }

    @Test fun slowerWordsBeatBothLocalAndNetworkLines() = runBlocking<Unit> {
        val firstLine = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val group = OnlineLyricSources(listOf({ firstLine.complete(Unit); line }, { release.await(); word }))
        val result = async { group.get(key, line) }
        firstLine.await()
        assertFalse(result.isCompleted)
        release.complete(Unit)
        assertSame(word, result.await())
    }

    @Test fun originalLocalLineBeatsEquivalentOnlineLineAfterWordChecks() = runBlocking<Unit> {
        val other = OnlineLyricResult.Found(listOf(TimedLyric(1000, "Second")))
        var fallback = false
        val group = OnlineLyricSources(listOf({ other }, { missing }), listOf({ fallback = true; missing }))
        assertSame(line, group.get(key, line))
        assertFalse(fallback)
    }

    @Test fun brokenWordClockCannotWin() = runBlocking<Unit> {
        val invalid = OnlineLyricResult.Found(listOf(TimedLyric(1000, "One", listOf(TimedLyricWord(1000, 900, "One")))))
        assertFalse(invalid.lines.hasWordTiming)
        assertSame(line, OnlineLyricSources(listOf({ invalid })).get(key, line))
    }

    @Test fun timeoutNeverTurnsIntoAbsence() = runBlocking<Unit> {
        val group = OnlineLyricSources(listOf({ missing }, { awaitCancellation() }), sourceTimeoutMs = 25L)
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT), group.get(key))
        assertSame(line, group.get(key, line))
    }

    @Test fun trackChangeCancelsAllRequests() = runBlocking<Unit> {
        val entered = CompletableDeferred<Unit>()
        val stopped = CompletableDeferred<Unit>()
        val group = OnlineLyricSources(listOf({ entered.complete(Unit); try { awaitCancellation() } finally { stopped.complete(Unit) } }))
        val old = async { group.get(key) }
        entered.await()
        old.cancelAndJoin()
        assertTrue(stopped.isCompleted)
    }

    @Test fun explicitClocksAndOffsetAreAppliedOnce() {
        val body = "[00:01.00]<00:01.00>One <00:01.20>two<00:01.60>"
        assertEquals(word.lines, parseLocalLyricText(body).lines)
        val offset = parseLrc("[offset:+100]\n$body").single()
        assertEquals(1100L, offset.startMs)
        assertEquals(1700L, offset.words.last().endMs)
        assertFalse(parseLrc("[00:01.00]One two").hasWordTiming)
    }

    @Test fun providerIdMustBelongToTheRightCatalog() {
        val track = CatalogTrack("local", "Example", "Artist", "", 120000L, provider = "netease", providerTrackId = "942")
        assertEquals("942", netEaseTrackId(track))
        assertNull(netEaseTrackId(track.copy(provider = "qq")))
        assertNull(netEaseTrackId(track.copy(providerTrackId = "942&x=1")))
    }

    @Test fun safeSiblingOrder() {
        val children = listOf(SidecarChild("audio", "Song.flac"), SidecarChild("a", "Song.qrc"),
            SidecarChild("b", "Song.YRC"), SidecarChild("c", "Song.lrc"), SidecarChild("d", "Other.txt"))
        assertEquals(listOf("b", "a", "c"), selectLyricChildren("audio", children).map { it.id })
    }

    @Test fun exactLinesDoNotHideEnhancedSearchMatch() = runBlocking<Unit> {
        fun payload(text: String) = JSONObject().put("id", 2).put("trackName", key.title).put("artistName", key.artist)
            .put("duration", 120.0).put("syncedLyrics", text)
        fun http(value: Any) = LyricHttpResult(200, "application/json", value.toString().encodeToByteArray())
        val provider = OfficialOnlineLyrics(transport = { http(payload("[00:01.00]One two")) },
            searchTransport = { http(JSONArray().put(payload("[00:01.00]<00:01.00>One <00:01.20>two<00:01.60>"))) },
            clientSpacingMs = 0)
        assertEquals(word, provider.get(key))
    }
}
