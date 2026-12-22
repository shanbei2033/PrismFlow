package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.EnumMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

enum class PublicSource { AUDIUS, NETEASE, QQ, GDSTUDIO, KUWO }
enum class PublicSearchIssue { SIGN_IN_REQUIRED, ACCESS_DENIED, RATE_LIMITED, NETWORK_OR_PROTOCOL }
enum class PublicEntitlement { PUBLIC_STREAM_OFFERED, PROVIDER_AUTHORIZATION_REQUIRED }
data class PublicSearchItem(val track: CatalogTrack, val source: PublicSource, val entitlement: PublicEntitlement)
data class PublicSearchResult(val items: List<PublicSearchItem>, val failures: Map<PublicSource, PublicSearchIssue>)
data class PublicSearchResponse(val status: Int, val body: String, val retryAfter: String? = null)

internal fun mergePublicSearchItems(
    orderedBatches: List<List<PublicSearchItem>>,
): List<PublicSearchItem> {
    val merged = LinkedHashMap<String, PublicSearchItem>()
    for (batch in orderedBatches) {
        for (item in batch) {
            val id = item.track.id
            val existing = merged[id]
            if (existing == null) {
                merged[id] = item
            } else {
                val base = existing.track
                val extra = item.track
                val enriched = base.copy(
                    artist = base.artist.ifBlank { extra.artist },
                    album = base.album.ifBlank { extra.album },
                    durationMs = if (base.durationMs > 0L) base.durationMs else extra.durationMs,
                    artworkUri = base.artworkUri?.takeIf(String::isNotBlank)
                        ?: extra.artworkUri?.takeIf(String::isNotBlank),
                    playbackUri = base.playbackUri?.takeIf(String::isNotBlank)
                        ?: extra.playbackUri?.takeIf(String::isNotBlank),
                )
                if (enriched != base) {
                    merged[id] = existing.copy(track = enriched)
                }
            }
        }
    }
    return merged.values.toList()
}

class PublicSearchRepository internal constructor(
    private val transport: suspend (String) -> PublicSearchResponse,
    private val isGdStudioRateLimited: () -> Boolean,
    private val onGdStudioOutage: (Int, String?) -> Unit,
    private val isNetEaseVip: () -> Boolean,
    private val audiusTimeoutMs: Long,
    private val gdStudioTimeoutMs: Long,
    private val chinaSourceTimeoutMs: Long,
) {
    constructor(
        transport: suspend (String) -> PublicSearchResponse = ::requestPublicSearch,
    ) : this(
        transport = transport,
        isGdStudioRateLimited = { GdStudioApi.shared.isRateLimitedNow() },
        onGdStudioOutage = { status, retryAfter -> GdStudioApi.shared.noteOutage(status, retryAfter) },
        isNetEaseVip = { NetEaseSessionProvider.isVip() },
        audiusTimeoutMs = DEFAULT_AUDIUS_TIMEOUT_MS,
        gdStudioTimeoutMs = DEFAULT_GDSTUDIO_TIMEOUT_MS,
        chinaSourceTimeoutMs = DEFAULT_CHINA_SOURCE_TIMEOUT_MS,
    )

    private fun orderedSources(): List<PublicSource> =
        if (isNetEaseVip()) {
            listOf(
                PublicSource.NETEASE,
                PublicSource.GDSTUDIO,
                PublicSource.QQ,
                PublicSource.KUWO,
                PublicSource.AUDIUS,
            )
        } else {
            listOf(
                PublicSource.GDSTUDIO,
                PublicSource.NETEASE,
                PublicSource.QQ,
                PublicSource.KUWO,
                PublicSource.AUDIUS,
            )
        }

    private suspend fun executeSourceSearch(
        source: PublicSource,
        endpoint: String,
        timeoutMs: Long,
    ): PublicSearchResult = try {
        val reply = withTimeoutOrNull(timeoutMs) { transport(endpoint) }
            ?: return PublicSearchResult(emptyList(), mapOf(source to PublicSearchIssue.NETWORK_OR_PROTOCOL))
        parsePublicSearch(source, reply)
    } catch (cancel: CancellationException) {
        throw cancel
    } catch (_: Exception) {
        PublicSearchResult(emptyList(), mapOf(source to PublicSearchIssue.NETWORK_OR_PROTOCOL))
    }

    private suspend fun executeGdStudioSearch(endpoint: String): PublicSearchResult {
        if (isGdStudioRateLimited()) {
            return PublicSearchResult(emptyList(), mapOf(PublicSource.GDSTUDIO to PublicSearchIssue.RATE_LIMITED))
        }
        return try {
            val reply = withTimeoutOrNull(gdStudioTimeoutMs) { transport(endpoint) }
                ?: return PublicSearchResult(emptyList(), mapOf(PublicSource.GDSTUDIO to PublicSearchIssue.NETWORK_OR_PROTOCOL))
            if (isGdStudioOutageStatus(reply.status)) {
                onGdStudioOutage(reply.status, reply.retryAfter)
                val issue = if (reply.status == 429) PublicSearchIssue.RATE_LIMITED else PublicSearchIssue.NETWORK_OR_PROTOCOL
                return PublicSearchResult(emptyList(), mapOf(PublicSource.GDSTUDIO to issue))
            }
            parsePublicSearch(PublicSource.GDSTUDIO, reply)
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (_: Exception) {
            PublicSearchResult(emptyList(), mapOf(PublicSource.GDSTUDIO to PublicSearchIssue.NETWORK_OR_PROTOCOL))
        }
    }

    /**
     * Progressive streaming multi-source search: launches fast mainland-China sources (NetEase,
     * QQ smartbox + rich client_search_cp raced concurrently, Kuwo, bounded GDStudio) alongside
     * best-effort Audius (2.2s timeout) and emits merged, deduplicated results as EACH source finishes.
     */
    fun searchStreaming(query: String, debounceMs: Long = 0L): Flow<PublicSearchResult> = channelFlow {
        val text = query.trim().take(100)
        if (text.isEmpty()) {
            send(PublicSearchResult(emptyList(), emptyMap()))
            return@channelFlow
        }
        val clampedDebounce = debounceMs.coerceIn(0L, 750L)
        if (clampedDebounce > 0L) delay(clampedDebounce)
        val encoded = URLEncoder.encode(text, Charsets.UTF_8.name())

        val mutex = Mutex()
        val sourceItems = EnumMap<PublicSource, List<PublicSearchItem>>(PublicSource::class.java)
        val sourceFailures = EnumMap<PublicSource, PublicSearchIssue>(PublicSource::class.java)
        var qqSmartboxItems: List<PublicSearchItem> = emptyList()
        var qqRichItems: List<PublicSearchItem> = emptyList()
        var qqSmartboxFailure: PublicSearchIssue? = null
        var qqRichFailure: PublicSearchIssue? = null
        var qqSmartboxDone = false
        var qqRichDone = false
        var lastEmittedItems: List<PublicSearchItem>? = null
        var emittedOnce = false

        fun buildSnapshotLocked(): PublicSearchResult {
            val batches = orderedSources().mapNotNull { sourceItems[it]?.takeIf(List<PublicSearchItem>::isNotEmpty) }
            val merged = mergePublicSearchItems(batches)
            return PublicSearchResult(merged, LinkedHashMap(sourceFailures))
        }

        suspend fun emitIfChangedLocked() {
            val snapshot = buildSnapshotLocked()
            if (snapshot.items != lastEmittedItems) {
                lastEmittedItems = snapshot.items
                emittedOnce = true
                send(snapshot)
            }
        }

        suspend fun recordSourceOutcome(source: PublicSource, result: PublicSearchResult) {
            mutex.withLock {
                if (result.items.isNotEmpty()) {
                    sourceItems[source] = result.items
                    sourceFailures.remove(source)
                    emitIfChangedLocked()
                } else {
                    result.failures[source]?.let { issue ->
                        if (sourceItems[source].isNullOrEmpty()) {
                            sourceFailures[source] = issue
                        }
                    }
                }
            }
        }

        suspend fun recordQqBranchOutcome(isRich: Boolean, result: PublicSearchResult) {
            mutex.withLock {
                if (isRich) {
                    qqRichDone = true
                    qqRichItems = result.items
                    qqRichFailure = result.failures[PublicSource.QQ]
                } else {
                    qqSmartboxDone = true
                    qqSmartboxItems = result.items
                    qqSmartboxFailure = result.failures[PublicSource.QQ]
                }
                val combinedQq = mergePublicSearchItems(listOf(qqRichItems, qqSmartboxItems))
                if (combinedQq.isNotEmpty()) {
                    sourceItems[PublicSource.QQ] = combinedQq
                    sourceFailures.remove(PublicSource.QQ)
                    emitIfChangedLocked()
                } else if (qqSmartboxDone && qqRichDone) {
                    val issue = qqRichFailure ?: qqSmartboxFailure
                    if (issue != null) sourceFailures[PublicSource.QQ] = issue
                }
            }
        }

        val jobs = mutableListOf<Job>()

        // 1. NetEase direct
        jobs += launch {
            val endpoint = "https://music.163.com/api/cloudsearch/pc?s=$encoded&type=1&limit=15"
            recordSourceOutcome(PublicSource.NETEASE, executeSourceSearch(PublicSource.NETEASE, endpoint, chinaSourceTimeoutMs))
        }

        // 2a. QQ smartbox (fast ~160ms response)
        jobs += launch {
            val endpoint = "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=$encoded&format=json"
            recordQqBranchOutcome(isRich = false, result = executeSourceSearch(PublicSource.QQ, endpoint, chinaSourceTimeoutMs))
        }

        // 2b. QQ rich client_search_cp (full album/duration/cover metadata) raced concurrently
        jobs += launch {
            val endpoint = "https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=15&format=json&new_json=1"
            recordQqBranchOutcome(isRich = true, result = executeSourceSearch(PublicSource.QQ, endpoint, chinaSourceTimeoutMs))
        }

        // 3. Kuwo direct
        jobs += launch {
            val endpoint = "https://search.kuwo.cn/r.s?client=kt&all=$encoded&ft=music&cluster=0&strategy=2012&encoding=utf8&rformat=json&mobi=1&issubtitle=1&show_copyright_off=1&pn=0&rn=12"
            recordSourceOutcome(PublicSource.KUWO, executeSourceSearch(PublicSource.KUWO, endpoint, chinaSourceTimeoutMs))
        }

        // 4. GDStudio (guarded by cooldown & short timeout; 429/521 never stalls siblings)
        if (!isGdStudioRateLimited()) {
            jobs += launch {
                val endpoint = "${GdStudioApi.API_BASE}?types=search&source=netease&name=$encoded&count=12&pages=1"
                recordSourceOutcome(PublicSource.GDSTUDIO, executeGdStudioSearch(endpoint))
            }
        } else {
            mutex.withLock {
                sourceFailures[PublicSource.GDSTUDIO] = PublicSearchIssue.RATE_LIMITED
            }
        }

        // 5. Audius (best-effort overseas optional source with short timeout; never stalls China results)
        jobs += launch {
            val endpoint = "https://api.audius.co/v1/tracks/search?query=$encoded&limit=15&app_name=PrismWave"
            recordSourceOutcome(PublicSource.AUDIUS, executeSourceSearch(PublicSource.AUDIUS, endpoint, audiusTimeoutMs))
        }

        jobs.joinAll()

        mutex.withLock {
            val finalSnapshot = buildSnapshotLocked()
            if (!emittedOnce || finalSnapshot.items != lastEmittedItems) {
                lastEmittedItems = finalSnapshot.items
                emittedOnce = true
                send(finalSnapshot)
            }
        }
    }

    /** Bind to collectLatest or cancel the previous UI job before calling for each edit. */
    suspend fun search(query: String, debounceMs: Long = 300): PublicSearchResult = coroutineScope {
        val text = query.trim().take(100)
        if (text.isEmpty()) return@coroutineScope PublicSearchResult(emptyList(), emptyMap())
        delay(debounceMs.coerceIn(0, 750))
        val encoded = URLEncoder.encode(text, Charsets.UTF_8.name())
        val jobs = PublicSource.entries.associateWith { source ->
            async {
                when (source) {
                    PublicSource.QQ -> {
                        val endpoints = listOf(
                            "https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=15&format=json&new_json=1",
                            "https://shc.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=15&format=json&new_json=1",
                            "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=$encoded&format=json",
                        )
                        var lastResult = PublicSearchResult(emptyList(), mapOf(source to PublicSearchIssue.NETWORK_OR_PROTOCOL))
                        for (endpoint in endpoints) {
                            val attempt = executeSourceSearch(source, endpoint, chinaSourceTimeoutMs)
                            if (attempt.items.isNotEmpty()) return@async attempt
                            lastResult = attempt
                        }
                        lastResult
                    }
                    PublicSource.GDSTUDIO -> {
                        val endpoint = "${GdStudioApi.API_BASE}?types=search&source=netease&name=$encoded&count=12&pages=1"
                        executeGdStudioSearch(endpoint)
                    }
                    PublicSource.AUDIUS -> {
                        val endpoint = "https://api.audius.co/v1/tracks/search?query=$encoded&limit=15&app_name=PrismWave"
                        executeSourceSearch(source, endpoint, audiusTimeoutMs)
                    }
                    PublicSource.NETEASE -> {
                        val endpoint = "https://music.163.com/api/cloudsearch/pc?s=$encoded&type=1&limit=15"
                        executeSourceSearch(source, endpoint, chinaSourceTimeoutMs)
                    }
                    PublicSource.KUWO -> {
                        val endpoint = "https://search.kuwo.cn/r.s?client=kt&all=$encoded&ft=music&cluster=0&strategy=2012&encoding=utf8&rformat=json&mobi=1&issubtitle=1&show_copyright_off=1&pn=0&rn=12"
                        executeSourceSearch(source, endpoint, chinaSourceTimeoutMs)
                    }
                }
            }
        }
        val batches = orderedSources().mapNotNull { jobs[it]?.await() }
        PublicSearchResult(
            items = mergePublicSearchItems(batches.map { it.items }),
            failures = batches.flatMap { it.failures.entries }.associate { it.toPair() },
        )
    }

    internal companion object {
        const val DEFAULT_AUDIUS_TIMEOUT_MS = 2_200L
        const val DEFAULT_GDSTUDIO_TIMEOUT_MS = 2_500L
        const val DEFAULT_CHINA_SOURCE_TIMEOUT_MS = 4_500L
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
    if (source == PublicSource.KUWO) {
        val kuwoItems = parseKuwoDirectSearchHits(response.body).map { hit ->
            val track = CatalogTrack(
                id = "kuwo:${hit.trackId}",
                title = hit.title,
                artist = hit.artist,
                album = hit.album,
                durationMs = hit.durationMs,
                artworkUri = hit.coverUrl,
                playbackUri = null,
                provider = "kuwo",
                providerTrackId = hit.trackId,
            )
            PublicSearchItem(track, source, PublicEntitlement.PUBLIC_STREAM_OFFERED)
        }
        OnlineLookupDiagnostics.record(OnlineLookupDiagnostic("kuwo", response.status,
            parse = "valid", failure = if (kuwoItems.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE))
        return PublicSearchResult(kuwoItems, emptyMap())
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
        PublicSource.GDSTUDIO, PublicSource.KUWO -> null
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
private val QuietSearchPool = Executors.newFixedThreadPool(4) { thread -> Thread(thread, "public-search-quiet").apply { isDaemon = true } }
private val SearchCloser = Executors.newSingleThreadExecutor { thread -> Thread(thread, "public-search-close").apply { isDaemon = true } }

internal suspend fun requestPublicSearch(endpoint: String): PublicSearchResponse = requestPublicSearch(endpoint, true)

internal suspend fun requestPublicSearchQuietly(endpoint: String): PublicSearchResponse = requestPublicSearch(endpoint, false)

private suspend fun requestPublicSearch(endpoint: String, reportDiagnostics: Boolean): PublicSearchResponse = suspendCancellableCoroutine { continuation ->
    val opened = AtomicReference<HttpsURLConnection?>()
    val pool = if (reportDiagnostics) SearchPool else QuietSearchPool
    val future = pool.submit {
        var active: HttpsURLConnection? = null
        val startedAt = System.nanoTime()
        val requestUri = runCatching { URI(endpoint) }.getOrNull()
        val provider = when (requestUri?.host?.lowercase()) {
            "music.163.com" -> "netease"
            "c.y.qq.com", "shc6.y.qq.com", "shc.y.qq.com" -> "qq"
            "api.audius.co" -> "audius"
            "music-api.gdstudio.xyz" -> "gdstudio"
            "search.kuwo.cn" -> "kuwo"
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
            val hostLower = conn.url.host.lowercase()
            conn.connectTimeout = when (hostLower) {
                "api.audius.co" -> 2_000
                "music-api.gdstudio.xyz" -> 2_200
                else -> 3_500
            }
            conn.readTimeout = when (hostLower) {
                "api.audius.co" -> 2_200
                "music-api.gdstudio.xyz" -> 2_500
                else -> 4_500
            }
            conn.instanceFollowRedirects = false
            conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
            conn.setRequestProperty("Accept", "application/json")
            when (hostLower) {
                "music.163.com" -> {
                    conn.setRequestProperty("Referer", "https://music.163.com/")
                    NetEaseSessionProvider.cookieHeader()?.let { conn.setRequestProperty("Cookie", it) }
                }
                "c.y.qq.com", "shc6.y.qq.com", "shc.y.qq.com" -> {
                    conn.setRequestProperty("Referer", "https://y.qq.com/")
                    conn.setRequestProperty("Origin", "https://y.qq.com")
                }
                "music-api.gdstudio.xyz" -> conn.setRequestProperty("Referer", GdStudioApi.REFERER)
                "search.kuwo.cn" -> {
                    conn.setRequestProperty("User-Agent", "Mozilla/5.0 PrismWave/1.0.0")
                    conn.setRequestProperty("Referer", "https://www.kuwo.cn/")
                    conn.setRequestProperty("Accept", "application/json, text/plain;q=0.8")
                }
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
