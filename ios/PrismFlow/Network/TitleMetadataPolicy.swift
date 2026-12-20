import Foundation

// MARK: - Metadata Retry & Outcome Models

public struct MetadataSourceOutcome: Sendable {
    public let rows: [TrackMetadataCandidate]
    public let attempted: Bool
    public let available: Bool
    public let retryableFailure: Bool
    public let retryAfterMillis: Int64?
    public let failure: OnlineLookupFailure
    public let status: Int?

    public init(
        rows: [TrackMetadataCandidate] = [],
        attempted: Bool = false,
        available: Bool = false,
        retryableFailure: Bool = false,
        retryAfterMillis: Int64? = nil,
        failure: OnlineLookupFailure = .none,
        status: Int? = nil
    ) {
        self.rows = rows
        self.attempted = attempted
        self.available = available
        self.retryableFailure = retryableFailure
        self.retryAfterMillis = retryAfterMillis
        self.failure = failure
        self.status = status
    }
}

public struct MetadataFailureSignal: Sendable, Equatable {
    public let failure: OnlineLookupFailure
    public let status: Int?

    public init(failure: OnlineLookupFailure, status: Int? = nil) {
        self.failure = failure
        self.status = status
    }
}

public enum MetadataEnrichmentDisposition: String, Sendable, Equatable {
    case transientRetry
    case noMatchCooldown
    case permanent
    case clear
}

public struct MetadataEnrichmentDecision: Sendable, Equatable {
    public let disposition: MetadataEnrichmentDisposition
    public let failure: OnlineLookupFailure
    public let status: Int?
    public let retryCause: OnlineLookupFailure?

    public init(
        disposition: MetadataEnrichmentDisposition,
        failure: OnlineLookupFailure,
        status: Int? = nil,
        retryCause: OnlineLookupFailure? = nil
    ) {
        self.disposition = disposition
        self.failure = failure
        self.status = status
        self.retryCause = retryCause
    }
}

// MARK: - Regex Helpers (Compiled Once)

private enum MetadataPatterns {
    static let trackNumber = try! NSRegularExpression(pattern: #"^\s*\d{1,3}(?:\s*[.\-–_、]\s*|\s{2,})"#)
    static let audioSuffix = try! NSRegularExpression(pattern: #"\.(?:mp3|flac|m4a|aac|wav|opus|ogg|alac|wma)$"#, options: .caseInsensitive)
    static let hardVersionTerms = try! NSRegularExpression(
        pattern: #"(?:(?<![a-z0-9])(?:live|karaoke|instrumental|remix(?:ed)?|sped\s*up|slowed|acoustic|cover|tribute|demo|dj)(?![a-z0-9])|伴奏|纯音乐|消音|翻唱|致敬|现场版?|演唱版?|原声伴奏)"#,
        options: .caseInsensitive
    )
    static let softVersionTerms = try! NSRegularExpression(
        pattern: #"(?:\b(?:remaster(?:ed)?|radio\s*(?:edit|mix)|original(?:\s+(?:version|mix|edit))?|single\s+version|album\s+version|club\s+mix|acoustic|unplugged|extended(?:\s+(?:version|mix|edit))?|edit|version|ver\.?)\b|重制版?|无损|官方版?|正式版?|完整版?|原曲)"#,
        options: .caseInsensitive
    )
    static let coverNoiseTerms = try! NSRegularExpression(
        pattern: #"(?:\b(?:cover|covers|tribute|karaoke|instrumental|piano\s+cover|guitar\s+cover|violin\s+cover|music\s+box|8-?bit|lullaby|made\s+famous\s+by|originally\s+performed\s+by)\b|翻唱|伴奏|纯音乐|消音|钢琴版|吉他版|八音盒|致敬)"#,
        options: .caseInsensitive
    )
    static let searchDecoration = try! NSRegularExpression(
        pattern: #"\[[^\]]*\]|\([^)]*\)|（[^）]*）|【[^】]*】|「[^」]*」|『[^』]*』|〔[^〕]*〕|〈[^〉]*〉|《[^》]*》|\{[^}]*\}|\b(?:feat|ft|with)\b\.?"#,
        options: .caseInsensitive
    )
    static let bracketedSegment = try! NSRegularExpression(
        pattern: #"\([^()]*\)|\[[^\[\]]*\]|（[^（）]*）|【[^【】]*】|「[^「」]*」|『[^『』]*』|〔[^〔〕]*〕|〈[^〈〉]*〉|《[^《》]*》|\{[^{}]*\}"#
    )
    static let trailingFeatClause = try! NSRegularExpression(
        pattern: #"\s+(?:feat\.?|ft\.?|featuring|with)\s+.+$"#,
        options: .caseInsensitive
    )
    private static let editionSuffixCore =
        #"(?:live|karaoke|instrumental|remix|remaster(?:ed)?(?:\s+\d{4})?|sped\s*up|slowed(?:\s*\+\s*reverb)?|acoustic(?:\s+version)?|cover|radio\s*(?:edit|mix)|original(?:\s+(?:version|mix|edit))?|extended(?:\s+(?:version|mix|edit))?|club\s+mix|single\s+version|album\s+version|demo|version|ver\.?|edit|mix|ost|bgm|dj|伴奏|纯音乐|消音|现场版?|演唱版?|影视版?|电影版?|电视版?|完整版?|原版|原曲|无损|高音质|官方版?|正式版?|\d{4}\s*remaster(?:ed)?)"#
    static let trailingDashEdition = try! NSRegularExpression(
        pattern: #"\s+[-–—]\s*"# + editionSuffixCore + #".*$"#,
        options: .caseInsensitive
    )
    static let leadingDashEdition = try! NSRegularExpression(
        pattern: #"^\s*[-–—]\s*"# + editionSuffixCore + #"(?:\b|$|\s|[(（\[【])"#,
        options: .caseInsensitive
    )
    static let artistSeparator = try! NSRegularExpression(
        pattern: #"(?:\s*(?:[,，、;；&＆~～×]|\b(?:feat\.?|ft\.?|featuring|with|and)\b)\s*|\s+/\s+|\s+[xX]\s+)"#,
        options: .caseInsensitive
    )
    static let controls = try! NSRegularExpression(pattern: #"[\p{Cc}\p{Cf}]"#)
    static let localPathHint = try! NSRegularExpression(
        pattern: #"^(?:[/\\]|~[/\\]|[A-Za-z]:[/\\]|(?:file|content):)"#,
        options: .caseInsensitive
    )
    static let dashSplit = try! NSRegularExpression(pattern: #"\s+[-–—]\s+"#)
    static let tightDashSplit = try! NSRegularExpression(pattern: #"(?<=\S)-(?=\S)"#)
    static let cjkChar = try! NSRegularExpression(pattern: #"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]"#)
    static let latinSegment = try! NSRegularExpression(pattern: #"[a-z0-9]+(?:\s+[a-z0-9]+)*"#)
    static let hanSegment = try! NSRegularExpression(pattern: #"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]+"#)
    static let albumEditionSuffix = try! NSRegularExpression(pattern: #"\s*[-–—]\s*(?:single|ep)\s*$"#, options: .caseInsensitive)
    static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)
    static let whitespaceOrDash = try! NSRegularExpression(pattern: #"[\s\p{Pd}_]+"#)
    static let itunesThumbSize = try! NSRegularExpression(pattern: #"/\d+x\d+bb\.(?:jpg|jpeg|png)$"#, options: .caseInsensitive)
    static let mbId = try! NSRegularExpression(pattern: #"^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$"#)
    static let publicImagePath = try! NSRegularExpression(pattern: #"^/[A-Za-z0-9/_.=+%-]+\.(?:jpe?g|png|webp)$"#, options: .caseInsensitive)
}

private func regexMatches(_ regex: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.matches(in: text, range: range)
}

private func regexContains(_ regex: NSRegularExpression, in text: String) -> Bool {
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.firstMatch(in: text, range: range) != nil
}

private func regexReplace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
}

private func regexSplit(_ regex: NSRegularExpression, _ text: String) -> [String] {
    let matches = regexMatches(regex, in: text)
    if matches.isEmpty { return [text] }
    var parts: [String] = []
    var cursor = text.startIndex
    for match in matches {
        guard let swiftRange = Range(match.range, in: text) else { continue }
        parts.append(String(text[cursor..<swiftRange.lowerBound]))
        cursor = swiftRange.upperBound
    }
    parts.append(String(text[cursor..<text.endIndex]))
    return parts
}

// MARK: - Traditional -> Simplified Chinese Folding

private let explicitTradToSimp: [Character: Character] = [
    "倫": "伦", "葉": "叶", "紅": "红", "愛": "爱", "髮": "发", "發": "发",
    "風": "风", "夢": "梦", "樂": "乐", "陳": "陈", "張": "张", "劉": "刘",
    "謝": "谢", "鄧": "邓", "華": "华", "東": "东", "國": "国", "簡": "简",
    "單": "单", "師": "师", "遊": "游", "結": "结", "隊": "队", "飛": "飞",
    "雲": "云", "聽": "听", "說": "说", "話": "话", "聲": "声", "專": "专",
    "輯": "辑", "獨": "独", "遠": "远", "離": "离", "淚": "泪", "願": "愿",
    "憶": "忆", "懷": "怀", "戀": "恋", "歲": "岁", "語": "语", "詩": "诗",
    "畫": "画", "藍": "蓝", "誰": "谁", "傷": "伤", "錯": "错", "遺": "遗",
    "覺": "觉", "邊": "边", "過": "过", "還": "还", "來": "来", "時": "时",
    "間": "间", "無": "无", "盡": "尽", "與": "与", "為": "为", "樣": "样",
    "麼": "么", "讓": "让", "譲": "让", "給": "给", "對": "对", "開": "开", "關": "关",
    "門": "门", "燈": "灯", "電": "电", "視": "视", "戲": "戏", "劇": "剧",
    "場": "场", "錄": "录", "鋼": "钢", "號": "号", "記": "记", "寫": "写",
    "讀": "读", "問": "问", "題": "题", "選": "选", "擇": "择", "動": "动",
    "靜": "静", "陽": "阳", "陰": "阴", "節": "节", "氣": "气", "島": "岛",
    "嶼": "屿", "灣": "湾", "臺": "台", "廣": "广", "漢": "汉", "龍": "龙",
    "鳳": "凤", "鳥": "鸟", "魚": "鱼", "貓": "猫", "馬": "马", "車": "车",
    "橋": "桥", "樓": "楼", "園": "园", "樹": "树", "買": "买", "賣": "卖",
    "錢": "钱", "銀": "银", "鐵": "铁", "鐘": "钟", "鏡": "镜", "鎖": "锁",
    "顏": "颜", "頭": "头", "臉": "脸", "體": "体", "醫": "医", "學": "学",
    "習": "习", "業": "业", "實": "实", "驗": "验", "際": "际", "變": "变",
    "轉": "转", "傳": "传", "統": "统", "網": "网", "絡": "络", "線": "线",
    "編": "编", "織": "织", "繪": "绘", "繽": "缤", "紛": "纷", "絢": "绚",
    "爛": "烂", "燦": "灿", "輝": "辉", "閃": "闪", "爍": "烁", "飄": "飘",
    "蕩": "荡", "滾": "滚", "燙": "烫", "滅": "灭", "燒": "烧", "煙": "烟",
    "塵": "尘", "霧": "雾", "櫻": "樱", "楓": "枫", "蘭": "兰", "蓮": "莲",
    "靈": "灵", "傑": "杰", "駿": "骏", "鴻": "鸿", "瑋": "玮", "澤": "泽",
    "軒": "轩", "凱": "凯", "韻": "韵", "麗": "丽", "潔": "洁", "瑩": "莹",
    "瑤": "瑶", "姍": "姗", "嫻": "娴", "強": "强", "偉": "伟", "榮": "荣",
    "賢": "贤", "達": "达", "慶": "庆", "聖": "圣", "寶": "宝", "貴": "贵",
    "財": "财", "順": "顺", "興": "兴", "歡": "欢", "誕": "诞", "禮": "礼",
    "讚": "赞", "嘆": "叹", "驚": "惊", "憤": "愤", "憂": "忧", "鬱": "郁",
    "煩": "烦", "惱": "恼", "厭": "厌", "瘋": "疯", "癡": "痴", "醜": "丑",
    "惡": "恶", "壞": "坏", "窮": "穷", "貧": "贫", "賤": "贱", "難": "难",
    "艱": "艰", "險": "险", "災": "灾", "禍": "祸", "亂": "乱", "戰": "战",
    "爭": "争", "鬥": "斗", "勝": "胜", "敗": "败", "輸": "输", "贏": "赢",
    "斷": "断", "絕": "绝", "會": "会", "見": "见", "緣": "缘", "運": "运",
    "尋": "寻", "趕": "赶", "顯": "显", "現": "现", "隱": "隐", "瞞": "瞒",
    "騙": "骗", "負": "负", "虧": "亏", "償": "偿", "報": "报", "應": "应",
    "該": "该", "須": "须", "認": "认", "識": "识", "曉": "晓", "瞭": "了",
    "釋": "释", "證": "证", "據": "据", "試": "试", "測": "测", "評": "评",
    "價": "价", "論": "论", "議": "议", "談": "谈", "講": "讲", "訴": "诉",
    "訓": "训", "練": "练", "導": "导", "領": "领", "帶": "带", "隨": "随",
    "從": "从", "擁": "拥", "牽": "牵", "撫": "抚", "脈": "脉",
    "躍": "跃", "經": "经", "歷": "历", "徑": "径", "跡": "迹", "蹤": "踪",
    "響": "响", "調": "调", "詞": "词", "譜": "谱", "彈": "弹", "撥": "拨",
    "擊": "击", "箏": "筝", "簫": "箫", "鈴": "铃", "鐺": "铛"
]

private let tradToSimpTransform = StringTransform(rawValue: "Traditional-Simplified")

public func foldChineseToSimplified(_ value: String) -> String {
    guard value.unicodeScalars.contains(where: { $0.value >= 0x3400 }) else {
        return value
    }
    let transformed = value.applyingTransform(tradToSimpTransform, reverse: false) ?? value
    var out = String()
    out.reserveCapacity(transformed.count)
    for ch in transformed {
        out.append(explicitTradToSimp[ch] ?? ch)
    }
    return out
}

// MARK: - Tag Sanitization & Normalization

private let unknownTags: Set<String> = [
    "unknown artist", "unknown album", "unknown",
    "未知", "未知艺术家", "未知艺人", "未知专辑", "<unknown>", "(unknown)"
]

public func usefulTag(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty,
          !unknownTags.contains(trimmed.lowercased()) else {
        return nil
    }
    return trimmed
}

public func networkTitle(_ value: String) -> String? {
    if value.contains("/") || value.contains("\\") || value.contains("@") ||
        value.contains("://") ||
        regexContains(MetadataPatterns.localPathHint, in: value.trimmingCharacters(in: .whitespacesAndNewlines)) ||
        regexContains(MetadataPatterns.controls, in: value) {
        return nil
    }
    let strippedSuffix = regexReplace(MetadataPatterns.audioSuffix, in: value, with: "")
    let strippedNum = regexReplace(MetadataPatterns.trackNumber, in: strippedSuffix, with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let clean = usefulTag(strippedNum), clean.count <= 128 else { return nil }
    let scalars = Array(clean.unicodeScalars)
    if scalars.count == 1 {
        return CharacterSet.letters.contains(scalars[0]) ? clean : nil
    }
    return scalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) ? clean : nil
}

public func networkHint(_ value: String?) -> String? {
    guard let clean = usefulTag(value),
          (1...128).contains(clean.count),
          !clean.contains("@"),
          !clean.contains("://"),
          !clean.contains("\\"),
          !regexContains(MetadataPatterns.localPathHint, in: clean),
          !regexContains(MetadataPatterns.controls, in: clean) else {
        return nil
    }
    return clean
}

public func containsCjk(_ value: String?) -> Bool {
    guard let value, !value.isEmpty else { return false }
    return regexContains(MetadataPatterns.cjkChar, in: value)
}

public func splitDashArtistTitle(_ title: String) -> (String, String)? {
    let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return nil }
    let match: NSTextCheckingResult
    let isTightDash: Bool
    if let spaced = regexMatches(MetadataPatterns.dashSplit, in: clean).first {
        match = spaced
        isTightDash = false
    } else {
        let tight = regexMatches(MetadataPatterns.tightDashSplit, in: clean)
        guard tight.count == 1, let only = tight.first else { return nil }
        match = only
        isTightDash = true
    }
    guard let matchRange = Range(match.range, in: clean) else { return nil }
    let left = String(clean[..<matchRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    let right = String(clean[matchRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    if left.isEmpty || right.isEmpty { return nil }
    if isTightDash && (left.count < 2 || right.count < 2 ||
        left.allSatisfy(\.isNumber) || right.allSatisfy(\.isNumber)) {
        return nil
    }
    let fromDash = String(clean[matchRange.lowerBound...])
    if regexContains(MetadataPatterns.leadingDashEdition, in: fromDash) { return nil }
    return (left, right)
}

public func stripTitleBracketsAndSuffixes(_ value: String) -> String {
    var current = value.trimmingCharacters(in: .whitespacesAndNewlines)
    for _ in 0..<4 {
        let next = regexReplace(
            MetadataPatterns.whitespace,
            in: regexReplace(MetadataPatterns.bracketedSegment, in: current, with: " "),
            with: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if next == current || next.isEmpty { break }
        current = next
    }
    let withoutFeat = regexReplace(MetadataPatterns.trailingFeatClause, in: current, with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if !withoutFeat.isEmpty { current = withoutFeat }
    let withoutDash = regexReplace(MetadataPatterns.trailingDashEdition, in: current, with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if !withoutDash.isEmpty { current = withoutDash }
    return regexReplace(MetadataPatterns.whitespace, in: current, with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

public func primaryArtistHint(_ artist: String?) -> String? {
    guard let safe = networkHint(artist) else { return nil }
    let first = regexSplit(MetadataPatterns.artistSeparator, safe).first?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (first?.isEmpty == false) ? first : safe
}

/// Folds collaborations ("Avicii, Audra Mae", "Avicii feat. X", "周杰伦 / 费玉清") to normalized primary artist ("avicii", "周杰伦").
public func primaryArtistKey(_ artist: String) -> String {
    if let first = normalizedArtistTokens(artist).first {
        return first
    }
    return normalizeTrackTag(artist)
}

public func normalizeTrackTag(_ value: String) -> String {
    let nfkc = value.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCompatibilityMapping
    let folded = foldChineseToSimplified(nfkc).lowercased()
    let spaced = regexReplace(MetadataPatterns.whitespaceOrDash, in: folded, with: " ")
    let stripped = stripPunctuationExceptPlusAmp(spaced)
    return regexReplace(MetadataPatterns.whitespace, in: stripped, with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func stripPunctuationExceptPlusAmp(_ text: String) -> String {
    var out = String()
    out.reserveCapacity(text.count)
    for scalar in text.unicodeScalars {
        if scalar == "+" || scalar == "&" {
            out.unicodeScalars.append(scalar)
        } else if CharacterSet.punctuationCharacters.contains(scalar) || CharacterSet.symbols.contains(scalar) {
            continue
        } else {
            out.unicodeScalars.append(scalar)
        }
    }
    return out
}

private func expandArtistAliases(_ token: String) -> [String] {
    var results: [String] = []
    let full = normalizeTrackTag(token)
    if !full.isEmpty { results.append(full) }

    let stripped = regexReplace(MetadataPatterns.bracketedSegment, in: token, with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if !stripped.isEmpty && stripped != token {
        let normStripped = normalizeTrackTag(stripped)
        if !normStripped.isEmpty { results.append(normStripped) }
        for m in regexMatches(MetadataPatterns.bracketedSegment, in: token) {
            guard let r = Range(m.range, in: token) else { continue }
            let rawSeg = String(token[r])
            if rawSeg.count >= 2 {
                let inner = String(rawSeg.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                let normInner = normalizeTrackTag(inner)
                if !normInner.isEmpty { results.append(normInner) }
            }
        }
    }

    if !full.isEmpty && containsCjk(full) && full.contains(where: { $0 >= "a" && $0 <= "z" }) {
        let hanOnly = regexMatches(MetadataPatterns.hanSegment, in: full)
            .compactMap { Range($0.range, in: full).map { String(full[$0]) } }
            .joined()
        if hanOnly.count >= 2 { results.append(hanOnly) }
        let latinOnly = regexMatches(MetadataPatterns.latinSegment, in: full)
            .compactMap { Range($0.range, in: full).map { String(full[$0]) } }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if latinOnly.count >= 2 { results.append(latinOnly) }
    }

    return deduplicatedOrdered(results)
}

public func normalizedArtistTokens(_ artist: String) -> [String] {
    let raw = artist.trimmingCharacters(in: .whitespacesAndNewlines)
    if raw.isEmpty { return [] }
    let parts = deduplicatedOrdered(
        regexSplit(MetadataPatterns.artistSeparator, raw)
            .map(normalizeTrackTag)
            .filter { !$0.isEmpty }
    )
    if !parts.isEmpty { return parts }
    let single = normalizeTrackTag(raw)
    return single.isEmpty ? [] : [single]
}

public func artistMatchScore(_ knownArtistRaw: String, _ candidateArtistRaw: String) -> Int? {
    let knownFull = normalizeTrackTag(knownArtistRaw)
    let candidateFull = normalizeTrackTag(candidateArtistRaw)
    if knownFull.isEmpty || candidateFull.isEmpty { return nil }
    if knownFull == candidateFull { return 24 }
    let knownTokens = normalizedArtistTokens(knownArtistRaw)
    let candidateTokens = normalizedArtistTokens(candidateArtistRaw)
    if knownTokens.isEmpty || candidateTokens.isEmpty { return nil }
    let knownSet = Set(knownTokens)
    let candidateSet = Set(candidateTokens)
    if knownSet == candidateSet { return 22 }
    if knownSet.isSuperset(of: candidateSet) || candidateSet.isSuperset(of: knownSet) { return 16 }
    if knownTokens.first == candidateTokens.first { return 14 }
    let knownAliases = Set(regexSplit(MetadataPatterns.artistSeparator, knownArtistRaw).flatMap(expandArtistAliases))
    let candidateAliases = Set(regexSplit(MetadataPatterns.artistSeparator, candidateArtistRaw).flatMap(expandArtistAliases))
    if !knownAliases.isDisjoint(with: candidateAliases) { return 15 }
    return nil
}

public func sameArtistEntity(_ first: String, _ second: String) -> Bool {
    if artistMatchScore(first, second) != nil { return true }
    let p1 = primaryArtistKey(first)
    let p2 = primaryArtistKey(second)
    return !p1.isEmpty && p1 == p2
}

/// Detects cover/tribute/karaoke/翻唱/伴奏 noise in candidate title, album, or artist when local title didn't ask for it.
public func isCoverOrTributeNoise(title: String, album: String, artist: String) -> Bool {
    let combined = "\(title) \(album) \(artist)".precomposedStringWithCompatibilityMapping
    return regexContains(MetadataPatterns.coverNoiseTerms, in: combined)
}

private func versionTokens(_ title: String, pattern: NSRegularExpression) -> Set<String> {
    let normalized = title.precomposedStringWithCompatibilityMapping.lowercased()
    var tokens: Set<String> = []
    for match in regexMatches(pattern, in: normalized) {
        guard let range = Range(match.range, in: normalized) else { continue }
        let v = regexReplace(MetadataPatterns.whitespace, in: String(normalized[range]), with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch v {
        case "现场", "现场版", "演唱", "演唱版": tokens.insert("live")
        case "伴奏", "纯音乐", "消音", "原声伴奏", "karaoke": tokens.insert("instrumental")
        case "翻唱", "致敬", "tribute": tokens.insert("cover")
        case "remaster", "remastered", "重制", "重制版": tokens.insert("remaster")
        default: tokens.insert(v)
        }
    }
    return tokens
}

public func metadataSearchTerms(title: String, artist: String?, album: String? = nil) -> [String] {
    guard let safeTitle = networkTitle(title) else { return [] }
    let safeArtist = networkHint(artist)
    let primaryArtist = primaryArtistHint(safeArtist)
    let safeAlbum = networkHint(album)
    var cleanTitle = safeTitle
    for _ in 0..<3 {
        let next = regexReplace(
            MetadataPatterns.whitespace,
            in: regexReplace(MetadataPatterns.searchDecoration, in: cleanTitle, with: " "),
            with: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if next == cleanTitle || next.isEmpty { break }
        cleanTitle = next
    }
    let baseTitle = stripTitleBracketsAndSuffixes(safeTitle)
    let hasBrackets = baseTitle != safeTitle

    let prioritized: [String]
    if (hasBrackets && safeTitle.contains("（")) || safeTitle.contains("【") || safeTitle.contains("「") {
        prioritized = [
            [baseTitle, primaryArtist].compactMap { $0 }.joined(separator: " "),
            [safeTitle, safeArtist, safeAlbum].compactMap { $0 }.joined(separator: " "),
            [safeTitle, safeArtist].compactMap { $0 }.joined(separator: " "),
            [cleanTitle, safeArtist].compactMap { $0 }.joined(separator: " "),
            baseTitle,
            safeTitle
        ]
    } else {
        prioritized = [
            [safeTitle, safeArtist, safeAlbum].compactMap { $0 }.joined(separator: " "),
            [safeTitle, safeArtist].compactMap { $0 }.joined(separator: " "),
            [cleanTitle, safeArtist, safeAlbum].compactMap { $0 }.joined(separator: " "),
            [cleanTitle, safeArtist].compactMap { $0 }.joined(separator: " "),
            [baseTitle, primaryArtist].compactMap { $0 }.joined(separator: " "),
            baseTitle,
            safeTitle,
            cleanTitle
        ]
    }

    let cleaned = prioritized
        .map { regexReplace(MetadataPatterns.whitespace, in: $0, with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    return Array(deduplicatedOrdered(cleaned).prefix(4))
}

public func hasExactMetadataCandidate(
    title: String,
    artist: String?,
    candidates: [TrackMetadataCandidate]
) -> Bool {
    guard let safeTitle = networkTitle(title) else { return false }
    let normalizedTitle = normalizeTrackTag(safeTitle)
    let baseTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(safeTitle))
    let safeArtist = networkHint(artist)
    return candidates.contains { cand in
        let hitNorm = normalizeTrackTag(cand.title)
        let hitBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(cand.title))
        let titleOk = hitNorm == normalizedTitle || (!baseTitle.isEmpty && hitBase == baseTitle)
        return titleOk && (safeArtist == nil || artistMatchScore(safeArtist!, cand.artist) != nil)
    }
}

// MARK: - Candidate Matching & Multi-Source / Dominant-Cluster Disambiguation

public func matchingTracks(
    title: String,
    artist: String?,
    album: String?,
    durationMs: Int64,
    candidates: [TrackMetadataCandidate]
) -> [TrackMetadataCandidate] {
    guard let safeTitle = networkTitle(title) else { return [] }
    let normalized = normalizeTrackTag(safeTitle)
    let baseNormalized = normalizeTrackTag(stripTitleBracketsAndSuffixes(safeTitle))
    let knownArtistRaw = networkHint(artist)
    let dashPair = splitDashArtistTitle(safeTitle)
    let knownAlbum = networkHint(album).map(normalizeTrackTag)
    let knownAlbumBase = networkHint(album).map {
        normalizeTrackTag(stripTitleBracketsAndSuffixes(regexReplace(MetadataPatterns.albumEditionSuffix, in: $0, with: "")))
    }
    let strongVersion = versionTokens(safeTitle, pattern: MetadataPatterns.hardVersionTerms)
    let softVersion = versionTokens(safeTitle, pattern: MetadataPatterns.softVersionTerms)
    let localWantsCoverNoise = isCoverOrTributeNoise(title: safeTitle, album: album ?? "", artist: artist ?? "")

    var ranked: [(hit: TrackMetadataCandidate, score: Int)] = []
    for hit in candidates {
        let hitNorm = normalizeTrackTag(hit.title)
        let hitBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(hit.title))
        let exactTitle = hitNorm == normalized
        let baseTitleMatch = !exactTitle && !baseNormalized.isEmpty && hitBase == baseNormalized

        var dashArtistScore: Int?
        var matchedViaDash = false
        if !exactTitle && !baseTitleMatch, let (left, right) = dashPair {
            let leftBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(left))
            let rightBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(right))
            let leftIsTitle = !leftBase.isEmpty && hitBase == leftBase
            let rightIsTitle = !rightBase.isEmpty && hitBase == rightBase
            if rightIsTitle {
                if let knownArtistRaw {
                    if sameArtistEntity(left, knownArtistRaw), let score = artistMatchScore(knownArtistRaw, hit.artist) {
                        dashArtistScore = score
                        matchedViaDash = true
                    }
                } else if let score = artistMatchScore(left, hit.artist) {
                    dashArtistScore = score
                    matchedViaDash = true
                }
            }
            if !matchedViaDash && leftIsTitle {
                if let knownArtistRaw {
                    if sameArtistEntity(right, knownArtistRaw), let score = artistMatchScore(knownArtistRaw, hit.artist) {
                        dashArtistScore = score
                        matchedViaDash = true
                    }
                } else if let score = artistMatchScore(right, hit.artist) {
                    dashArtistScore = score
                    matchedViaDash = true
                }
            }
        }
        if !exactTitle && !baseTitleMatch && !matchedViaDash { continue }

        // Reject cover/tribute/karaoke albums (e.g., Charlie Wang - "Avicii cover") unless local track requested one.
        let hitIsCoverNoise = isCoverOrTributeNoise(title: hit.title, album: hit.album, artist: hit.artist)
        if !localWantsCoverNoise && hitIsCoverNoise {
            continue
        }

        let hitStrong = versionTokens(hit.title, pattern: MetadataPatterns.hardVersionTerms)
        let effectiveArtistScore: Int
        if let knownArtistRaw {
            guard let score = artistMatchScore(knownArtistRaw, hit.artist) else { continue }
            effectiveArtistScore = score
        } else if let dashArtistScore {
            effectiveArtistScore = dashArtistScore
        } else {
            effectiveArtistScore = 0
        }
        let artistVerified = knownArtistRaw != nil || dashArtistScore != nil

        let versionBonus: Int
        if hitStrong == strongVersion {
            versionBonus = 16
        } else if !strongVersion.isEmpty && hitStrong.isEmpty && artistVerified {
            versionBonus = -6
        } else {
            continue
        }

        let diff: Int64? = (durationMs > 0 && hit.durationMs > 0) ? abs(durationMs - hit.durationMs) : nil
        let maxDiff: Int64 = (artistVerified && effectiveArtistScore >= 14) ? 18_000 : 7_000
        if let diff, diff > maxDiff { continue }

        let hitSoft = versionTokens(hit.title, pattern: MetadataPatterns.softVersionTerms)
        let titleScore = exactTitle ? 36 : (baseTitleMatch ? 28 : 26)
        let albumScore: Int
        if let knownAlbum {
            let hitAlbum = normalizeTrackTag(hit.album)
            let hitAlbumBase = normalizeTrackTag(
                stripTitleBracketsAndSuffixes(regexReplace(MetadataPatterns.albumEditionSuffix, in: hit.album, with: ""))
            )
            if hitAlbum == knownAlbum {
                albumScore = 14
            } else if let knownAlbumBase, !knownAlbumBase.isEmpty, hitAlbumBase == knownAlbumBase {
                albumScore = 10
            } else {
                albumScore = 0
            }
        } else {
            albumScore = 0
        }

        let durationScore: Int
        if let diff {
            if diff <= 1_500 { durationScore = 15 }
            else if diff <= 3_000 { durationScore = 10 }
            else if diff <= 5_000 { durationScore = 7 }
            else if diff <= 7_000 { durationScore = 4 }
            else { durationScore = 1 }
        } else {
            durationScore = 0
        }

        let softBonus = hitSoft == softVersion ? 3 : 0
        let coverBonus = coverUrls(hit).isEmpty ? 0 : 4
        let score = titleScore + versionBonus + effectiveArtistScore + albumScore + durationScore + softBonus + coverBonus
        ranked.append((hit, score))
    }

    return ranked.sorted { $0.score > $1.score }.map(\.hit)
}

public func bestAutomaticMatch(
    title: String,
    artist: String?,
    album: String?,
    durationMs: Int64,
    rows: [TrackMetadataCandidate]
) -> TrackMetadataCandidate? {
    let matches = matchingTracks(title: title, artist: artist, album: album, durationMs: durationMs, candidates: rows)
    guard let best = matches.first else { return nil }

    // When the local track already has a known artist, every candidate in `matches` was already verified
    // against that artist via `artistMatchScore`. Never falsely reject across collaborations/editions of
    // the known artist; prefer a cover-bearing match if `best` lacks artwork.
    if networkHint(artist) != nil {
        if coverUrls(best).isEmpty,
           let withCover = matches.first(where: { !coverUrls($0).isEmpty }) {
            return withCover
        }
        return best
    }

    // Fold collaborations to primary artist ("Avicii, Audra Mae" & "Avicii" -> same primary entity).
    let rivals = matches.filter { !sameArtistEntity(best.artist, $0.artist) }
    if !rivals.isEmpty {
        if let consensus = consensusAutomaticMatch(matches: matches, durationMs: durationMs) {
            return consensus
        }
        // Single-source dominant cluster: if top primary artist has multiple converging releases (e.g. >=2 hits
        // on the same primary artist & within ±5s of local duration) and strictly outnumbers every rival cluster,
        // auto-apply without requiring manual cover selection.
        if let dominant = dominantClusterAutomaticMatch(matches: matches, durationMs: durationMs) {
            return dominant
        }
        if durationMs <= 0 || best.durationMs <= 0 ||
            rivals.contains(where: { $0.durationMs <= 0 || abs($0.durationMs - durationMs) - abs(best.durationMs - durationMs) < 3_000 }) {
            return nil
        }
    }
    return best
}

private func clusterMatchesByPrimaryArtist(_ matches: [TrackMetadataCandidate]) -> [[TrackMetadataCandidate]] {
    var clusters: [[TrackMetadataCandidate]] = []
    for candidate in matches {
        if let idx = clusters.firstIndex(where: { sameArtistEntity($0[0].artist, candidate.artist) }) {
            clusters[idx].append(candidate)
        } else {
            clusters.append([candidate])
        }
    }
    return clusters
}

private func consensusAutomaticMatch(
    matches: [TrackMetadataCandidate],
    durationMs: Int64
) -> TrackMetadataCandidate? {
    let clusters = clusterMatchesByPrimaryArtist(matches)
    guard clusters.count >= 2 else { return nil }
    let ranked = clusters.map { group in
        (group: group, sourceCount: Set(group.map(\.source)).count)
    }.sorted { $0.sourceCount > $1.sourceCount }

    let top = ranked[0]
    let second = ranked[1]
    guard top.sourceCount >= 2 && top.sourceCount > second.sourceCount else { return nil }
    guard let chosen = top.group.first else { return nil }

    if durationMs > 0 {
        let topDiffs = top.group.compactMap { $0.durationMs > 0 ? abs($0.durationMs - durationMs) : nil }
        guard let bestDiff = topDiffs.min(), bestDiff <= 3_500 else { return nil }
        let rivalDiffs = ranked.dropFirst().flatMap(\.group)
            .compactMap { $0.durationMs > 0 ? abs($0.durationMs - durationMs) : nil }
        if let closestRivalDiff = rivalDiffs.min(), bestDiff > closestRivalDiff + 1_500 {
            return nil
        }
    }
    return chosen
}

private func dominantClusterAutomaticMatch(
    matches: [TrackMetadataCandidate],
    durationMs: Int64
) -> TrackMetadataCandidate? {
    let clusters = clusterMatchesByPrimaryArtist(matches)
    guard clusters.count >= 2 else { return nil }
    let sorted = clusters.sorted { $0.count > $1.count }
    let top = sorted[0]
    let second = sorted[1]
    guard top.count >= 2, top.count >= second.count * 2, let chosen = top.first else { return nil }
    if durationMs > 0 {
        let topDiffs = top.compactMap { $0.durationMs > 0 ? abs($0.durationMs - durationMs) : nil }
        guard let bestDiff = topDiffs.min(), bestDiff <= 5_000 else { return nil }
    }
    return chosen
}

// MARK: - Provider JSON Decoding & Cover URLs

public func publicImageUrl(_ value: String, audioDb: Bool = false) -> String? {
    let upgraded = value.lowercased().hasPrefix("http://") ? "https://" + value.dropFirst(7) : value
    guard upgraded.count <= 512,
          let components = URLComponents(string: upgraded),
          components.scheme?.lowercased() == "https",
          components.port == nil || components.port == 443,
          components.user == nil,
          components.password == nil,
          components.fragment == nil,
          let host = components.host?.lowercased() else {
        return nil
    }
    if let query = components.percentEncodedQuery {
        guard !audioDb,
              query.range(of: #"^param=\d{2,4}y\d{2,4}$"#, options: .regularExpression) != nil else {
            return nil
        }
    }
    let path = components.percentEncodedPath
    let allowed: Bool
    if audioDb {
        allowed = Set(["www.theaudiodb.com", "theaudiodb.com", "r2.theaudiodb.com"]).contains(host) &&
            (path.hasPrefix("/images/media/artist/thumb/") || path.hasPrefix("/images/media/album/thumb/"))
    } else {
        allowed = host == "music.126.net" || host.hasSuffix(".music.126.net")
    }
    guard allowed else { return nil }
    if !audioDb && (path.hasSuffix("/18686200114669622.jpg") || path.hasSuffix("/5639395138885805.jpg")) {
        return nil
    }
    let normalizedPath = path
        .replacingOccurrences(of: "%3d", with: "=", options: .caseInsensitive)
        .replacingOccurrences(of: "%2b", with: "+", options: .caseInsensitive)
    guard !normalizedPath.contains(".."),
          regexContains(MetadataPatterns.publicImagePath, in: normalizedPath) else { return nil }
    return upgraded
}

public func titleMetadataRows(json: [String: Any], source: MetadataSource) -> [TrackMetadataCandidate]? {
    let rawRows: [Any]?
    switch source {
    case .musicBrainz: rawRows = json["recordings"] as? [Any]
    case .deezer: rawRows = json["data"] as? [Any]
    case .itunes: rawRows = json["results"] as? [Any]
    case .netEase, .qqMusic, .theAudioDB: return nil
    }
    guard let rows = rawRows else { return nil }

    // Deezer geo-block quirk: HTTP 200 with data=[] and total>0. Return nil so caller fast-degrades/falls back.
    if source == .deezer && rows.isEmpty && jsonInt(json["total"]) > 0 {
        return nil
    }

    var parsed: [TrackMetadataCandidate] = []
    var seenIds: Set<String> = []
    for item in rows.prefix(24) {
        guard let row = item as? [String: Any] else { continue }
        switch source {
        case .itunes:
            let trackId = jsonInt64(row["trackId"])
            guard trackId > 0 else { continue }
            let id = String(trackId)
            guard let title = usefulTag(jsonString(row["trackName"])),
                  let artistName = usefulTag(jsonString(row["artistName"])) else { continue }
            let albumName = jsonString(row["collectionName"])
            let durationMs = max(0, jsonInt64(row["trackTimeMillis"]))
            let art100 = jsonString(row["artworkUrl100"])
            let covers: [String]
            if art100.hasPrefix("https://") {
                covers = deduplicatedOrdered([
                    regexReplace(MetadataPatterns.itunesThumbSize, in: art100, with: "/600x600bb.jpg"),
                    regexReplace(MetadataPatterns.itunesThumbSize, in: art100, with: "/1200x1200bb.jpg"),
                    art100
                ])
            } else {
                covers = []
            }
            if seenIds.insert(id).inserted {
                parsed.append(TrackMetadataCandidate(
                    id: id, title: title, artist: artistName, album: albumName,
                    durationMs: durationMs, source: .itunes,
                    coverRef: covers.first, alternateCovers: Array(covers.dropFirst())
                ))
            }

        case .deezer:
            let id = jsonStringOrNumber(row["id"])
            guard !id.isEmpty, let title = usefulTag(jsonString(row["title"])) else { continue }
            let artistDict = row["artist"] as? [String: Any]
            guard let name = usefulTag(jsonString(artistDict?["name"])) else { continue }
            let albumDict = row["album"] as? [String: Any]
            let covers = deduplicatedOrdered(
                ["cover_xl", "cover_big", "cover_medium"].compactMap { field -> String? in
                    let u = jsonString(albumDict?[field])
                    guard u.hasPrefix("https://"),
                          !u.contains("/d41d8cd98f00b204e9800998ecf8427e/"),
                          !u.contains("/cover//") else { return nil }
                    return u
                }
            )
            let durationMs = max(0, jsonInt64(row["duration"])) * 1_000
            if seenIds.insert(id).inserted {
                parsed.append(TrackMetadataCandidate(
                    id: id, title: title, artist: name,
                    album: jsonString(albumDict?["title"]),
                    durationMs: durationMs, source: .deezer,
                    coverRef: covers.first, alternateCovers: Array(covers.dropFirst())
                ))
            }

        case .musicBrainz:
            let id = jsonString(row["id"])
            guard !id.isEmpty, let title = usefulTag(jsonString(row["title"])),
                  let credit = row["artist-credit"] as? [[String: Any]] else { continue }
            var artistBuilder = ""
            for part in credit.prefix(9) {
                let directName = jsonString(part["name"])
                if !directName.isEmpty {
                    artistBuilder += directName
                } else if let artistObj = part["artist"] as? [String: Any] {
                    artistBuilder += jsonString(artistObj["name"])
                }
                artistBuilder += jsonString(part["joinphrase"])
            }
            let artistName = artistBuilder.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artistName.isEmpty else { continue }
            let releases = (row["releases"] as? [[String: Any]]) ?? []
            let options = Array(releases.prefix(16))
            let officialPrimary = options.first { rel in
                jsonString(rel["status"]).caseInsensitiveCompare("Official") == .orderedSame &&
                    Set(["Album", "Single", "EP"]).contains(jsonString((rel["release-group"] as? [String: Any])?["primary-type"]))
            }
            let release = officialPrimary
                ?? options.first { jsonString($0["status"]).caseInsensitiveCompare("Official") == .orderedSame }
                ?? options.first
            let releaseId = release.flatMap { r -> String? in
                let s = jsonString(r["id"])
                return regexContains(MetadataPatterns.mbId, in: s) ? s : nil
            }
            let groupId = (release?["release-group"] as? [String: Any]).flatMap { g -> String? in
                let s = jsonString(g["id"])
                return regexContains(MetadataPatterns.mbId, in: s) ? s : nil
            }
            let coverRef = (releaseId != nil || groupId != nil) ? "\(releaseId ?? ""):\(groupId ?? "")" : nil
            let durationMs = max(0, jsonInt64(row["length"]))
            if seenIds.insert(id).inserted {
                parsed.append(TrackMetadataCandidate(
                    id: id, title: title, artist: artistName,
                    album: jsonString(release?["title"]),
                    durationMs: durationMs, source: .musicBrainz,
                    coverRef: coverRef
                ))
            }

        case .netEase, .qqMusic, .theAudioDB:
            continue
        }
    }

    if !rows.isEmpty && parsed.isEmpty { return nil }
    return parsed
}

public func coverUrls(_ candidate: TrackMetadataCandidate) -> [String] {
    func normalizeHttps(_ raw: String) -> String {
        raw.lowercased().hasPrefix("http://") ? "https://" + raw.dropFirst(7) : raw
    }
    switch candidate.source {
    case .deezer, .itunes:
        return ([candidate.coverRef].compactMap { $0 } + candidate.alternateCovers)
            .map(normalizeHttps)
            .filter { $0.hasPrefix("https://") }
    case .netEase:
        let direct = ([candidate.coverRef].compactMap { $0 } + candidate.alternateCovers).compactMap { url -> String? in
            if let ne = publicImageUrl(url) { return ne }
            let up = normalizeHttps(url)
            return allowedMetadataUrl(up, image: true) != nil ? up : nil
        }
        return deduplicatedOrdered(direct)
    case .qqMusic:
        return ([candidate.coverRef].compactMap { $0 } + candidate.alternateCovers)
            .map(normalizeHttps)
            .filter { allowedMetadataUrl($0, image: true) != nil }
    case .theAudioDB:
        return [candidate.coverRef.flatMap { publicImageUrl($0, audioDb: true) }].compactMap { $0 }
    case .musicBrainz:
        let parts = (candidate.coverRef ?? ":").split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let release = parts.first ?? ""
        let group = parts.count > 1 ? parts[1] : ""
        var urls: [String] = []
        if regexContains(MetadataPatterns.mbId, in: release) {
            urls.append("https://coverartarchive.org/release/\(release)/front-1200")
        }
        if regexContains(MetadataPatterns.mbId, in: group) {
            urls.append("https://coverartarchive.org/release-group/\(group)/front-1200")
        }
        return urls
    }
}

public func allowedMetadataUrl(_ value: String, image: Bool) -> URL? {
    let normalized = value.lowercased().hasPrefix("http://") ? "https://" + value.dropFirst(7) : value
    guard let components = URLComponents(string: normalized),
          components.scheme?.lowercased() == "https",
          components.user == nil,
          components.password == nil,
          components.fragment == nil,
          components.port == nil || components.port == 443,
          let host = components.host?.lowercased(),
          !components.percentEncodedPath.isEmpty,
          let url = components.url else {
        return nil
    }
    func below(_ domain: String) -> Bool {
        host == domain || host.hasSuffix(".\(domain)")
    }
    if image {
        let allowed = below("coverartarchive.org") ||
            below("archive.org") ||
            below("dzcdn.net") ||
            below("y.gtimg.cn") ||
            below("kuwo.cn") ||
            below("joox.com") ||
            below("gdstudio.xyz") ||
            (below("mzstatic.com") && components.percentEncodedPath.hasPrefix("/image/thumb/")) ||
            publicImageUrl(normalized) != nil ||
            publicImageUrl(normalized, audioDb: true) != nil
        return allowed ? url : nil
    } else {
        let allowed = host == "musicbrainz.org" || host == "api.deezer.com" || host == "itunes.apple.com"
        return allowed ? url : nil
    }
}

public func safeCoverCandidates(
    _ options: [TrackMetadataCandidate],
    countryCode: String? = Locale.current.region?.identifier
) -> [String] {
    let isCN = (countryCode ?? "").caseInsensitiveCompare("CN") == .orderedSame
    let providers: [MetadataSource] = isCN
        ? [.netEase, .itunes, .qqMusic, .musicBrainz, .deezer, .theAudioDB]
        : [.musicBrainz, .deezer, .itunes, .netEase, .qqMusic, .theAudioDB]
    let perSource: [[String]] = providers.map { source in
        deduplicatedOrdered(options.filter { $0.source == source }.flatMap(coverUrls))
    }
    var interleaved: [String] = []
    for idx in 0...2 {
        for list in perSource where idx < list.count {
            interleaved.append(list[idx])
        }
    }
    return Array(deduplicatedOrdered(interleaved).filter { allowedMetadataUrl($0, image: true) != nil }.prefix(8))
}

// MARK: - Metadata Retry & Queue Policies

public let metadataRetryBaseDelayMs: Int64 = 45_000
public let metadataNoMatchCooldownMs: Int64 = 15 * 60_000
public let metadataRetryMaxDelayMs: Int64 = 24 * 60 * 60_000
public let metadataRetryMaxAttempts = 4
public let metadataRetryMaxTracks = 384
public let retryJitterFraction = 0.2

private func metadataFailurePrecedence(_ failure: OnlineLookupFailure) -> Int {
    switch failure {
    case .permission: return 6
    case .other: return 5
    case .noMatch: return 4
    case .rateLimit: return 3
    case .parse: return 2
    case .transient: return 1
    case .none: return 0
    }
}

public func metadataFailureRetryable(_ failure: OnlineLookupFailure) -> Bool {
    failure == .rateLimit || failure == .parse || failure == .transient
}

public func metadataHasRetryableFailure(_ outcomes: [MetadataSourceOutcome]) -> Bool {
    outcomes.contains { $0.attempted && $0.retryableFailure }
}

public func metadataRetryAfter(status: Int, header: String?, wallMilliseconds: Int64 = wallMillis()) -> Int64? {
    (status == 429 || status == 503) ? parseRetryAfterMilliseconds(header, wallMilliseconds: wallMilliseconds) : nil
}

public func strongestMetadataFailure(_ signals: [MetadataFailureSignal]) -> MetadataFailureSignal {
    guard let strongest = signals.filter({ $0.failure != .none })
        .max(by: { metadataFailurePrecedence($0.failure) < metadataFailurePrecedence($1.failure) }) else {
        return MetadataFailureSignal(failure: .none)
    }
    let statuses = signals.filter { $0.failure == strongest.failure }.compactMap(\.status)
    let status: Int?
    if strongest.failure == .noMatch && statuses.contains(404) {
        status = 404
    } else {
        status = statuses.min()
    }
    return MetadataFailureSignal(failure: strongest.failure, status: status)
}

public func strongestRetryableFailure(_ signals: [MetadataFailureSignal]) -> OnlineLookupFailure? {
    signals.map(\.failure)
        .filter(metadataFailureRetryable)
        .max(by: { metadataFailurePrecedence($0) < metadataFailurePrecedence($1) })
}

public func metadataEnrichmentDecision(
    signals: [MetadataFailureSignal],
    hasRetryableFailure: Bool,
    hasAutomaticMatch: Bool = true,
    missingArtworkWithoutCandidate: Bool = false
) -> MetadataEnrichmentDecision {
    let strongest = strongestMetadataFailure(signals)
    if hasRetryableFailure {
        return MetadataEnrichmentDecision(
            disposition: .transientRetry,
            failure: strongest.failure != .none ? strongest.failure : .transient,
            status: strongest.status,
            retryCause: strongestRetryableFailure(signals) ?? .transient
        )
    }
    let disposition: MetadataEnrichmentDisposition
    switch strongest.failure {
    case .permission, .other: disposition = .permanent
    case .noMatch: disposition = .noMatchCooldown
    default: disposition = .clear
    }
    if disposition == .clear && (!hasAutomaticMatch || missingArtworkWithoutCandidate) {
        return MetadataEnrichmentDecision(
            disposition: .noMatchCooldown,
            failure: strongest.failure != .none ? strongest.failure : .noMatch,
            status: strongest.status
        )
    }
    return MetadataEnrichmentDecision(disposition: disposition, failure: strongest.failure, status: strongest.status)
}

public func metadataRetryDelay(
    retryNumber: Int,
    retryAfterMillis: Int64? = nil,
    random: () -> Double = { Double.random(in: 0.0...1.0) }
) -> Int64 {
    let exponent = min(max(retryNumber, 1) - 1, 20)
    let backoff = min(metadataRetryBaseDelayMs << exponent, metadataRetryMaxDelayMs)
    let clampedRandom = min(max(random(), 0.0), 1.0)
    let factor = 1.0 - retryJitterFraction + 2.0 * retryJitterFraction * clampedRandom
    let jittered = min(Int64(Double(backoff) * factor), metadataRetryMaxDelayMs)
    let floor = max(retryAfterMillis ?? 0, 0)
    return min(max(jittered, floor), metadataRetryMaxDelayMs)
}

public enum MetadataRetryState: String, Sendable, Equatable {
    case transientPending
    case noMatchCooldown
    case permanent
}

public final class MetadataRetryCoordinator: @unchecked Sendable {
    private struct Entry {
        let state: MetadataRetryState
        var attempts: Int
        var dueAt: Int64
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var insertionOrder: [String] = []
    private let clock: @Sendable () -> Int64
    private let maxAttempts: Int
    private let random: @Sendable () -> Double

    public init(
        clock: @escaping @Sendable () -> Int64 = { monotonicMillis() },
        maxAttempts: Int = metadataRetryMaxAttempts,
        random: @escaping @Sendable () -> Double = { Double.random(in: 0.0...1.0) }
    ) {
        self.clock = clock
        self.maxAttempts = maxAttempts
        self.random = random
    }

    private func touchLocked(_ key: String) {
        if let idx = insertionOrder.firstIndex(of: key) {
            insertionOrder.remove(at: idx)
        }
        insertionOrder.append(key)
        while insertionOrder.count > metadataRetryMaxTracks {
            let oldest = insertionOrder.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    public func isDue(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return true }
        switch entry.state {
        case .transientPending: return entry.attempts <= maxAttempts && clock() >= entry.dueAt
        case .noMatchCooldown: return clock() >= entry.dueAt
        case .permanent: return false
        }
    }

    public func state(for key: String) -> MetadataRetryState? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.state
    }

    public func attempts(for key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.attempts ?? 0
    }

    @discardableResult
    public func scheduleRetry(
        key: String,
        retryAfterMillis: Int64? = nil,
        failure: OnlineLookupFailure = .transient,
        hasRetryableFailure: Bool? = nil
    ) -> Bool {
        let retryable = hasRetryableFailure ?? metadataFailureRetryable(failure)
        guard retryable else { return false }
        lock.lock()
        defer { lock.unlock() }
        let previous = entries[key]
        if previous?.state == .permanent { return false }
        let prevAttempts = previous?.attempts ?? 0
        if prevAttempts >= maxAttempts {
            entries[key] = Entry(state: .permanent, attempts: maxAttempts + 1, dueAt: Int64.max)
            touchLocked(key)
            return false
        }
        let nextAttempt = prevAttempts + 1
        let delay = metadataRetryDelay(retryNumber: nextAttempt, retryAfterMillis: retryAfterMillis, random: random)
        let now = clock()
        let dueAt = now > Int64.max - delay ? Int64.max : now + delay
        entries[key] = Entry(state: .transientPending, attempts: nextAttempt, dueAt: dueAt)
        touchLocked(key)
        return true
    }

    public func deferWithoutRetry(key: String, delayMillis: Int64 = metadataNoMatchCooldownMs) {
        lock.lock()
        defer { lock.unlock() }
        let bounded = min(max(delayMillis, 0), metadataRetryMaxDelayMs)
        let now = clock()
        let dueAt = now > Int64.max - bounded ? Int64.max : now + bounded
        entries[key] = Entry(state: .noMatchCooldown, attempts: entries[key]?.attempts ?? 0, dueAt: dueAt)
        touchLocked(key)
    }

    public func deferPermanently(key: String) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = Entry(state: .permanent, attempts: entries[key]?.attempts ?? 0, dueAt: Int64.max)
        touchLocked(key)
    }

    /// Clears NO_MATCH_COOLDOWN when late duration arrives so the track gets another chance to disambiguate.
    public func clearNoMatchCooldownIfPresent(key: String) {
        lock.lock()
        defer { lock.unlock() }
        if entries[key]?.state == .noMatchCooldown {
            entries.removeValue(forKey: key)
            insertionOrder.removeAll { $0 == key }
        }
    }

    public func clear(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: key)
        insertionOrder.removeAll { $0 == key }
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        insertionOrder.removeAll()
    }

    /// Earliest remaining milliseconds until any `transientPending` key in `keys` becomes due for retry.
    public func nextTransientRetryDelayMillis(for keys: [String]) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        let now = clock()
        var earliest: Int64?
        for key in keys {
            guard let entry = entries[key],
                  entry.state == .transientPending,
                  entry.attempts <= maxAttempts else { continue }
            let remaining = max(0, entry.dueAt - now)
            if let current = earliest {
                earliest = min(current, remaining)
            } else {
                earliest = remaining
            }
        }
        return earliest
    }
}

public func nextAutomaticMetadataTrack(
    catalogOrder: [String],
    currentId: String?,
    visibleIds: [String],
    dueIds: Set<String>,
    excluded: Set<String> = []
) -> String? {
    nextAutomaticMetadataTracks(
        catalogOrder: catalogOrder,
        currentId: currentId,
        visibleIds: visibleIds,
        dueIds: dueIds,
        limit: 1,
        excluded: excluded
    ).first
}

public func nextAutomaticMetadataTracks(
    catalogOrder: [String],
    currentId: String?,
    visibleIds: [String],
    dueIds: Set<String>,
    limit: Int,
    excluded: Set<String> = []
) -> [String] {
    guard limit > 0, !dueIds.isEmpty else { return [] }
    let catalog = deduplicatedOrdered(catalogOrder.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    guard !catalog.isEmpty else { return [] }

    let catalogSet = Set(catalog)
    var priority: [String] = []
    priority.reserveCapacity(catalog.count)
    if let currentId, catalogSet.contains(currentId) {
        priority.append(currentId)
    }
    for id in visibleIds where catalogSet.contains(id) {
        priority.append(id)
    }
    priority.append(contentsOf: catalog)

    return Array(
        deduplicatedOrdered(priority)
            .filter { dueIds.contains($0) && !excluded.contains($0) }
            .prefix(limit)
    )
}

// MARK: - Internal Utilities

func deduplicatedOrdered<T: Hashable>(_ items: [T]) -> [T] {
    var seen = Set<T>()
    var out: [T] = []
    out.reserveCapacity(items.count)
    for item in items where seen.insert(item).inserted {
        out.append(item)
    }
    return out
}

func jsonString(_ value: Any?) -> String {
    (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

func jsonStringOrNumber(_ value: Any?) -> String {
    if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
    if let n = value as? NSNumber { return n.stringValue }
    return ""
}

func jsonInt(_ value: Any?, default defaultValue: Int = 0) -> Int {
    if let i = value as? Int { return i }
    if let n = value as? NSNumber { return n.intValue }
    if let s = value as? String, let i = Int(s) { return i }
    return defaultValue
}

func jsonInt64(_ value: Any?, default defaultValue: Int64 = 0) -> Int64 {
    if let i = value as? Int64 { return i }
    if let i = value as? Int { return Int64(i) }
    if let n = value as? NSNumber { return n.int64Value }
    if let s = value as? String, let i = Int64(s) { return i }
    return defaultValue
}

func jsonDouble(_ value: Any?) -> Double? {
    if let d = value as? Double, d.isFinite { return d }
    if let n = value as? NSNumber {
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }
    if let s = value as? String, let d = Double(s), d.isFinite { return d }
    return nil
}

func jsonBool(_ value: Any?, default defaultValue: Bool = false) -> Bool {
    if let b = value as? Bool { return b }
    if let n = value as? NSNumber { return n.boolValue }
    return defaultValue
}
