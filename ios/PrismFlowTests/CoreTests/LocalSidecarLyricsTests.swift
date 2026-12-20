import XCTest
@testable import PrismFlow

final class LocalSidecarLyricsTests: XCTestCase {

    func testParsesStandardLrcWithOffsetAndMultiTimestamps() {
        let lrc = """
        [ti:Sample]
        [offset:500]
        [00:10.00][00:30.25]Chorus line
        [00:02.50]Verse one
        """
        let lines = LyricParser.parseLrc(lrc)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].startMs, 3_000)
        XCTAssertEqual(lines[0].text, "Verse one")
        XCTAssertEqual(lines[1].startMs, 10_500)
        XCTAssertEqual(lines[1].text, "Chorus line")
        XCTAssertEqual(lines[2].startMs, 30_750)
        XCTAssertEqual(lines[2].text, "Chorus line")
    }

    func testParsesEnhancedLrcWordTiming() {
        let enhanced = """
        [00:01.00]<00:01.00>Hel<00:01.40>lo <00:01.80>world
        [00:03.00]Next line
        """
        let lines = LyricParser.parseLrc(enhanced)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasWordTiming)
        XCTAssertEqual(lines[0].text, "Hello world")
        XCTAssertEqual(lines[0].words.count, 3)
        XCTAssertEqual(lines[0].words[0], TimedLyricWord(startMs: 1000, endMs: 1400, text: "Hel"))
        XCTAssertEqual(lines[0].words[2], TimedLyricWord(startMs: 1800, endMs: 3000, text: "world"))
    }

    func testParsesPlainYrcAndQrcWordTiming() {
        let yrc = "[1000,2500](1000,500,0)夜(1500,600,0)空(2100,1400,0)中"
        let yrcParsed = LyricParser.parseLocalLyricText(yrc)
        XCTAssertEqual(yrcParsed.quality, 3)
        XCTAssertTrue(yrcParsed.lines.hasWordTiming)
        XCTAssertEqual(yrcParsed.lines.first?.text, "夜空中")
        XCTAssertEqual(yrcParsed.lines.first?.words.count, 3)

        let qrcXml = #"<QrcInfos><Lyric_1 LyricContent="[2000,3000]Hello (2000,1000)Prism(3000,2000)"/></QrcInfos>"#
        let qrcParsed = LyricParser.parseLocalLyricText(qrcXml)
        XCTAssertEqual(qrcParsed.quality, 3)
        XCTAssertEqual(qrcParsed.lines.first?.text, "Hello Prism")
        XCTAssertEqual(qrcParsed.lines.first?.words.count, 2)
    }

    func testDecodesUtf16BomAndPlainTextFallback() {
        let plain = "First plain line\n[ar:Metadata]\nSecond plain line"
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(plain.data(using: .utf16LittleEndian)!)

        let decoded = LyricParser.decodeLocalLyricText(utf16Data)
        XCTAssertEqual(decoded.quality, 1)
        XCTAssertTrue(decoded.lines.isEmpty)
        XCTAssertEqual(decoded.plainLines, ["First plain line", "Second plain line"])
    }

    func testSidecarSelectorPriorityAndAmbiguityHandling() {
        let children = [
            SidecarChild(id: "audio", name: "Song.flac"),
            SidecarChild(id: "txt", name: "Song.txt"),
            SidecarChild(id: "lrc", name: "Song.LRC"),
            SidecarChild(id: "yrc", name: "Song.yrc"),
            SidecarChild(id: "other", name: "Other.lrc"),
            SidecarChild(id: "dir", name: "Song.qrc", isDirectory: true),
            SidecarChild(id: "cover", name: "cover.jpg")
        ]

        let lyrics = SidecarSelector.selectLyricChildren(audioId: "audio", children: children)
        XCTAssertEqual(lyrics.map(\.id), ["yrc", "lrc", "txt"])

        let artwork = SidecarSelector.selectArtworkChildren(audioId: "audio", children: children)
        XCTAssertEqual(artwork.map(\.id), ["cover"])

        // Direct song-stem cover beats folder cover.jpg
        let withStemArt = children + [SidecarChild(id: "stem-art", name: "Song.png")]
        let preferredArt = SidecarSelector.selectArtworkChildren(audioId: "audio", children: withStemArt)
        XCTAssertEqual(preferredArt.map(\.id), ["stem-art"])
    }

    func testSidecarDiscoveryCanonicalizesSymlinkedDirectoryPaths() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("PrismFlowSidecarSymlink-\(UUID().uuidString)", isDirectory: true)
        let realDir = base.appendingPathComponent("real", isDirectory: true)
        let linkDir = base.appendingPathComponent("link", isDirectory: false)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let audioReal = realDir.appendingPathComponent("Track.flac")
        let lrcReal = realDir.appendingPathComponent("Track.lrc")
        let coverReal = realDir.appendingPathComponent("cover.png")
        try Data("fLaC".utf8).write(to: audioReal)
        try Data("[00:01.00]Found via symlink".utf8).write(to: lrcReal)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: coverReal)

        // Pass the symlinked path (simulating /var vs /private/var on real iOS devices)
        let audioViaSymlink = linkDir.appendingPathComponent("Track.flac")
        let lyrics = LocalSidecarLyricsReader.loadSidecarLyrics(for: audioViaSymlink)
        XCTAssertEqual(lyrics.lines.first?.text, "Found via symlink")
        let artwork = LocalSidecarLyricsReader.discoverSidecarArtwork(for: audioViaSymlink)
        XCTAssertEqual(artwork?.lastPathComponent, "cover.png")
    }
}
