import XCTest
@testable import PrismFlow

final class EmbeddedAudioTagsTests: XCTestCase {

    // MARK: - ID3v2.3 / v2.4 / v2.2

    func testParsesID3v23TextApicUsltAndSylt() {
        var frames = Data()
        frames.append(makeID3v23TextFrame(id: "TIT2", encoding: 3, text: "Midnight Drive"))
        frames.append(makeID3v23TextFrame(id: "TPE1", encoding: 3, text: "Avicii"))
        frames.append(makeID3v23TextFrame(id: "TALB", encoding: 3, text: "True"))

        // Other cover (type 0) followed by Front cover (type 3) -> Front cover must win
        let otherCover = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let frontCover = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        frames.append(makeID3v23ApicFrame(mime: "image/jpeg", type: 0, imageData: otherCover))
        frames.append(makeID3v23ApicFrame(mime: "image/png", type: 3, imageData: frontCover))

        // USLT unsynced lyrics
        frames.append(makeID3v23UsltFrame(text: "[00:05.00]Hello world"))

        // SYLT synced millisecond lyrics
        frames.append(makeID3v23SyltFrame(entries: [(1000, "First line"), (4500, "Second line")]))

        let mp3Data = wrapID3Header(version: 3, body: frames)
        let parsed = EmbeddedAudioTagParser.parse(data: mp3Data)

        XCTAssertEqual(parsed.title, "Midnight Drive")
        XCTAssertEqual(parsed.artist, "Avicii")
        XCTAssertEqual(parsed.album, "True")
        XCTAssertEqual(parsed.artworkData, frontCover)
        XCTAssertEqual(parsed.artworkMimeType, "image/png")
        XCTAssertEqual(parsed.unsyncedLyrics, "[00:05.00]Hello world")
        XCTAssertEqual(parsed.syncedLyrics.count, 2)
        XCTAssertEqual(parsed.syncedLyrics.first?.startMs, 1000)
        XCTAssertEqual(parsed.syncedLyrics.first?.text, "First line")
        XCTAssertEqual(parsed.syncedLyrics.last?.startMs, 4500)
    }

    func testID3IgnoresExternalLinkedApic() {
        var frames = Data()
        frames.append(makeID3v23TextFrame(id: "TIT2", encoding: 3, text: "Linked Art Track"))
        frames.append(makeID3v23ApicFrame(mime: "-->", type: 3, imageData: Data("https://example.com/a.jpg".utf8)))

        let parsed = EmbeddedAudioTagParser.parse(data: wrapID3Header(version: 3, body: frames))
        XCTAssertEqual(parsed.title, "Linked Art Track")
        XCTAssertNil(parsed.artworkData)
    }

    func testParsesID3v24SyncSafeFrameSizesAndUtf16() {
        var frames = Data()
        // UTF-16LE with BOM
        var utf16Title = Data([0x01, 0xFF, 0xFE])
        utf16Title.append("夜曲".data(using: .utf16LittleEndian)!)
        frames.append(makeID3v24Frame(id: "TIT2", payload: utf16Title))
        frames.append(makeID3v24Frame(id: "TPE1", payload: Data([0x03]) + Data("周杰伦".utf8)))

        let parsed = EmbeddedAudioTagParser.parse(data: wrapID3Header(version: 4, body: frames))
        XCTAssertEqual(parsed.title, "夜曲")
        XCTAssertEqual(parsed.artist, "周杰伦")
    }

    func testParsesID3v24WithNonSyncSafeBigEndianApicFrameSize() {
        // Real-world taggers sometimes write 32-bit big-endian sizes (>127 byte values) in ID3v2.4 APIC frames
        var frames = Data()
        frames.append(makeID3v24Frame(id: "TIT2", payload: Data([0x03]) + Data("Real World MP3".utf8)))

        let bigPng = Data([0x89, 0x50, 0x4E, 0x47]) + Data(repeating: 0xAB, count: 200)
        let apicPayload = Data([0x00]) + Data("image/png".utf8) + Data([0x00, 0x03, 0x00]) + bigPng
        // Encode frame size as big-endian (214 = 0xD6 > 127 -> invalid syncsafe!)
        var badV24Apic = Data("APIC".utf8)
        appendUInt32BE(&badV24Apic, UInt32(apicPayload.count))
        badV24Apic.append(contentsOf: [0, 0])
        badV24Apic.append(apicPayload)
        frames.append(badV24Apic)

        let parsed = EmbeddedAudioTagParser.parse(data: wrapID3Header(version: 4, body: frames))
        XCTAssertEqual(parsed.title, "Real World MP3")
        XCTAssertEqual(parsed.artworkData, bigPng)
        XCTAssertEqual(parsed.artworkMimeType, "image/png")
    }

    func testParsesQuickTimeStyleMp4MetaWithoutVersionFlags() {
        let ftyp = makeMp4Atom(type: "ftyp", payload: Data("M4A \0\0\0\0qt  ".utf8))
        let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x55, 0x66])
        var ilstPayload = Data()
        ilstPayload.append(makeMp4IlstItem(type: "\u{00A9}nam", dataType: 1, value: Data("QT Track".utf8)))
        ilstPayload.append(makeMp4IlstItem(type: "covr", dataType: 13, value: jpgBytes))
        let ilst = makeMp4Atom(type: "ilst", payload: ilstPayload)
        // QuickTime `meta` starts immediately with `ilst` (no 4-byte version/flags header)
        let meta = makeMp4Atom(type: "meta", payload: ilst)
        let moov = makeMp4Atom(type: "moov", payload: meta)

        var mp4 = Data()
        mp4.append(ftyp)
        mp4.append(moov)

        let parsed = EmbeddedAudioTagParser.parse(data: mp4)
        XCTAssertEqual(parsed.title, "QT Track")
        XCTAssertEqual(parsed.artworkData, jpgBytes)
        XCTAssertEqual(parsed.artworkMimeType, "image/jpeg")
    }

    func testFlacOver512KBVorbisCommentPictureAndEmptyMime() {
        // Build a FLAC PICTURE block with empty MIME (mimeLen == 0) & >400KB raw JPEG -> base64 >530KB (>512KB!)
        let rawJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0x5A, count: 400_000)
        var pic = Data()
        appendUInt32BE(&pic, 3) // Front cover
        appendUInt32BE(&pic, 0) // Empty MIME per FLAC RFC 9639
        appendUInt32BE(&pic, 0) // Empty description
        pic.append(Data(count: 16))
        appendUInt32BE(&pic, UInt32(rawJpeg.count))
        pic.append(rawJpeg)

        let b64Entry = "METADATA_BLOCK_PICTURE=" + pic.base64EncodedString()
        var comments = Data()
        let vendor = Data("PrismFlow".utf8)
        appendUInt32LE(&comments, UInt32(vendor.count))
        comments.append(vendor)
        let entries = ["TITLE=Big Cover FLAC", "ARTIST=HiRes Artist", b64Entry]
        appendUInt32LE(&comments, UInt32(entries.count))
        for entry in entries {
            let bytes = Data(entry.utf8)
            appendUInt32LE(&comments, UInt32(bytes.count))
            comments.append(bytes)
        }
        XCTAssertGreaterThan(comments.count, 512 * 1024)

        var flac = Data("fLaC".utf8)
        flac.append(makeFlacBlock(type: 4, isLast: true, payload: comments))

        let parsed = EmbeddedAudioTagParser.parse(data: flac)
        XCTAssertEqual(parsed.title, "Big Cover FLAC")
        XCTAssertEqual(parsed.artist, "HiRes Artist")
        XCTAssertEqual(parsed.artworkData, rawJpeg)
        XCTAssertEqual(parsed.artworkMimeType, "image/jpeg")
    }

    func testID3Utf16SingleNullApicAndMp4ShortChildAtomBeforeData() {
        // 1. UTF-16 APIC with single 0x00 empty description directly followed by JPEG magic bytes
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x12, 0x34, 0x56])
        var apicPayload = Data([0x01]) // UTF-16
        apicPayload.append(Data("image/jpeg".utf8))
        apicPayload.append(0x00)
        apicPayload.append(0x03) // Front cover
        apicPayload.append(0x00) // Single null byte (non-compliant real-world tagger)
        apicPayload.append(jpegBytes)

        let id3Data = wrapID3Header(version: 3, body: makeID3v23Frame(id: "APIC", payload: apicPayload))
        let id3Parsed = EmbeddedAudioTagParser.parse(data: id3Data)
        XCTAssertEqual(id3Parsed.artworkData, jpegBytes)

        // 2. MP4 ilst item with an 8-byte `free` atom preceding the `data` atom + UTF-16BE text (dataType == 2)
        let ftyp = makeMp4Atom(type: "ftyp", payload: Data("M4A \0\0\0\0isom".utf8))
        let shortFreeAtom = makeMp4Atom(type: "free", payload: Data()) // 8 bytes total (< 16!)
        var dataPayload = Data()
        appendUInt32BE(&dataPayload, 2) // UTF-16BE
        appendUInt32BE(&dataPayload, 0)
        dataPayload.append("海阔天空".data(using: .utf16BigEndian)!)
        let titleItem = makeMp4Atom(type: "\u{00A9}nam", payload: shortFreeAtom + makeMp4Atom(type: "data", payload: dataPayload))
        let ilst = makeMp4Atom(type: "ilst", payload: titleItem)
        let meta = makeMp4Atom(type: "meta", payload: Data(count: 4) + ilst)
        let moov = makeMp4Atom(type: "moov", payload: makeMp4Atom(type: "udta", payload: meta))

        let mp4Parsed = EmbeddedAudioTagParser.parse(data: ftyp + moov)
        XCTAssertEqual(mp4Parsed.title, "海阔天空")
    }

    func testParsesID3v22ShortFrames() {
        var frames = Data()
        let titlePayload = Data([0x00]) + Data("Classic Song".utf8)
        frames.append(Data("TT2".utf8))
        frames.append(contentsOf: [UInt8((titlePayload.count >> 16) & 0xFF), UInt8((titlePayload.count >> 8) & 0xFF), UInt8(titlePayload.count & 0xFF)])
        frames.append(titlePayload)

        let artistPayload = Data([0x00]) + Data("Old Artist".utf8)
        frames.append(Data("TP1".utf8))
        frames.append(contentsOf: [UInt8((artistPayload.count >> 16) & 0xFF), UInt8((artistPayload.count >> 8) & 0xFF), UInt8(artistPayload.count & 0xFF)])
        frames.append(artistPayload)

        let parsed = EmbeddedAudioTagParser.parse(data: wrapID3Header(version: 2, body: frames))
        XCTAssertEqual(parsed.title, "Classic Song")
        XCTAssertEqual(parsed.artist, "Old Artist")
    }

    // MARK: - WAV (RIFF INFO + Embedded ID3 Chunk)

    func testParsesWavRiffInfoAndEmbeddedId3Chunk() {
        // Build LIST/INFO subchunks
        var infoBody = Data("INFO".utf8)
        infoBody.append(makeRiffChunk(id: "INAM", payload: Data("Wave Title\0".utf8)))
        infoBody.append(makeRiffChunk(id: "IART", payload: Data("Wave Artist\0".utf8)))

        // Build embedded ID3 chunk with album + cover art
        var id3Frames = Data()
        id3Frames.append(makeID3v23TextFrame(id: "TALB", encoding: 3, text: "ID3 Album In WAV"))
        let jpegArt = Data([0xFF, 0xD8, 0xFF, 0xDB, 0x11, 0x22])
        id3Frames.append(makeID3v23ApicFrame(mime: "image/jpeg", type: 3, imageData: jpegArt))
        let id3ChunkPayload = wrapID3Header(version: 3, body: id3Frames)

        // fmt chunk: 44100 Hz, 16-bit stereo => byteRate = 176400
        var fmtPayload = Data(count: 16)
        fmtPayload[0] = 1 // PCM
        fmtPayload[2] = 2 // stereo
        writeUInt32LE(&fmtPayload, offset: 4, value: 44100)
        writeUInt32LE(&fmtPayload, offset: 8, value: 176400)

        // 2 seconds of audio data
        let pcmData = Data(count: 176400 * 2)

        var waveBody = Data("WAVE".utf8)
        waveBody.append(makeRiffChunk(id: "fmt ", payload: fmtPayload))
        waveBody.append(makeRiffChunk(id: "data", payload: pcmData))
        waveBody.append(makeRiffChunk(id: "LIST", payload: infoBody))
        waveBody.append(makeRiffChunk(id: "id3 ", payload: id3ChunkPayload))

        var riff = Data("RIFF".utf8)
        appendUInt32LE(&riff, UInt32(waveBody.count))
        riff.append(waveBody)

        let parsed = EmbeddedAudioTagParser.parse(data: riff)
        XCTAssertEqual(parsed.title, "Wave Title")
        XCTAssertEqual(parsed.artist, "Wave Artist")
        XCTAssertEqual(parsed.album, "ID3 Album In WAV")
        XCTAssertEqual(parsed.artworkData, jpegArt)
        XCTAssertEqual(parsed.durationMs, 2000)
    }

    // MARK: - FLAC

    func testParsesFlacStreamInfoVorbisCommentsAndPicture() {
        var flac = Data("fLaC".utf8)

        // STREAMINFO (type 0, 34 bytes): sampleRate = 44100 (0x0AC44), totalSamples = 44100 * 120 = 5,292,000
        var streamInfo = Data(count: 34)
        let rate: UInt32 = 44100
        streamInfo[10] = UInt8((rate >> 12) & 0xFF)
        streamInfo[11] = UInt8((rate >> 4) & 0xFF)
        streamInfo[12] = UInt8((rate & 0x0F) << 4)
        let samples: UInt64 = 44100 * 120
        streamInfo[13] = UInt8((samples >> 32) & 0x0F)
        streamInfo[14] = UInt8((samples >> 24) & 0xFF)
        streamInfo[15] = UInt8((samples >> 16) & 0xFF)
        streamInfo[16] = UInt8((samples >> 8) & 0xFF)
        streamInfo[17] = UInt8(samples & 0xFF)
        flac.append(makeFlacBlock(type: 0, isLast: false, payload: streamInfo))

        // VORBIS_COMMENT (type 4)
        var comments = Data()
        let vendor = Data("PrismFlow".utf8)
        appendUInt32LE(&comments, UInt32(vendor.count))
        comments.append(vendor)
        let entries = ["TITLE=Flac Symphony", "ARTIST=Studio Orchestra", "ALBUM=HiRes Vol 1"]
        appendUInt32LE(&comments, UInt32(entries.count))
        for entry in entries {
            let bytes = Data(entry.utf8)
            appendUInt32LE(&comments, UInt32(bytes.count))
            comments.append(bytes)
        }
        flac.append(makeFlacBlock(type: 4, isLast: false, payload: comments))

        // PICTURE (type 6, last)
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0xAA, 0xBB])
        var pic = Data()
        appendUInt32BE(&pic, 3) // Front cover
        let mime = Data("image/png".utf8)
        appendUInt32BE(&pic, UInt32(mime.count))
        pic.append(mime)
        appendUInt32BE(&pic, 0) // desc len
        pic.append(Data(count: 16)) // w, h, depth, colors
        appendUInt32BE(&pic, UInt32(pngData.count))
        pic.append(pngData)
        flac.append(makeFlacBlock(type: 6, isLast: true, payload: pic))

        let parsed = EmbeddedAudioTagParser.parse(data: flac)
        XCTAssertEqual(parsed.title, "Flac Symphony")
        XCTAssertEqual(parsed.artist, "Studio Orchestra")
        XCTAssertEqual(parsed.album, "HiRes Vol 1")
        XCTAssertEqual(parsed.durationMs, 120_000)
        XCTAssertEqual(parsed.artworkData, pngData)
        XCTAssertEqual(parsed.artworkMimeType, "image/png")
    }

    // MARK: - M4A / MP4 Atoms

    func testParsesMp4AtomsDurationAndCover() {
        let ftyp = makeMp4Atom(type: "ftyp", payload: Data("M4A \0\0\0\0isom".utf8))

        // mvhd version 0: timescale 1000, duration 222000 (3:42)
        var mvhdPayload = Data(count: 20)
        writeUInt32BE(&mvhdPayload, offset: 12, value: 1000)
        writeUInt32BE(&mvhdPayload, offset: 16, value: 222_000)
        let mvhd = makeMp4Atom(type: "mvhd", payload: mvhdPayload)

        let covrBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x33, 0x44])
        var ilstPayload = Data()
        ilstPayload.append(makeMp4IlstItem(type: "\u{00A9}nam", dataType: 1, value: Data("Long Road To Hell".utf8)))
        ilstPayload.append(makeMp4IlstItem(type: "\u{00A9}ART", dataType: 1, value: Data("Avicii".utf8)))
        ilstPayload.append(makeMp4IlstItem(type: "\u{00A9}alb", dataType: 1, value: Data("True".utf8)))
        ilstPayload.append(makeMp4IlstItem(type: "covr", dataType: 13, value: covrBytes))
        let ilst = makeMp4Atom(type: "ilst", payload: ilstPayload)

        var metaPayload = Data(count: 4) // version + flags
        metaPayload.append(ilst)
        let meta = makeMp4Atom(type: "meta", payload: metaPayload)
        let udta = makeMp4Atom(type: "udta", payload: meta)

        var moovPayload = Data()
        moovPayload.append(mvhd)
        moovPayload.append(udta)
        let moov = makeMp4Atom(type: "moov", payload: moovPayload)

        var mp4 = Data()
        mp4.append(ftyp)
        mp4.append(moov)

        let parsed = EmbeddedAudioTagParser.parse(data: mp4)
        XCTAssertEqual(parsed.title, "Long Road To Hell")
        XCTAssertEqual(parsed.artist, "Avicii")
        XCTAssertEqual(parsed.album, "True")
        XCTAssertEqual(parsed.durationMs, 222_000)
        XCTAssertEqual(parsed.artworkData, covrBytes)
        XCTAssertEqual(parsed.artworkMimeType, "image/jpeg")
    }

    func testCorruptedOrEmptyDataDoesNotCrash() {
        XCTAssertEqual(EmbeddedAudioTagParser.parse(data: Data()), EmbeddedAudioTagData())
        XCTAssertEqual(EmbeddedAudioTagParser.parse(data: Data("ID3\u{03}\u{00}\u{00}\u{00}\u{00}\u{00}".utf8)), EmbeddedAudioTagData())
        XCTAssertEqual(EmbeddedAudioTagParser.parse(data: Data("RIFF\u{00}\u{00}".utf8)), EmbeddedAudioTagData())
        XCTAssertEqual(EmbeddedAudioTagParser.parse(data: Data("fLaC\u{80}\u{FF}\u{FF}\u{FF}".utf8)), EmbeddedAudioTagData())
    }

    // MARK: - Binary Fixture Helpers

    private func wrapID3Header(version: UInt8, body: Data) -> Data {
        var data = Data("ID3".utf8)
        data.append(contentsOf: [version, 0, 0])
        let size = body.count
        data.append(contentsOf: [
            UInt8((size >> 21) & 0x7F),
            UInt8((size >> 14) & 0x7F),
            UInt8((size >> 7) & 0x7F),
            UInt8(size & 0x7F)
        ])
        data.append(body)
        return data
    }

    private func makeID3v23TextFrame(id: String, encoding: UInt8, text: String) -> Data {
        var payload = Data([encoding])
        payload.append(Data(text.utf8))
        return makeID3v23Frame(id: id, payload: payload)
    }

    private func makeID3v23ApicFrame(mime: String, type: UInt8, imageData: Data) -> Data {
        var payload = Data([0x00]) // ISO-8859-1
        payload.append(Data(mime.utf8))
        payload.append(0x00)
        payload.append(type)
        payload.append(0x00) // empty description
        payload.append(imageData)
        return makeID3v23Frame(id: "APIC", payload: payload)
    }

    private func makeID3v23UsltFrame(text: String) -> Data {
        var payload = Data([0x03]) // UTF-8
        payload.append(Data("eng".utf8))
        payload.append(0x00) // empty descriptor
        payload.append(Data(text.utf8))
        return makeID3v23Frame(id: "USLT", payload: payload)
    }

    private func makeID3v23SyltFrame(entries: [(UInt32, String)]) -> Data {
        var payload = Data([0x03]) // UTF-8
        payload.append(Data("eng".utf8))
        payload.append(2) // milliseconds format
        payload.append(1) // lyrics content type
        payload.append(0x00) // empty descriptor
        for (ms, text) in entries {
            payload.append(Data(text.utf8))
            payload.append(0x00)
            appendUInt32BE(&payload, ms)
        }
        return makeID3v23Frame(id: "SYLT", payload: payload)
    }

    private func makeID3v23Frame(id: String, payload: Data) -> Data {
        var frame = Data(id.utf8)
        appendUInt32BE(&frame, UInt32(payload.count))
        frame.append(contentsOf: [0, 0])
        frame.append(payload)
        return frame
    }

    private func makeID3v24Frame(id: String, payload: Data) -> Data {
        var frame = Data(id.utf8)
        let size = payload.count
        frame.append(contentsOf: [
            UInt8((size >> 21) & 0x7F),
            UInt8((size >> 14) & 0x7F),
            UInt8((size >> 7) & 0x7F),
            UInt8(size & 0x7F),
            0, 0
        ])
        frame.append(payload)
        return frame
    }

    private func makeRiffChunk(id: String, payload: Data) -> Data {
        var out = Data(id.utf8)
        appendUInt32LE(&out, UInt32(payload.count))
        out.append(payload)
        if payload.count % 2 == 1 { out.append(0) }
        return out
    }

    private func makeFlacBlock(type: UInt8, isLast: Bool, payload: Data) -> Data {
        var out = Data()
        out.append(type | (isLast ? 0x80 : 0x00))
        let len = payload.count
        out.append(contentsOf: [UInt8((len >> 16) & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
        out.append(payload)
        return out
    }

    private func makeMp4Atom(type: String, payload: Data) -> Data {
        var out = Data()
        appendUInt32BE(&out, UInt32(8 + payload.count))
        out.append(type.data(using: .isoLatin1)!)
        out.append(payload)
        return out
    }

    private func makeMp4IlstItem(type: String, dataType: UInt32, value: Data) -> Data {
        var dataPayload = Data()
        appendUInt32BE(&dataPayload, dataType)
        appendUInt32BE(&dataPayload, 0) // locale
        dataPayload.append(value)
        let dataAtom = makeMp4Atom(type: "data", payload: dataPayload)
        return makeMp4Atom(type: type, payload: dataAtom)
    }

    private func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        data.append(contentsOf: [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ])
    }

    private func writeUInt32BE(_ data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(contentsOf: [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ])
    }

    private func writeUInt32LE(_ data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
