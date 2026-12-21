package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URL
import java.net.URLEncoder
import java.text.Normalizer
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.math.abs
import kotlin.random.Random
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject

internal data class OnlineLyricKey(val title: String, val artist: String?, val album: String?, val durationSeconds: Double?) {
    companion object {
        private val unknown = setOf("unknown", "unknown artist", "unknown album", "未知", "未知艺人",
            "未知艺术家", "未知专辑", "未知歌曲", "unknown track")
        private fun field(value: String): String? = value.trim()
            .takeIf { it.length in 1..240 && it.none(Char::isISOControl) && canonical(it) !in unknown &&
                !it.startsWith("/") && !it.startsWith("~/") && !it.startsWith("\\") &&
                !it.contains("://") && !drivePath.containsMatchIn(it) && !emailPattern.containsMatchIn(it) &&
                !it.contains('\\') && !it.contains("../") && !it.startsWith("./") &&
                !it.startsWith("file:", true) && !it.startsWith("content:", true) &&
                !relativePathLike.containsMatchIn(it) }

        internal fun sanitizeField(value: String): String? = field(value)

        fun from(title: String, artist: String, album: String, durationMs: Long): OnlineLyricKey? {
            return OnlineLyricKey(field(title) ?: return null, field(artist), field(album),
                durationMs.takeIf { it in 1_000L..3_600_000L }?.let { it / 1000.0 })
        }

        private val trackNumberPrefix = Regex("^[0-9]{1,2}(?:\\s*[-–—]\\s+|[.)]\\s+)(?=\\p{L})")
        private val drivePath = Regex("^[a-zA-Z]:[/\\\\]")
        private val emailPattern = Regex("[^\\s@]+@[^\\s@]+\\.[^\\s@]+")
        private val relativePathLike = Regex(
            """(?:^|/)[^/\s]+/[^/\s]+\.(?:mp3|flac|m4a|aac|wav|opus|ogg|alac|wma|lrc|txt|qrc|yrc|ttml|jpg|jpeg|png|webp)$|^(?:storage|sdcard|emulated|data|mnt|Users|home|Documents|Downloads|Music)/""",
            RegexOption.IGNORE_CASE,
        )
        private val lyricVersionWords = Regex(
            """(?:\b(?:live|karaoke|instrumental|remix|sped\s*up|slowed|acoustic|cover|demo)\b|伴奏|纯音乐|消音|翻唱|现场版?)""",
            RegexOption.IGNORE_CASE,
        )
    }

    val hasExactSignature: Boolean get() = artist != null && durationSeconds != null

    /** The raw title is tried first. Narrow this recovery to an actual track-number separator. */
    fun withoutTrackNumber(): OnlineLyricKey? {
        if (artist == null && durationSeconds == null) return null
        val clean = trackNumberPrefix.replaceFirst(title, "").trim()
        return if ((clean.length >= 2 || clean.singleOrNull()?.isLetter() == true) && clean != title) copy(title = clean) else null
    }

    /** Strips non-version bracketed decorations (e.g. OST/feat/quality tags) as a secondary lookup fallback. */
    fun withoutDecorativeBrackets(): OnlineLyricKey? {
        val clean = stripTitleBracketsAndSuffixes(title)
        if (clean.isBlank() || canonical(clean) == canonical(title)) return null
        if (lyricVersionWords.containsMatchIn(title) != lyricVersionWords.containsMatchIn(clean)) return null
        return copy(title = clean)
    }

    fun needsRecheckWith(authoritative: OnlineLyricKey): Boolean =
        canonical(title) != canonical(authoritative.title) ||
            authoritative.artist?.let { a -> artist?.let { canonical(it) } != canonical(a) } == true ||
            album != null && authoritative.album != null && canonical(album) != canonical(authoritative.album) ||
            authoritative.durationSeconds?.let { d -> durationSeconds == null || abs(d - durationSeconds) > 2.0 } == true

    fun requestUrl(): URL {
        require(hasExactSignature)
        return sourceUrl("get", listOf("track_name" to title, "artist_name" to artist,
            "album_name" to album, "duration" to durationSeconds.toString()))
    }

    // A title-only request contains no private file URI, full path or collection of titles.
    fun searchUrl(): URL = sourceUrl("search", listOf("track_name" to title, "artist_name" to artist))

    private fun sourceUrl(endpoint: String, fields: List<Pair<String, String?>>): URL =
        URL("https://lrclib.net/api/$endpoint?" + fields.mapNotNull { (name, value) ->
            value?.let { "$name=" + URLEncoder.encode(it, Charsets.UTF_8.name()) }
        }.joinToString("&"))
}

private val spacing = Regex("[\\p{Z}\\s]+")
internal fun canonical(value: String): String = Normalizer.normalize(value, Normalizer.Form.NFKC)
    .replace('‘', '\'').replace('’', '\'').lowercase(Locale.ROOT).trim().replace(spacing, " ")

internal enum class OnlineLyricIssue {
    NOT_FOUND, INSTRUMENTAL, NOT_SYNCHRONIZED, MISMATCH, AMBIGUOUS, THROTTLED,
    ACCESS_DENIED, TIMEOUT, NETWORK, PROVIDER, INVALID_RESPONSE;

    val definitive: Boolean get() = this == NOT_FOUND || this == INSTRUMENTAL || this == NOT_SYNCHRONIZED
}

internal sealed interface OnlineLyricResult {
    data class Found(val lines: List<TimedLyric>, val plainLines: List<String> = emptyList(),
        val credit: OnlineLyricCredit? = null) : OnlineLyricResult
    data class Unavailable(val issue: OnlineLyricIssue) : OnlineLyricResult
}

internal data class LyricHttpResult(val status: Int, val contentType: String? = null, val body: ByteArray? = null,
    val retryAfter: String? = null, val etag: String? = null, val redirectHost: String? = null)

private fun issue(value: OnlineLyricIssue) = OnlineLyricResult.Unavailable(value)

private fun httpProblem(response: LyricHttpResult): OnlineLyricIssue? = when (response.status) {
    404 -> OnlineLyricIssue.NOT_FOUND
    401, 403 -> OnlineLyricIssue.ACCESS_DENIED
    429 -> OnlineLyricIssue.THROTTLED
    200 -> if (response.contentType?.substringBefore(';')?.trim()?.equals("application/json", true) == true &&
        response.body?.size?.let { it <= MaxResponseBytes } == true) null else OnlineLyricIssue.INVALID_RESPONSE
    else -> OnlineLyricIssue.PROVIDER
}

internal fun JSONObject.optNonNullString(name: String): String =
    if (isNull(name)) "" else (opt(name) as? String).orEmpty()

internal fun JSONObject.optIdString(name: String): String {
    if (isNull(name)) return ""
    return when (val v = opt(name)) {
        is String -> v
        is Int, is Long -> v.toString()
        else -> ""
    }
}

internal fun JSONArray.optNonNullString(index: Int): String =
    if (isNull(index)) "" else (opt(index) as? String).orEmpty()

private data class LrclibCandidate(val row: JSONObject, val title: String, val artist: String, val album: String,
    val duration: Double) {
    fun matches(key: OnlineLyricKey): Boolean =
        title == canonical(key.title) &&
            (key.artist == null || artist == canonical(key.artist) ||
                sameArtistEntity(key.artist, artist)) &&
            (key.durationSeconds == null || abs(duration - key.durationSeconds) <= 2.0) &&
            (key.album == null || album.isEmpty() || album == canonical(key.album))

    fun read(): OnlineLyricResult {
        if (row.optBoolean("instrumental")) return issue(OnlineLyricIssue.INSTRUMENTAL)
        val synced = (row.opt("syncedLyrics") as? String).orEmpty()
        val plain = (row.opt("plainLyrics") as? String).orEmpty()
        if (synced.length > MaxLyricChars || plain.length > MaxLyricChars) return issue(OnlineLyricIssue.INVALID_RESPONSE)
        val lines = parseLrc(synced).filter { it.text.isNotBlank() && it.startMs <= (duration + 2.0) * 1000L }
            .take(MaxLyricLines)
        if (lines.isNotEmpty()) return OnlineLyricResult.Found(lines)
        val plainLines = plain.lineSequence().map(String::trim)
            .filter { it.isNotEmpty() }.take(MaxLyricLines).toList()
        if (plainLines.isNotEmpty()) return OnlineLyricResult.Found(emptyList(), plainLines)
        return issue(if (synced.isNotBlank()) OnlineLyricIssue.INVALID_RESPONSE else OnlineLyricIssue.NOT_SYNCHRONIZED)
    }

    companion object {
        fun decode(row: JSONObject): LrclibCandidate? {
            val title = canonical(row.optNonNullString("trackName").ifBlank { row.optNonNullString("name") })
            val artist = canonical(row.optNonNullString("artistName"))
            val album = canonical(row.optNonNullString("albumName"))
            val duration = row.optDouble("duration")
            return if (row.optLong("id", 0) > 0 && title.isNotBlank() && artist.isNotBlank() &&
                duration.isFinite() && duration in 1.0..3600.0) LrclibCandidate(row, title, artist, album, duration) else null
        }
    }
}

internal fun interpretOfficialLyric(key: OnlineLyricKey, response: LyricHttpResult): OnlineLyricResult {
    httpProblem(response)?.let { return issue(it) }
    return try {
        val candidate = LrclibCandidate.decode(JSONObject(response.body!!.decodeToString(throwOnInvalidSequence = true)))
            ?: return issue(OnlineLyricIssue.INVALID_RESPONSE)
        if (candidate.matches(key)) candidate.read() else issue(OnlineLyricIssue.MISMATCH)
    } catch (_: org.json.JSONException) {
        issue(OnlineLyricIssue.INVALID_RESPONSE)
    } catch (_: java.nio.charset.CharacterCodingException) {
        issue(OnlineLyricIssue.INVALID_RESPONSE)
    }
}

internal fun interpretOfficialLyricSearch(key: OnlineLyricKey, response: LyricHttpResult): OnlineLyricResult {
    httpProblem(response)?.let { return issue(it) }
    return try {
        val rows = JSONArray(response.body!!.decodeToString(throwOnInvalidSequence = true))
        // Stable v1 search is capped to 20. Read only known fields; ignore lyricsfile YAML.
        val decoded = (0 until minOf(rows.length(), 20)).mapNotNull { i ->
            rows.optJSONObject(i)?.let(LrclibCandidate::decode)
        }
        if (rows.length() > 0 && decoded.isEmpty()) return issue(OnlineLyricIssue.INVALID_RESPONSE)
        val rawMatches = decoded.filter { it.matches(key) }
        if (rawMatches.isEmpty()) return issue(OnlineLyricIssue.NOT_FOUND)
        val filtered = if (!isCoverOrTributeNoise(key.title, key.album.orEmpty())) {
            val clean = rawMatches.filterNot { isCoverOrTributeNoise(it.title, it.album, it.artist) }
            clean.ifEmpty { rawMatches }
        } else rawMatches
        // Cluster solo/collab credits of the same primary artist (e.g. "Avicii" and "Avicii, Audra Mae")
        // and multiple editions of one artist as one entity instead of failing with AMBIGUOUS.
        val artistClusters = mutableListOf<MutableList<LrclibCandidate>>()
        for (candidate in filtered) {
            val group = artistClusters.firstOrNull { sameArtistEntity(it.first().artist, candidate.artist) }
            if (group != null) group += candidate else artistClusters += mutableListOf(candidate)
        }
        val matches = if (artistClusters.size > 1) {
            if (key.artist == null) {
                val ranked = artistClusters.sortedByDescending { it.size }
                if (ranked[0].size >= 2 && ranked[0].size > ranked[1].size && key.durationSeconds != null) {
                    ranked[0]
                } else return issue(OnlineLyricIssue.AMBIGUOUS)
            } else return issue(OnlineLyricIssue.AMBIGUOUS)
        } else artistClusters.first()
        if (key.durationSeconds == null && matches.maxOf { it.duration } - matches.minOf { it.duration } > 2.0) {
            return issue(OnlineLyricIssue.AMBIGUOUS)
        }
        val candidates = matches.sortedWith(compareBy<LrclibCandidate> {
            if (key.album != null && it.album == canonical(key.album)) 0 else 1
        }.thenBy { abs(it.duration - (key.durationSeconds ?: it.duration)) }).map { it.read() }
        candidates.filterIsInstance<OnlineLyricResult.Found>().firstOrNull { it.lines.hasWordTiming }
            ?: candidates.filterIsInstance<OnlineLyricResult.Found>().firstOrNull { it.lines.isNotEmpty() }
            ?: candidates.filterIsInstance<OnlineLyricResult.Found>().firstOrNull()
            ?: candidates.filterIsInstance<OnlineLyricResult.Unavailable>().firstOrNull { !it.issue.definitive }
            ?: candidates.first()
    } catch (_: org.json.JSONException) {
        issue(OnlineLyricIssue.INVALID_RESPONSE)
    } catch (_: java.nio.charset.CharacterCodingException) {
        issue(OnlineLyricIssue.INVALID_RESPONSE)
    }
}

private const val MaxResponseBytes = 512 * 1024
private const val MaxLyricChars = 96 * 1024
private const val MaxLyricLines = 2_000

/**
 * Single current-track calls only, with official public access. No embedded keys, queries in logs,
 * raw response retention, lyric-corpus downloads or authorization bypass.
 */
internal class OfficialOnlineLyrics(
    private val transport: suspend (OnlineLyricKey) -> LyricHttpResult = ::requestOfficialLyric,
    private val nowMilliseconds: () -> Long = { System.nanoTime() / 1_000_000L },
    private val wallMilliseconds: () -> Long = System::currentTimeMillis,
    private val jitterMilliseconds: (Long) -> Long = { bound -> if (bound > 0) Random.nextLong(bound + 1) else 0 },
    private val clientSpacingMs: Long = 350,
    private val searchTransport: (suspend (OnlineLyricKey) -> LyricHttpResult)? = null,
    private val rawSearchTransport: suspend (URL) -> LyricHttpResult = ::requestLrclib,
) {
    private data class Cached(val result: OnlineLyricResult, val expires: Long)
    private val mutex = Mutex()
    private val cache = LinkedHashMap<OnlineLyricKey, Cached>(32, .75f, true)
    private var nextRequestAt: Long? = null
    private var backoffUntil: Long? = null

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = mutex.withLock {
        val now = nowMilliseconds()
        cache[key]?.let {
            if (now < it.expires) {
                OnlineLookupDiagnostics.record(OnlineLookupDiagnostic("lrclib", parse = "valid", cache = "hit",
                    failure = resultFailure(it.result)))
                return@withLock it.result
            }
            cache.remove(key)
        }
        val exact = if (key.hasExactSignature) fetch(key, transport, ::interpretOfficialLyric) else null
        val result = when {
            exact is OnlineLyricResult.Found -> {
                // Keep an exact result even when an optional enhanced-LRC upgrade times out.
                val allowance = minOf(2_000L, 12_000L - (nowMilliseconds() - now))
                val upgrade = if (searchTransport == null || exact.lines.hasWordTiming || allowance <= 0L) null
                    else withTimeoutOrNull(allowance) {
                        fetch(key, searchTransport, ::interpretOfficialLyricSearch) as? OnlineLyricResult.Found
                    }
                when {
                    upgrade == null -> exact
                    upgrade.lines.hasWordTiming -> upgrade
                    exact.lines.isNotEmpty() -> exact
                    upgrade.lines.isNotEmpty() -> upgrade
                    else -> exact
                }
            }
            exact is OnlineLyricResult.Unavailable && exact.issue == OnlineLyricIssue.THROTTLED -> exact
            searchTransport != null -> {
                val direct = fetch(key, searchTransport, ::interpretOfficialLyricSearch)
                val numberedFile = key.withoutTrackNumber()?.takeIf {
                    direct is OnlineLyricResult.Unavailable && direct.issue == OnlineLyricIssue.NOT_FOUND
                }
                val afterNumbered = numberedFile?.let { fetch(it, searchTransport, ::interpretOfficialLyricSearch) } ?: direct
                val unbracketed = (numberedFile ?: key).withoutDecorativeBrackets()?.takeIf {
                    afterNumbered is OnlineLyricResult.Unavailable && afterNumbered.issue == OnlineLyricIssue.NOT_FOUND
                }
                val fallback = unbracketed?.let { fetch(it, searchTransport, ::interpretOfficialLyricSearch) } ?: afterNumbered
                // A transient error is not transformed into a confirmed absence by another endpoint.
                if (fallback is OnlineLyricResult.Unavailable && fallback.issue.definitive &&
                    exact is OnlineLyricResult.Unavailable && !exact.issue.definitive &&
                    exact.issue != OnlineLyricIssue.MISMATCH) exact else fallback
            }
            else -> exact ?: issue(OnlineLyricIssue.PROVIDER)
        }
        val expiry = when (result) {
            is OnlineLyricResult.Found -> 30 * 60 * 1_000L
            is OnlineLyricResult.Unavailable -> when (result.issue) {
                OnlineLyricIssue.NOT_FOUND, OnlineLyricIssue.NOT_SYNCHRONIZED,
                OnlineLyricIssue.INSTRUMENTAL -> 5 * 60 * 1_000L
                else -> 0L
            }
        }
        if (expiry > 0) {
            cache[key] = Cached(result, addBounded(nowMilliseconds(), expiry))
            while (cache.size > 32) cache.remove(cache.entries.first().key)
        }
        result
    }

    private suspend fun fetch(key: OnlineLyricKey, request: suspend (OnlineLyricKey) -> LyricHttpResult,
        decode: (OnlineLyricKey, LyricHttpResult) -> OnlineLyricResult): OnlineLyricResult {
        val now = nowMilliseconds()
        if (backoffUntil?.let { now < it } == true) return issue(OnlineLyricIssue.THROTTLED)
        nextRequestAt?.let { if (now < it) delay(it - now) }
        val startedAt = System.nanoTime()
        return try {
            val response = request(key)
            if (response.status == 429 || response.status == 503) {
                val advised = parseRetryAfterMilliseconds(response.retryAfter, wallMilliseconds())
                    ?: if (response.status == 429) 60_000L else 3_000L
                val extra = jitterMilliseconds((advised / 5L).coerceAtMost(3_000L))
                backoffUntil = addBounded(addBounded(nowMilliseconds(), advised), extra)
            }
            val result = decode(key, response)
            val failure = onlineLookupFailure(response.status,
                parseFailed = (result as? OnlineLyricResult.Unavailable)?.issue == OnlineLyricIssue.INVALID_RESPONSE,
                noMatch = resultFailure(result) == OnlineLookupFailure.NO_MATCH)
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic("lrclib", response.status,
                response.redirectHost, if (response.status == 200) {
                    if (failure == OnlineLookupFailure.PARSE) "invalid" else "valid"
                } else "n/a", "miss", when {
                    response.status == 429 -> "rate-limited"
                    response.status in 500..599 -> "scheduled"
                    else -> "none"
                }, (System.nanoTime() - startedAt) / 1_000_000L, failure))
            result
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic("lrclib", parse = "n/a", cache = "miss",
                retry = "scheduled", elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                failure = OnlineLookupFailure.TRANSIENT))
            issue(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic("lrclib", parse = "n/a", cache = "miss",
                retry = "scheduled", elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                failure = OnlineLookupFailure.TRANSIENT))
            issue(OnlineLyricIssue.NETWORK)
        } finally {
            nextRequestAt = addBounded(nowMilliseconds(), clientSpacingMs.coerceAtLeast(0L))
        }
    }

    /**
     * Manual / artist-only candidate search for the interactive online lyric picker.
     * When [artistOnly] is true, searches strictly by artist so translated track titles
     * can surface the artist's original-language catalog lyrics.
     */
    suspend fun searchCandidates(
        title: String,
        artist: String,
        artistOnly: Boolean,
        limit: Int = 12,
    ): List<OnlineLyricCandidate> {
        val cleanTitle = if (artistOnly) null else OnlineLyricKey.sanitizeField(title)
        val cleanArtist = OnlineLyricKey.sanitizeField(artist)
        if (cleanTitle == null && cleanArtist == null) return emptyList()

        suspend fun fetchRows(url: URL): List<OnlineLyricCandidate> {
            val response = try {
                mutex.withLock {
                    val now = nowMilliseconds()
                    if (backoffUntil?.let { now < it } == true) return@withLock null
                    nextRequestAt?.let { if (now < it) delay(it - now) }
                    try {
                        rawSearchTransport(url)
                    } finally {
                        nextRequestAt = addBounded(nowMilliseconds(), clientSpacingMs.coerceAtLeast(0L))
                    }
                } ?: return emptyList()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                return emptyList()
            }
            if (httpProblem(response) != null) return emptyList()
            return parseLrclibCustomCandidates(response.body ?: return emptyList(), cleanTitle, cleanArtist, artistOnly, limit)
        }

        val primaryUrl = if (artistOnly || cleanTitle == null) {
            URL("https://lrclib.net/api/search?artist_name=" + URLEncoder.encode(cleanArtist!!, Charsets.UTF_8.name()))
        } else {
            val params = buildList {
                add("track_name=" + URLEncoder.encode(cleanTitle, Charsets.UTF_8.name()))
                if (cleanArtist != null) add("artist_name=" + URLEncoder.encode(cleanArtist, Charsets.UTF_8.name()))
            }.joinToString("&")
            URL("https://lrclib.net/api/search?$params")
        }
        val primary = fetchRows(primaryUrl)
        if (primary.isNotEmpty()) return primary
        val fallbackQuery = listOfNotNull(cleanTitle, cleanArtist).joinToString(" ").trim()
        if (fallbackQuery.isEmpty()) return emptyList()
        return fetchRows(URL("https://lrclib.net/api/search?q=" + URLEncoder.encode(fallbackQuery, Charsets.UTF_8.name())))
    }

    companion object {
        val shared by lazy { OfficialOnlineLyrics(searchTransport = { requestLrclib(it.searchUrl()) }) }
    }
}

internal fun parseLrclibCustomCandidates(
    body: ByteArray,
    queryTitle: String?,
    queryArtist: String?,
    artistOnly: Boolean,
    limit: Int = 12,
): List<OnlineLyricCandidate> {
    val rows = runCatching { JSONArray(body.decodeToString(throwOnInvalidSequence = true)) }.getOrNull()
        ?: return emptyList()
    val normTitle = queryTitle?.let(::canonical)
    val normArtist = queryArtist?.let(::canonical)
    val candidates = ArrayList<Pair<Int, OnlineLyricCandidate>>()
    for (i in 0 until minOf(rows.length(), 20)) {
        val row = rows.optJSONObject(i) ?: continue
        if (row.optBoolean("instrumental")) continue
        val id = row.optLong("id", 0L)
        if (id <= 0L) continue
        val rawTitle = row.optNonNullString("trackName").ifBlank { row.optNonNullString("name") }.trim()
        val rawArtist = row.optNonNullString("artistName").trim()
        if (rawTitle.isEmpty() || rawArtist.isEmpty()) continue
        val rawAlbum = row.optNonNullString("albumName").trim()
        val durationSec = row.optDouble("duration", 0.0).takeIf { it.isFinite() && it in 1.0..3600.0 } ?: 0.0
        val syncedRaw = row.optNonNullString("syncedLyrics")
        val plainRaw = row.optNonNullString("plainLyrics")
        if (syncedRaw.length > MaxLyricChars || plainRaw.length > MaxLyricChars) continue
        val maxMs = if (durationSec > 0.0) ((durationSec + 2.0) * 1000L).toLong() else 3_602_000L
        val lines = if (syncedRaw.isNotBlank()) {
            parseLrc(syncedRaw).filter { it.text.isNotBlank() && it.startMs <= maxMs }.take(MaxLyricLines)
        } else emptyList()
        val plainLines = if (lines.isEmpty() && plainRaw.isNotBlank()) {
            plainRaw.lineSequence().map(String::trim).filter(String::isNotEmpty).take(MaxLyricLines).toList()
        } else emptyList()
        if (lines.isEmpty() && plainLines.isEmpty()) continue

        val candTitleNorm = canonical(rawTitle)
        val candArtistNorm = canonical(rawArtist)
        var score = if (lines.hasWordTiming) 25 else if (lines.isNotEmpty()) 15 else 5
        if (normArtist != null) {
            if (sameArtistEntity(queryArtist, rawArtist)) score += 30
            else if (candArtistNorm.contains(normArtist) || normArtist.contains(candArtistNorm)) score += 16
        }
        if (!artistOnly && normTitle != null) {
            if (candTitleNorm == normTitle) score += 35
            else if (candTitleNorm.contains(normTitle) || normTitle.contains(candTitleNorm)) score += 18
        }
        val preview = lines.firstOrNull { it.text.isNotBlank() }?.text
            ?: plainLines.firstOrNull { it.isNotBlank() }.orEmpty()
        candidates += score to OnlineLyricCandidate(
            id = "lrclib:$id",
            title = rawTitle,
            artist = rawArtist,
            album = rawAlbum,
            source = "LRCLIB",
            durationMs = (durationSec * 1000.0).toLong(),
            hasWordTiming = lines.hasWordTiming,
            synced = lines.isNotEmpty(),
            previewLine = preview.take(80),
            lines = lines,
            plainLines = plainLines,
        )
    }
    return candidates
        .sortedByDescending { it.first }
        .map { it.second }
        .distinctBy { it.id }
        .take(limit.coerceAtLeast(1))
}

private fun resultFailure(result: OnlineLyricResult): OnlineLookupFailure = when (result) {
    is OnlineLyricResult.Found -> OnlineLookupFailure.NONE
    is OnlineLyricResult.Unavailable -> when (result.issue) {
        OnlineLyricIssue.NOT_FOUND, OnlineLyricIssue.INSTRUMENTAL, OnlineLyricIssue.NOT_SYNCHRONIZED ->
            OnlineLookupFailure.NO_MATCH
        OnlineLyricIssue.THROTTLED -> OnlineLookupFailure.RATE_LIMIT
        OnlineLyricIssue.ACCESS_DENIED -> OnlineLookupFailure.PERMISSION
        OnlineLyricIssue.INVALID_RESPONSE -> OnlineLookupFailure.PARSE
        OnlineLyricIssue.NETWORK, OnlineLyricIssue.TIMEOUT, OnlineLyricIssue.PROVIDER -> OnlineLookupFailure.TRANSIENT
        else -> OnlineLookupFailure.OTHER
    }
}

internal fun parseRetryAfterMilliseconds(value: String?, wallMilliseconds: Long): Long? {
    val clean = value?.trim()?.takeIf { it.isNotEmpty() } ?: return null
    if (clean.all { it in '0'..'9' }) {
        val seconds = clean.toLongOrNull() ?: return Long.MAX_VALUE
        return if (seconds > Long.MAX_VALUE / 1000L) Long.MAX_VALUE else seconds * 1000L
    }
    return runCatching { (ZonedDateTime.parse(clean, DateTimeFormatter.RFC_1123_DATE_TIME)
        .toInstant().toEpochMilli() - wallMilliseconds).coerceAtLeast(0L) }.getOrNull()
}

private fun addBounded(a: Long, b: Long): Long = if (b > 0L && a > Long.MAX_VALUE - b) Long.MAX_VALUE else a + b

private val lyricRequests = Executors.newFixedThreadPool(6) { job -> Thread(job, "prismflow-lyrics").apply { isDaemon = true } }
private val lyricConnectionCloser = Executors.newSingleThreadExecutor { job -> Thread(job, "prismflow-lyrics-close").apply { isDaemon = true } }
private const val ClientId = "PrismFlow/0.1.0 (https://github.com/shanbei2033/PrismWave)"

private suspend fun requestOfficialLyric(key: OnlineLyricKey): LyricHttpResult = requestLrclib(key.requestUrl())

private suspend fun requestLrclib(url: URL): LyricHttpResult = requestLyricsHttps(url, "lrclib.net")

internal suspend fun requestLyricsHttps(url: URL, allowedHost: String, ifNoneMatch: String? = null): LyricHttpResult {
    require(url.protocol == "https" && url.host == allowedHost && (url.port == -1 || url.port == 443) &&
        url.userInfo == null)
    val provider = when (allowedHost) {
        "lrclib.net" -> "lrclib"
        "music.163.com" -> "netease-lyrics"
        "api.amll.dev" -> "amll"
        "unison.betterlyrics.org" -> "unison"
        else -> "unknown"
    }
    return suspendCancellableCoroutine { receiver ->
        val active = AtomicReference<HttpsURLConnection?>()
        val task = lyricRequests.submit {
            val startedAt = System.nanoTime()
            if (!receiver.isActive) return@submit
            val result = runCatching {
                val connection = url.openConnection() as HttpsURLConnection
                active.set(connection)
                try {
                    receiver.context.ensureActive()
                    connection.connectTimeout = 4_000
                    connection.readTimeout = 5_000
                    connection.instanceFollowRedirects = false
                    connection.useCaches = false
                    connection.setRequestProperty("User-Agent", ClientId)
                    connection.setRequestProperty("Accept", "application/json")
                    ifNoneMatch?.let { connection.setRequestProperty("If-None-Match", it) }
                    if (!receiver.isActive) throw CancellationException()
                    val status = connection.responseCode
                    val mime = connection.contentType
                    val retryAfter = connection.getHeaderField("Retry-After")
                    val etag = connection.getHeaderField("ETag")
                    val redirectHost = connection.getHeaderField("Location")?.let { location ->
                        runCatching { URL(url, location).host }.getOrNull()
                    }
                    val mediaType = mime?.substringBefore(';')?.trim()
                    val acceptableMime = mediaType.equals("application/json", true) ||
                        (allowedHost == "music.163.com" && mediaType.equals("text/plain", true))
                    if (status != 200 || !acceptableMime ||
                        connection.contentLength > MaxResponseBytes) {
                        LyricHttpResult(status, mime, retryAfter = retryAfter, etag = etag, redirectHost = redirectHost)
                    } else {
                        val body = connection.inputStream.use { input ->
                            val data = ByteArrayOutputStream()
                            val chunk = ByteArray(8_192)
                            val started = System.nanoTime()
                            while (true) {
                                receiver.context.ensureActive()
                                if (System.nanoTime() - started > 6_000_000_000L) throw SocketTimeoutException()
                                val count = input.read(chunk)
                                if (count < 0) break
                                if (data.size() + count > MaxResponseBytes) return@use null
                                data.write(chunk, 0, count)
                            }
                            data.toByteArray()
                        }
                        LyricHttpResult(status, mime, body, retryAfter, etag, redirectHost)
                    }
                } finally {
                    active.compareAndSet(connection, null)
                    runCatching { connection.disconnect() }
                }
            }
            if (allowedHost != "lrclib.net" && receiver.isActive) {
                val response = result.getOrNull()
                if (response != null) {
                    OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, response.status,
                        response.redirectHost, parse = "n/a", cache = "bypass",
                        retry = when {
                            response.status == 429 -> "rate-limited"
                            response.status in 500..599 -> "scheduled"
                            else -> "none"
                        }, elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                        failure = onlineLookupFailure(response.status), phase = "transport"))
                } else if (result.exceptionOrNull() !is CancellationException) {
                    OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider,
                        parse = "n/a", cache = "bypass", retry = "scheduled",
                        elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                        failure = OnlineLookupFailure.TRANSIENT, phase = "transport"))
                }
            }
            if (receiver.isActive) receiver.resumeWith(result)
        }
        receiver.invokeOnCancellation {
            val connection = active.getAndSet(null)
            if (connection != null) lyricConnectionCloser.execute { runCatching { connection.disconnect() } }
            task.cancel(true)
        }
    }
}
