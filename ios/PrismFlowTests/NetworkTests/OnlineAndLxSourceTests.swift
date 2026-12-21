import XCTest
@testable import PrismFlow

final class OnlineAndLxSourceTests: XCTestCase {

    func testGDStudioSearchUrlPicAndLyricParsing() throws {
        let searchJSON = """
        [
          {
            "id": "186016",
            "url_id": "186016",
            "name": "晴天",
            "artist": ["周杰伦"],
            "album": "叶惠美",
            "pic_id": "186016",
            "lyric_id": "186016"
          }
        ]
        """.data(using: .utf8)!
        let hits = parseGDStudioSearchResponse(data: searchJSON, provider: "netease")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].title, "晴天")
        XCTAssertEqual(hits[0].artist, "周杰伦")
        XCTAssertTrue(hits[0].toCatalogTrack().isPlayable)

        let urlJSON = #"{"url":"http://m7.music.126.net/song.mp3?a=1&amp;b=2"}"#.data(using: .utf8)!
        XCTAssertEqual(parseGDStudioURLResponse(data: urlJSON), "http://m7.music.126.net/song.mp3?a=1&b=2")

        let lyricJSON = #"{"lyric":"[00:01.00]Hello\n[00:05.00]World","tlyric":"[00:01.00]你好"}"#.data(using: .utf8)!
        let parsedLyric = parseGDStudioLyricResponse(data: lyricJSON)
        XCTAssertEqual(parsedLyric.lines.count, 2)
        XCTAssertEqual(parsedLyric.lines[0].translation, "你好")
    }

    func testLxSourceEngineJavaScriptCoreBridgeInspectAndResolve() async throws {
        let script = """
        /**
         * @name 测试落雪音源
         * @version 1.0.0
         */
        const { EVENT_NAMES, on, send, request } = globalThis.lx;
        on(EVENT_NAMES.request, ({ source, action, info }) => {
          if (action !== 'musicUrl') return Promise.reject(new Error('unsupported'));
          return new Promise((resolve, reject) => {
            request('https://api.example.com/song?id=' + info.musicInfo.id + '&q=' + info.type, { method: 'GET' }, (err, resp, body) => {
              if (err) return reject(err);
              const parsed = JSON.parse(body);
              resolve(parsed.url);
            });
          });
        });
        send(EVENT_NAMES.inited, {
          status: true,
          sources: {
            wy: { type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac'] },
            tx: { type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k'] }
          }
        });
        """

        let group = try LxSourceEngine.inspect(script: script)
        XCTAssertEqual(group.name, "测试落雪音源")
        XCTAssertTrue(group.isLxScript)
        XCTAssertEqual(Set(group.providers), Set(["netease", "qq"]))

        let sampleTrack = CatalogTrack(id: "netease:186016", title: "晴天", artist: "周杰伦", album: "叶惠美", durationMs: 269_000, provider: "netease", providerTrackId: "186016")
        let resolvedURL = try await LxSourceEngine.resolve(
            script: script,
            sourceKey: "wy",
            track: sampleTrack,
            trackId: "186016",
            quality: .high320,
            transport: { req in
                XCTAssertTrue(req.url.contains("id=186016"))
                XCTAssertTrue(req.url.contains("q=320k"))
                return LxHttpResponse(
                    statusCode: 200,
                    headers: ["content-type": "application/json"],
                    body: #"{"url":"https://cdn.example.com/audio/186016.mp3"}"#
                )
            }
        )
        XCTAssertEqual(resolvedURL, "https://cdn.example.com/audio/186016.mp3")
    }

    /// Regression test: real LX scripts arm setTimeout(reject, 3000) AND lx.request(...) in one turn.
    /// Concurrent job scheduling must run lx.request immediately and cancel the timer via clearTimeout.
    func testLxSourceEngineConcurrentSetTimeoutAndRequestDoesNotBlock() async throws {
        let script = """
        /**
         * @name 并发超时测试音源
         */
        const { EVENT_NAMES, on, send, request } = globalThis.lx;
        on(EVENT_NAMES.request, ({ info }) => {
          return new Promise((resolve, reject) => {
            const timer = setTimeout(() => reject(new Error('timeout')), 3000);
            request('https://api.example.com/fast?id=' + info.musicInfo.id, { method: 'GET' }, (err, resp, body) => {
              clearTimeout(timer);
              if (err) return reject(err);
              resolve(JSON.parse(body).url);
            });
          });
        });
        send(EVENT_NAMES.inited, {
          status: true,
          sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['320k'] } }
        });
        """

        let sampleTrack = CatalogTrack(id: "netease:186016", title: "晴天", artist: "周杰伦", album: "叶惠美", durationMs: 269_000, provider: "netease", providerTrackId: "186016")
        let started = monotonicMillis()
        let url = try await LxSourceEngine.resolve(
            script: script,
            sourceKey: "wy",
            track: sampleTrack,
            trackId: "186016",
            quality: .high320,
            transport: { _ in
                LxHttpResponse(statusCode: 200, body: #"{"url":"https://cdn.example.com/fast.mp3"}"#)
            }
        )
        let elapsed = monotonicMillis() - started
        XCTAssertEqual(url, "https://cdn.example.com/fast.mp3")
        XCTAssertLessThan(elapsed, 1_500)
    }

    func testReadJSONPathAndSourcePriorityRanker() throws {
        let oiapi = try JSONSerialization.jsonObject(
            with: #"{"data":{"items":[{"id":"186016","name":"晴天","url":"https://m8.music.126.net/a.mp3"}]}}"#.data(using: .utf8)!
        )
        XCTAssertEqual(readJSONPath(oiapi, path: "data.items.0.url"), "https://m8.music.126.net/a.mp3")
        XCTAssertEqual(readJSONPath(oiapi, path: "data.items.0.id"), "186016")

        let clock = OnlineTestClock(initial: 1_000)
        let ranker = SourcePriorityRanker(clock: { clock.now })
        ranker.ready("fast", milliseconds: 120)
        ranker.ready("slow", milliseconds: 900)
        XCTAssertLessThan(ranker.rank("fast"), ranker.rank("slow"))

        ranker.failed("broken", threshold: 2)
        XCTAssertEqual(ranker.rank("broken"), 15_000)
        ranker.failed("broken", threshold: 2)
        XCTAssertEqual(ranker.rank("broken"), Double.infinity)
        clock.advance(by: 10_000)
        XCTAssertEqual(ranker.rank("broken"), -1) // Eligible for trial after backoff

        // Verify multi-song defaultCheckSamples across all 8 expanded built-in groups & no VIP-locked 186016 on NetEase.
        XCTAssertEqual(MusicSourcesStore.builtInDefaults.count, 8)
        for builtIn in MusicSourcesStore.builtInDefaults {
            let samples = OnlinePlaybackResolver.defaultCheckSamples(for: builtIn)
            XCTAssertFalse(samples.isEmpty)
            if builtIn.providers.contains("netease") {
                let neIds = samples.filter { $0.provider == "netease" }.map(\.trackId)
                XCTAssertFalse(neIds.contains("186016"), "VIP-locked 186016 must not be used for NetEase health checks")
                XCTAssertTrue(neIds.contains("65528"))
                XCTAssertGreaterThanOrEqual(neIds.count, 4)
            }
        }
        let gdGroups = MusicSourcesStore.builtInDefaults.filter { OnlinePlaybackResolver.isGDStudioGroup($0) }
        XCTAssertGreaterThanOrEqual(gdGroups.count, 3)
        let directGroups = MusicSourcesStore.builtInDefaults.filter { OnlinePlaybackResolver.isDirectNativeGroup($0) }
        XCTAssertEqual(directGroups.count, 2)

        // Verify JSON array fallback path parsing (e.g. Meting array responses).
        let metingArray = try JSONSerialization.jsonObject(
            with: #"[{"url":"https://cdn.example.com/meting.mp3"}]"#.data(using: .utf8)!
        )
        XCTAssertEqual(readJSONPath(metingArray, path: "0.url"), "https://cdn.example.com/meting.mp3")
    }

    func testPublicHomeAndDailyAlbumDecoding() throws {
        let homeRaw = """
        {
          "schemaVersion": 2,
          "editionDate": "2026-12-20",
          "topPlaylist": {
            "id": "trending",
            "title": {"zh-Hans": "今日热歌", "en-US": "Trending"},
            "subtitle": "Daily",
            "tracks": [
              {
                "title": "晴天",
                "artist": "周杰伦",
                "album": "叶惠美",
                "durationMs": 269000,
                "audioProvider": "netease",
                "providerTrackId": "186016",
                "coverUrl": "https://p1.music.126.net/cover.jpg"
              }
            ]
          },
          "sections": [
            {
              "id": "style-electronic",
              "title": "Electronic",
              "subtitle": "Beats",
              "tracks": [
                {"title": "Levels", "artist": "Avicii", "durationMs": 200000, "audioProvider": "netease", "providerTrackId": "1"},
                {"title": "Wake Me Up", "artist": "Avicii", "durationMs": 247000, "audioProvider": "netease", "providerTrackId": "2"}
              ]
            }
          ],
          "albumRecommendations": [
            {"albumId": "18907", "title": "叶惠美", "artist": "周杰伦", "coverUrl": "https://p1.music.126.net/a.jpg"}
          ]
        }
        """
        let feed = try parsePublicHome(raw: homeRaw, language: "zh-Hans")
        XCTAssertEqual(feed.trending?.title, "今日热歌")
        XCTAssertEqual(feed.trending?.tracks.first?.isPlayable, true)
        let rails = feed.distinctRails(language: "zh-Hans")
        XCTAssertEqual(rails.channels.first?.title, "电子夜航")

        let dailyDoc: [String: Any] = [
            "album": [
                "id": 18907,
                "name": "叶惠美",
                "size": 3,
                "picUrl": "http://p1.music.126.net/album.jpg",
                "artist": ["name": "周杰伦"]
            ],
            "songs": [
                ["id": 1, "name": "以父之名", "dt": 342000, "ar": [["name": "周杰伦"]]],
                ["id": 2, "name": "晴天", "dt": 269000, "ar": [["name": "周杰伦"]]],
                ["id": 3, "name": "东风破", "dt": 313000, "ar": [["name": "周杰伦"]]]
            ]
        ]
        let daily = parseDailyAlbum(day: "2026-12-20", root: dailyDoc)
        XCTAssertEqual(daily?.tracks.count, 3)
        XCTAssertEqual(daily?.album.coverUri, "https://p1.music.126.net/album.jpg")
        XCTAssertTrue(daily?.tracks.allSatisfy(\.isPlayable) == true)
    }

    func testHitsScheduleParsingAndSessionLifecycle() throws {
        let raw = """
        {
          "schema_version": 1,
          "edition_date": "2026-12-20",
          "tracks": [
            {
              "station_track_id": "p1",
              "title": "Midnight Pulse",
              "artist": "Prism DJ",
              "album": "HITS",
              "audio_provider": "audius",
              "provider_track_id": "abc123",
              "cover_url": "https://cdn.example.com/c.jpg",
              "start_at": "2026-12-20T10:00:00Z",
              "end_at": "2026-12-20T10:04:00Z",
              "duration_ms": 240000
            }
          ],
          "off_air_windows": [
            {
              "start_at": "2026-12-20T11:00:00Z",
              "end_at": "2026-12-20T12:00:00Z"
            }
          ]
        }
        """
        let schedule = try parseHitsSchedule(raw: raw)
        XCTAssertEqual(schedule.programs.count, 1)
        XCTAssertEqual(schedule.programs[0].audioUrl, "https://api.audius.co/v1/tracks/abc123/stream")

        let iso = ISO8601DateFormatter()
        let liveTime = iso.date(from: "2026-12-20T10:01:30Z")!
        let offAirTime = iso.date(from: "2026-12-20T11:30:00Z")!
        let expiredTime = iso.date(from: "2026-12-21T01:00:00Z")!

        XCTAssertEqual(schedule.position(at: liveTime).status, .live)
        XCTAssertEqual(schedule.position(at: liveTime).elapsedMs, 90_000)
        XCTAssertEqual(schedule.position(at: offAirTime).status, .offAir)
        XCTAssertEqual(schedule.position(at: expiredTime).status, .scheduleExpired)

        var playedOffset: Int64?
        var restored = false
        let session = HitsSession<String>(
            snapshot: { "prior-queue" },
            playAtOffset: { _, offset in playedOffset = offset },
            pauseStation: {},
            restorePrior: { prior in restored = (prior == "prior-queue") }
        )

        let pos = session.start(schedule: schedule, now: liveTime)
        XCTAssertEqual(pos.status, .live)
        XCTAssertEqual(playedOffset, 90_000)

        session.playbackFailed()
        XCTAssertEqual(session.tick(schedule: schedule, now: liveTime).status, .playbackFailed)

        session.stop()
        XCTAssertTrue(restored)
        XCTAssertFalse(session.isActive)
    }

    func testChinaJsDelivrMirrorsAndProgressiveSearchContracts() async {
        // Home & HITS must race fast China jsDelivr mirrors at 0ms alongside GitHub raw/API.
        let homeMirrors = PublicHomeRepository.homeMirrorEndpoints
        XCTAssertGreaterThanOrEqual(homeMirrors.count, 4)
        XCTAssertTrue(homeMirrors[0].url.hasPrefix("https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/"))
        XCTAssertEqual(homeMirrors[0].staggerMs, 0)
        XCTAssertTrue(homeMirrors[1].url.hasPrefix("https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/"))
        XCTAssertEqual(homeMirrors[1].staggerMs, 0)

        let hitsMirrors = HitsScheduleRepository.hitsMirrorEndpoints(for: "latest.json")
        XCTAssertGreaterThanOrEqual(hitsMirrors.count, 4)
        XCTAssertTrue(hitsMirrors[0].url.contains("cdn.jsdelivr.net"))
        XCTAssertEqual(hitsMirrors[0].staggerMs, 0)

        // Audius search budget strictly capped <= 1.8s so overseas stalls never hold up China Search.
        XCTAssertLessThanOrEqual(NetworkTimeoutBudget.audiusSearch.totalMillis, 1_800)

        // Progressive searchStreaming handles empty query cleanly without hanging.
        var emitted: [[CatalogTrack]] = []
        for await batch in PublicSearchRepository.shared.searchStreaming(query: "   ", debounceMs: 0) {
            emitted.append(batch)
        }
        XCTAssertEqual(emitted.count, 1)
        XCTAssertTrue(emitted[0].isEmpty)
    }

    func testDirectChinaProviderParsersAndNetEaseFreeTrialRejection() throws {
        // 1. NetEase direct enhance/player/url: accept full track, reject 30s VIP freeTrialInfo snippet!
        let netEaseFull = """
        {"code":200,"data":[{"id":65528,"code":200,"url":"http://m701.music.126.net/2026/ten-years.mp3","freeTrialInfo":null}]}
        """.data(using: .utf8)!
        XCTAssertEqual(parseNetEaseDirectStreamURL(data: netEaseFull), "http://m701.music.126.net/2026/ten-years.mp3")

        let netEaseVipTrial = """
        {"code":200,"data":[{"id":186016,"code":200,"url":"http://m701.music.126.net/trial.mp3","freeTrialInfo":{"start":0,"end":30}}]}
        """.data(using: .utf8)!
        XCTAssertNil(parseNetEaseDirectStreamURL(data: netEaseVipTrial), "30s VIP freeTrialInfo snippet MUST be rejected")

        // 2. Kuwo CSRF token, search, and playUrl
        XCTAssertEqual(parseKuwoToken(fromSetCookie: "Path=/; kw_token=ABC123XYZ; HttpOnly"), "ABC123XYZ")
        let kuwoSearch = """
        {"data":{"list":[{"rid":324244,"name":"十年","artist":"陈奕迅","album":"黑白灰","duration":205,"pic":"http://img1.kuwo.cn/star/albumcover/{size}/12.jpg"}]}}
        """.data(using: .utf8)!
        let kuwoTracks = parseKuwoDirectSearchTracks(data: kuwoSearch)
        XCTAssertEqual(kuwoTracks.count, 1)
        XCTAssertEqual(kuwoTracks[0].id, "324244")
        XCTAssertEqual(kuwoTracks[0].coverUrl, "https://img1.kuwo.cn/star/albumcover/500/12.jpg")
        let kuwoPlay = #"{"code":200,"data":{"url":"http://sycdn.kuwo.cn/audio/324244.mp3"}}"#.data(using: .utf8)!
        XCTAssertEqual(parseKuwoDirectPlayURL(data: kuwoPlay), "http://sycdn.kuwo.cn/audio/324244.mp3")

        // 3. Migu PC array search, legacy search, and cms_audio_play
        let miguPC = """
        [{"copyrightId":"60054701923","songName":"十年","singerName":"陈奕迅","albumName":"黑白灰","duration":"03:25","img3":"/data/cover/10.jpg"}]
        """.data(using: .utf8)!
        let miguTracks = parseMiguDirectSearchTracks(data: miguPC)
        XCTAssertEqual(miguTracks.count, 1)
        XCTAssertEqual(miguTracks[0].durationMs, 205_000)
        XCTAssertEqual(miguTracks[0].coverUrl, "https://d.musicapp.migu.cn/data/cover/10.jpg")
        let miguPlay = #"{"data":{"playUrl":"http://freetyst.nf.migu.cn/public/10.mp3"}}"#.data(using: .utf8)!
        XCTAssertEqual(parseMiguDirectPlayURL(data: miguPlay), "http://freetyst.nf.migu.cn/public/10.mp3")

        // 4. Kugou song_search_v2 and getSongInfo playInfo
        let kugouSearch = """
        {"data":{"lists":[{"FileHash":"HASH123","SongName":"十年","SingerName":"陈奕迅","AlbumName":"黑白灰","Duration":205,"Image":"http://imge.kugou.com/stdmusic/{size}/a.jpg"}]}}
        """.data(using: .utf8)!
        let kugouTracks = parseKugouDirectSearchTracks(data: kugouSearch)
        XCTAssertEqual(kugouTracks.count, 1)
        XCTAssertEqual(kugouTracks[0].id, "HASH123")
        XCTAssertEqual(kugouTracks[0].coverUrl, "https://imge.kugou.com/stdmusic/400/a.jpg")
        let kugouPlay = #"{"url":"https://fs.open.kugou.com/song.mp3"}"#.data(using: .utf8)!
        XCTAssertEqual(parseKugouDirectPlayURL(data: kugouPlay), "https://fs.open.kugou.com/song.mp3")

        // 5. QQ smartbox_new search and musicu.fcg CgiGetVkey
        let qqSearch = """
        {"data":{"song":{"itemlist":[{"mid":"0042QMDR1VzSsx","name":"十年","singer":"陈奕迅","albumname":"黑白灰","album_mid":"001abc","interval":205}]}}}
        """.data(using: .utf8)!
        let qqTracks = parseQQDirectSearchTracks(data: qqSearch)
        XCTAssertEqual(qqTracks.count, 1)
        XCTAssertEqual(qqTracks[0].id, "0042QMDR1VzSsx")
        XCTAssertEqual(qqTracks[0].coverUrl, "https://y.gtimg.cn/music/photo_new/T002R500x500M000001abc.jpg")
        let qqPlay = #"{"req_0":{"data":{"midurlinfo":[{"purl":"C4000042QMDR1VzSsx.m4a?vkey=XYZ"}]}}}"#.data(using: .utf8)!
        XCTAssertEqual(parseQQDirectPlayURL(data: qqPlay), "http://ws.stream.qqmusic.qq.com/C4000042QMDR1VzSsx.m4a?vkey=XYZ")

        // 6. Media stream URL validation permits public HTTP/HTTPS CDNs and rejects loopback/private hosts
        XCTAssertTrue(isPublicMediaStreamURL("http://sycdn.kuwo.cn/a.mp3"))
        XCTAssertTrue(isPublicMediaStreamURL("https://freetyst.nf.migu.cn/a.mp3"))
        XCTAssertFalse(isPublicMediaStreamURL("http://127.0.0.1/a.mp3"))
        XCTAssertFalse(isPublicMediaStreamURL("http://192.168.1.5/a.mp3"))
        XCTAssertFalse(isPublicMediaStreamURL("http://localhost/a.mp3"))
    }

    func testSpeculative300msCrossPlatformRaceBehavior() async {
        // Case 1: Fast pinned hit (< delay) wins immediately and NEVER starts speculative fallback.
        let speculativeCalledFast = OnlineTestFlag()
        let fastWinner = await OnlinePlaybackResolver.racePinnedAndSpeculative(
            delayMs: 120,
            pinned: {
                try? await Task.sleep(nanoseconds: 15_000_000)
                return "pinned-direct"
            },
            speculative: {
                speculativeCalledFast.set()
                return "speculative-fallback"
            }
        )
        XCTAssertEqual(fastWinner, "pinned-direct")
        XCTAssertFalse(speculativeCalledFast.value)

        // Case 2: Fast pinned VIP miss (< delay returning nil) launches speculative IMMEDIATELY without waiting full delay.
        let startMiss = monotonicMillis()
        let missWinner: String? = await OnlinePlaybackResolver.racePinnedAndSpeculative(
            delayMs: 500,
            pinned: {
                try? await Task.sleep(nanoseconds: 15_000_000)
                return nil
            },
            speculative: {
                try? await Task.sleep(nanoseconds: 15_000_000)
                return "kuwo-fallback"
            }
        )
        XCTAssertEqual(missWinner, "kuwo-fallback")
        XCTAssertLessThan(monotonicMillis() - startMiss, 300)

        // Case 3: Stalled pinned (> delay) triggers parallel speculative at delay; fast speculative wins immediately!
        let startStall = monotonicMillis()
        let stallWinner = await OnlinePlaybackResolver.racePinnedAndSpeculative(
            delayMs: 60,
            pinned: {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return "slow-pinned"
            },
            speculative: {
                try? await Task.sleep(nanoseconds: 20_000_000)
                return "migu-fast"
            }
        )
        XCTAssertEqual(stallWinner, "migu-fast")
        XCTAssertLessThan(monotonicMillis() - startStall, 500)
    }

    func testAuditFixesProbe206ErrorSniffProtocolRelativeUrlsRankingAndCredits() async throws {
        // #2: HTTP 206 with Content-Range: bytes 0-127/* (unknown total) or omitted Content-Range MUST NOT reject valid full tracks.
        XCTAssertTrue(OnlinePlaybackResolver.isValidProbedAudioSize(
            status: 206,
            contentRangeHeader: "bytes 0-127/*",
            contentLengthHeader: "128",
            durationMs: 240_000
        ))
        XCTAssertTrue(OnlinePlaybackResolver.isValidProbedAudioSize(
            status: 206,
            contentRangeHeader: nil,
            contentLengthHeader: "128",
            durationMs: 240_000
        ))
        // Short 30s VIP preview clip IS rejected when full total size is known.
        XCTAssertFalse(OnlinePlaybackResolver.isValidProbedAudioSize(
            status: 206,
            contentRangeHeader: "bytes 0-127/480000",
            contentLengthHeader: "128",
            durationMs: 240_000
        ))
        // #2: HTML / JSON error pages disguised as application/octet-stream are caught by 16-byte sniff.
        XCTAssertTrue(OnlinePlaybackResolver.isLikelyErrorBodyPayload(Array("<!DOCTYPE html>".utf8)))
        XCTAssertTrue(OnlinePlaybackResolver.isLikelyErrorBodyPayload(Array(#"{"code":403,"msg":"denied"}"#.utf8)))
        XCTAssertFalse(OnlinePlaybackResolver.isLikelyErrorBodyPayload([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x54, 0x49, 0x54, 0x32, 0x00, 0x00]))

        // #7: Protocol-relative //... URLs and QQ HTTP SIP fallback.
        XCTAssertEqual(normalizeOnlineMediaURL("//p1.music.126.net/cover.jpg"), "https://p1.music.126.net/cover.jpg")
        XCTAssertEqual(normalizeAudioStreamURL("//freetyst.nf.migu.cn/song.mp3"), "https://freetyst.nf.migu.cn/song.mp3")
        let qqHttpSip = #"{"req_0":{"data":{"sip":["http://isure.stream.qqmusic.qq.com/"],"midurlinfo":[{"purl":"M500abc.mp3?vkey=1"}]}}}"#.data(using: .utf8)!
        XCTAssertEqual(parseQQDirectPlayURL(data: qqHttpSip), "http://isure.stream.qqmusic.qq.com/M500abc.mp3?vkey=1")

        // #8: Cross-platform ranking strictly rejects wrong artists & Live/DJ/Remix mismatches.
        let requested = CatalogTrack(id: "netease:65528", title: "十年", artist: "陈奕迅", album: "黑白灰", durationMs: 205_000, provider: "netease", providerTrackId: "65528")
        XCTAssertNotNil(OnlinePlaybackResolver.scorePlaybackCandidate(
            requested: requested, candidateTitle: "十年", candidateArtist: "陈奕迅", candidateDurationMs: 205_000, candidateProvider: "kuwo"
        ))
        XCTAssertNil(OnlinePlaybackResolver.scorePlaybackCandidate(
            requested: requested, candidateTitle: "十年", candidateArtist: "无关歌手", candidateDurationMs: 205_000, candidateProvider: "kuwo"
        ), "Unrelated artist must NEVER pass playback candidate ranking")
        XCTAssertNil(OnlinePlaybackResolver.scorePlaybackCandidate(
            requested: requested, candidateTitle: "十年 (Live)", candidateArtist: "陈奕迅", candidateDurationMs: 205_000, candidateProvider: "kuwo"
        ), "Live/DJ/Remix mismatch must be rejected when studio version requested")
        XCTAssertNil(OnlinePlaybackResolver.scorePlaybackCandidate(
            requested: requested, candidateTitle: "十年 (DJ版)", candidateArtist: "陈奕迅", candidateDurationMs: 205_000, candidateProvider: "kuwo"
        ))

        // #11: GDStudio lyric parser strips NetEase JSON credit lines & PublicSearch QQ/NetEase improvements.
        let gdJsonCreditLyric = """
        {"lyric":"{\\"t\\":0,\\"c\\":[{\\"tx\\":\\"作词: 林夕\\"}]}\\n[00:01.00]如果那两个字没有颤抖","tlyric":""}
        """.data(using: .utf8)!
        let parsedGD = parseGDStudioLyricResponse(data: gdJsonCreditLyric)
        XCTAssertEqual(parsedGD.lines.count, 1)
        XCTAssertEqual(parsedGD.lines[0].text, "如果那两个字没有颤抖")

        let qqSearchRaw = #"{"code":0,"data":{"song":{"itemlist":[{"mid":"001OyHbk2MSIi4","name":"十年","singer":"陈奕迅","albumname":"黑白灰","album_mid":"001abc","interval":205}]}}}"#.data(using: .utf8)!
        let qqParsed = parsePublicSearchResponse(source: .qq, status: 200, data: qqSearchRaw)
        XCTAssertEqual(qqParsed.tracks.first?.album, "黑白灰")
        XCTAssertEqual(qqParsed.tracks.first?.durationMs, 205_000)
        XCTAssertEqual(qqParsed.tracks.first?.artworkUri, "https://y.gtimg.cn/music/photo_new/T002R500x500M000001abc.jpg")

        // #5: LX script queueing lx.request inside a Promise microtask must NOT be popped/discarded.
        let microtaskScript = """
        /**
         * @name 微任务测试源
         */
        const { EVENT_NAMES, on, send, request } = globalThis.lx;
        on(EVENT_NAMES.request, ({ info }) => {
          return Promise.resolve().then(() => new Promise((resolve, reject) => {
            request('https://api.example.com/micro?id=' + info.musicInfo.id, { method: 'GET' }, (err, resp, body) => {
              if (err) return reject(err);
              resolve(JSON.parse(body).url);
            });
          }));
        });
        send(EVENT_NAMES.inited, {
          status: true,
          sources: { wy: { type: 'music', actions: ['musicUrl'], qualitys: ['320k'] } }
        });
        """
        let microURL = try await LxSourceEngine.resolve(
            script: microtaskScript,
            sourceKey: "wy",
            track: requested,
            trackId: "65528",
            quality: .high320,
            transport: { _ in
                LxHttpResponse(statusCode: 200, body: #"{"url":"https://cdn.example.com/micro.mp3"}"#)
            }
        )
        XCTAssertEqual(microURL, "https://cdn.example.com/micro.mp3")
    }

    func testNetEaseQrLoginCookieExtractionVipPriorityAndStrictTrialRejection() throws {
        // 1. Desktop-parity type=3 POST body (never type=1, no query duplication), QR key & all 4 poll states (800/801/802/803).
        XCTAssertEqual(NetEaseAccountService.qrChallengeFormBody, "type=3")
        XCTAssertEqual(NetEaseAccountService.qrPollFormBody(key: "abc-key"), "key=abc-key&type=3")
        XCTAssertFalse(NetEaseAccountService.qrUnikeyEndpoint.contains("?"))
        XCTAssertFalse(NetEaseAccountService.qrPollEndpoint.contains("?"))

        let unikeyJSON = #"{"code":200,"unikey":"abc-qr-key-123"}"#.data(using: .utf8)!
        XCTAssertEqual(parseNetEaseQrKeyResponse(data: unikeyJSON), "abc-qr-key-123")

        XCTAssertEqual(parseNetEaseQrPollResponse(data: #"{"code":800}"#.data(using: .utf8)!).state, .expired)
        XCTAssertEqual(parseNetEaseQrPollResponse(data: #"{"code":801}"#.data(using: .utf8)!).state, .waitingForScan)
        let poll802 = parseNetEaseQrPollResponse(
            data: #"{"code":802,"nickname":"PrismScanner","avatarUrl":"http://p1.music.126.net/scan.jpg"}"#.data(using: .utf8)!
        )
        XCTAssertEqual(poll802.state, .scanned)
        XCTAssertEqual(poll802.nickname, "PrismScanner")
        XCTAssertEqual(poll802.avatarUrl, "https://p1.music.126.net/scan.jpg")

        // Anonymous visitor MUSIC_A alone (without MUSIC_U) must NOT authenticate a user session.
        XCTAssertNil(extractNetEaseCookies(from: ["MUSIC_A=guest_visitor_only; __csrf=abc"]))

        // Extracts MUSIC_U & __csrf cleanly from BOTH JSON cookie field AND multi-cookie Set-Cookie headers with Expires commas.
        let poll803Data = #"{"code":803,"cookie":"MUSIC_U=token_vip_0123456789abcdef; Max-Age=2592000; Expires=Wed, 21 Oct 2026 07:28:00 GMT; Path=/; __csrf=csrf999; HttpOnly"}"#.data(using: .utf8)!
        let poll803 = parseNetEaseQrPollResponse(
            data: poll803Data,
            setCookieHeaders: ["NMTID=nm123; Expires=Thu, 01 Jan 2030 00:00:00 GMT; Path=/, MUSIC_A=anon_abc; Path=/"]
        )
        XCTAssertEqual(poll803.state, .authenticated)
        XCTAssertEqual(poll803.cookieHeader, "MUSIC_U=token_vip_0123456789abcdef; MUSIC_A=anon_abc; __csrf=csrf999; NMTID=nm123")

        // Set-Cookie-only 803 (when JSON body omits "cookie") also succeeds.
        let poll803HeaderOnly = parseNetEaseQrPollResponse(
            data: #"{"code":803}"#.data(using: .utf8)!,
            setCookieHeaders: ["MUSIC_U=header_only_token; Path=/; HttpOnly", "__csrf=hdr_csrf; Path=/"]
        )
        XCTAssertEqual(poll803HeaderOnly.state, .authenticated)
        XCTAssertEqual(poll803HeaderOnly.cookieHeader, "MUSIC_U=header_only_token; __csrf=hdr_csrf")

        // Bare MUSIC_U token paste is automatically wrapped cleanly.
        XCTAssertEqual(
            extractNetEaseCookies(from: ["0123456789abcdef0123456789abcdef"]),
            "MUSIC_U=0123456789abcdef0123456789abcdef"
        )

        // Token refresh merge puts refreshed MUSIC_U LAST (overwriting expired cookie) and returns nil when no refreshed MUSIC_U arrived.
        XCTAssertEqual(
            mergeRefreshedNetEaseCookies(
                existing: "MUSIC_U=old_expired_token; __csrf=oldcsrf",
                setCookies: ["MUSIC_U=fresh_vip_token; Path=/; HttpOnly"]
            ),
            "MUSIC_U=fresh_vip_token; __csrf=oldcsrf"
        )
        XCTAssertNil(
            mergeRefreshedNetEaseCookies(
                existing: "MUSIC_U=old_expired_token; __csrf=oldcsrf",
                setCookies: []
            )
        )

        // 2. Account profile VIP detection (vipType > 0 -> isVip == true).
        let vipAccountData = """
        {"code":200,"account":{"id":987654,"vipType":11},"profile":{"userId":987654,"nickname":"PrismVIP","avatarUrl":"http://p1.music.126.net/avatar.jpg","vipType":11}}
        """.data(using: .utf8)!
        let vipProfile = parseNetEaseAccountProfile(data: vipAccountData)
        XCTAssertEqual(vipProfile?.userId, "987654")
        XCTAssertEqual(vipProfile?.nickname, "PrismVIP")
        XCTAssertEqual(vipProfile?.avatarUrl, "https://p1.music.126.net/avatar.jpg")
        XCTAssertTrue(vipProfile?.isVip == true)

        let freeAccountData = """
        {"code":200,"account":{"id":112233,"vipType":0},"profile":{"userId":112233,"nickname":"FreeUser","vipType":0}}
        """.data(using: .utf8)!
        XCTAssertFalse(parseNetEaseAccountProfile(data: freeAccountData)?.isVip == true)

        // 3. VIP search priority ordering & 600ms preference window.
        let kuwoTrack = CatalogTrack(id: "kuwo:1", title: "十年", artist: "陈奕迅", provider: "kuwo", providerTrackId: "1")
        let netEaseTrack = CatalogTrack(id: "netease:65528", title: "十年", artist: "陈奕迅", provider: "netease", providerTrackId: "65528")
        XCTAssertEqual(prioritizeSearchTracks([kuwoTrack, netEaseTrack], preferNetEaseVip: true).first?.id, "netease:65528")
        XCTAssertEqual(prioritizeSearchTracks([kuwoTrack, netEaseTrack], preferNetEaseVip: false).first?.id, "kuwo:1")
        XCTAssertEqual(OnlinePlaybackResolver.vipPreferenceDelayMs, 600)

        // 4. Strict 30s trial clip rejection: time <= 45_000 on >= 90_000ms song, time <= 35_000 on unknown duration (0),
        // AND < 520KB probe check on both >= 90s and durationMs == 0 while allowing explicit 40s interludes.
        let shortTrialNoFlag = """
        {"code":200,"data":[{"id":186016,"code":200,"time":30000,"url":"https://m701.music.126.net/30s.mp3","freeTrialInfo":null}]}
        """.data(using: .utf8)!
        XCTAssertNil(
            parseNetEaseDirectStreamURL(data: shortTrialNoFlag, expectedDurationMs: 240_000),
            "30s trial clip (time=30000 on 240s track) must be rejected even when freeTrialInfo is null"
        )
        XCTAssertNil(
            parseNetEaseDirectStreamURL(data: shortTrialNoFlag, expectedDurationMs: 0),
            "30s trial clip (time=30000 on unknown-duration track) must also be rejected"
        )
        XCTAssertTrue(isNetEaseTrialClipResponse(data: shortTrialNoFlag, expectedDurationMs: 0))
        XCTAssertFalse(
            OnlinePlaybackResolver.isValidProbedAudioSize(
                status: 206,
                contentRangeHeader: "bytes 0-127/480000",
                contentLengthHeader: "128",
                durationMs: 100_000
            ),
            "Classic ~480KB (< 520KB) 30s trial clip on a >= 90s track must be rejected"
        )
        XCTAssertFalse(
            OnlinePlaybackResolver.isValidProbedAudioSize(
                status: 206,
                contentRangeHeader: "bytes 0-127/480000",
                contentLengthHeader: "128",
                durationMs: 0
            ),
            "Classic ~480KB (< 520KB) 30s trial clip on unknown-duration GDStudio/QQ track must be rejected"
        )
        XCTAssertTrue(
            OnlinePlaybackResolver.isValidProbedAudioSize(
                status: 206,
                contentRangeHeader: "bytes 0-127/320000",
                contentLengthHeader: "128",
                durationMs: 40_000
            ),
            "Explicit 40s interlude (320KB >= 40*4000B) must still be allowed"
        )
        XCTAssertTrue(
            OnlinePlaybackResolver.isValidProbedAudioSize(
                status: 206,
                contentRangeHeader: "bytes 0-127/3800000",
                contentLengthHeader: "128",
                durationMs: 240_000
            )
        )

        // 5. Fast search timeouts (China <= 2.0s, Audius <= 1.4s).
        XCTAssertLessThanOrEqual(NetworkTimeoutBudget.publicSearch.totalMillis, 2_000)
        XCTAssertLessThanOrEqual(NetworkTimeoutBudget.audiusSearch.totalMillis, 1_400)
    }

    func testRound8VirtualOnlineDescriptorsCoalescingHomeAndHitsFixes() async throws {
        // 1. Virtual queue URIs (online://resolve/..., online://editorial/...) are treated as unpinned (trackId == nil)
        // while preserving track.provider & producing identical cache keys between pre-queue and virtual-queue states.
        let editorialTrack = CatalogTrack(
            id: "editorial:ch:0",
            title: "Night Drive",
            artist: "Synth Artist",
            playbackUri: "online://editorial/editorial%3Ach%3A0",
            provider: nil,
            providerTrackId: nil
        )
        let editorialDesc = OnlinePlaybackResolver.extractDescriptor(for: editorialTrack)
        XCTAssertEqual(editorialDesc.provider, "online")
        XCTAssertNil(editorialDesc.trackId)

        let preQueueWithProvider = CatalogTrack(
            id: "rec:42",
            title: "晴天",
            artist: "周杰伦",
            playbackUri: nil,
            provider: "netease",
            providerTrackId: nil
        )
        let virtualResolveWithProvider = CatalogTrack(
            id: "rec:42",
            title: "晴天",
            artist: "周杰伦",
            playbackUri: "online://resolve/rec%3A42",
            provider: "netease",
            providerTrackId: nil
        )
        let resolveDesc = OnlinePlaybackResolver.extractDescriptor(for: virtualResolveWithProvider)
        XCTAssertEqual(resolveDesc.provider, "netease")
        XCTAssertNil(resolveDesc.trackId)
        XCTAssertEqual(
            OnlinePlaybackResolver.resolutionCacheKey(for: preQueueWithProvider, quality: .high320),
            OnlinePlaybackResolver.resolutionCacheKey(for: virtualResolveWithProvider, quality: .high320),
            "Prefetch and virtual-queue playback MUST share identical cache keys"
        )

        // Real pinned online:// descriptor decodes percent-encoded special characters cleanly once.
        let encodedTrack = CatalogTrack(
            id: "qq:a/b?c#d",
            title: "Special",
            artist: "Singer",
            playbackUri: "online://qq/a%2Fb%3Fc%23d",
            provider: "qq",
            providerTrackId: "a/b?c#d"
        )
        let encodedDesc = OnlinePlaybackResolver.extractDescriptor(for: encodedTrack)
        XCTAssertEqual(encodedDesc.provider, "qq")
        XCTAssertEqual(encodedDesc.trackId, "a/b?c#d")

        // 2. PublicHome & HITS percent-encode special characters in providerTrackId, support numeric IDs,
        // upgrade http:// HITS covers, emit online://editorial/... when provider_track_id is missing, and use en_US_POSIX dates.
        let specialHomeRaw = """
        {
          "schemaVersion": 2,
          "editionDate": "2026-12-21",
          "topPlaylist": {
            "id": "trending",
            "title": "Trends",
            "tracks": [
              {"title": "Track A", "artist": "Artist A", "audioProvider": "qq", "providerTrackId": "id/1?x=2#3"},
              {"title": "Track B", "artist": "Artist B", "audioProvider": "netease", "providerTrackId": 65528}
            ]
          },
          "sections": [
            {
              "id": "ch-1",
              "title": "Channel 1",
              "tracks": [
                {"title": "Same Song", "artist": "Same Artist"},
                {"title": "Same Song", "artist": "Same Artist", "audioProvider": "netease", "providerTrackId": "998877", "coverUrl": "https://p1.music.126.net/rich.jpg"}
              ]
            }
          ]
        }
        """
        let specialFeed = try parsePublicHome(raw: specialHomeRaw, language: "zh-Hans")
        XCTAssertEqual(specialFeed.trending?.tracks[0].playbackUri, "online://qq/id%2F1%3Fx%3D2%233")
        XCTAssertEqual(specialFeed.trending?.tracks[1].playbackUri, "online://netease/65528")
        XCTAssertEqual(specialFeed.trending?.tracks[1].providerTrackId, "65528")

        // Home recommendations & distinctRails prefer pinned provider+cover duplicate over unpinned editorial duplicate.
        let recs = mixHomeRecommendations(feed: specialFeed, library: CatalogSnapshot(), history: [], online: true, limit: 7)
        let sameSongRec = recs.tracks.first(where: { $0.title == "Same Song" })
        XCTAssertEqual(sameSongRec?.provider, "netease")
        XCTAssertEqual(sameSongRec?.providerTrackId, "998877")
        XCTAssertEqual(sameSongRec?.artworkUri, "https://p1.music.126.net/rich.jpg")

        let hitsRaw = """
        {
          "schema_version": 1,
          "edition_date": "2026-12-21",
          "tracks": [
            {
              "station_track_id": "s1",
              "title": "Song 1",
              "artist": "Artist 1",
              "audio_provider": "qq",
              "provider_track_id": "mid/1?k=2",
              "cover_url": "http://y.gtimg.cn/music/cover.jpg",
              "start_at": "2026-12-21T10:00:00Z",
              "end_at": "2026-12-21T10:04:00Z",
              "duration_ms": 240000
            },
            {
              "station_track_id": "s2",
              "title": "Editorial Slot",
              "artist": "Artist 2",
              "audio_provider": "HITS",
              "cover_url": "//p1.music.126.net/c2.jpg",
              "start_at": "2026-12-21T10:04:00Z",
              "end_at": "2026-12-21T10:08:00Z",
              "duration_ms": 240000
            }
          ]
        }
        """
        let hitsSchedule = try parseHitsSchedule(raw: hitsRaw)
        XCTAssertEqual(hitsSchedule.programs.count, 2)
        XCTAssertEqual(hitsSchedule.programs[0].audioUrl, "online://qq/mid%2F1%3Fk%3D2")
        XCTAssertEqual(hitsSchedule.programs[0].coverUrl, "https://y.gtimg.cn/music/cover.jpg")
        XCTAssertEqual(hitsSchedule.programs[1].audioUrl, "online://editorial/s2")
        XCTAssertEqual(hitsSchedule.programs[1].coverUrl, "https://p1.music.126.net/c2.jpg")

        let fixedDate = Date(timeIntervalSince1970: 1_766_275_200) // 2025-12-21T00:00:00Z
        XCTAssertEqual(utcDateString(for: fixedDate), "2025-12-21")
        XCTAssertEqual(shanghaiDateString(for: fixedDate), "2025-12-21")

        // 3. Overseas circuit-breaker host coverage & <= 4.5s overseas lyrics budget.
        XCTAssertTrue(isSlowOverseasHost("r2.theaudiodb.com"))
        XCTAssertTrue(isSlowOverseasHost("www.theaudiodb.com"))
        XCTAssertTrue(isSlowOverseasHost("api.amll.dev"))
        XCTAssertTrue(isSlowOverseasHost("lrclib.net"))
        XCTAssertLessThanOrEqual(NetworkTimeoutBudget.overseasLyrics.totalMillis, 4_500)

        // 4. InFlightRequestCoalescer deduplicates concurrent prefetch + foreground resolve into 1 execution,
        // and cancelling one waiter returns nil immediately without cancelling the other waiter.
        let coalescer = InFlightRequestCoalescer<String, String>()
        let executions = OnlineTestCounter()
        async let first = coalescer.run(key: "netease:65528:320k") {
            executions.increment()
            try? await Task.sleep(nanoseconds: 80_000_000)
            return "https://cdn.example.com/65528.mp3"
        }
        try? await Task.sleep(nanoseconds: 15_000_000)
        let second = await coalescer.run(key: "netease:65528:320k") {
            executions.increment()
            return "https://cdn.example.com/duplicate.mp3"
        }
        let firstVal = await first
        XCTAssertEqual(executions.value, 1, "Concurrent prefetch + playback must coalesce to a single network resolution")
        XCTAssertEqual(firstVal, "https://cdn.example.com/65528.mp3")
        XCTAssertEqual(second, "https://cdn.example.com/65528.mp3")

        // Individual caller cancellation returns immediately while surviving waiter still gets the result.
        let surviving = Task {
            await coalescer.run(key: "netease:999:320k") {
                try? await Task.sleep(nanoseconds: 120_000_000)
                return "https://cdn.example.com/999.mp3"
            }
        }
        try? await Task.sleep(nanoseconds: 15_000_000)
        let cancelledCaller = Task {
            await coalescer.run(key: "netease:999:320k") {
                return "unused"
            }
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
        let cancelStart = monotonicMillis()
        cancelledCaller.cancel()
        let cancelledVal = await cancelledCaller.value
        XCTAssertNil(cancelledVal)
        XCTAssertLessThan(monotonicMillis() - cancelStart, 80)
        let survivingVal = await surviving.value
        XCTAssertEqual(survivingVal, "https://cdn.example.com/999.mp3")
    }

    func testRound9OverseasRadioTrialGuardQQBatchedAndGDStudioSplitThrottling() async {
        // 1. Slow overseas hosts & media URL detection (Audius, GitHub Pages, Raw GitHub).
        XCTAssertTrue(isSlowOverseasHost("api.audius.co"))
        XCTAssertTrue(isSlowOverseasHost("discoveryprovider.audius.co"))
        XCTAssertTrue(isSlowOverseasHost("2755337087.github.io"))
        XCTAssertTrue(isSlowOverseasHost("raw.githubusercontent.com"))
        XCTAssertTrue(OnlinePlaybackResolver.isSlowOverseasMediaURL("https://api.audius.co/v1/tracks/abc123/stream"))
        XCTAssertFalse(OnlinePlaybackResolver.isSlowOverseasMediaURL("https://m801.music.126.net/song.mp3"))
        XCTAssertFalse(OnlinePlaybackResolver.isSlowOverseasMediaURL("http://ws.stream.qqmusic.qq.com/M500abc.mp3"))

        // 2. Slow overseas circuit breaker opens for 180s on first transient failure.
        let clock = OnlineTestClock(initial: 10_000)
        let breaker = HostCircuitBreaker(clock: { clock.now })
        await breaker.recordTransientFailure(host: "api.audius.co")
        let degradedAt179s: Bool = await {
            clock.advance(by: 179_000)
            return await breaker.isDegraded(host: "api.audius.co")
        }()
        XCTAssertTrue(degradedAt179s)
        clock.advance(by: 2_000)
        let degradedAt181s = await breaker.isDegraded(host: "api.audius.co")
        XCTAssertFalse(degradedAt181s)

        // 3. OnlinePlaybackResolver.radioCatalogTrack strictly extracts real pinned provider IDs and never leaks editorial/audius IDs.
        let window = HitsWindow(start: Date(), end: Date().addingTimeInterval(240))
        let pinnedProg = HitsProgram(
            id: "prog-1",
            title: "十年",
            artist: "陈奕迅",
            album: "黑白灰",
            provider: "netease",
            audioUrl: "online://netease/65528",
            coverUrl: "https://p1.music.126.net/c1.jpg",
            window: window,
            durationMs: 205_000
        )
        let pinnedTrack = OnlinePlaybackResolver.radioCatalogTrack(for: pinnedProg)
        XCTAssertEqual(pinnedTrack.provider, "netease")
        XCTAssertEqual(pinnedTrack.providerTrackId, "65528")

        let editorialProg = HitsProgram(
            id: "prog-2",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            provider: "editorial",
            audioUrl: "online://editorial/station_track_999",
            coverUrl: nil,
            window: window,
            durationMs: 269_000
        )
        let editorialTrack = OnlinePlaybackResolver.radioCatalogTrack(for: editorialProg)
        XCTAssertNil(editorialTrack.provider)
        XCTAssertNil(editorialTrack.providerTrackId, "Editorial placeholder ID must NEVER leak into providerTrackId")

        let audiusProg = HitsProgram(
            id: "prog-3",
            title: "Blinding Lights",
            artist: "The Weeknd",
            album: "After Hours",
            provider: "audius",
            audioUrl: "https://api.audius.co/v1/tracks/xyz/stream",
            coverUrl: nil,
            window: window,
            durationMs: 200_000
        )
        let audiusTrack = OnlinePlaybackResolver.radioCatalogTrack(for: audiusProg, ignoreDirectURL: true)
        XCTAssertNil(audiusTrack.playbackUri)
        XCTAssertNil(audiusTrack.providerTrackId)

        // 4. 320k 30s VIP trial guard (8,500 B/s floor for tracks >= 90s; 4,000 B/s preserved for explicit < 90s interludes).
        XCTAssertFalse(
            OnlinePlaybackResolver.isValidProbedAudioSize(
                status: 206,
                contentRangeHeader: "bytes 0-127/1200000",
                contentLengthHeader: "128",
                durationMs: 240_000
            ),
            "1.2 MB 320k 30s VIP trial on a 4-minute song must be rejected"
        )
        XCTAssertTrue(
            OnlinePlaybackResolver.isValidProbedAudioSize(
                status: 206,
                contentRangeHeader: "bytes 0-127/3840000",
                contentLengthHeader: "128",
                durationMs: 240_000
            )
        )
        XCTAssertTrue(
            OnlinePlaybackResolver.isValidProbedAudioSize(
                status: 206,
                contentRangeHeader: "bytes 0-127/320000",
                contentLengthHeader: "128",
                durationMs: 40_000
            ),
            "Explicit short 40s interlude with 320 KB should still pass"
        )

        // 5. GDStudio URL parser rejects 30s VIP trials via br (kbps) & size (KB) and accepts full tracks / FLAC.
        let gdTrial = #"{"url":"https://m801.music.126.net/trial.mp3","br":320,"size":1200}"#.data(using: .utf8)!
        XCTAssertNil(parseGDStudioURLResponse(data: gdTrial, expectedDurationMs: 240_000))
        let gdFull = #"{"url":"https://m801.music.126.net/full.mp3","br":320,"size":9600}"#.data(using: .utf8)!
        XCTAssertEqual(parseGDStudioURLResponse(data: gdFull, expectedDurationMs: 240_000), "https://m801.music.126.net/full.mp3")
        let gdFlac = #"{"url":"https://m801.music.126.net/lossless.flac","br":999,"size":55000}"#.data(using: .utf8)!
        XCTAssertEqual(parseGDStudioURLResponse(data: gdFlac, expectedDurationMs: 240_000), "https://m801.music.126.net/lossless.flac")

        // 6. GDStudioClient isolates playback vs background 429 cooldowns.
        let gd = GDStudioClient()
        await gd.clearThrottles()
        await gd.recordThrottle(lane: .background, cooldownMs: 15_000)
        let bgThrottled = await gd.isBackgroundThrottled()
        let bgDeferred = await gd.isDeferred(types: "lyric", source: "netease", lane: .background)
        let pbDeferred = await gd.isDeferred(types: "url", source: "netease", lane: .playback)
        XCTAssertTrue(bgThrottled)
        XCTAssertTrue(bgDeferred)
        XCTAssertFalse(pbDeferred, "Background lyric 429 must NEVER block foreground playback lane")

        // 7. QQ shc6 JSONP + media_mid extraction and batched POST musicu.fcg req_0..req_4 parser.
        let qqJsonp = """
        callback({"code":0,"data":{"song":{"list":[{"mid":"001SongMid123","name":"晴天","singer":[{"name":"周杰伦"}],"album":{"name":"叶惠美","mid":"002AlbMid"},"file":{"media_mid":"003MediaMid456"},"interval":269}]}}})
        """.data(using: .utf8)!
        let parsedQQ = parseQQDirectSearchTracks(data: qqJsonp)
        XCTAssertEqual(parsedQQ.count, 1)
        XCTAssertEqual(parsedQQ[0].id, "001SongMid123")
        XCTAssertEqual(parsedQQ[0].mediaMid, "003MediaMid456")
        XCTAssertEqual(parsedQQ[0].album, "叶惠美")

        let qqBatched = """
        {"req_0":{"data":{"midurlinfo":[{"purl":""}]}},"req_1":{"data":{"sip":["https://ws.stream.qqmusic.qq.com/"],"midurlinfo":[{"purl":"M800003MediaMid456.mp3?vkey=ABC"}]}}}
        """.data(using: .utf8)!
        XCTAssertEqual(parseQQDirectPlayURL(data: qqBatched), "https://ws.stream.qqmusic.qq.com/M800003MediaMid456.mp3?vkey=ABC")
    }

    func testRound10AppleMusicProviderContractAndRadioExclusion() async {
        // 1. Canonical Apple Music provider normalization never collapses to "online".
        XCTAssertEqual(normalizeOnlineProvider("apple_music"), AppleMusicProviderID)
        XCTAssertEqual(normalizeOnlineProvider("applemusic"), AppleMusicProviderID)
        XCTAssertEqual(normalizeOnlineProvider("Apple Music"), AppleMusicProviderID)
        XCTAssertEqual(normalizeOnlineProvider("itunes"), AppleMusicProviderID)

        // 2. Resolver defaults Apple Music fallback to disabled, toggles cleanly, and short-circuits applemusic:// URIs.
        let resolver = OnlinePlaybackResolver()
        XCTAssertFalse(resolver.isAppleMusicFallbackEnabled())
        resolver.setAppleMusicFallbackEnabledProvider { true }
        XCTAssertTrue(resolver.isAppleMusicFallbackEnabled())
        resolver.setAppleMusicFallbackEnabledProvider { false }
        XCTAssertFalse(resolver.isAppleMusicFallbackEnabled())

        let directAmTrack = CatalogTrack(
            id: "am:1440857781",
            title: "Blinding Lights",
            artist: "The Weeknd",
            album: "After Hours",
            durationMs: 200_040,
            artworkUri: "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/1200x1200bb.jpg",
            playbackUri: PlaybackTrack.appleMusicURI(storeId: "1440857781"),
            provider: AppleMusicProviderID,
            providerTrackId: "1440857781",
            isLocal: false
        )
        let resolved = await resolver.resolve(track: directAmTrack, quality: .high320)
        XCTAssertEqual(resolved?.playbackUrl, "applemusic://track/1440857781")
        XCTAssertEqual(resolved?.provider, AppleMusicProviderID)
    }
}

private final class OnlineTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private final class OnlineTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

private final class OnlineTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    init(initial: Int64) { self.current = initial }
    var now: Int64 { lock.lock(); defer { lock.unlock() }; return current }
    func advance(by delta: Int64) { lock.lock(); current += delta; lock.unlock() }
}
