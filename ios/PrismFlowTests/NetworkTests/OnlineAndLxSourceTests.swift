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
        XCTAssertEqual(parseGDStudioURLResponse(data: urlJSON), "https://m7.music.126.net/song.mp3?a=1&b=2")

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

        // Verify multi-song defaultCheckSamples across all 5 expanded built-in groups & no VIP-locked 186016 on NetEase.
        XCTAssertGreaterThanOrEqual(MusicSourcesStore.builtInDefaults.count, 5)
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
        XCTAssertGreaterThanOrEqual(gdGroups.count, 2)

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
}

private final class OnlineTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64
    init(initial: Int64) { self.current = initial }
    var now: Int64 { lock.lock(); defer { lock.unlock() }; return current }
    func advance(by delta: Int64) { lock.lock(); current += delta; lock.unlock() }
}
