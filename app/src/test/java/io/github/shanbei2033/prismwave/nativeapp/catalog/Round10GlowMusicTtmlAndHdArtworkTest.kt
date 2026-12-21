package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.File
import java.net.SocketTimeoutException
import java.nio.file.Files
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class Round10GlowMusicTtmlAndHdArtworkTest {
    private val sampleTtml = """<tt xmlns="http://www.w3.org/ns/ttml"><body dur="3:00.000"><div>
        <p begin="1.000"><span begin="1.000" end="1.800">Hello </span><span begin="1.800" end="2.600">world</span></p>
    </div></body></tt>"""

    @Test fun zennmnLiveEntriesSchemaAlternateIdsDisabledAndPluralTitlesWork() = runBlocking {
        val rawIndex = """{
            "version": 1,
            "entries": [
              {
                "enabled": false,
                "appleMusicId": 111111,
                "titles": ["Disabled Song"],
                "artists": ["Someone"],
                "path": "am-lyrics/111111.ttml"
              },
              {
                "enabled": true,
                "appleMusicId": 1461280616,
                "alternateIds": [1446021775, "99887766"],
                "titles": ["愛在西元前", "Love Before BC"],
                "artists": ["周杰倫", "Jay Chou"],
                "album": "范特西",
                "path": "am-lyrics/1461280616.ttml"
              }
            ]
        }"""
        val parsed = parseTtmlHubIndex(rawIndex)
        assertEquals(1, parsed.entries.size)
        // O(1) match via alternateId
        val byAlt = parsed.findMatch(OnlineLyricKey("Unrelated", "Other", null, 200.0), appleMusicIds = listOf("1446021775"))
        assertEquals("am-lyrics/1461280616.ttml", byAlt?.path)
        // Traditional -> Simplified Chinese title + artist folding match
        val bySimp = parsed.findMatch(OnlineLyricKey("爱在西元前", "周杰伦", "范特西", 200.0))
        assertEquals("am-lyrics/1461280616.ttml", bySimp?.path)
        // Disabled entry ignored
        assertNull(parsed.findMatch(OnlineLyricKey("Disabled Song", "Someone", null, 180.0), appleMusicIds = listOf("111111")))
    }

    @Test fun lunaBeatLiveManifestRelativeToApiV1NestedSourceIdsAndStaleDiskFallbackWork() = runBlocking {
        val tempDir = Files.createTempDirectory("lunabeat-r10-test").toFile()
        try {
            val urlsSeen = mutableListOf<String>()
            val appleLookup = ItunesAppleMusicIdLookup(transport = {
                TtmlHttpReply(200, """{"results":[{"kind":"song","trackId":1443431915,"trackName":"晴天","artistName":"周杰伦","trackTimeMillis":269000}]}""")
            })
            val songsJson = """{"songs":[{
                "title":"晴天",
                "artists":["周杰伦"],
                "album":"叶惠美",
                "path":"lyrics/e5/e57f168dfe4491bc.ttml",
                "sourceIds":{"appleMusicId":["1443431915","1443431999"]}
            }]}"""
            val key = OnlineLyricKey("晴天", "周杰伦", "叶惠美", 269.0)
            val lunaBeat = LunaBeatTtmlLyrics(
                cacheDirProvider = { tempDir },
                transport = { url, _ ->
                    urlsSeen += url
                    when {
                        url == "https://2755337087.github.io/ttml-hub/api/v1/manifest.json" ->
                            TtmlHttpReply(200, """{"schemaVersion":2,"songCount":2829,"index":"songs.json"}""")
                        url == "https://2755337087.github.io/ttml-hub/api/v1/songs.json" ->
                            TtmlHttpReply(200, songsJson)
                        url == "https://2755337087.github.io/ttml-hub/lyrics/e5/e57f168dfe4491bc.ttml" ->
                            TtmlHttpReply(200, sampleTtml)
                        else -> TtmlHttpReply(404)
                    }
                },
                appleIdLookup = appleLookup,
            )
            val hit = lunaBeat.get(key) as OnlineLyricResult.Found
            assertTrue(hit.lines.hasWordTiming)
            assertTrue(urlsSeen.contains("https://2755337087.github.io/ttml-hub/api/v1/songs.json"))
            assertTrue(urlsSeen.contains("https://2755337087.github.io/ttml-hub/lyrics/e5/e57f168dfe4491bc.ttml"))

            // Expire disk cache (> 7 days old) and fail manifest fetch -> falls back to stale disk index cleanly!
            val diskFile = File(tempDir, "lunabeat-songs.json")
            assertTrue(diskFile.isFile)
            diskFile.setLastModified(System.currentTimeMillis() - 10L * 24 * 60 * 60 * 1000)
            val staleGuard = HostCooldownGuard()
            val staleLuna = LunaBeatTtmlLyrics(
                cacheDirProvider = { tempDir },
                transport = { url, _ ->
                    if (url.endsWith(".ttml")) TtmlHttpReply(200, sampleTtml)
                    else TtmlHttpReply(503)
                },
                appleIdLookup = appleLookup,
                cooldown = staleGuard,
            )
            val staleHit = staleLuna.get(key) as OnlineLyricResult.Found
            assertTrue(staleHit.lines.hasWordTiming)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test fun amllStaticUses0msChinaNcmAndQqFastPathsAndMultiAppleIdRetry() = runBlocking {
        var itunesCalls = 0
        val countingItunes = ItunesAppleMusicIdLookup(transport = {
            itunesCalls++
            TtmlHttpReply(200, """{"results":[
                {"kind":"song","trackId":100001,"trackName":"Song X","artistName":"Artist X","trackTimeMillis":180000},
                {"kind":"song","trackId":100002,"trackName":"Song X","artistName":"Artist X","trackTimeMillis":180000}
            ]}""")
        })
        val seenUrls = mutableListOf<String>()
        val amllStatic = AmllStaticTtmlLyrics(
            transport = { url, _ ->
                seenUrls += url
                when {
                    url.endsWith("ncm-lyrics/186016.ttml") -> TtmlHttpReply(200, sampleTtml)
                    url.endsWith("qq-lyrics/0032UZe62rZk9K.ttml") -> TtmlHttpReply(200, sampleTtml)
                    url.endsWith("am-lyrics/100002.ttml") -> TtmlHttpReply(200, sampleTtml)
                    else -> TtmlHttpReply(404)
                }
            },
            appleIdLookup = countingItunes,
        )
        val ncmKey = OnlineLyricKey("晴天", "周杰伦", null, 180.0)
        assertTrue(amllStatic.get(ncmKey, AmllIds(ncm = "186016")) is OnlineLyricResult.Found)
        assertEquals(0, itunesCalls)

        assertTrue(amllStatic.get(ncmKey, AmllIds(qqMid = "0032UZe62rZk9K")) is OnlineLyricResult.Found)
        assertEquals(0, itunesCalls)

        // Falls through 100001 (404) to 100002 (200) cleanly
        val foreignKey = OnlineLyricKey("Song X", "Artist X", null, 180.0)
        assertTrue(amllStatic.get(foreignKey) is OnlineLyricResult.Found)
        assertTrue(seenUrls.any { it.endsWith("am-lyrics/100001.ttml") })
        assertTrue(seenUrls.any { it.endsWith("am-lyrics/100002.ttml") })
    }

    @Test fun amllOnlineLyricsResolvesAppleMusicIdAsynchronouslyAndFoldsTraditionalChinese() = runBlocking {
        val seenPaths = mutableListOf<String>()
        val itunes = ItunesAppleMusicIdLookup(transport = {
            TtmlHttpReply(200, """{"results":[{"kind":"song","trackId":1443431915,"trackName":"愛在西元前","artistName":"周杰倫","trackTimeMillis":234000}]}""")
        })
        val amll = AmllOnlineLyrics(transport = { url ->
            seenPaths += "${url.path}?${url.query}"
            val data = JSONObject()
                .put("id", 777L)
                .put("musicNames", JSONArray().put("愛在西元前"))
                .put("artistNames", JSONArray().put("周杰倫"))
                .put("appleMusicIds", JSONArray().put("1443431915"))
                .put("format", "ttml")
                .put("lyrics", sampleTtml)
            LyricHttpResult(200, "application/json", JSONObject().put("status", 200).put("data", data).toString().encodeToByteArray())
        })
        val key = OnlineLyricKey("爱在西元前", "周杰伦", null, 234.0)
        val res = amll.get(key, AmllIds(), appleIdLookup = itunes) as OnlineLyricResult.Found
        assertTrue(res.lines.hasWordTiming)
        assertTrue(seenPaths.any { it.contains("appleMusicId=1443431915") })
    }

    @Test fun itunesParallelStorefrontPartialFailureDoesNotTripCooldownAndLocalizesToChinese() = runBlocking {
        val guard = HostCooldownGuard()
        val lookup = ItunesAppleMusicIdLookup(
            transport = { url ->
                when {
                    url.contains("country=us") && url.contains("/search") ->
                        TtmlHttpReply(200, """{"results":[{"kind":"song","trackId":1443431915,"trackName":"Sunny Day","artistName":"Jay Chou","trackTimeMillis":269000,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/v4/a/b/c/100x100bb.jpg"}]}""")
                    url.contains("country=hk") && url.contains("/search") ->
                        throw SocketTimeoutException("hk slow")
                    url.contains("/lookup") && url.contains("country=cn") ->
                        TtmlHttpReply(200, """{"results":[{"kind":"song","trackId":1443431915,"trackName":"晴天","artistName":"周杰伦","collectionName":"叶惠美","trackTimeMillis":269000}]}""")
                    else -> TtmlHttpReply(404)
                }
            },
            cooldown = guard,
        )
        val key = OnlineLyricKey("Sunny Day", "Jay Chou", null, 269.0)
        val identity = requireNotNull(lookup.lookupIdentity(key))
        assertFalse(guard.isDegraded("itunes.apple.com"))
        assertEquals(listOf("1443431915"), identity.appleMusicIds)
        assertEquals("晴天", identity.localizedTitle)
        assertEquals("周杰伦", identity.localizedArtist)
        assertEquals("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/a/b/c/1200x1200bb.jpg", identity.artworkUrl1200)
        assertEquals("晴天", identity.localizedAltKey(key)?.title)
    }

    @Test fun upgradeHdArtworkUrlUpgradesAllCdnsNeverDowngradesAndPreservesSignedQueries() {
        // Apple mzstatic: upgrade < 1200, never downgrade >= 1200
        assertEquals(
            "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/ab/cd/1200x1200bb.jpg",
            upgradeHdArtworkUrl("http://is1-ssl.mzstatic.com/image/thumb/Music124/v4/ab/cd/100x100bb-60.webp"),
        )
        assertEquals(
            "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/ab/cd/3000x3000bb.jpg",
            upgradeHdArtworkUrl("https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/ab/cd/3000x3000bb.jpg"),
        )
        // NetEase: strip bare resize param (passes publicImageUrl), preserve signed query verbatim
        val upgradedNetEase = upgradeHdArtworkUrl("http://p1.music.126.net/abc123/456.jpg?param=130y130")
        assertEquals("https://p1.music.126.net/abc123/456.jpg", upgradedNetEase)
        assertNotNull(publicImageUrl(upgradedNetEase))
        val signedNetEase = "https://p1.music.126.net/abc123/456.jpg?auth_key=secret&param=130y130"
        assertEquals(signedNetEase, upgradeHdArtworkUrl(signedNetEase))

        // QQ Music
        assertEquals(
            "https://y.gtimg.cn/music/photo_new/T002R800x800M000001Abc.jpg",
            upgradeHdArtworkUrl("https://y.gtimg.cn/music/photo_new/T002R150x150M000001Abc.jpg"),
        )
        // Deezer & dzcdn
        assertEquals(
            "https://api.deezer.com/album/98765/image?size=xl",
            upgradeHdArtworkUrl("https://api.deezer.com/album/98765/image"),
        )
        assertEquals(
            "https://e-cdns-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg",
            upgradeHdArtworkUrl("https://e-cdns-images.dzcdn.net/images/cover/abc/250x250-000000-80-0-0.jpg"),
        )
        // Kugou & Kuwo
        assertEquals(
            "https://imge.kugou.com/stdmusic/480/20240101/cover.jpg",
            upgradeHdArtworkUrl("https://imge.kugou.com/stdmusic/{size}/20240101/cover.jpg"),
        )
        assertEquals(
            "https://img1.kuwo.cn/star/albumcover/500/12/34/56.jpg",
            upgradeHdArtworkUrl("https://img1.kuwo.cn/star/albumcover/120/12/34/56.jpg"),
        )
    }

    @Test fun coalescedNullMissFiresSingleItunesLookupAndResetCooldownPreservesWarmCache() = runBlocking {
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val calls = java.util.concurrent.atomic.AtomicInteger(0)
        val guard = HostCooldownGuard()
        val lookup = ItunesAppleMusicIdLookup(
            transport = { _ ->
                calls.incrementAndGet()
                gate.await()
                TtmlHttpReply(200, """{"results":[]}""")
            },
            cooldown = guard,
        )
        val missKey = OnlineLyricKey("Nonexistent Song XYZ", "Unknown Artist", null, 180.0)
        val results = coroutineScope {
            val jobs = List(4) { async(Dispatchers.Default) { lookup.lookupIdentity(missKey) } }
            delay(40)
            gate.complete(Unit)
            jobs.map { it.await() }
        }
        assertTrue(results.all { it == null })
        // Exactly 1 coalesced search run (us+hk+cn = 3 storefronts max, NOT 4x = 12!)
        assertTrue("Expected coalesced single lookup (<=3 calls), got ${calls.get()}", calls.get() <= 3)

        // resetCooldown clears host degradation without wiping warm LRU cache
        val warmCalls = java.util.concurrent.atomic.AtomicInteger(0)
        val warmGuard = HostCooldownGuard()
        val warmLookup = ItunesAppleMusicIdLookup(
            transport = {
                warmCalls.incrementAndGet()
                TtmlHttpReply(200, """{"results":[{"kind":"song","trackId":1443431915,"trackName":"晴天","artistName":"周杰伦","trackTimeMillis":269000}]}""")
            },
            cooldown = warmGuard,
        )
        val hitKey = OnlineLyricKey("晴天", "周杰伦", null, 269.0)
        assertNotNull(warmLookup.lookupIdentity(hitKey))
        val callsAfterWarm = warmCalls.get()
        warmGuard.recordTransportFailure("itunes.apple.com")
        assertTrue(warmGuard.isDegraded("itunes.apple.com"))
        warmLookup.resetCooldown()
        assertFalse(warmGuard.isDegraded("itunes.apple.com"))
        assertNotNull(warmLookup.lookupIdentity(hitKey))
        assertEquals(callsAfterWarm, warmCalls.get())
    }

    @Test fun concurrentLunaBeatLoadIndexNeverReturnsNullAndRejectsEvilBaseOverride() = runBlocking {
        val indexGate = kotlinx.coroutines.CompletableDeferred<Unit>()
        val manifestCalls = java.util.concurrent.atomic.AtomicInteger(0)
        val seenTtmlUrls = java.util.Collections.synchronizedList(mutableListOf<String>())
        val appleLookup = ItunesAppleMusicIdLookup(transport = {
            TtmlHttpReply(200, """{"results":[{"kind":"song","trackId":1443431915,"trackName":"晴天","artistName":"周杰伦","trackTimeMillis":269000}]}""")
        })
        val lunaBeat = LunaBeatTtmlLyrics(
            transport = { url, _ ->
                when {
                    url.endsWith("manifest.json") -> {
                        manifestCalls.incrementAndGet()
                        indexGate.await()
                        // Attempt host-prefix spoofing in baseUrl -> MUST be rejected!
                        TtmlHttpReply(200, """{"baseUrl":"https://2755337087.github.io.evil.com/ttml-hub","index":"songs.json"}""")
                    }
                    url.endsWith("api/v1/songs.json") -> TtmlHttpReply(200, """{"songs":[{"title":"晴天","artists":["周杰伦"],"path":"lyrics/a.ttml","sourceIds":{"appleMusicId":["1443431915"]}}]}""")
                    url.endsWith("lyrics/a.ttml") -> {
                        seenTtmlUrls += url
                        TtmlHttpReply(200, sampleTtml)
                    }
                    else -> TtmlHttpReply(404)
                }
            },
            appleIdLookup = appleLookup,
        )
        val key = OnlineLyricKey("晴天", "周杰伦", null, 269.0)
        val hits = coroutineScope {
            val jobs = List(4) { async(Dispatchers.Default) { lunaBeat.get(key) } }
            delay(40)
            indexGate.complete(Unit)
            jobs.map { it.await() }
        }
        assertEquals(1, manifestCalls.get())
        assertTrue(hits.all { it is OnlineLyricResult.Found })
        assertTrue(seenTtmlUrls.all { it == "https://2755337087.github.io/ttml-hub/lyrics/a.ttml" })
    }
}
