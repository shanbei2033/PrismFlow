package io.github.shanbei2033.prismwave.nativeapp.catalog

/** Absolute media positions. The display offset is applied once by the playback page. */
data class TimedLyricWord(val startMs: Long, val endMs: Long, val text: String)
data class TimedLyric(
    val startMs: Long,
    val text: String,
    val words: List<TimedLyricWord> = emptyList(),
    val translation: String? = null,
)

internal val TimedLyric.hasWordTiming: Boolean get() =
    words.isNotEmpty() && words.size <= 1024 && words.all {
        it.startMs >= 0L && it.endMs > it.startMs && it.text.isNotEmpty()
    } && words.indices.all { it == 0 || words[it - 1].startMs <= words[it].startMs } &&
        words.joinToString("") { it.text }.trim() == text.trim()

internal val List<TimedLyric>.hasWordTiming: Boolean get() = any { it.hasWordTiming }

private val rowStamp = Regex("""\[(\d{1,4}):([0-5]\d)(?:[.:](\d{1,3}))?\]""")
private val wordStamp = Regex("""<(\d{1,4}):([0-5]\d)(?:[.:](\d{1,3}))?>""")
private val fileOffset = Regex("""(?im)^\[offset:([+-]?\d{1,8})\]\s*$""")
private val metadataTag = Regex("""^\[[a-zA-Z]{1,12}:[^\]]*\]$""")

private fun MatchResult.timeMs(): Long =
    (groupValues[1].toLong() * 60L + groupValues[2].toLong()) * 1000L + groupValues[3].padEnd(3, '0').toLong()

/** Enhanced LRC follows the desktop parser, with only real tags or the following line as end marks. */
private fun parseEnhancedLine(raw: TimedLyric, nextMs: Long?, offsetMs: Long): TimedLyric {
    if ('<' !in raw.text) return raw
    val marks = wordStamp.findAll(raw.text).take(1026).toList()
    if (marks.isEmpty()) return raw
    val plain = raw.copy(text = wordStamp.replace(raw.text, "").trim())
    if (marks.size > 1025 || raw.text.substring(0, marks.first().range.first).isNotBlank()) return plain
    val parts = ArrayList<TimedLyricWord>()
    for ((i, mark) in marks.withIndex()) {
        val following = marks.getOrNull(i + 1)
        val text = raw.text.substring(mark.range.last + 1, following?.range?.first ?: raw.text.length)
        if (text.isEmpty()) continue
        val start = (mark.timeMs() + offsetMs).coerceAtLeast(0L)
        val end = following?.let { it.timeMs() + offsetMs } ?: nextMs ?: return plain
        val strictNextBound = nextMs != null && nextMs > raw.startMs && start >= nextMs
        if (end <= start || start < raw.startMs || strictNextBound ||
            (parts.isNotEmpty() && start < parts.last().startMs)) return plain
        parts += TimedLyricWord(start, end, text)
    }
    return if (parts.isEmpty()) plain else plain.copy(words = parts)
}

/** Parses real LRC timestamps. Plain text never gets invented line or word timing. */
fun parseLrc(contents: String): List<TimedLyric> {
    if (contents.length > 512 * 1024) return emptyList()
    val offset = fileOffset.find(contents)?.groupValues?.get(1)?.toLongOrNull() ?: 0L
    var remaining = 512 * 1024
    val raw = contents.lineSequence().flatMap { line ->
        val matches = ArrayList<MatchResult>()
        var cursor = 0
        while (cursor < line.length && matches.size < 128) {
            while (cursor < line.length && line[cursor].isWhitespace()) cursor++
            val match = rowStamp.matchAt(line, cursor) ?: break
            matches += match
            cursor = match.range.last + 1
        }
        if (matches.isEmpty()) emptySequence()
        else {
            val text = line.substring(matches.last().range.last + 1).trim()
            matches.asSequence().mapNotNull {
                if (text.length > remaining) return@mapNotNull null
                remaining -= text.length
                TimedLyric((it.timeMs() + offset).coerceAtLeast(0L), text)
            }
        }
    }.take(10_000).sortedBy(TimedLyric::startMs).toList()
    return raw.mapIndexed { i, line ->
        val nextDistinctMs = (i + 1 until raw.size).asSequence()
            .map { raw[it].startMs }
            .firstOrNull { it > line.startMs }
        parseEnhancedLine(line, nextDistinctMs, offset)
    }
}

internal data class LocalLyricText(val lines: List<TimedLyric> = emptyList(), val plainLines: List<String> = emptyList()) {
    fun isEmpty(): Boolean = lines.isEmpty() && plainLines.isEmpty()
    val quality get() = when {
        lines.hasWordTiming -> 3
        lines.isNotEmpty() -> 2
        plainLines.isNotEmpty() -> 1
        else -> 0
    }
}

/** Local plaintext YRC, QRC (including the desktop wrapper), enhanced LRC, LRC, then plain. */
internal fun parseLocalLyricText(contents: String): LocalLyricText {
    if (contents.length > 512 * 1024 || contents.any { it.isISOControl() && it !in "\n\r\t" }) return LocalLyricText()
    val body = contents.removePrefix("\uFEFF").trim()
    if (body.contains('(') && body.contains('[') || body.contains("LyricContent", ignoreCase = true)) {
        val yrc = parsePlainYrc(body)
        if (yrc.hasWordTiming) return LocalLyricText(yrc)
        val qrc = parsePlainQrc(body)
        if (qrc.hasWordTiming) return LocalLyricText(qrc)
    }
    if (body.startsWith("<") && (body.startsWith("<?xml", true) ||
        body.contains("LyricContent", true) || body.contains("<Qrc", true))) return LocalLyricText()
    val timed = parseLrc(body).filter { it.text.isNotBlank() }
    if (timed.isNotEmpty()) return LocalLyricText(timed)
    val plain = body.lineSequence().map(String::trim)
        .filter { it.isNotEmpty() && !metadataTag.matches(it) }
        .filterNot { it.startsWith("[") && it.getOrNull(1)?.isDigit() == true }
        .take(2_000).toList()
    return LocalLyricText(plainLines = plain)
}

internal fun decodeLocalLyricText(raw: ByteArray): LocalLyricText = try {
    val content = when {
        raw.size >= 2 && raw[0] == 0xff.toByte() && raw[1] == 0xfe.toByte() ->
            String(raw, 2, raw.size - 2, Charsets.UTF_16LE)
        raw.size >= 2 && raw[0] == 0xfe.toByte() && raw[1] == 0xff.toByte() ->
            String(raw, 2, raw.size - 2, Charsets.UTF_16BE)
        else -> raw.decodeToString(throwOnInvalidSequence = true)
    }
    parseLocalLyricText(content)
} catch (_: java.nio.charset.CharacterCodingException) {
    LocalLyricText()
}

private val lyricHanRegex = Regex("""[\u4e00-\u9fff]""")

/**
 * Returns true when a lyric track is predominantly foreign (non-Chinese) and lacks translations,
 * making it eligible for parallel Chinese translation backfill (`tlyric`/`trans`).
 */
internal fun needsChineseTranslationBackfill(lines: List<TimedLyric>): Boolean {
    if (lines.isEmpty()) return false
    if (lines.any { !it.translation.isNullOrBlank() }) return false
    var hanCount = 0
    var letterCount = 0
    for (line in lines) {
        for (ch in line.text) {
            if (ch in '\u4e00'..'\u9fff') {
                hanCount++
                letterCount++
            } else if (ch.isLetter()) {
                letterCount++
            }
        }
    }
    if (letterCount < 24) return false
    val hanRatio = hanCount.toDouble() / letterCount.toDouble()
    return hanRatio < 0.25
}

internal fun containsHanCharacters(lines: List<TimedLyric>): Boolean =
    lines.any { lyricHanRegex.containsMatchIn(it.text) || (!it.translation.isNullOrBlank() && lyricHanRegex.containsMatchIn(it.translation)) }

/**
 * O(L + T) monotonic two-pointer alignment attaching translation lines onto sorted main lyric lines
 * within ±[toleranceMs] (default ±1350ms). Never overwrites existing translations.
 */
internal fun attachTranslationsByTimestamp(
    lines: List<TimedLyric>,
    translations: List<TimedLyric>,
    toleranceMs: Long = 1_350L,
): List<TimedLyric> {
    if (lines.isEmpty() || translations.isEmpty()) return lines
    val validTrans = translations
        .mapNotNull { row ->
            val cleaned = row.text.trim()
            if (cleaned.isEmpty() || cleaned == "//") null else row.startMs to cleaned
        }
        .sortedBy { it.first }
    if (validTrans.isEmpty()) return lines
    var cursor = 0
    val size = validTrans.size
    return lines.map { line ->
        if (!line.translation.isNullOrBlank()) return@map line
        while (cursor + 1 < size && validTrans[cursor + 1].first <= line.startMs) {
            cursor++
        }
        var bestIdx = -1
        var bestDelta = Long.MAX_VALUE
        for (candidate in cursor..(cursor + 1).coerceAtMost(size - 1)) {
            val delta = kotlin.math.abs(validTrans[candidate].first - line.startMs)
            if (delta <= toleranceMs && delta < bestDelta) {
                bestDelta = delta
                bestIdx = candidate
            }
        }
        if (bestIdx >= 0) {
            val transText = validTrans[bestIdx].second
            if (!transText.equals(line.text.trim(), ignoreCase = true)) {
                line.copy(translation = transText)
            } else line
        } else line
    }
}
