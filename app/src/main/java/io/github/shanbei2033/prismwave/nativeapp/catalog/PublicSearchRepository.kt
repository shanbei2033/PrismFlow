package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

enum class PublicSource { AUDIUS, NETEASE, QQ, GDSTUDIO }
enum class PublicSearchIssue { SIGN_IN_REQUIRED, ACCESS_DENIED, RATE_LIMITED, NETWORK_OR_PROTOCOL }
enum class PublicEntitlement { PUBLIC_STREAM_OFFERED, PROVIDER_AUTHORIZATION_REQUIRED }
data class PublicSearchItem(val track: CatalogTrack, val source: PublicSource, val entitlement: PublicEntitlement)
data class PublicSearchResult(val items: List<PublicSearchItem>, val failures: Map<PublicSource, PublicSearchIssue>)
data class PublicSearchResponse(val status: Int, val body: String, val retryAfter: String? = null)

class PublicSearchRepository(private val transport: suspend (String) -> PublicSearchResponse = ::requestPublicSearch) {
    /** Bind to collectLatest or cancel the previous UI job before calling for each edit. */
    suspend fun search(query: String, debounceMs: Long = 300): PublicSearchResult = coroutineScope {
        val text = query.trim().take(100)
        if (text.isEmpty()) return@coroutineScope PublicSearchResult(emptyList(), emptyMap())
        delay(debounceMs.coerceIn(0, 750))
        val encoded = URLEncoder.encode(text, Charsets.UTF_8.name())
        val jobs = PublicSource.entries.associateWith { source ->
            async {
                if (source == PublicSource.QQ) {
                    val endpoints = listOf(
                        "https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=15&format=json&new_json=1",
                        "https://shc.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=15&format=json&new_json=1",
                        "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=$encoded&format=json",
                    )
                    var lastResult = PublicSearchResult(emptyList(), mapOf(source to PublicSearchIssue.NETWORK_OR_PROTOCOL))
                    for (endpoint in endpoints) {
                        val attempt = try {
                            parsePublicSearch(source, transport(endpoint))
                        } catch (cancel: CancellationException) {
                            throw cancel
                        } catch (_: Exception) {
                            PublicSearchResult(emptyList(), mapOf(source to PublicSearchIssue.NETWORK_OR_PROTOCOL))
                        }
                        if (attempt.items.isNotEmpty()) return@async attempt
                        lastResult = attempt
                    }
                    return@async lastResult
                }
                val endpoint = when (source) {
                    PublicSource.AUDIUS -> "https://api.audius.co/v1/tracks/search?query=$encoded&limit=15&app_name=PrismWave"
                    PublicSource.NETEASE -> "https://music.163.com/api/cloudsearch/pc?s=$encoded&type=1&limit=15"
                    PublicSource.QQ -> ""
                    PublicSource.GDSTUDIO -> "${GdStudioApi.API_BASE}?types=search&source=netease&name=$encoded&count=12&pages=1"
                }
                try { parsePublicSearch(source, transport(endpoint)) }
                catch (cancel: CancellationException) { throw cancel }
                catch (_: Exception) { PublicSearchResult(emptyList(), mapOf(source to PublicSearchIssue.NETWORK_OR_PROTOCOL)) }
            }
        }
        val orderedSources = if (NetEaseSessionProvider.isVip()) {
            listOf(PublicSource.NETEASE, PublicSource.GDSTUDIO, PublicSource.QQ, PublicSource.AUDIUS)
        } else {
            listOf(PublicSource.GDSTUDIO, PublicSource.NETEASE, PublicSource.QQ, PublicSource.AUDIUS)
        }
        val batches = orderedSources.mapNotNull { jobs[it]?.await() }
        PublicSearchResult(batches.flatMap { it.items }.distinctBy { it.track.id }, batches.flatMap { it.failures.entries }.associate { it.toPair() })
    }
}

internal fun parsePublicSearch(source: PublicSource, response: PublicSearchResponse): PublicSearchResult {
    fun failure(issue: PublicSearchIssue) = PublicSearchResult(emptyList(), mapOf(source to issue))
    fun issue(code: Int) = when (code) {
        301, 401 -> PublicSearchIssue.SIGN_IN_REQUIRED
        403 -> PublicSearchIssue.ACCESS_DENIED
        429 -> PublicSearchIssue.RATE_LIMITED
        else -> PublicSearchIssue.NETWORK_OR_PROTOCOL
    }
    if (response.status !in 200..299) return failure(issue(response.status))
    if (source == PublicSource.GDSTUDIO) {
        val gdItems = parseGdStudioSearch(response.body, "netease").map { row ->
            PublicSearchItem(row.toCatalogTrack(), source, PublicEntitlement.PUBLIC_STREAM_OFFERED)
        }
        OnlineLookupDiagnostics.record(OnlineLookupDiagnostic("gdstudio", response.status,
            parse = "valid", failure = if (gdItems.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE))
        return PublicSearchResult(gdItems, emptyMap())
    }
    val json = try {
        JSONObject(if (source == PublicSource.QQ) stripOptionalJsonp(response.body) else response.body)
    } catch (invalid: org.json.JSONException) {
        OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(source.name.lowercase(), response.status,
            parse = "invalid", failure = OnlineLookupFailure.PARSE))
        throw invalid
    }
    if (source == PublicSource.NETEASE && json.optInt("code") != 200)
        return failure(issue(json.optInt("code")))
    if (source == PublicSource.QQ && json.optInt("code", -1) != 0)
        return failure(issue(json.optInt("code", -1)))
    val data = when (source) {
        PublicSource.AUDIUS -> json.optJSONArray("data")
        PublicSource.NETEASE -> json.optJSONObject("result")?.optJSONArray("songs")
        PublicSource.QQ -> json.optJSONObject("data")?.optJSONObject("song")?.let { song ->
            song.optJSONArray("list") ?: song.optJSONArray("itemlist")
        }
        PublicSource.GDSTUDIO -> null
    } ?: return PublicSearchResult(emptyList(), emptyMap())
    val items = (0 until data.length().coerceAtMost(25)).mapNotNull { index ->
        val row = data.optJSONObject(index) ?: return@mapNotNull null
        if (source == PublicSource.QQ) {
            val mid = row.optNonNullString("mid").ifBlank { row.optNonNullString("songmid") }
                .takeIf { it.matches(Regex("[A-Za-z0-9]{1,32}")) } ?: return@mapNotNull null
            val name = row.optNonNullString("name").ifBlank { row.optNonNullString("songname") }
                .takeIf(String::isNotBlank) ?: return@mapNotNull null
            val singers = row.optJSONArray("singer")
            val singer = if (singers != null) {
                (0 until minOf(singers.length(), 10)).mapNotNull { s ->
                    singers.optJSONObject(s)?.optNonNullString("name")?.takeIf(String::isNotBlank)
                }.joinToString(", ")
            } else row.optNonNullString("singer")
            val albumObj = row.optJSONObject("album")
            val albumName = albumObj?.optNonNullString("name")?.takeIf(String::isNotBlank)
                ?: row.optNonNullString("albumname")
            val albumMid = albumObj?.optNonNullString("mid")?.takeIf { it.matches(Regex("[A-Za-z0-9]{1,32}")) }
                ?: row.optNonNullString("albummid").takeIf { it.matches(Regex("[A-Za-z0-9]{1,32}")) }
            val coverUrl = albumMid?.let { "https://y.gtimg.cn/music/photo_new/T002R800x800M000$it.jpg" }
            val durationMs = row.optLong("interval", 0L).coerceAtLeast(0L) * 1000L
            val track = CatalogTrack("qq:$mid", name, singer, albumName, durationMs,
                artworkUri = coverUrl, provider = "qq", providerTrackId = mid)
            return@mapNotNull PublicSearchItem(track, source, PublicEntitlement.PUBLIC_STREAM_OFFERED)
        }
        val id = row.optIdString("id")
        val audius = source == PublicSource.AUDIUS
        if (audius && !id.matches(Regex("[A-Za-z0-9]{1,32}")) || !audius && !isAlbumId(id)) return@mapNotNull null
        val title = row.optNonNullString(if (audius) "title" else "name").takeIf(String::isNotBlank) ?: return@mapNotNull null
        val album = row.optJSONObject("al") ?: row.optJSONObject("album")
        val artists = row.optJSONArray("ar") ?: row.optJSONArray("artists")
        val artist = if (audius) row.optJSONObject("user")?.optNonNullString("name").orEmpty()
            else (0 until (artists?.length() ?: 0)).mapNotNull { artists?.optJSONObject(it)?.optNonNullString("name")?.takeIf(String::isNotBlank) }.joinToString(", ")
        val url = if (audius && row.optBoolean("is_streamable", false) &&
            !row.optBoolean("is_stream_gated", true) && !row.optBoolean("is_unlisted", true) &&
            !row.optBoolean("is_delete") && !row.optBoolean("is_scheduled_release") &&
            row.optJSONObject("access")?.optBoolean("stream", false) == true)
            "https://api.audius.co/v1/tracks/$id/stream" else null
        val art = if (audius) row.optJSONObject("artwork")?.optNonNullString("480x480")
            else album?.optNonNullString("picUrl")
        val artwork = art?.replaceFirst("http://", "https://")?.takeIf { candidate ->
            !candidate.endsWith("/18686200114669622.jpg") && !candidate.endsWith("/5639395138885805.jpg") &&
                runCatching { URI(candidate) }.getOrNull()?.let {
                    it.scheme == "https" && !it.host.isNullOrBlank() && it.userInfo == null && it.port in intArrayOf(-1, 443)
                } == true
        }
        val key = if (audius) "audius" else "netease"
        val duration = if (audius) row.optLong("duration").coerceIn(0, 86_400) * 1000 else row.optLong("dt", row.optLong("duration")).coerceAtLeast(0)
        PublicSearchItem(CatalogTrack("$key:$id", title, artist, album?.optNonNullString("name").orEmpty(),
            duration, artwork, url, key, id), source,
            if (url != null || !audius) PublicEntitlement.PUBLIC_STREAM_OFFERED else PublicEntitlement.PROVIDER_AUTHORIZATION_REQUIRED)
    }
    OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(source.name.lowercase(), response.status,
        parse = "valid", failure = if (items.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE))
    return PublicSearchResult(items, emptyMap())
}

private val SearchPool = Executors.newFixedThreadPool(8) { thread -> Thread(thread, "public-search").apply { isDaemon = true } }
private val SearchCloser = Executors.newSingleThreadExecutor { thread -> Thread(thread, "public-search-close").apply { isDaemon = true } }

internal suspend fun requestPublicSearch(endpoint: String): PublicSearchResponse = requestPublicSearch(endpoint, true)

internal suspend fun requestPublicSearchQuietly(endpoint: String): PublicSearchResponse = requestPublicSearch(endpoint, false)

private suspend fun requestPublicSearch(endpoint: String, reportDiagnostics: Boolean): PublicSearchResponse = suspendCancellableCoroutine { continuation ->
    val opened = AtomicReference<HttpsURLConnection?>()
    val future = SearchPool.submit {
        var active: HttpsURLConnection? = null
        val startedAt = System.nanoTime()
        val requestUri = runCatching { URI(endpoint) }.getOrNull()
        val provider = when (requestUri?.host?.lowercase()) {
            "music.163.com" -> "netease"
            "c.y.qq.com", "shc6.y.qq.com", "shc.y.qq.com" -> "qq"
            "api.audius.co" -> "audius"
            "music-api.gdstudio.xyz" -> "gdstudio"
            "api.deezer.com" -> "deezer"
            "www.theaudiodb.com" -> "audiodb"
            else -> "unknown"
        }
        try {
            if (!continuation.isActive) return@submit
            val conn = URL(endpoint).openConnection() as HttpsURLConnection
            active = conn
            opened.set(conn)
            if (!continuation.isActive) return@submit
            conn.connectTimeout = 3500
            conn.readTimeout = 4500
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
            conn.setRequestProperty("Accept", "application/json")
            when (conn.url.host.lowercase()) {
                "music.163.com" -> {
                    conn.setRequestProperty("Referer", "https://music.163.com/")
                    NetEaseSessionProvider.cookieHeader()?.let { conn.setRequestProperty("Cookie", it) }
                }
                "c.y.qq.com", "shc6.y.qq.com", "shc.y.qq.com" -> {
                    conn.setRequestProperty("Referer", "https://y.qq.com/")
                    conn.setRequestProperty("Origin", "https://y.qq.com")
                }
                "music-api.gdstudio.xyz" -> conn.setRequestProperty("Referer", GdStudioApi.REFERER)
            }
            val status = conn.responseCode
            val redirectHost = conn.getHeaderField("Location")?.let { location ->
                runCatching { requestUri?.resolve(location)?.host }.getOrNull()
            }
            if (reportDiagnostics) OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                parse = "n/a", cache = "bypass", retry = if (status == 429) "rate-limited"
                    else if (status in 500..599) "scheduled" else "none",
                elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                failure = onlineLookupFailure(status)))
            if (status !in 200..299) {
                continuation.resume(PublicSearchResponse(status, "", conn.getHeaderField("Retry-After")))
                return@submit
            }
            val bytes = ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            val started = System.nanoTime()
            conn.inputStream.use { input ->
                while (continuation.isActive) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (bytes.size() + count > 1_048_576 || System.nanoTime() - started > 6_000_000_000L)
                        throw IOException("Search response exceeded limits")
                    bytes.write(buffer, 0, count)
                }
            }
            if (continuation.isActive) continuation.resume(PublicSearchResponse(
                status, bytes.toString(Charsets.UTF_8.name()), conn.getHeaderField("Retry-After"),
            ))
        } catch (error: Exception) {
            if (continuation.isActive) {
                if (reportDiagnostics) OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, parse = "n/a", cache = "bypass",
                    retry = "scheduled", elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                    failure = OnlineLookupFailure.TRANSIENT))
                continuation.resumeWithException(error)
            }
        } finally {
            opened.compareAndSet(active, null)
            active?.disconnect()
        }
    }
    continuation.invokeOnCancellation {
        future.cancel(true)
        val conn = opened.getAndSet(null)
        if (conn != null) SearchCloser.execute { runCatching { conn.disconnect() } }
    }
}
