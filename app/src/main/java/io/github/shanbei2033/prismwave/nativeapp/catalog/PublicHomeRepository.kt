package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.util.AtomicFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import io.github.shanbei2033.prismwave.nativeapp.canAttemptOnlineLookups
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.URI
import java.net.URL
import java.net.SocketTimeoutException
import javax.net.ssl.SSLException
import javax.net.ssl.HttpsURLConnection

data class PublicHomeSection(val id: String, val title: String, val subtitle: String, val tracks: List<CatalogTrack>)
data class PublicHomeAlbum(val id: String, val title: String, val artist: String, val coverUri: String?)
data class PublicHomeFeed(
    val editionDate: String,
    val trending: PublicHomeSection?,
    val channels: List<PublicHomeSection>,
    val explore: List<PublicHomeSection>,
    val albums: List<PublicHomeAlbum>
)
enum class PublicHomeIssue { TIMEOUT, HTTP, TLS, NETWORK, FORMAT, SCHEMA, SIZE }
sealed interface PublicHomeResult {
    data class Loaded(val data: PublicHomeFeed, val fromCache: Boolean, val issue: PublicHomeIssue? = null) : PublicHomeResult
    data object Offline : PublicHomeResult
    data class Unavailable(val issue: PublicHomeIssue) : PublicHomeResult
}

internal class HomeFeedFailure(val reason: PublicHomeIssue) : IOException()
internal fun classifyPublicHomeIssue(error: Exception) = when (error) {
    is HomeFeedFailure -> error.reason
    is SocketTimeoutException -> PublicHomeIssue.TIMEOUT
    is SSLException -> PublicHomeIssue.TLS
    is org.json.JSONException, is java.nio.charset.CharacterCodingException -> PublicHomeIssue.FORMAT
    else -> PublicHomeIssue.NETWORK
}

class PublicHomeRepository(context: Context) {
    private val app = context.applicationContext
    private val cache = AtomicFile(File(app.filesDir, "public-home-v1.json"))

    suspend fun load(language: String = "zh-Hans", @Suppress("UNUSED_PARAMETER") explicitlyRetried: Boolean = false): PublicHomeResult = withContext(Dispatchers.IO) {
        val monitor = app.getSystemService(ConnectivityManager::class.java)
        val caps = monitor?.activeNetwork?.let { monitor.getNetworkCapabilities(it) }
        if (caps == null || !canAttemptOnlineLookups(
                hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET),
                captivePortal = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL),
            )) {
            return@withContext PublicHomeResult.Offline
        }
        try {
            val (fresh, parsed) = firstOfficialFeed(language)
            // Empty but valid upstream data is not a transport failure or a reason to erase better cache.
            if (parsed.trending == null && parsed.channels.isEmpty() && parsed.explore.isEmpty()) {
                val cached = readCache(language)
                if (cached?.trending != null) return@withContext PublicHomeResult.Loaded(cached, true)
                return@withContext PublicHomeResult.Loaded(parsed, false)
            }
            // Preserve the last valid chart when only this section is temporarily empty; fresh
            // channel/album metadata still wins. The cached chart retains its published subtitle.
            if (parsed.trending == null) {
                val cached = readCache(language)
                if (cached?.trending != null) return@withContext PublicHomeResult.Loaded(
                    parsed.copy(trending = cached.trending), true)
            }
            synchronized(CacheGate) {
                runCatching {
                    val stream = cache.startWrite()
                    try {
                        stream.write(fresh)
                        cache.finishWrite(stream)
                    } catch (error: Exception) {
                        cache.failWrite(stream)
                        throw error
                    }
                }
            }
            PublicHomeResult.Loaded(parsed, false)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            val issue = classifyPublicHomeIssue(error)
            readCache(language)?.let { PublicHomeResult.Loaded(it, true, issue) } ?: PublicHomeResult.Unavailable(issue)
        }
    }

    private fun readCache(language: String): PublicHomeFeed? = synchronized(CacheGate) {
        runCatching {
            if (cache.baseFile.length() > MAX_BYTES) error("Cache exceeds limit")
            parsePublicHome(cache.readFully().decodeToString(throwOnInvalidSequence = true), language)
        }.getOrNull()
    }

    private suspend fun firstOfficialFeed(language: String): Pair<ByteArray, PublicHomeFeed> =
        raceOfficialHomeFeeds(language = language)

    companion object {
        private val CacheGate = Any()
        const val CDN_FEED = "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/home/latest_home.json"
        const val FASTLY_CDN_FEED = "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/home/latest_home.json"
        const val FEED = "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/home/latest_home.json"
        const val API_FEED = "https://api.github.com/repos/shanbei2033/prismwave-hits/contents/home/latest_home.json?ref=main"
        internal val MIRROR_FEEDS: List<String> = listOf(CDN_FEED, FASTLY_CDN_FEED, FEED, API_FEED)
        internal const val MIRROR_STAGGER_MS = 650L
        internal const val OVERALL_TIMEOUT_MS = 12_000L
        const val MAX_BYTES = 2 * 1024 * 1024
    }
}

internal suspend fun raceOfficialHomeFeeds(
    language: String,
    urls: List<String> = PublicHomeRepository.MIRROR_FEEDS,
    staggerMs: Long = PublicHomeRepository.MIRROR_STAGGER_MS,
    overallTimeoutMs: Long = PublicHomeRepository.OVERALL_TIMEOUT_MS,
    fetcher: suspend (String) -> ByteArray = ::requestOfficialFeed,
): Pair<ByteArray, PublicHomeFeed> = coroutineScope {
    if (urls.isEmpty()) throw HomeFeedFailure(PublicHomeIssue.NETWORK)
    val results = Channel<Result<Pair<ByteArray, PublicHomeFeed>>>(urls.size)
    val started = List(urls.size) { CompletableDeferred<Unit>() }
    val failed = List(urls.size) { CompletableDeferred<Unit>() }
    val requests = urls.mapIndexed { index, url ->
        launch {
            if (index > 0) {
                started[index - 1].await()
                if (staggerMs > 0L) {
                    withTimeoutOrNull(staggerMs) { failed[index - 1].await() }
                } else {
                    failed[index - 1].await()
                }
            }
            started[index].complete(Unit)
            try {
                val bytes = fetcher(url)
                if (bytes.size > PublicHomeRepository.MAX_BYTES) {
                    throw HomeFeedFailure(PublicHomeIssue.SIZE)
                }
                val text = bytes.decodeToString(throwOnInvalidSequence = true).trimStart('\uFEFF')
                results.send(Result.success(bytes to parsePublicHome(text, language)))
            } catch (cancelled: CancellationException) {
                failed[index].complete(Unit)
                throw cancelled
            } catch (error: Exception) {
                failed[index].complete(Unit)
                results.send(Result.failure(error))
            }
        }
    }
    try {
        withTimeoutOrNull(overallTimeoutMs) {
            var firstError: Throwable? = null
            repeat(urls.size) {
                val outcome = results.receive()
                val hit = outcome.getOrNull()
                if (hit != null) return@withTimeoutOrNull hit
                if (firstError == null) firstError = outcome.exceptionOrNull()
            }
            throw firstError ?: HomeFeedFailure(PublicHomeIssue.NETWORK)
        } ?: throw HomeFeedFailure(PublicHomeIssue.TIMEOUT)
    } finally {
        requests.forEach { it.cancel() }
        results.cancel()
    }
}

private val HomeRequests = Executors.newFixedThreadPool(6) { task ->
    Thread(task, "public-home-feed").apply { isDaemon = true }
}
private val HomeCloser = Executors.newSingleThreadExecutor { task ->
    Thread(task, "public-home-close").apply { isDaemon = true }
}

private suspend fun requestOfficialFeed(url: String): ByteArray = suspendCancellableCoroutine { continuation ->
    val active = AtomicReference<HttpsURLConnection?>(null)
    val future = HomeRequests.submit {
        var connection: HttpsURLConnection? = null
        try {
            if (!continuation.isActive) return@submit
            val conn = URL(url).openConnection() as HttpsURLConnection
            connection = conn
            active.set(conn)
            if (!continuation.isActive) return@submit
            conn.connectTimeout = 5000
            conn.readTimeout = 8000
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
            conn.setRequestProperty("Accept", if (url == PublicHomeRepository.API_FEED)
                "application/vnd.github.raw+json" else "application/json, text/plain;q=0.8")
            if (conn.responseCode != 200) throw HomeFeedFailure(PublicHomeIssue.HTTP)
            if (conn.contentLength > PublicHomeRepository.MAX_BYTES) throw HomeFeedFailure(PublicHomeIssue.SIZE)
            val bytes = conn.inputStream.use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (continuation.isActive) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (output.size() + count > PublicHomeRepository.MAX_BYTES) throw HomeFeedFailure(PublicHomeIssue.SIZE)
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            }
            if (continuation.isActive) continuation.resume(bytes)
        } catch (error: Exception) {
            if (continuation.isActive) continuation.resumeWithException(error)
        } finally {
            active.set(null)
            connection?.disconnect()
        }
    }
    continuation.invokeOnCancellation {
        future.cancel(true)
        val conn = active.getAndSet(null)
        if (conn != null) HomeCloser.execute { runCatching { conn.disconnect() } }
    }
}

internal fun parsePublicHome(raw: String, language: String): PublicHomeFeed {
    val root = JSONObject(raw)
    if (root.optInt("schemaVersion") !in 1..8) throw HomeFeedFailure(PublicHomeIssue.SCHEMA)
    if ((root.has("topPlaylist") && !root.isNull("topPlaylist") && root.optJSONObject("topPlaylist") == null) ||
        (root.has("sections") && !root.isNull("sections") && root.optJSONArray("sections") == null) ||
        (!root.has("topPlaylist") && !root.has("sections"))) throw HomeFeedFailure(PublicHomeIssue.FORMAT)
    fun text(value: JSONObject, key: String): String {
        val translated = value.optJSONObject(key)
        return if (translated == null) value.optNonNullString(key)
        else translated.optNonNullString(language).ifBlank { translated.optNonNullString("zh-Hans").ifBlank { translated.optNonNullString("en-US") } }
    }
    fun uri(value: String): URI? = runCatching { URI(value) }.getOrNull()?.takeIf {
        it.scheme == "https" && it.host != null && it.userInfo == null && it.port in intArrayOf(-1, 443)
    }
    fun section(obj: JSONObject, limit: Int = 30): PublicHomeSection {
        val records = obj.optJSONArray("tracks")
        val key = obj.optNonNullString("id")
        val tracks = (0 until (records?.length()?.coerceAtMost(limit) ?: 0)).mapNotNull { i ->
            val row = records?.optJSONObject(i) ?: return@mapNotNull null
            val title = row.optNonNullString("title").takeIf(String::isNotBlank) ?: return@mapNotNull null
            val provider = row.optNonNullString("audioProvider").takeIf { it.isNotBlank() }
            val trackId = row.optIdString("providerTrackId").takeIf { it.isNotBlank() }
            val playback = uri(row.optNonNullString("audioUrl"))?.takeIf {
                provider == "audius" && trackId?.matches(Regex("[A-Za-z0-9]{1,32}")) == true &&
                    it.host == "api.audius.co" && it.path == "/v1/tracks/$trackId/stream" && it.rawQuery == null
            }?.toString()
            CatalogTrack(if (trackId != null && provider != null) "$provider:$trackId" else "editorial:$key:$i",
                title, row.optNonNullString("artist"), row.optNonNullString("album"), row.optLong("durationMs").coerceAtLeast(0),
                uri(row.optNonNullString("coverUrl"))?.toString(), playback, provider, trackId, row.optNonNullString("isrc").takeIf { it.isNotBlank() })
        }
        PublicArtworkSeeds.rememberSection(key, tracks)
        return PublicHomeSection(key, text(obj, "title"), text(obj, "subtitle"), tracks.distinctBy(CatalogTrack::id))
    }
    val sections = root.optJSONArray("sections")
    val cards = (0 until (sections?.length()?.coerceAtMost(25) ?: 0)).mapNotNull { sections?.optJSONObject(it)?.let { section(it) } }
        .filter { it.tracks.isNotEmpty() }
    val trending = root.optJSONObject("topPlaylist")?.let { section(it, 100) }?.takeIf { it.tracks.isNotEmpty() }
    val albums = root.optJSONArray("albumRecommendations")
    val albumRows = (0 until (albums?.length()?.coerceAtMost(15) ?: 0)).mapNotNull { i ->
        val row = albums?.optJSONObject(i) ?: return@mapNotNull null
        val name = row.optNonNullString("title").ifBlank { row.optNonNullString("name") }.takeIf(String::isNotBlank) ?: return@mapNotNull null
        PublicHomeAlbum(row.optIdString("albumId").ifBlank { row.optIdString("id") }, name, row.optNonNullString("artist"), uri(row.optNonNullString("coverUrl"))?.toString())
    }
    return PublicHomeFeed(root.optNonNullString("editionDate"), trending, cards.filterNot { it.id.startsWith("style-") },
        cards.filter { it.id.startsWith("style-") }, albumRows)
}
