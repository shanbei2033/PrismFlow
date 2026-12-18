package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.AtomicFile
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.text.Normalizer
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal class PortraitLookupException(
    val failure: OnlineLookupFailure,
    val status: Int? = null,
    val retryAfterMillis: Long? = null,
    val redirectHost: String? = null,
) : IOException()

internal data class PortraitLookupOutcome(
    val failure: OnlineLookupFailure,
    val status: Int? = null,
    val retryAfterMillis: Long? = null,
    val retryable: Boolean = failure == OnlineLookupFailure.RATE_LIMIT ||
        failure == OnlineLookupFailure.PARSE || failure == OnlineLookupFailure.TRANSIENT,
)

internal data class PortraitBackoffState(
    val attempts: Int,
    val cooldownDeadlineElapsedMs: Long,
    val failure: OnlineLookupFailure,
    val retryable: Boolean,
    val kind: PortraitBackoffKind,
)

internal enum class PortraitBackoffKind { TRANSIENT_PENDING, NO_MATCH_COOLDOWN, PERMANENT }

internal const val PORTRAIT_RETRY_BASE_DELAY_MS = 45_000L
internal const val PORTRAIT_RETRY_NO_MATCH_COOLDOWN_MS = 15 * 60_000L
internal const val PORTRAIT_RETRY_MAX_DELAY_MS = 24 * 60 * 60_000L
internal const val PORTRAIT_RETRY_MAX_ATTEMPTS = 4
internal const val PORTRAIT_BACKOFF_MAX_ENTRIES = 256

internal fun portraitRetryDelay(
    retryNumber: Int,
    retryAfterMillis: Long? = null,
    random: () -> Double = { Math.random() },
): Long {
    val exponent = (retryNumber.coerceAtLeast(1) - 1).coerceAtMost(20)
    val exponential = (PORTRAIT_RETRY_BASE_DELAY_MS * (1L shl exponent))
        .coerceAtMost(PORTRAIT_RETRY_MAX_DELAY_MS)
    val jittered = (exponential * (1.0 - RETRY_JITTER_FRACTION +
        2.0 * RETRY_JITTER_FRACTION * random().coerceIn(0.0, 1.0)))
        .toLong().coerceAtMost(PORTRAIT_RETRY_MAX_DELAY_MS)
    return maxOf(jittered, retryAfterMillis?.coerceAtLeast(0L) ?: 0L)
        .coerceAtMost(PORTRAIT_RETRY_MAX_DELAY_MS)
}

internal class PortraitBackoffCoordinator(
    private val clock: () -> Long,
    private val maxAttempts: Int = PORTRAIT_RETRY_MAX_ATTEMPTS,
    private val maxEntries: Int = PORTRAIT_BACKOFF_MAX_ENTRIES,
    private val random: () -> Double = { Math.random() },
) {
    private val entries = java.util.LinkedHashMap<String, PortraitBackoffState>(16, 0.75f, true)

    @Synchronized
    fun isDue(key: String, force: Boolean = false): Boolean {
        if (force) return true
        val state = entries[key] ?: return true
        return when (state.kind) {
            PortraitBackoffKind.TRANSIENT_PENDING -> state.attempts <= maxAttempts &&
                clock() >= state.cooldownDeadlineElapsedMs
            PortraitBackoffKind.NO_MATCH_COOLDOWN -> clock() >= state.cooldownDeadlineElapsedMs
            PortraitBackoffKind.PERMANENT -> false
        }
    }

    @Synchronized
    fun record(key: String, outcome: PortraitLookupOutcome): PortraitBackoffState {
        val now = clock()
        if (outcome.failure == OnlineLookupFailure.NONE) {
            entries.remove(key)
            return PortraitBackoffState(0, now, outcome.failure, false, PortraitBackoffKind.PERMANENT)
        }
        if (key !in entries && entries.size >= maxEntries) entries.remove(entries.keys.first())
        val previousAttempts = entries[key]?.attempts ?: 0
        val state = when {
            outcome.failure == OnlineLookupFailure.PERMISSION -> PortraitBackoffState(
                previousAttempts, Long.MAX_VALUE, outcome.failure, false, PortraitBackoffKind.PERMANENT,
            )
            outcome.failure == OnlineLookupFailure.NO_MATCH -> PortraitBackoffState(
                previousAttempts, deadline(now, PORTRAIT_RETRY_NO_MATCH_COOLDOWN_MS), outcome.failure, false,
                PortraitBackoffKind.NO_MATCH_COOLDOWN,
            )
            outcome.retryable && previousAttempts >= maxAttempts -> PortraitBackoffState(
                maxAttempts + 1, Long.MAX_VALUE, outcome.failure, false, PortraitBackoffKind.PERMANENT,
            )
            outcome.retryable -> {
                val attempts = previousAttempts + 1
                PortraitBackoffState(
                    attempts,
                    deadline(now, portraitRetryDelay(attempts, outcome.retryAfterMillis, random)),
                    outcome.failure,
                    true,
                    PortraitBackoffKind.TRANSIENT_PENDING,
                )
            }
            else -> PortraitBackoffState(
                previousAttempts, Long.MAX_VALUE, outcome.failure, false, PortraitBackoffKind.PERMANENT,
            )
        }
        entries[key] = state
        return state
    }

    @Synchronized
    fun clear(key: String) {
        entries.remove(key)
    }

    @Synchronized
    fun clearAll() {
        entries.clear()
    }

    @Synchronized
    fun state(key: String): PortraitBackoffState? = entries[key]

    private fun deadline(now: Long, delay: Long): Long =
        if (now > Long.MAX_VALUE - delay) Long.MAX_VALUE else now + delay
}

internal suspend fun recordPortraitLookup(
    provider: String,
    clock: () -> Long,
    finalizeRetry: (PortraitLookupOutcome) -> String,
    lookup: suspend () -> OnlineLookupFailure,
): PortraitLookupOutcome {
    val startedAt = clock()
    var redirectHost: String? = null
    var parse = "n/a"
    val outcome = try {
        PortraitLookupOutcome(lookup())
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (failure: PortraitLookupException) {
        redirectHost = failure.redirectHost
        parse = if (failure.failure == OnlineLookupFailure.PARSE) "invalid" else "n/a"
        PortraitLookupOutcome(failure.failure, failure.status, failure.retryAfterMillis)
    } catch (_: org.json.JSONException) {
        parse = "invalid"
        PortraitLookupOutcome(OnlineLookupFailure.PARSE)
    } catch (_: Exception) {
        PortraitLookupOutcome(OnlineLookupFailure.TRANSIENT)
    }
    val retry = finalizeRetry(outcome)
    OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(
        provider = provider,
        status = outcome.status,
        redirectHost = redirectHost,
        parse = parse,
        cache = "miss",
        retry = retry,
        elapsedMs = (clock() - startedAt).coerceAtLeast(0L),
        failure = outcome.failure,
    ))
    return outcome
}

/**
 * Portrait lookups use the shared Online Materials control. The optional TheAudioDB
 * fallback additionally requires the private artwork build flag.
 * Disabling the shared control or going offline forbids subsequent network activity.
 * Only a single artist's name is sent; never local filenames, track tags or a library list.
 */
internal class ArtistPortraitRepository(context: Context) {
    private val app = context.applicationContext
    private val cache = File(app.cacheDir, "artist-portraits-v1")
    private val manual = File(app.filesDir, "artist-portraits-manual")
    internal data class Option(val cachedUri: String, val source: PortraitSource)
    private fun portraitName(name: String) = sha256(artistPortraitKey(name)) + ".jpg"
    private fun usable(file: File): String? {
        if (!usableArtworkFile(file)) return null
        return Uri.fromFile(file).toString()
    }
    private fun sources(key: String) = orderedPortraitSources(key) +
        if (SupplementalArt.enabled(app)) listOf(PortraitSource.TheAudioDB) else emptyList()
    private fun allowed(source: PortraitSource) =
        hasOptIn() && (source != PortraitSource.TheAudioDB || SupplementalArt.enabled(app))
    private suspend fun portraits(query: String, key: String, source: PortraitSource, manual: Boolean): List<String>? {
        if (!allowed(source)) return null
        if (source == PortraitSource.TheAudioDB) return when (val result = SupplementalArt.image(app,query)) {
            is SupplementalArtImageResult.Found -> listOf(result.url)
            is SupplementalArtImageResult.Failed -> throw PortraitLookupException(
                result.failure, result.status, result.retryAfterMillis,
            )
            SupplementalArtImageResult.NoMatch -> emptyList()
            SupplementalArtImageResult.Unavailable -> throw PortraitLookupException(OnlineLookupFailure.TRANSIENT)
            SupplementalArtImageResult.Skipped -> throw PortraitLookupException(OnlineLookupFailure.PERMISSION)
        }
        return extractArtistPortraits(readPortraitSearch(query,source),key,source,manual)
    }
    // Unlike a cell-local counter, this survives scroll, rotation and navigation. Coil's
    // memory cache has the same lifetime; disk contains the atomically replaced JPEG.
    fun imageVersion(uri: String?): Int = uri?.let { versions[it] } ?: 0

    suspend fun manualUri(name: String): String? = withContext(Dispatchers.IO) { usable(File(manual, portraitName(name))) }
    suspend fun replaceFromPhone(name: String, photo: Uri) = withContext(Dispatchers.IO) {
        saveManual(name, AndroidMetadataCover.decode(app.contentResolver,photo))
    }
    suspend fun replaceFromCandidate(name: String, option: Option) = withContext(Dispatchers.IO) {
        val nameFromUri = Uri.parse(option.cachedUri).lastPathSegment ?: throw IOException("艺人头像不可用。")
        if (!nameFromUri.matches(Regex("[a-f0-9]{64}\\.jpg"))) throw IOException("艺人头像不可用。")
        val file = File(cache,nameFromUri)
        if (!usableArtworkFile(file)) throw IOException("艺人头像不可用。")
        saveManual(name,file.readBytes())
    }
    suspend fun discardManual(name: String) = withContext(Dispatchers.IO) {
        synchronized(diskGate) {
            val file = File(manual,portraitName(name))
            AtomicFile(file).delete()
            versions.remove(Uri.fromFile(file).toString())
        }
    }
    private fun saveManual(name: String, bytes: ByteArray): String = synchronized(diskGate) {
        require(bytes.size in 10..4_194_304)
        manual.mkdirs()
        val file = File(manual,portraitName(name))
        val output = AtomicFile(file)
        val stream = output.startWrite()
        try { stream.write(bytes); output.finishWrite(stream) }
        catch (failure: Throwable) { output.failWrite(stream); throw failure }
        if (!file.isFile || file.length() != bytes.size.toLong()) throw IOException("头像保存失败。")
        Uri.fromFile(file).toString().also { versions[it] = generation.incrementAndGet() }
    }

    fun hasOptIn() = OnlineMaterials.enabled(app)

    suspend fun resolve(name: String, online: Boolean, refresh: Boolean = false): String? = withContext(Dispatchers.IO) {
        val key = artistPortraitKey(name)
        if (key.length !in 1..120 || key in setOf("群星","various artists","unknown artist","未知艺术家","未知艺人")) {
            return@withContext null
        }
        usable(File(manual, portraitName(name)))?.let { return@withContext it }
        val file = File(cache, portraitName(name))
        fun hit(): String? = usable(file)?.also { file.setLastModified(System.currentTimeMillis()) }
        if (!refresh) hit()?.let { return@withContext it }
        if (!online || !hasOptIn()) return@withContext hit()
        permits.withPermit {
            currentCoroutineContext().ensureActive()
            if (!refresh) hit()?.let { return@withPermit it }
            if (!hasOptIn()) return@withPermit hit()
            val query = networkHint(name) ?: return@withPermit hit()
            val epoch = portraitBackoffEpoch.get()
            for (source in sources(key)) {
                currentCoroutineContext().ensureActive()
                if (!hasOptIn()) return@withPermit null
                val backoffKey = "$key|${source.diagnosticName()}"
                if (!portraitBackoff.isDue(backoffKey, force = refresh)) continue
                var stored = false
                val outcome = recordPortraitLookup(
                    source.diagnosticName(),
                    { android.os.SystemClock.elapsedRealtime() },
                    finalizeRetry = { result ->
                        if (epoch == portraitBackoffEpoch.get()) {
                            val state = portraitBackoff.record(backoffKey, result)
                            when {
                                state.kind == PortraitBackoffKind.TRANSIENT_PENDING -> "scheduled"
                                result.retryable -> "exhausted"
                                else -> "none"
                            }
                        } else "none"
                    },
                ) {
                    val results = portraits(query,key,source,false)
                        ?: throw PortraitLookupException(OnlineLookupFailure.PARSE)
                    if (results.isEmpty()) return@recordPortraitLookup OnlineLookupFailure.NO_MATCH
                    var lastFailure: PortraitLookupException? = null
                    for (url in results.take(2)) {
                        currentCoroutineContext().ensureActive()
                        if (!allowed(source)) throw PortraitLookupException(OnlineLookupFailure.PERMISSION)
                        try {
                            val body = readHttps(url, IMAGE_LIMIT, source, image = true)
                            currentCoroutineContext().ensureActive()
                            if (storePortrait(file, body)) {
                                stored = true
                                return@recordPortraitLookup OnlineLookupFailure.NONE
                            }
                            lastFailure = PortraitLookupException(OnlineLookupFailure.PARSE, status = 200)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (failure: PortraitLookupException) {
                            lastFailure = failure
                        } catch (_: Exception) {
                            lastFailure = PortraitLookupException(OnlineLookupFailure.TRANSIENT)
                        }
                    }
                    throw lastFailure ?: PortraitLookupException(OnlineLookupFailure.PARSE)
                }
                if (stored) hit()?.let {
                    return@withPermit it
                }
            }
            hit()
        }
    }

    // Restore user choice without sending any local tags. Results advertised for manual
    // selection are decoded from allowed hosts before the image view can display them.
    suspend fun artistOptions(name: String, online: Boolean): List<Option> = withContext(Dispatchers.IO) {
        val query = networkHint(name) ?: return@withContext emptyList()
        if (!online || !hasOptIn()) return@withContext emptyList()
        val key = artistPortraitKey(name)
        permits.withPermit {
            val found = mutableListOf<Option>()
            for (source in sources(key)) {
                currentCoroutineContext().ensureActive()
                if (!hasOptIn()) break
                val urls = try { portraits(query,key,source,true).orEmpty() }
                    catch (cancelled: CancellationException) { throw cancelled }
                    catch (_: Exception) { emptyList() }
                for (url in urls.take(4)) {
                    currentCoroutineContext().ensureActive()
                    if (!allowed(source)) break
                    val file = File(cache,sha256("option:" + url) + ".jpg")
                    val cached = usable(file)
                    if (cached != null) {
                        file.setLastModified(System.currentTimeMillis())
                        found += Option(cached,source)
                        continue
                    }
                    val bytes = try { readHttps(url,IMAGE_LIMIT,source,true) }
                        catch (cancelled: CancellationException) { throw cancelled }
                        catch (_: Exception) { null } ?: continue
                    if (!allowed(source)) break
                    try {
                        if (storePortrait(file, bytes)) usable(file)?.let { found += Option(it,source) }
                    } catch (cancelled: CancellationException) { throw cancelled }
                      catch (_: Exception) { continue }
                }
            }
            found.distinctBy { it.cachedUri }
        }
    }
    private suspend fun readPortraitSearch(query: String, source: PortraitSource): JSONObject {
        val encoded = URLEncoder.encode(query, Charsets.UTF_8.name())
        val url = when (source) {
            PortraitSource.NetEase -> "https://music.163.com/api/cloudsearch/pc?s=$encoded&type=100&limit=10&offset=0"
            PortraitSource.TheAudioDB -> error("Use the private artwork supplemental client")
            PortraitSource.Deezer -> "https://api.deezer.com/search/artist?q=$encoded&limit=10"
        }
        return JSONObject(readHttps(url,JSON_LIMIT,source,image = false).decodeToString())
    }

    private fun storePortrait(file: File, bytes: ByteArray): Boolean {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val edge = maxOf(bounds.outWidth, bounds.outHeight)
        if (bounds.outWidth < 32 || bounds.outHeight < 32 || edge > 8_192 ||
            bounds.outWidth.toLong() * bounds.outHeight > 20_000_000) return false
        var step = 1
        while (edge / step > 640) step *= 2
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size,
            BitmapFactory.Options().apply { inSampleSize = step }) ?: return false
        try {
            synchronized(diskGate) {
                cache.mkdirs()
                val atomic = AtomicFile(file)
                val out = atomic.startWrite()
                try {
                    if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 87, out)) throw IOException("Portrait encode failed")
                    atomic.finishWrite(out)
                } catch (error: Throwable) {
                    atomic.failWrite(out)
                    throw error
                }
                versions[Uri.fromFile(file).toString()] = generation.incrementAndGet()
                val rows = cache.listFiles { child -> child.isFile && child.extension == "jpg" }.orEmpty()
                var size = rows.sumOf(File::length)
                var count = rows.size
                for (old in rows.filter { it != file }.sortedBy(File::lastModified)) {
                    if (size <= 24 * 1024 * 1024L && count <= 256) break
                    val length = old.length()
                    if (old.delete()) {
                        versions.remove(Uri.fromFile(old).toString())
                        size -= length; count--
                    }
                }
            }
            return true
        } finally { bitmap.recycle() }
    }

    private companion object {
        const val JSON_LIMIT = 512 * 1024
        const val IMAGE_LIMIT = 2 * 1024 * 1024
        val permits = Semaphore(2)
        val diskGate = Any()
        val versions = ConcurrentHashMap<String,Int>()
        val generation = AtomicInteger()
        fun sha256(value: String) = MessageDigest.getInstance("SHA-256").digest(value.encodeToByteArray())
            .joinToString("") { "%02x".format(Locale.ROOT,it.toInt() and 255) }
    }
}

private val portraitBackoff = PortraitBackoffCoordinator(clock = { android.os.SystemClock.elapsedRealtime() })
private val portraitBackoffEpoch = AtomicInteger()
internal fun resetPortraitBackoff() {
    portraitBackoffEpoch.incrementAndGet()
    portraitBackoff.clearAll()
}

internal enum class PortraitSource { NetEase, Deezer, TheAudioDB }
private fun PortraitSource.diagnosticName() = when (this) {
    PortraitSource.NetEase -> "netease-portrait"
    PortraitSource.Deezer -> "deezer-portrait"
    PortraitSource.TheAudioDB -> "audiodb-portrait"
}
internal fun orderedPortraitSources(key: String, country: String = Locale.getDefault().country): List<PortraitSource> =
    if (country.equals("CN",true) || key.any { it.code > 127 }) listOf(PortraitSource.NetEase, PortraitSource.Deezer)
    else listOf(PortraitSource.Deezer, PortraitSource.NetEase)

internal fun artistPortraitKey(name: String) = Normalizer.normalize(name, Normalizer.Form.NFKC).trim()
    .replace(Regex("\\s+"), " ").lowercase(Locale.ROOT)

/** null means transport/data problem, empty means no defensible exact portrait. */
internal fun extractArtistPortraits(json: JSONObject, normalizedArtist: String, source: PortraitSource, manual: Boolean = false): List<String>? {
    val artists = when (source) {
        PortraitSource.NetEase -> {
            if (json.optInt("code", 200) != 200) return null
            val result = json.optJSONObject("result") ?: return null
            result.optJSONArray("artists") ?: return emptyList()
        }
        PortraitSource.TheAudioDB -> return parseAudioDbImage(json,normalizedArtist,null)?.let { listOf(it) }
        PortraitSource.Deezer -> json.optJSONArray("data") ?: return null
    }
    val exact = (0 until minOf(artists.length(), 20)).mapNotNull { artists.optJSONObject(it) }
        .filter { artistPortraitKey(it.optString("name")) == normalizedArtist }
        .distinctBy { it.optString("id").takeIf(String::isNotBlank) ?: it.toString() }
    // Ambiguous identities are better left as initials than silently using a different person.
    if (!manual && exact.size != 1) return emptyList()
    val keys = when (source) {
        PortraitSource.NetEase -> listOf("picUrl","img1v1Url")
        PortraitSource.Deezer -> listOf("picture_big","picture_medium")
        PortraitSource.TheAudioDB -> return null
    }
    return exact.flatMap { artist -> keys.mapNotNull { key -> portraitUrl(artist.optString(key), source) } }.distinct()
}

internal fun portraitUrl(value: String, source: PortraitSource): String? {
    val parsed = try { URI(value) } catch (_: Exception) { return null }
    val host = parsed.host?.lowercase(Locale.ROOT) ?: return null
    val domain = when (source) {
        PortraitSource.NetEase -> "music.126.net"
        PortraitSource.Deezer -> "dzcdn.net"
        PortraitSource.TheAudioDB -> return publicImageUrl(value,true)
    }
    if (host != domain && !host.endsWith(".$domain")) return null
    if (parsed.scheme !in setOf("http","https") || parsed.userInfo != null || parsed.port !in setOf(-1,80,443)) return null
    val path = parsed.rawPath.orEmpty()
    if (path.isBlank() || path == "/" || path.contains("/artist//") ||
        path.endsWith("/18686200114669622.jpg") || path.endsWith("/5639395138885805.jpg")) return null
    // Keep provider-escaped signed paths/queries intact; upgrade old CDN URLs to HTTPS.
    val query = parsed.rawQuery ?: if (source == PortraitSource.NetEase) "param=480y480" else null
    return "https://$host$path" + (query?.let { "?$it" } ?: "")
}

private suspend fun readHttps(initial: String, maxBytes: Int, source: PortraitSource, image: Boolean): ByteArray {
    var url = initial
    repeat(3) {
        currentCoroutineContext().ensureActive()
        val current = URL(url)
        if (current.protocol != "https") throw PortraitLookupException(OnlineLookupFailure.TRANSIENT)
        val connection = current.openConnection() as HttpURLConnection
        var status: Int? = null
        var redirectHost: String? = null
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 2_800
            connection.readTimeout = 3_400
            connection.setRequestProperty("User-Agent", "PrismFlow/0.1 (https://github.com/shanbei2033/PrismWave)")
            connection.setRequestProperty("Accept", if (image) "image/*" else "application/json")
            if (source == PortraitSource.NetEase && !image)
                connection.setRequestProperty("Referer", "https://music.163.com/")
            status = connection.responseCode
            redirectHost = connection.getHeaderField("Location")?.let { location ->
                runCatching { URI(url).resolve(location).host }.getOrNull()
            }
            if (status in 300..399 && image) {
                val location = connection.getHeaderField("Location")
                    ?: throw PortraitLookupException(OnlineLookupFailure.TRANSIENT, status, redirectHost = redirectHost)
                url = portraitUrl(URI(url).resolve(location).toASCIIString(), source)
                    ?: throw PortraitLookupException(OnlineLookupFailure.PARSE, status, redirectHost = redirectHost)
                return@repeat
            }
            if (status != 200 || connection.contentLengthLong > maxBytes) {
                val failure = if (status == 200) OnlineLookupFailure.PARSE else onlineLookupFailure(status)
                val retryAfter = if (status == 429 || status == 503)
                    parseRetryAfterMilliseconds(connection.getHeaderField("Retry-After"), System.currentTimeMillis())
                else null
                throw PortraitLookupException(failure, status, retryAfter, redirectHost)
            }
            val body = connection.inputStream.use { stream ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(8_192)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val count = stream.read(buffer)
                    if (count < 0) break
                    if (count == 0 || out.size() + count > maxBytes) throw IOException("Invalid portrait response")
                    out.write(buffer,0,count)
                }
                out.toByteArray()
            }
            return body
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: PortraitLookupException) {
            throw failure
        } catch (failure: Exception) {
            throw PortraitLookupException(
                OnlineLookupFailure.TRANSIENT,
                status,
                redirectHost = redirectHost,
            )
        } finally { connection.disconnect() }
    }
    throw IOException("Too many portrait redirects")
}
