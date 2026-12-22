package io.github.shanbei2033.prismwave.nativeapp.hits

import android.content.Context
import io.github.shanbei2033.prismwave.nativeapp.catalog.optNonNullString
import io.github.shanbei2033.prismwave.nativeapp.playback.virtualOnlineUri
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.URI
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

class HitsScheduleRepository internal constructor(
    private val fetch: suspend (String) -> String,
    internal val catalogEngine: PrismRadioCatalogEngine?,
    private val cloudCacheFile: File?,
    private val cloudFetch: suspend (String) -> ByteArray,
    private val nowEpochMs: () -> Long,
    private val ttlMs: Long,
    private val raceTimeoutMs: Long,
) {
    constructor(fetch: suspend (String) -> String = ::fetchHitsResource) : this(
        fetch = fetch,
        catalogEngine = null,
        cloudCacheFile = null,
        cloudFetch = ::requestRadioCatalogBytes,
        nowEpochMs = System::currentTimeMillis,
        ttlMs = RadioCatalogFreshnessTtlMs,
        raceTimeoutMs = RadioCatalogRaceTimeoutMs,
    )

    private val refreshLock = Any()
    private val diskWriteLock = Any()
    private var lastCloudRefreshAtMs: Long = 0L
    private var hasSeededCacheFreshness: Boolean = false
    private var inFlightCloudRefresh: CompletableDeferred<Boolean>? = null

    /**
     * Instant (`0ms`) curated schedule lookup from the active engine (cached cloud JSON -> bundled asset -> fallback),
     * optionally triggering a non-blocking background cloud catalog refresh when [refreshScope] is supplied.
     */
    fun fetchSchedule(
        channelId: String? = PRISM_RADIO_DEFAULT_CHANNEL_ID,
        now: Instant = Instant.now(),
        forceRefresh: Boolean = false,
        refreshScope: CoroutineScope? = null,
    ): HitsSchedule? {
        val engine = catalogEngine ?: return null
        val schedule = engine.generateSchedule(channelId, now)
        refreshScope?.launch(Dispatchers.IO) {
            refreshCloudCatalogIfNeeded(force = forceRefresh)
        }
        return schedule
    }

    /**
     * Races the 3 China-fast CDN endpoints for `radio/radio-catalog-v1.json` (`<= 5s`, `<= 2 MB`),
     * strictly validates the payload (`schema_version == 1`, `schedule_algorithm == "prism-radio-v1"`,
     * `>= 4` channels, `>= 50` tracks, zero `audius` track IDs), atomically writes UTF-8 JSON to disk cache
     * via temp-file + rename, and hot-swaps the active [PrismRadioCatalogEngine].
     * Enforces a 6-hour freshness TTL unless [force] is true (including across cold starts) and deduplicates concurrent callers.
     */
    suspend fun refreshCloudCatalogIfNeeded(force: Boolean = false): Boolean {
        val engine = catalogEngine ?: return false
        val cacheFile = cloudCacheFile ?: return false

        // Lazily seed cold-start cache freshness on Dispatchers.IO so constructor stays zero-I/O
        // while honoring the 6-hour TTL across app restarts when a valid disk cache already exists.
        val needsSeed = synchronized(refreshLock) { !force && !hasSeededCacheFreshness }
        if (needsSeed) {
            val seededMtime = withContext(Dispatchers.IO) {
                // Trigger lazy boot load if needed so `loadedFromCloudCache` reflects disk cache truth.
                engine.catalog
                if (engine.loadedFromCloudCache && cacheFile.isFile) {
                    val mtime = cacheFile.lastModified()
                    val now = nowEpochMs()
                    if (mtime in 1L..now) mtime else 0L
                } else {
                    0L
                }
            }
            synchronized(refreshLock) {
                if (!hasSeededCacheFreshness) {
                    hasSeededCacheFreshness = true
                    if (lastCloudRefreshAtMs == 0L && seededMtime > 0L) {
                        lastCloudRefreshAtMs = seededMtime
                    }
                }
            }
        }

        val existingOrCreated: Pair<CompletableDeferred<Boolean>, Boolean> = synchronized(refreshLock) {
            val existing = inFlightCloudRefresh
            if (existing != null) {
                existing to false
            } else {
                val now = nowEpochMs()
                if (!force && lastCloudRefreshAtMs > 0L && (now - lastCloudRefreshAtMs) < ttlMs) {
                    return false
                }
                val created = CompletableDeferred<Boolean>()
                inFlightCloudRefresh = created
                created to true
            }
        }
        val deferred = existingOrCreated.first
        val isOwner = existingOrCreated.second
        if (!isOwner) {
            return deferred.await()
        }

        var updated = false
        try {
            val raced = withContext(Dispatchers.IO) {
                raceRadioCatalogEndpoints(cloudFetch = cloudFetch, timeoutMs = raceTimeoutMs)
            }
            if (raced != null) {
                val (cleanBytes, parsedCatalog) = raced
                val wrote = withContext(Dispatchers.IO) {
                    writeFileAtomically(cacheFile, cleanBytes, diskWriteLock)
                }
                if (wrote) {
                    engine.updateCatalog(parsedCatalog, fromCloudCache = true)
                    synchronized(refreshLock) {
                        hasSeededCacheFreshness = true
                        lastCloudRefreshAtMs = nowEpochMs()
                    }
                    updated = true
                }
            }
            deferred.complete(updated)
            return updated
        } finally {
            synchronized(refreshLock) {
                if (inFlightCloudRefresh === deferred) {
                    inFlightCloudRefresh = null
                }
            }
            if (!deferred.isCompleted) {
                deferred.complete(false)
            }
        }
    }

    suspend fun load(now: Instant = Instant.now()): HitsSchedule = withContext(Dispatchers.IO) {
        val today = now.atZone(ZoneOffset.UTC).toLocalDate()
        // The latest manifest can point to tomorrow, even during today's live broadcast.
        // Try today's fixed path first rather than making the manifest a prerequisite.
        val todayFailure = try {
            return@withContext loadDate(today)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            error
        }
        val active = try {
            val manifest = JSONObject(fetch("latest.json").trimStart('\uFEFF'))
            LocalDate.parse(manifest.getString("active_edition_date")).also { date ->
                require(manifest.getString("schedule_url") == "${RawRoot}schedules/$date.json") {
                    "Invalid HITS schedule location"
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            throw IOException("Could not read the HITS schedule", error)
        }
        if (active == today) throw IOException("Could not read today's HITS schedule", todayFailure)
        loadDate(active)
    }

    private suspend fun loadDate(date: LocalDate): HitsSchedule = parseHitsSchedule(fetch("schedules/$date.json")).also {
        require(it.date == date) { "HITS schedule date does not match its path" }
    }

    companion object {
        @Volatile
        private var sharedContextRepo: HitsScheduleRepository? = null

        internal fun forContext(context: Context): HitsScheduleRepository {
            val app = context.applicationContext
            return sharedContextRepo ?: synchronized(this) {
                sharedContextRepo ?: HitsScheduleRepository(
                    fetch = ::fetchHitsResource,
                    catalogEngine = PrismRadioCatalogEngine.forContext(app),
                    cloudCacheFile = radioCatalogCacheFile(app),
                    cloudFetch = ::requestRadioCatalogBytes,
                    nowEpochMs = System::currentTimeMillis,
                    ttlMs = RadioCatalogFreshnessTtlMs,
                    raceTimeoutMs = RadioCatalogRaceTimeoutMs,
                ).also { sharedContextRepo = it }
            }
        }
    }
}

private const val RawRoot = "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/"
private const val ApiRoot = "https://api.github.com/repos/shanbei2033/prismwave-hits/contents/"
private const val MaxBytes = 4 * 1024 * 1024
private val hitsRequests = Executors.newFixedThreadPool(6) { job ->
    Thread(job, "prism-hits-feed").apply { isDaemon = true }
}
private val hitsCloser = Executors.newSingleThreadExecutor { job ->
    Thread(job, "prism-hits-close").apply { isDaemon = true }
}

private suspend fun fetchHitsResource(path: String): String = coroutineScope {
    require(path == "latest.json" || Regex("schedules/\\d{4}-\\d{2}-\\d{2}\\.json").matches(path))
    val results = Channel<Result<String>>(2)
    val primaryFailed = CompletableDeferred<Unit>()
    val attempts = listOf(RawRoot + path, ApiRoot + path + "?ref=main").mapIndexed { index, url ->
        launch {
            if (index > 0) withTimeoutOrNull(1250L) { primaryFailed.await() }
            try {
                val body = requestHitsText(url, viaContentsApi = index > 0)
                // A successful HTTP response from a broken/stale edge is not a usable programme.
                val json = JSONObject(body.trimStart('\uFEFF'))
                if (path == "latest.json") {
                    val date = LocalDate.parse(json.getString("active_edition_date"))
                    require(json.getString("schedule_url") == "${RawRoot}schedules/$date.json")
                } else {
                    require(path == "schedules/${LocalDate.parse(json.getString("edition_date"))}.json")
                    require(json.optJSONArray("tracks") != null && (json.optInt("schema_version", 1) == 1))
                }
                results.send(Result.success(body))
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                if (index == 0) primaryFailed.complete(Unit)
                results.send(Result.failure(error))
            }
        }
    }
    try {
        withTimeoutOrNull(18_000L) {
            val first = results.receive()
            first.getOrNull() ?: results.receive().getOrElse { throw first.exceptionOrNull() ?: it }
        } ?: throw IOException("HITS feed request timed out")
    } finally {
        attempts.forEach { it.cancel() }
        results.cancel()
    }
}

private suspend fun requestHitsText(url: String, viaContentsApi: Boolean): String =
    suspendCancellableCoroutine { consumer ->
        val active = AtomicReference<HttpsURLConnection?>()
        val task = hitsRequests.submit {
            var conn: HttpsURLConnection? = null
            try {
                if (!consumer.isActive) return@submit
                conn = URI(url).toURL().openConnection() as HttpsURLConnection
                active.set(conn)
                if (!consumer.isActive) return@submit
                conn.instanceFollowRedirects = false
                conn.connectTimeout = 8500
                conn.readTimeout = 11_000
                conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
                conn.setRequestProperty("Accept", if (viaContentsApi) "application/vnd.github.raw+json" else "application/json")
                if (conn.responseCode != 200) throw IOException("HITS feed HTTP ${conn.responseCode}")
                if (conn.contentLength > MaxBytes) throw IOException("HITS feed exceeds size limit")
                val result = conn.inputStream.use { input ->
                    val output = ByteArrayOutputStream()
                    val buffer = ByteArray(8192)
                    while (consumer.isActive) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (output.size() + count > MaxBytes) throw IOException("HITS feed exceeds size limit")
                        output.write(buffer, 0, count)
                    }
                    if (!consumer.isActive) return@use ""
                    output.toByteArray().decodeToString(throwOnInvalidSequence = true)
                }
                if (consumer.isActive) consumer.resume(result)
            } catch (error: Exception) {
                if (consumer.isActive) consumer.resumeWithException(error)
            } finally {
                active.set(null)
                conn?.disconnect()
            }
        }
        consumer.invokeOnCancellation {
            task.cancel(true)
            val connection = active.getAndSet(null)
            if (connection != null) hitsCloser.execute { runCatching { connection.disconnect() } }
        }
    }

internal fun parseHitsSchedule(raw: String): HitsSchedule {
    val json = JSONObject(raw.trimStart('\uFEFF'))
    val date = LocalDate.parse(json.getString("edition_date"))
    val programs = json.optJSONArray("tracks").objects().mapNotNull { item ->
        val id = item.string("station_track_id") ?: return@mapNotNull null
        val title = item.string("title") ?: return@mapNotNull null
        val artist = item.string("artist") ?: return@mapNotNull null
        val window = item.window() ?: return@mapNotNull null
        val provider = item.string("audio_provider") ?: "HITS"
        val explicit = item.string("audio_url")?.takeIf(::validHttps)
        val rawProviderTrackId = item.string("provider_track_id")
        // The published Audius public stream may issue a normal HTTPS redirect to its media host.
        // For known China online providers, emit a virtual online:// descriptor resolved on demand.
        val audius = rawProviderTrackId?.takeIf { it.matches(Regex("[A-Za-z0-9_-]{1,64}")) }
        val normalizedProvider = provider.lowercase(Locale.ROOT)
        val url = when {
            explicit != null -> explicit
            provider.equals("audius", true) && audius != null ->
                "https://api.audius.co/v1/tracks/$audius/stream"
            normalizedProvider in SupportedOnlineHitsProviders && rawProviderTrackId != null ->
                virtualOnlineUri("hits:$id", normalizedProvider, rawProviderTrackId)
            else -> null
        }
        HitsProgram(
            id = id,
            title = title,
            artist = artist,
            album = item.string("album").orEmpty(),
            provider = provider,
            audioUrl = url,
            coverUrl = item.string("cover_url")?.let(::normalizeHttpsCover),
            window = window,
            durationMs = item.optLong("duration_ms").coerceAtLeast(0),
            providerTrackId = rawProviderTrackId,
        )
    }.sortedBy { it.window.start }
    return HitsSchedule(date, programs, json.optJSONArray("off_air_windows").objects().mapNotNull { it.window() })
}

private fun JSONArray?.objects(): List<JSONObject> =
    if (this == null) emptyList() else (0 until length()).mapNotNull(::optJSONObject)

private fun JSONObject.string(key: String): String? = opt(key).let { (it as? String)?.trim()?.takeIf(String::isNotEmpty) }
private fun JSONObject.window(): HitsWindow? = runCatching {
    val start = Instant.parse(getString("start_at"))
    val end = Instant.parse(getString("end_at"))
    if (end.isAfter(start)) HitsWindow(start, end) else null
}.getOrNull()

private val SupportedOnlineHitsProviders = setOf("netease", "qq", "kuwo", "kugou", "migu", "joox")

private fun normalizeHttpsCover(raw: String): String? {
    val candidate = if (raw.startsWith("http://", ignoreCase = true)) {
        "https://" + raw.substring(7)
    } else raw
    return candidate.takeIf(::validHttps)
}

private fun validHttps(raw: String): Boolean = runCatching {
    val uri = URI(raw)
    uri.scheme == "https" && !uri.host.isNullOrEmpty() && uri.userInfo == null && uri.port in setOf(-1, 443)
}.getOrDefault(false)

internal const val RadioCatalogAssetName = "radio-catalog-v1.json"
internal const val RadioCatalogCacheDirName = "PrismRadio"
internal const val RadioCatalogCloudPath = "radio/radio-catalog-v1.json"
internal const val RadioCatalogMaxBytes = 2 * 1024 * 1024
internal const val RadioCatalogFreshnessTtlMs = 6L * 60L * 60L * 1000L
internal const val RadioCatalogConnectTimeoutMs = 2_500
internal const val RadioCatalogReadTimeoutMs = 4_000
internal const val RadioCatalogRaceTimeoutMs = 5_000L
internal const val RadioCatalogMinChannels = 4
internal const val RadioCatalogMinTracks = 50

internal data class RadioCatalogCloudEndpoint(
    val url: String,
    val staggerMs: Long,
)

internal val RadioCatalogCloudEndpoints: List<RadioCatalogCloudEndpoint> = listOf(
    RadioCatalogCloudEndpoint(
        url = "https://cdn.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/$RadioCatalogCloudPath",
        staggerMs = 0L,
    ),
    RadioCatalogCloudEndpoint(
        url = "https://fastly.jsdelivr.net/gh/shanbei2033/prismwave-hits@main/$RadioCatalogCloudPath",
        staggerMs = 0L,
    ),
    RadioCatalogCloudEndpoint(
        url = "https://raw.githubusercontent.com/shanbei2033/prismwave-hits/main/$RadioCatalogCloudPath",
        staggerMs = 250L,
    ),
)

internal fun radioCatalogCacheFile(context: Context): File =
    File(File(context.applicationContext.cacheDir, RadioCatalogCacheDirName), RadioCatalogAssetName)

internal fun stripUtf8BomBytes(bytes: ByteArray): ByteArray =
    if (bytes.size >= 3 &&
        bytes[0] == 0xEF.toByte() &&
        bytes[1] == 0xBB.toByte() &&
        bytes[2] == 0xBF.toByte()
    ) {
        bytes.copyOfRange(3, bytes.size)
    } else {
        bytes
    }

private suspend fun requestRadioCatalogBytes(url: String): ByteArray =
    suspendCancellableCoroutine { consumer ->
        val active = AtomicReference<HttpsURLConnection?>()
        val task = hitsRequests.submit {
            var conn: HttpsURLConnection? = null
            try {
                if (!consumer.isActive) return@submit
                conn = URI(url).toURL().openConnection() as HttpsURLConnection
                active.set(conn)
                if (!consumer.isActive) return@submit
                conn.instanceFollowRedirects = false
                conn.connectTimeout = RadioCatalogConnectTimeoutMs
                conn.readTimeout = RadioCatalogReadTimeoutMs
                conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
                conn.setRequestProperty("Accept", "application/json, text/plain;q=0.8")
                if (conn.responseCode != 200) throw IOException("Radio catalog HTTP ${conn.responseCode}")
                if (conn.contentLength > RadioCatalogMaxBytes) throw IOException("Radio catalog exceeds 2 MB limit")
                val bytes = conn.inputStream.use { input ->
                    val output = ByteArrayOutputStream()
                    val buffer = ByteArray(8192)
                    while (consumer.isActive) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (output.size() + count > RadioCatalogMaxBytes) {
                            throw IOException("Radio catalog exceeds 2 MB limit")
                        }
                        output.write(buffer, 0, count)
                    }
                    if (!consumer.isActive) return@use ByteArray(0)
                    output.toByteArray()
                }
                if (consumer.isActive) consumer.resume(bytes)
            } catch (error: Exception) {
                if (consumer.isActive) consumer.resumeWithException(error)
            } finally {
                active.set(null)
                conn?.disconnect()
            }
        }
        consumer.invokeOnCancellation {
            task.cancel(true)
            val connection = active.getAndSet(null)
            if (connection != null) hitsCloser.execute { runCatching { connection.disconnect() } }
        }
    }

internal suspend fun raceRadioCatalogEndpoints(
    cloudFetch: suspend (String) -> ByteArray = ::requestRadioCatalogBytes,
    endpoints: List<RadioCatalogCloudEndpoint> = RadioCatalogCloudEndpoints,
    timeoutMs: Long = RadioCatalogRaceTimeoutMs,
): Pair<ByteArray, PrismRadioCatalog>? = coroutineScope {
    if (endpoints.isEmpty()) return@coroutineScope null
    val results = Channel<Result<Pair<ByteArray, PrismRadioCatalog>>>(endpoints.size)
    val zeroStaggerCount = endpoints.count { it.staggerMs == 0L }.coerceAtLeast(1)
    val zeroStaggerFailures = AtomicInteger(0)
    val primaryMirrorsFailed = CompletableDeferred<Unit>()

    val jobs = endpoints.map { endpoint ->
        launch {
            if (endpoint.staggerMs > 0L) {
                withTimeoutOrNull(endpoint.staggerMs) { primaryMirrorsFailed.await() }
            }
            try {
                val rawBytes = cloudFetch(endpoint.url)
                val cleanBytes = stripUtf8BomBytes(rawBytes)
                val parsed = parseValidatedCloudRadioCatalog(cleanBytes)
                results.send(Result.success(cleanBytes to parsed))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                if (endpoint.staggerMs == 0L && zeroStaggerFailures.incrementAndGet() >= zeroStaggerCount) {
                    primaryMirrorsFailed.complete(Unit)
                }
                results.send(Result.failure(error))
            }
        }
    }

    try {
        withTimeoutOrNull(timeoutMs) {
            var remaining = endpoints.size
            while (remaining > 0) {
                val outcome = results.receive()
                val hit = outcome.getOrNull()
                if (hit != null) return@withTimeoutOrNull hit
                remaining--
            }
            null
        }
    } finally {
        jobs.forEach { it.cancel() }
        results.cancel()
    }
}

private fun writeFileAtomically(target: File, bytes: ByteArray, lock: Any): Boolean = synchronized(lock) {
    val parent = target.parentFile ?: return@synchronized false
    if (!parent.exists() && !parent.mkdirs()) return@synchronized false
    val tmp = File(parent, "${target.name}.${System.nanoTime()}.tmp")
    try {
        FileOutputStream(tmp).use { out ->
            out.write(bytes)
            out.flush()
            runCatching { out.fd.sync() }
        }
        try {
            Files.move(
                tmp.toPath(),
                target.toPath(),
                StandardCopyOption.REPLACE_EXISTING,
                StandardCopyOption.ATOMIC_MOVE,
            )
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(
                tmp.toPath(),
                target.toPath(),
                StandardCopyOption.REPLACE_EXISTING,
            )
        }
        true
    } catch (_: Exception) {
        runCatching { tmp.delete() }
        false
    }
}

/**
 * Strictly parses and validates cloud/cached `radio-catalog-v1.json` bytes before caching or hot-swapping:
 * requires `schema_version == 1`, `schedule_algorithm == "prism-radio-v1"`, `>= 4` unique channels,
 * `>= 50` unique valid tracks, `<= 2 MB`, valid UTF-8 JSON, and zero `audius` track IDs.
 */
internal fun parseValidatedCloudRadioCatalog(rawBytes: ByteArray): PrismRadioCatalog {
    require(rawBytes.isNotEmpty()) { "Radio catalog payload is empty" }
    require(rawBytes.size <= RadioCatalogMaxBytes) { "Radio catalog payload exceeds 2 MB limit" }
    val cleanBytes = stripUtf8BomBytes(rawBytes)
    require(cleanBytes.isNotEmpty()) { "Radio catalog payload is empty after BOM" }
    val text = cleanBytes.decodeToString(throwOnInvalidSequence = true)
    return parseValidatedCloudRadioCatalog(text)
}

internal fun parseValidatedCloudRadioCatalog(raw: String): PrismRadioCatalog {
    val trimmed = raw.trimStart('\uFEFF')
    require(trimmed.isNotEmpty()) { "Radio catalog payload is empty" }
    val root = JSONObject(trimmed)
    val schemaVersion = root.optInt("schema_version", 0)
    require(schemaVersion == PRISM_RADIO_SCHEMA_VERSION) {
        "Unsupported radio catalog schema_version: $schemaVersion"
    }
    val algorithm = root.optNonNullString("schedule_algorithm").trim()
    require(algorithm == PRISM_RADIO_ALGORITHM) {
        "Unsupported radio catalog schedule_algorithm: $algorithm"
    }
    val timezone = root.optNonNullString("timezone").trim().ifEmpty { PRISM_RADIO_TIMEZONE }

    val channelsJson = root.optJSONArray("channels")
        ?: throw IllegalArgumentException("Radio catalog missing channels array")
    require(channelsJson.length() >= RadioCatalogMinChannels) {
        "Radio catalog requires >= $RadioCatalogMinChannels channels (got ${channelsJson.length()})"
    }

    val seenChannelIds = HashSet<String>(channelsJson.length())
    val channels = ArrayList<PrismRadioChannel>(channelsJson.length())
    for (index in 0 until channelsJson.length()) {
        val obj = channelsJson.optJSONObject(index)
            ?: throw IllegalArgumentException("Radio catalog channel[$index] is not an object")
        val id = obj.optNonNullString("id").trim()
        require(id.isNotEmpty()) { "Radio catalog channel[$index] missing id" }
        require(seenChannelIds.add(id)) { "Duplicate radio catalog channel id: $id" }
        val zhHans = obj.optNonNullString("name_zh_hans").trim().ifEmpty { id }
        val zhHant = obj.optNonNullString("name_zh_hant").trim().ifEmpty { zhHans }
        val en = obj.optNonNullString("name_en").trim().ifEmpty { zhHans }
        val tagZhHans = obj.optNonNullString("tagline_zh_hans").trim()
        val tagZhHant = obj.optNonNullString("tagline_zh_hant").trim().ifEmpty { tagZhHans }
        val tagEn = obj.optNonNullString("tagline_en").trim().ifEmpty { tagZhHans }
        channels += PrismRadioChannel(
            id = id,
            nameZhHans = zhHans,
            nameZhHant = zhHant,
            nameEn = en,
            taglineZhHans = tagZhHans,
            taglineZhHant = tagZhHant,
            taglineEn = tagEn,
            usesDayparts = obj.optBoolean("uses_dayparts", false),
        )
    }

    val tracksJson = root.optJSONArray("tracks")
        ?: throw IllegalArgumentException("Radio catalog missing tracks array")
    require(tracksJson.length() >= RadioCatalogMinTracks) {
        "Radio catalog requires >= $RadioCatalogMinTracks tracks (got ${tracksJson.length()})"
    }

    val seenTrackIds = HashSet<String>(tracksJson.length())
    val tracks = ArrayList<PrismRadioCatalogTrack>(tracksJson.length())
    for (index in 0 until tracksJson.length()) {
        val obj = tracksJson.optJSONObject(index)
            ?: throw IllegalArgumentException("Radio catalog track[$index] is not an object")
        val id = obj.optNonNullString("id").trim()
        val title = obj.optNonNullString("title").trim()
        val artist = obj.optNonNullString("artist").trim()
        require(id.isNotEmpty() && title.isNotEmpty() && artist.isNotEmpty()) {
            "Radio catalog track[$index] missing required metadata"
        }
        require(
            !id.contains("audius", ignoreCase = true) &&
                !id.contains("http://", ignoreCase = true) &&
                !id.contains("https://", ignoreCase = true)
        ) {
            "Forbidden audius or URL track id in radio catalog: $id"
        }
        require(seenTrackIds.add(id)) { "Duplicate radio catalog track id: $id" }
        val durationMs = obj.optLong("duration_ms", -1L)
        require(durationMs > 0L) { "Invalid duration_ms for track $id" }
        val album = obj.optNonNullString("album").trim()
        val trackChannels = obj.optJSONArray("channels").strings()
        val dayparts = obj.optJSONArray("dayparts").strings()
        tracks += PrismRadioCatalogTrack(
            id = id,
            title = title,
            artist = artist,
            album = album,
            durationMs = durationMs,
            channels = trackChannels,
            dayparts = dayparts,
        )
    }

    return PrismRadioCatalog(
        schemaVersion = schemaVersion,
        scheduleAlgorithm = algorithm,
        timezone = timezone,
        channels = channels,
        tracks = tracks,
    )
}

internal fun parsePrismRadioCatalog(raw: String): PrismRadioCatalog {
    val root = JSONObject(raw.trimStart('\uFEFF'))
    val schemaVersion = root.optInt("schema_version", 0)
    require(schemaVersion == PRISM_RADIO_SCHEMA_VERSION) {
        "Unsupported radio catalog schema_version: $schemaVersion"
    }
    val algorithm = root.optNonNullString("schedule_algorithm").trim().ifEmpty { PRISM_RADIO_ALGORITHM }
    val timezone = root.optNonNullString("timezone").trim().ifEmpty { PRISM_RADIO_TIMEZONE }

    val channels = root.optJSONArray("channels").objects().mapNotNull { obj ->
        val id = obj.optNonNullString("id").trim().takeIf(String::isNotEmpty) ?: return@mapNotNull null
        val zhHans = obj.optNonNullString("name_zh_hans").trim().ifEmpty { id }
        val zhHant = obj.optNonNullString("name_zh_hant").trim().ifEmpty { zhHans }
        val en = obj.optNonNullString("name_en").trim().ifEmpty { zhHans }
        val tagZhHans = obj.optNonNullString("tagline_zh_hans").trim()
        val tagZhHant = obj.optNonNullString("tagline_zh_hant").trim().ifEmpty { tagZhHans }
        val tagEn = obj.optNonNullString("tagline_en").trim().ifEmpty { tagZhHans }
        PrismRadioChannel(
            id = id,
            nameZhHans = zhHans,
            nameZhHant = zhHant,
            nameEn = en,
            taglineZhHans = tagZhHans,
            taglineZhHant = tagZhHant,
            taglineEn = tagEn,
            usesDayparts = obj.optBoolean("uses_dayparts", false),
        )
    }

    val tracks = root.optJSONArray("tracks").objects().mapNotNull { obj ->
        val id = obj.optNonNullString("id").trim().takeIf(String::isNotEmpty) ?: return@mapNotNull null
        val title = obj.optNonNullString("title").trim().takeIf(String::isNotEmpty) ?: return@mapNotNull null
        val artist = obj.optNonNullString("artist").trim().takeIf(String::isNotEmpty) ?: return@mapNotNull null
        val album = obj.optNonNullString("album").trim()
        val durationMs = obj.optLong("duration_ms", PRISM_RADIO_MIN_DURATION_MS).coerceAtLeast(0L)
        val trackChannels = obj.optJSONArray("channels").strings()
        val dayparts = obj.optJSONArray("dayparts").strings()
        PrismRadioCatalogTrack(
            id = id,
            title = title,
            artist = artist,
            album = album,
            durationMs = durationMs,
            channels = trackChannels,
            dayparts = dayparts,
        )
    }

    return PrismRadioCatalog(
        schemaVersion = schemaVersion,
        scheduleAlgorithm = algorithm,
        timezone = timezone,
        channels = channels,
        tracks = tracks,
    )
}

private fun JSONArray?.strings(): List<String> =
    if (this == null) emptyList()
    else (0 until length()).mapNotNull { index ->
        optNonNullString(index).trim().takeIf(String::isNotEmpty)
    }

internal data class BootRadioCatalogLoad(
    val catalog: PrismRadioCatalog,
    val loadedFromCloudCache: Boolean,
)

internal class PrismRadioCatalogEngine(
    private val catalogProvider: () -> PrismRadioCatalog,
    private val bootLoader: (() -> BootRadioCatalogLoad)? = null,
) {
    private val loadLock = Any()
    private val activeCatalog = AtomicReference<PrismRadioCatalog?>(null)
    private val scheduleCache = ConcurrentHashMap<String, Pair<PrismRadioCatalog, HitsSchedule>>()

    @Volatile
    var loadedFromCloudCache: Boolean = false
        private set

    private fun ensureCatalog(): PrismRadioCatalog {
        activeCatalog.get()?.let { return it }
        return synchronized(loadLock) {
            activeCatalog.get() ?: run {
                val loaded = bootLoader?.invoke()
                val resolved = if (loaded != null) {
                    loadedFromCloudCache = loaded.loadedFromCloudCache
                    loaded.catalog
                } else {
                    catalogProvider()
                }
                activeCatalog.set(resolved)
                resolved
            }
        }
    }

    val catalog: PrismRadioCatalog get() = ensureCatalog()

    /** Atomically hot-swaps the active catalog and invalidates cached schedules. */
    fun updateCatalog(nextCatalog: PrismRadioCatalog, fromCloudCache: Boolean = true) {
        synchronized(loadLock) {
            activeCatalog.set(nextCatalog)
            loadedFromCloudCache = fromCloudCache
            scheduleCache.clear()
        }
    }

    fun channels(): List<PrismRadioChannel> = ensureCatalog().channels

    fun channelOrDefault(channelId: String?): PrismRadioChannel {
        val current = ensureCatalog()
        val target = channelId?.trim()?.takeIf(String::isNotEmpty) ?: PRISM_RADIO_DEFAULT_CHANNEL_ID
        return current.channels.firstOrNull { it.id == target }
            ?: current.channels.firstOrNull { it.id == PRISM_RADIO_DEFAULT_CHANNEL_ID }
            ?: current.channels.firstOrNull()
            ?: DefaultFallbackChannels.first()
    }

    fun generateSchedule(channelId: String?, now: Instant = Instant.now()): HitsSchedule {
        val beijingDate = now.atOffset(PRISM_RADIO_BEIJING_OFFSET).toLocalDate()
        return generateScheduleForDate(channelId, beijingDate)
    }

    fun generateScheduleForDate(channelId: String?, beijingDate: LocalDate): HitsSchedule {
        val current = ensureCatalog()
        val resolved = channelOrDefault(channelId)
        val cacheKey = "${resolved.id}:$beijingDate"
        val cached = scheduleCache[cacheKey]
        if (cached != null && cached.first === current) {
            return cached.second
        }
        val generated = generatePrismRadioSchedule(current, resolved.id, beijingDate)
        if (activeCatalog.get() === current) {
            if (scheduleCache.size >= 16) scheduleCache.clear()
            scheduleCache[cacheKey] = current to generated
        }
        return generated
    }

    companion object {
        @Volatile
        private var sharedInstance: PrismRadioCatalogEngine? = null

        val DefaultFallbackChannels: List<PrismRadioChannel> = listOf(
            PrismRadioChannel(
                id = "curated-fm",
                nameZhHans = "精选综合 FM",
                nameZhHant = "精選綜合 FM",
                nameEn = "Curated FM",
                taglineZhHans = "随北京时间变换早午晚与深夜氛围",
                taglineZhHant = "隨北京時間變換早午晚與深夜氛圍",
                taglineEn = "Daypart-curated vibes all day long",
                usesDayparts = true,
            ),
            PrismRadioChannel(
                id = "cpop-fm",
                nameZhHans = "华语金曲 FM",
                nameZhHant = "華語金曲 FM",
                nameEn = "Mandopop & Cantopop FM",
                taglineZhHans = "高口碑耐听华语与港乐经典",
                taglineZhHant = "高口碑耐聽華語與港樂經典",
                taglineEn = "Timeless Mandopop & Cantopop classics",
                usesDayparts = false,
            ),
            PrismRadioChannel(
                id = "western-fm",
                nameZhHans = "欧美流行 FM",
                nameZhHant = "歐美流行 FM",
                nameEn = "Global Pop & Classics FM",
                taglineZhHans = "高辨识度欧美流行与经典热单",
                taglineZhHant = "高辨識度歐美流行與經典熱單",
                taglineEn = "Iconic global pop & timeless hits",
                usesDayparts = false,
            ),
            PrismRadioChannel(
                id = "night-citypop-fm",
                nameZhHans = "深夜微醺 FM",
                nameZhHant = "深夜微醺 FM",
                nameEn = "Late Night & CityPop FM",
                taglineZhHans = "CityPop、日系精选与深夜 R&B 氛围",
                taglineZhHant = "CityPop、日系精選與深夜 R&B 氛圍",
                taglineEn = "CityPop, J-Pop gems & late-night R&B",
                usesDayparts = false,
            ),
        )

        private val EmergencyFallbackCatalog = PrismRadioCatalog(
            schemaVersion = PRISM_RADIO_SCHEMA_VERSION,
            scheduleAlgorithm = PRISM_RADIO_ALGORITHM,
            timezone = PRISM_RADIO_TIMEZONE,
            channels = DefaultFallbackChannels,
            tracks = listOf(
                PrismRadioCatalogTrack(
                    id = "fallback-qingtian",
                    title = "晴天",
                    artist = "周杰伦",
                    album = "叶惠美",
                    durationMs = 269_000L,
                    channels = listOf("curated-fm", "cpop-fm"),
                    dayparts = listOf("morning", "afternoon", "evening", "latenight"),
                ),
                PrismRadioCatalogTrack(
                    id = "fallback-blinding-lights",
                    title = "Blinding Lights",
                    artist = "The Weeknd",
                    album = "After Hours",
                    durationMs = 200_000L,
                    channels = listOf("curated-fm", "western-fm"),
                    dayparts = listOf("morning", "afternoon", "evening", "latenight"),
                ),
                PrismRadioCatalogTrack(
                    id = "fallback-plastic-love",
                    title = "Plastic Love",
                    artist = "竹内まりや",
                    album = "Variety",
                    durationMs = 295_000L,
                    channels = listOf("curated-fm", "night-citypop-fm"),
                    dayparts = listOf("evening", "latenight", "morning", "afternoon"),
                ),
            ),
        )

        /**
         * Cold-start boot priority:
         * (a) Valid cached cloud `radio-catalog-v1.json` on disk ->
         * (b) Bundled `assets/radio-catalog-v1.json` ->
         * (c) Minimal embedded fallback.
         */
        fun loadBootCatalog(
            cacheFile: File?,
            assetLoader: () -> String?,
        ): BootRadioCatalogLoad {
            if (cacheFile != null && cacheFile.isFile) {
                val length = cacheFile.length()
                if (length in 1L..RadioCatalogMaxBytes.toLong()) {
                    val cached = runCatching {
                        parseValidatedCloudRadioCatalog(cacheFile.readBytes())
                    }.getOrNull()
                    if (cached != null) {
                        return BootRadioCatalogLoad(cached, loadedFromCloudCache = true)
                    }
                }
            }
            val bundled = runCatching {
                assetLoader()?.let(::parsePrismRadioCatalog)
            }.getOrNull()
            if (bundled != null && bundled.channels.isNotEmpty() && bundled.tracks.isNotEmpty()) {
                return BootRadioCatalogLoad(bundled, loadedFromCloudCache = false)
            }
            return BootRadioCatalogLoad(EmergencyFallbackCatalog, loadedFromCloudCache = false)
        }

        fun fromBootLoader(
            cacheFile: File?,
            assetLoader: () -> String?,
        ): PrismRadioCatalogEngine = PrismRadioCatalogEngine(
            catalogProvider = { EmergencyFallbackCatalog },
            bootLoader = { loadBootCatalog(cacheFile, assetLoader) },
        )

        fun fromJson(raw: String): PrismRadioCatalogEngine =
            PrismRadioCatalogEngine(catalogProvider = { parsePrismRadioCatalog(raw) })

        fun forContext(context: Context): PrismRadioCatalogEngine {
            val app = context.applicationContext
            return sharedInstance ?: synchronized(this) {
                sharedInstance ?: fromBootLoader(
                    cacheFile = radioCatalogCacheFile(app),
                    assetLoader = {
                        runCatching {
                            app.assets.open(RadioCatalogAssetName).bufferedReader(Charsets.UTF_8).use { it.readText() }
                        }.getOrNull()
                    },
                ).also { sharedInstance = it }
            }
        }
    }
}
