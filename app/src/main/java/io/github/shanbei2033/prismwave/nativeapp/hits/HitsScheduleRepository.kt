package io.github.shanbei2033.prismwave.nativeapp.hits

import android.content.Context
import io.github.shanbei2033.prismwave.nativeapp.catalog.optNonNullString
import io.github.shanbei2033.prismwave.nativeapp.playback.virtualOnlineUri
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URI
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject

class HitsScheduleRepository(
    private val fetch: suspend (String) -> String = ::fetchHitsResource
) {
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

private const val RadioCatalogAssetName = "radio-catalog-v1.json"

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

internal class PrismRadioCatalogEngine(
    private val catalogProvider: () -> PrismRadioCatalog,
) {
    private val cachedCatalog: PrismRadioCatalog by lazy(LazyThreadSafetyMode.PUBLICATION) {
        catalogProvider()
    }

    val catalog: PrismRadioCatalog get() = cachedCatalog

    fun channels(): List<PrismRadioChannel> = cachedCatalog.channels

    fun channelOrDefault(channelId: String?): PrismRadioChannel {
        val target = channelId?.trim()?.takeIf(String::isNotEmpty) ?: PRISM_RADIO_DEFAULT_CHANNEL_ID
        return cachedCatalog.channels.firstOrNull { it.id == target }
            ?: cachedCatalog.channels.firstOrNull { it.id == PRISM_RADIO_DEFAULT_CHANNEL_ID }
            ?: cachedCatalog.channels.firstOrNull()
            ?: DefaultFallbackChannels.first()
    }

    fun generateSchedule(channelId: String?, now: Instant = Instant.now()): HitsSchedule {
        val resolved = channelOrDefault(channelId)
        val beijingDate = now.atOffset(PRISM_RADIO_BEIJING_OFFSET).toLocalDate()
        return generatePrismRadioSchedule(cachedCatalog, resolved.id, beijingDate)
    }

    fun generateScheduleForDate(channelId: String?, beijingDate: LocalDate): HitsSchedule {
        val resolved = channelOrDefault(channelId)
        return generatePrismRadioSchedule(cachedCatalog, resolved.id, beijingDate)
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

        fun fromJson(raw: String): PrismRadioCatalogEngine =
            PrismRadioCatalogEngine { parsePrismRadioCatalog(raw) }

        fun forContext(context: Context): PrismRadioCatalogEngine {
            val app = context.applicationContext
            return sharedInstance ?: synchronized(this) {
                sharedInstance ?: PrismRadioCatalogEngine {
                    runCatching {
                        app.assets.open(RadioCatalogAssetName).bufferedReader(Charsets.UTF_8).use { it.readText() }
                    }.mapCatching(::parsePrismRadioCatalog).getOrDefault(EmergencyFallbackCatalog)
                }.also { sharedInstance = it }
            }
        }
    }
}
