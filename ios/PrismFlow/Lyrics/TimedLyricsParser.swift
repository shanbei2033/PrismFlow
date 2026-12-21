import Foundation

// MARK: - Timed Lyrics Parsers (LRC, Enhanced LRC, Plain YRC, Plain QRC)

private enum LyricPatterns {
    static let rowStamp = try! NSRegularExpression(pattern: #"\[(\d{1,4}):([0-5]\d)(?:[.:](\d{1,3}))?\]"#)
    static let wordStamp = try! NSRegularExpression(pattern: #"<(\d{1,4}):([0-5]\d)(?:[.:](\d{1,3}))?>"#)
    static let fileOffset = try! NSRegularExpression(pattern: #"(?im)^\[offset:([+-]?\d{1,8})\]\s*$"#)
    static let metadataTag = try! NSRegularExpression(pattern: #"^\[[a-zA-Z]{1,12}:[^\]]*\]$"#)

    // NetEase YRC
    static let yrcLine = try! NSRegularExpression(pattern: #"^\[([0-9]{1,8}),[0-9]{1,8}\]"#)
    static let yrcTag = try! NSRegularExpression(pattern: #"\(([0-9]{1,8}),([0-9]{1,8}),[0-9]{1,8}\)"#)

    // QQ QRC
    static let qrcRow = try! NSRegularExpression(pattern: #"^\[(\d{1,8}),(\d{1,8})\](.*)$"#)
    static let qrcWordTime = try! NSRegularExpression(pattern: #"\((\d{1,8}),(\d{1,8})\)"#)
    static let qrcAttribute = try! NSRegularExpression(pattern: #"\bLyricContent\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: .caseInsensitive)
    static let qrcCdata = try! NSRegularExpression(pattern: #"<LyricContent>\s*<!\[CDATA\[([\s\S]*?)\]\]>\s*</LyricContent>"#, options: .caseInsensitive)
    static let htmlEscape = try! NSRegularExpression(pattern: #"&(#(?:[0-9]{1,7}|[xX][0-9a-fA-F]{1,6})|amp|lt|gt|quot|apos);"#)
}

private let maxLyricBytes = 512 * 1024
private let maxWordLyricChars = 96 * 1024
private let maxWordLyricLines = 2_000
public let maxTrackLimitMs: Int64 = 3_602_000

private func parseStampMillis(match: NSTextCheckingResult, in text: String) -> Int64? {
    guard match.numberOfRanges >= 4,
          let mRange = Range(match.range(at: 1), in: text),
          let sRange = Range(match.range(at: 2), in: text),
          let mins = Int64(text[mRange]),
          let secs = Int64(text[sRange]) else {
        return nil
    }
    var fracStr = ""
    if match.range(at: 3).location != NSNotFound, let fRange = Range(match.range(at: 3), in: text) {
        fracStr = String(text[fRange])
    }
    while fracStr.count < 3 { fracStr.append("0") }
    let millis = Int64(fracStr.prefix(3)) ?? 0
    return (mins * 60 + secs) * 1_000 + millis
}

private func parseEnhancedLine(raw: TimedLyric, nextMs: Int64?, offsetMs: Int64) -> TimedLyric {
    guard raw.text.contains("<") else { return raw }
    let fullRange = NSRange(raw.text.startIndex..<raw.text.endIndex, in: raw.text)
    let marks = Array(LyricPatterns.wordStamp.matches(in: raw.text, range: fullRange).prefix(1026))
    if marks.isEmpty { return raw }

    let plainText = LyricPatterns.wordStamp
        .stringByReplacingMatches(in: raw.text, range: fullRange, withTemplate: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let plain = TimedLyric(startMs: raw.startMs, text: plainText, translation: raw.translation, words: [])

    guard marks.count <= 1025,
          let firstRange = Range(marks[0].range, in: raw.text),
          raw.text[..<firstRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return plain
    }

    var parts: [TimedLyricWord] = []
    for (i, mark) in marks.enumerated() {
        guard let markRange = Range(mark.range, in: raw.text),
              let markMs = parseStampMillis(match: mark, in: raw.text) else {
            return plain
        }
        let following = (i + 1 < marks.count) ? marks[i + 1] : nil
        let endIdx: String.Index
        if let following, let fRange = Range(following.range, in: raw.text) {
            endIdx = fRange.lowerBound
        } else {
            endIdx = raw.text.endIndex
        }
        let segment = String(raw.text[markRange.upperBound..<endIdx])
        if segment.isEmpty { continue }

        let start = max(0, markMs + offsetMs)
        let end: Int64
        if let following, let fMs = parseStampMillis(match: following, in: raw.text) {
            end = fMs + offsetMs
        } else if let nextMs {
            end = nextMs
        } else {
            return plain
        }
        let strictNextBound = nextMs != nil && nextMs! > raw.startMs && start >= nextMs!
        if end <= start || start < raw.startMs || strictNextBound ||
            (parts.last.map { start < $0.startMs } ?? false) {
            return plain
        }
        parts.append(TimedLyricWord(startMs: start, endMs: end, text: segment))
    }

    return parts.isEmpty ? plain : TimedLyric(startMs: plain.startMs, text: plain.text, translation: plain.translation, words: parts)
}

/// Parses real LRC and enhanced LRC timestamps. Plain text never gets invented timestamps.
public func parseLrc(_ contents: String) -> [TimedLyric] {
    guard contents.count <= maxLyricBytes else { return [] }
    let fullNSRange = NSRange(contents.startIndex..<contents.endIndex, in: contents)
    let offsetMs: Int64 = {
        guard let match = LyricPatterns.fileOffset.firstMatch(in: contents, range: fullNSRange),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: contents),
              let val = Int64(contents[r]) else { return 0 }
        return val
    }()

    var remaining = maxLyricBytes
    var raw: [TimedLyric] = []

    for substring in contents.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
        let line = String(substring)
        let nsLine = line as NSString
        var cursor = 0
        var matches: [NSTextCheckingResult] = []
        while cursor < nsLine.length && matches.count < 128 {
            while cursor < nsLine.length {
                let code = nsLine.character(at: cursor)
                if code == 32 || code == 9 || code == 13 || code == 10 {
                    cursor += 1
                } else {
                    break
                }
            }
            if cursor >= nsLine.length { break }
            guard let m = LyricPatterns.rowStamp.firstMatch(
                in: line,
                options: [.anchored],
                range: NSRange(location: cursor, length: nsLine.length - cursor)
            ) else { break }
            matches.append(m)
            cursor = m.range.location + m.range.length
        }
        if matches.isEmpty { continue }
        guard let lastRange = Range(matches[matches.count - 1].range, in: line) else { continue }
        let text = String(line[lastRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        for m in matches {
            guard text.count <= remaining, let ts = parseStampMillis(match: m, in: line) else { continue }
            remaining -= text.count
            raw.append(TimedLyric(startMs: max(0, ts + offsetMs), text: text))
            if raw.count >= 10_000 { break }
        }
        if raw.count >= 10_000 { break }
    }

    raw.sort { $0.startMs < $1.startMs }

    return raw.enumerated().map { (i, line) in
        var nextDistinctMs: Int64?
        if i + 1 < raw.count {
            for j in (i + 1)..<raw.count where raw[j].startMs > line.startMs {
                nextDistinctMs = raw[j].startMs
                break
            }
        }
        return parseEnhancedLine(raw: line, nextMs: nextDistinctMs, offsetMs: offsetMs)
    }
}

/// Parses NetEase plaintext YRC format: `[lineStart,lineDur](wordStart,wordDur,0)word...`
public func parsePlainYrc(_ contents: String, maxMs: Int64 = maxTrackLimitMs) -> [TimedLyric] {
    guard contents.count <= maxWordLyricChars else { return [] }
    let stripped = contents.hasPrefix("\u{FEFF}") ? String(contents.dropFirst()) : contents
    var result: [TimedLyric] = []

    for sub in stripped.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
        let line = String(sub).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { continue }
        let lineRange = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let mark = LyricPatterns.yrcLine.firstMatch(in: line, range: lineRange),
              let startRange = Range(mark.range(at: 1), in: line),
              let start = Int64(line[startRange]),
              start <= maxMs else { continue }

        let afterMarkLoc = mark.range.location + mark.range.length
        let searchRange = NSRange(location: afterMarkLoc, length: lineRange.length - afterMarkLoc)
        let tags = LyricPatterns.yrcTag.matches(in: line, range: searchRange)
        guard (1...512).contains(tags.count) else { continue }

        var words: [TimedLyricWord] = []
        var valid = true
        for (idx, tag) in tags.enumerated() {
            guard let atRange = Range(tag.range(at: 1), in: line),
                  let durRange = Range(tag.range(at: 2), in: line),
                  let tagFull = Range(tag.range, in: line),
                  let at = Int64(line[atRange]),
                  let rawLen = Int64(line[durRange]) else {
                valid = false
                break
            }
            let length = max(10, rawLen)
            let nextStart: String.Index
            if idx + 1 < tags.count, let nextRange = Range(tags[idx + 1].range, in: line) {
                nextStart = nextRange.lowerBound
            } else {
                nextStart = line.endIndex
            }
            let word = String(line[tagFull.upperBound..<nextStart])
            let minAllowed = words.last?.startMs ?? start
            if at < minAllowed || at + length > maxMs || containsForbiddenControl(word) {
                valid = false
                break
            }
            if !word.isEmpty {
                words.append(TimedLyricWord(startMs: at, endMs: at + length, text: word))
            }
        }
        guard valid, words.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            continue
        }
        let text = words.map(\.text).joined()
        result.append(TimedLyric(startMs: start, text: text, words: words))
        if result.count >= maxWordLyricLines { break }
    }

    return result.sorted { $0.startMs < $1.startMs }
}

private func decodeQrcAttr(_ value: String) -> String {
    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    let matches = LyricPatterns.htmlEscape.matches(in: value, range: range)
    if matches.isEmpty { return value }
    var out = ""
    var cursor = value.startIndex
    for match in matches {
        guard let fullRange = Range(match.range, in: value),
              let innerRange = Range(match.range(at: 1), in: value) else { continue }
        out += value[cursor..<fullRange.lowerBound]
        let token = String(value[innerRange])
        switch token {
        case "amp": out += "&"
        case "quot": out += "\""
        case "apos": out += "'"
        case "lt": out += "<"
        case "gt": out += ">"
        default:
            let codePoint: UInt32?
            if token.lowercased().hasPrefix("#x") {
                codePoint = UInt32(token.dropFirst(2), radix: 16)
            } else if token.hasPrefix("#") {
                codePoint = UInt32(token.dropFirst(), radix: 10)
            } else {
                codePoint = nil
            }
            if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                out.unicodeScalars.append(scalar)
            }
        }
        cursor = fullRange.upperBound
    }
    out += value[cursor..<value.endIndex]
    return out
}

/// Parses QQ Music plaintext QRC format (including `<LyricContent>` XML attribute or CDATA wrappers).
public func parsePlainQrc(_ contents: String) -> [TimedLyric] {
    guard (1...maxWordLyricChars).contains(contents.count) else { return [] }
    let raw = (contents.hasPrefix("\u{FEFF}") ? String(contents.dropFirst()) : contents)
        .trimmingCharacters(in: .whitespacesAndNewlines)

    let body: String
    if raw.hasPrefix("<") {
        let fullRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        if let attrMatch = LyricPatterns.qrcAttribute.firstMatch(in: raw, range: fullRange) {
            if attrMatch.range(at: 1).location != NSNotFound, let r = Range(attrMatch.range(at: 1), in: raw) {
                body = decodeQrcAttr(String(raw[r]))
            } else if attrMatch.range(at: 2).location != NSNotFound, let r = Range(attrMatch.range(at: 2), in: raw) {
                body = decodeQrcAttr(String(raw[r]))
            } else {
                return []
            }
        } else if let cdataMatch = LyricPatterns.qrcCdata.firstMatch(in: raw, range: fullRange),
                  let r = Range(cdataMatch.range(at: 1), in: raw) {
            body = String(raw[r])
        } else {
            return []
        }
    } else {
        body = raw
    }

    if containsForbiddenControl(body) { return [] }

    var result: [TimedLyric] = []
    for sub in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
        let trimmed = String(sub).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        let trimmedRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let header = LyricPatterns.qrcRow.firstMatch(in: trimmed, range: trimmedRange),
              let startRange = Range(header.range(at: 1), in: trimmed),
              let contentRange = Range(header.range(at: 3), in: trimmed),
              let start = Int64(trimmed[startRange]),
              start <= maxTrackLimitMs else { continue }

        let line = String(trimmed[contentRange])
        let lineRange = NSRange(line.startIndex..<line.endIndex, in: line)
        let tags = LyricPatterns.qrcWordTime.matches(in: line, range: lineRange)
        var parts: [TimedLyricWord] = []
        var offset = line.startIndex

        for tag in tags {
            guard let fullTag = Range(tag.range, in: line),
                  let wStartRange = Range(tag.range(at: 1), in: line),
                  let wDurRange = Range(tag.range(at: 2), in: line),
                  let wordStart = Int64(line[wStartRange]),
                  let rawDuration = Int64(line[wDurRange]) else { continue }

            let text = String(line[offset..<fullTag.lowerBound])
            offset = fullTag.upperBound
            let end = wordStart + max(10, rawDuration)
            if text.isEmpty || wordStart > maxTrackLimitMs || end > maxTrackLimitMs ||
                (parts.last.map { wordStart < $0.startMs } ?? false) {
                continue
            }
            parts.append(TimedLyricWord(startMs: wordStart, endMs: end, text: text))
            if parts.count >= 1024 { break }
        }
        guard !parts.isEmpty else { continue }
        let joined = parts.map(\.text).joined()
        if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(TimedLyric(startMs: start, text: joined, words: parts))
        }
        if result.count >= maxWordLyricLines { break }
    }

    return result.sorted { $0.startMs < $1.startMs }
}

/// Local plaintext YRC -> QRC -> Enhanced LRC -> LRC -> Plain text.
public func parseLocalLyricText(_ contents: String) -> LocalLyricText {
    guard contents.count <= maxLyricBytes, !containsForbiddenControl(contents) else {
        return LocalLyricText()
    }
    let body = (contents.hasPrefix("\u{FEFF}") ? String(contents.dropFirst()) : contents)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if (body.contains("(") && body.contains("[")) || body.range(of: "LyricContent", options: .caseInsensitive) != nil {
        let yrc = parsePlainYrc(body)
        if yrc.hasWordTiming { return LocalLyricText(lines: yrc) }
        let qrc = parsePlainQrc(body)
        if qrc.hasWordTiming { return LocalLyricText(lines: qrc) }
    }
    let lowerBody = body.lowercased()
    if body.hasPrefix("<") && (lowerBody.hasPrefix("<?xml") || lowerBody.contains("lyriccontent") || lowerBody.contains("<qrc")) {
        return LocalLyricText()
    }
    let timed = parseLrc(body).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    if !timed.isEmpty { return LocalLyricText(lines: timed) }

    var plain: [String] = []
    for sub in body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
        let line = String(sub).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { continue }
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        if LyricPatterns.metadataTag.firstMatch(in: line, range: nsRange) != nil { continue }
        if line.hasPrefix("["), line.count >= 2 {
            let second = line[line.index(after: line.startIndex)]
            if second.isNumber { continue }
        }
        plain.append(line)
        if plain.count >= 2_000 { break }
    }
    return LocalLyricText(plainLines: plain)
}

public func decodeLocalLyricText(_ raw: Data) -> LocalLyricText {
    guard !raw.isEmpty, raw.count <= maxLyricBytes else { return LocalLyricText() }
    let content: String?
    if raw.count >= 2 && raw[0] == 0xFF && raw[1] == 0xFE {
        content = String(data: raw.dropFirst(2), encoding: .utf16LittleEndian)
    } else if raw.count >= 2 && raw[0] == 0xFE && raw[1] == 0xFF {
        content = String(data: raw.dropFirst(2), encoding: .utf16BigEndian)
    } else {
        content = String(data: raw, encoding: .utf8)
    }
    guard let content else { return LocalLyricText() }
    return parseLocalLyricText(content)
}

/// Discovers sidecar lyric files next to a local audio file URL, prioritized: `.qrc`, `.yrc`, `.ttml`, `.lrc`, `.txt`.
/// Handles symlinked `/var` vs `/private/var` paths, case-insensitive extensions (`.LRC`, `.TTML`), and GB18030 Chinese sidecars.
public func loadLocalSidecarLyrics(forAudioURL audioURL: URL) -> LocalLyricText {
    guard audioURL.isFileURL else { return LocalLyricText() }
    var best = LocalSidecarLyricsReader.loadSidecarLyrics(for: audioURL)
    if best.lines.hasWordTiming { return best }

    let resolvedAudioURL = audioURL.resolvingSymlinksInPath()
    let directory = resolvedAudioURL.deletingLastPathComponent()
    let stem = resolvedAudioURL.deletingPathExtension().lastPathComponent
    guard !stem.isEmpty,
          let contents = try? FileManager.default.contentsOfDirectory(
              at: directory,
              includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
              options: [.skipsHiddenFiles]
          ) else {
        return best
    }

    let expectedTtml = "\(stem).ttml"
    let ttmlMatches = contents.prefix(10_000).filter { url in
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        return !isDir && url.lastPathComponent.caseInsensitiveCompare(expectedTtml) == .orderedSame
    }
    let chosenTtml: URL? = {
        let exact = ttmlMatches.filter { $0.lastPathComponent == expectedTtml }
        if exact.count == 1 { return exact.first }
        return ttmlMatches.count == 1 ? ttmlMatches.first : nil
    }()

    if let ttmlURL = chosenTtml,
       let data = try? Data(contentsOf: ttmlURL),
       data.count <= maxLyricBytes,
       let text = String(data: data, encoding: .utf8),
       let ttml = parseAmllTtml(text) {
        let decoded = LocalLyricText(lines: ttml.lines)
        if decoded.quality > best.quality {
            best = decoded
        }
    }
    return best
}

private func containsForbiddenControl(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
        if scalar == "\n" || scalar == "\r" || scalar == "\t" { return false }
        return CharacterSet.controlCharacters.contains(scalar)
    }
}
