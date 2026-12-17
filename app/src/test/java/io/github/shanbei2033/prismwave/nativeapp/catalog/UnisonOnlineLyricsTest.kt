package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UnisonOnlineLyricsTest {
    private val key = OnlineLyricKey("Synthetic & Song", "Sample Artist", null, 6.0)
    private val video = "synthetic12"
    private val curator = "a".repeat(64)
    private val ttml = """<tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="00:01.250"><span>First</span> test</p><p begin="2.5s">Next</p>
        </div></body></tt>"""

    private fun response(
        text: String = ttml, format: String = "ttml", artist: String = "Sample Artist",
        duration: Double = 6.0, link: String = video, author: String = curator, matchedBy: String = "direct",
    ) = LyricHttpResult(
        200,
        "application/json; charset=utf-8",
        JSONObject().put("success", true).put("matchedBy", matchedBy)
            .put("data", JSONObject().put("song", key.title).put("artist", artist)
                .put("videoId", link).put("duration", duration).put("format", format).put("lyrics", text)
                .put("submitter", JSONObject().put("keyId", author).put("displayName", "Sample contributor")))
            .toString().encodeToByteArray(),
        etag = "\"sample\"",
    )

    @Test fun timedTtmlIncludesBothCredits() {
        val result = interpretUnison(key, response()) as OnlineLyricResult.Found
        assertEquals(listOf(1_250L, 2_500L), result.lines.map(TimedLyric::startMs))
        assertEquals(listOf("First test", "Next"), result.lines.map(TimedLyric::text))
        val credits = result.credit!!
        assertEquals("https://unison.betterlyrics.org/song/$video", credits.sourceUrl)
        assertEquals("Sample contributor", credits.contributor)
        assertEquals("https://unison.betterlyrics.org/curator/$curator", credits.contributorUrl)
    }

    @Test fun rejectsEntityDeclarationsAndExcessiveDepth() {
        val entity = """<!DOCTYPE tt [<!ENTITY x SYSTEM "file:///example/not-a-lyric">]>"""
        assertTrue(parseUnisonTtml(entity + ttml.replace("Next", "&x;")).lines.isEmpty())
        assertTrue(parseUnisonTtml(ttml.replace("<div>", "<div>".repeat(40))
            .replace("</div>", "</div>".repeat(40))).plainLines.isEmpty())
    }

    @Test fun plainTextIsNotPretendedTimed() {
        val result = interpretUnison(key, response(text = "First test\nNext", format = "plain"))
            as OnlineLyricResult.Found
        assertTrue(result.lines.isEmpty())
        assertEquals(listOf("First test", "Next"), result.plainLines)
    }

    @Test fun rejectsWrongArtistWrongDurationLinksAndInvalidCredits() {
        val ambiguous = OnlineLyricResult.Unavailable(OnlineLyricIssue.AMBIGUOUS)
        val invalid = OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
        assertEquals(ambiguous, interpretUnison(key, response(artist = "Unrelated Artist")))
        assertEquals(ambiguous, interpretUnison(key, response(duration = 15.0)))
        assertEquals(ambiguous, interpretUnison(key, response(matchedBy = "linked_video")))
        assertEquals(invalid, interpretUnison(key, response(link = "external.invalid")))
        assertEquals(invalid, interpretUnison(key, response(author = "../someone")))
    }

    @Test fun urlUsesOnlyDocumentedPublicQueryParameters() {
        val url = unisonQuery(key)
        assertNotNull(url)
        assertEquals("unison.betterlyrics.org", url!!.host)
        assertEquals("song=Synthetic+%26+Song&artist=Sample+Artist&duration=6", url.query)
        assertNull(unisonQuery(key.copy(artist = null)))
    }

    @Test fun freshCacheReturnsImmediatelyAndExpiredCacheRevalidates() = runBlocking {
        var instant = 10_000L
        val calls = mutableListOf<String?>()
        val source = UnisonOnlineLyrics(transport = { _, etag ->
            calls += etag
            if (etag == null) response() else LyricHttpResult(304)
        }, now = { instant })
        val first = source.get(key)
        assertEquals(first, source.get(key))
        assertEquals(1, calls.size)
        instant += 15 * 60 * 1_000L + 1_000L
        assertEquals(first, source.get(key))
        assertEquals(listOf(null, "\"sample\""), calls)
    }
}
