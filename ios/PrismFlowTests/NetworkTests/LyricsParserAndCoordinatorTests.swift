import XCTest
@testable import PrismFlow

final class LyricsParserAndCoordinatorTests: XCTestCase {

    func testLrcAndEnhancedWordTimingParsing() {
        let lrc = """
        [offset:500]
        [00:01.00]<00:01.00>Hel<00:01.40>lo <00:01.80>world
        [00:03.00]Second line
        """
        let lines = parseLrc(lrc)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].startMs, 1_500)
        XCTAssertEqual(lines[0].text, "Hello world")
        XCTAssertTrue(lines[0].hasWordTiming)
        XCTAssertEqual(lines[0].words.count, 3)
        XCTAssertEqual(lines[0].words[0].startMs, 1_500)
        XCTAssertEqual(lines[0].words[2].endMs, 3_500)
    }

    func testYrcAndQrcParsing() {
        let yrc = "[1200,2000](1200,500,0)你(1700,0,0)好"
        let yrcLines = parsePlainYrc(yrc)
        XCTAssertEqual(yrcLines.count, 1)
        XCTAssertTrue(yrcLines.hasWordTiming)
        XCTAssertEqual(yrcLines[0].text, "你好")
        // Zero duration syllable gets 10ms floor
        XCTAssertEqual(yrcLines[0].words[1].endMs, 1_710)

        let qrcXml = #"<QrcInfos><Lyric_1 LyricContent="[1000,1500]光(1000,400)年(1400,500)&#10;[2600,1000]之(2600,300)外(2900,400)" /></QrcInfos>"#
        let qrcLines = parsePlainQrc(qrcXml)
        XCTAssertEqual(qrcLines.count, 2)
        XCTAssertTrue(qrcLines.hasWordTiming)
        XCTAssertEqual(qrcLines[0].text, "光年")
        XCTAssertEqual(qrcLines[1].text, "之外")
    }

    func testAmllTtmlParsingSkipsTranslationsAndRejectsDoctype() {
        XCTAssertEqual(amllMillis("0.115"), 115)
        XCTAssertEqual(amllMillis("1250ms"), 1_250)
        XCTAssertEqual(amllMillis("1:02.345"), 62_345)

        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body dur="3:42.000">
            <div>
              <p begin="00:01.000" end="00:03.000">
                <span begin="00:01.000" end="00:01.500">Long </span><span begin="00:01.500" end="00:02.500">Road</span>
                <span ttm:role="x-translation">漫长之路</span>
                <span ttm:role="background">yeah</span>
              </p>
            </div>
          </body>
        </tt>
        """
        let parsed = parseAmllTtml(ttml)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.durationMs, 222_000)
        XCTAssertEqual(parsed?.lines.count, 1)
        XCTAssertEqual(parsed?.lines[0].text, "Long Road")
        XCTAssertTrue(parsed?.lines[0].hasWordTiming == true)

        let malicious = "<!DOCTYPE foo><tt xmlns=\"http://www.w3.org/ns/ttml\"><body><p begin=\"0s\">x</p></body></tt>"
        XCTAssertNil(parseAmllTtml(malicious))
    }

    func testAutoLyricsEditionDisambiguationNoFalseAmbiguous() throws {
        // Multiple editions/credits of the same primary artist + cover noise must NOT return AMBIGUOUS.
        let key = OnlineLyricKey(title: "Long Road To Hell", artist: nil, album: nil, durationSeconds: 222.0)
        let netEaseSearch: [String: Any] = [
            "code": 200,
            "result": [
                "songs": [
                    [
                        "id": 1001,
                        "name": "Long Road To Hell",
                        "artists": [["name": "Avicii"], ["name": "Audra Mae"]],
                        "album": ["name": "True"],
                        "duration": 222000
                    ],
                    [
                        "id": 1002,
                        "name": "Long Road To Hell",
                        "artists": [["name": "Avicii"]],
                        "album": ["name": "True (Bonus Track Edition)"],
                        "duration": 222500
                    ],
                    [
                        "id": 1003,
                        "name": "Long Road To Hell",
                        "artists": [["name": "Charlie Wang"]],
                        "album": ["name": "Avicii cover"],
                        "duration": 222000
                    ]
                ]
            ]
        ]

        let selected = try parseNetEaseSearchSelections(root: netEaseSearch, key: key)
        XCTAssertFalse(selected.isEmpty)
        XCTAssertFalse(selected.contains("1003"))
        XCTAssertTrue(selected.contains("1001") || selected.contains("1002"))

        // LRCLIB search across solo + collab editions also resolves cleanly without AMBIGUOUS.
        let lrclibArray: [[String: Any]] = [
            [
                "id": 501,
                "trackName": "Long Road To Hell",
                "artistName": "Avicii, Audra Mae",
                "albumName": "True",
                "duration": 222.0,
                "syncedLyrics": "[00:05.00]Oh it's a long road to hell"
            ],
            [
                "id": 502,
                "trackName": "Long Road To Hell",
                "artistName": "Avicii",
                "albumName": "True (JP Edition)",
                "duration": 222.4,
                "syncedLyrics": "[00:05.00]Oh it's a long road to hell"
            ]
        ]
        let lrclibData = try JSONSerialization.data(withJSONObject: lrclibArray)
        let lrclibResult = interpretOfficialLyricSearch(key: key, status: 200, data: lrclibData)
        if case let .found(lines, _, _) = lrclibResult {
            XCTAssertEqual(lines.count, 1)
        } else {
            XCTFail("Expected synced lyrics instead of \(lrclibResult)")
        }
    }

    func testCoordinatorWordTimingBeatsFastLineFallback() async {
        let wordLine = TimedLyric(
            startMs: 1000,
            text: "Hello",
            words: [TimedLyricWord(startMs: 1000, endMs: 1500, text: "Hello")]
        )
        let plainLine = TimedLyric(startMs: 1000, text: "Hello")

        let coordinator = LyricCoordinator(sourceTimeoutMs: 2_000, lineGraceMs: 50)
        let key = OnlineLyricKey(title: "Hello", artist: "Artist", album: nil, durationSeconds: 180)

        let previewFired = LockedFlag()
        let result = await coordinator.raceSources(
            sources: [
                ("fast-line", { _ in .found(lines: [plainLine]) }),
                ("slow-word", { _ in
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    return .found(lines: [wordLine])
                })
            ],
            key: key,
            onProvisionalLines: { _, _, _ in previewFired.set() }
        )

        XCTAssertTrue(previewFired.value)
        if case let .found(lines, _, _) = result {
            XCTAssertTrue(lines.hasWordTiming)
        } else {
            XCTFail("Expected word-timed winner")
        }
    }

    func testLookupRetryNeverMisreportsTimeoutOrThrottledAsNotFound() async {
        XCTAssertEqual(lyricAvailability(for: .timeout), .retryable)
        XCTAssertEqual(lyricAvailability(for: .throttled), .rateLimited)
        XCTAssertEqual(lyricAvailability(for: .ambiguous), .ambiguous)
        XCTAssertEqual(lyricAvailability(for: .notFound), .notFound)

        let attempts = LockedCounter()
        let result = await lookupLyricsWithRetry(
            automatic: true,
            isCurrent: { true },
            pause: { _ in },
            totalTimeoutMs: 5_000
        ) {
            let count = attempts.increment()
            return count < 2 ? .unavailable(.network) : .found(lines: [TimedLyric(startMs: 0, text: "ok")])
        }

        XCTAssertEqual(attempts.value, 2)
        if case .found = result {
            // ok
        } else {
            XCTFail("Expected retry to succeed on attempt 2")
        }
    }

    func testWinningWordLyricCancellationDoesNotLogTransientFailure() async {
        OnlineLookupDiagnostics.shared.clearLogs()
        let wordLine = TimedLyric(
            startMs: 1000,
            text: "晴天",
            words: [TimedLyricWord(startMs: 1000, endMs: 1400, text: "晴"), TimedLyricWord(startMs: 1400, endMs: 1800, text: "天")]
        )
        let coordinator = LyricCoordinator(sourceTimeoutMs: 2_000, lineGraceMs: 500)
        let key = OnlineLyricKey(title: "晴天", artist: "周杰伦", album: nil, durationSeconds: 269)

        let result = await coordinator.raceSources(
            sources: [
                ("netease-lyrics", { _ in .found(lines: [wordLine]) }),
                ("lrclib", { _ in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    return .unavailable(.timeout)
                }),
                ("gdstudio-lyrics", { _ in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    return .unavailable(.timeout)
                })
            ],
            key: key
        )

        if case let .found(lines, _, _) = result {
            XCTAssertTrue(lines.hasWordTiming)
        } else {
            XCTFail("Expected fast word-timed winner")
        }

        // Allow cancelled child tasks to unwind and verify zero fake transient diagnostics were recorded.
        try? await Task.sleep(nanoseconds: 50_000_000)
        let logs = OnlineLookupDiagnostics.shared.snapshotLogs()
        let fakeCancelledFailures = logs.filter { line in
            (line.contains("provider=lrclib") || line.contains("provider=gdstudio-lyrics")) && line.contains("failure=transient")
        }
        XCTAssertTrue(fakeCancelledFailures.isEmpty, "Cancelled losing lyric sources must NOT log failure=transient: \(fakeCancelledFailures)")
    }

    func testLocalSidecarDiscoveryHandlesUppercaseLrcAndTtml() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("prismflow-sidecar-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let audioLrc = tempDir.appendingPathComponent("TestTrack.mp3")
        try Data([0x00]).write(to: audioLrc)
        let upperLrc = tempDir.appendingPathComponent("TestTrack.LRC")
        try "[00:01.00]Hello Uppercase LRC\n[00:03.00]Second Line".data(using: .utf8)!.write(to: upperLrc)

        let loadedLrc = loadLocalSidecarLyrics(forAudioURL: audioLrc)
        XCTAssertEqual(loadedLrc.lines.count, 2)
        XCTAssertEqual(loadedLrc.lines[0].text, "Hello Uppercase LRC")

        let audioTtml = tempDir.appendingPathComponent("WordTrack.mp3")
        try Data([0x00]).write(to: audioTtml)
        let upperTtml = tempDir.appendingPathComponent("WordTrack.TTML")
        let ttmlPayload = """
        <tt xmlns="http://www.w3.org/ns/ttml">
          <body>
            <div>
              <p begin="00:01.000" end="00:02.000">
                <span begin="00:01.000" end="00:01.500">Word </span><span begin="00:01.500" end="00:02.000">Sync</span>
              </p>
            </div>
          </body>
        </tt>
        """
        try ttmlPayload.data(using: .utf8)!.write(to: upperTtml)

        let loadedTtml = loadLocalSidecarLyrics(forAudioURL: audioTtml)
        XCTAssertEqual(loadedTtml.lines.count, 1)
        XCTAssertTrue(loadedTtml.lines.hasWordTiming)
        XCTAssertEqual(loadedTtml.lines[0].text, "Word Sync")
    }

    func testRound9DualTtmlTranslationsNetEaseEmptyPayloadAndChinaPublicLrc() throws {
        // 1. AMLL TTML inline x-translation (prioritizing zh-Hans without concatenating multi-lang spans)
        // AND Apple <head><metadata><itunes:translations> capture strictly into TimedLyric.translation
        // while keeping main vocal text & words pure.
        let inlineTtml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body><div>
            <p begin="00:01.000" end="00:03.000">
              <span begin="00:01.000" end="00:02.000">Hello </span><span begin="00:02.000" end="00:03.000">world</span>
              <span ttm:role="x-translation" xml:lang="ja">こんにちは世界</span>
              <span ttm:role="x-translation" xml:lang="zh-Hans">你好世界</span>
            </p>
          </div></body>
        </tt>
        """
        let inlineParsed = try XCTUnwrap(parseAmllTtml(inlineTtml))
        XCTAssertEqual(inlineParsed.lines.count, 1)
        XCTAssertEqual(inlineParsed.lines[0].text, "Hello world")
        XCTAssertEqual(inlineParsed.lines[0].words.count, 2)
        XCTAssertEqual(inlineParsed.lines[0].translation, "你好世界")

        let appleHeadTtml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
          <head>
            <metadata>
              <itunes:translations>
                <itunes:translation xml:lang="ja">
                  <itunes:text for="L1">こんにちは世界</itunes:text>
                </itunes:translation>
                <itunes:translation xml:lang="zh-Hans">
                  <itunes:text for="L1">你好，世界</itunes:text>
                </itunes:translation>
              </itunes:translations>
            </metadata>
          </head>
          <body><div>
            <p begin="00:01.000" end="00:03.000" itunes:key="L1">
              <span begin="00:01.000" end="00:02.000">Hello </span><span begin="00:02.000" end="00:03.000">world</span>
            </p>
          </div></body>
        </tt>
        """
        let appleParsed = try XCTUnwrap(parseAmllTtml(appleHeadTtml))
        XCTAssertEqual(appleParsed.lines.count, 1)
        XCTAssertEqual(appleParsed.lines[0].text, "Hello world")
        XCTAssertEqual(appleParsed.lines[0].translation, "你好，世界")

        // 2. DesktopNetEaseLyrics fixes for real-device 1.txt `parse=invalid` edge cases.
        let emptyResultRoot: [String: Any] = ["code": 200, "result": [String: Any]()]
        let emptyCandidates = try parseNetEaseSearchSelections(
            root: emptyResultRoot,
            key: OnlineLyricKey(title: "Test", artist: "Artist")
        )
        XCTAssertTrue(emptyCandidates.isEmpty)

        let emptyLyricRoot: [String: Any] = ["code": 200, "lrc": ["lyric": ""], "yrc": ["lyric": ""]]
        XCTAssertEqual(try parseNetEaseLyricsPayload(root: emptyLyricRoot, durationSeconds: 200).result, .unavailable(.notFound))

        let creditOnlyRoot: [String: Any] = ["code": 200, "lrc": ["lyric": #"{"t":0,"c":[{"tx":"作词 : 林夕"}]}"#]]
        XCTAssertEqual(try parseNetEaseLyricsPayload(root: creditOnlyRoot, durationSeconds: 200).result, .unavailable(.notFound))

        let instrumentalRoot: [String: Any] = ["code": 200, "lrc": ["lyric": "[00:00.00]纯音乐，请欣赏"]]
        XCTAssertEqual(try parseNetEaseLyricsPayload(root: instrumentalRoot, durationSeconds: 200).result, .unavailable(.instrumental))

        let translatedNetEaseRoot: [String: Any] = [
            "code": 200,
            "lrc": ["lyric": "[00:01.00]Hello world\n[00:05.00]Second line"],
            "tlyric": ["lyric": "[00:01.20]你好世界\n[00:05.10]第二行"]
        ]
        if case let .found(lines, _, _) = try parseNetEaseLyricsPayload(root: translatedNetEaseRoot, durationSeconds: 200).result {
            XCTAssertEqual(lines.count, 2)
            XCTAssertEqual(lines[0].translation, "你好世界")
            XCTAssertEqual(lines[1].translation, "第二行")
        } else {
            XCTFail("Expected translated NetEase LRC hit")
        }

        // 3. QQ Public LRC (JSONP + HTML entities + copyright stripping + non-zero retcode -> .provider).
        let qqJsonp = """
        MusicJsonCallback({"retcode":0,"code":0,"lyric":"[00:01.00]Hello &apos;world&apos;&#10;[00:05.00]Next line","trans":"[00:00.00]QQ音乐享有本翻译作品的著作权&#10;[00:01.10]你好世界&#10;[00:05.00]//"})
        """.data(using: .utf8)!
        if case let .found(lines, _, _) = parseQQPublicLyricResponse(data: qqJsonp) {
            XCTAssertEqual(lines.count, 2)
            XCTAssertEqual(lines[0].text, "Hello 'world'")
            XCTAssertEqual(lines[0].translation, "你好世界")
            XCTAssertNil(lines[1].translation, "Placeholder '//' must be stripped")
        } else {
            XCTFail("Expected QQ public LRC hit")
        }

        let qqRefererBlocked = #"{"retcode":-1310,"code":-1310,"lyric":""}"#.data(using: .utf8)!
        XCTAssertEqual(
            parseQQPublicLyricResponse(data: qqRefererBlocked),
            .unavailable(.provider),
            "Non-zero retcode with empty lyric must report .provider, NEVER definitive .notFound"
        )

        // 4. Kugou Public LRC search candidates (song + singer extraction) & Base64 download parser.
        let kugouSearch = #"{"candidates":[{"id":"111","accesskey":"KEY1","duration":205000,"song":"十年","singer":"陈奕迅"}]}"#.data(using: .utf8)!
        let kugouCands = parseKugouLyricSearchCandidates(data: kugouSearch)
        XCTAssertEqual(kugouCands.count, 1)
        XCTAssertEqual(kugouCands[0].song, "十年")
        XCTAssertEqual(kugouCands[0].singer, "陈奕迅")

        let sampleLrcB64 = Data("[00:02.00]Kugou line one\n[00:06.00]Kugou line two".utf8).base64EncodedString()
        let kugouData = #"{"status":200,"content":"\#(sampleLrcB64)"}"#.data(using: .utf8)!
        if case let .found(lines, _, _) = parseKugouPublicLrcDownloadResponse(data: kugouData) {
            XCTAssertEqual(lines.count, 2)
            XCTAssertEqual(lines[0].text, "Kugou line one")
        } else {
            XCTFail("Expected Kugou public LRC hit")
        }

        // 5. Monotonic O(L+T) ±1.35s Chinese translation backfill.
        let foreignLines = [
            TimedLyric(
                startMs: 1_000,
                text: "I have been waiting here all night long",
                words: [
                    TimedLyricWord(startMs: 1_000, endMs: 2_000, text: "I have been waiting "),
                    TimedLyricWord(startMs: 2_000, endMs: 4_000, text: "here all night long")
                ]
            ),
            TimedLyric(
                startMs: 10_000,
                text: "Waiting for the morning sun to rise",
                words: [
                    TimedLyricWord(startMs: 10_000, endMs: 11_500, text: "Waiting for the "),
                    TimedLyricWord(startMs: 11_500, endMs: 13_000, text: "morning sun to rise")
                ]
            )
        ]
        XCTAssertTrue(foreignLines.hasWordTiming)
        XCTAssertTrue(needsChineseTranslationBackfill(foreignLines))
        let transTrack = [
            TimedLyric(startMs: 2_200, text: "我在这里等了一整夜"), // +1.2s <= 1.35s -> match!
            TimedLyric(startMs: 13_000, text: "太远了不匹配") // +3.0s > 1.35s -> skip!
        ]
        let merged = attachChineseTranslations(to: foreignLines, from: transTrack)
        XCTAssertEqual(merged[0].translation, "我在这里等了一整夜")
        XCTAssertTrue(merged[0].hasWordTiming, "Word timing must remain untouched")
        XCTAssertNil(merged[1].translation)

        // 6. CommunityTtmlHubLyrics index parsers, trusted host allowlist & O(1) lookup.
        XCTAssertTrue(CommunityTtmlHubLyrics.isTrustedTtmlURL("https://2755337087.github.io/ttml-hub/a.ttml"))
        XCTAssertTrue(CommunityTtmlHubLyrics.isTrustedTtmlURL("https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main/a.ttml"))
        XCTAssertFalse(CommunityTtmlHubLyrics.isTrustedTtmlURL("https://evil.example.com/a.ttml"))

        let manifest = #"{"songsIndex":"api/v1/custom-songs.json"}"#.data(using: .utf8)!
        XCTAssertEqual(parseLunaBeatManifestIndexPath(data: manifest), "api/v1/custom-songs.json")

        let songsData = """
        {"songs":[{"path":"ttml/1440857781.ttml","title":"Blinding Lights","artist":"The Weeknd","appleMusicId":1440857781,"durationMs":200040}]}
        """.data(using: .utf8)!
        let index = try XCTUnwrap(parseLunaBeatSongsIndex(data: songsData))
        let key = OnlineLyricKey(title: "Blinding Lights", artist: "The Weeknd", durationSeconds: 200)
        XCTAssertEqual(index.findMatch(for: key, appleMusicIds: ["1440857781"])?.path, "ttml/1440857781.ttml")
        XCTAssertEqual(index.findMatch(for: key, appleMusicIds: [])?.path, "ttml/1440857781.ttml")

        let zennmnData = #"{"1440857781":"The Weeknd - Blinding Lights.ttml"}"#.data(using: .utf8)!
        let zIndex = try XCTUnwrap(parseZennmnIndex(data: zennmnData))
        XCTAssertEqual(zIndex.findMatch(for: key, appleMusicIds: ["1440857781"])?.path, "The Weeknd - Blinding Lights.ttml")

        let itunesData = #"{"results":[{"trackId":1440857781,"trackName":"Blinding Lights","artistName":"The Weeknd","trackTimeMillis":200040}]}"#.data(using: .utf8)!
        XCTAssertEqual(parseITunesAppleMusicIds(data: itunesData, key: key), ["1440857781"])
    }

    func testRound9LyricCoordinatorBackfillGraceAndSourcePreferences() async {
        let foreignWordLines = [
            TimedLyric(
                startMs: 1_000,
                text: "Never gonna give you up tonight",
                words: [
                    TimedLyricWord(startMs: 1_000, endMs: 2_000, text: "Never gonna "),
                    TimedLyricWord(startMs: 2_000, endMs: 3_000, text: "give you up tonight")
                ]
            ),
            TimedLyric(
                startMs: 4_000,
                text: "Never gonna let you down tonight",
                words: [
                    TimedLyricWord(startMs: 4_000, endMs: 5_000, text: "Never gonna "),
                    TimedLyricWord(startMs: 5_000, endMs: 6_500, text: "let you down tonight")
                ]
            )
        ]
        XCTAssertTrue(foreignWordLines.hasWordTiming)
        let translatedNetEaseLines = [
            TimedLyric(startMs: 1_200, text: "Never gonna give you up tonight", translation: "今晚绝不放弃你"),
            TimedLyric(startMs: 4_100, text: "Never gonna let you down tonight", translation: "今晚绝不让你失望")
        ]

        // 1. Foreign word-synced winner emits immediately via onProvisionalLines, then merges parallel NetEase translations within <= 1.2s grace.
        let coordinator = LyricCoordinator(sourceTimeoutMs: 2_000, lineGraceMs: 200, translationBackfillGraceMs: 500)
        let provisionalCalled = LockedFlag()
        let key = OnlineLyricKey(title: "Never Gonna Give You Up", artist: "Rick Astley", durationSeconds: 213)
        let outcome = await coordinator.raceSources(
            sources: [
                ("amll", { _ in
                    try? await Task.sleep(nanoseconds: 15_000_000)
                    return .found(lines: foreignWordLines)
                }),
                ("netease-lyrics", { _ in
                    try? await Task.sleep(nanoseconds: 70_000_000)
                    return .found(lines: translatedNetEaseLines)
                })
            ],
            key: key,
            onProvisionalLines: { lines, _, _ in
                if lines.hasWordTiming { provisionalCalled.set() }
            }
        )
        XCTAssertTrue(provisionalCalled.value)
        if case let .found(lines, _, _) = outcome {
            XCTAssertTrue(lines.hasWordTiming)
            XCTAssertEqual(lines[0].translation, "今晚绝不放弃你")
            XCTAssertEqual(lines[1].translation, "今晚绝不让你失望")
        } else {
            XCTFail("Expected word-synced hit with backfilled Chinese translations")
        }

        // 2. Early exit as soon as translator sources finish (NEVER waits for slow lrclib during backfill grace!).
        let fastStart = monotonicMillis()
        let fastOutcome = await coordinator.raceSources(
            sources: [
                ("amll", { _ in
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    return .found(lines: foreignWordLines)
                }),
                ("netease-lyrics", { _ in
                    try? await Task.sleep(nanoseconds: 10_000_000)
                    return .unavailable(.notFound)
                }),
                ("lrclib", { _ in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    return .unavailable(.timeout)
                })
            ],
            key: key
        )
        XCTAssertLessThan(monotonicMillis() - fastStart, 350, "Must exit immediately once translator sources finish without waiting for lrclib")
        if case let .found(lines, _, _) = fastOutcome {
            XCTAssertTrue(lines.hasWordTiming)
        } else {
            XCTFail("Expected word-synced hit")
        }

        // 3. LyricSourcePreferences mirrors AppSettings toggles accurately.
        var settings = AppSettings()
        settings.amllLyricsEnabled = false
        settings.unisonLyricsEnabled = true
        settings.netEaseLyricsEnabled = false
        settings.qqLyricsEnabled = true
        settings.lrcLibLyricsEnabled = false
        let prefs = LyricSourcePreferences(settings: settings)
        XCTAssertFalse(prefs.amll)
        XCTAssertTrue(prefs.unisonTtmlHubs)
        XCTAssertFalse(prefs.netEase)
        XCTAssertTrue(prefs.qqPublicLrc)
        XCTAssertFalse(prefs.lrclib)
    }

    func testRound10LiveLunaBeatZennmnAppleMusicCatalogAndAmllIds() throws {
        // 1. Live LunaBeat v2 manifest (`{"schemaVersion":2,"index":"songs.json"}`) resolves relative to `api/v1/`
        //    while blocking path traversal and untrusted hosts.
        let liveManifest = #"{"schemaVersion":2,"songCount":2829,"index":"songs.json"}"#.data(using: .utf8)!
        XCTAssertEqual(parseLunaBeatManifestIndexPath(data: liveManifest), "api/v1/songs.json")

        let traversalManifest = #"{"index":"../../etc/passwd.json"}"#.data(using: .utf8)!
        XCTAssertEqual(parseLunaBeatManifestIndexPath(data: traversalManifest), "api/v1/songs.json")

        // 2. Live LunaBeat `songs.json` with nested `sourceIds.appleMusicId` array + Trad<->Simp + 37-tag edition guard.
        let liveLunaBeatSongs = """
        {
          "songs": [
            {
              "title": "說好不哭",
              "artists": ["周杰倫", "五月天阿信"],
              "albums": ["說好不哭"],
              "path": "lyrics/e5/e57f168dfe4491bc.ttml",
              "sourceIds": { "appleMusicId": [1479961051, "1479961052"] }
            },
            {
              "title": "說好不哭 (Live)",
              "artists": ["周杰倫"],
              "path": "lyrics/e5/live.ttml",
              "sourceIds": { "appleMusicId": ["999999"] }
            }
          ]
        }
        """.data(using: .utf8)!
        let lbIndex = try XCTUnwrap(parseLunaBeatSongsIndex(data: liveLunaBeatSongs))
        let simpKey = OnlineLyricKey(title: "说好不哭", artist: "周杰伦", durationSeconds: 222)
        XCTAssertEqual(lbIndex.findMatch(for: simpKey, appleMusicIds: ["1479961051"])?.path, "lyrics/e5/e57f168dfe4491bc.ttml")
        XCTAssertEqual(lbIndex.findMatch(for: simpKey, appleMusicIds: ["1479961052"])?.path, "lyrics/e5/e57f168dfe4491bc.ttml")
        XCTAssertEqual(lbIndex.findMatch(for: simpKey, appleMusicIds: [])?.path, "lyrics/e5/e57f168dfe4491bc.ttml")
        // Studio query must NOT match Live edition entry when studio isn't present.
        let liveOnlyData = """
        {"songs":[{"title":"晴天 (Live)","artists":["周杰伦"],"path":"lyrics/live.ttml"}]}
        """.data(using: .utf8)!
        let liveOnlyIndex = try XCTUnwrap(parseLunaBeatSongsIndex(data: liveOnlyData))
        XCTAssertNil(liveOnlyIndex.findMatch(for: OnlineLyricKey(title: "晴天", artist: "周杰伦"), appleMusicIds: []))

        // 3. Live Zennmn `index.json` with top-level `"entries"`, `enabled: false` skip, `alternateIds`,
        //    AND duplicate singular + plural `"title"`/`"titles"` and `"artist"`/`"artists"` deduplicated cleanly!
        let liveZennmn = """
        {
          "version": 1,
          "entries": [
            {
              "enabled": false,
              "appleMusicId": 111111,
              "titles": ["Disabled Song"],
              "artists": ["Someone"],
              "path": "am-lyrics/disabled.ttml"
            },
            {
              "enabled": true,
              "appleMusicId": 1461280616,
              "alternateIds": [1446021775],
              "title": "Blinding Lights",
              "titles": ["Blinding Lights"],
              "artist": "The Weeknd",
              "artists": ["The Weeknd"],
              "path": "am-lyrics/1461280616.ttml"
            }
          ]
        }
        """.data(using: .utf8)!
        let zmIndex = try XCTUnwrap(parseZennmnIndex(data: liveZennmn))
        XCTAssertEqual(zmIndex.entryCount, 1, "Disabled entry must be filtered out")
        let wkKey = OnlineLyricKey(title: "Blinding Lights", artist: "The Weeknd")
        let zmHit = try XCTUnwrap(zmIndex.findMatch(for: wkKey, appleMusicIds: ["1461280616"]))
        XCTAssertEqual(zmHit.path, "am-lyrics/1461280616.ttml")
        XCTAssertEqual(zmHit.artists, ["The Weeknd"], "Duplicate artist/artists must be deduplicated")
        XCTAssertEqual(zmHit.titles, ["Blinding Lights"], "Duplicate title/titles must be deduplicated")
        XCTAssertEqual(zmIndex.findMatch(for: wkKey, appleMusicIds: ["1446021775"])?.path, "am-lyrics/1461280616.ttml")
        // Verify cross-bracket regex preserves inner real title in "(feat. A) Real Title (Live)"
        XCTAssertEqual(appleMusicNormalize("(feat. A) Real Title (Live)"), "featarealtitle")

        // 4. AppleMusicCatalogService fuzzy + 37-tag scorer, 1200x1200bb HD artwork upgrade & strict CN/HK localization.
        let itunesSearchJSON = """
        {
          "results": [
            {
              "kind": "song",
              "trackId": 9001,
              "trackName": "說好不哭 (Live)",
              "artistName": "周杰倫",
              "collectionName": "Live",
              "trackTimeMillis": 222000,
              "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/100x100bb.jpg"
            },
            {
              "kind": "song",
              "trackId": 1479961051,
              "trackName": "說好不哭 (with 五月天阿信)",
              "artistName": "周杰倫",
              "collectionName": "說好不哭 - Single",
              "trackTimeMillis": 222000,
              "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/100x100bb.jpg"
            }
          ]
        }
        """.data(using: .utf8)!
        let catalogOutcome = parseITunesCatalogSearchResponse(
            data: itunesSearchJSON,
            title: "说好不哭",
            artist: "周杰伦",
            album: nil,
            expectedDurationMs: 222_000,
            storefront: "hk"
        )
        XCTAssertNil(catalogOutcome.scoredIds["9001"], "Live edition must be rejected for studio query")
        XCTAssertNotNil(catalogOutcome.scoredIds["1479961051"])
        XCTAssertEqual(
            catalogOutcome.bestIdentity?.hdArtworkUrl,
            "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/1200x1200bb.jpg"
        )

        // Localization must reject Live-only candidate for studio track (expectedVersions == []).
        XCTAssertNil(parseITunesLocalizationResponse(
            data: itunesSearchJSON,
            orderedIds: ["9001"],
            expectedVersions: [],
            expectedDurationMs: 222_000
        ))
        let locRes = parseITunesLocalizationResponse(
            data: itunesSearchJSON,
            orderedIds: ["1479961051"],
            expectedVersions: [],
            expectedDurationMs: 222_000
        )
        XCTAssertEqual(locRes?.title, "说好不哭 (with 五月天阿信)")
        XCTAssertEqual(locRes?.artist, "周杰伦")
        // Traditional input produces a distinct Simplified alternate key for api.amll.dev search.
        let tradKey = OnlineLyricKey(title: "說好不哭", artist: "周杰倫")
        let tradIdentity = AppleMusicCatalogIdentity(
            appleMusicIds: ["1479961051"],
            localizedTitle: "说好不哭",
            localizedArtist: "周杰伦"
        )
        XCTAssertEqual(tradIdentity.localizedLyricKey(comparedTo: tradKey)?.title, "说好不哭")

        // 5. AmllIds extracts appleMusicIds from canonical provider & applemusic:// URI.
        let amTrack = CatalogTrack(
            id: "am:1479961051",
            title: "说好不哭",
            artist: "周杰伦",
            album: "说好不哭",
            durationMs: 222_000,
            playbackUri: PlaybackTrack.appleMusicURI(storeId: "1479961051"),
            provider: AppleMusicProviderID,
            providerTrackId: "1479961051",
            isLocal: false
        )
        let amllIds = AmllIds.from(track: amTrack)
        XCTAssertEqual(amllIds.appleMusicIds, ["1479961051"])
        XCTAssertTrue(amllIds.lookups().contains { $0.0 == "appleMusicId" && $0.1 == "1479961051" })
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
