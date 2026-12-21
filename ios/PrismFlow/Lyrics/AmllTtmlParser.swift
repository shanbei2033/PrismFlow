import Foundation

// MARK: - AMLL & Unison TTML Parser (Strict Security, Word-by-Word Karaoke Timing)

public struct AmllText: Equatable, Sendable {
    public let lines: [TimedLyric]
    public let durationMs: Int64?

    public init(lines: [TimedLyric], durationMs: Int64?) {
        self.lines = lines
        self.durationMs = durationMs
    }
}

private let ttmlNamespace = "http://www.w3.org/ns/ttml"
private let ttmlMetaNamespace = "http://www.w3.org/ns/ttml#metadata"
private let itunesTtmlNamespace = "http://music.apple.com/lyric-ttml-internal"
private let maxAmllTtmlBytes = 384 * 1024
private let maxAmllLines = 2_000
private let maxAmllDurationMs: Int64 = 3_602_000

private enum TtmlPatterns {
    static let forbiddenXml = try! NSRegularExpression(pattern: #"<\s*!\s*(?:DOCTYPE|ENTITY)"#, options: .caseInsensitive)
    static let decimalClock = try! NSRegularExpression(pattern: #"^(?:(?:(\d{1,2}):)?(\d{1,3}):)?(\d{1,4})(?:\.(\d{1,9}))?$"#)
    static let xmlSpaces = try! NSRegularExpression(pattern: #"[ \r\n\t]+"#)
}

/// Parses AMLL clock expressions including bare decimal seconds ("0.115"), "1200ms", "m:ss.sss", and "h:mm:ss.sss".
public func amllMillis(_ raw: String?) -> Int64? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          (1...24).contains(trimmed.count) else {
        return nil
    }
    if trimmed.hasSuffix("ms") {
        let num = String(trimmed.dropLast(2))
        guard let ms = Int64(num), (0...maxAmllDurationMs).contains(ms) else { return nil }
        return ms
    }
    let body = trimmed.hasSuffix("s") ? String(trimmed.dropLast()) : trimmed
    let range = NSRange(body.startIndex..<body.endIndex, in: body)
    guard let match = TtmlPatterns.decimalClock.firstMatch(in: body, range: range) else { return nil }

    let hasHours = match.range(at: 1).location != NSNotFound
    let hasMins = match.range(at: 2).location != NSNotFound
    let hours: Int64 = hasHours ? (Range(match.range(at: 1), in: body).flatMap { Int64(body[$0]) } ?? 0) : 0
    let mins: Int64 = hasMins ? (Range(match.range(at: 2), in: body).flatMap { Int64(body[$0]) } ?? 0) : 0
    guard let secRange = Range(match.range(at: 3), in: body), let secs = Int64(body[secRange]) else { return nil }
    if (hasHours && mins >= 60) || (hasMins && secs >= 60) { return nil }

    var frac = ""
    if match.range(at: 4).location != NSNotFound, let fRange = Range(match.range(at: 4), in: body) {
        frac = String(body[fRange].prefix(3))
    }
    while frac.count < 3 { frac.append("0") }
    let ms = Int64(frac) ?? 0
    let total = (hours * 3600 + mins * 60 + secs) * 1_000 + ms
    return total <= maxAmllDurationMs ? total : nil
}

/// Parses AMLL & Apple Music TTML into main vocal lines with word-level timing.
/// Captures BOTH inline `<span ttm:role="x-translation">` AND Apple `<head><metadata><itunes:translations><itunes:translation><itunes:text for="L1">`
/// strictly into `TimedLyric.translation` while keeping main vocal `text` and `words` pure (never polluting main vocal words!).
public func parseAmllTtml(_ xml: String) -> AmllText? {
    guard (1...maxAmllTtmlBytes).contains(xml.count) else { return nil }
    let fullRange = NSRange(xml.startIndex..<xml.endIndex, in: xml)
    if TtmlPatterns.forbiddenXml.firstMatch(in: xml, range: fullRange) != nil { return nil }
    guard let data = xml.data(using: .utf8) else { return nil }

    let delegate = AmllXmlDelegate()
    let parser = XMLParser(data: data)
    parser.shouldProcessNamespaces = true
    parser.shouldReportNamespacePrefixes = false
    parser.shouldResolveExternalEntities = false
    parser.delegate = delegate

    guard parser.parse(), !delegate.aborted, !delegate.lines.isEmpty else { return nil }
    let finalLines = delegate.lines.map { entry -> TimedLyric in
        var line = entry.line
        if (line.translation?.isEmpty ?? true),
           let key = entry.itunesKey,
           let headTrans = delegate.headTranslations[key],
           !headTrans.isEmpty {
            line.translation = headTrans
        }
        return line
    }.sorted { $0.startMs < $1.startMs }
    return AmllText(
        lines: finalLines,
        durationMs: delegate.durationMs
    )
}

private final class AmllXmlDelegate: NSObject, XMLParserDelegate {
    struct ParsedLineEntry {
        let line: TimedLyric
        let itunesKey: String?
    }

    var lines: [ParsedLineEntry] = []
    var headTranslations: [String: String] = [:]
    var durationMs: Int64?
    var aborted = false

    private var depth = 0
    private var bodyDepth = -1
    private var paragraphDepth = -1
    private var skipDepth = -1
    private var tokenDepth = -1
    private var inlineTransDepth = -1
    private var headTransContainerDepth = -1
    private var headTransLangPriority = 0
    private var headTransTextDepth = -1
    private var headTransTargetKey: String?
    private var headTransBuffer = ""
    private var headTransPriorities: [String: Int] = [:]

    private var paragraphBegin: Int64?
    private var paragraphItunesKey: String?
    private var paragraphInlineTranslation = ""
    private var paragraphInlineTranslationPriority = 0
    private var inlineTransBuffer = ""
    private var inlineTransPriority = 0
    private var tokenStart: Int64 = 0
    private var tokenEnd: Int64 = 0
    private var tokenTextStartOffset: Int = 0
    private var text = ""
    private var words: [TimedLyricWord] = []
    private var plain = false

    private func abort(_ parser: XMLParser) {
        aborted = true
        parser.abortParsing()
    }

    private static func languagePriority(_ lang: String?) -> Int {
        guard let raw = lang?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return 2
        }
        if raw.hasPrefix("zh-hans") || raw == "zh-cn" || raw == "zh-sg" || raw == "zh" { return 4 }
        if raw.hasPrefix("zh-hant") || raw == "zh-tw" || raw == "zh-hk" { return 3 }
        return 1
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        depth += 1
        if depth > 32 { abort(parser); return }
        if depth == 1 && (namespaceURI != ttmlNamespace || elementName != "tt") {
            abort(parser)
            return
        }

        // Capture Apple Music `<head><metadata><itunes:translations><itunes:translation lang="zh-Hans"><itunes:text for="L1">`.
        if bodyDepth == -1 && namespaceURI == itunesTtmlNamespace {
            if elementName == "translation" {
                headTransContainerDepth = depth
                let lang = attributeDict["xml:lang"] ?? attributeDict["lang"]
                headTransLangPriority = Self.languagePriority(lang)
                return
            }
            if elementName == "text", headTransContainerDepth != -1 {
                if let target = attributeDict["for"]?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
                    headTransTextDepth = depth
                    headTransTargetKey = target
                    headTransBuffer = ""
                }
                return
            }
            return
        }

        if skipDepth != -1 { return }

        let role = attributeDict["ttm:role"] ?? attributeDict["role"] ?? attributeDict["\(ttmlMetaNamespace):role"]
        if paragraphDepth != -1 && (role == "x-translation" || role == "translation") && inlineTransDepth == -1 {
            inlineTransDepth = depth
            let lang = attributeDict["xml:lang"] ?? attributeDict["lang"]
            inlineTransPriority = Self.languagePriority(lang)
            inlineTransBuffer = ""
            return
        }
        let isExcludedRole = role?.hasPrefix("x-") == true ||
            role == "translation" || role == "background" || role == "romanization"
        if namespaceURI != ttmlNamespace || isExcludedRole {
            skipDepth = depth
            return
        }

        switch elementName {
        case "body":
            bodyDepth = depth
            durationMs = amllMillis(attributeDict["dur"])
        case "p":
            if bodyDepth > 0 && paragraphDepth == -1 {
                paragraphDepth = depth
                paragraphBegin = amllMillis(attributeDict["begin"])
                paragraphItunesKey = (attributeDict["itunes:key"] ?? attributeDict["key"])?.trimmingCharacters(in: .whitespacesAndNewlines)
                paragraphInlineTranslation = ""
                paragraphInlineTranslationPriority = 0
                text = ""
                words = []
                plain = false
            }
        case "br":
            if paragraphDepth > 0 {
                appendCharacters(" ", parser: parser)
            }
        case "span":
            if paragraphDepth > 0 && tokenDepth == -1 && inlineTransDepth == -1 {
                if let first = amllMillis(attributeDict["begin"]),
                   let last = amllMillis(attributeDict["end"]),
                   last >= first {
                    tokenDepth = depth
                    tokenStart = first
                    tokenEnd = max(last, first + 10)
                    tokenTextStartOffset = text.count
                }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if headTransTextDepth != -1 {
            if headTransBuffer.count + string.count <= 2048 {
                headTransBuffer.append(string)
            }
            return
        }
        if inlineTransDepth != -1 {
            if inlineTransBuffer.count + string.count <= 2048 {
                inlineTransBuffer.append(string)
            }
            return
        }
        appendCharacters(string, parser: parser)
    }

    private func appendCharacters(_ string: String, parser: XMLParser) {
        guard paragraphDepth != -1, skipDepth == -1, inlineTransDepth == -1, !string.isEmpty else { return }
        if text.count + string.count > 8192 { abort(parser); return }
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        let piece = TtmlPatterns.xmlSpaces.stringByReplacingMatches(in: string, range: range, withTemplate: " ")
        let value: String
        if (text.isEmpty || text.last == " ") && piece.hasPrefix(" ") {
            value = String(piece.dropFirst())
        } else {
            value = piece
        }
        guard !value.isEmpty else { return }
        if tokenDepth == -1 {
            if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                plain = true
            } else if !words.isEmpty {
                let last = words[words.count - 1]
                words[words.count - 1] = TimedLyricWord(startMs: last.startMs, endMs: last.endMs, text: last.text + value)
            }
        }
        text.append(value)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if depth == headTransTextDepth {
            if let key = headTransTargetKey {
                let clean = TtmlPatterns.xmlSpaces.stringByReplacingMatches(
                    in: headTransBuffer,
                    range: NSRange(headTransBuffer.startIndex..<headTransBuffer.endIndex, in: headTransBuffer),
                    withTemplate: " "
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty, headTransLangPriority >= (headTransPriorities[key] ?? 0) {
                    headTranslations[key] = clean
                    headTransPriorities[key] = headTransLangPriority
                }
            }
            headTransTextDepth = -1
            headTransTargetKey = nil
            headTransBuffer = ""
        }
        if depth == headTransContainerDepth {
            headTransContainerDepth = -1
            headTransLangPriority = 0
        }
        if depth == inlineTransDepth {
            let clean = TtmlPatterns.xmlSpaces.stringByReplacingMatches(
                in: inlineTransBuffer,
                range: NSRange(inlineTransBuffer.startIndex..<inlineTransBuffer.endIndex, in: inlineTransBuffer),
                withTemplate: " "
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty,
               paragraphInlineTranslation.isEmpty || inlineTransPriority > paragraphInlineTranslationPriority {
                paragraphInlineTranslation = clean
                paragraphInlineTranslationPriority = inlineTransPriority
            }
            inlineTransDepth = -1
            inlineTransBuffer = ""
            inlineTransPriority = 0
        }
        if depth == skipDepth { skipDepth = -1 }
        if depth == tokenDepth {
            if tokenTextStartOffset <= text.count {
                let startIdx = text.index(text.startIndex, offsetBy: tokenTextStartOffset)
                let part = String(text[startIdx...])
                if !part.isEmpty {
                    words.append(TimedLyricWord(startMs: tokenStart, endMs: tokenEnd, text: part))
                }
            }
            tokenDepth = -1
        }
        if depth == paragraphDepth {
            let first = paragraphBegin ?? words.first?.startMs
            let trimmedLine = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first, !trimmedLine.isEmpty {
                if lines.count >= maxAmllLines { abort(parser); return }
                while !words.isEmpty {
                    let last = words[words.count - 1]
                    let trimmed = last.text.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                    if trimmed.isEmpty {
                        words.removeLast()
                    } else {
                        words[words.count - 1] = TimedLyricWord(startMs: last.startMs, endMs: last.endMs, text: trimmed)
                        break
                    }
                }
                let inlineTransClean = TtmlPatterns.xmlSpaces.stringByReplacingMatches(
                    in: paragraphInlineTranslation,
                    range: NSRange(paragraphInlineTranslation.startIndex..<paragraphInlineTranslation.endIndex, in: paragraphInlineTranslation),
                    withTemplate: " "
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                let trans: String? = inlineTransClean.isEmpty ? nil : inlineTransClean
                let row = TimedLyric(startMs: first, text: trimmedLine, translation: trans, words: words)
                let finalRow = (plain || !row.hasWordTiming)
                    ? TimedLyric(startMs: first, text: trimmedLine, translation: trans)
                    : row
                lines.append(ParsedLineEntry(line: finalRow, itunesKey: paragraphItunesKey))
            }
            paragraphDepth = -1
            paragraphItunesKey = nil
            paragraphInlineTranslation = ""
            paragraphInlineTranslationPriority = 0
        }
        if depth == bodyDepth { bodyDepth = -1 }
        depth -= 1
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        aborted = true
    }
}
