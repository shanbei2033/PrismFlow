package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** Synthetic timing only. No upstream lyric body is kept in the source archive. */
class AmllOnlineLyricsTest {
    private val key = OnlineLyricKey("Sample", "A", null, 120.0)
    private val mid = "0032UZe62rZk9K"
    private val id = 8_713_122_671_638_320L
    private fun xml(body: String) = """<tt xmlns="http://www.w3.org/ns/ttml"
        xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body dur="2:00.000"><div>$body</div></body></tt>"""
    private val words = xml("""<p begin="0.100">
        <span begin="0.100" end="0.400">One</span> <span begin="0.520" end="0.700">two</span>
        <span ttm:role="x-bg" begin="0.250" end="0.650"><span begin="0.255" end="0.300">other</span></span>
        <span ttm:role="x-translation">translation</span></p>""")
    private fun row() = JSONObject().put("id", id).put("musicNames", JSONArray().put("Sample"))
        .put("artistNames", JSONArray().put("A")).put("qqMusicIds", JSONArray().put(mid))
        .put("format", "ttml").put("lyrics", words)
    private fun reply(data: JSONObject) = LyricHttpResult(200, "application/json; charset=utf-8",
        JSONObject().put("status", 200).put("data", data).toString().encodeToByteArray())
    private fun page(vararg rows: JSONObject) = reply(JSONObject().put("items", JSONArray(rows.toList()))
        .put("pagination", JSONObject().put("total", rows.size).put("hasMore", false)))

    @Test fun decimalTimeAndMix() {
        assertEquals(185800L, amllMillis("3:05.800"))
        assertEquals(115L, amllMillis("0.115"))
        assertEquals(556L, amllMillis("556ms"))
        assertNull(amllMillis("2:65.15"))
        val line = parseAmllTtml(words)!!.lines.single()
        assertTrue(line.hasWordTiming)
        assertEquals("One two", line.text)
        assertEquals(listOf(100L, 520L), line.words.map { it.startMs })
        assertEquals(listOf(400L, 700L), line.words.map { it.endMs })
    }

    @Test fun lineFallbackAndUnsafeXml() {
        assertFalse(parseAmllTtml(xml("""<p begin="00:01.500">line only</p>"""))!!.lines.hasWordTiming)
        assertNull(parseAmllTtml("<!DOCTYPE tt>$words"))
        assertNull(parseAmllTtml("<html/>"))
        assertNull(parseAmllTtml(xml("<p>no timestamps</p>")))
    }

    @Test fun exactIdHitsCommunityNotQqAndCacheCanBeCleared() = runBlocking<Unit> {
        var requests = 0
        val source = AmllOnlineLyrics(transport = {
            requests++
            assertEquals("https://api.amll.dev/v1/lyrics/get?qqMusicId=$mid", it.toString())
            reply(row())
        })
        val ids = AmllIds(qqMid = mid)
        val match = source.get(key, ids) as OnlineLyricResult.Found
        assertEquals("AMLL", match.credit!!.sourceName)
        assertEquals(match, source.get(key, ids))
        assertEquals(1, requests)
        source.clear()
        assertEquals(match, source.get(key, ids))
        assertEquals(2, requests)
    }

    @Test fun byNameKeepsExactLongAndWinsAgainstQuickLines() = runBlocking<Unit> {
        val requests = arrayListOf<String>()
        val source = AmllOnlineLyrics(transport = {
            requests += it.query
            if (it.path.endsWith("search")) page(row()) else reply(row())
        })
        val lines = OnlineLyricResult.Found(listOf(TimedLyric(100L, "One two")))
        val result = OnlineLyricSources.desktop(amll = source, lrclib = { lines }).get(key, lines)
        assertTrue((result as OnlineLyricResult.Found).lines.hasWordTiming)
        assertEquals(listOf("musicName=Sample&artistName=A&pageSize=20", "id=$id"), requests)
    }

    @Test fun multipleUnrelatedVersionsStayAmbiguous() = runBlocking<Unit> {
        val source = AmllOnlineLyrics(transport = {
            page(row(), row().put("id", 12).put("qqMusicIds", JSONArray().put("00000000000012")))
        })
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.AMBIGUOUS), source.get(key))
    }

    @Test fun noArtistRequiresDurationEvidence() = runBlocking<Unit> {
        val source = AmllOnlineLyrics(transport = { if (it.path.endsWith("search")) page(row()) else reply(row()) })
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.AMBIGUOUS),
            source.get(key.copy(artist = null, durationSeconds = 70.0)))
        assertTrue(source.get(key.copy(artist = null)) is OnlineLyricResult.Found)
    }

    @Test fun transientDoesNotCountAsMiss() = runBlocking<Unit> {
        val source = AmllOnlineLyrics(transport = { LyricHttpResult(429) })
        val result = OnlineLyricSources.desktop(amll = source, lrclib = {
            OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        }).get(key)
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED), result)
    }

    @Test fun identifiersNeverAcceptDelimitersOrSendPaths() {
        assertTrue(AmllIds("bad&qq=1", "file://secret", "../private").lookups().isEmpty())
        assertEquals(listOf("isrc" to "USUG11901494"), AmllIds(isrc = "US-UG1-19-01494").lookups())
    }

    @Test fun negativeClockDoesNotThrottleAndZeroDurationSpanKeepsWordTiming() = runBlocking<Unit> {
        var now = -500_000L
        val source = AmllOnlineLyrics(
            transport = { if (it.path.endsWith("search")) page(row()) else reply(row()) },
            clock = { now },
        )
        assertTrue(source.get(key) is OnlineLyricResult.Found)

        val ttmlWithZeroDur = xml(
            """<p begin="0.100" end="1.000"><span begin="0.100" end="0.100">One</span> <span begin="0.200" end="0.500">two</span><span begin="0.500" end="0.600"> </span></p>"""
        )
        val parsed = requireNotNull(parseAmllTtml(ttmlWithZeroDur))
        assertTrue(parsed.lines.hasWordTiming)
        assertEquals("One two", parsed.lines.single().text)
    }
}
