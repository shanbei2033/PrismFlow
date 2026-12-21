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
