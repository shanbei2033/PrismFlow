package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal data class TtmlHttpReply(
    val status: Int,
    val body: String = "",
    val retryAfter: String? = null,
)

private val AllowedTtmlHosts = setOf(
    "2755337087.github.io",
    "fastly.jsdelivr.net",
    "cdn.jsdelivr.net",
    "raw.githubusercontent.com",
    "itunes.apple.com",
)

private const val IndexCacheDirName = "ttml-index-v1"
private const val IndexMaxAgeMs = 7L * 24 * 60 * 60 * 1000
private const val IndexMaxBytes = 8 * 1024 * 1024
private const val TtmlMaxBytes = 384 * 1024
private const val DefaultHostCooldownMs = 180_000L

private val ttmlPool = Executors.newFixedThreadPool(4) { job ->
    Thread(job, "prismflow-ttml-hub").apply { isDaemon = true }
}
private val ttmlCloser = Executors.newSingleThreadExecutor { job ->
    Thread(job, "prismflow-ttml-close").apply { isDaemon = true }
}

/**
 * Per-host 180s circuit breaker for degraded overseas/CDN hosts in Mainland China.
 * Trips strictly on transport/timeout errors — NEVER on HTTP 404 or coroutine cancellation.
 */
internal class HostCooldownGuard(
    private val cooldownMs: Long = DefaultHostCooldownMs,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private val blockedUntil = ConcurrentHashMap<String, Long>()

    fun isDegraded(host: String): Boolean {
        val key = host.lowercase(Locale.ROOT)
        val until = blockedUntil[key] ?: return false
        if (clockMs() < until) return true
        blockedUntil.remove(key, until)
        return false
    }

    fun recordTransportFailure(host: String) {
        val key = host.lowercase(Locale.ROOT)
        blockedUntil[key] = clockMs() + cooldownMs
    }

    fun recordSuccess(host: String) {
        blockedUntil.remove(host.lowercase(Locale.ROOT))
    }

    fun clear() = blockedUntil.clear()
}

internal suspend fun requestTtmlText(
    urlString: String,
    maxBytes: Int = TtmlMaxBytes,
    maxRedirects: Int = 2,
): TtmlHttpReply {
    var currentUrl = urlString
    var hops = 0
    while (true) {
        currentCoroutineContext().ensureActive()
        val parsed = runCatching { URI(currentUrl) }.getOrNull()
            ?: throw IOException("Invalid TTML URL")
        val host = parsed.host?.lowercase(Locale.ROOT)
        require(parsed.scheme == "https" && host != null && host in AllowedTtmlHosts &&
            parsed.userInfo == null && parsed.port in setOf(-1, 443)) {
            "Host not allowlisted for TTML fetch"
        }
        val (reply, redirectLocation) = requestTtmlSingleHop(currentUrl, maxBytes)
        if (reply.status in setOf(301, 302, 303, 307, 308) && !redirectLocation.isNullOrBlank() && hops < maxRedirects) {
            val resolved = runCatching { parsed.resolve(redirectLocation).toString() }.getOrNull()
                ?: throw IOException("Malformed redirect")
            val nextHost = runCatching { URI(resolved).host?.lowercase(Locale.ROOT) }.getOrNull()
            if (nextHost == null || nextHost !in AllowedTtmlHosts) {
                throw IOException("Redirect host not allowlisted")
            }
            currentUrl = resolved
            hops++
            continue
        }
        return reply
    }
}

private suspend fun requestTtmlSingleHop(
    urlString: String,
    maxBytes: Int,
): Pair<TtmlHttpReply, String?> = suspendCancellableCoroutine { continuation ->
    val active = AtomicReference<HttpsURLConnection?>()
    val task = ttmlPool.submit {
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
            conn.setRequestProperty("User-Agent", "PrismFlow/0.2 (Android)")
            conn.setRequestProperty("Accept", "application/json, application/xml, text/xml, text/plain;q=0.9")
            val status = conn.responseCode
            val retryAfter = conn.getHeaderField("Retry-After")
            val location = conn.getHeaderField("Location")
            if (status != 200) {
                if (continuation.isActive) continuation.resume(TtmlHttpReply(status, "", retryAfter) to location)
                return@submit
            }
            if (conn.contentLength > maxBytes) throw IOException("TTML payload exceeds size limit")
            val body = conn.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(16_384)
                val started = System.nanoTime()
                while (continuation.isActive) {
                    val count = input.read(buf)
                    if (count < 0) break
                    if (out.size() + count > maxBytes) throw IOException("TTML payload exceeds limit")
                    if (System.nanoTime() - started > 8_000_000_000L) throw SocketTimeoutException()
                    out.write(buf, 0, count)
                }
                if (!continuation.isActive) return@use ""
                out.toByteArray().decodeToString(throwOnInvalidSequence = false)
            }
            if (continuation.isActive) continuation.resume(TtmlHttpReply(status, body, retryAfter) to null)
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
        if (opened != null) ttmlCloser.execute { runCatching { opened.disconnect() } }
    }
}

internal fun ttmlNormalizedKey(value: String): String =
    canonical(stripTitleBracketsAndSuffixes(value).ifBlank { value }).filter { it.isLetterOrDigit() }

/**
 * Shared LRU iTunes Search (`hk -> tw -> us`, never `country=cn`) supplying public `appleMusicId`
 * to AMLL Static jsDelivr, LunaBeat TTML Hub, and Zennmn `am-lyrics`.
 */
internal class ItunesAppleMusicIdLookup(
    private val transport: suspend (String) -> TtmlHttpReply = { requestTtmlText(it, 512 * 1024) },
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
) {
    private val cache = object : LinkedHashMap<String, String>(128, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?): Boolean = size > 128
    }
    private val inFlight = ConcurrentHashMap<String, Deferred<String?>>()

    fun clear() {
        synchronized(cache) { cache.clear() }
        cooldown.clear()
    }

    suspend fun findAppleMusicId(key: OnlineLyricKey): String? {
        val cacheKey = "${ttmlNormalizedKey(key.title)}|${key.artist?.let(::ttmlNormalizedKey).orEmpty()}|${key.durationSeconds?.toInt() ?: 0}"
        if (cacheKey.startsWith("|")) return null
        synchronized(cache) {
            val existing = cache[cacheKey]
            if (existing != null) return existing.takeIf(String::isNotEmpty)
        }
        inFlight[cacheKey]?.let { running ->
            val awaited = try {
                running.await()
            } catch (_: CancellationException) {
                currentCoroutineContext().ensureActive()
                null
            } catch (_: Exception) {
                null
            }
            if (awaited != null) return awaited
        }
        return coroutineScope {
            val deferred = async(Dispatchers.IO) { resolveUncached(key, cacheKey) }
            inFlight[cacheKey] = deferred
            try {
                deferred.await()
            } finally {
                inFlight.remove(cacheKey, deferred)
            }
        }
    }

    private suspend fun resolveUncached(key: OnlineLyricKey, cacheKey: String): String? {
        if (cooldown.isDegraded("itunes.apple.com")) return null
        val term = listOfNotNull(
            stripTitleBracketsAndSuffixes(key.title).ifBlank { key.title },
            key.artist?.let(::primaryArtistHint),
        ).joinToString(" ").trim().take(120)
        if (term.isEmpty()) return null
        val encoded = URLEncoder.encode(term, "UTF-8")
        for (country in listOf("hk", "tw", "us")) {
            currentCoroutineContext().ensureActive()
            if (cooldown.isDegraded("itunes.apple.com")) return null
            val url = "https://itunes.apple.com/search?term=$encoded&media=music&entity=song&limit=10&country=$country"
            val reply = try {
                transport(url)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                cooldown.recordTransportFailure("itunes.apple.com")
                return null
            }
            if (reply.status == 429 || reply.status >= 500) {
                cooldown.recordTransportFailure("itunes.apple.com")
                return null
            }
            if (reply.status != 200 || reply.body.isBlank()) continue
            cooldown.recordSuccess("itunes.apple.com")
            val matched = pickBestItunesTrackId(reply.body, key)
            if (matched != null) {
                synchronized(cache) { cache[cacheKey] = matched }
                return matched
            }
        }
        synchronized(cache) { cache[cacheKey] = "" }
        return null
    }

    companion object {
        val shared by lazy { ItunesAppleMusicIdLookup() }
    }
}

internal fun pickBestItunesTrackId(body: String, key: OnlineLyricKey): String? {
    val root = runCatching { JSONObject(body.trimStart('\uFEFF')) }.getOrNull() ?: return null
    val rows = root.optJSONArray("results") ?: return null
    val targetTitle = ttmlNormalizedKey(key.title)
    if (targetTitle.isEmpty()) return null
    var bestId: String? = null
    var bestScore = -1
    for (i in 0 until minOf(rows.length(), 20)) {
        val row = rows.optJSONObject(i) ?: continue
        val trackId = row.optIdString("trackId").takeIf { it.isNotEmpty() && it.all(Char::isDigit) } ?: continue
        val trackName = row.optNonNullString("trackName")
        val artistName = row.optNonNullString("artistName")
        val collectionName = row.optNonNullString("collectionName")
        val candTitle = ttmlNormalizedKey(trackName)
        if (candTitle.isEmpty()) continue
        val titleScore = when {
            canonical(trackName) == canonical(key.title) -> 40
            candTitle == targetTitle -> 32
            else -> continue
        }
        if (!isCoverOrTributeNoise(key.title, key.album.orEmpty()) &&
            isCoverOrTributeNoise(trackName, collectionName, artistName)
        ) continue
        val artistScore = if (key.artist != null) {
            if (!sameArtistEntity(key.artist, artistName)) continue
            25
        } else 0
        val trackTimeMs = row.optLong("trackTimeMillis", 0L)
        val durationScore = if (key.durationSeconds != null && trackTimeMs > 0L) {
            val delta = abs(key.durationSeconds - trackTimeMs / 1000.0)
            when {
                delta <= 2.5 -> 20
                delta <= 6.0 -> 12
                delta <= 12.0 -> 4
                else -> continue
            }
        } else 0
        val total = titleScore + artistScore + durationScore
        if (total > bestScore) {
            bestScore = total
            bestId = trackId
        }
    }
    return bestId
}

internal data class TtmlHubEntry(
    val path: String,
    val title: String,
    val artist: String,
    val appleMusicId: String? = null,
    val durationSeconds: Double? = null,
)

internal class TtmlHubIndex(
    val entries: List<TtmlHubEntry>,
) {
    private val byAppleId: Map<String, TtmlHubEntry> = entries
        .filter { !it.appleMusicId.isNullOrBlank() }
        .associateBy { it.appleMusicId!! }

    private val byNormTitle: Map<String, List<TtmlHubEntry>> = entries
        .mapNotNull { entry ->
            val key = ttmlNormalizedKey(entry.title)
            if (key.isEmpty()) null else key to entry
        }
        .groupBy({ it.first }, { it.second })

    fun findMatch(key: OnlineLyricKey, appleMusicId: String? = null): TtmlHubEntry? {
        if (!appleMusicId.isNullOrBlank()) {
            byAppleId[appleMusicId]?.let { return it }
        }
        val normTitle = ttmlNormalizedKey(key.title)
        if (normTitle.isEmpty()) return null
        val candidates = byNormTitle[normTitle].orEmpty()
        if (candidates.isEmpty()) return null
        val matched = candidates.filter { entry ->
            if (!isCoverOrTributeNoise(key.title, key.album.orEmpty()) &&
                isCoverOrTributeNoise(entry.title, "", entry.artist)
            ) return@filter false
            val artistOk = key.artist == null || entry.artist.isBlank() || sameArtistEntity(key.artist, entry.artist)
            if (!artistOk) return@filter false
            val expectedSec = key.durationSeconds
            val actualSec = entry.durationSeconds
            if (expectedSec != null && actualSec != null && abs(expectedSec - actualSec) > 12.0) return@filter false
            true
        }
        if (matched.isEmpty()) return null
        return matched.maxByOrNull { entry ->
            var score = 0
            if (canonical(entry.title) == canonical(key.title)) score += 20
            if (key.artist != null && entry.artist.isNotBlank() && sameArtistEntity(key.artist, entry.artist)) score += 20
            if (key.durationSeconds != null && entry.durationSeconds != null) {
                val delta = abs(key.durationSeconds - entry.durationSeconds)
                if (delta <= 3.0) score += 15 else if (delta <= 8.0) score += 8
            }
            score
        }
    }
}

internal fun parseTtmlHubIndex(rawJson: String): TtmlHubIndex {
    val trimmed = rawJson.trimStart('\uFEFF').trim()
    val entries = ArrayList<TtmlHubEntry>()
    fun isSafeRelativeOrAllowedPath(rawPath: String): Boolean {
        if (rawPath.startsWith("https://", ignoreCase = true)) {
            val host = runCatching { URI(rawPath).host?.lowercase(Locale.ROOT) }.getOrNull()
            return host != null && host in AllowedTtmlHosts
        }
        val segments = rawPath.trimStart('/').split('/').filter(String::isNotEmpty)
        return segments.isNotEmpty() && segments.none { it == "." || it == ".." || '\\' in it }
    }
    fun parseObjectEntry(obj: JSONObject, fallbackPath: String? = null) {
        val path = listOf("path", "file", "ttml", "url", "rawPath", "lyricPath")
            .firstNotNullOfOrNull { field -> obj.optNonNullString(field).takeIf(String::isNotBlank) }
            ?: fallbackPath
            ?: return
        if (!isSafeRelativeOrAllowedPath(path)) return
        val title = listOf("title", "name", "musicName", "trackName", "songName")
            .firstNotNullOfOrNull { field -> obj.optNonNullString(field).takeIf(String::isNotBlank) }
            ?: path.substringAfterLast('/').removeSuffix(".ttml").substringAfter(" - ")
        val artist = listOf("artist", "artistName", "singer")
            .firstNotNullOfOrNull { field -> obj.optNonNullString(field).takeIf(String::isNotBlank) }
            ?: obj.optJSONArray("artists")?.let { arr ->
                (0 until minOf(arr.length(), 8)).mapNotNull { i ->
                    arr.optNonNullString(i).takeIf(String::isNotBlank)
                }.joinToString(", ")
            }
            ?: path.substringAfterLast('/').removeSuffix(".ttml").substringBefore(" - ", "")
        val appleId = listOf("appleMusicId", "apple_music_id", "appleId", "amId", "id")
            .firstNotNullOfOrNull { field ->
                obj.optIdString(field).takeIf { it.isNotEmpty() && it.all(Char::isDigit) }
            }
        val durationSec = obj.optDouble("duration", Double.NaN).takeIf { it.isFinite() && it > 0.0 }
            ?.let { if (it > 3600.0) it / 1000.0 else it }
            ?: obj.optLong("durationMs", 0L).takeIf { it > 0L }?.div(1000.0)
        entries += TtmlHubEntry(path = path.trimStart('/'), title = title, artist = artist, appleMusicId = appleId, durationSeconds = durationSec)
    }
    if (trimmed.startsWith('[')) {
        val arr = runCatching { JSONArray(trimmed) }.getOrNull() ?: return TtmlHubIndex(emptyList())
        for (i in 0 until arr.length()) {
            val item = arr.opt(i)
            when (item) {
                is JSONObject -> parseObjectEntry(item)
                is String -> if (item.endsWith(".ttml", ignoreCase = true)) {
                    val stem = item.substringAfterLast('/').removeSuffix(".ttml")
                    val parts = stem.split(" - ", limit = 2)
                    val artist = if (parts.size == 2) parts[0] else ""
                    val title = if (parts.size == 2) parts[1] else stem
                    val appleId = stem.takeIf { it.all(Char::isDigit) }
                    entries += TtmlHubEntry(item.trimStart('/'), title, artist, appleId)
                }
            }
        }
    } else if (trimmed.startsWith('{')) {
        val root = runCatching { JSONObject(trimmed) }.getOrNull() ?: return TtmlHubIndex(emptyList())
        val arrayField = listOf("songs", "items", "tracks", "lyrics", "files", "data")
            .firstNotNullOfOrNull { root.optJSONArray(it) }
        if (arrayField != null) {
            for (i in 0 until arrayField.length()) {
                val item = arrayField.opt(i)
                when (item) {
                    is JSONObject -> parseObjectEntry(item)
                    is String -> if (item.endsWith(".ttml", ignoreCase = true)) {
                        val stem = item.substringAfterLast('/').removeSuffix(".ttml")
                        val parts = stem.split(" - ", limit = 2)
                        val artist = if (parts.size == 2) parts[0] else ""
                        val title = if (parts.size == 2) parts[1] else stem
                        entries += TtmlHubEntry(item.trimStart('/'), title, artist, stem.takeIf { it.all(Char::isDigit) })
                    }
                }
            }
        } else {
            val keys = root.keys()
            while (keys.hasNext()) {
                val mapKey = keys.next()
                val value = root.opt(mapKey)
                when (value) {
                    is JSONObject -> parseObjectEntry(value, fallbackPath = mapKey.takeIf { it.endsWith(".ttml", true) })
                    is String -> if (value.endsWith(".ttml", ignoreCase = true)) {
                        val appleId = mapKey.takeIf { it.all(Char::isDigit) }
                        val stem = value.substringAfterLast('/').removeSuffix(".ttml")
                        val parts = stem.split(" - ", limit = 2)
                        entries += TtmlHubEntry(
                            path = value.trimStart('/'),
                            title = if (parts.size == 2) parts[1] else stem,
                            artist = if (parts.size == 2) parts[0] else "",
                            appleMusicId = appleId,
                        )
                    }
                }
            }
        }
    }
    return TtmlHubIndex(entries)
}

private fun encodeRelativePathSegments(path: String): String? {
    val segments = path.trimStart('/').split('/').filter(String::isNotEmpty)
    if (segments.isEmpty() || segments.any { it == "." || it == ".." || '\\' in it }) return null
    return segments.joinToString("/") { segment ->
        URLEncoder.encode(segment, "UTF-8").replace("+", "%20")
    }
}

private suspend fun readDiskIndexCache(cacheDir: File?, fileName: String, clockMs: () -> Long): String? =
    withContext(Dispatchers.IO) {
        val dir = cacheDir ?: return@withContext null
        val target = File(dir, fileName)
        if (!target.isFile) return@withContext null
        val length = target.length()
        if (length <= 0L || length > IndexMaxBytes) return@withContext null
        if (clockMs() - target.lastModified() > IndexMaxAgeMs) return@withContext null
        runCatching { target.readText(Charsets.UTF_8) }.getOrNull()
    }

private suspend fun writeDiskIndexCache(cacheDir: File?, fileName: String, body: String) =
    withContext(Dispatchers.IO) {
        val dir = cacheDir ?: return@withContext
        val bytes = body.toByteArray(Charsets.UTF_8)
        if (bytes.isEmpty() || bytes.size > IndexMaxBytes) return@withContext
        runCatching {
            if (!dir.exists()) dir.mkdirs()
            val tmp = File(dir, "$fileName.tmp.${System.nanoTime()}")
            val target = File(dir, fileName)
            tmp.writeBytes(bytes)
            if (!tmp.renameTo(target)) {
                target.writeBytes(bytes)
                tmp.delete()
            }
        }
    }

private fun ttmlResultFromXml(
    xml: String,
    key: OnlineLyricKey,
    credit: OnlineLyricCredit,
): OnlineLyricResult {
    val parsed = parseAmllTtml(xml) ?: return OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
    val expectedMs = key.durationSeconds?.times(1000.0)?.toLong()
    if (expectedMs != null && parsed.lines.last().startMs > expectedMs + 15_000L) {
        return OnlineLyricResult.Unavailable(OnlineLyricIssue.MISMATCH)
    }
    return OnlineLyricResult.Found(parsed.lines, credit = credit)
}

/**
 * Tier-1 Word-Synced TTML: LunaBeat TTML Hub (`2755337087.github.io/ttml-hub`) with 7-day disk index cache
 * and 180s host cooldown.
 */
internal class LunaBeatTtmlLyrics(
    private val cacheDirProvider: () -> File? = { null },
    private val transport: suspend (String, Int) -> TtmlHttpReply = ::requestTtmlText,
    private val appleIdLookup: ItunesAppleMusicIdLookup = ItunesAppleMusicIdLookup.shared,
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    @Volatile
    private var memoryIndex: Pair<Long, Pair<String, TtmlHubIndex>>? = null
    private val indexLoadInFlight = AtomicReference<Deferred<Pair<String, TtmlHubIndex>?>?>(null)

    fun clear() {
        memoryIndex = null
        cooldown.clear()
    }

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = withContext(Dispatchers.IO) {
        if (cooldown.isDegraded(LUNABEAT_HOST)) return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        val loaded = loadIndex() ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val (baseUrl, index) = loaded
        val appleId = appleIdLookup.findAppleMusicId(key)
        val match = index.findMatch(key, appleId)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val ttmlUrl = if (match.path.startsWith("https://", ignoreCase = true)) {
            val host = runCatching { URI(match.path).host?.lowercase(Locale.ROOT) }.getOrNull()
            if (host == null || host !in AllowedTtmlHosts) {
                return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
            }
            match.path
        } else {
            val encoded = encodeRelativePathSegments(match.path)
                ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
            "${baseUrl.trimEnd('/')}/$encoded"
        }
        val reply = try {
            transport(ttmlUrl, TtmlMaxBytes)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: SocketTimeoutException) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
        } catch (_: IOException) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
        }
        when (reply.status) {
            200 -> {
                cooldown.recordSuccess(LUNABEAT_HOST)
                ttmlResultFromXml(
                    reply.body,
                    key,
                    OnlineLyricCredit(
                        sourceUrl = "https://2755337087.github.io/ttml-hub/",
                        contributor = "LunaBeat TTML Hub",
                        contributorUrl = "https://2755337087.github.io/ttml-hub/",
                        sourceName = "LunaBeat",
                    ),
                )
            }
            404 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
            429 -> OnlineLyricResult.Unavailable(OnlineLyricIssue.THROTTLED)
            else -> OnlineLyricResult.Unavailable(OnlineLyricIssue.PROVIDER)
        }
    }

    private suspend fun loadIndex(): Pair<String, TtmlHubIndex>? {
        val now = clockMs()
        memoryIndex?.takeIf { now - it.first < IndexMaxAgeMs }?.let { return it.second }
        indexLoadInFlight.get()?.let { running ->
            val awaited = try {
                running.await()
            } catch (_: CancellationException) {
                currentCoroutineContext().ensureActive()
                null
            } catch (_: Exception) {
                null
            }
            if (awaited != null) return awaited
        }
        return coroutineScope {
            val job = async(Dispatchers.IO) { fetchOrLoadIndex() }
            if (indexLoadInFlight.compareAndSet(null, job)) {
                try {
                    job.await()
                } finally {
                    indexLoadInFlight.compareAndSet(job, null)
                }
            } else {
                job.cancel()
                indexLoadInFlight.get()?.let { existing ->
                    try {
                        existing.await()
                    } catch (_: CancellationException) {
                        currentCoroutineContext().ensureActive()
                        null
                    } catch (_: Exception) {
                        null
                    }
                }
            }
        }
    }

    private suspend fun fetchOrLoadIndex(): Pair<String, TtmlHubIndex>? {
        val dir = cacheDirProvider()
        readDiskIndexCache(dir, "lunabeat-songs.json", clockMs)?.let { cached ->
            val parsed = parseTtmlHubIndex(cached)
            if (parsed.entries.isNotEmpty()) {
                val pair = LUNABEAT_BASE to parsed
                memoryIndex = clockMs() to pair
                return pair
            }
        }
        if (cooldown.isDegraded(LUNABEAT_HOST)) return null
        var indexUrl = "$LUNABEAT_BASE/api/v1/lunabeat-songs.json"
        var contentBase = LUNABEAT_BASE
        val manifestReply = try {
            transport("$LUNABEAT_BASE/api/v1/manifest.json", 512 * 1024)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return null
        }
        if (manifestReply.status == 200 && manifestReply.body.isNotBlank()) {
            cooldown.recordSuccess(LUNABEAT_HOST)
            val manifest = runCatching { JSONObject(manifestReply.body.trimStart('\uFEFF')) }.getOrNull()
            if (manifest != null) {
                val baseOverride = manifest.optNonNullString("baseUrl").ifBlank { manifest.optNonNullString("base") }
                if (baseOverride.startsWith("https://$LUNABEAT_HOST", ignoreCase = true)) {
                    contentBase = baseOverride.trimEnd('/')
                }
                val songsPath = manifest.optNonNullString("songsUrl")
                    .ifBlank { manifest.optNonNullString("index") }
                    .ifBlank { manifest.optNonNullString("songs") }
                if (songsPath.isNotBlank()) {
                    if (songsPath.startsWith("https://", ignoreCase = true)) {
                        val host = runCatching { URI(songsPath).host?.lowercase(Locale.ROOT) }.getOrNull()
                        if (host != null && host in AllowedTtmlHosts) indexUrl = songsPath
                    } else {
                        encodeRelativePathSegments(songsPath)?.let { encoded ->
                            indexUrl = "$contentBase/$encoded"
                        }
                    }
                }
            }
        }
        val indexReply = try {
            transport(indexUrl, IndexMaxBytes)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            cooldown.recordTransportFailure(LUNABEAT_HOST)
            return null
        }
        if (indexReply.status != 200 || indexReply.body.isBlank()) return null
        cooldown.recordSuccess(LUNABEAT_HOST)
        val parsed = parseTtmlHubIndex(indexReply.body)
        if (parsed.entries.isEmpty()) return null
        writeDiskIndexCache(dir, "lunabeat-songs.json", indexReply.body)
        val pair = contentBase to parsed
        memoryIndex = clockMs() to pair
        return pair
    }

    companion object {
        private const val LUNABEAT_HOST = "2755337087.github.io"
        private const val LUNABEAT_BASE = "https://2755337087.github.io/ttml-hub"
        @Volatile private var cacheDir: File? = null
        fun configureCacheDir(context: Context) {
            cacheDir = File(context.applicationContext.cacheDir, IndexCacheDirName)
        }
        val shared by lazy { LunaBeatTtmlLyrics(cacheDirProvider = { cacheDir }) }
    }
}

/**
 * Tier-1 Word-Synced TTML: Zennmn `am-lyrics` multi-mirror hub (`fastly.jsdelivr.net`,
 * `cdn.jsdelivr.net`, `raw.githubusercontent.com`) with 7-day disk index cache & 180s per-host cooldown.
 */
internal class ZennmnTtmlLyrics(
    private val cacheDirProvider: () -> File? = { null },
    private val transport: suspend (String, Int) -> TtmlHttpReply = ::requestTtmlText,
    private val appleIdLookup: ItunesAppleMusicIdLookup = ItunesAppleMusicIdLookup.shared,
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    @Volatile
    private var memoryIndex: Pair<Long, TtmlHubIndex>? = null
    private val indexLoadInFlight = AtomicReference<Deferred<TtmlHubIndex?>?>(null)

    fun clear() {
        memoryIndex = null
        cooldown.clear()
    }

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = withContext(Dispatchers.IO) {
        val index = loadIndex() ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val appleId = appleIdLookup.findAppleMusicId(key)
        val match = index.findMatch(key, appleId)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val encodedPath = encodeRelativePathSegments(match.path)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.INVALID_RESPONSE)
        var lastIssue: OnlineLyricIssue = OnlineLyricIssue.NOT_FOUND
        for ((host, base) in MIRRORS) {
            currentCoroutineContext().ensureActive()
            if (cooldown.isDegraded(host)) {
                lastIssue = OnlineLyricIssue.TIMEOUT
                continue
            }
            val url = "$base/$encodedPath"
            val reply = try {
                transport(url, TtmlMaxBytes)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SocketTimeoutException) {
                cooldown.recordTransportFailure(host)
                lastIssue = OnlineLyricIssue.TIMEOUT
                continue
            } catch (_: IOException) {
                cooldown.recordTransportFailure(host)
                lastIssue = OnlineLyricIssue.NETWORK
                continue
            }
            when (reply.status) {
                200 -> {
                    cooldown.recordSuccess(host)
                    return@withContext ttmlResultFromXml(
                        reply.body,
                        key,
                        OnlineLyricCredit(
                            sourceUrl = "https://github.com/Zennmn/am-lyrics",
                            contributor = "Zennmn am-lyrics",
                            contributorUrl = "https://github.com/Zennmn/am-lyrics",
                            sourceName = "Zennmn",
                        ),
                    )
                }
                404 -> return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
                429 -> lastIssue = OnlineLyricIssue.THROTTLED
                else -> lastIssue = OnlineLyricIssue.PROVIDER
            }
        }
        OnlineLyricResult.Unavailable(lastIssue)
    }

    private suspend fun loadIndex(): TtmlHubIndex? {
        val now = clockMs()
        memoryIndex?.takeIf { now - it.first < IndexMaxAgeMs }?.let { return it.second }
        indexLoadInFlight.get()?.let { running ->
            val awaited = try {
                running.await()
            } catch (_: CancellationException) {
                currentCoroutineContext().ensureActive()
                null
            } catch (_: Exception) {
                null
            }
            if (awaited != null) return awaited
        }
        return coroutineScope {
            val job = async(Dispatchers.IO) { fetchOrLoadIndex() }
            if (indexLoadInFlight.compareAndSet(null, job)) {
                try {
                    job.await()
                } finally {
                    indexLoadInFlight.compareAndSet(job, null)
                }
            } else {
                job.cancel()
                indexLoadInFlight.get()?.let { existing ->
                    try {
                        existing.await()
                    } catch (_: CancellationException) {
                        currentCoroutineContext().ensureActive()
                        null
                    } catch (_: Exception) {
                        null
                    }
                }
            }
        }
    }

    private suspend fun fetchOrLoadIndex(): TtmlHubIndex? {
        val dir = cacheDirProvider()
        readDiskIndexCache(dir, "zennmn-index.json", clockMs)?.let { cached ->
            val parsed = parseTtmlHubIndex(cached)
            if (parsed.entries.isNotEmpty()) {
                memoryIndex = clockMs() to parsed
                return parsed
            }
        }
        for ((host, base) in MIRRORS) {
            currentCoroutineContext().ensureActive()
            if (cooldown.isDegraded(host)) continue
            val reply = try {
                transport("$base/index.json", IndexMaxBytes)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                cooldown.recordTransportFailure(host)
                continue
            }
            if (reply.status == 200 && reply.body.isNotBlank()) {
                cooldown.recordSuccess(host)
                val parsed = parseTtmlHubIndex(reply.body)
                if (parsed.entries.isNotEmpty()) {
                    writeDiskIndexCache(dir, "zennmn-index.json", reply.body)
                    memoryIndex = clockMs() to parsed
                    return parsed
                }
            }
        }
        return null
    }

    companion object {
        private val MIRRORS = listOf(
            "fastly.jsdelivr.net" to "https://fastly.jsdelivr.net/gh/Zennmn/am-lyrics@main",
            "cdn.jsdelivr.net" to "https://cdn.jsdelivr.net/gh/Zennmn/am-lyrics@main",
            "raw.githubusercontent.com" to "https://raw.githubusercontent.com/Zennmn/am-lyrics/main",
        )
        @Volatile private var cacheDir: File? = null
        fun configureCacheDir(context: Context) {
            cacheDir = File(context.applicationContext.cacheDir, IndexCacheDirName)
        }
        val shared by lazy { ZennmnTtmlLyrics(cacheDirProvider = { cacheDir }) }
    }
}

/**
 * Tier-1 Word-Synced TTML: AMLL Static jsDelivr mirrors (`amll-dev/amll-ttml-db` + `Steve-xmh` fallback)
 * keyed by `appleMusicId` from [ItunesAppleMusicIdLookup]. HTTP 404 never trips the 180s host cooldown.
 */
internal class AmllStaticTtmlLyrics(
    private val transport: suspend (String, Int) -> TtmlHttpReply = ::requestTtmlText,
    private val appleIdLookup: ItunesAppleMusicIdLookup = ItunesAppleMusicIdLookup.shared,
    private val cooldown: HostCooldownGuard = HostCooldownGuard(),
) {
    fun clear() = cooldown.clear()

    suspend fun get(key: OnlineLyricKey): OnlineLyricResult = withContext(Dispatchers.IO) {
        val appleId = appleIdLookup.findAppleMusicId(key)
            ?: return@withContext OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
        val repoAttempts = listOf(
            "amll-dev" to listOf(
                "fastly.jsdelivr.net" to "https://fastly.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/am-lyrics/$appleId.ttml",
                "cdn.jsdelivr.net" to "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/am-lyrics/$appleId.ttml",
            ),
            "steve-xmh" to listOf(
                "fastly.jsdelivr.net" to "https://fastly.jsdelivr.net/gh/Steve-xmh/amll-ttml-db@main/am-lyrics/$appleId.ttml",
            ),
        )
        var lastIssue: OnlineLyricIssue = OnlineLyricIssue.NOT_FOUND
        for ((_, mirrors) in repoAttempts) {
            for ((host, url) in mirrors) {
                currentCoroutineContext().ensureActive()
                if (cooldown.isDegraded(host)) {
                    lastIssue = OnlineLyricIssue.TIMEOUT
                    continue
                }
                val reply = try {
                    transport(url, TtmlMaxBytes)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: SocketTimeoutException) {
                    cooldown.recordTransportFailure(host)
                    lastIssue = OnlineLyricIssue.TIMEOUT
                    continue
                } catch (_: IOException) {
                    cooldown.recordTransportFailure(host)
                    lastIssue = OnlineLyricIssue.NETWORK
                    continue
                }
                when (reply.status) {
                    200 -> {
                        cooldown.recordSuccess(host)
                        return@withContext ttmlResultFromXml(
                            reply.body,
                            key,
                            OnlineLyricCredit(
                                sourceUrl = "https://github.com/amll-dev/amll-ttml-db",
                                contributor = "AMLL",
                                contributorUrl = "https://github.com/amll-dev/amll-ttml-db/graphs/contributors",
                                sourceName = "AMLL",
                            ),
                        )
                    }
                    404 -> {
                        // Never trip cooldown on 404; skip sibling CDN mirror for same repo+ID.
                        cooldown.recordSuccess(host)
                        lastIssue = OnlineLyricIssue.NOT_FOUND
                        break
                    }
                    429 -> lastIssue = OnlineLyricIssue.THROTTLED
                    else -> lastIssue = OnlineLyricIssue.PROVIDER
                }
            }
        }
        OnlineLyricResult.Unavailable(lastIssue)
    }

    companion object {
        val shared by lazy { AmllStaticTtmlLyrics() }
    }
}
