package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal data class GdStudioTrack(
    val id: String,
    val urlId: String,
    val picId: String?,
    val lyricId: String,
    val title: String,
    val artist: String,
    val album: String,
    val source: String,
    val coverUrl: String? = null,
) {
    fun toCatalogTrack(resolvedCover: String? = coverUrl): CatalogTrack {
        val providerKey = gdStudioToProvider(source)
        return CatalogTrack(
            id = "$providerKey:$urlId",
            title = title,
            artist = artist,
            album = album,
            durationMs = 0L,
            artworkUri = resolvedCover,
            playbackUri = null,
            provider = providerKey,
            providerTrackId = urlId,
        )
    }
}

internal fun providerToGdStudioSource(provider: String?): String = when (provider?.lowercase(Locale.ROOT)) {
    "netease", "wy" -> "netease"
    "kuwo", "kw" -> "kuwo"
    "joox" -> "joox"
    "kugou", "kg" -> "kugou"
    "qq", "tx", "tencent" -> "tencent"
    "migu", "mg" -> "migu"
    "tidal" -> "tidal"
    else -> "netease"
}

internal fun gdStudioToProvider(source: String): String = when (source.lowercase(Locale.ROOT)) {
    "tencent", "tx" -> "qq"
    "wy" -> "netease"
    "kw" -> "kuwo"
    "kg" -> "kugou"
    "mg" -> "migu"
    else -> source.lowercase(Locale.ROOT)
}

internal fun htmlUnescapeUrl(raw: String): String = raw
    .replace("&amp;", "&")
    .replace("&#38;", "&")
    .replace("&#x26;", "&", ignoreCase = true)
    .trim()

internal fun normalizeHttpsMediaUrl(raw: String?): String? {
    val clean = raw?.let(::htmlUnescapeUrl)?.takeIf(String::isNotBlank) ?: return null
    val upgraded = when {
        clean.startsWith("//") -> "https:$clean"
        clean.startsWith("http://", ignoreCase = true) -> "https://" + clean.substring(7)
        else -> clean
    }
    return upgraded.takeIf(::isPublicHttpsUrl)
}

internal fun parseGdStudioSearch(body: String, source: String): List<GdStudioTrack> {
    val trimmed = body.trimStart('\uFEFF').trim()
    if (!trimmed.startsWith('[')) return emptyList()
    val rows = runCatching { JSONArray(trimmed) }.getOrNull() ?: return emptyList()
    return (0 until minOf(rows.length(), 25)).mapNotNull { index ->
        val item = rows.optJSONObject(index) ?: return@mapNotNull null
        val id = item.optIdString("id").takeIf(String::isNotBlank)
        val urlId = item.optIdString("url_id").ifBlank { id.orEmpty() }.takeIf(String::isNotBlank)
            ?: return@mapNotNull null
        val title = item.optNonNullString("name").trim().takeIf(String::isNotBlank) ?: return@mapNotNull null
        val artistArray = item.optJSONArray("artist")
        val artist = if (artistArray != null) {
            (0 until minOf(artistArray.length(), 16)).mapNotNull { i ->
                artistArray.optNonNullString(i).trim().takeIf(String::isNotBlank)
            }.joinToString(", ")
        } else {
            item.optNonNullString("artist").trim()
        }
        val album = item.optNonNullString("album").trim()
        val picId = item.optIdString("pic_id").takeIf(String::isNotBlank)
        val lyricId = item.optIdString("lyric_id").ifBlank { id ?: urlId }
        val directCover = listOf("pic", "pic_url", "cover")
            .firstNotNullOfOrNull { field -> normalizeHttpsMediaUrl(item.optNonNullString(field)) }
        GdStudioTrack(
            id = id ?: urlId,
            urlId = urlId,
            picId = picId,
            lyricId = lyricId,
            title = title,
            artist = artist,
            album = album,
            source = source,
            coverUrl = directCover,
        )
    }
}

internal fun parseGdStudioUrl(body: String): String? {
    val trimmed = body.trimStart('\uFEFF').trim()
    if (!trimmed.startsWith('{')) return null
    val json = runCatching { JSONObject(trimmed) }.getOrNull() ?: return null
    val brKbps = json.optLong("br", 0L)
    val rawSize = json.optLong("size", 0L)
    if (brKbps > 0L && rawSize > 0L) {
        // GDStudio may report `size` in KB (<200_000, supporting up to 200 MB Hi-Res FLAC) or bytes;
        // reject 30s VIP trial clips (< 45s estimated duration).
        val sizeBytes = if (rawSize < 200_000L) rawSize * 1024L else rawSize
        val estimatedDurationMs = (sizeBytes * 8L) / brKbps
        if (estimatedDurationMs in 1L..44_999L) return null
    }
    return normalizeHttpsMediaUrl(json.optNonNullString("url"))
}

internal fun parseGdStudioPic(body: String): String? {
    val trimmed = body.trimStart('\uFEFF').trim()
    if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
        return normalizeHttpsMediaUrl(trimmed.removeSurrounding("\"").replace("\\/", "/"))
    }
    if (!trimmed.startsWith('{')) return null
    val json = runCatching { JSONObject(trimmed) }.getOrNull() ?: return null
    return listOf("url", "pic", "cover").firstNotNullOfOrNull { field ->
        normalizeHttpsMediaUrl(json.optNonNullString(field))
    }
}

internal fun parseGdStudioLyric(body: String, maxDurationMs: Long = 3_602_000L): OnlineLyricResult {
    val trimmed = body.trimStart('\uFEFF').trim()
    if (!trimmed.startsWith('{')) return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val json = runCatching { JSONObject(trimmed) }.getOrNull()
        ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val lyricText = json.optNonNullString("lyric")
    if (lyricText.isBlank()) return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
    val clean = lyricText.lineSequence()
        .filterNot { it.trimStart().startsWith("{") }
        .joinToString("\n")
    val parsed = parseLocalLyricText(clean)
    val timed = parsed.lines.filter { it.startMs in 0L..maxDurationMs }.take(2_000)
    if (timed.isNotEmpty()) return OnlineLyricResult.Found(timed)
    if (parsed.plainLines.isNotEmpty()) return OnlineLyricResult.Found(emptyList(), parsed.plainLines.take(2_000))
    return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
}

internal fun isGdStudioOutageStatus(status: Int): Boolean =
    status == 429 || status in 502..504 || status in 520..526

internal class GdStudioApi(
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    private val maxConcurrent: Int = DEFAULT_MAX_CONCURRENT,
    private val transport: suspend (String) -> PublicSearchResponse = ::requestGdStudio,
) {
    private val rateLimitLock = Any()
    private val requestSemaphore = Semaphore(maxConcurrent.coerceAtLeast(1))

    @Volatile
    private var rateLimitedUntilMs: Long = 0L

    private var consecutiveRateLimits: Int = 0
    private var consecutiveOutages: Int = 0

    @Volatile
    private var lyricsBlockedUntilMs: Long = 0L

    /** Returns true while GDStudio is inside a 429/5xx/52x circuit-breaker cooldown so callers can short-circuit in 0ms. */
    fun isRateLimitedNow(): Boolean = nowMs() < rateLimitedUntilMs

    /** Allows sibling callers (e.g. PublicSearchRepository) to trip the shared GDStudio cooldown on HTTP 429/502-504/520-526. */
    internal fun noteOutage(status: Int, retryAfter: String? = null) {
        when {
            status == 429 -> recordRateLimit(retryAfter)
            isGdStudioOutageStatus(status) -> recordOutage(retryAfter)
        }
    }

    /** Allows sibling callers to trip the shared GDStudio 429 rate-limit cooldown. */
    internal fun noteRateLimit(retryAfter: String? = null) = recordRateLimit(retryAfter)

    internal fun resetRateLimitState() {
        synchronized(rateLimitLock) {
            rateLimitedUntilMs = 0L
            consecutiveRateLimits = 0
            consecutiveOutages = 0
            lyricsBlockedUntilMs = 0L
        }
    }

    private fun recordRateLimit(retryAfter: String?) {
        synchronized(rateLimitLock) {
            val now = nowMs()
            if (now < rateLimitedUntilMs) {
                val headerMs = parseRetryAfterMilliseconds(retryAfter, now)
                    ?.coerceIn(BASE_RATE_LIMIT_COOLDOWN_MS, MAX_RATE_LIMIT_COOLDOWN_MS)
                if (headerMs != null) {
                    val nextUntil = if (now > Long.MAX_VALUE - headerMs) Long.MAX_VALUE else now + headerMs
                    if (nextUntil > rateLimitedUntilMs) rateLimitedUntilMs = nextUntil
                }
                return
            }
            consecutiveRateLimits = (consecutiveRateLimits + 1).coerceAtMost(3)
            val baseCooldown = when (consecutiveRateLimits) {
                1 -> BASE_RATE_LIMIT_COOLDOWN_MS
                2 -> 30_000L
                else -> MAX_RATE_LIMIT_COOLDOWN_MS
            }
            val headerMs = parseRetryAfterMilliseconds(retryAfter, now)
            val cooldownMs = headerMs?.coerceIn(baseCooldown, MAX_RATE_LIMIT_COOLDOWN_MS) ?: baseCooldown
            val nextUntil = if (now > Long.MAX_VALUE - cooldownMs) Long.MAX_VALUE else now + cooldownMs
            if (nextUntil > rateLimitedUntilMs) rateLimitedUntilMs = nextUntil
        }
    }

    private fun recordOutage(retryAfter: String?) {
        synchronized(rateLimitLock) {
            val now = nowMs()
            if (now < rateLimitedUntilMs && consecutiveOutages > 0) {
                val headerMs = parseRetryAfterMilliseconds(retryAfter, now)
                    ?.coerceIn(BASE_OUTAGE_COOLDOWN_MS, MAX_OUTAGE_COOLDOWN_MS)
                if (headerMs != null) {
                    val nextUntil = if (now > Long.MAX_VALUE - headerMs) Long.MAX_VALUE else now + headerMs
                    if (nextUntil > rateLimitedUntilMs) rateLimitedUntilMs = nextUntil
                }
                return
            }
            consecutiveOutages = (consecutiveOutages + 1).coerceAtMost(3)
            val baseCooldown = when (consecutiveOutages) {
                1 -> BASE_OUTAGE_COOLDOWN_MS
                2 -> 60_000L
                else -> MAX_OUTAGE_COOLDOWN_MS
            }
            val headerMs = parseRetryAfterMilliseconds(retryAfter, now)
            val cooldownMs = headerMs?.coerceIn(baseCooldown, MAX_OUTAGE_COOLDOWN_MS) ?: baseCooldown
            val nextUntil = if (now > Long.MAX_VALUE - cooldownMs) Long.MAX_VALUE else now + cooldownMs
            if (nextUntil > rateLimitedUntilMs) rateLimitedUntilMs = nextUntil
        }
    }

    private fun recordSuccess() {
        synchronized(rateLimitLock) {
            consecutiveRateLimits = 0
            consecutiveOutages = 0
            rateLimitedUntilMs = 0L
        }
    }

    private suspend fun executeGuarded(
        url: String,
        affectsGlobalRateLimit: Boolean = true,
    ): PublicSearchResponse? {
        if (isRateLimitedNow()) return null
        return requestSemaphore.withPermit {
            currentCoroutineContext().ensureActive()
            if (isRateLimitedNow()) return@withPermit null
            val reply = transport(url)
            when {
                reply.status == 429 -> {
                    if (affectsGlobalRateLimit) recordRateLimit(reply.retryAfter)
                    reply
                }
                isGdStudioOutageStatus(reply.status) -> {
                    if (affectsGlobalRateLimit) recordOutage(reply.retryAfter)
                    reply
                }
                reply.status in 200..299 -> {
                    if (affectsGlobalRateLimit) recordSuccess()
                    reply
                }
                else -> reply
            }
        }
    }

    private fun isLyricsThrottled(): Boolean = nowMs() < lyricsBlockedUntilMs || isRateLimitedNow()

    private fun recordLyricsThrottle(retryAfter: String?) {
        val now = nowMs()
        val wait = (parseRetryAfterMilliseconds(retryAfter, now) ?: 60_000L).coerceIn(60_000L, 15 * 60_000L)
        val nextUntil = if (now > Long.MAX_VALUE - wait) Long.MAX_VALUE else now + wait
        synchronized(rateLimitLock) {
            if (nextUntil > lyricsBlockedUntilMs) lyricsBlockedUntilMs = nextUntil
        }
    }

    suspend fun search(source: String, query: String, count: Int = 10): List<GdStudioTrack> {
        if (isRateLimitedNow()) return emptyList()
        val cleanQuery = query.trim().take(100)
        if (cleanQuery.isEmpty()) return emptyList()
        val encodedSource = URLEncoder.encode(source, "UTF-8")
        val encodedQuery = URLEncoder.encode(cleanQuery, "UTF-8")
        val url = "$API_BASE?types=search&source=$encodedSource&name=$encodedQuery&count=${count.coerceIn(1, 20)}&pages=1"
        val reply = executeGuarded(url) ?: return emptyList()
        if (reply.status !in 200..299) return emptyList()
        return parseGdStudioSearch(reply.body, source)
    }

    suspend fun resolveUrl(
        source: String,
        trackId: String,
        quality: OnlineQualityPreference = OnlineQualityPreference.HIGH_320,
    ): String? {
        if (isRateLimitedNow()) return null
        val cleanId = trackId.trim()
        if (cleanId.isEmpty()) return null
        val encodedSource = URLEncoder.encode(source, "UTF-8")
        val encodedId = URLEncoder.encode(cleanId, "UTF-8")
        for (bitrate in quality.fallbackBitrates) {
            currentCoroutineContext().ensureActive()
            if (isRateLimitedNow()) return null
            val url = "$API_BASE?types=url&source=$encodedSource&id=$encodedId&br=$bitrate"
            val reply = try {
                executeGuarded(url)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                continue
            } ?: return null
            if (isGdStudioOutageStatus(reply.status)) return null
            if (reply.status !in 200..299) continue
            val resolved = parseGdStudioUrl(reply.body)
            if (resolved != null) return resolved
        }
        return null
    }

    suspend fun resolvePic(source: String, picId: String, size: Int = 500): String? {
        if (isRateLimitedNow()) return null
        val cleanId = picId.trim()
        if (cleanId.isEmpty()) return null
        val encodedSource = URLEncoder.encode(source, "UTF-8")
        val encodedId = URLEncoder.encode(cleanId, "UTF-8")
        val url = "$API_BASE?types=pic&source=$encodedSource&id=$encodedId&size=$size"
        val reply = executeGuarded(url) ?: return null
        if (reply.status !in 200..299) return null
        return parseGdStudioPic(reply.body)
    }

    suspend fun fetchLyric(source: String, lyricId: String, maxDurationMs: Long = 3_602_000L): OnlineLyricResult {
        if (isLyricsThrottled()) return OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
        val cleanId = lyricId.trim()
        if (cleanId.isEmpty()) return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val encodedSource = URLEncoder.encode(source, "UTF-8")
        val encodedId = URLEncoder.encode(cleanId, "UTF-8")
        val url = "$API_BASE?types=lyric&source=$encodedSource&id=$encodedId"
        val reply = executeGuarded(url, affectsGlobalRateLimit = false)
            ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
        return when (reply.status) {
            404 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
            401, 403 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.ACCESS_DENIED)
            429 -> {
                recordLyricsThrottle(reply.retryAfter)
                OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            }
            in 200..299 -> parseGdStudioLyric(reply.body, maxDurationMs)
            else -> OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        }
    }

    suspend fun lookupLyrics(key: OnlineLyricKey): OnlineLyricResult {
        if (isLyricsThrottled()) return OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
        val query = listOfNotNull(key.title, key.artist).joinToString(" ").trim()
        if (query.isEmpty()) return OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val maxMs = key.durationSeconds?.let { ((it + 15.0) * 1000L).toLong() } ?: 3_602_000L
        val sources = listOf("netease", "kuwo")
        var lastError: OnlineLyricIssue? = null
        for (source in sources) {
            currentCoroutineContext().ensureActive()
            if (isLyricsThrottled()) return OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            val encodedSource = URLEncoder.encode(source, "UTF-8")
            val encodedQuery = URLEncoder.encode(query.take(100), "UTF-8")
            val searchUrl = "$API_BASE?types=search&source=$encodedSource&name=$encodedQuery&count=8&pages=1"
            val searchReply = try {
                executeGuarded(searchUrl, affectsGlobalRateLimit = false)
                    ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SocketTimeoutException) {
                lastError = lastError ?: OnlineLyricIssue.TIMEOUT
                continue
            } catch (_: IOException) {
                lastError = lastError ?: OnlineLyricIssue.NETWORK
                continue
            }
            if (searchReply.status == 429) {
                recordLyricsThrottle(searchReply.retryAfter)
                return OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            }
            if (searchReply.status !in 200..299) {
                lastError = lastError ?: OnlineLyricIssue.PROVIDER
                continue
            }
            val hits = parseGdStudioSearch(searchReply.body, source)
            val matched = hits.filter { row ->
                val cleanTitle = stripTitleBracketsAndSuffixes(row.title)
                val targetClean = stripTitleBracketsAndSuffixes(key.title)
                val titleOk = canonical(row.title) == canonical(key.title) ||
                    (cleanTitle.isNotBlank() && canonical(cleanTitle) == canonical(targetClean))
                if (!titleOk) return@filter false
                if (!isCoverOrTributeNoise(key.title, key.album.orEmpty()) &&
                    isCoverOrTributeNoise(row.title, row.album, row.artist)
                ) return@filter false
                val artistOk = key.artist == null || sameArtistEntity(key.artist, row.artist)
                artistOk
            }
            val clusters = mutableListOf<MutableList<GdStudioTrack>>()
            for (row in matched) {
                val group = clusters.firstOrNull { sameArtistEntity(it.first().artist, row.artist) }
                if (group != null) group += row else clusters += mutableListOf(row)
            }
            val chosenPool = when {
                clusters.isEmpty() -> emptyList()
                clusters.size == 1 -> clusters.first()
                key.artist == null -> {
                    val ranked = clusters.sortedByDescending { it.size }
                    if (ranked[0].size >= 2 && ranked[0].size > ranked[1].size) ranked[0] else emptyList()
                }
                else -> clusters.first()
            }
            for (candidate in chosenPool.take(2)) {
                currentCoroutineContext().ensureActive()
                val res = try {
                    fetchLyric(source, candidate.lyricId, maxMs)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    continue
                }
                if (res is OnlineLyricResult.Found) return res
                if ((res as? OnlineLyricResult.Unavailable)?.issue == OnlineLyricIssue.THROTTLED) {
                    return res
                }
            }
        }
        return OnlineLyricResult.Unavailable(lastError ?: OnlineLyricIssue.NOT_FOUND)
    }

    companion object {
        const val API_BASE = "https://music-api.gdstudio.xyz/api.php"
        const val REFERER = "https://music.gdstudio.xyz/"
        internal const val DEFAULT_MAX_CONCURRENT = 3
        internal const val BASE_RATE_LIMIT_COOLDOWN_MS = 15_000L
        internal const val MAX_RATE_LIMIT_COOLDOWN_MS = 45_000L
        internal const val BASE_OUTAGE_COOLDOWN_MS = 30_000L
        internal const val MAX_OUTAGE_COOLDOWN_MS = 120_000L
        val shared by lazy { GdStudioApi() }
    }
}

internal suspend fun requestGdStudio(endpoint: String): PublicSearchResponse = withContext(Dispatchers.IO) {
    val uri = URI(endpoint)
    require(uri.scheme == "https" && uri.host == "music-api.gdstudio.xyz" && uri.port in setOf(-1, 443) && uri.userInfo == null)
    val startedAt = System.nanoTime()
    val conn = URL(endpoint).openConnection() as HttpsURLConnection
    try {
        conn.connectTimeout = 3_500
        conn.readTimeout = 4_500
        conn.instanceFollowRedirects = false
        conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
        conn.setRequestProperty("Referer", GdStudioApi.REFERER)
        conn.setRequestProperty("Accept", "application/json, text/plain;q=0.8")
        val status = conn.responseCode
        val retryAfter = conn.getHeaderField("Retry-After")
        OnlineLookupDiagnostics.record(
            OnlineLookupDiagnostic(
                provider = "gdstudio",
                status = status,
                parse = "n/a",
                cache = "bypass",
                elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                failure = onlineLookupFailure(status),
                phase = "transport",
            ),
        )
        if (status !in 200..299) {
            return@withContext PublicSearchResponse(status, "", retryAfter)
        }
        if (conn.contentLength > 1_048_576) throw IOException("GDStudio response too large")
        val bytes = conn.inputStream.use { input ->
            val out = ByteArrayOutputStream()
            val buf = ByteArray(8192)
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buf)
                if (n < 0) break
                if (out.size() + n > 1_048_576) throw IOException("GDStudio response exceeds limit")
                out.write(buf, 0, n)
            }
            out.toByteArray()
        }
        PublicSearchResponse(status, bytes.toString(Charsets.UTF_8), retryAfter)
    } finally {
        conn.disconnect()
    }
}
