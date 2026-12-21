package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URL
import java.net.URLEncoder
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONException
import org.json.JSONObject

/**
 * Personal, explicitly enabled desktop compatibility path only. The Windows PrismWave sources
 * are LyricsService.cs (GetNeteaseCandidate, SearchNeteaseLyricsAsync, FetchNeteaseLyricsAsync)
 * and LyricsParser.cs (ParseYrc), revision d2f7b8335a51. This is not a licensed Android SDK.
 * No account, cookie, referrer injection, mirror, redirects, client key, or playback access.
 */
internal data class DesktopNetEaseHit(
    val result: OnlineLyricResult,
    val wordSynced: Boolean = false
)

private const val Host = "music.163.com"
private const val MaxText = 96 * 1024
private const val MaxLines = 2_000
private val validId = Regex("[1-9][0-9]{0,19}")
private val feat = Regex("""\b(?:feat(?:uring)?|ft)\b\.?""", RegexOption.IGNORE_CASE)
private val yrcLine = Regex("""^\[([0-9]{1,8}),[0-9]{1,8}\]""")
private val yrcTag = Regex("""\(([0-9]{1,8}),([0-9]{1,8}),[0-9]{1,8}\)""")


private fun identity(value: String) = canonical(value).filter { it.isLetterOrDigit() }
private fun artists(value: String) = feat.replace(canonical(value), "&")
    .split('&', '/', '\\', ',', '，', '、', ';', '；', '·', '~')
    .map(::identity).filter(String::isNotBlank).toSet()

private fun unavailable(reason: OnlineLyricIssue) = DesktopNetEaseHit(OnlineLyricResult.Unavailable(reason))
private class Invalid(val reason: OnlineLyricIssue = OnlineLyricIssue.INVALID_RESPONSE) : Exception()

private val netEaseHardVersion = Regex(
    """(?:\b(?:live|karaoke|instrumental|remix|sped\s*up|slowed|acoustic|cover|demo|dj)\b|伴奏|纯音乐|消音|翻唱|现场版?|演唱版?|原声伴奏)""",
    RegexOption.IGNORE_CASE,
)

private fun netEaseHardVersionSet(value: String): Set<String> =
    netEaseHardVersion.findAll(canonical(value)).map { match ->
        when (val token = match.value.trim()) {
            "现场", "现场版", "演唱", "演唱版" -> "live"
            "伴奏", "纯音乐", "消音", "原声伴奏", "karaoke" -> "instrumental"
            "翻唱" -> "cover"
            else -> token
        }
    }.toSet()

private data class Candidate(
    val id: String, val title: String, val artist: String, val album: String, val seconds: Double?
) {
    fun accepts(key: OnlineLyricKey): Boolean {
        val targetId = identity(key.title)
        val candId = identity(title)
        if (candId.isEmpty() || targetId.isEmpty()) return false
        val exactTitle = candId == targetId
        val known = key.artist
        if (!exactTitle) {
            if (known == null) return false
            val baseCand = identity(stripTitleBracketsAndSuffixes(title))
            val baseTarget = identity(stripTitleBracketsAndSuffixes(key.title))
            if (baseCand.isEmpty() || baseCand != baseTarget) return false
            if (netEaseHardVersionSet(title) != netEaseHardVersionSet(key.title)) return false
        }
        if (known != null) {
            val exactName = identity(known).isNotEmpty() && identity(known) == identity(artist)
            val knownArtists = artists(known)
            if (!exactName && (knownArtists.isEmpty() || knownArtists != artists(artist)) &&
                !sameArtistEntity(known, artist)) return false
        }
        val hint = key.durationSeconds ?: return true
        // An untagged recording needs a tighter time window than an exact title + artist.
        val actual = seconds ?: return known != null
        return abs(hint - actual) <= (if (known == null) 2.0 else 10.0)
    }

    fun score(key: OnlineLyricKey): Int {
        val delta = if (key.durationSeconds == null || seconds == null) Double.MAX_VALUE
            else abs(key.durationSeconds - seconds)
        val titlePoints = if (identity(title) == identity(key.title)) 10 else 0
        val albumPoints = if (key.album != null && identity(key.album).isNotEmpty() &&
            identity(key.album) == identity(album)) 12 else 0
        return titlePoints + albumPoints + when {
            delta <= 2 -> 16
            delta <= 5 -> 10
            delta <= 10 -> 5
            else -> 0
        }
    }
}

private fun JSONObject.text(name: String) = (opt(name) as? String)?.trim().orEmpty()
private fun candidate(row: JSONObject): Candidate? {
    val id = row.optIdString("id").takeIf(validId::matches) ?: return null
    val title = row.text("name").takeIf { it.length in 1..512 } ?: return null
    val group = row.optJSONArray("artists") ?: row.optJSONArray("ar") ?: return null
    if (group.length() !in 1..64) return null
    val artist = (0 until group.length()).mapNotNull { i ->
        group.optJSONObject(i)?.text("name")?.takeIf { it.length in 1..512 }
    }.joinToString(" / ").takeIf(String::isNotEmpty) ?: return null
    val album = (row.optJSONObject("album") ?: row.optJSONObject("al"))?.text("name").orEmpty()
    val ms = row.optDouble("duration").takeIf { it.isFinite() && it > 0 } ?: row.optDouble("dt")
    if (ms.isFinite() && ms > 3_600_000) return null
    return Candidate(id, title, artist, album, ms.takeIf { it.isFinite() && it > 0 }?.div(1000.0))
}

private fun selections(root: JSONObject, key: OnlineLyricKey): List<Candidate> {
    val result = root.optJSONObject("result") ?: return emptyList()
    val rows = result.optJSONArray("songs") ?: return emptyList()
    val count = minOf(rows.length(), 30)
    if (count == 0) return emptyList()
    val decoded = (0 until count).mapNotNull { i -> rows.optJSONObject(i)?.let(::candidate) }
    if (decoded.isEmpty()) return emptyList()
    val rawMatches = decoded.filter { it.accepts(key) }.distinctBy { it.id }
    if (rawMatches.isEmpty()) return emptyList()
    val filtered = if (!isCoverOrTributeNoise(key.title, key.album.orEmpty())) {
        val clean = rawMatches.filterNot { isCoverOrTributeNoise(it.title, it.album, it.artist) }
        clean.ifEmpty { rawMatches }
    } else rawMatches
    val matches = if (key.artist == null) {
        val clusters = mutableListOf<MutableList<Candidate>>()
        for (item in filtered) {
            val group = clusters.firstOrNull { sameArtistEntity(it.first().artist, item.artist) }
            if (group != null) group += item else clusters += mutableListOf(item)
        }
        val selected = if (clusters.size > 1) {
            val ranked = clusters.sortedByDescending { it.size }
            if (ranked[0].size >= 2 && ranked[0].size > ranked[1].size && key.durationSeconds != null) {
                ranked[0]
            } else throw Invalid(OnlineLyricIssue.AMBIGUOUS)
        } else clusters.first()
        val durations = selected.mapNotNull { it.seconds }
        if (key.durationSeconds == null && selected.size > 1 &&
            (durations.size != selected.size || durations.maxOrNull()!! - durations.minOrNull()!! > 2.0)) {
            throw Invalid(OnlineLyricIssue.AMBIGUOUS)
        }
        selected
    } else filtered
    // With an exact title and artist, desktop's remaining tie-breakers are album and duration.
    // Limit lyric calls to two, serial, for the one current song on mobile.
    return matches.sortedWith(compareByDescending<Candidate> { it.score(key) }
        .thenBy { abs((it.seconds ?: 0.0) - (key.durationSeconds ?: 0.0)) }).take(2)
}

internal fun parsePlainYrc(contents: String): List<TimedLyric> = parseDesktopYrc(contents, 3_602_000L)

/** Preserve provider timing, including the zero-duration syllable floor used by PrismWave. */
private fun parseDesktopYrc(text: String, maxMs: Long): List<TimedLyric> {
    if (text.length > MaxText) return emptyList()
    return text.removePrefix("\uFEFF").lineSequence().mapNotNull { raw ->
        val line = raw.trim()
        val mark = yrcLine.find(line) ?: return@mapNotNull null
        val start = mark.groupValues[1].toLong()
        if (start > maxMs) return@mapNotNull null
        val tags = yrcTag.findAll(line, mark.range.last + 1).toList()
        if (tags.size !in 1..512) return@mapNotNull null
        val words = ArrayList<TimedLyricWord>()
        for ((index, tag) in tags.withIndex()) {
            val at = tag.groupValues[1].toLong()
            val length = tag.groupValues[2].toLong().coerceAtLeast(10L)
            val word = line.substring(tag.range.last + 1, tags.getOrNull(index + 1)?.range?.first ?: line.length)
            if (at < (words.lastOrNull()?.startMs ?: start) || at + length > maxMs ||
                word.any { it.isISOControl() && it != '\t' })
                return@mapNotNull null
            if (word.isNotEmpty()) words += TimedLyricWord(at, at + length, word)
        }
        if (words.none { it.text.isNotBlank() }) null
        else TimedLyric(start, words.joinToString("") { it.text }, words)
    }.take(MaxLines).sortedBy { it.startMs }.toList()
}

private fun stripNetEaseJsonCredits(raw: String): String = raw.lineSequence()
    .filterNot { it.trimStart().startsWith("{") }
    .joinToString("\n")

private fun isNetEaseInstrumentalOnly(lines: List<String>): Boolean {
    val nonEmpty = lines.map(String::trim).filter(String::isNotEmpty)
    if (nonEmpty.isEmpty() || nonEmpty.size > 3) return false
    return nonEmpty.all { line ->
        line.contains("纯音乐") || line.contains("请欣赏") || line.equals("Instrumental", ignoreCase = true)
    }
}

private fun parseNetEaseTranslations(root: JSONObject): List<TimedLyric> {
    val raw = root.optJSONObject("ytlrc")?.text("lyric")?.takeIf(String::isNotBlank)
        ?: root.optJSONObject("tlyric")?.text("lyric")?.takeIf(String::isNotBlank)
        ?: return emptyList()
    if (raw.length > MaxText) return emptyList()
    val clean = stripNetEaseJsonCredits(raw)
    return parseLrc(clean).filter { it.text.isNotBlank() && it.text.trim() != "//" }
}

private fun parseLyrics(root: JSONObject, seconds: Double?): DesktopNetEaseHit {
    val limit = ((seconds ?: 3600.0) * 1000).toLong() + 15_000L
    val translations = parseNetEaseTranslations(root)
    val yrc = root.optJSONObject("yrc")?.text("lyric").orEmpty()
    if (yrc.isNotBlank()) {
        val cleanYrc = stripNetEaseJsonCredits(yrc)
        val clamped = parseDesktopYrc(cleanYrc, limit)
        val words = clamped.ifEmpty { parseDesktopYrc(cleanYrc, 3_602_000L) }
        if (words.isNotEmpty()) {
            val merged = attachTranslationsByTimestamp(words, translations)
            return DesktopNetEaseHit(OnlineLyricResult.Found(merged), wordSynced = true)
        }
    }
    val lrc = root.optJSONObject("lrc")?.text("lyric").orEmpty()
    if (lrc.length > MaxText) throw Invalid()
    if (lrc.isNotBlank()) {
        val clean = stripNetEaseJsonCredits(lrc)
        if (clean.isBlank()) {
            return when {
                root.optBoolean("nolyric") -> unavailable(OnlineLyricIssue.INSTRUMENTAL)
                else -> unavailable(OnlineLyricIssue.NOT_FOUND)
            }
        }
        val parsed = parseLocalLyricText(clean)
        if (parsed.lines.isNotEmpty() && isNetEaseInstrumentalOnly(parsed.lines.map { it.text })) {
            return unavailable(OnlineLyricIssue.INSTRUMENTAL)
        }
        val clamped = parsed.lines.filter { it.startMs <= limit }.take(MaxLines)
        val timed = clamped.ifEmpty { parsed.lines.take(MaxLines) }
        if (timed.isNotEmpty()) {
            val merged = attachTranslationsByTimestamp(timed, translations)
            return DesktopNetEaseHit(OnlineLyricResult.Found(merged), wordSynced = merged.any { it.words.isNotEmpty() })
        }
        if (parsed.plainLines.isNotEmpty()) {
            if (isNetEaseInstrumentalOnly(parsed.plainLines)) return unavailable(OnlineLyricIssue.INSTRUMENTAL)
            return DesktopNetEaseHit(OnlineLyricResult.Found(emptyList(), parsed.plainLines.take(MaxLines)))
        }
        return unavailable(OnlineLyricIssue.NOT_FOUND)
    }
    return when {
        root.optBoolean("nolyric") -> unavailable(OnlineLyricIssue.INSTRUMENTAL)
        else -> unavailable(OnlineLyricIssue.NOT_FOUND)
    }
}

internal class DesktopNetEaseLyrics(
    private val request: suspend (URL) -> LyricHttpResult = { requestLyricsHttps(it, Host) },
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000L },
    private val spacingMs: Long = 300L
) {
    private data class Query(val key: OnlineLyricKey, val directId: String?)
    private data class Entry(val hit: DesktopNetEaseHit, val expires: Long)
    private val mutex = Mutex()
    private val cache = LinkedHashMap<Query, Entry>(16, .75f, true)
    private var retryAt: Long? = null
    private var nextAt: Long? = null

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = lookup(key).result
    suspend fun byId(key: OnlineLyricKey, providerTrackId: String): OnlineLyricResult =
        lookup(key, providerTrackId).result

    /**
     * Manual / artist-only candidate search for the interactive online lyric picker.
     * When [artistOnly] is true, searches strictly by [artist] without filtering on track title
     * so original-language songs (e.g. Japanese/Korean/English) are surfaced cleanly.
     */
    suspend fun searchCandidates(
        title: String,
        artist: String,
        artistOnly: Boolean,
        limit: Int = 12,
    ): List<OnlineLyricCandidate> = withContext(Dispatchers.Default) {
        val cleanTitle = if (artistOnly) null else OnlineLyricKey.sanitizeField(title)
        val cleanArtist = OnlineLyricKey.sanitizeField(artist)
        val query = listOfNotNull(cleanTitle, cleanArtist).joinToString(" ").trim()
        if (query.isEmpty()) return@withContext emptyList()
        val encoded = URLEncoder.encode(query, "UTF-8").replace("+", "%20")
        val root = try {
            mutex.withLock {
                withTimeoutOrNull(8_000L) {
                    read("/api/cloudsearch/pc?s=$encoded&type=1&limit=25&offset=0")
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        } ?: return@withContext emptyList()
        val rows = root.optJSONObject("result")?.optJSONArray("songs") ?: return@withContext emptyList()
        val decoded = (0 until minOf(rows.length(), 25))
            .mapNotNull { i -> rows.optJSONObject(i)?.let(::candidate) }
            .distinctBy { it.id }
        if (decoded.isEmpty()) return@withContext emptyList()

        val normTitle = cleanTitle?.let(::identity)
        val normArtist = cleanArtist?.let(::canonical)
        val ranked = decoded.sortedByDescending { cand ->
            var score = 0
            if (normArtist != null) {
                if (sameArtistEntity(cleanArtist, cand.artist)) score += 40
                else if (canonical(cand.artist).contains(normArtist) || normArtist.contains(canonical(cand.artist))) score += 20
            }
            if (!artistOnly && normTitle != null) {
                val candTitleId = identity(cand.title)
                if (candTitleId == normTitle) score += 45
                else if (candTitleId.contains(normTitle) || normTitle.contains(candTitleId)) score += 20
            }
            if (!isCoverOrTributeNoise(cand.title, cand.album, cand.artist)) score += 10
            score
        }
        ranked.take(limit.coerceAtLeast(1)).map { cand ->
            OnlineLyricCandidate(
                id = "netease:${cand.id}",
                title = cand.title,
                artist = cand.artist,
                album = cand.album,
                source = "网易云音乐",
                durationMs = ((cand.seconds ?: 0.0) * 1000.0).toLong().coerceAtLeast(0L),
                hasWordTiming = false,
                synced = true,
                fetchLyrics = { fetchDirectCandidateLyrics(cand.id, cand.seconds) },
            )
        }
    }

    private suspend fun fetchDirectCandidateLyrics(id: String, seconds: Double?): OnlineLyricResult =
        withContext(Dispatchers.Default) {
            if (!validId.matches(id)) return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.MISMATCH)
            mutex.withLock {
                try {
                    withTimeoutOrNull(10_000L) { fetch(id, seconds).result }
                        ?: OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (e: Invalid) {
                    OnlineLyricResult.Unavailable(e.reason)
                } catch (_: JSONException) {
                    OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
                } catch (_: java.nio.charset.CharacterCodingException) {
                    OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
                } catch (_: SocketTimeoutException) {
                    OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
                } catch (_: IOException) {
                    OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
                }
            }
        }

    /** Call when opting out. Do not drop the provider's backoff period. */
    suspend fun clear() = mutex.withLock { cache.clear() }

    /** Direct IDs must originate from a NetEase catalog track, never arbitrary file paths. */
    suspend fun lookup(key: OnlineLyricKey, providerTrackId: String? = null): DesktopNetEaseHit =
        withContext(Dispatchers.Default) {
            if (providerTrackId != null && !validId.matches(providerTrackId))
                return@withContext unavailable(OnlineLyricIssue.MISMATCH)
            val query = Query(key, providerTrackId)
            mutex.withLock {
                cache[query]?.takeIf { nowMs() < it.expires }?.let { return@withLock it.hit }
                cache.remove(query)
                val outcome = try {
                    withTimeoutOrNull(12_000L) {
                        if (providerTrackId != null) fetch(providerTrackId, key.durationSeconds)
                        else find(key)
                    } ?: unavailable(OnlineLyricIssue.TIMEOUT)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (e: Invalid) {
                    unavailable(e.reason)
                } catch (_: JSONException) {
                    unavailable(OnlineLyricIssue.INVALID_RESPONSE)
                } catch (_: java.nio.charset.CharacterCodingException) {
                    unavailable(OnlineLyricIssue.INVALID_RESPONSE)
                } catch (_: SocketTimeoutException) {
                    unavailable(OnlineLyricIssue.TIMEOUT)
                } catch (_: IOException) {
                    unavailable(OnlineLyricIssue.NETWORK)
                }
                currentCoroutineContext().ensureActive()
                val ttl = when (val result = outcome.result) {
                    is OnlineLyricResult.Found -> 15 * 60_000L
                    is OnlineLyricResult.Unavailable -> if (result.issue.definitive) 60_000L else 0L
                }
                if (ttl != 0L) {
                    cache[query] = Entry(outcome, nowMs() + ttl)
                    while (cache.size > 16) cache.remove(cache.keys.first())
                }
                outcome
            }
        }

    private suspend fun find(key: OnlineLyricKey): DesktopNetEaseHit {
        var choices = search(key)
        val numbered = if (choices.isEmpty()) key.withoutTrackNumber() else null
        if (numbered != null) choices = search(numbered)
        if (choices.isEmpty()) (numbered ?: key).withoutDecorativeBrackets()?.let { choices = search(it) }
        if (choices.isEmpty()) return unavailable(OnlineLyricIssue.NOT_FOUND)
        var best: DesktopNetEaseHit? = null
        var firstError: Exception? = null
        for (candidate in choices) {
            val hit = try {
                val previous = best
                if (previous?.result is OnlineLyricResult.Found) {
                    withTimeoutOrNull(2_000L) { fetch(candidate.id, key.durationSeconds ?: candidate.seconds) }
                        ?: return previous
                } else fetch(candidate.id, key.durationSeconds ?: candidate.seconds)
            } catch (c: CancellationException) {
                throw c
            } catch (e: Exception) {
                if (e !is Invalid && e !is IOException && e !is JSONException) throw e
                if (e is Invalid && (e.reason == OnlineLyricIssue.THROTTLED || e.reason == OnlineLyricIssue.ACCESS_DENIED)) {
                    if (best?.result is OnlineLyricResult.Found) return requireNotNull(best)
                    throw e
                }
                if (firstError == null) firstError = e
                continue
            }
            if (hit.wordSynced) return hit
            if (hit.result is OnlineLyricResult.Found) {
                val prevFound = best?.result as? OnlineLyricResult.Found
                if (prevFound == null || (prevFound.lines.isEmpty() && hit.result.lines.isNotEmpty())) {
                    best = hit
                }
            } else if (best == null) best = hit
        }
        if (best != null) return best
        firstError?.let { throw it }
        return unavailable(OnlineLyricIssue.NOT_FOUND)
    }

    private suspend fun search(key: OnlineLyricKey): List<Candidate> {
        // Re-validate even if callers constructed/copied a key without going through from().
        val sanitized = OnlineLyricKey.from(key.title, key.artist.orEmpty(), "", 0)
            ?: throw Invalid(OnlineLyricIssue.MISMATCH)
        val query = listOfNotNull(sanitized.title, sanitized.artist).joinToString(" ")
        val encoded = URLEncoder.encode(query, "UTF-8").replace("+", "%20")
        return selections(read("/api/cloudsearch/pc?s=$encoded&type=1&limit=30&offset=0"), key)
    }

    private suspend fun fetch(id: String, seconds: Double?): DesktopNetEaseHit {
        require(validId.matches(id))
        val primary = parseLyrics(
            read("/api/song/lyric/v1?id=$id&cp=false&tv=-1&lv=-1&rv=-1&kv=-1&yv=-1&ytv=-1&yrv=-1"),
            seconds,
        )
        if (primary.result is OnlineLyricResult.Found) return primary
        val issue = (primary.result as? OnlineLyricResult.Unavailable)?.issue
        if (issue == OnlineLyricIssue.INSTRUMENTAL || issue == OnlineLyricIssue.THROTTLED ||
            issue == OnlineLyricIssue.ACCESS_DENIED
        ) return primary
        val fallback = try {
            parseLyrics(read("/api/song/lyric?os=pc&id=$id&lv=-1&kv=-1&tv=-1&yv=-1&rv=-1"), seconds)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
        return if (fallback != null && fallback.result is OnlineLyricResult.Found) fallback else primary
    }

    private suspend fun read(path: String): JSONObject {
        val now = nowMs()
        if (retryAt?.let { it > now } == true) throw Invalid(OnlineLyricIssue.THROTTLED)
        nextAt?.let { if (it > now) delay(it - now) }
        currentCoroutineContext().ensureActive()
        val response = try {
            request(URL("https://$Host$path"))
        } finally {
            nextAt = nowMs() + spacingMs.coerceIn(0L, 2_000L)
        }
        if (response.status == 429 || response.status == 503) throttle(response)
        if (response.status in setOf(401, 403)) throw Invalid(OnlineLyricIssue.ACCESS_DENIED)
        if (response.status == 404) throw Invalid(OnlineLyricIssue.NOT_FOUND)
        if (response.status != 200) throw Invalid(OnlineLyricIssue.PROVIDER)
        val bytes = response.body ?: throw Invalid()
        val mediaType = response.contentType.orEmpty().substringBefore(';').trim()
        val acceptableMime = mediaType.equals("application/json", true) || mediaType.equals("text/plain", true)
        if (bytes.size > 512 * 1024 || !acceptableMime) throw Invalid()
        val root = JSONObject(bytes.decodeToString(throwOnInvalidSequence = true))
        return when (root.optInt("code", -1)) {
            200 -> root
            429, 503 -> throttle(response)
            -1 -> throw Invalid()
            else -> throw Invalid(OnlineLyricIssue.PROVIDER)
        }
    }

    private fun throttle(response: LyricHttpResult): Nothing {
        val wait = parseRetryAfterMilliseconds(response.retryAfter, System.currentTimeMillis()) ?: 60_000L
        val now = nowMs()
        retryAt = if (now > Long.MAX_VALUE - wait) Long.MAX_VALUE else now + wait
        throw Invalid(OnlineLyricIssue.THROTTLED)
    }

    companion object {
        val shared by lazy { DesktopNetEaseLyrics() }
    }
}
