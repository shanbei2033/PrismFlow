package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.Base64
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONObject

private val AllowedChinaLyricHosts = setOf(
    "shc6.y.qq.com",
    "shc.y.qq.com",
    "c.y.qq.com",
    "songsearch.kugou.com",
    "krcs.kugou.com",
    "lyrics.kugou.com",
)

private val chinaLyricPool = Executors.newFixedThreadPool(4) { job ->
    Thread(job, "prismflow-china-lrc").apply { isDaemon = true }
}
private val chinaLyricCloser = Executors.newSingleThreadExecutor { job ->
    Thread(job, "prismflow-china-lrc-close").apply { isDaemon = true }
}

private const val MaxChinaLyricBytes = 512 * 1024
private val jsonpPrefixRegex = Regex("""^[A-Za-z0-9_.$]{1,64}\(""")

internal fun stripOptionalJsonp(raw: String): String {
    val trimmed = raw.trimStart('\uFEFF').trim()
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) return trimmed
    val match = jsonpPrefixRegex.find(trimmed) ?: return trimmed
    val withoutPrefix = trimmed.substring(match.range.last + 1).trimEnd()
    return when {
        withoutPrefix.endsWith(");") -> withoutPrefix.dropLast(2).trim()
        withoutPrefix.endsWith(")") -> withoutPrefix.dropLast(1).trim()
        else -> trimmed
    }
}

internal fun unescapeQqLyricEntities(raw: String): String = raw
    .replace("&apos;", "'")
    .replace("&#39;", "'")
    .replace("&#x27;", "'", ignoreCase = true)
    .replace("&quot;", "\"")
    .replace("&#34;", "\"")
    .replace("&lt;", "<")
    .replace("&gt;", ">")
    .replace("&#10;", "\n")
    .replace("&#13;", "\r")
    .replace("&nbsp;", " ")
    .replace("&amp;", "&")

private fun isQqTranslationNoise(text: String): Boolean {
    val trimmed = text.trim()
    if (trimmed.isEmpty() || trimmed == "//") return true
    return trimmed.contains("QQ音乐享有本翻译作品的著作权") ||
        trimmed.contains("TME享有本翻译作品的著作权")
}

internal suspend fun requestChinaLyricEndpoint(
    urlString: String,
    headers: Map<String, String> = emptyMap(),
): PublicSearchResponse = suspendCancellableCoroutine { continuation ->
    val parsed = runCatching { URI(urlString) }.getOrNull()
    val host = parsed?.host?.lowercase(Locale.ROOT)
    require(parsed != null && parsed.scheme == "https" && host != null &&
        host in AllowedChinaLyricHosts && parsed.userInfo == null && parsed.port in setOf(-1, 443)) {
        "Host not allowlisted for China LRC fetch"
    }
    val active = AtomicReference<HttpsURLConnection?>()
    val task = chinaLyricPool.submit {
        var conn: HttpsURLConnection? = null
        try {
            if (!continuation.isActive) return@submit
            conn = URL(urlString).openConnection() as HttpsURLConnection
            active.set(conn)
            if (!continuation.isActive) return@submit
            conn.connectTimeout = 3_500
            conn.readTimeout = 4_500
            conn.instanceFollowRedirects = false
            conn.useCaches = false
            conn.setRequestProperty("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36")
            conn.setRequestProperty("Accept", "application/json, text/plain;q=0.9")
            headers.forEach { (k, v) -> conn.setRequestProperty(k, v) }
            val status = conn.responseCode
            val retryAfter = conn.getHeaderField("Retry-After")
            if (status !in 200..299) {
                if (continuation.isActive) continuation.resume(PublicSearchResponse(status, "", retryAfter))
                return@submit
            }
            if (conn.contentLength > MaxChinaLyricBytes) throw IOException("China lyric response exceeds limit")
            val body = conn.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(8_192)
                val started = System.nanoTime()
                while (continuation.isActive) {
                    val n = input.read(buf)
                    if (n < 0) break
                    if (out.size() + n > MaxChinaLyricBytes) throw IOException("China lyric response exceeds limit")
                    if (System.nanoTime() - started > 6_000_000_000L) throw SocketTimeoutException()
                    out.write(buf, 0, n)
                }
                if (!continuation.isActive) return@use ""
                out.toByteArray().decodeToString(throwOnInvalidSequence = false)
            }
            if (continuation.isActive) continuation.resume(PublicSearchResponse(status, body, retryAfter))
        } catch (error: Exception) {
            if (continuation.isActive) continuation.resumeWithException(error)
        } finally {
            active.compareAndSet(conn, null)
            runCatching { conn?.disconnect() }
        }
    }
    continuation.invokeOnCancellation {
        task.cancel(true)
        val opened = active.getAndSet(null)
        if (opened != null) chinaLyricCloser.execute { runCatching { opened.disconnect() } }
    }
}

internal data class QqSearchCandidate(
    val songMid: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationSeconds: Double?,
)

internal fun parseQqShcSearchCandidates(body: String): List<QqSearchCandidate> {
    val clean = stripOptionalJsonp(body)
    val root = runCatching { JSONObject(clean) }.getOrNull() ?: return emptyList()
    if (root.optInt("code", -1) != 0) return emptyList()
    val list = root.optJSONObject("data")?.optJSONObject("song")?.optJSONArray("list") ?: return emptyList()
    return (0 until minOf(list.length(), 20)).mapNotNull { i ->
        val row = list.optJSONObject(i) ?: return@mapNotNull null
        val mid = row.optNonNullString("mid").ifBlank { row.optNonNullString("songmid") }
            .takeIf { it.matches(Regex("[A-Za-z0-9]{1,32}")) } ?: return@mapNotNull null
        val title = row.optNonNullString("name").ifBlank { row.optNonNullString("songname") }
            .takeIf(String::isNotBlank) ?: return@mapNotNull null
        val singers = row.optJSONArray("singer")
        val artist = if (singers != null) {
            (0 until minOf(singers.length(), 10)).mapNotNull { idx ->
                singers.optJSONObject(idx)?.optNonNullString("name")?.takeIf(String::isNotBlank)
            }.joinToString(", ")
        } else row.optNonNullString("singer")
        val album = row.optJSONObject("album")?.optNonNullString("name")
            ?.takeIf(String::isNotBlank)
            ?: row.optNonNullString("albumname")
        val interval = row.optLong("interval", 0L).takeIf { it > 0L }?.toDouble()
        QqSearchCandidate(mid, title, artist, album, interval)
    }
}

internal fun parseQqPublicLrcResponse(body: String, maxDurationMs: Long = 3_602_000L): OnlineLyricResult {
    val clean = stripOptionalJsonp(body)
    val root = runCatching { JSONObject(clean) }.getOrNull()
        ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val retcode = root.optInt("retcode", 0)
    val code = root.optInt("code", 0)
    val rawLyric = unescapeQqLyricEntities(root.optNonNullString("lyric"))
    if (rawLyric.isBlank()) {
        // Non-zero retcode (e.g. -1310 without Referer) must never be misclassified as definitive NOT_FOUND.
        return if (retcode != 0 || code != 0) {
            OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        } else {
            OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        }
    }
    val rawTrans = unescapeQqLyricEntities(root.optNonNullString("trans"))
    val parsed = parseLocalLyricText(rawLyric)
    val timed = parsed.lines.filter { it.startMs in 0L..maxDurationMs }.ifEmpty { parsed.lines }.take(2_000)
    if (timed.isNotEmpty()) {
        val transLines = if (rawTrans.isNotBlank()) {
            parseLrc(rawTrans).filterNot { isQqTranslationNoise(it.text) }
        } else emptyList()
        val merged = attachTranslationsByTimestamp(timed, transLines)
        return OnlineLyricResult.Found(merged)
    }
    if (parsed.plainLines.isNotEmpty()) {
        return OnlineLyricResult.Found(emptyList(), parsed.plainLines.take(2_000))
    }
    return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
}

/**
 * Tier-1 QQ Music Public Plain LRC + Translations (`shc6`/`shc.y.qq.com` search ->
 * `c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?nobase64=1&trans=1`).
 * Zero hardcoded decryption keys.
 */
internal class PublicQqLrcLyrics(
    private val transport: suspend (String, Map<String, String>) -> PublicSearchResponse = ::requestChinaLyricEndpoint,
) {
    suspend fun get(key: OnlineLyricKey, directSongMid: String? = null): OnlineLyricResult = withContext(Dispatchers.IO) {
        val maxMs = key.durationSeconds?.let { ((it + 15.0) * 1000L).toLong() } ?: 3_602_000L
        val validMid = directSongMid?.takeIf { it.matches(Regex("[A-Za-z0-9]{1,32}")) }
        if (validMid != null) {
            val direct = fetchLyricByMid(validMid, maxMs)
            if (direct is OnlineLyricResult.Found) return@withContext direct
        }
        val query = listOfNotNull(
            stripTitleBracketsAndSuffixes(key.title).ifBlank { key.title },
            key.artist?.let(::primaryArtistHint),
        ).joinToString(" ").trim().take(100)
        if (query.isEmpty()) return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val searchOutcome = searchCandidates(query, key)
        if (searchOutcome.error != null && searchOutcome.candidates.isEmpty()) {
            return@withContext OnlineLyricResult.Unavailable(searchOutcome.error)
        }
        val candidates = searchOutcome.candidates
        if (candidates.isEmpty()) return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        var lastIssue: OnlineLyricIssue = OnlineLyricIssue.NOT_FOUND
        for (candidate in candidates.take(2)) {
            currentCoroutineContext().ensureActive()
            val hit = fetchLyricByMid(candidate.songMid, maxMs)
            if (hit is OnlineLyricResult.Found) return@withContext hit
            val issue = (hit as? OnlineLyricResult.Unavailable)?.issue
            if (issue != null && issue != OnlineLyricIssue.NOT_FOUND) lastIssue = issue
        }
        OnlineLyricResult.Unavailable(lastIssue)
    }

    private data class QqSearchOutcome(
        val candidates: List<QqSearchCandidate>,
        val error: OnlineLyricIssue? = null,
    )

    private suspend fun searchCandidates(query: String, key: OnlineLyricKey): QqSearchOutcome {
        val encoded = URLEncoder.encode(query, "UTF-8")
        var lastError: OnlineLyricIssue? = null
        var anySucceeded = false
        for (host in listOf("shc6.y.qq.com", "shc.y.qq.com")) {
            currentCoroutineContext().ensureActive()
            val url = "https://$host/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=10&format=json&new_json=1"
            val reply = try {
                transport(url, QQ_HEADERS)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SocketTimeoutException) {
                lastError = lastError ?: OnlineLyricIssue.TIMEOUT
                continue
            } catch (_: IOException) {
                lastError = lastError ?: OnlineLyricIssue.NETWORK
                continue
            }
            when (reply.status) {
                429 -> {
                    lastError = OnlineLyricIssue.THROTTLED
                    continue
                }
                401, 403 -> {
                    lastError = lastError ?: OnlineLyricIssue.ACCESS_DENIED
                    continue
                }
                !in 200..299 -> {
                    lastError = lastError ?: OnlineLyricIssue.PROVIDER
                    continue
                }
            }
            anySucceeded = true
            if (reply.body.isBlank()) continue
            val parsed = parseQqShcSearchCandidates(reply.body)
            if (parsed.isEmpty()) continue
            val normTitle = ttmlNormalizedKey(key.title)
            val matched = parsed.filter { cand ->
                val candTitle = ttmlNormalizedKey(cand.title)
                if (candTitle.isEmpty() || candTitle != normTitle) return@filter false
                if (!isCoverOrTributeNoise(key.title, key.album.orEmpty()) &&
                    isCoverOrTributeNoise(cand.title, cand.album, cand.artist)
                ) return@filter false
                if (key.artist != null && !sameArtistEntity(key.artist, cand.artist)) return@filter false
                if (key.durationSeconds != null && cand.durationSeconds != null &&
                    abs(key.durationSeconds - cand.durationSeconds) > 12.0
                ) return@filter false
                true
            }
            if (matched.isNotEmpty()) {
                val selected = disambiguateByArtist(matched, key) { it.artist }
                    ?: return QqSearchOutcome(emptyList(), OnlineLyricIssue.AMBIGUOUS)
                val ranked = selected.sortedByDescending { cand ->
                    var score = 0
                    if (canonical(cand.title) == canonical(key.title)) score += 20
                    if (key.album != null && canonical(cand.album) == canonical(key.album)) score += 10
                    if (key.durationSeconds != null && cand.durationSeconds != null) {
                        val delta = abs(key.durationSeconds - cand.durationSeconds)
                        if (delta <= 3.0) score += 15 else if (delta <= 8.0) score += 8
                    }
                    score
                }
                return QqSearchOutcome(ranked)
            }
        }
        return QqSearchOutcome(emptyList(), if (anySucceeded) null else lastError)
    }

    private suspend fun fetchLyricByMid(songMid: String, maxDurationMs: Long): OnlineLyricResult {
        val url = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=$songMid&format=json&nobase64=1&trans=1"
        val reply = try {
            transport(url, QQ_HEADERS)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            return OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            return OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        }
        return when (reply.status) {
            in 200..299 -> parseQqPublicLrcResponse(reply.body, maxDurationMs)
            404 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
            429 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            401, 403 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.ACCESS_DENIED)
            else -> OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        }
    }

    suspend fun searchCustomCandidates(
        title: String,
        artist: String,
        artistOnly: Boolean,
        limit: Int = 10,
    ): List<OnlineLyricCandidate> = withContext(Dispatchers.IO) {
        val cleanTitle = if (artistOnly) null else OnlineLyricKey.sanitizeField(title)
        val cleanArtist = OnlineLyricKey.sanitizeField(artist)
        val query = listOfNotNull(cleanTitle, cleanArtist).joinToString(" ").trim().take(100)
        if (query.isEmpty()) return@withContext emptyList()
        val encoded = URLEncoder.encode(query, "UTF-8")
        var parsed: List<QqSearchCandidate> = emptyList()
        for (host in listOf("shc6.y.qq.com", "shc.y.qq.com")) {
            currentCoroutineContext().ensureActive()
            val url = "https://$host/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=15&format=json&new_json=1"
            val reply = try {
                transport(url, QQ_HEADERS)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                continue
            }
            if (reply.status !in 200..299 || reply.body.isBlank()) continue
            parsed = parseQqShcSearchCandidates(reply.body)
            if (parsed.isNotEmpty()) break
        }
        if (parsed.isEmpty()) return@withContext emptyList()
        val normTitle = cleanTitle?.let(::ttmlNormalizedKey)
        val normArtist = cleanArtist?.let(::canonical)
        parsed
            .distinctBy { it.songMid }
            .sortedByDescending { cand ->
                var score = 0
                if (normArtist != null) {
                    if (sameArtistEntity(cleanArtist, cand.artist)) score += 40
                    else if (canonical(cand.artist).contains(normArtist) || normArtist.contains(canonical(cand.artist))) score += 20
                }
                if (!artistOnly && normTitle != null) {
                    val candTitle = ttmlNormalizedKey(cand.title)
                    if (candTitle == normTitle) score += 45
                    else if (candTitle.contains(normTitle) || normTitle.contains(candTitle)) score += 20
                }
                if (!isCoverOrTributeNoise(cand.title, cand.album, cand.artist)) score += 10
                score
            }
            .take(limit.coerceAtLeast(1))
            .map { cand ->
                val maxMs = cand.durationSeconds?.let { ((it + 15.0) * 1000L).toLong() } ?: 3_602_000L
                OnlineLyricCandidate(
                    id = "qq:${cand.songMid}",
                    title = cand.title,
                    artist = cand.artist,
                    album = cand.album,
                    source = "QQ 音乐",
                    durationMs = ((cand.durationSeconds ?: 0.0) * 1000.0).toLong().coerceAtLeast(0L),
                    hasWordTiming = false,
                    synced = true,
                    fetchLyrics = { withContext(Dispatchers.IO) { fetchLyricByMid(cand.songMid, maxMs) } },
                )
            }
    }

    companion object {
        private val QQ_HEADERS = mapOf(
            "Referer" to "https://y.qq.com/",
            "Origin" to "https://y.qq.com",
        )
        val shared by lazy { PublicQqLrcLyrics() }
    }
}

internal data class KugouSearchCandidate(
    val hash: String,
    val title: String,
    val artist: String,
    val durationMs: Long,
)

internal fun parseKugouSearchCandidates(body: String): List<KugouSearchCandidate> {
    val root = runCatching { JSONObject(body.trimStart('\uFEFF')) }.getOrNull() ?: return emptyList()
    val lists = root.optJSONObject("data")?.optJSONArray("lists") ?: return emptyList()
    return (0 until minOf(lists.length(), 15)).mapNotNull { i ->
        val row = lists.optJSONObject(i) ?: return@mapNotNull null
        val hash = row.optNonNullString("FileHash").ifBlank { row.optNonNullString("SQFileHash") }
            .takeIf { it.matches(Regex("[A-Fa-f0-9]{16,64}")) } ?: return@mapNotNull null
        val title = row.optNonNullString("SongName").takeIf(String::isNotBlank) ?: return@mapNotNull null
        val artist = row.optNonNullString("SingerName")
        val durationSec = row.optLong("Duration", 0L).coerceAtLeast(0L)
        KugouSearchCandidate(hash, title, artist, durationSec * 1000L)
    }
}

internal fun parseKugouLrcDownload(body: String, maxDurationMs: Long = 3_602_000L): OnlineLyricResult {
    val root = runCatching { JSONObject(body.trimStart('\uFEFF')) }.getOrNull()
        ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val encoded = root.optNonNullString("content")
    if (encoded.isBlank()) return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
    if (encoded.length > MaxChinaLyricBytes) return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val decodedBytes = runCatching { Base64.getMimeDecoder().decode(encoded) }.getOrNull()
        ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    if (decodedBytes.size > MaxChinaLyricBytes) return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val text = decodedBytes.decodeToString(throwOnInvalidSequence = false)
    val parsed = parseLocalLyricText(text)
    val timed = parsed.lines.filter { it.startMs in 0L..maxDurationMs }.ifEmpty { parsed.lines }.take(2_000)
    if (timed.isNotEmpty()) return OnlineLyricResult.Found(timed)
    if (parsed.plainLines.isNotEmpty()) return OnlineLyricResult.Found(emptyList(), parsed.plainLines.take(2_000))
    return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
}

/**
 * Tier-1 Kugou Public Plain LRC (`songsearch.kugou.com` -> `krcs.kugou.com/search` ->
 * `lyrics.kugou.com/download?fmt=lrc&charset=utf8`). Zero KRC XOR decryption keys.
 */
internal class PublicKugouLrcLyrics(
    private val transport: suspend (String, Map<String, String>) -> PublicSearchResponse = ::requestChinaLyricEndpoint,
) {
    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = withContext(Dispatchers.IO) {
        val maxMs = key.durationSeconds?.let { ((it + 15.0) * 1000L).toLong() } ?: 3_602_000L
        val query = listOfNotNull(
            stripTitleBracketsAndSuffixes(key.title).ifBlank { key.title },
            key.artist?.let(::primaryArtistHint),
        ).joinToString(" ").trim().take(100)
        if (query.isEmpty()) return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val encodedQuery = URLEncoder.encode(query, "UTF-8")
        val searchUrl = "https://songsearch.kugou.com/song_search_v2?keyword=$encodedQuery&page=1&pagesize=10&platform=WebFilter"
        val searchReply = try {
            transport(searchUrl, emptyMap())
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        }
        when (searchReply.status) {
            429 -> return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            401, 403 -> return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.ACCESS_DENIED)
            404 -> return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
            !in 200..299 -> return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        }
        val normTitle = ttmlNormalizedKey(key.title)
        val rawCandidates = parseKugouSearchCandidates(searchReply.body).filter { cand ->
            val candTitle = ttmlNormalizedKey(cand.title)
            if (candTitle.isEmpty() || candTitle != normTitle) return@filter false
            if (!isCoverOrTributeNoise(key.title, key.album.orEmpty()) &&
                isCoverOrTributeNoise(cand.title, "", cand.artist)
            ) return@filter false
            if (key.artist != null && !sameArtistEntity(key.artist, cand.artist)) return@filter false
            if (key.durationSeconds != null && cand.durationMs > 0L &&
                abs(key.durationSeconds - cand.durationMs / 1000.0) > 12.0
            ) return@filter false
            true
        }
        val candidates = disambiguateByArtist(rawCandidates, key) { it.artist }
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.AMBIGUOUS)
        for (cand in candidates.take(2)) {
            currentCoroutineContext().ensureActive()
            val durMs = cand.durationMs.takeIf { it > 0L } ?: ((key.durationSeconds ?: 0.0) * 1000.0).toLong()
            val krcSearchUrl = "https://krcs.kugou.com/search?ver=1&man=yes&client=mobi&keyword=$encodedQuery&duration=$durMs&hash=${cand.hash}"
            val krcReply = try {
                transport(krcSearchUrl, emptyMap())
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                continue
            }
            if (krcReply.status !in 200..299) continue
            val candArray = runCatching { JSONObject(krcReply.body.trimStart('\uFEFF')) }.getOrNull()
                ?.optJSONArray("candidates") ?: continue
            val first = candArray.optJSONObject(0) ?: continue
            val id = first.optIdString("id").takeIf(String::isNotBlank) ?: continue
            val accessKey = first.optNonNullString("accesskey").takeIf { it.matches(Regex("[A-Za-z0-9_-]{8,128}")) } ?: continue
            val dlUrl = "https://lyrics.kugou.com/download?ver=1&client=pc&id=${URLEncoder.encode(id, "UTF-8")}&accesskey=${URLEncoder.encode(accessKey, "UTF-8")}&fmt=lrc&charset=utf8"
            val dlReply = try {
                transport(dlUrl, emptyMap())
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                continue
            }
            if (dlReply.status !in 200..299) continue
            val parsed = parseKugouLrcDownload(dlReply.body, maxMs)
            if (parsed is OnlineLyricResult.Found) return@withContext parsed
        }
        OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
    }

    suspend fun searchCustomCandidates(
        title: String,
        artist: String,
        artistOnly: Boolean,
        limit: Int = 8,
    ): List<OnlineLyricCandidate> = withContext(Dispatchers.IO) {
        val cleanTitle = if (artistOnly) null else OnlineLyricKey.sanitizeField(title)
        val cleanArtist = OnlineLyricKey.sanitizeField(artist)
        val query = listOfNotNull(cleanTitle, cleanArtist).joinToString(" ").trim().take(100)
        if (query.isEmpty()) return@withContext emptyList()
        val encodedQuery = URLEncoder.encode(query, "UTF-8")
        val searchUrl = "https://songsearch.kugou.com/song_search_v2?keyword=$encodedQuery&page=1&pagesize=15&platform=WebFilter"
        val searchReply = try {
            transport(searchUrl, emptyMap())
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return@withContext emptyList()
        }
        if (searchReply.status !in 200..299 || searchReply.body.isBlank()) return@withContext emptyList()
        val parsed = parseKugouSearchCandidates(searchReply.body).distinctBy { it.hash }
        if (parsed.isEmpty()) return@withContext emptyList()
        val normTitle = cleanTitle?.let(::ttmlNormalizedKey)
        val normArtist = cleanArtist?.let(::canonical)
        parsed
            .sortedByDescending { cand ->
                var score = 0
                if (normArtist != null) {
                    if (sameArtistEntity(cleanArtist, cand.artist)) score += 40
                    else if (canonical(cand.artist).contains(normArtist) || normArtist.contains(canonical(cand.artist))) score += 20
                }
                if (!artistOnly && normTitle != null) {
                    val candTitle = ttmlNormalizedKey(cand.title)
                    if (candTitle == normTitle) score += 45
                    else if (candTitle.contains(normTitle) || normTitle.contains(candTitle)) score += 20
                }
                if (!isCoverOrTributeNoise(cand.title, "", cand.artist)) score += 10
                score
            }
            .take(limit.coerceAtLeast(1))
            .map { cand ->
                OnlineLyricCandidate(
                    id = "kugou:${cand.hash}",
                    title = cand.title,
                    artist = cand.artist,
                    album = "",
                    source = "酷狗音乐",
                    durationMs = cand.durationMs.coerceAtLeast(0L),
                    hasWordTiming = false,
                    synced = true,
                    fetchLyrics = { fetchCandidateLyrics(cand) },
                )
            }
    }

    private suspend fun fetchCandidateLyrics(cand: KugouSearchCandidate): OnlineLyricResult = withContext(Dispatchers.IO) {
        val maxMs = if (cand.durationMs > 0L) cand.durationMs + 15_000L else 3_602_000L
        val keyword = listOf(cand.title, cand.artist).filter(String::isNotBlank).joinToString(" ").trim().take(100)
        val encodedKeyword = URLEncoder.encode(keyword, "UTF-8")
        val krcSearchUrl = "https://krcs.kugou.com/search?ver=1&man=yes&client=mobi&keyword=$encodedKeyword&duration=${cand.durationMs}&hash=${cand.hash}"
        val krcReply = try {
            transport(krcSearchUrl, emptyMap())
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        }
        if (krcReply.status !in 200..299) return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        val candArray = runCatching { JSONObject(krcReply.body.trimStart('\uFEFF')) }.getOrNull()
            ?.optJSONArray("candidates") ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val first = candArray.optJSONObject(0) ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val id = first.optIdString("id").takeIf(String::isNotBlank)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val accessKey = first.optNonNullString("accesskey").takeIf { it.matches(Regex("[A-Za-z0-9_-]{8,128}")) }
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val dlUrl = "https://lyrics.kugou.com/download?ver=1&client=pc&id=${URLEncoder.encode(id, "UTF-8")}&accesskey=${URLEncoder.encode(accessKey, "UTF-8")}&fmt=lrc&charset=utf8"
        val dlReply = try {
            transport(dlUrl, emptyMap())
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        }
        if (dlReply.status !in 200..299) return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        parseKugouLrcDownload(dlReply.body, maxMs)
    }

    companion object {
        val shared by lazy { PublicKugouLrcLyrics() }
    }
}

private fun <T> disambiguateByArtist(
    items: List<T>,
    key: OnlineLyricKey,
    artistOf: (T) -> String,
): List<T>? {
    if (key.artist != null || items.size <= 1) return items
    val clusters = mutableListOf<MutableList<T>>()
    for (item in items) {
        val group = clusters.firstOrNull { sameArtistEntity(artistOf(it.first()), artistOf(item)) }
        if (group != null) group += item else clusters += mutableListOf(item)
    }
    if (clusters.size <= 1) return items
    val ranked = clusters.sortedByDescending { it.size }
    return if (ranked[0].size >= 2 && ranked[0].size > ranked[1].size && key.durationSeconds != null) {
        ranked[0]
    } else null
}
