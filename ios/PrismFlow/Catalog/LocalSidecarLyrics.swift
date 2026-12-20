import CoreFoundation
import Foundation

// MARK: - Sidecar Child Selection

public struct SidecarChild: Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isDirectory: Bool

    public init(id: String, name: String, isDirectory: Bool = false) {
        self.id = id
        self.name = name
        self.isDirectory = isDirectory
    }
}

public enum SidecarSelector {
    public static let lyricExtensions: [String] = ["yrc", "qrc", "lrc", "txt"]
    public static let artworkExtensions: [String] = ["jpg", "jpeg", "png", "webp", "heic", "gif", "bmp", "avif"]
    public static let folderArtworkBaseNames: [String] = ["cover", "folder", "front", "album", "artwork"]

    public static func selectLyricChildren(
        audioId: String,
        children: [SidecarChild],
        extensions: [String] = lyricExtensions
    ) -> [SidecarChild] {
        selectSidecarChildren(audioId: audioId, children: children, extensions: extensions)
    }

    public static func selectArtworkChildren(
        audioId: String,
        children: [SidecarChild],
        hasReadPermission: Bool = true
    ) -> [SidecarChild] {
        guard hasReadPermission else { return [] }
        let direct = selectSidecarChildren(audioId: audioId, children: children, extensions: artworkExtensions)
        if !direct.isEmpty { return direct }
        return selectFolderCoverChildren(children: children)
    }

    private static func selectSidecarChildren(
        audioId: String,
        children: [SidecarChild],
        extensions: [String]
    ) -> [SidecarChild] {
        let matchingAudio = children.filter { $0.id == audioId && !$0.isDirectory }
        guard matchingAudio.count == 1, let audio = matchingAudio.first else { return [] }
        guard let dotIndex = audio.name.lastIndex(of: "."), dotIndex > audio.name.startIndex else {
            return []
        }
        let stem = String(audio.name[..<dotIndex])
        var selected: [SidecarChild] = []
        var seenIds = Set<String>()

        for ext in extensions {
            let expected = "\(stem).\(ext)"
            let candidates = children.filter {
                !$0.isDirectory && $0.id != audioId && $0.name.caseInsensitiveCompare(expected) == .orderedSame
            }
            let exact = candidates.filter { $0.name == expected }
            let chosen: SidecarChild?
            if exact.count == 1 {
                chosen = exact.first
            } else if candidates.count == 1 {
                chosen = candidates.first
            } else {
                chosen = nil
            }
            if let chosen, seenIds.insert(chosen.id).inserted {
                selected.append(chosen)
            }
        }
        return selected
    }

    private static func selectFolderCoverChildren(children: [SidecarChild]) -> [SidecarChild] {
        for base in folderArtworkBaseNames {
            for ext in artworkExtensions {
                let expected = "\(base).\(ext)"
                let matches = children.filter { !$0.isDirectory && $0.name.caseInsensitiveCompare(expected) == .orderedSame }
                if matches.count == 1, let match = matches.first {
                    return [match]
                }
            }
        }
        return []
    }
}

// MARK: - Local Lyric Parsers (LRC / Enhanced LRC / YRC / QRC / Plain TXT)

public enum LyricParser {
    public static let maxBytes: Int = 512 * 1024
    public static let maxLines: Int = 10_000

    private static let rowStampRegex = try! NSRegularExpression(pattern: #"\[(\d{1,4}):([0-5]\d)(?:[.:](\d{1,3}))?\]"#)
    private static let wordStampRegex = try! NSRegularExpression(pattern: #"<(\d{1,4}):([0-5]\d)(?:[.:](\d{1,3}))?>"#)
    private static let offsetRegex = try! NSRegularExpression(pattern: #"(?im)^\[offset:([+-]?\d{1,8})\]\s*$"#)
    private static let metadataRegex = try! NSRegularExpression(pattern: #"^\[[a-zA-Z]{1,12}:[^\]]*\]$"#)
    private static let yrcLineRegex = try! NSRegularExpression(pattern: #"^\[(\d{1,8}),(\d{1,8})\](.*)$"#)
    private static let yrcWordRegex = try! NSRegularExpression(pattern: #"\((\d{1,8}),(\d{1,8}),\d{1,8}\)([^(]*)"#)
    private static let qrcLineRegex = try! NSRegularExpression(pattern: #"^\[(\d{1,8}),(\d{1,8})\](.*)$"#)
    private static let qrcWordRegex = try! NSRegularExpression(pattern: #"([^(]+?)\((\d{1,8}),(\d{1,8})\)"#)
    private static let qrcXmlAttrRegex = try! NSRegularExpression(pattern: #"LyricContent\s*=\s*"([^"]+)""#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// Parses standard and enhanced LRC. Plain text never receives invented timestamps.
    public static func parseLrc(_ contents: String) -> [TimedLyric] {
        guard contents.utf8.count <= maxBytes else { return [] }
        let nsContents = contents as NSString
        let fullRange = NSRange(location: 0, length: nsContents.length)

        var offsetMs: Int64 = 0
        if let offsetMatch = offsetRegex.firstMatch(in: contents, range: fullRange),
           offsetMatch.numberOfRanges > 1 {
            let str = nsContents.substring(with: offsetMatch.range(at: 1))
            offsetMs = Int64(str) ?? 0
        }

        var remainingChars = maxBytes
        var rawLines: [TimedLyric] = []

        contents.enumerateLines { line, stop in
            let nsLine = line as NSString
            var cursor = 0
            var matches: [NSTextCheckingResult] = []

            while cursor < nsLine.length && matches.count < 128 {
                while cursor < nsLine.length {
                    let ch = nsLine.character(at: cursor)
                    if ch == 0x20 || ch == 0x09 { cursor += 1 } else { break }
                }
                let remainingRange = NSRange(location: cursor, length: nsLine.length - cursor)
                guard let match = rowStampRegex.firstMatch(in: line, options: [.anchored], range: remainingRange) else {
                    break
                }
                matches.append(match)
                cursor = match.range.location + match.range.length
            }

            guard let lastMatch = matches.last else { return }
            let textStart = lastMatch.range.location + lastMatch.range.length
            let text = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)

            for match in matches {
                if rawLines.count >= maxLines {
                    stop = true
                    return
                }
                if text.count > remainingChars { continue }
                remainingChars -= text.count
                let startMs = max(0, extractTimestampMs(line: nsLine, match: match) + offsetMs)
                rawLines.append(TimedLyric(startMs: startMs, text: text))
            }
        }

        rawLines.sort { $0.startMs < $1.startMs }

        return rawLines.enumerated().map { index, line in
            let nextDistinctMs = rawLines[(index + 1)...].first(where: { $0.startMs > line.startMs })?.startMs
            return parseEnhancedLine(line, nextMs: nextDistinctMs, offsetMs: offsetMs)
        }
    }

    /// Parses NetEase plaintext YRC format: `[lineStart,lineDur](wordStart,wordDur,0)word...`
    public static func parsePlainYrc(_ contents: String) -> [TimedLyric] {
        guard contents.utf8.count <= maxBytes else { return [] }
        var result: [TimedLyric] = []

        contents.enumerateLines { rawLine, stop in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line.hasPrefix("["), line.contains("(") else { return }
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            guard let lineMatch = yrcLineRegex.firstMatch(in: line, range: fullRange),
                  let lineStart = Int64(nsLine.substring(with: lineMatch.range(at: 1))) else {
                return
            }
            let body = nsLine.substring(with: lineMatch.range(at: 3))
            let nsBody = body as NSString
            let wordMatches = yrcWordRegex.matches(in: body, range: NSRange(location: 0, length: nsBody.length))
            guard !wordMatches.isEmpty, wordMatches.count <= 1024 else { return }

            var words: [TimedLyricWord] = []
            var fullText = ""
            for wm in wordMatches {
                guard let wStart = Int64(nsBody.substring(with: wm.range(at: 1))),
                      let wDur = Int64(nsBody.substring(with: wm.range(at: 2))) else { continue }
                let token = nsBody.substring(with: wm.range(at: 3))
                guard !token.isEmpty else { continue }
                let wEnd = wStart + max(1, wDur)
                if let last = words.last, wStart < last.startMs { return }
                words.append(TimedLyricWord(startMs: max(0, wStart), endMs: max(1, wEnd), text: token))
                fullText += token
            }

            let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !words.isEmpty {
                result.append(TimedLyric(startMs: max(0, lineStart), text: trimmed, words: words))
                if result.count >= maxLines { stop = true }
            }
        }
        return result.sorted { $0.startMs < $1.startMs }
    }

    /// Parses QQ plaintext QRC format: `[lineStart,lineDur]word(wordStart,wordDur)...` (including XML wrapper).
    public static func parsePlainQrc(_ contents: String) -> [TimedLyric] {
        guard contents.utf8.count <= maxBytes else { return [] }
        var body = contents
        let nsContents = contents as NSString
        if let xmlMatch = qrcXmlAttrRegex.firstMatch(in: contents, range: NSRange(location: 0, length: nsContents.length)),
           xmlMatch.numberOfRanges > 1 {
            body = decodeXmlEntities(nsContents.substring(with: xmlMatch.range(at: 1)))
        }

        var result: [TimedLyric] = []
        body.enumerateLines { rawLine, stop in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line.hasPrefix("["), line.contains("(") else { return }
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            guard let lineMatch = qrcLineRegex.firstMatch(in: line, range: fullRange),
                  let lineStart = Int64(nsLine.substring(with: lineMatch.range(at: 1))) else {
                return
            }
            let content = nsLine.substring(with: lineMatch.range(at: 3))
            let nsContent = content as NSString
            let wordMatches = qrcWordRegex.matches(in: content, range: NSRange(location: 0, length: nsContent.length))
            guard !wordMatches.isEmpty, wordMatches.count <= 1024 else { return }

            var words: [TimedLyricWord] = []
            var fullText = ""
            for wm in wordMatches {
                let token = nsContent.substring(with: wm.range(at: 1))
                guard !token.isEmpty,
                      let wStart = Int64(nsContent.substring(with: wm.range(at: 2))),
                      let wDur = Int64(nsContent.substring(with: wm.range(at: 3))) else { continue }
                let wEnd = wStart + max(1, wDur)
                if let last = words.last, wStart < last.startMs { return }
                words.append(TimedLyricWord(startMs: max(0, wStart), endMs: max(1, wEnd), text: token))
                fullText += token
            }

            let trimmed = fullText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !words.isEmpty {
                result.append(TimedLyric(startMs: max(0, lineStart), text: trimmed, words: words))
                if result.count >= maxLines { stop = true }
            }
        }
        return result.sorted { $0.startMs < $1.startMs }
    }

    /// Parses local plaintext YRC, QRC, enhanced LRC, LRC, then plain text.
    public static func parseLocalLyricText(_ contents: String) -> LocalLyricText {
        guard contents.utf8.count <= maxBytes else { return LocalLyricText() }
        let hasBadControl = contents.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) &&
                scalar != "\n" && scalar != "\r" && scalar != "\t"
        }
        guard !hasBadControl else { return LocalLyricText() }

        let body = contents
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return LocalLyricText() }

        if (body.contains("(") && body.contains("[")) || body.range(of: "LyricContent", options: .caseInsensitive) != nil {
            let yrc = parsePlainYrc(body)
            if yrc.hasWordTiming { return LocalLyricText(lines: yrc) }
            let qrc = parsePlainQrc(body)
            if qrc.hasWordTiming { return LocalLyricText(lines: qrc) }
        }

        if body.hasPrefix("<") && (body.lowercased().hasPrefix("<?xml") ||
            body.range(of: "LyricContent", options: .caseInsensitive) != nil ||
            body.range(of: "<Qrc", options: .caseInsensitive) != nil) {
            return LocalLyricText()
        }

        let timed = parseLrc(body).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !timed.isEmpty {
            return LocalLyricText(lines: timed)
        }

        var plainLines: [String] = []
        body.enumerateLines { line, stop in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let ns = trimmed as NSString
            if metadataRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil {
                return
            }
            if trimmed.hasPrefix("["), let second = trimmed.dropFirst().first, second.isNumber {
                return
            }
            plainLines.append(trimmed)
            if plainLines.count >= 2_000 { stop = true }
        }
        return LocalLyricText(plainLines: plainLines)
    }

    public static func decodeLocalLyricText(_ input: Data) -> LocalLyricText {
        let raw = input.startIndex == 0 ? input : Data(input)
        guard !raw.isEmpty, raw.count <= maxBytes else { return LocalLyricText() }
        let decoded: String?
        if raw.count >= 2 && raw[raw.startIndex] == 0xFF && raw[raw.startIndex + 1] == 0xFE {
            decoded = String(data: raw.subdata(in: 2..<raw.count), encoding: .utf16LittleEndian)
        } else if raw.count >= 2 && raw[raw.startIndex] == 0xFE && raw[raw.startIndex + 1] == 0xFF {
            decoded = String(data: raw.subdata(in: 2..<raw.count), encoding: .utf16BigEndian)
        } else if let utf8 = String(data: raw, encoding: .utf8) {
            decoded = utf8
        } else {
            // GB18030 fallback for legacy Chinese sidecar .lrc files
            let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            let gbEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
            decoded = String(data: raw, encoding: gbEncoding)
        }
        guard let text = decoded else { return LocalLyricText() }
        return parseLocalLyricText(text)
    }

    // MARK: - Helpers

    private static func extractTimestampMs(line: NSString, match: NSTextCheckingResult) -> Int64 {
        let minutes = Int64(line.substring(with: match.range(at: 1))) ?? 0
        let seconds = Int64(line.substring(with: match.range(at: 2))) ?? 0
        var millis: Int64 = 0
        if match.numberOfRanges > 3 && match.range(at: 3).location != NSNotFound {
            let frac = line.substring(with: match.range(at: 3))
            let padded = frac.padding(toLength: 3, withPad: "0", startingAt: 0)
            millis = Int64(padded) ?? 0
        }
        return (minutes * 60 + seconds) * 1000 + millis
    }

    private static func parseEnhancedLine(_ raw: TimedLyric, nextMs: Int64?, offsetMs: Int64) -> TimedLyric {
        guard raw.text.contains("<") else { return raw }
        let nsText = raw.text as NSString
        let matches = wordStampRegex.matches(in: raw.text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return raw }

        let strippedText = wordStampRegex
            .stringByReplacingMatches(in: raw.text, range: NSRange(location: 0, length: nsText.length), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let plainLine = TimedLyric(startMs: raw.startMs, text: strippedText, translation: raw.translation)

        guard matches.count <= 1025 else { return plainLine }
        let prefixBeforeFirst = nsText.substring(to: matches[0].range.location).trimmingCharacters(in: .whitespacesAndNewlines)
        guard prefixBeforeFirst.isEmpty else { return plainLine }

        var parts: [TimedLyricWord] = []
        for (i, mark) in matches.enumerated() {
            let textStart = mark.range.location + mark.range.length
            let nextMark = (i + 1 < matches.count) ? matches[i + 1] : nil
            let textEnd = nextMark?.range.location ?? nsText.length
            guard textEnd >= textStart else { return plainLine }
            let wordText = nsText.substring(with: NSRange(location: textStart, length: textEnd - textStart))
            if wordText.isEmpty { continue }

            let start = max(0, extractTimestampMs(line: nsText, match: mark) + offsetMs)
            let end: Int64
            if let nextMark {
                end = extractTimestampMs(line: nsText, match: nextMark) + offsetMs
            } else if let nextMs {
                end = nextMs
            } else {
                return plainLine
            }

            let violatesNextBound = nextMs.map { $0 > raw.startMs && start >= $0 } ?? false
            if end <= start || start < raw.startMs || violatesNextBound {
                return plainLine
            }
            if let last = parts.last, start < last.startMs {
                return plainLine
            }
            parts.append(TimedLyricWord(startMs: start, endMs: end, text: wordText))
        }

        guard !parts.isEmpty else { return plainLine }
        return TimedLyric(startMs: raw.startMs, text: strippedText, translation: raw.translation, words: parts)
    }

    private static func decodeXmlEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&#13;", with: "\r")
    }
}

// MARK: - Filesystem Sidecar Reader

public enum LocalSidecarLyricsReader {
    public static func loadSidecarLyrics(for audioURL: URL) -> LocalLyricText {
        let resolvedAudioURL = audioURL.resolvingSymlinksInPath()
        let directory = resolvedAudioURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return LocalLyricText()
        }

        let audioCanonical = SandboxPathRebaser.canonicalFilePath(for: resolvedAudioURL)
        var urlById: [String: URL] = [:]
        let children: [SidecarChild] = contents.prefix(10_000).map { url in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let cid = SandboxPathRebaser.canonicalFilePath(for: url)
            urlById[cid] = url
            return SidecarChild(
                id: cid,
                name: url.lastPathComponent,
                isDirectory: isDir
            )
        }
        let candidates = SidecarSelector.selectLyricChildren(audioId: audioCanonical, children: children)

        var best = LocalLyricText()
        for candidate in candidates {
            let fileURL = urlById[candidate.id] ?? URL(fileURLWithPath: candidate.id)
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > LyricParser.maxBytes {
                continue
            }
            guard let data = try? Data(contentsOf: fileURL) else { continue }
            var decoded = LyricParser.decodeLocalLyricText(data)
            let ext = fileURL.pathExtension.lowercased()
            if (ext == "qrc" || ext == "yrc") && !decoded.lines.hasWordTiming {
                decoded = LocalLyricText()
            }
            if decoded.quality > best.quality {
                best = decoded
            }
            if best.lines.hasWordTiming {
                break
            }
        }
        return best
    }

    public static func discoverSidecarArtwork(for audioURL: URL) -> URL? {
        let resolvedAudioURL = audioURL.resolvingSymlinksInPath()
        let directory = resolvedAudioURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let audioCanonical = SandboxPathRebaser.canonicalFilePath(for: resolvedAudioURL)
        var urlById: [String: URL] = [:]
        let children: [SidecarChild] = contents.prefix(10_000).map { url in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let cid = SandboxPathRebaser.canonicalFilePath(for: url)
            urlById[cid] = url
            return SidecarChild(
                id: cid,
                name: url.lastPathComponent,
                isDirectory: isDir
            )
        }
        guard let first = SidecarSelector.selectArtworkChildren(audioId: audioCanonical, children: children).first else {
            return nil
        }
        return urlById[first.id] ?? URL(fileURLWithPath: first.id)
    }
}
