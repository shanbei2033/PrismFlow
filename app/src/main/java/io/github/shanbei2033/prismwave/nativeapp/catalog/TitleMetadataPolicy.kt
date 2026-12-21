package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.text.Normalizer
import java.util.Locale
import org.json.JSONObject
import kotlin.math.abs

internal enum class MetadataSource { MusicBrainz, Deezer, ITunes, NetEase, TheAudioDB, GdStudio }
internal data class TrackMetadataCandidate(
    val id: String, val title: String, val artist: String, val album: String,
    val durationMs: Long, val source: MetadataSource, val coverRef: String? = null,
    val alternateCovers: List<String> = emptyList()
)

private val trackNumber = Regex("""^\s*\d{1,3}(?:\s*[.\-–_]\s*|\s{2,})""")
private val audioSuffix = Regex("""\.(?:mp3|flac|m4a|aac|wav|opus|ogg|alac|wma)$""", RegexOption.IGNORE_CASE)
private val hardVersionTerms = Regex(
    """(?:\b(?:live|karaoke|instrumental|remix|sped\s*up|slowed|acoustic|cover|demo|dj)\b|伴奏|纯音乐|消音|翻唱|现场版?|演唱版?|原声伴奏)""",
    RegexOption.IGNORE_CASE,
)
private val coverNoiseTerms = Regex(
    """(?:\b(?:cover|covers|tribute|karaoke|instrumental|remix(?:ed|es)?|remixes|sped\s*up|slowed|nightcore|8-?bit|lullaby|piano\s+version|backing\s+track)\b|翻唱|伴奏|纯音乐|消音|原声伴奏|致敬|八音盒)""",
    RegexOption.IGNORE_CASE,
)
internal fun isCoverOrTributeNoise(title: String, album: String = "", artist: String = ""): Boolean =
    coverNoiseTerms.containsMatchIn(title) || coverNoiseTerms.containsMatchIn(album) || coverNoiseTerms.containsMatchIn(artist)
private val softVersionTerms = Regex(
    """(?:\b(?:remaster(?:ed)?|radio\s*(?:edit|mix)|original(?:\s+(?:version|mix|edit))?|single\s+version|album\s+version|club\s+mix|acoustic|unplugged|extended(?:\s+(?:version|mix|edit))?|edit|version|ver\.?)\b|重制版?|无损|官方版?|正式版?|完整版?|原曲)""",
    RegexOption.IGNORE_CASE,
)
private val searchDecoration = Regex(
    """\[[^\]]*\]|\([^)]*\)|（[^）]*）|【[^】]*】|「[^」]*」|『[^』]*』|〔[^〕]*〕|〈[^〉]*〉|《[^》]*》|\{[^}]*\}|\b(?:feat|ft|with)\b\.?""",
    RegexOption.IGNORE_CASE,
)
private val bracketedSegment = Regex(
    """\([^()]*\)|\[[^\[\]]*\]|（[^（）]*）|【[^【】]*】|「[^「」]*」|『[^『』]*』|〔[^〔〕]*〕|〈[^〈〉]*〉|《[^《》]*》|\{[^{}]*\}""",
)
private val trailingFeatClause = Regex("""\s+(?:feat\.?|ft\.?|featuring|with)\s+.+$""", RegexOption.IGNORE_CASE)
private val editionSuffixCore =
    """(?:live|karaoke|instrumental|remix|remaster(?:ed)?(?:\s+\d{4})?|sped\s*up|slowed(?:\s*\+\s*reverb)?|acoustic(?:\s+version)?|cover|radio\s*(?:edit|mix)|original(?:\s+(?:version|mix|edit))?|extended(?:\s+(?:version|mix|edit))?|club\s+mix|single\s+version|album\s+version|demo|version|ver\.?|edit|mix|ost|bgm|dj|伴奏|纯音乐|消音|现场版?|演唱版?|影视版?|电影版?|电视版?|完整版?|原版|原曲|无损|高音质|官方版?|正式版?|\d{4}\s*remaster(?:ed)?)"""
private val trailingDashEdition = Regex("""\s+[-–—]\s*$editionSuffixCore.*$""", RegexOption.IGNORE_CASE)
private val leadingDashEdition = Regex("""^\s*[-–—]\s*$editionSuffixCore(?:\b|$|\s|[(（\[【])""", RegexOption.IGNORE_CASE)
private val artistSeparator = Regex("""(?:\s*(?:[,，、;；&＆~～×]|\b(?:feat\.?|ft\.?|featuring|with|and)\b)\s*|\s+/\s+|\s+[xX]\s+)""", RegexOption.IGNORE_CASE)
private val controls = Regex("[\\p{Cntrl}\\p{Cf}]")
private val unknown = setOf("unknown artist","unknown album","unknown","未知","未知艺术家","未知艺人","未知专辑","<unknown>","(unknown)")
internal fun usefulTag(value: String?): String? = value?.trim()?.takeIf {
    it.isNotBlank() && it.lowercase(Locale.ROOT) !in unknown
}
internal fun networkTitle(value: String): String? {
    // Only this track's title, never its local URI, directory, an email, or a URL.
    if (value.contains('/') || value.contains('\\') || value.contains('@') ||
        value.contains("://") || localPathHint.containsMatchIn(value.trim()) ||
        controls.containsMatchIn(value)) return null
    return usefulTag(value.replace(audioSuffix, "").replace(trackNumber, "").trim())?.takeIf {
        it.length <= 128 && if (it.codePointCount(0, it.length) == 1) Character.isLetter(it.codePointAt(0))
        else it.any(Char::isLetterOrDigit)
    }
}
private val localPathHint = Regex("""^(?:[/\\]|~[/\\]|[A-Za-z]:[/\\]|(?:file|content):)""", RegexOption.IGNORE_CASE)
internal fun networkHint(value: String?): String? = usefulTag(value)?.takeIf {
    it.length in 1..128 && !it.contains('@') && !it.contains("://") && !it.contains('\\') &&
        !localPathHint.containsMatchIn(it) && !controls.containsMatchIn(it)
}

private val dashSplitPattern = Regex("""\s+[-–—]\s+""")
private val tightDashSplitPattern = Regex("""(?<=\S)-(?=\S)""")
private val cjkCharPattern = Regex("""[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]""")
private val latinSegmentPattern = Regex("""[a-z0-9]+(?:\s+[a-z0-9]+)*""")
private val hanSegmentPattern = Regex("""[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]+""")
private val albumEditionSuffix = Regex("""\s*[-–—]\s*(?:single|ep)\s*$""", RegexOption.IGNORE_CASE)

private val icuTradToSimp: Any? by lazy {
    runCatching {
        val cls = Class.forName("android.icu.text.Transliterator")
        val getInstance = cls.getMethod("getInstance", String::class.java)
        getInstance.invoke(null, "Traditional-Simplified")
    }.getOrNull()
}
private val icuTransliterateMethod by lazy {
    icuTradToSimp?.javaClass?.getMethod("transliterate", String::class.java)
}

private val fallbackTradToSimp: Map<Char, Char> = mapOf(
    '倫' to '伦', '葉' to '叶', '紅' to '红', '愛' to '爱', '髮' to '发', '發' to '发',
    '風' to '风', '夢' to '梦', '樂' to '乐', '陳' to '陈', '張' to '张', '劉' to '刘',
    '謝' to '谢', '鄧' to '邓', '華' to '华', '東' to '东', '國' to '国', '簡' to '简',
    '單' to '单', '師' to '师', '遊' to '游', '結' to '结', '隊' to '队', '飛' to '飞',
    '雲' to '云', '聽' to '听', '說' to '说', '話' to '话', '聲' to '声', '專' to '专',
    '輯' to '辑', '獨' to '独', '遠' to '远', '離' to '离', '淚' to '泪', '願' to '愿',
    '憶' to '忆', '懷' to '怀', '戀' to '恋', '歲' to '岁', '語' to '语', '詩' to '诗',
    '畫' to '画', '藍' to '蓝', '誰' to '谁', '傷' to '伤', '錯' to '错', '遺' to '遗',
    '覺' to '觉', '邊' to '边', '過' to '过', '還' to '还', '來' to '来', '時' to '时',
    '間' to '间', '無' to '无', '盡' to '尽', '與' to '与', '為' to '为', '樣' to '样',
    '麼' to '么', '讓' to '让', '譲' to '让', '給' to '给', '對' to '对', '開' to '开', '關' to '关',
    '門' to '门', '燈' to '灯', '電' to '电', '視' to '视', '戲' to '戏', '劇' to '剧',
    '場' to '场', '錄' to '录', '鋼' to '钢', '號' to '号', '記' to '记', '寫' to '写',
    '讀' to '读', '問' to '问', '題' to '题', '選' to '选', '擇' to '择', '動' to '动',
    '靜' to '静', '陽' to '阳', '陰' to '阴', '節' to '节', '氣' to '气', '島' to '岛',
    '嶼' to '屿', '灣' to '湾', '臺' to '台', '廣' to '广', '漢' to '汉', '龍' to '龙',
    '鳳' to '凤', '鳥' to '鸟', '魚' to '鱼', '貓' to '猫', '馬' to '马', '車' to '车',
    '橋' to '桥', '樓' to '楼', '園' to '园', '樹' to '树', '買' to '买', '賣' to '卖',
    '錢' to '钱', '銀' to '银', '鐵' to '铁', '鐘' to '钟', '鏡' to '镜', '鎖' to '锁',
    '顏' to '颜', '頭' to '头', '臉' to '脸', '體' to '体', '醫' to '医', '學' to '学',
    '習' to '习', '業' to '业', '實' to '实', '驗' to '验', '際' to '际', '變' to '变',
    '轉' to '转', '傳' to '传', '統' to '统', '網' to '网', '絡' to '络', '線' to '线',
    '編' to '编', '織' to '织', '繪' to '绘', '繽' to '缤', '紛' to '纷', '絢' to '绚',
    '爛' to '烂', '燦' to '灿', '輝' to '辉', '閃' to '闪', '爍' to '烁', '飄' to '飘',
    '蕩' to '荡', '滾' to '滚', '燙' to '烫', '滅' to '灭', '燒' to '烧', '煙' to '烟',
    '塵' to '尘', '霧' to '雾', '櫻' to '樱', '楓' to '枫', '蘭' to '兰', '蓮' to '莲',
    '靈' to '灵', '傑' to '杰', '駿' to '骏', '鴻' to '鸿', '瑋' to '玮', '澤' to '泽',
    '軒' to '轩', '凱' to '凯', '韻' to '韵', '麗' to '丽', '潔' to '洁', '瑩' to '莹',
    '瑤' to '瑶', '姍' to '姗', '嫻' to '娴', '強' to '强', '偉' to '伟', '榮' to '荣',
    '賢' to '贤', '達' to '达', '慶' to '庆', '聖' to '圣', '寶' to '宝', '貴' to '贵',
    '財' to '财', '順' to '顺', '興' to '兴', '歡' to '欢', '誕' to '诞', '禮' to '礼',
    '讚' to '赞', '嘆' to '叹', '驚' to '惊', '憤' to '愤', '憂' to '忧', '鬱' to '郁',
    '煩' to '烦', '惱' to '恼', '厭' to '厌', '瘋' to '疯', '癡' to '痴', '醜' to '丑',
    '惡' to '恶', '壞' to '坏', '窮' to '穷', '貧' to '贫', '賤' to '贱', '難' to '难',
    '艱' to '艰', '險' to '险', '災' to '灾', '禍' to '祸', '亂' to '乱', '戰' to '战',
    '爭' to '争', '鬥' to '斗', '勝' to '胜', '敗' to '败', '輸' to '输', '贏' to '赢',
    '斷' to '断', '絕' to '绝', '會' to '会', '見' to '见', '緣' to '缘', '運' to '运',
    '尋' to '寻', '趕' to '赶', '顯' to '显', '現' to '现', '隱' to '隐', '瞞' to '瞒',
    '騙' to '骗', '負' to '负', '虧' to '亏', '償' to '偿', '報' to '报', '應' to '应',
    '該' to '该', '須' to '须', '認' to '认', '識' to '识', '曉' to '晓', '瞭' to '了',
    '釋' to '释', '證' to '证', '據' to '据', '試' to '试', '測' to '测', '評' to '评',
    '價' to '价', '論' to '论', '議' to '议', '談' to '谈', '講' to '讲', '訴' to '诉',
    '訓' to '训', '練' to '练', '導' to '导', '領' to '领', '帶' to '带', '隨' to '随',
    '從' to '从', '擁' to '拥', '牽' to '牵', '撫' to '抚', '氣' to '气', '脈' to '脉',
    '躍' to '跃', '經' to '经', '歷' to '历', '徑' to '径', '跡' to '迹', '蹤' to '踪',
    '響' to '响', '調' to '调', '詞' to '词', '譜' to '谱', '彈' to '弹', '撥' to '拨',
    '擊' to '击', '箏' to '筝', '簫' to '箫', '鈴' to '铃', '鐺' to '铛',
)

internal fun foldChineseToSimplified(value: String): String {
    if (value.none { it.code >= 0x3400 }) return value
    val icu = icuTradToSimp
    val method = icuTransliterateMethod
    if (icu != null && method != null) {
        runCatching { method.invoke(icu, value) as? String }.getOrNull()?.let { return it }
    }
    return buildString(value.length) {
        for (ch in value) append(fallbackTradToSimp[ch] ?: ch)
    }
}

internal fun containsCjk(value: String?): Boolean = !value.isNullOrEmpty() && cjkCharPattern.containsMatchIn(value)

internal fun splitDashArtistTitle(title: String): Pair<String, String>? {
    val clean = title.trim()
    val match = dashSplitPattern.find(clean) ?: run {
        val tight = tightDashSplitPattern.findAll(clean).toList()
        if (tight.size == 1) tight.single() else null
    } ?: return null
    val left = clean.substring(0, match.range.first).trim()
    val right = clean.substring(match.range.last + 1).trim()
    if (left.isBlank() || right.isBlank()) return null
    if (match.value == "-" && (left.length < 2 || right.length < 2 || left.all(Char::isDigit) || right.all(Char::isDigit))) {
        return null
    }
    // Do not split edition suffixes like "Song - Live" or "Song - Remastered",
    // while still splitting "Artist - Song - Radio Edit" on the first dash.
    if (leadingDashEdition.containsMatchIn(clean.substring(match.range.first))) return null
    return left to right
}

internal fun stripTitleBracketsAndSuffixes(value: String): String {
    var current = value.trim()
    repeat(4) {
        val next = bracketedSegment.replace(current, " ").replace(Regex("\\s+"), " ").trim()
        if (next == current || next.isBlank()) return@repeat
        current = next
    }
    val withoutFeat = trailingFeatClause.replace(current, "").trim()
    if (withoutFeat.isNotBlank()) current = withoutFeat
    val withoutDash = trailingDashEdition.replace(current, "").trim()
    if (withoutDash.isNotBlank()) current = withoutDash
    return current.replace(Regex("\\s+"), " ").trim()
}

internal fun primaryArtistHint(artist: String?): String? {
    val safe = networkHint(artist) ?: return null
    val first = artistSeparator.split(safe).firstOrNull()?.trim()
    return first?.takeIf { it.isNotBlank() } ?: safe
}

private fun expandArtistAliases(token: String): List<String> {
    val results = mutableListOf<String>()
    val full = normalizeTrackTag(token)
    if (full.isNotBlank()) results += full
    // Extract parenthesized aliases like "周杰伦 (Jay Chou)" -> "周杰伦", "jay chou"
    val stripped = bracketedSegment.replace(token, " ").trim()
    if (stripped.isNotBlank() && stripped != token) {
        val normStripped = normalizeTrackTag(stripped)
        if (normStripped.isNotBlank()) results += normStripped
        for (m in bracketedSegment.findAll(token)) {
            val inner = m.value.drop(1).dropLast(1).trim()
            val normInner = normalizeTrackTag(inner)
            if (normInner.isNotBlank()) results += normInner
        }
    }
    // Mixed CJK + Latin names like "G.E.M. 邓紫棋" or "周杰伦 Jay Chou"
    if (full.isNotBlank() && containsCjk(full) && full.any { it in 'a'..'z' }) {
        val hanOnly = hanSegmentPattern.findAll(full).joinToString("") { it.value }
        if (hanOnly.length >= 2) results += hanOnly
        val latinOnly = latinSegmentPattern.findAll(full).joinToString(" ") { it.value }.trim()
        if (latinOnly.length >= 2) results += latinOnly
    }
    return results.distinct()
}

internal fun normalizedArtistTokens(artist: String): List<String> {
    val raw = artist.trim()
    if (raw.isEmpty()) return emptyList()
    val parts = artistSeparator.split(raw)
        .map(::normalizeTrackTag)
        .filter(String::isNotBlank)
        .distinct()
    if (parts.isNotEmpty()) return parts
    return listOf(normalizeTrackTag(raw)).filter(String::isNotBlank)
}

internal fun artistMatchScore(knownArtistRaw: String, candidateArtistRaw: String): Int? {
    val knownFull = normalizeTrackTag(knownArtistRaw)
    val candidateFull = normalizeTrackTag(candidateArtistRaw)
    if (knownFull.isBlank() || candidateFull.isBlank()) return null
    if (knownFull == candidateFull) return 24
    val knownTokens = normalizedArtistTokens(knownArtistRaw)
    val candidateTokens = normalizedArtistTokens(candidateArtistRaw)
    if (knownTokens.isEmpty() || candidateTokens.isEmpty()) return null
    val knownSet = knownTokens.toSet()
    val candidateSet = candidateTokens.toSet()
    if (knownSet == candidateSet) return 22
    if (knownSet.containsAll(candidateSet) || candidateSet.containsAll(knownSet)) return 16
    if (knownTokens.first() == candidateTokens.first()) return 14
    val knownAliases = artistSeparator.split(knownArtistRaw).flatMap(::expandArtistAliases).toSet()
    val candidateAliases = artistSeparator.split(candidateArtistRaw).flatMap(::expandArtistAliases).toSet()
    if (knownAliases.any { it in candidateAliases }) return 15
    return null
}

internal fun sameArtistEntity(first: String, second: String): Boolean =
    artistMatchScore(first, second) != null

private fun versionTokens(title: String, pattern: Regex): Set<String> =
    pattern.findAll(Normalizer.normalize(title, Normalizer.Form.NFKC).lowercase(Locale.ROOT))
        .map { token ->
            when (val v = token.value.replace(Regex("\\s+"), " ").trim()) {
                "现场", "现场版", "演唱", "演唱版" -> "live"
                "伴奏", "纯音乐", "消音", "原声伴奏", "karaoke" -> "instrumental"
                "翻唱" -> "cover"
                "remaster", "remastered", "重制", "重制版" -> "remaster"
                else -> v
            }
        }.toSet()

internal fun metadataSearchTerms(title: String, artist: String?, album: String? = null): List<String> {
    val safeTitle = networkTitle(title) ?: return emptyList()
    val safeArtist = networkHint(artist)
    val primaryArtist = primaryArtistHint(safeArtist)
    val safeAlbum = networkHint(album)
    val cleanTitle = run {
        var current = safeTitle
        repeat(3) {
            val next = searchDecoration.replace(current, " ").replace(Regex("\\s+"), " ").trim()
            if (next == current || next.isBlank()) return@repeat
            current = next
        }
        current
    }
    val baseTitle = stripTitleBracketsAndSuffixes(safeTitle)
    val hasBrackets = baseTitle != safeTitle
    val prioritized = if (hasBrackets && (safeTitle.contains('（') || safeTitle.contains('【') || safeTitle.contains('「'))) {
        listOf(
            listOf(baseTitle, primaryArtist).filterNotNull().joinToString(" "),
            listOf(safeTitle, safeArtist, safeAlbum).filterNotNull().joinToString(" "),
            listOf(safeTitle, safeArtist).filterNotNull().joinToString(" "),
            listOf(cleanTitle, safeArtist).filterNotNull().joinToString(" "),
            baseTitle,
            safeTitle,
        )
    } else {
        listOf(
            listOf(safeTitle, safeArtist, safeAlbum).filterNotNull().joinToString(" "),
            listOf(safeTitle, safeArtist).filterNotNull().joinToString(" "),
            listOf(cleanTitle, safeArtist, safeAlbum).filterNotNull().joinToString(" "),
            listOf(cleanTitle, safeArtist).filterNotNull().joinToString(" "),
            listOf(baseTitle, primaryArtist).filterNotNull().joinToString(" "),
            baseTitle,
            safeTitle,
            cleanTitle,
        )
    }
    return prioritized.map { it.replace(Regex("\\s+"), " ").trim() }
        .filter(String::isNotBlank)
        .distinct()
        .take(4)
}

internal fun hasExactMetadataCandidate(
    title: String,
    artist: String?,
    candidates: List<TrackMetadataCandidate>,
): Boolean {
    val safeTitle = networkTitle(title) ?: return false
    val normalizedTitle = normalizeTrackTag(safeTitle)
    val baseTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(safeTitle))
    val safeArtist = networkHint(artist)
    return candidates.any {
        val hitNorm = normalizeTrackTag(it.title)
        val hitBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(it.title))
        val titleOk = hitNorm == normalizedTitle || (baseTitle.isNotBlank() && hitBase == baseTitle)
        titleOk && (safeArtist == null || artistMatchScore(safeArtist, it.artist) != null)
    }
}
private val normalizeTrackDashSpaceRegex = Regex("""[\s\p{Pd}]+""")
private val normalizeTrackPunctRegex = Regex("""[\p{Punct}\p{P}&&[^+&]]""")
private val normalizeTrackWhitespaceRegex = Regex("\\s+")

internal fun normalizeTrackTag(value: String): String =
    foldChineseToSimplified(Normalizer.normalize(value.trim(), Normalizer.Form.NFKC))
        .lowercase(Locale.ROOT).replace(normalizeTrackDashSpaceRegex, " ")
        .replace(normalizeTrackPunctRegex, "").trim().replace(normalizeTrackWhitespaceRegex, " ")

private data class RankedMatch(val hit: TrackMetadataCandidate, val value: Int)
internal fun matchingTracks(
    title: String, artist: String?, album: String?, durationMs: Long, candidates: List<TrackMetadataCandidate>
): List<TrackMetadataCandidate> {
    val safeTitle = networkTitle(title) ?: return emptyList()
    val normalized = normalizeTrackTag(safeTitle)
    val baseNormalized = normalizeTrackTag(stripTitleBracketsAndSuffixes(safeTitle))
    val knownArtistRaw = networkHint(artist)
    val dashPair = if (knownArtistRaw == null) splitDashArtistTitle(safeTitle) else null
    val knownAlbum = networkHint(album)?.let(::normalizeTrackTag)
    val knownAlbumBase = networkHint(album)?.let {
        normalizeTrackTag(stripTitleBracketsAndSuffixes(albumEditionSuffix.replace(it, "")))
    }
    val strongVersion = versionTokens(safeTitle, hardVersionTerms)
    val softVersion = versionTokens(safeTitle, softVersionTerms)
    return candidates.mapNotNull { hit ->
        val hitNorm = normalizeTrackTag(hit.title)
        val hitBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(hit.title))
        val exactTitle = hitNorm == normalized
        val baseTitleMatch = !exactTitle && baseNormalized.isNotBlank() && hitBase == baseNormalized

        // Handle untagged filenames like "周杰伦 - 晴天" or "晴天 - 周杰伦" when local artist is missing.
        var dashArtistScore: Int? = null
        var matchedViaDash = false
        if (!exactTitle && !baseTitleMatch && dashPair != null) {
            val (left, right) = dashPair
            val leftBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(left))
            val rightBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(right))
            val leftIsTitle = leftBase.isNotBlank() && hitBase == leftBase
            val rightIsTitle = rightBase.isNotBlank() && hitBase == rightBase
            if (rightIsTitle) {
                val score = artistMatchScore(left, hit.artist)
                if (score != null) {
                    dashArtistScore = score
                    matchedViaDash = true
                }
            }
            if (!matchedViaDash && leftIsTitle) {
                val score = artistMatchScore(right, hit.artist)
                if (score != null) {
                    dashArtistScore = score
                    matchedViaDash = true
                }
            }
        }
        if (!exactTitle && !baseTitleMatch && !matchedViaDash) return@mapNotNull null

        val hitStrong = versionTokens(hit.title, hardVersionTerms)
        val localRequestsCoverNoise = strongVersion.isNotEmpty() ||
            isCoverOrTributeNoise(safeTitle, album.orEmpty())
        if (!localRequestsCoverNoise && isCoverOrTributeNoise(hit.title, hit.album, hit.artist)) {
            return@mapNotNull null
        }
        val effectiveArtistScore = when {
            knownArtistRaw != null -> artistMatchScore(knownArtistRaw, hit.artist) ?: return@mapNotNull null
            dashArtistScore != null -> dashArtistScore
            else -> 0
        }
        val artistVerified = knownArtistRaw != null || dashArtistScore != null

        // Never pollute a clean studio track with a live/karaoke/remix/cover recording.
        // If the local title itself carries a version qualifier (e.g. "(Live)"), strongly prefer
        // an exact version match, but allow falling back to the clean studio version ONLY when the
        // artist is verified so cover/album enrichment still succeeds when no live release exists.
        val versionBonus = when {
            hitStrong == strongVersion -> 16
            strongVersion.isNotEmpty() && hitStrong.isEmpty() && artistVerified -> -6
            else -> return@mapNotNull null
        }

        val diff = if (durationMs > 0 && hit.durationMs > 0) abs(durationMs - hit.durationMs) else null
        val maxDiff = if (artistVerified && effectiveArtistScore >= 14) 12_000L else 7_000L
        if (diff != null && diff > maxDiff) return@mapNotNull null

        val hitSoft = versionTokens(hit.title, softVersionTerms)
        val titleScore = when {
            exactTitle -> 36
            baseTitleMatch -> 28
            else -> 26
        }
        val albumScore = if (knownAlbum != null) {
            val hitAlbum = normalizeTrackTag(hit.album)
            val hitAlbumBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(albumEditionSuffix.replace(hit.album, "")))
            when {
                hitAlbum == knownAlbum -> 14
                knownAlbumBase != null && knownAlbumBase.isNotBlank() && hitAlbumBase == knownAlbumBase -> 10
                else -> 0
            }
        } else 0
        val durationScore = when {
            diff == null -> 0
            diff <= 1_500 -> 15
            diff <= 3_000 -> 10
            diff <= 7_000 -> 4
            else -> 1
        }
        val softBonus = if (hitSoft == softVersion) 3 else 0
        val coverBonus = if (coverUrls(hit).isNotEmpty()) 4 else 0
        val score = titleScore + versionBonus + effectiveArtistScore + albumScore + durationScore + softBonus + coverBonus
        RankedMatch(hit, score)
    }.sortedByDescending(RankedMatch::value).map(RankedMatch::hit)
}

internal fun bestAutomaticMatch(
    title: String, artist: String?, album: String?, durationMs: Long, rows: List<TrackMetadataCandidate>
): TrackMetadataCandidate? {
    val matches = matchingTracks(title, artist, album, durationMs, rows)
    val best = matches.firstOrNull() ?: return null
    val rivals = matches.filter { !sameArtistEntity(best.artist, it.artist) }
    // Do not fill an unrelated recording when the local file contains nothing but a common title.
    // A unique title result is still eligible; if unrelated same-title recordings survive the
    // duration filter, require either a substantially closer duration or a unique multi-source
    // consensus artist whose duration closely matches the local file.
    if (rivals.isNotEmpty()) {
        val consensus = consensusAutomaticMatch(matches, durationMs)
        if (consensus != null) return consensus
        if (durationMs <= 0 || best.durationMs <= 0 ||
            rivals.any { it.durationMs <= 0 || abs(it.durationMs - durationMs) - abs(best.durationMs - durationMs) < 3_000 }) {
            return null
        }
    }
    return best
}

private fun consensusAutomaticMatch(
    matches: List<TrackMetadataCandidate>,
    durationMs: Long,
): TrackMetadataCandidate? {
    val clusters = mutableListOf<MutableList<TrackMetadataCandidate>>()
    for (candidate in matches) {
        val group = clusters.firstOrNull { sameArtistEntity(it.first().artist, candidate.artist) }
        if (group != null) group += candidate else clusters += mutableListOf(candidate)
    }
    if (clusters.size < 2) return null
    val rankedBySources = clusters.map { group ->
        Triple(group, group.map(TrackMetadataCandidate::source).distinct().size, group.size)
    }.sortedWith(compareByDescending<Triple<MutableList<TrackMetadataCandidate>, Int, Int>> { it.second }
        .thenByDescending { it.third })
    val (topGroup, topSources, topCount) = rankedBySources.first()
    val (_, secondSources, secondCount) = rankedBySources[1]
    val multiSourceWin = topSources >= 2 && topSources > secondSources
    val singleSourceConvergence = topCount >= 2 && topCount > secondCount && durationMs > 0L
    if (!multiSourceWin && !singleSourceConvergence) return null
    val chosen = topGroup.first()
    if (durationMs > 0L) {
        val bestDiff = topGroup.mapNotNull { it.durationMs.takeIf { d -> d > 0L }?.let { d -> abs(d - durationMs) } }.minOrNull()
            ?: return null
        val maxAllowedDiff = if (multiSourceWin) 5_000L else 5_000L
        if (bestDiff > maxAllowedDiff) return null
        val closestRivalDiff = rankedBySources.drop(1).flatMap { it.first }
            .mapNotNull { it.durationMs.takeIf { d -> d > 0L }?.let { d -> abs(d - durationMs) } }
            .minOrNull()
        if (closestRivalDiff != null && bestDiff > closestRivalDiff + 1_500L) return null
    }
    return chosen
}

private val itunesThumbSize = Regex("""/\d+x\d+bb\.(?:jpg|jpeg|png)$""", RegexOption.IGNORE_CASE)

internal fun titleMetadataRows(json: JSONObject, source: MetadataSource): List<TrackMetadataCandidate>? {
    val rows = when(source) {
        MetadataSource.MusicBrainz -> json.optJSONArray("recordings")
        MetadataSource.Deezer -> json.optJSONArray("data")
        MetadataSource.ITunes -> json.optJSONArray("results")
        MetadataSource.NetEase, MetadataSource.TheAudioDB, MetadataSource.GdStudio -> return null // Typed, permission-gated lookup.
    } ?: return null
    // Deezer can return HTTP 200 with a positive total but no usable data array
    // under an upstream or regional response quirk. Treat that as malformed so
    // the caller can retry or fall back instead of caching a false no-match.
    if (source == MetadataSource.Deezer && rows.length() == 0 && json.optInt("total") > 0) return null
    val parsed = (0 until minOf(rows.length(), 24)).mapNotNull { index ->
        val row = rows.optJSONObject(index) ?: return@mapNotNull null
        if (source == MetadataSource.ITunes) {
            val id = row.optLong("trackId", -1L).takeIf { it > 0L }?.toString() ?: return@mapNotNull null
            val title = usefulTag(row.optNonNullString("trackName")) ?: return@mapNotNull null
            val artistName = usefulTag(row.optNonNullString("artistName")) ?: return@mapNotNull null
            val albumName = row.optNonNullString("collectionName")
            val durationMs = row.optLong("trackTimeMillis").coerceAtLeast(0L)
            val art100 = row.optNonNullString("artworkUrl100").takeIf { it.startsWith("https://") }
            val covers = if (art100 != null) {
                listOf(
                    itunesThumbSize.replace(art100, "/600x600bb.jpg"),
                    itunesThumbSize.replace(art100, "/1200x1200bb.jpg"),
                    art100,
                ).distinct()
            } else emptyList()
            return@mapNotNull TrackMetadataCandidate(
                id, title, artistName, albumName, durationMs, source, covers.firstOrNull(), covers.drop(1),
            )
        }
        val id = row.optIdString("id").takeIf { it.isNotBlank() } ?: return@mapNotNull null
        val title = usefulTag(row.optNonNullString("title")) ?: return@mapNotNull null
        if (source == MetadataSource.Deezer) {
            val albumData = row.optJSONObject("album")
            val name = usefulTag(row.optJSONObject("artist")?.optNonNullString("name")) ?: return@mapNotNull null
            val covers = listOf("cover_xl","cover_big","cover_medium").mapNotNull { field ->
                albumData?.optNonNullString(field)?.takeIf {
                    it.startsWith("https://") &&
                        !it.contains("/d41d8cd98f00b204e9800998ecf8427e/") &&
                        !it.contains("/cover//")
                }
            }.distinct()
            TrackMetadataCandidate(id,title,name,albumData?.optNonNullString("title").orEmpty(),
                row.optLong("duration") * 1000,source,covers.firstOrNull(),covers.drop(1))
        } else {
            val credit = row.optJSONArray("artist-credit") ?: return@mapNotNull null
            val name = buildString {
                for (i in 0 until minOf(credit.length(), 9)) {
                    val part = credit.optJSONObject(i) ?: continue
                    append(part.optNonNullString("name").ifBlank { part.optJSONObject("artist")?.optNonNullString("name").orEmpty() })
                    append(part.optNonNullString("joinphrase"))
                }
            }.trim().takeIf { it.isNotBlank() } ?: return@mapNotNull null
            val releases = row.optJSONArray("releases")
            val options = (0 until minOf(releases?.length() ?: 0, 16)).mapNotNull { releases?.optJSONObject(it) }
            val release = options.firstOrNull { it.optNonNullString("status").equals("Official", true) &&
                it.optJSONObject("release-group")?.optNonNullString("primary-type") in setOf("Album", "Single", "EP") }
                ?: options.firstOrNull { it.optNonNullString("status").equals("Official", true) } ?: options.firstOrNull()
            val releaseId = release?.optNonNullString("id")?.takeIf { it.matches(mbId) }
            val groupId = release?.optJSONObject("release-group")?.optNonNullString("id")?.takeIf { it.matches(mbId) }
            TrackMetadataCandidate(id,title,name,release?.optNonNullString("title").orEmpty(),row.optLong("length"),source,
                listOf(releaseId.orEmpty(),groupId.orEmpty()).joinToString(":").takeIf { releaseId != null || groupId != null })
        }
    }.distinctBy { it.id }
    return if (rows.length() > 0 && parsed.isEmpty()) null else parsed
}

private val mbId = Regex("[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
internal fun coverUrls(candidate: TrackMetadataCandidate): List<String> = when (candidate.source) {
    MetadataSource.Deezer, MetadataSource.ITunes, MetadataSource.GdStudio -> (listOfNotNull(candidate.coverRef) + candidate.alternateCovers)
        .filter { it.startsWith("https://") && !it.contains("/d41d8cd98f00b204e9800998ecf8427e/") && !it.contains("/cover//") }
    MetadataSource.NetEase -> listOfNotNull(candidate.coverRef?.let { publicImageUrl(it) })
    MetadataSource.TheAudioDB -> listOfNotNull(candidate.coverRef?.let { publicImageUrl(it,true) })
    MetadataSource.MusicBrainz -> {
        val (release, group) = (candidate.coverRef ?: ":").split(':', limit = 2).let { it.first() to it.getOrElse(1){""} }
        listOfNotNull(release.takeIf { it.matches(mbId) }?.let { "https://coverartarchive.org/release/$it/front-1200" },
            group.takeIf{it.matches(mbId)}?.let { "https://coverartarchive.org/release-group/$it/front-1200" })
    }
}
