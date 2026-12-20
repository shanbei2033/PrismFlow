package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.net.SocketTimeoutException
import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Port of PrismWave d2f7b833 LyricsService + LyricsParser (GPL-3.0).
 * This is the provider boundary, not an authorization grant. A configured
 * integration must map approved search/lyric replies, not proxy client URLs.
 */
internal interface QqLyricsTransport {
    /** Send only the sanitized title / singer. Return suggestions followed by catalog hits. */
    suspend fun search(query: String): QqReply<List<QqSong>>

    /** Only use QRC when licensed and supplied as readable, timed text. */
    val supportsWords: Boolean get() = false

    /** Successful LINE = decoded song_lyric. Errors (including access denied) are not misses. */
    suspend fun lyrics(id: String, mid: String, format: QqFormat): QqReply<String>
}

internal enum class QqFormat { WORDS, LINE }
internal sealed interface QqReply<out T> {
    data class Success<T>(val value: T) : QqReply<T>
    data class Failure(val issue: OnlineLyricIssue) : QqReply<Nothing>
}

internal data class QqSong(
    val id: String, val mid: String, val title: String, val artist: String,
    val album: String? = null, val durationSeconds: Double? = null
)

private val singerSeparator = Regex("""\b(?:feat(?:uring)?|ft)\b\.?|[&/\\,，、;；·~～]""", RegexOption.IGNORE_CASE)
private val qqMid = Regex("[a-zA-Z0-9]{1,64}")
private fun identity(raw: String) = canonical(raw).filter(Char::isLetterOrDigit)
private fun artists(raw: String) = raw.split(singerSeparator).map(::identity).filter(String::isNotEmpty).toSet()
private fun singerMatches(expected: String, actual: String): Boolean {
    val a = artists(expected)
    return a.isNotEmpty() && (a == artists(actual) || identity(expected) == identity(actual))
}

private fun scoreField(expected: String?, actual: String?, full: Int, partial: Int): Int {
    val a = identity(expected.orEmpty())
    val b = identity(actual.orEmpty())
    return when {
        a.isEmpty() || b.isEmpty() -> 0
        a == b -> full
        a in b || b in a -> partial
        else -> 0
    }
}

private fun QqSong.score(key: OnlineLyricKey, query: String): Int {
    val durationScore = if (key.durationSeconds == null || durationSeconds == null) 0 else {
        val delta = abs(key.durationSeconds - durationSeconds)
        when {
            delta <= 2 -> 16
            delta <= 5 -> 10
            delta <= 10 -> 5
            else -> 0
        }
    }
    return scoreField(key.title, title, 50, 24) + scoreField(key.artist, artist, 35, 16) +
        scoreField(key.album, album, 12, 0) + scoreField(query, title, 12, 6) + durationScore
}

private fun QqSong.isWellFormed() =
    id.length in 1..20 && id.all { it in '0'..'9' } && id.any { it != '0' } &&
        qqMid.matches(mid) && title.length in 1..240 && artist.length in 1..240 &&
        (album?.length ?: 0) <= 240 && identity(title).isNotEmpty() && artists(artist).isNotEmpty() &&
        (durationSeconds == null || durationSeconds in 1.0..3600.0)

/** Ranking alone must not auto-attach a cover version, live take or a same-title recording. */
private fun QqSong.matches(key: OnlineLyricKey): Boolean {
    if (identity(title) != identity(key.title)) return false
    if (key.artist != null && !singerMatches(key.artist, artist)) return false
    if (key.album != null && !album.isNullOrBlank() && identity(key.album) != identity(album)) return false
    if (key.durationSeconds != null && durationSeconds != null &&
        abs(key.durationSeconds - durationSeconds) > 2.0) return false
    return true
}

private fun qqIssue(issue: OnlineLyricIssue) = OnlineLyricResult.Unavailable(issue)

internal class DesktopQqLyrics(private val transport: QqLyricsTransport) {
    /** General fallback: prefer a word result, then real line timing, then plain lyrics. */
    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = resolve(key, null)
    suspend fun word(key: OnlineLyricKey): OnlineLyricResult = resolve(key, QqFormat.WORDS)
    suspend fun line(key: OnlineLyricKey): OnlineLyricResult = resolve(key, QqFormat.LINE)

    private suspend fun resolve(key: OnlineLyricKey, only: QqFormat?): OnlineLyricResult {
        if (only == QqFormat.WORDS && !transport.supportsWords)
            return qqIssue(OnlineLyricIssue.NOT_SYNCHRONIZED)
        // One outer budget covers search, candidates and the numbered-file / decorative-bracket retries.
        return withTimeoutOrNull(12_000) {
            val first = lookup(key, only)
            val afterNumbered = if (first is OnlineLyricResult.Unavailable &&
                first.issue in setOf(OnlineLyricIssue.NOT_FOUND, OnlineLyricIssue.MISMATCH)) {
                key.withoutTrackNumber()?.let { lookup(it, only) } ?: first
            } else first
            if (afterNumbered is OnlineLyricResult.Unavailable &&
                afterNumbered.issue in setOf(OnlineLyricIssue.NOT_FOUND, OnlineLyricIssue.MISMATCH)) {
                (key.withoutTrackNumber() ?: key).withoutDecorativeBrackets()?.let { lookup(it, only) } ?: afterNumbered
            } else afterNumbered
        } ?: qqIssue(OnlineLyricIssue.TIMEOUT)
    }

    private suspend fun lookup(key: OnlineLyricKey, only: QqFormat?): OnlineLyricResult {
        val query = listOfNotNull(key.title, key.artist).joinToString(" ")
        val songs = when (val search = request { transport.search(query) }) {
            is QqReply.Failure -> return qqIssue(search.issue)
            is QqReply.Success -> search.value
        }
        if (songs.isEmpty()) return qqIssue(OnlineLyricIssue.NOT_FOUND)
        val valid = songs.take(48).filter { it.isWellFormed() }
        if (valid.isEmpty()) return qqIssue(OnlineLyricIssue.INVALID_RESPONSE)
        // A catalog row may add length/album absent from the suggestion for the same MID.
        val merged = valid.groupBy { it.mid.lowercase(Locale.ROOT) }.values.map { group ->
            group.maxBy { (if (it.durationSeconds != null) 2 else 0) + (if (!it.album.isNullOrBlank()) 1 else 0) }
        }
        val rawMatches = merged.filter { it.matches(key) }.sortedByDescending { it.score(key, query) }
        if (rawMatches.isEmpty()) return qqIssue(OnlineLyricIssue.MISMATCH)
        val filtered = if (!isCoverOrTributeNoise(key.title, key.album.orEmpty())) {
            val clean = rawMatches.filterNot { isCoverOrTributeNoise(it.title, it.album.orEmpty(), it.artist) }
            clean.ifEmpty { rawMatches }
        } else rawMatches
        val clusters = mutableListOf<MutableList<QqSong>>()
        for (song in filtered) {
            val group = clusters.firstOrNull { sameArtistEntity(it.first().artist, song.artist) }
            if (group != null) group += song else clusters += mutableListOf(song)
        }
        if (clusters.size > 1) return qqIssue(OnlineLyricIssue.AMBIGUOUS)
        val matches = clusters.first()
        val durations = matches.mapNotNull { it.durationSeconds }
        if ((key.durationSeconds == null && durations.size > 1 && durations.max() - durations.min() > 2.0) ||
            (key.artist == null && key.durationSeconds == null && matches.size > 1 && durations.size != matches.size))
            return qqIssue(OnlineLyricIssue.AMBIGUOUS)

        val attempts = when {
            only != null -> listOf(only)
            transport.supportsWords -> listOf(QqFormat.WORDS, QqFormat.LINE)
            else -> listOf(QqFormat.LINE)
        }
        var plain: OnlineLyricResult.Found? = null
        var uncertain: OnlineLyricIssue? = null
        for (format in attempts) {
            val limit = if (format == QqFormat.WORDS) 8 else 6
            for (song in matches.take(limit)) {
                val reply = request { transport.lyrics(song.id, song.mid, format) }
                when (reply) {
                    is QqReply.Failure -> {
                        if (reply.issue == OnlineLyricIssue.THROTTLED) return plain ?: qqIssue(reply.issue)
                        if (!reply.issue.definitive) uncertain = uncertain ?: reply.issue
                    }
                    is QqReply.Success -> {
                        val duration = key.durationSeconds ?: song.durationSeconds ?: 3600.0
                        val ceiling = ((duration + 2.0) * 1000L).toLong()
                        val text = reply.value
                        if (format == QqFormat.WORDS) {
                            val qrc = parsePlainQrc(text).filter { it.startMs <= ceiling && it.words.all { w -> w.endMs <= ceiling } }
                            if (qrc.hasWordTiming)
                                return OnlineLyricResult.Found(qrc)
                        } else if (text.length in 1..QQ_TEXT_LIMIT && !text.trimStart().startsWith("<")) {
                            val lrc = parseLocalLyricText(text)
                            val lines = lrc.lines.filter { it.startMs <= ceiling }.take(QQ_LINES)
                            if (lines.isNotEmpty()) return OnlineLyricResult.Found(lines)
                            if (lrc.plainLines.isNotEmpty()) {
                                plain = plain ?: OnlineLyricResult.Found(emptyList(), lrc.plainLines)
                                continue
                            }
                        }
                        uncertain = uncertain ?: OnlineLyricIssue.INVALID_RESPONSE
                    }
                }
            }
        }
        return plain ?: qqIssue(uncertain ?: OnlineLyricIssue.NOT_FOUND)
    }

    private suspend fun <T> request(block: suspend () -> QqReply<T>): QqReply<T> = try {
        currentCoroutineContext().ensureActive()
        block()
    } catch (cancel: CancellationException) {
        throw cancel
    } catch (_: SocketTimeoutException) {
        QqReply.Failure(OnlineLyricIssue.TIMEOUT)
    } catch (_: IOException) {
        QqReply.Failure(OnlineLyricIssue.NETWORK)
    }
}

private const val QQ_TEXT_LIMIT = 96 * 1024
private const val QQ_LINES = 2_000
private const val QQ_LIMIT_MS = 3_602_000L
private val row = Regex("""^\[(\d{1,8}),(\d{1,8})\](.*)$""")
private val wordTime = Regex("""\((\d{1,8}),(\d{1,8})\)""")
private val attribute = Regex("""\bLyricContent\s*=\s*(?:"([^"]*)"|'([^']*)')""", RegexOption.IGNORE_CASE)
private val cdata = Regex("""<LyricContent>\s*<!\[CDATA\[([\s\S]*?)\]\]>\s*</LyricContent>""", RegexOption.IGNORE_CASE)
private val escape = Regex("""&(#(?:[0-9]{1,7}|[xX][0-9a-fA-F]{1,6})|amp|lt|gt|quot|apos);""")
private fun decodeAttr(value: String): String = escape.replace(value) { match ->
    val item = match.groupValues[1]
    when (item) {
        "amp" -> "&"
        "quot" -> "\""
        "apos" -> "'"
        "lt" -> "<"
        "gt" -> ">"
        else -> {
            val number = if (item.startsWith("#x", true)) item.drop(2).toInt(16) else item.drop(1).toInt()
            if (number in 1..0x10ffff && number !in 0xd800..0xdfff) String(Character.toChars(number)) else ""
        }
    }
}

/** Plain QRC only. No XML entity resolution, decompression, client keys or fabricated timestamps. */
internal fun parsePlainQrc(contents: String): List<TimedLyric> {
    if (contents.length !in 1..QQ_TEXT_LIMIT) return emptyList()
    val raw = contents.removePrefix("\uFEFF").trim()
    val body = if (raw.startsWith("<")) {
        val fields = attribute.find(raw)?.groupValues
        if (fields == null) cdata.find(raw)?.groupValues?.get(1) ?: return emptyList()
        else decodeAttr(fields[1].ifEmpty { fields[2] })
    } else raw
    if (body.any { it.isISOControl() && it !in "\n\r\t" }) return emptyList()
    val result = mutableListOf<TimedLyric>()
    for (sourceLine in body.lineSequence()) {
        val header = row.matchEntire(sourceLine.trim()) ?: continue
        val start = header.groupValues[1].toLong()
        if (start > QQ_LIMIT_MS) continue
        val line = header.groupValues[3]
        val parts = mutableListOf<TimedLyricWord>()
        var offset = 0
        for (tag in wordTime.findAll(line)) {
            val text = line.substring(offset, tag.range.first)
            offset = tag.range.last + 1
            val wordStart = tag.groupValues[1].toLong()
            val rawDuration = tag.groupValues[2].toLong()
            val end = wordStart + rawDuration.coerceAtLeast(10L)
            if (text.isEmpty() || wordStart > QQ_LIMIT_MS || end > QQ_LIMIT_MS ||
                (parts.isNotEmpty() && wordStart < parts.last().startMs)) continue
            parts += TimedLyricWord(wordStart, end, text)
            if (parts.size >= 1024) break
        }
        if (parts.isEmpty()) continue
        val text = parts.joinToString("") { it.text }
        if (text.isNotBlank()) result += TimedLyric(start, text, parts)
        if (result.size == QQ_LINES) break
    }
    return result.sortedBy { it.startMs }
}
