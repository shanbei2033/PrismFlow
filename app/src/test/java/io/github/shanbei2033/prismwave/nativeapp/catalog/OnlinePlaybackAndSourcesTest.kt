package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class OnlinePlaybackAndSourcesTest {

    @Test fun gdStudioParsesSearchUrlPicAndLyricWithBitrateFallback() = runBlocking {
        val searchBody = """[
            {"id":27580347,"url_id":27580347,"pic_id":"10995116311111","lyric_id":27580347,
             "name":"Long Road To Hell","artist":["Avicii","Audra Mae"],"album":"True"}
        ]"""
        val tracks = parseGdStudioSearch(searchBody, "netease")
        assertEquals(1, tracks.size)
        val first = tracks.single()
        assertEquals("27580347", first.urlId)
        assertEquals("Avicii, Audra Mae", first.artist)
        assertEquals("True", first.album)

        assertEquals(
            "https://m7.music.126.net/stream.mp3?a=1&b=2",
            parseGdStudioUrl("""{"url":"http:\/\/m7.music.126.net\/stream.mp3?a=1&amp;b=2"}"""),
        )
        assertEquals(
            "https://p1.music.126.net/cover.jpg",
            parseGdStudioPic("""{"url":"http://p1.music.126.net/cover.jpg"}"""),
        )
        val lyricResult = parseGdStudioLyric("""{"lyric":"[00:01.20]First line\n[00:05.00]Second line"}""")
        assertTrue(lyricResult is OnlineLyricResult.Found)
        assertEquals(2, (lyricResult as OnlineLyricResult.Found).lines.size)

        val calledBitrates = mutableListOf<String>()
        val api = GdStudioApi { url ->
            val br = Regex("""br=(\d+)""").find(url)?.groupValues?.get(1).orEmpty()
            calledBitrates += br
            if (br == "320") PublicSearchResponse(200, """{"url":""}""")
            else PublicSearchResponse(200, """{"url":"https://m8.music.126.net/ok_192.mp3"}""")
        }
        val resolved = api.resolveUrl("netease", "27580347", OnlineQualityPreference.HIGH_320)
        assertEquals("https://m8.music.126.net/ok_192.mp3", resolved)
        assertEquals(listOf("320", "192"), calledBitrates)
    }

    @Test fun sourcePriorityRanksLatencyAndBacksOffRepeatedFailures() {
        var now = 10_000L
        val priority = SourcePriority { now }
        assertEquals(1500.0, priority.rank("netease:A"), 0.01)
        priority.ready("netease:A", 200.0)
        assertEquals(200.0, priority.rank("netease:A"), 0.01)
        priority.ready("netease:A", 400.0)
        assertEquals(270.0, priority.rank("netease:A"), 0.01)

        priority.failed("netease:B")
        assertEquals(15_000.0, priority.rank("netease:B"), 0.01)
        priority.failed("netease:B")
        assertTrue(priority.rank("netease:B").isInfinite())

        now += 6_000L
        assertEquals(2_500.0, priority.rank("netease:B"), 0.01)
    }

    @Test fun lxSourceEngineInspectsAndResolvesViaQuickJsBridge() = runBlocking {
        val sampleLxScript = """
            /**
             * @name Synthetic LX Source
             * @description Unit test LX source
             * @version 1.0.0
             */
            const { EVENT_NAMES, on, send, request } = globalThis.lx;
            on(EVENT_NAMES.request, ({ source, action, info }) => {
              return new Promise((resolve, reject) => {
                request('https://oiapi.net/api/Music_163?id=' + info.musicInfo.id, {
                  method: 'GET',
                  headers: { Accept: 'application/json' },
                  timeout: 4000,
                }, (err, resp, body) => {
                  if (err || !resp || resp.statusCode !== 200) return reject(new Error('failed'));
                  const parsed = JSON.parse(body);
                  resolve(parsed.data[0].url);
                });
              });
            });
            send(EVENT_NAMES.inited, {
              status: true,
              sources: {
                wy: { name: 'NetEase', type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac'] },
                tx: { name: 'QQ', type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k'] },
              },
            });
        """.trimIndent()

        val group = LxSourceEngine.inspect(sampleLxScript)
        assertEquals("Synthetic LX Source", group.name)
        assertTrue(group.isLxScript)
        assertEquals(listOf("netease", "qq"), group.providers)

        val track = CatalogTrack("netease:186016", "晴天", "周杰伦", "叶惠美", 269_000L, provider = "netease", providerTrackId = "186016")
        val resolvedUrl = LxSourceEngine.resolve(
            script = sampleLxScript,
            sourceKey = "wy",
            track = track,
            trackId = "186016",
            quality = OnlineQualityPreference.HIGH_320,
            http = LxHttpClient { req ->
                assertEquals("https://oiapi.net/api/Music_163?id=186016", req.url)
                // Also verifies OIAPI data.items -> data compatibility shim!
                LxHttpResponse(
                    statusCode = 200,
                    headers = mapOf("content-type" to "application/json"),
                    body = """{"code":1,"data":{"items":[{"id":"186016","name":"晴天","url":"https://m7.music.126.net/qingtian.mp3"}]}}""",
                )
            },
        )
        assertEquals("https://m7.music.126.net/qingtian.mp3", resolvedUrl)
    }

    @Test fun musicSourcesValidatesImportResolvesJsonAndProbesStream() = runBlocking {
        val tempFile = File.createTempFile("music-sources-test", ".json")
        tempFile.delete()
        try {
            val repo = MusicSourcesRepository(
                storageFile = tempFile,
                gdStudio = GdStudioApi { PublicSearchResponse(503, "") },
                jsonFetcher = SourceJsonFetcher { url ->
                    if (url.contains("oiapi.net")) {
                        PublicSearchResponse(
                            200,
                            """{"data":{"items":[{"id":"186016","name":"晴天","url":"https://m7.music.126.net/ok.mp3"}]}}""",
                        )
                    } else PublicSearchResponse(404, "")
                },
                prober = StreamProber { url, _ ->
                    ProbeHttpResult(url, 206, "audio/mpeg", 4_200_000L, 128)
                },
            )
            val track = CatalogTrack("netease:186016", "晴天", "周杰伦", "叶惠美", 269_000L, provider = "netease", providerTrackId = "186016")
            val resolution = repo.resolve(track, "netease", "186016")
            assertNotNull(resolution)
            assertEquals("https://m7.music.126.net/ok.mp3", resolution!!.playbackUrl)
            assertEquals(OIAPI_NETEASE_GROUP_NAME, resolution.backupSourceName)

            val customJson = """{
                "name": "Custom JSON Source",
                "sources": [{"name":"Custom","provider":"netease","url":"https://example.org/music?id={id}","urlPath":"url"}]
            }"""
            val imported = repo.importFromText(customJson)
            assertEquals("Custom JSON Source", imported.name)
            assertTrue(repo.groups.any { it.name == "Custom JSON Source" })

            // Reject non-HTTPS / loopback / raw script in JSON
            assertTrue(runCatching {
                repo.importFromText("""{"name":"Bad","sources":[{"name":"x","provider":"netease","url":"http://127.0.0.1/?id={id}","urlPath":"url"}]}""")
            }.isFailure)
        } finally {
            tempFile.delete()
        }
    }

    @Test fun onlinePlaybackResolverFallsBackFromEditorialSearchAndLocalLibrary() = runBlocking {
        val gdApi = GdStudioApi { url ->
            when {
                url.contains("types=search") -> PublicSearchResponse(
                    200,
                    """[
                        {"id":999,"url_id":999,"name":"Long Road To Hell","artist":["Charlie Wang"],"album":"Avicii cover"},
                        {"id":27580347,"url_id":27580347,"name":"Long Road To Hell","artist":["Avicii","Audra Mae"],"album":"True"}
                    ]""",
                )
                url.contains("types=url") && url.contains("id=27580347") -> PublicSearchResponse(
                    200,
                    """{"url":"https://m7.music.126.net/avicii_lrth.mp3"}""",
                )
                else -> PublicSearchResponse(404, "")
            }
        }
        val repo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { PublicSearchResponse(404, "") },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mpeg", 5_000_000L, 128) },
        )
        val localTrack = CatalogTrack(
            id = "saf:local1",
            title = "Offline Song",
            artist = "Local Artist",
            album = "Local Album",
            durationMs = 200_000L,
            playbackUri = "content://com.android.externalstorage.documents/document/local1",
        )
        val resolver = OnlinePlaybackResolver(
            sources = repo,
            gdStudio = gdApi,
            localTracksProvider = { listOf(localTrack) },
        )

        // Editorial Home track without providerTrackId resolves via GDStudio search (skipping Charlie Wang cover!)
        val editorial = CatalogTrack("editorial:today:0", "Long Road To Hell", "Avicii", "True", 222_000L)
        val resolved = resolver.resolve(editorial)
        assertNotNull(resolved)
        assertEquals("https://m7.music.126.net/avicii_lrth.mp3", resolved!!.playbackUrl)

        // When online sources fail, falls back to exact matching local track
        val offlineOnlineTrack = CatalogTrack("editorial:today:1", "Offline Song", "Local Artist", "Local Album", 200_500L)
        val localFallback = resolver.resolve(offlineOnlineTrack)
        assertNotNull(localFallback)
        assertEquals(localTrack.playbackUri, localFallback!!.playbackUrl)
    }

    @Test fun expandedChinaBuiltInsMigrateLegacyPreferenceAndMultiSongCheckSucceeds() = runBlocking {
        val tempFile = File.createTempFile("music-sources-r2", ".json")
        try {
            // Simulate a saved v1 preference array where legacy GDStudio was disabled
            tempFile.writeText(
                """[{"name":"GDStudio · 在线音源","enabled":false,"builtIn":true,"sources":[{"name":"GD","provider":"netease","url":"builtin://gdstudio","urlPath":"url"}]}]""",
            )
            var storedQuality = OnlineQualityPreference.LOSSLESS_FLAC
            val seenIds = mutableListOf<String>()
            val gdApi = GdStudioApi { url ->
                when {
                    url.contains("types=url") && url.contains("id=65528") -> {
                        seenIds += "65528"
                        // Simulate first probe failing so check() falls through to second well-known song
                        PublicSearchResponse(200, """{"url":""}""")
                    }
                    url.contains("types=url") && url.contains("id=65766") -> {
                        seenIds += "65766"
                        PublicSearchResponse(200, """{"url":"https://m7.music.126.net/fushishanxia.mp3"}""")
                    }
                    url.contains("types=search") -> PublicSearchResponse(
                        200,
                        """[{"id":777,"url_id":777,"name":"十年","artist":["陈奕迅"],"album":"黑白灰"}]""",
                    )
                    url.contains("types=url") && url.contains("id=777") -> PublicSearchResponse(
                        200,
                        """{"url":"https://m7.music.126.net/shinian_search.mp3"}""",
                    )
                    else -> PublicSearchResponse(404, "")
                }
            }
            val repo = MusicSourcesRepository(
                storageFile = tempFile,
                gdStudio = gdApi,
                jsonFetcher = SourceJsonFetcher { url ->
                    when {
                        url.contains("id=65528") -> PublicSearchResponse(200, """{"data":{"items":[{"id":"65528","name":"十年","url":""}]}}""")
                        url.contains("id=65766") -> PublicSearchResponse(
                            200,
                            """{"data":{"items":[{"id":"65766","name":"富士山下","url":"https://m7.music.126.net/oiapi_fushishanxia.mp3"}]}}""",
                        )
                        url.contains("001OyHbk2MSIi4") -> PublicSearchResponse(
                            200,
                            """{"title":"十年","music_url":"https://dl.stream.qqmusic.qq.com/shinian.m4a"}""",
                        )
                        else -> PublicSearchResponse(404, "")
                    }
                },
                prober = StreamProber { url, _ ->
                    ProbeHttpResult(url, 206, "audio/mpeg", 4_500_000L, 64)
                },
                qualityGetter = { storedQuality },
                qualitySetter = { storedQuality = it },
            )
            // Expanded built-ins: 8 China sources with legacy GDStudio toggle migrated
            assertEquals(8, repo.groups.size)
            assertEquals(OnlineQualityPreference.LOSSLESS_FLAC, repo.quality)
            assertFalse(repo.groups.first { it.name == GDSTUDIO_CN_GROUP_NAME }.enabled)
            assertFalse(repo.groups.first { it.name == GDSTUDIO_GLOBAL_GROUP_NAME }.enabled)
            assertFalse(repo.groups.first { it.name == GDSTUDIO_FALLBACK_GROUP_NAME }.enabled)
            assertTrue(repo.groups.first { it.name == OIAPI_NETEASE_GROUP_NAME }.enabled)

            // Multi-song probe skips unavailable first track and succeeds on 65766 (富士山下) — never stuck on VIP 186016
            val gdCheck = repo.check(GDSTUDIO_CN_GROUP_NAME, null)
            assertEquals("ready", gdCheck.outcome)
            assertEquals("富士山下", gdCheck.title)
            assertTrue("65528" in seenIds && "65766" in seenIds)
            assertFalse("186016" in seenIds)

            // Batch checkAll tests every group concurrently and emits callback per source
            val callbackNames = java.util.Collections.synchronizedList(mutableListOf<String>())
            val allResults = repo.checkAll(track = null) { name, _ -> callbackNames += name }
            assertEquals(8, allResults.size)
            assertEquals(8, callbackNames.size)
            assertEquals("ready", allResults[OIAPI_NETEASE_GROUP_NAME]?.outcome)
            assertEquals("ready", allResults[XUNHUISI_QQ_GROUP_NAME]?.outcome)
        } finally {
            tempFile.delete()
        }
    }

    @Test fun onlinePlaybackResolverPrefetchesAndCoalescesConcurrentRequests() = runBlocking {
        val urlCalls = java.util.concurrent.atomic.AtomicInteger(0)
        val gdApi = GdStudioApi { url ->
            if (url.contains("types=url")) {
                urlCalls.incrementAndGet()
                kotlinx.coroutines.delay(40)
                PublicSearchResponse(200, """{"url":"https://m7.music.126.net/prefetched.mp3"}""")
            } else PublicSearchResponse(404, "")
        }
        val repo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { PublicSearchResponse(404, "") },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mpeg", 3_000_000L, 48) },
        )
        val resolver = OnlinePlaybackResolver(sources = repo, gdStudio = gdApi)
        val track = CatalogTrack("netease:65528", "十年", "陈奕迅", "黑白灰", 205_000L, provider = "netease", providerTrackId = "65528")

        assertNull(resolver.cachedResolution(track))
        resolver.prefetch(listOf(track), limit = 3)
        val cached = resolver.cachedResolution(track)
        assertNotNull(cached)
        assertEquals("https://m7.music.126.net/prefetched.mp3", cached!!.playbackUrl)
        val callsAfterPrefetch = urlCalls.get()
        // Subsequent resolve hits cache immediately without extra network calls
        val second = resolver.resolve(track)
        assertEquals(cached.playbackUrl, second!!.playbackUrl)
        assertEquals(callsAfterPrefetch, urlCalls.get())
    }

    @Test fun onlineCoverFallbackSeedsTracksAndResolvesViaGdStudioPic() = runBlocking {
        val track = CatalogTrack(
            id = "editorial:trend:1",
            title = "十年",
            artist = "陈奕迅",
            album = "黑白灰",
            durationMs = 205_000L,
            artworkUri = "https://e-cdns-images.dzcdn.net/images/cover/abc/500x500.jpg",
        )
        PublicArtworkSeeds.rememberTracks(listOf(track))
        assertEquals("十年", PublicArtworkSeeds[track.artworkUri!!]?.title)
        assertEquals("十年", PublicArtworkSeeds["track:${track.id}"]?.title)

        val gdApi = GdStudioApi { url ->
            when {
                url.contains("types=search") -> PublicSearchResponse(
                    200,
                    """[{"id":65528,"url_id":65528,"pic_id":"pic123","name":"十年","artist":["陈奕迅"],"album":"黑白灰"}]""",
                )
                url.contains("types=pic") && url.contains("id=pic123") -> PublicSearchResponse(
                    200,
                    """{"url":"https://p1.music.126.net/shinian_cover.jpg"}""",
                )
                else -> PublicSearchResponse(404, "")
            }
        }
        val cover = OnlineCoverFallback.findOnlineCoverUrl(
            hint = PublicArtworkHint("十年", "陈奕迅", "黑白灰", 205_000L),
            gdStudio = gdApi,
            netEaseRows = { _, _ -> emptyList() },
            itunesLookup = { _, _ -> null },
        )
        assertEquals("https://p1.music.126.net/shinian_cover.jpg", cover)
    }

    @Test fun vipTrialClipRejectionBlocksFreeTrialInfoAndShortStreams() {
        val trialJson = org.json.JSONObject(
            """{"data":[{"id":186016,"url":"https://m7.music.126.net/trial.mp3","time":30000,"freeTrialInfo":{"start":0,"end":30}}]}""",
        )
        assertTrue(isNetEaseVipTrialResponse(trialJson, trackDurationMs = 269_000L))
        assertTrue(isNetEaseVipTrialResponse(trialJson, trackDurationMs = 0L))

        val fullJson = org.json.JSONObject(
            """{"data":[{"id":65528,"url":"https://m7.music.126.net/full.mp3","time":205000,"freeTrialInfo":null}]}""",
        )
        assertFalse(isNetEaseVipTrialResponse(fullJson, trackDurationMs = 205_000L))

        // Probe size floor rejects 30s VIP clips (< 520 KB unknown duration, AND 1.2 MB 320k 30s clip on 4-min song!)
        assertTrue(isShortVipTrialProbe(contentSize = 480_000L, trackDurationMs = 0L))
        assertTrue(isShortVipTrialProbe(contentSize = 480_000L, trackDurationMs = 240_000L))
        assertTrue(isShortVipTrialProbe(contentSize = 1_200_000L, trackDurationMs = 240_000L))
        assertFalse(isShortVipTrialProbe(contentSize = 4_200_000L, trackDurationMs = 240_000L))

        // GDStudio br + size trial rejection (both KB and bytes units)
        assertNull(parseGdStudioUrl("""{"url":"https://m7.music.126.net/trial320.mp3","br":320,"size":1200}"""))
        assertNull(parseGdStudioUrl("""{"url":"https://m7.music.126.net/trial320b.mp3","br":320,"size":1200000}"""))
        assertEquals(
            "https://m7.music.126.net/full320.mp3",
            parseGdStudioUrl("""{"url":"https://m7.music.126.net/full320.mp3","br":320,"size":9600}"""),
        )
        // Hi-Res >= 50 MB FLAC reported in KB (55,000 KB ~= 55 MB) MUST NOT be rejected as VIP trial!
        assertEquals(
            "https://m7.music.126.net/hires_flac.flac",
            parseGdStudioUrl("""{"url":"https://m7.music.126.net/hires_flac.flac","br":999,"size":55000}"""),
        )

        // NetEase freeTrialPrivilege + fee=1, payed=0, time<=60s rejected
        val privTrial = org.json.JSONObject(
            """{"data":[{"id":1,"url":"https://m7.music.126.net/t.mp3","time":45000,"fee":1,"payed":0,"freeTrialPrivilege":{"resConsumable":true}}]}""",
        )
        assertTrue(isNetEaseVipTrialResponse(privTrial, trackDurationMs = 0L))
    }

    @Test fun onlinePlaybackResolverRecoversWhenForeignPrefetchIsCancelled() = runBlocking {
        val started = kotlinx.coroutines.CompletableDeferred<Unit>()
        val calls = java.util.concurrent.atomic.AtomicInteger(0)
        val gdApi = GdStudioApi { url ->
            if (url.contains("types=url")) {
                val n = calls.incrementAndGet()
                if (n == 1) {
                    started.complete(Unit)
                    kotlinx.coroutines.delay(5_000L)
                }
                PublicSearchResponse(200, """{"url":"https://m7.music.126.net/recovered.mp3"}""")
            } else PublicSearchResponse(404, "")
        }
        val repo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { PublicSearchResponse(404, "") },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mpeg", 4_500_000L, 64) },
        )
        val resolver = OnlinePlaybackResolver(sources = repo, gdStudio = gdApi)
        val track = CatalogTrack("netease:65528", "十年", "陈奕迅", "黑白灰", 205_000L, provider = "netease", providerTrackId = "65528")

        val prefetchJob = launch(Dispatchers.Default) {
            resolver.resolve(track)
        }
        started.await()
        val userDeferred = async(Dispatchers.Default) {
            resolver.resolve(track)
        }
        kotlinx.coroutines.delay(40L)
        prefetchJob.cancel()
        val result = userDeferred.await()
        assertNotNull(result)
        assertEquals("https://m7.music.126.net/recovered.mp3", result!!.playbackUrl)
    }

    @Test fun gdStudioCircuitBreakerShortCircuitsOn429EscalatesAndRecoversOn200() = runBlocking {
        var now = 10_000L
        var status = 429
        val transportCalls = java.util.concurrent.atomic.AtomicInteger(0)
        val inFlight = java.util.concurrent.atomic.AtomicInteger(0)
        val maxObservedConcurrent = java.util.concurrent.atomic.AtomicInteger(0)

        val api = GdStudioApi(nowMs = { now }, maxConcurrent = 3) { url ->
            transportCalls.incrementAndGet()
            val cur = inFlight.incrementAndGet()
            maxObservedConcurrent.updateAndGet { prev -> maxOf(prev, cur) }
            try {
                kotlinx.coroutines.delay(15L)
                when {
                    status != 200 -> PublicSearchResponse(status, "")
                    url.contains("types=search") -> PublicSearchResponse(
                        200,
                        """[{"id":65528,"url_id":65528,"name":"十年","artist":["陈奕迅"],"album":"黑白灰"}]""",
                    )
                    else -> PublicSearchResponse(200, """{"url":"https://m7.music.126.net/ok.mp3"}""")
                }
            } finally {
                inFlight.decrementAndGet()
            }
        }

        // First 429 trips 15s circuit breaker and breaks resolveUrl bitrate loop immediately (only 1 transport call!).
        assertFalse(api.isRateLimitedNow())
        assertNull(api.resolveUrl("netease", "65528", OnlineQualityPreference.LOSSLESS_FLAC))
        assertEquals(1, transportCalls.get())
        assertTrue(api.isRateLimitedNow())

        // During 15s cooldown: search, resolveUrl, resolvePic, and fetchLyric all short-circuit in 0ms (0 transport calls!).
        now += 14_999L
        assertTrue(api.isRateLimitedNow())
        assertTrue(api.search("netease", "十年").isEmpty())
        assertNull(api.resolveUrl("netease", "65528"))
        assertNull(api.resolvePic("netease", "pic123"))
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED), api.fetchLyric("netease", "65528"))
        assertEquals(1, transportCalls.get())

        // After 15s expires, a second 429 escalates cooldown to 30s.
        now += 1L
        assertFalse(api.isRateLimitedNow())
        assertTrue(api.search("netease", "十年").isEmpty())
        assertEquals(2, transportCalls.get())
        assertTrue(api.isRateLimitedNow())
        now += 29_999L
        assertTrue(api.isRateLimitedNow())
        now += 1L
        assertFalse(api.isRateLimitedNow())

        // A third consecutive 429 escalates cooldown to max 45s.
        assertTrue(api.search("netease", "十年").isEmpty())
        assertEquals(3, transportCalls.get())
        now += 44_999L
        assertTrue(api.isRateLimitedNow())
        now += 1L
        assertFalse(api.isRateLimitedNow())

        // Recovery on HTTP 200 resets breaker and allows bounded concurrent requests (<= 3).
        status = 200
        val batch = kotlinx.coroutines.coroutineScope {
            List(8) { async(Dispatchers.Default) { api.search("netease", "十年") } }.map { it.await() }
        }
        assertTrue(batch.all { it.size == 1 && it.first().urlId == "65528" })
        assertFalse(api.isRateLimitedNow())
        assertTrue("Max concurrent must stay <= 3, saw ${maxObservedConcurrent.get()}", maxObservedConcurrent.get() <= 3)

        // After recovery, a fresh 429 starts back at 15s (not 45s).
        status = 429
        assertTrue(api.search("netease", "十年").isEmpty())
        now += 15_000L
        assertFalse(api.isRateLimitedNow())
    }

    @Test fun onlinePlaybackResolverRacesChinaDirectSearchesAndSkipsRateLimitedGdStudio() = runBlocking {
        var now = 100_000L
        val gdCalls = java.util.concurrent.atomic.AtomicInteger(0)
        val gdApi = GdStudioApi(nowMs = { now }) { _ ->
            gdCalls.incrementAndGet()
            PublicSearchResponse(429, "")
        }
        // Trip GDStudio 429 breaker first.
        assertTrue(gdApi.search("netease", "warmup").isEmpty())
        assertEquals(1, gdCalls.get())
        assertTrue(gdApi.isRateLimitedNow())

        // Direct parsers handle QQ + Kuwo public search JSON cleanly.
        val kuwoHits = parseKuwoDirectSearchHits(
            """{"abslist":[{"MUSICRID":"MUSIC_324244","SONGNAME":"十年","ARTIST":"陈奕迅","ALBUM":"黑白灰","DURATION":"205","hts_MVPIC":"https://img4.kuwo.cn/star/albumcover/500/12/34/56.jpg"}]}""",
        )
        assertEquals(1, kuwoHits.size)
        assertEquals("324244", kuwoHits.single().trackId)
        assertEquals(205_000L, kuwoHits.single().durationMs)

        val qqHits = parseQqDirectSearchHits(
            """{"code":0,"data":{"song":{"list":[{"mid":"001OyHbk2MSIi4","name":"十年","singer":[{"name":"陈奕迅"}],"album":{"name":"黑白灰","mid":"002alb"},"interval":205}]}}}""",
        )
        assertEquals(1, qqHits.size)
        assertEquals("001OyHbk2MSIi4", qqHits.single().trackId)
        assertEquals(205_000L, qqHits.single().durationMs)

        // Complementary GDStudio sources are strictly bounded to 2.
        assertEquals(2, selectGdStudioComplementSources("netease").size)
        assertEquals(2, selectGdStudioComplementSources(null).size)

        val repo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { url ->
                if (url.contains("api.xunhuisi.store") && url.contains("001OyHbk2MSIi4")) {
                    PublicSearchResponse(200, """{"title":"十年","music_url":"https://dl.stream.qqmusic.qq.com/shinian_qq.m4a"}""")
                } else PublicSearchResponse(404, "")
            },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mp4", 4_800_000L, 128) },
        )
        val searchedProviders = java.util.Collections.synchronizedSet(mutableSetOf<String>())
        val resolver = OnlinePlaybackResolver(
            sources = repo,
            gdStudio = gdApi,
            directSearcher = ChinaDirectCatalogSearcher { provider, _ ->
                searchedProviders += provider
                when (provider) {
                    "qq" -> qqHits
                    "kuwo" -> kuwoHits
                    else -> emptyList()
                }
            },
        )

        // Duration guard rejects <= 45s VIP preview hits (even when target duration is 0L, e.g. GDStudio track) & > ±12s mismatches.
        val editorial = CatalogTrack("editorial:today:0", "十年", "陈奕迅", "黑白灰", 205_000L)
        assertFalse(resolver.matchesDirectHit(editorial, qqHits.single().copy(durationMs = 30_000L)))
        assertFalse(resolver.matchesDirectHit(editorial.copy(durationMs = 0L), qqHits.single().copy(durationMs = 30_000L)))
        assertFalse(resolver.matchesDirectHit(editorial.copy(durationMs = 0L), qqHits.single().copy(durationMs = 45_000L)))
        assertTrue(resolver.matchesDirectHit(editorial.copy(durationMs = 0L), qqHits.single().copy(durationMs = 205_000L)))
        assertFalse(resolver.matchesDirectHit(editorial, qqHits.single().copy(durationMs = 230_000L)))
        assertTrue(resolver.matchesDirectHit(editorial, qqHits.single().copy(durationMs = 215_000L)))

        // Resolves via QQ China direct search while firing ZERO additional GDStudio calls!
        val resolved = resolver.resolve(editorial)
        assertNotNull(resolved)
        assertEquals("https://dl.stream.qqmusic.qq.com/shinian_qq.m4a", resolved!!.playbackUrl)
        assertEquals("qq", resolved.provider)
        assertEquals(1, gdCalls.get())
        assertTrue("qq" in searchedProviders)

        // OnlineCoverFallback also skips GDStudio when rate-limited.
        val coverSkipped = OnlineCoverFallback.findOnlineCoverUrl(
            hint = PublicArtworkHint("十年", "陈奕迅", "黑白灰", 205_000L),
            gdStudio = gdApi,
            netEaseRows = { _, _ -> emptyList() },
            itunesLookup = { _, _ -> null },
        )
        assertNull(coverSkipped)
        assertEquals(1, gdCalls.get())
    }

    @Test fun gdStudioOutageCircuitBreakerTrips30s60s120sOn521And502To504AndResetsOn200() = runBlocking {
        for (code in listOf(429, 502, 503, 504, 520, 521, 522, 523, 524, 525, 526)) {
            assertTrue("Expected $code to be a GDStudio outage status", isGdStudioOutageStatus(code))
        }
        for (code in listOf(200, 404, 500, 501, 527)) {
            assertFalse("Expected $code NOT to be a GDStudio outage status", isGdStudioOutageStatus(code))
        }

        var now = 50_000L
        var status = 521
        val transportCalls = java.util.concurrent.atomic.AtomicInteger(0)
        val api = GdStudioApi(nowMs = { now }) { url ->
            transportCalls.incrementAndGet()
            when {
                status != 200 -> PublicSearchResponse(status, "")
                url.contains("types=search") -> PublicSearchResponse(
                    200,
                    """[{"id":65528,"url_id":65528,"name":"十年","artist":["陈奕迅"],"album":"黑白灰"}]""",
                )
                else -> PublicSearchResponse(200, """{"url":"https://m7.music.126.net/ok.mp3"}""")
            }
        }

        // Isolated lyrics lane hitting 521 does NOT trip global breaker when unthrottled.
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER), api.fetchLyric("netease", "65528"))
        assertFalse(api.isRateLimitedNow())
        assertEquals(1, transportCalls.get())

        // First HTTP 521 on resolveUrl trips 30s outage cooldown and breaks bitrate fallback loop after 1 call!
        assertNull(api.resolveUrl("netease", "65528", OnlineQualityPreference.LOSSLESS_FLAC))
        assertEquals(2, transportCalls.get())
        assertTrue(api.isRateLimitedNow())

        // During 30s outage cooldown: ALL callers short-circuit in 0ms with 0 extra transport calls!
        now += 29_999L
        assertTrue(api.isRateLimitedNow())
        assertTrue(api.search("netease", "十年").isEmpty())
        assertNull(api.resolveUrl("netease", "65528"))
        assertNull(api.resolvePic("netease", "pic123"))
        assertEquals(OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED), api.fetchLyric("netease", "65528"))
        assertEquals(2, transportCalls.get())

        // After 30s expires, HTTP 502 escalates outage cooldown to 60s.
        now += 1L
        assertFalse(api.isRateLimitedNow())
        status = 502
        assertTrue(api.search("netease", "十年").isEmpty())
        assertEquals(3, transportCalls.get())
        assertTrue(api.isRateLimitedNow())
        now += 59_999L
        assertTrue(api.isRateLimitedNow())
        now += 1L
        assertFalse(api.isRateLimitedNow())

        // Third consecutive outage (HTTP 503) escalates cooldown to 120s.
        status = 503
        assertTrue(api.search("netease", "十年").isEmpty())
        assertEquals(4, transportCalls.get())
        assertTrue(api.isRateLimitedNow())
        now += 119_999L
        assertTrue(api.isRateLimitedNow())
        now += 1L
        assertFalse(api.isRateLimitedNow())

        // Fourth consecutive outage (HTTP 504) remains capped at 120s.
        status = 504
        assertTrue(api.search("netease", "十年").isEmpty())
        assertEquals(5, transportCalls.get())
        now += 119_999L
        assertTrue(api.isRateLimitedNow())
        now += 1L
        assertFalse(api.isRateLimitedNow())

        // Recovery on HTTP 200 resets outage escalation cleanly.
        status = 200
        val recovered = api.search("netease", "十年")
        assertEquals(1, recovered.size)
        assertFalse(api.isRateLimitedNow())

        // Fresh HTTP 521 after recovery starts back at 30s (not 120s), and noteOutage(429) uses 15s.
        api.noteOutage(521)
        assertTrue(api.isRateLimitedNow())
        now += 29_999L
        assertTrue(api.isRateLimitedNow())
        now += 1L
        assertFalse(api.isRateLimitedNow())

        api.resetRateLimitState()
        api.noteOutage(429)
        assertTrue(api.isRateLimitedNow())
        now += 14_999L
        assertTrue(api.isRateLimitedNow())
        now += 1L
        assertFalse(api.isRateLimitedNow())
    }

    @Test fun musicSourcesSkipsTrippedPureGdStudioGroupsInZeroMsAndDemotesOnOutage() = runBlocking {
        assertTrue(isPureGdStudioGroup(BuiltInSourceGroups.first { it.name == GDSTUDIO_CN_GROUP_NAME }))
        assertTrue(isPureGdStudioGroup(BuiltInSourceGroups.first { it.name == GDSTUDIO_GLOBAL_GROUP_NAME }))
        assertTrue(isPureGdStudioGroup(BuiltInSourceGroups.first { it.name == GDSTUDIO_FALLBACK_GROUP_NAME }))
        assertFalse(isPureGdStudioGroup(BuiltInSourceGroups.first { it.name == CHINA_DIRECT_GROUP_NAME }))
        assertFalse(isPureGdStudioGroup(BuiltInSourceGroups.first { it.name == XUNHUISI_QQ_GROUP_NAME }))

        var now = 200_000L
        val gdCalls = java.util.concurrent.atomic.AtomicInteger(0)
        val gdApi = GdStudioApi(nowMs = { now }) {
            gdCalls.incrementAndGet()
            PublicSearchResponse(521, "")
        }

        // 1. First resolve hits GDStudio HTTP 521 -> trips breaker AND demotes GDStudio's SourcePriority rank cleanly.
        val qqTrack = CatalogTrack("qq:001OyHbk2MSIi4", "十年", "陈奕迅", "黑白灰", 205_000L, provider = "qq", providerTrackId = "001OyHbk2MSIi4")
        val metingSeen = kotlinx.coroutines.CompletableDeferred<Unit>()
        val demoteRepo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { url ->
                when {
                    url.contains("api.i-meto.com") -> {
                        metingSeen.complete(Unit)
                        PublicSearchResponse(401, "")
                    }
                    url.contains("api.xunhuisi.store") -> {
                        kotlinx.coroutines.withTimeoutOrNull(500L) { metingSeen.await() }
                        kotlinx.coroutines.delay(25L)
                        PublicSearchResponse(200, """{"title":"十年","music_url":"https://dl.stream.qqmusic.qq.com/shinian_qq.m4a"}""")
                    }
                    else -> PublicSearchResponse(404, "")
                }
            },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mp4", 4_800_000L, 128) },
            clockMs = { now },
        )
        val firstRes = demoteRepo.resolve(qqTrack, "qq", "001OyHbk2MSIi4")
        assertNotNull(firstRes)
        assertEquals(XUNHUISI_QQ_GROUP_NAME, firstRes!!.backupSourceName)
        assertTrue(gdApi.isRateLimitedNow())
        assertEquals(1, gdCalls.get())
        assertTrue(
            "Tripped GDStudio group must be demoted in SourcePriority (rank=${demoteRepo.routeRank("qq", GDSTUDIO_GLOBAL_GROUP_NAME)})",
            demoteRepo.routeRank("qq", GDSTUDIO_GLOBAL_GROUP_NAME) >= 15_000.0,
        )
        assertTrue(
            "HTTP 401 Meting group must be demoted in SourcePriority (rank=${demoteRepo.routeRank("qq", METING_FALLBACK_GROUP_NAME)})",
            demoteRepo.routeRank("qq", METING_FALLBACK_GROUP_NAME) >= 15_000.0,
        )

        // 2. With GDStudio tripped, a fresh repo skips ALL pure-GDStudio groups in 0ms so Kuwo Direct & Xunhuisi run at index 0 (0ms stagger!).
        val firstKuwoFetchMs = java.util.concurrent.atomic.AtomicLong(-1L)
        val kuwoStartMs = java.util.concurrent.atomic.AtomicLong(0L)
        val skipRepo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { url ->
                if (url.contains("kuwo.cn") && firstKuwoFetchMs.get() < 0L) {
                    firstKuwoFetchMs.set((System.nanoTime() / 1_000_000L) - kuwoStartMs.get())
                }
                if (url.contains("kuwo.cn")) {
                    PublicSearchResponse(200, """{"data":{"url":"https://sycdn.kuwo.cn/shinian.mp3"}}""")
                } else PublicSearchResponse(404, "")
            },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mpeg", 4_200_000L, 128) },
            clockMs = { now },
        )
        val kuwoTrack = CatalogTrack("kuwo:324244", "十年", "陈奕迅", "黑白灰", 205_000L, provider = "kuwo", providerTrackId = "324244")
        kuwoStartMs.set(System.nanoTime() / 1_000_000L)
        val kuwoRes = skipRepo.resolve(kuwoTrack, "kuwo", "324244")
        assertNotNull(kuwoRes)
        assertEquals(CHINA_DIRECT_GROUP_NAME, kuwoRes!!.backupSourceName)
        assertEquals("Tripped pure-GDStudio groups must make 0 additional calls", 1, gdCalls.get())
        assertTrue(
            "Healthy Kuwo Direct group must run at index 0 with 0ms stagger (observed ${firstKuwoFetchMs.get()}ms)",
            firstKuwoFetchMs.get() in 0L..75L,
        )
    }

    @Test fun onlinePlaybackResolverSpeculativelyRacesTopTwoDirectCandidates() = runBlocking {
        var now = 300_000L
        val gdApi = GdStudioApi(nowMs = { now }) { PublicSearchResponse(521, "") }
        gdApi.noteOutage(521)

        // Case A: Candidate 0 stalls 2.0s and misses; Candidate 1 resolves in 15ms via speculative 220ms launch.
        val cand0Cancelled = java.util.concurrent.atomic.AtomicBoolean(false)
        val stallRepo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { url ->
                when {
                    url.contains("cand0") -> {
                        try {
                            kotlinx.coroutines.delay(2_000L)
                        } catch (c: kotlinx.coroutines.CancellationException) {
                            cand0Cancelled.set(true)
                            throw c
                        }
                        PublicSearchResponse(404, "")
                    }
                    url.contains("cand1") -> {
                        kotlinx.coroutines.delay(15L)
                        PublicSearchResponse(200, """{"title":"晴天","music_url":"https://dl.stream.qqmusic.qq.com/cand1_full.m4a"}""")
                    }
                    else -> PublicSearchResponse(404, "")
                }
            },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mp4", 4_900_000L, 128) },
        )
        val stallResolver = OnlinePlaybackResolver(
            sources = stallRepo,
            gdStudio = gdApi,
            directSearcher = ChinaDirectCatalogSearcher { provider, _ ->
                if (provider == "qq") {
                    listOf(
                        DirectCatalogHit("qq", "cand0", "晴天", "周杰伦", "叶惠美", 269_000L),
                        DirectCatalogHit("qq", "cand1", "晴天", "周杰伦", "叶惠美", 269_000L),
                    )
                } else emptyList()
            },
        )
        val trackA = CatalogTrack("editorial:race:a", "晴天", "周杰伦", "叶惠美", 269_000L)
        val startA = System.nanoTime() / 1_000_000L
        val resA = stallResolver.resolve(trackA)
        val elapsedA = (System.nanoTime() / 1_000_000L) - startA
        assertNotNull(resA)
        assertEquals("https://dl.stream.qqmusic.qq.com/cand1_full.m4a", resA!!.playbackUrl)
        assertTrue("Candidate 1 must win speculatively without waiting 2s for cand0 (got ${elapsedA}ms)", elapsedA < 1_000L)
        assertTrue("Stalled candidate 0 must be cancelled when candidate 1 wins", cand0Cancelled.get())

        // Case B: Candidate 0 returns a 30s NetEase VIP trial immediately -> rejected, wakes Candidate 1 immediately (<220ms)!
        val fastMissRepo = MusicSourcesRepository(
            storageFile = null,
            gdStudio = gdApi,
            jsonFetcher = SourceJsonFetcher { url ->
                when {
                    url.contains("music.163.com") && url.contains("10001") -> PublicSearchResponse(
                        200,
                        """{"data":[{"id":10001,"url":"https://m7.music.126.net/trial30.mp3","time":30000,"freeTrialInfo":{"start":0,"end":30}}]}""",
                    )
                    url.contains("music.163.com") && url.contains("10002") -> PublicSearchResponse(
                        200,
                        """{"data":[{"id":10002,"url":"https://m7.music.126.net/full_10002.mp3","time":269000,"freeTrialInfo":null}]}""",
                    )
                    else -> PublicSearchResponse(404, "")
                }
            },
            prober = StreamProber { url, _ -> ProbeHttpResult(url, 206, "audio/mpeg", 4_800_000L, 128) },
        )
        val fastMissResolver = OnlinePlaybackResolver(
            sources = fastMissRepo,
            gdStudio = gdApi,
            directSearcher = ChinaDirectCatalogSearcher { provider, _ ->
                if (provider == "netease") {
                    listOf(
                        DirectCatalogHit("netease", "10001", "晴天", "周杰伦", "叶惠美", 269_000L),
                        DirectCatalogHit("netease", "10002", "晴天", "周杰伦", "叶惠美", 269_000L),
                    )
                } else emptyList()
            },
        )
        val trackB = CatalogTrack("editorial:race:b", "晴天", "周杰伦", "叶惠美", 269_000L)
        val startB = System.nanoTime() / 1_000_000L
        val resB = fastMissResolver.resolve(trackB)
        val elapsedB = (System.nanoTime() / 1_000_000L) - startB
        assertNotNull(resB)
        assertEquals("https://m7.music.126.net/full_10002.mp3", resB!!.playbackUrl)
        assertTrue("Candidate 1 must wake immediately on candidate 0 miss (got ${elapsedB}ms)", elapsedB < 500L)
    }

    @Test fun searchQqDirectHitsRacesSmartboxAndShc6ConcurrentlyWithGraceWindow() = runBlocking {
        val smartboxBody = """{"code":0,"data":{"song":{"itemlist":[
            {"mid":"0039MnYb0qxYhV","name":"晴天","singer":"周杰伦"},
            {"mid":"0099ExtraMid","name":"晴天 (Live)","singer":"周杰伦"}
        ]}}}"""
        val shc6Body = """{"code":0,"data":{"song":{"list":[
            {"mid":"0039MnYb0qxYhV","name":"晴天","singer":[{"name":"周杰伦"}],"album":{"name":"叶惠美","mid":"000MkMni19ClKG"},"interval":269}
        ]}}}"""

        // 1. Fast smartbox (15ms) + Slow shc6 (2000ms) -> returns smartbox after 250ms grace, cancels shc6, never hits dead c.y.qq.com/soso!
        val shc6Cancelled = java.util.concurrent.atomic.AtomicBoolean(false)
        val deadEndpointCalled = java.util.concurrent.atomic.AtomicInteger(0)
        val start1 = System.nanoTime() / 1_000_000L
        val fastSmartboxHits = searchQqDirectHits(
            query = "晴天 周杰伦",
            transport = { url ->
                when {
                    url.contains("smartbox_new.fcg") -> {
                        kotlinx.coroutines.delay(15L)
                        PublicSearchResponse(200, smartboxBody)
                    }
                    url.contains("shc6.y.qq.com") -> {
                        try {
                            kotlinx.coroutines.delay(2_000L)
                        } catch (c: kotlinx.coroutines.CancellationException) {
                            shc6Cancelled.set(true)
                            throw c
                        }
                        PublicSearchResponse(200, shc6Body)
                    }
                    else -> {
                        deadEndpointCalled.incrementAndGet()
                        PublicSearchResponse(500, "")
                    }
                }
            },
        )
        val elapsed1 = (System.nanoTime() / 1_000_000L) - start1
        assertEquals(2, fastSmartboxHits.size)
        assertEquals("0039MnYb0qxYhV", fastSmartboxHits[0].trackId)
        assertTrue("Must return smartbox without waiting 2s for slow shc6 (got ${elapsed1}ms)", elapsed1 < 900L)
        assertTrue("Slow shc6 must be cancelled after grace window", shc6Cancelled.get())
        assertEquals(0, deadEndpointCalled.get())

        // 2. Fast smartbox (15ms) + shc6 arrives within 250ms grace window (60ms) -> prefers merged shc6 metadata + unique smartbox hit!
        val mergedHits = searchQqDirectHits(
            query = "晴天 周杰伦",
            transport = { url ->
                when {
                    url.contains("smartbox_new.fcg") -> {
                        kotlinx.coroutines.delay(15L)
                        PublicSearchResponse(200, smartboxBody)
                    }
                    url.contains("shc6.y.qq.com") -> {
                        kotlinx.coroutines.delay(60L)
                        PublicSearchResponse(200, shc6Body)
                    }
                    else -> PublicSearchResponse(404, "")
                }
            },
        )
        assertEquals(2, mergedHits.size)
        assertEquals("0039MnYb0qxYhV", mergedHits[0].trackId)
        assertEquals("叶惠美", mergedHits[0].album)
        assertEquals(269_000L, mergedHits[0].durationMs)
        assertEquals("https://y.gtimg.cn/music/photo_new/T002R800x800M000000MkMni19ClKG.jpg", mergedHits[0].coverUrl)
        assertEquals("0099ExtraMid", mergedHits[1].trackId)

        // 3. Fast shc6 (15ms) + Slow smartbox (2000ms) -> returns shc6 immediately and cancels smartbox!
        val smartboxCancelled = java.util.concurrent.atomic.AtomicBoolean(false)
        val start3 = System.nanoTime() / 1_000_000L
        val fastShc6Hits = searchQqDirectHits(
            query = "晴天 周杰伦",
            transport = { url ->
                when {
                    url.contains("shc6.y.qq.com") -> {
                        kotlinx.coroutines.delay(15L)
                        PublicSearchResponse(200, shc6Body)
                    }
                    url.contains("smartbox_new.fcg") -> {
                        try {
                            kotlinx.coroutines.delay(2_000L)
                        } catch (c: kotlinx.coroutines.CancellationException) {
                            smartboxCancelled.set(true)
                            throw c
                        }
                        PublicSearchResponse(200, smartboxBody)
                    }
                    else -> PublicSearchResponse(404, "")
                }
            },
        )
        val elapsed3 = (System.nanoTime() / 1_000_000L) - start3
        assertEquals(1, fastShc6Hits.size)
        assertEquals("叶惠美", fastShc6Hits[0].album)
        assertTrue("Fast shc6 must return immediately without waiting for smartbox (got ${elapsed3}ms)", elapsed3 < 500L)
        assertTrue("Slow smartbox must be cancelled when shc6 wins", smartboxCancelled.get())

        // 4. Empty smartbox (10ms) + slower shc6 (350ms > 250ms grace) -> does NOT cancel shc6 early!
        val shc6OnlyHits = searchQqDirectHits(
            query = "晴天 周杰伦",
            transport = { url ->
                when {
                    url.contains("smartbox_new.fcg") -> {
                        kotlinx.coroutines.delay(10L)
                        PublicSearchResponse(200, """{"code":0,"data":{"song":{"itemlist":[]}}}""")
                    }
                    url.contains("shc6.y.qq.com") -> {
                        kotlinx.coroutines.delay(350L)
                        PublicSearchResponse(200, shc6Body)
                    }
                    else -> PublicSearchResponse(404, "")
                }
            },
        )
        assertEquals(1, shc6OnlyHits.size)
        assertEquals("0039MnYb0qxYhV", shc6OnlyHits[0].trackId)

        // 5. Both smartbox and shc6 fail -> returns empty immediately without calling dead c.y.qq.com/soso!
        val calledUrls = java.util.Collections.synchronizedList(mutableListOf<String>())
        val bothFailedHits = searchQqDirectHits(
            query = "十年 陈奕迅",
            transport = { url ->
                calledUrls += url
                PublicSearchResponse(503, "")
            },
        )
        assertTrue(bothFailedHits.isEmpty())
        assertEquals(2, calledUrls.size)
        assertFalse(calledUrls.any { it.contains("c.y.qq.com/soso/") })
    }
}
