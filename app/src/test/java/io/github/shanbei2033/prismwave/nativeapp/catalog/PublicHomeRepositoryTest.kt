package io.github.shanbei2033.prismwave.nativeapp.catalog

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
}
