package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class DesktopQqLyricsTest {
    private val key = requireNotNull(OnlineLyricKey.from("Neon Echo", "North feat. East", "Demo", 185_000))
    private val song = QqSong("81", "abC", "Neon Echo", "East / North", "Demo", 185.0)
    private val words = "[1400,310]Prism(1400,150) Flow(1550,160)"
    private val lines = "[00:01.30]Fixture One\n[00:04.008]Fixture Two"

    private class Fixture(
        val candidates: List<QqSong>,
        override val supportsWords: Boolean = true,
        val answer: (String, QqFormat) -> QqReply<String>
    ) : QqLyricsTransport {
        val queries = mutableListOf<String>()
        val calls = mutableListOf<Pair<String, QqFormat>>()
        override suspend fun search(query: String): QqReply<List<QqSong>> {
            queries += query
            return QqReply.Success(candidates)
        }
        override suspend fun lyrics(id: String, mid: String, format: QqFormat): QqReply<String> {
            calls += mid to format
            return answer(mid, format)
        }
    }

    @Test fun rawAndWrappedWordsCarryRealMilliseconds() {
        val raw = parsePlainQrc(words).single()
        assertEquals(1400L, raw.startMs)
        assertEquals("Prism Flow", raw.text)
        assertEquals(listOf(1400L, 1550L), raw.words.map { it.startMs })
        assertEquals(listOf(1550L, 1710L), raw.words.map { it.endMs })
        assertEquals(raw, parsePlainQrc("<LyricContent><![CDATA[$words]]></LyricContent>").single())
        assertEquals(raw, parsePlainQrc("<Lyric_1 LyricContent='[ar:Demo]&#10;$words'/>").single())
        assertTrue(parsePlainQrc("[1000,180](1000,180,0)Yrc").isEmpty())
        assertTrue(parsePlainQrc("[00:01.00]LRC").isEmpty())
        assertTrue(parsePlainQrc("deadbeefdeadbeef").isEmpty())
        assertTrue(parsePlainQrc("X".repeat(100_000)).isEmpty())
    }

    @Test fun singersCanChangeOrderAndWordsWin() = runBlocking<Unit> {
        val transport = Fixture(listOf(song.copy(title = "Neon Echo (live)"), song.copy(mid = "newMid"))) { _, f ->
            assertEquals(QqFormat.WORDS, f)
            QqReply.Success(words)
        }
        val result = DesktopQqLyrics(transport).get(key) as OnlineLyricResult.Found
        assertEquals(listOf("Neon Echo North feat. East"), transport.queries)
        assertEquals(2, result.lines.single().words.size)
        assertEquals(listOf("newMid" to QqFormat.WORDS), transport.calls)
    }

    @Test fun missingWordsUseLineAndCandidateMidIsDeduped() = runBlocking<Unit> {
        val transport = Fixture(listOf(song, song.copy(mid = "aBc"))) { _, f ->
            if (f == QqFormat.WORDS) QqReply.Failure(OnlineLyricIssue.NOT_FOUND)
            else QqReply.Success(lines)
        }
        val result = DesktopQqLyrics(transport).get(key) as OnlineLyricResult.Found
        assertEquals(listOf(1300L, 4008L), result.lines.map(TimedLyric::startMs))
        assertEquals(listOf(QqFormat.WORDS, QqFormat.LINE), transport.calls.map { it.second })
    }

    @Test fun titleOnlyNeverGuessesAcrossArtists() = runBlocking<Unit> {
        val transport = Fixture(listOf(song, song.copy(mid = "x", artist = "Another Band"))) { _, _ ->
            error("must not request an ambiguous lyric")
        }
        val result = DesktopQqLyrics(transport).get(key.copy(artist = null)) as OnlineLyricResult.Unavailable
        assertEquals(OnlineLyricIssue.AMBIGUOUS, result.issue)
        assertTrue(transport.calls.isEmpty())
    }

    @Test fun lineOnlyAndPlainDoNotCreateKaraokeTimes() = runBlocking<Unit> {
        val transport = Fixture(listOf(song), false) { _, _ -> QqReply.Success("Plain test") }
        val source = DesktopQqLyrics(transport)
        source.word(key)
        assertTrue(transport.queries.isEmpty())
        val result = source.line(key) as OnlineLyricResult.Found
        assertTrue(result.lines.isEmpty())
        assertEquals(listOf("Plain test"), result.plainLines)
        assertEquals(listOf(song.mid to QqFormat.LINE), transport.calls)
    }

    @Test fun transportErrorsRemainInconclusiveAndCancellationPropagates() = runBlocking<Unit> {
        val transport = Fixture(listOf(song)) { _, f ->
            if (f == QqFormat.WORDS) throw java.net.SocketTimeoutException()
            QqReply.Failure(OnlineLyricIssue.NOT_FOUND)
        }
        val outcome = DesktopQqLyrics(transport).get(key) as OnlineLyricResult.Unavailable
        assertEquals(OnlineLyricIssue.TIMEOUT, outcome.issue)
        val cancelled = Fixture(listOf(song)) { _, _ -> throw CancellationException() }
        try { DesktopQqLyrics(cancelled).get(key); fail("cancellation swallowed") }
        catch (_: CancellationException) { }
    }
}
