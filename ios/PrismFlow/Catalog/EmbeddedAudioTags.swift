import Foundation

// MARK: - Pure-Swift Embedded Audio Tag Parser

/// Bounds-checked, read-only pure-Swift parser for MP3 (ID3v2.2/2.3/2.4), M4A/MP4/AAC atoms,
/// FLAC (STREAMINFO + Vorbis Comments + PICTURE), OGG (Vorbis/Opus), and WAV (RIFF INFO + embedded ID3 chunks).
public enum EmbeddedAudioTagParser {
    public static let maxTagBytes: Int = 14 * 1024 * 1024
    public static let maxArtworkBytes: Int = 12 * 1024 * 1024
    public static let maxFieldLength: Int = 2048
    public static let maxLyricBytes: Int = 512 * 1024

    public static func parse(url: URL) -> EmbeddedAudioTagData {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return EmbeddedAudioTagData()
        }
        defer { try? handle.close() }

        guard let magic = try? handle.read(upToCount: 12), magic.count >= 4 else {
            return EmbeddedAudioTagData()
        }
        let header4 = ascii(magic, offset: 0, length: 4)
        let header3 = ascii(magic, offset: 0, length: 3)

        if header3 == "ID3" {
            guard magic.count >= 10 else { return EmbeddedAudioTagData() }
            let size = syncSafeInt(magic, offset: 6, length: 4)
            guard size > 0, size <= maxTagBytes else { return EmbeddedAudioTagData() }
            try? handle.seek(toOffset: 0)
            guard let fullTag = try? handle.read(upToCount: 10 + size) else { return EmbeddedAudioTagData() }
            return parseID3(fullTag)
        }

        if header4 == "fLaC" {
            try? handle.seek(toOffset: 0)
            return parseFLAC(handle: handle)
        }

        if header4 == "RIFF", magic.count >= 12, ascii(magic, offset: 8, length: 4) == "WAVE" {
            try? handle.seek(toOffset: 0)
            return parseWAVE(handle: handle)
        }

        if header4 == "OggS" {
            try? handle.seek(toOffset: 0)
            if let prefix = try? handle.read(upToCount: 1024 * 1024) {
                return parseOGG(prefix)
            }
            return EmbeddedAudioTagData()
        }

        if magic.count >= 8, ascii(magic, offset: 4, length: 4) == "ftyp" {
            try? handle.seek(toOffset: 0)
            return parseMP4(handle: handle)
        }

        return EmbeddedAudioTagData()
    }

    public static func parse(data input: Data) -> EmbeddedAudioTagData {
        let data = input.startIndex == 0 ? input : Data(input)
        guard data.count >= 4 else { return EmbeddedAudioTagData() }
        let header4 = ascii(data, offset: 0, length: 4)
        let header3 = ascii(data, offset: 0, length: 3)

        if header3 == "ID3" {
            return parseID3(data)
        }
        if header4 == "fLaC" {
            return parseFLAC(data: data)
        }
        if header4 == "RIFF", data.count >= 12, ascii(data, offset: 8, length: 4) == "WAVE" {
            return parseWAVE(data: data)
        }
        if header4 == "OggS" {
            return parseOGG(data)
        }
        if data.count >= 8, ascii(data, offset: 4, length: 4) == "ftyp" {
            return parseMP4(data: data)
        }
        return EmbeddedAudioTagData()
    }

    // MARK: - Internal Builder

    private final class TagBuilder {
        var title: String?
        var artist: String?
        var albumArtist: String?
        var album: String?
        var durationMs: Int64?
        var artworkData: Data?
        var artworkMimeType: String?
        var artworkRank: Int = 0
        var unsyncedLyrics: String?
        var syncedLyrics: [TimedLyric] = []

        func setText(field: String, value: String) {
            let cleaned = value
                .replacingOccurrences(of: "\0", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, !cleaned.contains("\u{FFFD}") else { return }
            let truncated = String(cleaned.prefix(maxFieldLength))
            switch field.uppercased() {
            case "TITLE", "TIT2", "TT2", "INAM", "©NAM":
                if title == nil { title = truncated }
            case "ARTIST", "TPE1", "TP1", "IART", "©ART":
                if artist == nil { artist = truncated }
            case "ALBUMARTIST", "ALBUM ARTIST", "TPE2", "TP2", "AART":
                if albumArtist == nil { albumArtist = truncated }
            case "ALBUM", "TALB", "TAL", "IPRD", "©ALB":
                if album == nil { album = truncated }
            case "LYRICS", "UNSYNCEDLYRICS", "USLT", "©LYR":
                if unsyncedLyrics == nil {
                    unsyncedLyrics = String(cleaned.prefix(maxLyricBytes))
                }
            default:
                break
            }
        }

        func setImage(type: Int, mime: String?, bytes: Data) {
            let rank = (type == 3) ? 2 : (type == 0 ? 1 : 0)
            guard artworkData == nil || rank > artworkRank else { return }
            guard !bytes.isEmpty, bytes.count <= maxArtworkBytes else { return }
            artworkData = bytes
            artworkMimeType = mime ?? detectImageMime(bytes)
            artworkRank = rank
        }

        func build() -> EmbeddedAudioTagData {
            EmbeddedAudioTagData(
                title: title,
                artist: artist ?? albumArtist,
                album: album,
                durationMs: durationMs,
                artworkData: artworkData,
                artworkMimeType: artworkMimeType,
                unsyncedLyrics: unsyncedLyrics,
                syncedLyrics: syncedLyrics
            )
        }
    }

    // MARK: - ID3v2.2 / v2.3 / v2.4

    private static func parseID3(_ data: Data) -> EmbeddedAudioTagData {
        guard data.count >= 10, ascii(data, offset: 0, length: 3) == "ID3" else {
            return EmbeddedAudioTagData()
        }
        let version = Int(data[data.startIndex + 3])
        guard (2...4).contains(version) else { return EmbeddedAudioTagData() }
        let flags = data[data.startIndex + 5]
        if version == 2 && (flags & 0x40) != 0 { return EmbeddedAudioTagData() } // compressed whole tag

        let declaredSize = syncSafeInt(data, offset: 6, length: 4)
        guard declaredSize > 0, declaredSize <= maxTagBytes else { return EmbeddedAudioTagData() }
        let availableEnd = min(data.count, 10 + declaredSize)
        guard availableEnd > 10 else { return EmbeddedAudioTagData() }

        let rawBody = data.subdata(in: 10..<availableEnd)
        let body = (version < 4 && (flags & 0x80) != 0) ? unsynchronise(rawBody) : rawBody

        let builder = TagBuilder()
        var offset = 0

        if version >= 3 && (flags & 0x40) != 0 {
            guard body.count >= 4 else { return builder.build() }
            let extSize = (version == 4) ? syncSafeInt(body, offset: 0, length: 4) : bigEndianInt(body, offset: 0, length: 4)
            guard extSize >= 4 else { return builder.build() }
            offset = extSize + (version == 3 ? 4 : 0)
            guard offset <= body.count else { return builder.build() }
        }

        let frameHeaderLen = (version == 2) ? 6 : 10
        let supportedFrames: Set<String> = [
            "TIT2", "TT2", "TPE1", "TP1", "TPE2", "TP2", "TALB", "TAL",
            "APIC", "PIC", "USLT", "SYLT"
        ]

        while offset + frameHeaderLen <= body.count {
            let keyLen = (version == 2) ? 3 : 4
            let key = ascii(body, offset: offset, length: keyLen)
            guard key.count == keyLen,
                  key.unicodeScalars.allSatisfy({ ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") }) else {
                break
            }

            let frameSize: Int
            if version == 2 {
                frameSize = bigEndianInt(body, offset: offset + 3, length: 3)
            } else if version == 4 {
                let syncSize = syncSafeInt(body, offset: offset + 4, length: 4)
                let beSize = bigEndianInt(body, offset: offset + 4, length: 4)
                let payloadStartCandidate = offset + frameHeaderLen
                if syncSize > 0 && syncSize <= body.count - payloadStartCandidate &&
                    isValidNextFrameBoundary(body, offset: payloadStartCandidate + syncSize) {
                    frameSize = syncSize
                } else if beSize > 0 && beSize <= body.count - payloadStartCandidate &&
                    isValidNextFrameBoundary(body, offset: payloadStartCandidate + beSize) {
                    frameSize = beSize
                } else {
                    frameSize = syncSize > 0 ? syncSize : beSize
                }
            } else {
                frameSize = bigEndianInt(body, offset: offset + 4, length: 4)
            }

            let payloadStart = offset + frameHeaderLen
            guard frameSize > 0, frameSize <= body.count - payloadStart else { break }
            let payloadEnd = payloadStart + frameSize
            let frameFlags = (version == 2) ? UInt8(0) : body[body.startIndex + offset + 9]

            let frameSupported: Bool
            switch version {
            case 3: frameSupported = (frameFlags & 0xE0) == 0
            case 4: frameSupported = (frameFlags & 0x4C) == 0
            default: frameSupported = true
            }

            if frameSupported && supportedFrames.contains(key) {
                let dataOffset = payloadStart + ((version == 4 && (frameFlags & 0x01) != 0) ? 4 : 0)
                if dataOffset < payloadEnd {
                    var frameData = body.subdata(in: dataOffset..<payloadEnd)
                    if version == 4 && ((frameFlags & 0x02) != 0 || (flags & 0x80) != 0) {
                        frameData = unsynchronise(frameData)
                    }
                    switch key {
                    case "APIC", "PIC":
                        parseID3Picture(frameData, version: version, builder: builder)
                    case "USLT":
                        if frameData.count <= maxLyricBytes, let text = parseID3USLT(frameData) {
                            builder.setText(field: "USLT", value: text)
                        }
                    case "SYLT":
                        if frameData.count <= maxLyricBytes {
                            let lines = parseID3SYLT(frameData)
                            if !lines.isEmpty && lines.count >= builder.syncedLyrics.count {
                                builder.syncedLyrics = lines
                            }
                        }
                    default:
                        if frameData.count >= 2 && frameData.count <= maxFieldLength * 4 {
                            let encoding = frameData[frameData.startIndex]
                            if encoding <= 3,
                               let text = decodeID3String(frameData.subdata(in: 1..<frameData.count), encoding: encoding) {
                                builder.setText(field: key, value: text)
                            }
                        }
                    }
                }
            }
            offset = payloadEnd
        }

        return builder.build()
    }

    private static func parseID3Picture(_ bytes: Data, version: Int, builder: TagBuilder) {
        guard bytes.count >= 5 else { return }
        let encoding = bytes[bytes.startIndex]
        guard encoding <= 3 else { return }

        var mime: String?
        var typePos = 4
        if version != 2 {
            var pos = 1
            while pos < bytes.count && bytes[bytes.startIndex + pos] != 0 {
                pos += 1
            }
            guard pos < bytes.count else { return }
            let mimeStr = ascii(bytes, offset: 1, length: pos - 1)
            if mimeStr == "-->" { return } // external URI, not embedded
            mime = mimeStr.isEmpty ? nil : mimeStr
            typePos = pos + 1
        } else {
            let fmt = ascii(bytes, offset: 1, length: 3)
            if fmt == "-->" { return }
            mime = fmt.uppercased() == "PNG" ? "image/png" : "image/jpeg"
        }

        guard typePos < bytes.count else { return }
        let pictureType = Int(bytes[bytes.startIndex + typePos])
        let step = (encoding == 1 || encoding == 2) ? 2 : 1
        var pos = typePos + 1
        // Handle real-world UTF-16 APIC frames whose empty description was written as a single 0x00 byte
        // immediately followed by JPEG/PNG/WebP/GIF magic bytes.
        if step == 2, pos < bytes.count, bytes[bytes.startIndex + pos] == 0,
           startsWithKnownImageMagic(bytes, at: pos + 1) {
            let imageData = bytes.subdata(in: (pos + 1)..<bytes.count)
            builder.setImage(type: pictureType, mime: mime, bytes: imageData)
            return
        }
        while pos + step <= bytes.count {
            let isNull = bytes[bytes.startIndex + pos] == 0 && (step == 1 || bytes[bytes.startIndex + pos + 1] == 0)
            if isNull {
                let imageStart = pos + step
                if imageStart < bytes.count {
                    let imageData = bytes.subdata(in: imageStart..<bytes.count)
                    builder.setImage(type: pictureType, mime: mime, bytes: imageData)
                }
                return
            }
            pos += step
        }
    }

    private static func parseID3USLT(_ data: Data) -> String? {
        guard data.count >= 5 else { return nil }
        let encoding = data[data.startIndex]
        guard encoding <= 3 else { return nil }
        // Skip encoding (1 byte) + language (3 bytes) + null-terminated content descriptor
        let step = (encoding == 1 || encoding == 2) ? 2 : 1
        var pos = 4
        while pos + step <= data.count {
            let isNull = data[data.startIndex + pos] == 0 && (step == 1 || data[data.startIndex + pos + 1] == 0)
            if isNull {
                let textStart = pos + step
                guard textStart < data.count else { return nil }
                return decodeID3String(data.subdata(in: textStart..<data.count), encoding: encoding)
            }
            pos += step
        }
        return nil
    }

    private static func parseID3SYLT(_ data: Data) -> [TimedLyric] {
        // Format 2 = milliseconds, Content Type 1 = lyrics
        guard data.count >= 8 else { return [] }
        let encoding = data[data.startIndex]
        guard encoding <= 3, data[data.startIndex + 4] == 2, data[data.startIndex + 5] == 1 else { return [] }
        let step = (encoding == 1 || encoding == 2) ? 2 : 1

        func readNullTerminated(from start: Int) -> (String, Int)? {
            var pos = start
            while pos + step <= data.count {
                let isNull = data[data.startIndex + pos] == 0 && (step == 1 || data[data.startIndex + pos + 1] == 0)
                if isNull {
                    let slice = data.subdata(in: start..<pos)
                    let str = decodeID3String(slice, encoding: encoding) ?? ""
                    return (str, pos + step)
                }
                pos += step
            }
            return nil
        }

        guard let (_, afterDesc) = readNullTerminated(from: 6) else { return [] }
        var pos = afterDesc
        var events: [TimedLyric] = []
        while pos < data.count && events.count < 10_000 {
            guard let (text, afterText) = readNullTerminated(from: pos),
                  afterText + 4 <= data.count else {
                return []
            }
            let ms = Int64(bigEndianUInt32(data, offset: afterText))
            if let last = events.last, ms < last.startMs { return [] }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                events.append(TimedLyric(startMs: ms, text: trimmed))
            }
            pos = afterText + 4
        }
        return events
    }

    private static func decodeID3String(_ bytes: Data, encoding: UInt8) -> String? {
        guard !bytes.isEmpty else { return "" }
        let result: String?
        switch encoding {
        case 0:
            result = String(data: bytes, encoding: .isoLatin1)
        case 1:
            if bytes.count >= 2 && bytes[bytes.startIndex] == 0xFF && bytes[bytes.startIndex + 1] == 0xFE {
                result = String(data: bytes.subdata(in: 2..<bytes.count), encoding: .utf16LittleEndian)
            } else if bytes.count >= 2 && bytes[bytes.startIndex] == 0xFE && bytes[bytes.startIndex + 1] == 0xFF {
                result = String(data: bytes.subdata(in: 2..<bytes.count), encoding: .utf16BigEndian)
            } else {
                result = String(data: bytes, encoding: .utf16) ?? String(data: bytes, encoding: .utf16LittleEndian)
            }
        case 2:
            result = String(data: bytes, encoding: .utf16BigEndian)
        case 3:
            result = String(data: bytes, encoding: .utf8)
        default:
            result = nil
        }
        return result?.replacingOccurrences(of: "\u{FEFF}", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    private static func unsynchronise(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        let bytes = [UInt8](data)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            out.append(b)
            i += 1
            if b == 0xFF && i < bytes.count && bytes[i] == 0x00 {
                i += 1
            }
        }
        return out
    }

    // MARK: - FLAC

    private static func parseFLAC(handle: FileHandle) -> EmbeddedAudioTagData {
        guard let magic = try? handle.read(upToCount: 4), ascii(magic, offset: 0, length: 4) == "fLaC" else {
            return EmbeddedAudioTagData()
        }
        let builder = TagBuilder()
        var traversed = 4
        let maxHeaders = 32 * 1024 * 1024

        for _ in 0..<256 {
            guard let blockHeader = try? handle.read(upToCount: 4), blockHeader.count == 4 else { break }
            let isLast = (blockHeader[0] & 0x80) != 0
            let blockType = blockHeader[0] & 0x7F
            let length = bigEndianInt(blockHeader, offset: 1, length: 3)
            guard length >= 0 else { break }
            traversed += 4 + length
            if traversed > maxHeaders { break }

            switch blockType {
            case 0 where length == 34:
                if let info = try? handle.read(upToCount: 34), info.count == 34 {
                    parseFLACStreamInfo(info, builder: builder)
                } else { return builder.build() }
            case 4 where length > 0 && length <= maxTagBytes:
                if let commentData = try? handle.read(upToCount: length), commentData.count == length {
                    parseVorbisComments(commentData, offset: 0, builder: builder)
                } else { return builder.build() }
            case 6 where length > 0 && length <= maxTagBytes:
                if let picData = try? handle.read(upToCount: length), picData.count == length {
                    parseFLACPicture(picData, builder: builder)
                } else { return builder.build() }
            default:
                if length > 0 {
                    let current = handle.offsetInFile
                    try? handle.seek(toOffset: current + UInt64(length))
                }
            }

            if isLast { break }
        }
        return builder.build()
    }

    private static func parseFLAC(data: Data) -> EmbeddedAudioTagData {
        guard data.count >= 8, ascii(data, offset: 0, length: 4) == "fLaC" else {
            return EmbeddedAudioTagData()
        }
        let builder = TagBuilder()
        var offset = 4

        for _ in 0..<256 {
            guard offset + 4 <= data.count else { break }
            let headerByte = data[data.startIndex + offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let length = bigEndianInt(data, offset: offset + 1, length: 3)
            offset += 4
            guard length >= 0, offset + length <= data.count else { break }

            switch blockType {
            case 0 where length == 34:
                parseFLACStreamInfo(data.subdata(in: offset..<(offset + 34)), builder: builder)
            case 4 where length > 0 && length <= maxTagBytes:
                parseVorbisComments(data.subdata(in: offset..<(offset + length)), offset: 0, builder: builder)
            case 6 where length > 0 && length <= maxTagBytes:
                parseFLACPicture(data.subdata(in: offset..<(offset + length)), builder: builder)
            default:
                break
            }
            offset += length
            if isLast { break }
        }
        return builder.build()
    }

    private static func parseFLACStreamInfo(_ info: Data, builder: TagBuilder) {
        guard info.count >= 18 else { return }
        let sampleRate = (Int(info[info.startIndex + 10]) << 12) |
            (Int(info[info.startIndex + 11]) << 4) |
            (Int(info[info.startIndex + 12]) >> 4)
        var samples: Int64 = Int64(info[info.startIndex + 13] & 0x0F)
        for i in 14...17 {
            samples = (samples << 8) | Int64(info[info.startIndex + i])
        }
        if sampleRate > 0 && samples > 0 {
            builder.durationMs = samples * 1000 / Int64(sampleRate)
        }
    }

    private static func parseFLACPicture(_ bytes: Data, builder: TagBuilder) {
        var at = 0
        func nextInt() -> Int? {
            guard at + 4 <= bytes.count else { return nil }
            let val = bigEndianInt(bytes, offset: at, length: 4)
            at += 4
            return val >= 0 ? val : nil
        }
        guard let picType = nextInt(),
              let mimeLen = nextInt(),
              (0...128).contains(mimeLen),
              at + mimeLen <= bytes.count else { return }
        let mimeRaw = mimeLen > 0 ? ascii(bytes, offset: at, length: mimeLen) : ""
        if mimeRaw == "-->" { return }
        let mime: String? = mimeRaw.isEmpty ? nil : mimeRaw
        at += mimeLen
        guard let descLen = nextInt(), at + descLen <= bytes.count else { return }
        at += descLen
        guard at + 16 <= bytes.count else { return }
        at += 16 // width, height, depth, indexed colors
        guard let dataLen = nextInt(), dataLen > 0, at + dataLen <= bytes.count else { return }
        builder.setImage(type: picType, mime: mime, bytes: bytes.subdata(in: at..<(at + dataLen)))
    }

    private static func parseVorbisComments(_ bytes: Data, offset startOffset: Int, builder: TagBuilder) {
        var at = startOffset
        func nextLEInt() -> Int? {
            guard at + 4 <= bytes.count else { return nil }
            let val = littleEndianUInt32(bytes, offset: at)
            at += 4
            return Int(exactly: val)
        }
        guard let vendorLen = nextLEInt(), at + vendorLen <= bytes.count else { return }
        at += vendorLen
        guard let count = nextLEInt(), count <= 10_000 else { return }
        for _ in 0..<count {
            guard let entryLen = nextLEInt(), entryLen > 0, at + entryLen <= bytes.count else { return }
            let entryEnd = at + entryLen
            let maxKeyEnd = min(entryEnd, at + 40)
            var eqPos = at
            while eqPos < maxKeyEnd && bytes[bytes.startIndex + eqPos] != UInt8(ascii: "=") {
                eqPos += 1
            }
            if eqPos < maxKeyEnd {
                let key = ascii(bytes, offset: at, length: eqPos - at)
                let valStart = eqPos + 1
                let valLen = entryEnd - valStart
                if key.caseInsensitiveCompare("METADATA_BLOCK_PICTURE") == .orderedSame && valLen <= maxTagBytes {
                    let b64 = ascii(bytes, offset: valStart, length: valLen)
                    if let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                        parseFLACPicture(decoded, builder: builder)
                    }
                } else if valLen <= maxLyricBytes,
                          let value = String(data: bytes.subdata(in: valStart..<entryEnd), encoding: .utf8) {
                    builder.setText(field: key, value: value)
                }
            }
            at = entryEnd
        }
    }

    // MARK: - OGG (Vorbis / Opus)

    private static func parseOGG(_ data: Data) -> EmbeddedAudioTagData {
        let builder = TagBuilder()
        var offset = 0
        var trackedSerial: UInt32?
        var packetIndex = 0
        var currentPacket = Data()
        var pages = 0

        while offset + 27 <= data.count && pages < 300 {
            guard ascii(data, offset: offset, length: 4) == "OggS" else { break }
            pages += 1
            guard data[data.startIndex + offset + 4] == 0 else { break }
            let serial = littleEndianUInt32(data, offset: offset + 14)
            let pageSegments = Int(data[data.startIndex + offset + 26])
            let segTableStart = offset + 27
            let payloadStart = segTableStart + pageSegments
            guard payloadStart <= data.count else { break }

            if trackedSerial == nil { trackedSerial = serial }
            var cursor = payloadStart

            for i in 0..<pageSegments {
                let segLen = Int(data[data.startIndex + segTableStart + i])
                guard cursor + segLen <= data.count else { return builder.build() }
                if serial == trackedSerial {
                    if currentPacket.count + segLen > maxTagBytes || packetIndex > 2 {
                        return builder.build()
                    }
                    currentPacket.append(data.subdata(in: cursor..<(cursor + segLen)))
                    if segLen < 255 {
                        if packetIndex == 0 {
                            let isOpus = currentPacket.count >= 8 && ascii(currentPacket, offset: 0, length: 8) == "OpusHead"
                            let isVorbis = currentPacket.count >= 7 && currentPacket[0] == 1 && ascii(currentPacket, offset: 1, length: 6) == "vorbis"
                            if !isOpus && !isVorbis { return builder.build() }
                        } else if packetIndex == 1 {
                            if currentPacket.count >= 8 && ascii(currentPacket, offset: 0, length: 8) == "OpusTags" {
                                parseVorbisComments(currentPacket, offset: 8, builder: builder)
                            } else if currentPacket.count >= 7 && currentPacket[0] == 3 && ascii(currentPacket, offset: 1, length: 6) == "vorbis" {
                                parseVorbisComments(currentPacket, offset: 7, builder: builder)
                            }
                            return builder.build()
                        }
                        currentPacket.removeAll(keepingCapacity: true)
                        packetIndex += 1
                    }
                }
                cursor += segLen
            }
            offset = cursor
        }
        return builder.build()
    }

    // MARK: - WAV (RIFF INFO + Embedded ID3 Chunk)

    private static func parseWAVE(handle: FileHandle) -> EmbeddedAudioTagData {
        guard let header = try? handle.read(upToCount: 12),
              header.count == 12,
              ascii(header, offset: 0, length: 4) == "RIFF",
              ascii(header, offset: 8, length: 4) == "WAVE" else {
            return EmbeddedAudioTagData()
        }
        let riffSize = UInt64(littleEndianUInt32(header, offset: 4))
        guard riffSize >= 4 else { return EmbeddedAudioTagData() }

        let builder = TagBuilder()
        let fileEnd = (try? handle.seekToEnd()) ?? (riffSize + 8)
        try? handle.seek(toOffset: 12)

        var byteRate: UInt32 = 0
        var dataChunkSize: UInt64 = 0
        var chunksScanned = 0

        while chunksScanned < 2048 {
            let pos = handle.offsetInFile
            guard pos + 8 <= fileEnd else { break }
            guard let chunkHeader = try? handle.read(upToCount: 8), chunkHeader.count == 8 else { break }
            chunksScanned += 1

            let chunkId = ascii(chunkHeader, offset: 0, length: 4)
            let chunkLen = UInt64(littleEndianUInt32(chunkHeader, offset: 4))
            let paddedLen = chunkLen + (chunkLen & 1)
            let payloadStart = pos + 8
            guard payloadStart + chunkLen <= fileEnd else { break }

            switch chunkId {
            case "fmt " where chunkLen >= 16:
                if let fmtData = try? handle.read(upToCount: 16), fmtData.count == 16 {
                    byteRate = littleEndianUInt32(fmtData, offset: 8)
                }
            case "data":
                dataChunkSize = chunkLen
            case "LIST" where chunkLen >= 4 && chunkLen <= 512 * 1024:
                if let listData = try? handle.read(upToCount: Int(chunkLen)), listData.count == Int(chunkLen) {
                    parseWaveListInfo(listData, builder: builder)
                }
            case "id3 ", "ID3 ":
                if chunkLen >= 10 && chunkLen <= UInt64(maxTagBytes),
                   let id3Payload = try? handle.read(upToCount: Int(chunkLen)),
                   id3Payload.count == Int(chunkLen) {
                    mergeID3(parseID3(id3Payload), into: builder)
                }
            default:
                break
            }

            let nextOffset = payloadStart + paddedLen
            guard nextOffset <= fileEnd else { break }
            try? handle.seek(toOffset: nextOffset)
        }

        if builder.durationMs == nil && byteRate > 0 && dataChunkSize > 0 {
            builder.durationMs = Int64(dataChunkSize * 1000 / UInt64(byteRate))
        }
        return builder.build()
    }

    private static func parseWAVE(data: Data) -> EmbeddedAudioTagData {
        guard data.count >= 12,
              ascii(data, offset: 0, length: 4) == "RIFF",
              ascii(data, offset: 8, length: 4) == "WAVE" else {
            return EmbeddedAudioTagData()
        }
        let builder = TagBuilder()
        var offset = 12
        var byteRate: UInt32 = 0
        var dataChunkSize: UInt64 = 0

        while offset + 8 <= data.count {
            let chunkId = ascii(data, offset: offset, length: 4)
            let chunkLen = Int(littleEndianUInt32(data, offset: offset + 4))
            offset += 8
            guard chunkLen >= 0, offset + chunkLen <= data.count else { break }
            let paddedLen = chunkLen + (chunkLen & 1)

            switch chunkId {
            case "fmt " where chunkLen >= 16:
                byteRate = littleEndianUInt32(data, offset: offset + 8)
            case "data":
                dataChunkSize = UInt64(chunkLen)
            case "LIST" where chunkLen >= 4 && chunkLen <= 512 * 1024:
                parseWaveListInfo(data.subdata(in: offset..<(offset + chunkLen)), builder: builder)
            case "id3 ", "ID3 ":
                if chunkLen >= 10 && chunkLen <= maxTagBytes {
                    mergeID3(parseID3(data.subdata(in: offset..<(offset + chunkLen))), into: builder)
                }
            default:
                break
            }

            guard offset + paddedLen <= data.count else { break }
            offset += paddedLen
        }

        if builder.durationMs == nil && byteRate > 0 && dataChunkSize > 0 {
            builder.durationMs = Int64(dataChunkSize * 1000 / UInt64(byteRate))
        }
        return builder.build()
    }

    private static func parseWaveListInfo(_ listData: Data, builder: TagBuilder) {
        guard listData.count >= 4, ascii(listData, offset: 0, length: 4) == "INFO" else { return }
        var pos = 4
        while pos + 8 <= listData.count {
            let subId = ascii(listData, offset: pos, length: 4)
            let subLen = Int(littleEndianUInt32(listData, offset: pos + 4))
            pos += 8
            guard subLen >= 0, pos + subLen <= listData.count else { break }
            if subLen <= maxFieldLength * 4,
               ["INAM", "IART", "IPRD"].contains(subId) {
                let raw = listData.subdata(in: pos..<(pos + subLen))
                if let str = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) {
                    builder.setText(field: subId, value: str)
                }
            }
            let padded = subLen + (subLen & 1)
            guard pos + padded <= listData.count else { break }
            pos += padded
        }
    }

    private static func mergeID3(_ id3: EmbeddedAudioTagData, into builder: TagBuilder) {
        if let t = id3.title { builder.setText(field: "TITLE", value: t) }
        if let a = id3.artist { builder.setText(field: "ARTIST", value: a) }
        if let al = id3.album { builder.setText(field: "ALBUM", value: al) }
        if let art = id3.artworkData {
            builder.setImage(type: 3, mime: id3.artworkMimeType, bytes: art)
        }
        if let uslt = id3.unsyncedLyrics {
            builder.setText(field: "USLT", value: uslt)
        }
        if !id3.syncedLyrics.isEmpty && builder.syncedLyrics.isEmpty {
            builder.syncedLyrics = id3.syncedLyrics
        }
    }

    // MARK: - M4A / MP4 / AAC Atoms

    private static func parseMP4(handle: FileHandle) -> EmbeddedAudioTagData {
        let fileEnd = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: 0)
        guard fileEnd >= 16 else { return EmbeddedAudioTagData() }

        let builder = TagBuilder()
        var offset: UInt64 = 0

        // Locate top-level `moov` atom without reading `mdat`
        while offset + 8 <= fileEnd {
            try? handle.seek(toOffset: offset)
            guard let hdr = try? handle.read(upToCount: 8), hdr.count == 8 else { break }
            let size32 = UInt64(bigEndianUInt32(hdr, offset: 0))
            let type = ascii(hdr, offset: 4, length: 4)
            var atomSize = size32
            var headerLen: UInt64 = 8
            if size32 == 1 {
                guard let ext = try? handle.read(upToCount: 8), ext.count == 8 else { break }
                atomSize = bigEndianUInt64(ext, offset: 0)
                headerLen = 16
            } else if size32 == 0 {
                atomSize = fileEnd - offset
            }
            guard atomSize >= headerLen, offset + atomSize <= fileEnd else { break }

            if type == "moov" {
                let payloadLen = atomSize - headerLen
                if payloadLen <= UInt64(maxTagBytes) {
                    if let moovData = try? handle.read(upToCount: Int(payloadLen)), moovData.count == Int(payloadLen) {
                        parseMP4Container(moovData, start: 0, end: moovData.count, builder: builder)
                    }
                }
                break
            }
            offset += atomSize
        }
        return builder.build()
    }

    private static func parseMP4(data: Data) -> EmbeddedAudioTagData {
        let builder = TagBuilder()
        parseMP4Container(data, start: 0, end: data.count, builder: builder)
        return builder.build()
    }

    private static func parseMP4Container(_ data: Data, start: Int, end: Int, builder: TagBuilder) {
        var offset = start
        while offset + 8 <= end {
            let size32 = Int(bigEndianUInt32(data, offset: offset))
            let type = latin1(data, offset: offset + 4, length: 4)
            var atomSize = size32
            var headerLen = 8
            if size32 == 1 {
                guard offset + 16 <= end else { break }
                let size64 = bigEndianUInt64(data, offset: offset + 8)
                guard size64 <= UInt64(end - offset) else { break }
                atomSize = Int(size64)
                headerLen = 16
            } else if size32 == 0 {
                atomSize = end - offset
            }
            guard atomSize >= headerLen, offset + atomSize <= end else { break }
            let payloadStart = offset + headerLen
            let payloadEnd = offset + atomSize

            switch type {
            case "moov", "udta":
                parseMP4Container(data, start: payloadStart, end: payloadEnd, builder: builder)
            case "meta":
                // ISO BMFF `meta` box usually has 4 bytes version+flags before child atoms,
                // while QuickTime-style `meta` starts child atoms immediately at `payloadStart`.
                if payloadStart + 8 <= payloadEnd,
                   ["hdlr", "ilst", "keys", "mhdr", "free"].contains(ascii(data, offset: payloadStart + 4, length: 4)) {
                    parseMP4Container(data, start: payloadStart, end: payloadEnd, builder: builder)
                } else if payloadStart + 4 <= payloadEnd {
                    parseMP4Container(data, start: payloadStart + 4, end: payloadEnd, builder: builder)
                }
            case "ilst":
                parseMP4Ilst(data, start: payloadStart, end: payloadEnd, builder: builder)
            case "mvhd":
                parseMP4Mvhd(data, start: payloadStart, end: payloadEnd, builder: builder)
            default:
                break
            }
            offset = payloadEnd
        }
    }

    private static func parseMP4Mvhd(_ data: Data, start: Int, end: Int, builder: TagBuilder) {
        guard start + 20 <= end else { return }
        let version = data[data.startIndex + start]
        if version == 0 {
            guard start + 20 <= end else { return }
            let timescale = UInt64(bigEndianUInt32(data, offset: start + 12))
            let duration = UInt64(bigEndianUInt32(data, offset: start + 16))
            if timescale > 0 && duration > 0 {
                builder.durationMs = Int64(duration * 1000 / timescale)
            }
        } else if version == 1 {
            guard start + 32 <= end else { return }
            let timescale = UInt64(bigEndianUInt32(data, offset: start + 20))
            let duration = bigEndianUInt64(data, offset: start + 24)
            if timescale > 0 && duration > 0 {
                builder.durationMs = Int64(duration * 1000 / timescale)
            }
        }
    }

    private static func parseMP4Ilst(_ data: Data, start: Int, end: Int, builder: TagBuilder) {
        var offset = start
        while offset + 8 <= end {
            let atomSize = Int(bigEndianUInt32(data, offset: offset))
            guard atomSize >= 8, offset + atomSize <= end else { break }
            let atomType = latin1(data, offset: offset + 4, length: 4)
            let atomEnd = offset + atomSize

            // Search child `data` atom (allow 8..15 byte non-`data` atoms like `free`/`mean`/`name`)
            var childOffset = offset + 8
            while childOffset + 8 <= atomEnd {
                let childSize = Int(bigEndianUInt32(data, offset: childOffset))
                guard childSize >= 8, childOffset + childSize <= atomEnd else { break }
                let childType = ascii(data, offset: childOffset + 4, length: 4)
                if childType == "data", childSize >= 16 {
                    let dataType = bigEndianUInt32(data, offset: childOffset + 8) & 0x00FFFFFF
                    let valueStart = childOffset + 16
                    let valueEnd = childOffset + childSize
                    let valueBytes = data.subdata(in: valueStart..<valueEnd)
                    let decodedText: String? = (dataType == 2)
                        ? String(data: valueBytes, encoding: .utf16BigEndian)
                        : String(data: valueBytes, encoding: .utf8)

                    switch atomType {
                    case "\u{00A9}nam":
                        if let text = decodedText { builder.setText(field: "TITLE", value: text) }
                        childOffset = atomEnd
                        continue
                    case "\u{00A9}ART":
                        if let text = decodedText { builder.setText(field: "ARTIST", value: text) }
                        childOffset = atomEnd
                        continue
                    case "aART":
                        if let text = decodedText { builder.setText(field: "ALBUMARTIST", value: text) }
                        childOffset = atomEnd
                        continue
                    case "\u{00A9}alb":
                        if let text = decodedText { builder.setText(field: "ALBUM", value: text) }
                        childOffset = atomEnd
                        continue
                    case "\u{00A9}lyr":
                        if let text = decodedText { builder.setText(field: "LYRICS", value: text) }
                        childOffset = atomEnd
                        continue
                    case "covr":
                        if !valueBytes.isEmpty {
                            let mime: String? = (dataType == 14) ? "image/png" : (dataType == 13 ? "image/jpeg" : nil)
                            builder.setImage(type: 3, mime: mime, bytes: valueBytes)
                            childOffset = atomEnd
                            continue
                        }
                    default:
                        break
                    }
                }
                childOffset += childSize
            }
            offset = atomEnd
        }
    }

    // MARK: - Byte Reading Helpers

    private static func ascii(_ data: Data, offset: Int, length: Int) -> String {
        guard offset >= 0, length >= 0, offset + length <= data.count else { return "" }
        let slice = data.subdata(in: offset..<(offset + length))
        return String(data: slice, encoding: .ascii) ?? String(data: slice, encoding: .isoLatin1) ?? ""
    }

    private static func latin1(_ data: Data, offset: Int, length: Int) -> String {
        guard offset >= 0, length >= 0, offset + length <= data.count else { return "" }
        return String(data: data.subdata(in: offset..<(offset + length)), encoding: .isoLatin1) ?? ""
    }

    private static func syncSafeInt(_ data: Data, offset: Int, length: Int) -> Int {
        guard offset >= 0, offset + length <= data.count else { return -1 }
        var result: Int64 = 0
        for i in 0..<length {
            let b = data[data.startIndex + offset + i]
            if b > 127 { return -1 }
            result = (result << 7) | Int64(b)
        }
        return result <= Int64(Int.max) ? Int(result) : -1
    }

    private static func bigEndianInt(_ data: Data, offset: Int, length: Int) -> Int {
        guard offset >= 0, offset + length <= data.count else { return -1 }
        var result: Int64 = 0
        for i in 0..<length {
            result = (result << 8) | Int64(data[data.startIndex + offset + i])
        }
        return result <= Int64(Int.max) ? Int(result) : -1
    }

    private static func bigEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        let s = data.startIndex + offset
        return (UInt32(data[s]) << 24) |
            (UInt32(data[s + 1]) << 16) |
            (UInt32(data[s + 2]) << 8) |
            UInt32(data[s + 3])
    }

    private static func bigEndianUInt64(_ data: Data, offset: Int) -> UInt64 {
        guard offset >= 0, offset + 8 <= data.count else { return 0 }
        let s = data.startIndex + offset
        var val: UInt64 = 0
        for i in 0..<8 {
            val = (val << 8) | UInt64(data[s + i])
        }
        return val
    }

    private static func littleEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        let s = data.startIndex + offset
        return UInt32(data[s]) |
            (UInt32(data[s + 1]) << 8) |
            (UInt32(data[s + 2]) << 16) |
            (UInt32(data[s + 3]) << 24)
    }

    private static func isValidNextFrameBoundary(_ body: Data, offset: Int) -> Bool {
        if offset == body.count { return true }
        guard offset < body.count else { return false }
        // Require a genuine zero-padding run (up to 16 bytes or end of tag) so a lone 0x00 inside JPEG data doesn't false-match
        if body[body.startIndex + offset] == 0 {
            let checkEnd = min(offset + 16, body.count)
            return (offset..<checkEnd).allSatisfy { body[body.startIndex + $0] == 0 }
        }
        guard offset + 4 <= body.count else { return false }
        let nextKey = ascii(body, offset: offset, length: 4)
        return nextKey.count == 4 && nextKey.unicodeScalars.allSatisfy { ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") }
    }

    private static func startsWithKnownImageMagic(_ data: Data, at offset: Int) -> Bool {
        guard offset + 4 <= data.count else { return false }
        let s = data.startIndex + offset
        let b0 = data[s], b1 = data[s + 1], b2 = data[s + 2], b3 = data[s + 3]
        if b0 == 0xFF && b1 == 0xD8 { return true } // JPEG
        if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return true } // PNG
        if b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 { return true } // RIFF/WebP
        if b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38 { return true } // GIF
        return false
    }

    private static func detectImageMime(_ data: Data) -> String? {
        guard data.count >= 4 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return "image/png" }
        if b0 == 0xFF && b1 == 0xD8 { return "image/jpeg" }
        if b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 { return "image/webp" }
        if b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38 { return "image/gif" }
        return nil
    }
}
