package io.github.shanbei2033.prismwave.nativeapp.catalog

import io.github.shanbei2033.prismwave.nativeapp.hits.HitsScheduleRepository
import java.time.Instant
import java.time.LocalDate
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AutoCoverAndLyricsAccuracyTest {

    @Test fun longRoadToHellAutoAppliesCoverAndMetadataDespiteCollabCreditsAndCoverNoise() {
        val aviciiCollab1 = TrackMetadataCandidate(
            id = "27580347",
            title = "Long Road To Hell",
            artist = "Avicii, Audra Mae",
            album = "True",
            durationMs = 222_000L,
            source = MetadataSource.NetEase,
            coverRef = "https://p1.music.126.net/true/cover1.jpg",
        )
        val aviciiSolo = TrackMetadataCandidate(
            id = "1440800123",
            title = "Long Road To Hell",
            artist = "Avicii",
            album = "True",
            durationMs = 222_150L,
            source = MetadataSource.ITunes,
            coverRef = "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/true/600x600bb.jpg",
        )
        val aviciiCollab2 = TrackMetadataCandidate(
            id = "27580399",
            title = "Long Road To Hell",
            artist = "Avicii, Audra Mae",
            album = "True (Bonus Edition)",
            durationMs = 222_400L,
            source = MetadataSource.NetEase,
            coverRef = "https://p2.music.126.net/true/cover2.jpg",
        )
        val charlieCover = TrackMetadataCandidate(
            id = "999999",
            title = "Long Road To Hell",
            artist = "Charlie Wang",
            album = "Avicii cover",
            durationMs = 222_000L,
            source = MetadataSource.NetEase,
            coverRef = "https://p1.music.126.net/fake/cover.jpg",
        )

        // Multi-source: blank artist, 3:42 (222s) -> auto-applies Avicii, NEVER Charlie Wang or null!
        val multi = bestAutomaticMatch(
            title = "Long Road To Hell",
            artist = "",
            album = "",
            durationMs = 222_000L,
            rows = listOf(charlieCover, aviciiCollab1, aviciiSolo, aviciiCollab2),
        )
        assertNotNull(multi)
        assertTrue(sameArtistEntity("Avicii", multi!!.artist))
        assertEquals("True", multi.album)

        // Single fast China source (NetEase only): still auto-applies Avicii!
        val singleSource = bestAutomaticMatch(
            title = "Long Road To Hell",
            artist = null,
            album = null,
            durationMs = 222_000L,
            rows = listOf(charlieCover, aviciiCollab1, aviciiCollab2),
        )
        assertNotNull(singleSource)
        assertTrue(sameArtistEntity("Avicii", singleSource!!.artist))
    }

    @Test fun autoLyricsTreatsSoloAndCollabEditionsOfSamePrimaryArtistAsCompatible() = runBlocking {
        val lrthKey = requireNotNull(OnlineLyricKey.from("Long Road To Hell", "", "", 222_000L))

        // 1. LRCLIB search with Avicii (Standard) + Avicii, Audra Mae (Bonus) + Charlie Wang (Avicii cover)
        val lrclibRows = JSONArray()
            .put(JSONObject().put("id", 1).put("trackName", "Long Road To Hell").put("artistName", "Charlie Wang")
                .put("albumName", "Avicii cover").put("duration", 222.0).put("instrumental", false)
                .put("syncedLyrics", "[00:01.00]Fake cover"))
            .put(JSONObject().put("id", 2).put("trackName", "Long Road To Hell").put("artistName", "Avicii")
                .put("albumName", "True").put("duration", 222.0).put("instrumental", false)
                .put("syncedLyrics", "[00:01.00]Real line one"))
            .put(JSONObject().put("id", 3).put("trackName", "Long Road To Hell").put("artistName", "Avicii, Audra Mae")
                .put("albumName", "True (Bonus Edition)").put("duration", 222.5).put("instrumental", false)
                .put("syncedLyrics", "[00:01.00]Real line one"))
        val lrclibResult = interpretOfficialLyricSearch(
            lrthKey,
            LyricHttpResult(200, "application/json", lrclibRows.toString().encodeToByteArray()),
        )
        assertTrue("Expected Found, got $lrclibResult", lrclibResult is OnlineLyricResult.Found)
        assertEquals("Real line one", (lrclibResult as OnlineLyricResult.Found).lines.single().text)

        // 2. DesktopNetEaseLyrics with Avicii + Avicii, Audra Mae + Charlie Wang (Avicii cover)
        val neSearch = JSONObject().put("code", 200).put(
            "result",
            JSONObject().put("songCount", 3).put(
                "songs",
                JSONArray()
                    .put(JSONObject().put("id", 901).put("name", "Long Road To Hell")
                        .put("ar", JSONArray().put(JSONObject().put("name", "Charlie Wang")))
                        .put("al", JSONObject().put("name", "Avicii cover")).put("dt", 222_000))
                    .put(JSONObject().put("id", 902).put("name", "Long Road To Hell")
                        .put("ar", JSONArray().put(JSONObject().put("name", "Avicii")))
                        .put("al", JSONObject().put("name", "True")).put("dt", 222_000))
                    .put(JSONObject().put("id", 903).put("name", "Long Road To Hell")
                        .put("ar", JSONArray().put(JSONObject().put("name", "Avicii")).put(JSONObject().put("name", "Audra Mae")))
                        .put("al", JSONObject().put("name", "True (JP Limited)")).put("dt", 222_400)),
            ),
        )
        val neLyric = JSONObject().put("code", 200)
            .put("yrc", JSONObject().put("lyric", "[1000,1000](1000,500,0)Long (1500,500,0)road"))
            .put("lrc", JSONObject().put("lyric", "[00:01.00]Long road"))
        val netEase = DesktopNetEaseLyrics(request = { url ->
            val body = if (url.path.contains("cloudsearch")) neSearch else neLyric
            LyricHttpResult(200, "application/json; charset=utf-8", body.toString().encodeToByteArray())
        }, spacingMs = 0)
        val neHit = netEase.lookup(lrthKey)
        assertTrue(neHit.wordSynced)
        assertTrue(neHit.result is OnlineLyricResult.Found)

        // 3. GDStudio types=lyric fallback via OnlineLyricSources.desktop
        val gdApi = GdStudioApi { url ->
            if (url.contains("types=search")) {
                PublicSearchResponse(
                    200,
                    """[{"id":27580347,"url_id":27580347,"lyric_id":27580347,"name":"Long Road To Hell","artist":["Avicii","Audra Mae"],"album":"True"}]""",
                )
            } else {
                PublicSearchResponse(200, """{"lyric":"[00:02.00]GDStudio synced line"}""")
            }
        }
        val sources = OnlineLyricSources.desktop(
            lrclib = { OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND) },
            gdStudio = gdApi,
        )
        val fallbackResult = sources.get(lrthKey)
        assertTrue(fallbackResult is OnlineLyricResult.Found)
        assertEquals("GDStudio synced line", (fallbackResult as OnlineLyricResult.Found).lines.single().text)
    }

    @Test fun aospJsonNullLiteralAndNumericIdBugsAreFixedAcrossParsers() = runBlocking {
        // 1. DailyAlbumRepository parses real NetEase numeric album/song IDs
        val dailyJson = JSONObject("""{
            "album": {
                "id": 34826109,
                "name": "叶惠美",
                "size": 3,
                "picUrl": "http://p1.music.126.net/abc/10995116.jpg",
                "artist": {"name": "周杰伦"}
            },
            "songs": [
                {"id": 186016, "name": "晴天", "dt": 269000, "ar": [{"name": "周杰伦"}]},
                {"id": 186017, "name": "以父之名", "dt": 339000, "ar": [{"name": "周杰伦"}]},
                {"id": 186018, "name": "东风破", "dt": 313000, "ar": [{"name": "周杰伦"}]}
            ]
        }""")
        val edition = parseDailyAlbum(LocalDate.of(2026, 12, 20), dailyJson)
        assertNotNull(edition)
        assertEquals("34826109", edition!!.album.id)
        assertEquals(3, edition.tracks.size)
        assertEquals("netease:186016", edition.tracks.first().id)

        // 2. PublicSearchRepository never turns JSON null into "null" IDs or titles
        val qqNullJson = """{"code":0,"data":{"song":{"itemlist":[
            {"mid":null,"name":"Bad","singer":"X"},
            {"mid":"001ValidMid","name":"Good","singer":null}
        ]}}}"""
        val qqParsed = parsePublicSearch(PublicSource.QQ, PublicSearchResponse(200, qqNullJson))
        assertEquals(1, qqParsed.items.size)
        assertEquals("qq:001ValidMid", qqParsed.items.single().track.id)
        assertEquals("", qqParsed.items.single().track.artist)

        val audiusNullJson = """{"data":[
            {"id":null,"title":"Bad"},
            {"id":"Valid123","title":"Good","user":{"name":null},"artwork":{"480x480":null}}
        ]}"""
        val audiusParsed = parsePublicSearch(PublicSource.AUDIUS, PublicSearchResponse(200, audiusNullJson))
        assertEquals(1, audiusParsed.items.size)
        assertEquals("audius:Valid123", audiusParsed.items.single().track.id)
        assertEquals("", audiusParsed.items.single().track.artist)
        assertNull(audiusParsed.items.single().track.artworkUri)

        // 3. MusicBrainz null joinphrase and Deezer empty cover placeholder
        val mbJson = JSONObject("""{"recordings":[{"id":"r1","title":"Song","length":200000,
            "artist-credit":[{"name":"Artist","joinphrase":null}],
            "releases":[{"id":"76df3287-6cda-33eb-8e9a-044b5e15ffdd","title":null,"status":"Official"}]}]}""")
        val mbRow = titleMetadataRows(mbJson, MetadataSource.MusicBrainz)!!.single()
        assertEquals("Artist", mbRow.artist)
        assertEquals("", mbRow.album)

        val dzPlaceholder = JSONObject("""{"data":[{"id":55,"title":"Song","duration":200,
            "artist":{"name":"Artist"},
            "album":{"title":"Alb","cover_xl":"https://cdn-images.dzcdn.net/images/cover/d41d8cd98f00b204e9800998ecf8427e/1000x1000.jpg"}}]}""")
        val dzRow = titleMetadataRows(dzPlaceholder, MetadataSource.Deezer)!!.single()
        assertNull(dzRow.coverRef)
        assertNull(publicImageUrl("https://p1.music.126.net/abc/18686200114669622.jpg"))
        assertNull(publicImageUrl("https://p1.music.126.net/abc/5639395138885805.jpg"))

        // 4. Unison rejects null displayName instead of accepting "null"
        val unisonNullAuthor = LyricHttpResult(
            200,
            "application/json",
            JSONObject().put("success", true).put(
                "data",
                JSONObject().put("song", "Song").put("artist", "Artist").put("videoId", "synthetic12")
                    .put("duration", 10.0).put("format", "plain").put("lyrics", "Hello")
                    .put("submitter", JSONObject().put("keyId", "a".repeat(64)).put("displayName", JSONObject.NULL)),
            ).toString().encodeToByteArray(),
        )
        assertEquals(
            OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE),
            interpretUnison(OnlineLyricKey("Song", "Artist", null, 10.0), unisonNullAuthor),
        )

        // 5. HitsScheduleRepository handles UTF-8 BOM in latest.json
        val bomDate = "2026-12-15"
        val hitsRepo = HitsScheduleRepository { path ->
            when (path) {
                "latest.json" -> "\uFEFF{\"active_edition_date\":\"$bomDate\",\"schedule_url\":\"https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/schedules/$bomDate.json\"}"
                "schedules/$bomDate.json" -> "\uFEFF{\"edition_date\":\"$bomDate\",\"tracks\":[]}"
                else -> throw java.io.IOException("404")
            }
        }
        val schedule = hitsRepo.load(Instant.parse("2026-12-16T14:00:00Z"))
        assertEquals(LocalDate.parse(bomDate), schedule.date)

        // 6. Escaped ICU4C regexes parse LRC, metadata tags, YRC, and QRC cleanly
        val lrc = parseLrc("[offset:100]\n[00:01.00]Line")
        assertEquals(1_100L, lrc.single().startMs)
        assertEquals(listOf("Plain"), parseLocalLyricText("[ti:Title]\nPlain").plainLines)
        assertEquals(1, parsePlainYrc("[1000,500](1000,500,0)Word").size)
        assertEquals(1, parsePlainQrc("<LyricContent><![CDATA[[1000,500]Word(1000,500)]]></LyricContent>").size)
    }
}
