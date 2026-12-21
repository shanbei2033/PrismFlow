package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.net.SocketTimeoutException
import java.util.Base64
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class Round9GlowMusicAndChinaLyricsTest {
    private val foreignKey = OnlineLyricKey("Midnight Rain", "Taylor Swift", "Midnights", 174.0)

    @Test fun amllTtmlCapturesInlineAndItunesHeadTranslationsWithoutPollutingMainVocal() {
        val inlineXml = """<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
            <body dur="2:00.000"><div>
              <p begin="1.000" end="3.000">
                <span begin="1.000" end="1.500">Hello </span><span begin="1.500" end="2.500">world</span>
                <span ttm:role="x-translation" xml:lang="ja">こんにちは世界</span>
                <span ttm:role="x-translation" xml:lang="zh-Hans">你好世界</span>
              </p>
            </div></body></tt>"""
        val inlineLine = parseAmllTtml(inlineXml)!!.lines.single()
        assertEquals("Hello world", inlineLine.text)
        assertEquals("你好世界", inlineLine.translation)
        assertTrue(inlineLine.hasWordTiming)

        val itunesXml = """<tt xmlns="http://www.w3.org/ns/ttml"
            xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
            xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
            <head><metadata>
              <itunes:iTunesMetadata>
                <itunes:translations>
                  <itunes:translation type="subtitle" xml:lang="zh-Hans">
                    <itunes:text for="L1">午夜的雨</itunes:text>
                  </itunes:translation>
                </itunes:translations>
              </itunes:iTunesMetadata>
            </metadata></head>
            <body dur="2:54.000"><div>
              <p begin="0:02.000" end="0:05.000" itunes:key="L1">
                <span begin="0:02.000" end="0:03.000">Midnight </span><span begin="0:03.000" end="0:04.500">rain</span>
              </p>
            </div></body></tt>"""
        val headLine = parseAmllTtml(itunesXml)!!.lines.single()
        assertEquals("Midnight rain", headLine.text)
        assertEquals("午夜的雨", headLine.translation)
        assertTrue(headLine.hasWordTiming)
        assertNull(parseAmllTtml("<!DOCTYPE tt>$itunesXml"))
    }

    @Test fun hostCooldownTripsOnTransportErrorNeverOn404AndExpiresAfter180s() = runBlocking {
        var now = 1_000L
        val guard = HostCooldownGuard(cooldownMs = 180_000L, clockMs = { now })
        val appleLookup = ItunesAppleMusicIdLookup(transport = {
            TtmlHttpReply(200, """{"results":[{"trackId":1649434004,"trackName":"Midnight Rain","artistName":"Taylor Swift","trackTimeMillis":174000}]}""")
        })
        var calls = 0
        val amllStatic = AmllStaticTtmlLyrics(
            transport = { _, _ -> calls++; TtmlHttpReply(404) },
            appleIdLookup = appleLookup,
            cooldown = guard,
        )
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND), amllStatic.get(foreignKey))
        assertFalse(guard.isDegraded("fastly.jsdelivr.net"))
        // 1 call to amll-dev fastly (skips redundant sibling cdn mirror on 404; Steve-xmh redirects to same repo)
        assertEquals(1, calls)

        // Transport timeout trips 180s cooldown
        val failing = AmllStaticTtmlLyrics(
            transport = { _, _ -> throw SocketTimeoutException("timeout") },
            appleIdLookup = appleLookup,
            cooldown = guard,
        )
        failing.get(foreignKey)
        assertTrue(guard.isDegraded("fastly.jsdelivr.net"))
        now += 180_001L
        assertFalse(guard.isDegraded("fastly.jsdelivr.net"))
    }

    @Test fun lunaBeatAndZennmnIndexesMatchByAppleIdAndTitleAcrossMirrors() = runBlocking {
        val sampleTtml = """<tt xmlns="http://www.w3.org/ns/ttml"><body dur="2:54.000"><div>
            <p begin="1.000"><span begin="1.000" end="1.800">Rain </span><span begin="1.800" end="2.600">falls</span></p>
        </div></body></tt>"""
        val appleLookup = ItunesAppleMusicIdLookup(transport = {
            TtmlHttpReply(200, """{"results":[{"trackId":1649434004,"trackName":"Midnight Rain","artistName":"Taylor Swift","trackTimeMillis":174000}]}""")
        })

        val lunaBeat = LunaBeatTtmlLyrics(
            transport = { url, _ ->
                when {
                    url.endsWith("manifest.json") -> TtmlHttpReply(200, """{"songsUrl":"api/v1/lunabeat-songs.json"}""")
                    url.endsWith("lunabeat-songs.json") -> TtmlHttpReply(200, """[{"appleMusicId":"1649434004","title":"Midnight Rain","artist":"Taylor Swift","path":"lyrics/1649434004.ttml"}]""")
                    url.endsWith("1649434004.ttml") -> TtmlHttpReply(200, sampleTtml)
                    else -> TtmlHttpReply(404)
                }
            },
            appleIdLookup = appleLookup,
        )
        val lunaHit = lunaBeat.get(foreignKey) as OnlineLyricResult.Found
        assertTrue(lunaHit.lines.hasWordTiming)
        assertEquals("LunaBeat", lunaHit.credit?.sourceName)

        val zennmnAttempts = java.util.concurrent.atomic.AtomicInteger(0)
        val zennmnSuccessUrls = java.util.Collections.synchronizedList(mutableListOf<String>())
        val zennmn = ZennmnTtmlLyrics(
            transport = { url, _ ->
                zennmnAttempts.incrementAndGet()
                if (url.contains("fastly.jsdelivr.net")) throw IOException("fastly blocked")
                when {
                    url.endsWith("index.json") -> {
                        zennmnSuccessUrls += url
                        TtmlHttpReply(200, """{"songs":[{"title":"Midnight Rain","artist":"Taylor Swift","path":"Taylor Swift - Midnight Rain.ttml"}]}""")
                    }
                    url.endsWith(".ttml") -> {
                        zennmnSuccessUrls += url
                        TtmlHttpReply(200, sampleTtml)
                    }
                    else -> TtmlHttpReply(404)
                }
            },
            appleIdLookup = appleLookup,
        )
        val zennmnHit = zennmn.get(foreignKey) as OnlineLyricResult.Found
        assertTrue(zennmnHit.lines.hasWordTiming)
        assertEquals("Zennmn", zennmnHit.credit?.sourceName)
        assertTrue(zennmnAttempts.get() >= 2)
        assertTrue(zennmnSuccessUrls.isNotEmpty() && zennmnSuccessUrls.none { it.contains("fastly.jsdelivr.net") })
        // Path traversal & untrusted URLs rejected at index parse time
        val unsafeIdx = parseTtmlHubIndex("""[
            {"title":"Midnight Rain","artist":"Taylor Swift","path":"../secret.ttml"},
            {"title":"Midnight Rain","artist":"Taylor Swift","path":"a\\b.ttml"},
            {"title":"Midnight Rain","artist":"Taylor Swift","path":"https://evil.example/a.ttml"}
        ]""")
        assertTrue(unsafeIdx.entries.isEmpty())
    }

    @Test fun netEaseHandlesTextPlainEmptyResultJsonCreditsInstrumentalFallbackAndTlyric() = runBlocking {
        // 1. Empty result: {} returns NOT_FOUND (never INVALID_RESPONSE), text/plain accepted
        val emptySearch = DesktopNetEaseLyrics(
            request = { LyricHttpResult(200, "text/plain; charset=utf-8", """{"code":200,"result":{}}""".encodeToByteArray()) },
            spacingMs = 0,
        )
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND), emptySearch.get(foreignKey))

        // 2. JSON-credit-only lrc returns NOT_FOUND, falls back to /api/song/lyric?os=pc and attaches tlyric
        val paths = mutableListOf<String>()
        val fallbackClient = DesktopNetEaseLyrics(
            request = { url ->
                paths += url.path
                if (url.path == "/api/song/lyric/v1") {
                    LyricHttpResult(200, "text/plain", JSONObject()
                        .put("code", 200)
                        .put("lrc", JSONObject().put("lyric", "{\"t\":0,\"c\":[{\"tx\":\"作词 : Test\"}]}"))
                        .toString().encodeToByteArray())
                } else {
                    LyricHttpResult(200, "application/json", JSONObject()
                        .put("code", 200)
                        .put("yrc", JSONObject().put("lyric", "[1000,1500](1000,700,0)Rain (1700,800,0)falls"))
                        .put("tlyric", JSONObject().put("lyric", "[00:01.10]雨落下"))
                        .toString().encodeToByteArray())
                }
            },
            spacingMs = 0,
        )
        val hit = fallbackClient.lookup(foreignKey, "123456")
        assertTrue(hit.wordSynced)
        val line = (hit.result as OnlineLyricResult.Found).lines.single()
        assertEquals("Rain falls", line.text)
        assertEquals("雨落下", line.translation)
        assertEquals(listOf("/api/song/lyric/v1", "/api/song/lyric"), paths)

        // 3. Instrumental notice inside timestamped LRC -> INSTRUMENTAL
        val inst = DesktopNetEaseLyrics(
            request = {
                LyricHttpResult(200, "application/json", JSONObject()
                    .put("code", 200)
                    .put("lrc", JSONObject().put("lyric", "[00:00.00]纯音乐，请欣赏"))
                    .toString().encodeToByteArray())
            },
            spacingMs = 0,
        )
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.INSTRUMENTAL), inst.byId(foreignKey, "999"))
    }

    @Test fun gdStudio429TriggersDedicatedLyricsCooldownWithoutBlockingResolveUrl() = runBlocking {
        var now = 10_000L
        var lyricCalls = 0
        var urlCalls = 0
        val api = GdStudioApi(
            transport = { url ->
                if (url.contains("types=url")) {
                    urlCalls++
                    PublicSearchResponse(200, """{"url":"https://cdn.example/song.mp3","br":320,"size":9000}""")
                } else {
                    lyricCalls++
                    PublicSearchResponse(429, "", retryAfter = "90")
                }
            },
            nowMs = { now },
        )
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED), api.lookupLyrics(foreignKey))
        // Immediately short-circuits second lookup without hitting network or kuwo
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED), api.lookupLyrics(foreignKey))
        assertEquals(1, lyricCalls)
        // Playback resolveUrl remains completely unblocked!
        assertEquals("https://cdn.example/song.mp3", api.resolveUrl("netease", "186016"))
        assertEquals(1, urlCalls)
        // After 90s cooldown expires, lyrics lookup can retry
        now += 90_001L
        api.lookupLyrics(foreignKey)
        assertEquals(2, lyricCalls)
    }

    @Test fun qqAndKugouPublicLrcParseTranslationsJsonpAndNonZeroRetcode() = runBlocking {
        // Non-zero retcode (-1310) -> PROVIDER (never NOT_FOUND)
        assertEquals(
            OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER),
            parseQqPublicLrcResponse("""MusicJsonCallback({"retcode":-1310,"code":-1310,"lyric":""})"""),
        )
        // Valid QQ LRC + trans with HTML entities & copyright strip
        val seenHeaders = mutableListOf<Map<String, String>>()
        val qq = PublicQqLrcLyrics(transport = { url, headers ->
            seenHeaders += headers
            if (url.contains("client_search_cp")) {
                PublicSearchResponse(200, """callback({"code":0,"data":{"song":{"list":[{"mid":"001Abc","name":"Midnight Rain","singer":[{"name":"Taylor Swift"}],"album":{"name":"Midnights","mid":"00Alb"},"interval":174}]}}})""")
            } else {
                PublicSearchResponse(200, """MusicJsonCallback({"retcode":0,"code":0,"lyric":"[00:01.00]It&apos;s midnight rain&#10;[00:04.00]Falling down","trans":"[00:01.00]这是午夜的雨&#10;[00:04.00]//&#10;[00:05.00]QQ音乐享有本翻译作品的著作权"})""")
            }
        })
        val qqFound = qq.get(foreignKey) as OnlineLyricResult.Found
        assertEquals("It's midnight rain", qqFound.lines[0].text)
        assertEquals("这是午夜的雨", qqFound.lines[0].translation)
        assertNull(qqFound.lines[1].translation)
        assertTrue(seenHeaders.all { it["Referer"] == "https://y.qq.com/" && it["Origin"] == "https://y.qq.com" })

        // PublicSearchRepository parses shc6 client_search_cp with full album/duration/cover
        val searchParsed = parsePublicSearch(
            PublicSource.QQ,
            PublicSearchResponse(200, """{"code":0,"data":{"song":{"list":[{"mid":"001Abc","name":"Midnight Rain","singer":[{"name":"Taylor Swift"}],"album":{"name":"Midnights","mid":"00Alb123"},"interval":174}]}}}"""),
        )
        val qqTrack = searchParsed.items.single().track
        assertEquals("Midnights", qqTrack.album)
        assertEquals(174_000L, qqTrack.durationMs)
        assertEquals("https://y.gtimg.cn/music/photo_new/T002R800x800M00000Alb123.jpg", qqTrack.artworkUri)

        // Kugou Public LRC Base64 decoding
        val lrcBase64 = Base64.getEncoder().encodeToString("[00:02.50]Midnight rain falls".toByteArray(Charsets.UTF_8))
        val kugou = PublicKugouLrcLyrics(transport = { url, _ ->
            when {
                url.contains("song_search_v2") -> PublicSearchResponse(200, """{"data":{"lists":[{"FileHash":"AABBCCDDEEFF00112233","SongName":"Midnight Rain","SingerName":"Taylor Swift","Duration":174}]}}""")
                url.contains("krcs.kugou.com") -> PublicSearchResponse(200, """{"candidates":[{"id":"98765","accesskey":"ABCDEFGH12345678"}]}""")
                else -> PublicSearchResponse(200, """{"content":"$lrcBase64"}""")
            }
        })
        val kugouFound = kugou.get(foreignKey) as OnlineLyricResult.Found
        assertEquals("Midnight rain falls", kugouFound.lines.single().text)

        // QQ & Kugou artist==null ambiguity guard + HTTP 429/403 propagation
        val ambiguousQq = PublicQqLrcLyrics(transport = { _, _ ->
            PublicSearchResponse(200, """{"code":0,"data":{"song":{"list":[
                {"mid":"001A","name":"Midnight Rain","singer":[{"name":"Artist One"}],"interval":174},
                {"mid":"002B","name":"Midnight Rain","singer":[{"name":"Artist Two"}],"interval":174}
            ]}}}""")
        })
        assertEquals(
            OnlineLyricResult.Unavailable(OnlineLyricIssue.AMBIGUOUS),
            ambiguousQq.get(foreignKey.copy(artist = null)),
        )
        val throttledQq = PublicQqLrcLyrics(transport = { _, _ -> PublicSearchResponse(429, "") })
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED), throttledQq.get(foreignKey))
        val throttledKugou = PublicKugouLrcLyrics(transport = { _, _ -> PublicSearchResponse(429, "") })
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED), throttledKugou.get(foreignKey))
        val deniedKugou = PublicKugouLrcLyrics(transport = { _, _ -> PublicSearchResponse(403, "") })
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.ACCESS_DENIED), deniedKugou.get(foreignKey))

        // PublicSearchRepository QQ search fallback chain: shc6 -> shc -> smartbox_new.fcg
        val qqUrls = mutableListOf<String>()
        val repo = PublicSearchRepository { url ->
            if (url.contains("y.qq.com")) qqUrls += url
            when {
                url.contains("smartbox_new.fcg") -> PublicSearchResponse(200, """{"code":0,"data":{"song":{"itemlist":[{"mid":"009Fallback","name":"Midnight Rain","singer":"Taylor Swift"}]}}}""")
                url.contains("y.qq.com") -> PublicSearchResponse(500, "")
                else -> PublicSearchResponse(404, "")
            }
        }
        val searchRes = repo.search("Midnight Rain", debounceMs = 0)
        assertEquals(3, qqUrls.size)
        assertTrue(qqUrls[0].contains("shc6.y.qq.com"))
        assertTrue(qqUrls[1].contains("shc.y.qq.com"))
        assertTrue(qqUrls[2].contains("smartbox_new.fcg"))
        assertEquals("qq:009Fallback", searchRes.items.single().track.id)
    }

    @Test fun onlineLyricSourcesBackfillsChineseTranslationsOntoForeignWordSyncedWinner() = runBlocking {
        val foreignWords = OnlineLyricResult.Found(listOf(
            TimedLyric(1_000L, "Rain he wanted it comfortable", listOf(
                TimedLyricWord(1_000L, 1_500L, "Rain "),
                TimedLyricWord(1_500L, 2_500L, "he wanted it comfortable"),
            )),
            TimedLyric(4_000L, "I wanted that pain he wanted a bride", listOf(
                TimedLyricWord(4_000L, 5_000L, "I wanted that pain "),
                TimedLyricWord(5_000L, 6_000L, "he wanted a bride"),
            )),
        ))
        val netEaseTrans = OnlineLyricResult.Found(listOf(
            TimedLyric(1_200L, "Rain he wanted it comfortable", translation = "他想要安稳舒适"),
            TimedLyric(4_100L, "I wanted that pain he wanted a bride", translation = "而我渴望痛彻心扉"),
        ))
        var previewCount = 0
        val router = OnlineLyricSources(
            sources = listOf(
                { foreignWords },
                { delay(40L); netEaseTrans },
            ),
            translationGraceMs = 800L,
        )
        val merged = router.get(foreignKey, preview = { previewCount++ }) as OnlineLyricResult.Found
        assertEquals(1, previewCount)
        assertTrue(merged.lines.hasWordTiming)
        assertEquals("他想要安稳舒适", merged.lines[0].translation)
        assertEquals("而我渴望痛彻心扉", merged.lines[1].translation)

        // Does NOT stall 1.2s waiting on lrclib when no translator-capable source remains
        val started = System.nanoTime()
        val fastRouter = OnlineLyricSources(
            sources = listOf(
                { foreignWords },
                { delay(1_500L); OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND) },
            ),
            providerNames = listOf("amll", "lrclib"),
            translationGraceMs = 1_200L,
        )
        val fastResult = fastRouter.get(foreignKey) as OnlineLyricResult.Found
        val elapsedMs = (System.nanoTime() - started) / 1_000_000L
        assertTrue(fastResult.lines.hasWordTiming)
        assertTrue("Expected immediate return without waiting for lrclib, took ${elapsedMs}ms", elapsedMs < 400L)
    }
}
