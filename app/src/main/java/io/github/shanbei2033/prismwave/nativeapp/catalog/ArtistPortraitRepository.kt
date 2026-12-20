package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.AtomicFile
import android.util.LruCache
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
    private suspend fun portraits(
        queries: List<String>,
        key: String,
        source: PortraitSource,
        manual: Boolean,
        deadlineElapsedMs: Long,
    ): List<String>? {
        if (!allowed(source)) return null
        if (source == PortraitSource.TheAudioDB) {
            var sawSuccess = false
            var lastFailure: PortraitLookupException? = null
            for (query in queries) {
                currentCoroutineContext().ensureActive()
                val remaining = remainingOperationTimeout(deadlineElapsedMs, android.os.SystemClock.elapsedRealtime())
                    ?: throw lastFailure ?: PortraitLookupException(OnlineLookupFailure.TRANSIENT)
                val result = kotlinx.coroutines.withTimeoutOrNull(remaining) { SupplementalArt.image(app, query) }
                    ?: throw lastFailure ?: PortraitLookupException(OnlineLookupFailure.TRANSIENT)
                when (result) {
                    is SupplementalArtImageResult.Found -> return listOf(result.url)
                    is SupplementalArtImageResult.Failed -> lastFailure = PortraitLookupException(
                        result.failure, result.status, result.retryAfterMillis,
                    )
                    SupplementalArtImageResult.NoMatch -> sawSuccess = true
                    SupplementalArtImageResult.Unavailable -> lastFailure = PortraitLookupException(OnlineLookupFailure.TRANSIENT)
                    SupplementalArtImageResult.Skipped -> throw PortraitLookupException(OnlineLookupFailure.PERMISSION)
                }
            }
            if (sawSuccess) return emptyList()
            throw lastFailure ?: PortraitLookupException(OnlineLookupFailure.TRANSIENT)
        }
        val collected = linkedSetOf<String>()
        var sawSuccess = false
        var lastFailure: PortraitLookupException? = null
        var timedOut = false
        for (query in queries) {
            currentCoroutineContext().ensureActive()
            if (remainingOperationTimeout(deadlineElapsedMs, android.os.SystemClock.elapsedRealtime()) == null) {
                timedOut = true
                break
            }
            try {
                val matched = extractArtistPortraits(
                    readPortraitSearch(query, source, deadlineElapsedMs),
                    key,
                    source,
                    manual,
                )
                if (matched == null) {
                    lastFailure = PortraitLookupException(OnlineLookupFailure.PARSE)
                    continue
                }
                sawSuccess = true
                if (matched.isNotEmpty()) {
                    collected += matched
                    if (!manual) return collected.toList()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: PortraitLookupException) {
                lastFailure = failure
                if (failure.failure == OnlineLookupFailure.RATE_LIMIT || failure.failure == OnlineLookupFailure.PERMISSION) {
                    break
                }
            }
        }
        if (collected.isNotEmpty()) return collected.toList()
        if (sawSuccess) return emptyList()
        throw lastFailure ?: PortraitLookupException(
            if (timedOut) OnlineLookupFailure.TRANSIENT else OnlineLookupFailure.PARSE,
        )
    }
    // Unlike a cell-local counter, this survives scroll, rotation and navigation. Coil's
    // memory cache has the same lifetime; disk contains the atomically replaced JPEG.
    fun imageVersion(uri: String?): Int = uri?.let { versions[it] } ?: 0

    /** Fast non-suspending Frame-0 lookup from the process-level index & file stat (no BitmapFactory). */
    fun cachedLocalUriSync(name: String): String? {
        val key = artistPortraitKey(name)
        if (key.isBlank()) return null
        portraitIndex[key]?.let { indexed ->
            val path = Uri.parse(indexed).path
            if (path != null && File(path).run { isFile && length() in 10L..4_194_304L }) {
                return indexed
            }
            portraitIndex.remove(key, indexed)
        }
        val fileName = sha256(key) + ".jpg"
        val manualFile = File(manual, fileName)
        if (manualFile.isFile && manualFile.length() in 10L..4_194_304L) {
            return Uri.fromFile(manualFile).toString().also { portraitIndex[key] = it }
        }
        val cacheFile = File(cache, fileName)
        if (cacheFile.isFile && cacheFile.length() in 10L..4_194_304L) {
            return Uri.fromFile(cacheFile).toString().also { portraitIndex[key] = it }
        }
        return null
    }

    fun cachedBitmapSync(uri: String?): Bitmap? = uri?.let {
        portraitBitmaps.get(bitmapCacheKey(it, imageVersion(it)))?.takeIf { bmp -> !bmp.isRecycled }
    }

    fun rememberDecodedBitmap(uri: String, bitmap: Bitmap) {
        if (!bitmap.isRecycled) {
            portraitBitmaps.put(bitmapCacheKey(uri, imageVersion(uri)), bitmap)
        }
    }

    fun preloadCachedPortraits(names: Iterable<String>): Map<String, Pair<String, Int>> {
        val result = LinkedHashMap<String, Pair<String, Int>>()
        for (name in names) {
            val key = artistPortraitKey(name)
            if (key.isBlank() || key in result) continue
            val uri = cachedLocalUriSync(name) ?: continue
            result[key] = uri to imageVersion(uri)
        }
        return result
    }

    suspend fun warmIndex(names: Collection<String> = emptyList()) = withContext(Dispatchers.IO) {
        val filesByHash = LinkedHashMap<String, File>()
        cache.listFiles { f -> f.isFile && f.extension == "jpg" && f.length() in 10L..4_194_304L }
            ?.forEach { filesByHash[it.name] = it }
        manual.listFiles { f -> f.isFile && f.extension == "jpg" && f.length() in 10L..4_194_304L }
            ?.forEach { filesByHash[it.name] = it }
        var decoded = 0
        for (name in names) {
            currentCoroutineContext().ensureActive()
            val key = artistPortraitKey(name)
            if (key.isBlank()) continue
            val file = filesByHash[sha256(key) + ".jpg"] ?: continue
            val uri = Uri.fromFile(file).toString()
            portraitIndex[key] = uri
            if (decoded < 36 && cachedBitmapSync(uri) == null) {
                decodePortraitThumbnail(file)?.let { bmp ->
                    rememberDecodedBitmap(uri, bmp)
                    decoded++
                }
            }
        }
    }

    private fun decodePortraitThumbnail(file: File): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val edge = maxOf(bounds.outWidth, bounds.outHeight)
        if (bounds.outWidth < 32 || bounds.outHeight < 32 || edge > 8_192) return null
        var sample = 1
        while (edge / sample > 360) sample *= 2
        return BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    suspend fun manualUri(name: String): String? = withContext(Dispatchers.IO) { usable(File(manual, portraitName(name))) }
    suspend fun cachedLocalUri(name: String): String? = withContext(Dispatchers.IO) {
        (usable(File(manual, portraitName(name))) ?: usable(File(cache, portraitName(name)))).also { uri ->
            val key = artistPortraitKey(name)
            if (key.isNotBlank()) {
                if (uri != null) portraitIndex[key] = uri else portraitIndex.remove(key)
            }
        }
    }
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
            val uri = Uri.fromFile(file).toString()
            AtomicFile(file).delete()
            versions.remove(uri)
            portraitIndex.remove(artistPortraitKey(name))
            portraitBitmaps.evictAll()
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
        Uri.fromFile(file).toString().also { uri ->
            val ver = generation.incrementAndGet()
            versions[uri] = ver
            portraitIndex[artistPortraitKey(name)] = uri
            decodePortraitThumbnail(file)?.let { bmp -> portraitBitmaps.put(bitmapCacheKey(uri, ver), bmp) }
        }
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
            val deadline = android.os.SystemClock.elapsedRealtime() + ARTIST_PORTRAIT_LOOKUP_TIMEOUT_MS
            currentCoroutineContext().ensureActive()
            if (!refresh) hit()?.let { return@withPermit it }
            if (!hasOptIn()) return@withPermit hit()
            val queries = artistPortraitQueries(name)
            if (queries.isEmpty()) return@withPermit hit()
            val epoch = portraitBackoffEpoch.get()
            for (source in sources(key)) {
                currentCoroutineContext().ensureActive()
                if (remainingOperationTimeout(deadline, android.os.SystemClock.elapsedRealtime()) == null) break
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
                    val results = portraits(queries, key, source, false, deadline)
                        ?: throw PortraitLookupException(OnlineLookupFailure.PARSE)
                    if (results.isEmpty()) return@recordPortraitLookup OnlineLookupFailure.NO_MATCH
                    var lastFailure: PortraitLookupException? = null
                    for (url in results.take(2)) {
                        currentCoroutineContext().ensureActive()
                        if (remainingOperationTimeout(deadline, android.os.SystemClock.elapsedRealtime()) == null) {
                            lastFailure = PortraitLookupException(OnlineLookupFailure.TRANSIENT)
                            break
                        }
                        if (!allowed(source)) throw PortraitLookupException(OnlineLookupFailure.PERMISSION)
                        try {
                            val body = readHttps(url, IMAGE_LIMIT, source, image = true, deadlineElapsedMs = deadline)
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
                if (stored) hit()?.let { uri ->
                    portraitIndex[key] = uri
                    return@withPermit uri
                }
            }
            hit()
        }
    }

    // Restore user choice without sending any local tags. Results advertised for manual
    // selection are decoded from allowed hosts before the image view can display them.
    suspend fun artistOptions(name: String, online: Boolean): List<Option> = withContext(Dispatchers.IO) {
        val queries = artistPortraitQueries(name)
        if (queries.isEmpty() || !online || !hasOptIn()) return@withContext emptyList()
        val key = artistPortraitKey(name)
        permits.withPermit {
            val deadline = android.os.SystemClock.elapsedRealtime() + ARTIST_PORTRAIT_LOOKUP_TIMEOUT_MS
            val found = mutableListOf<Option>()
            for (source in sources(key)) {
                currentCoroutineContext().ensureActive()
                if (remainingOperationTimeout(deadline, android.os.SystemClock.elapsedRealtime()) == null) break
                if (!hasOptIn()) break
                val urls = try { portraits(queries, key, source, true, deadline).orEmpty() }
                    catch (cancelled: CancellationException) { throw cancelled }
                    catch (_: Exception) { emptyList() }
                for (url in urls.take(4)) {
                    currentCoroutineContext().ensureActive()
                    if (remainingOperationTimeout(deadline, android.os.SystemClock.elapsedRealtime()) == null) break
                    if (!allowed(source)) break
                    val file = File(cache,sha256("option:" + url) + ".jpg")
                    val cached = usable(file)
                    if (cached != null) {
                        file.setLastModified(System.currentTimeMillis())
                        found += Option(cached,source)
                        continue
                    }
                    val bytes = try { readHttps(url, IMAGE_LIMIT, source, true, deadline) }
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
    private suspend fun readPortraitSearch(query: String, source: PortraitSource, deadlineElapsedMs: Long): JSONObject {
        val encoded = URLEncoder.encode(query, Charsets.UTF_8.name())
        val url = when (source) {
            PortraitSource.NetEase -> "https://music.163.com/api/cloudsearch/pc?s=$encoded&type=100&limit=10&offset=0"
            PortraitSource.QqMusic -> "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=$encoded&format=json"
            PortraitSource.TheAudioDB -> error("Use the private artwork supplemental client")
            PortraitSource.Deezer -> "https://api.deezer.com/search/artist?q=$encoded&limit=10"
        }
        return JSONObject(readHttps(
            url, JSON_LIMIT, source, image = false, deadlineElapsedMs = deadlineElapsedMs,
        ).decodeToString())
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
                val uri = Uri.fromFile(file).toString()
                val ver = generation.incrementAndGet()
                versions[uri] = ver
                decodePortraitThumbnail(file)?.let { bmp -> portraitBitmaps.put(bitmapCacheKey(uri, ver), bmp) }
                val rows = cache.listFiles { child -> child.isFile && child.extension == "jpg" }.orEmpty()
                var size = rows.sumOf(File::length)
                var count = rows.size
                for (old in rows.filter { it != file }.sortedBy(File::lastModified)) {
                    if (size <= 24 * 1024 * 1024L && count <= 256) break
                    val length = old.length()
                    if (old.delete()) {
                        val oldUri = Uri.fromFile(old).toString()
                        versions.remove(oldUri)
                        portraitIndex.entries.removeAll { it.value == oldUri }
                        size -= length; count--
                    }
                }
            }
            return true
        } finally { bitmap.recycle() }
    }

    internal companion object {
        const val JSON_LIMIT = 512 * 1024
        const val IMAGE_LIMIT = 4 * 1024 * 1024
        val permits = Semaphore(6)
        val diskGate = Any()
        val versions = ConcurrentHashMap<String,Int>()
        val portraitIndex = ConcurrentHashMap<String, String>()
        val portraitBitmaps = object : LruCache<String, Bitmap>(16 * 1024 * 1024) {
            override fun sizeOf(key: String, value: Bitmap): Int = value.allocationByteCount.coerceAtLeast(1)
        }
        val generation = AtomicInteger()
        fun bitmapCacheKey(uri: String, version: Int) = "$uri#$version"
        fun clearMemoryIndex() {
            portraitIndex.clear()
            portraitBitmaps.evictAll()
        }
        fun sha256(value: String) = MessageDigest.getInstance("SHA-256").digest(value.encodeToByteArray())
            .joinToString("") { "%02x".format(Locale.ROOT,it.toInt() and 255) }
    }
}

internal fun clearPortraitMemoryCache() {
    ArtistPortraitRepository.clearMemoryIndex()
}

private val portraitBackoff = PortraitBackoffCoordinator(clock = { android.os.SystemClock.elapsedRealtime() })
private val portraitBackoffEpoch = AtomicInteger()
internal fun resetPortraitBackoff() {
    portraitBackoffEpoch.incrementAndGet()
    portraitBackoff.clearAll()
}

internal enum class PortraitSource { NetEase, QqMusic, Deezer, TheAudioDB }
private fun PortraitSource.diagnosticName() = when (this) {
    PortraitSource.NetEase -> "netease-portrait"
    PortraitSource.QqMusic -> "qqmusic-portrait"
    PortraitSource.Deezer -> "deezer-portrait"
    PortraitSource.TheAudioDB -> "audiodb-portrait"
}
internal fun orderedPortraitSources(key: String, country: String = Locale.getDefault().country): List<PortraitSource> =
    if (country.equals("CN", true) || key.any { it.code > 127 }) {
        listOf(PortraitSource.NetEase, PortraitSource.QqMusic, PortraitSource.Deezer)
    } else {
        listOf(PortraitSource.Deezer, PortraitSource.NetEase, PortraitSource.QqMusic)
    }

private val portraitBracketAliasRegex = Regex("""[\(\[【]([^\(\)\[\]【】]{1,60})[\)\]】]""")
private val portraitCompactNoiseRegex = Regex("""[\s·•・.．\-–—_'’"&,，/]+""")
private val portraitCjkRunRegex = Regex("""[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\u3040-\u30ff\uac00-\ud7af]+""")
private val portraitLatinRunRegex = Regex("""[a-z0-9]+(?:[\s.\-'][a-z0-9]+)*""")
private val qqPortraitSizeRegex = Regex("""/music/photo_new/T001R\d+x\d+M000""")
private val qqPortraitRevisionRegex = Regex("""_([0-9]+)\.(?:jpe?g|png|webp)$""", RegexOption.IGNORE_CASE)

internal fun artistPortraitKey(name: String) = Normalizer.normalize(name, Normalizer.Form.NFKC).trim()
    .replace(Regex("\\s+"), " ").lowercase(Locale.ROOT)

private fun artistCompactKey(value: String): String {
    val folded = foldChineseToSimplified(artistPortraitKey(value))
    return folded.replace(portraitCompactNoiseRegex, "")
}

internal fun artistPortraitMatchKeys(name: String): Set<String> {
    val base = artistPortraitKey(name)
    if (base.isBlank()) return emptySet()
    val keys = linkedSetOf<String>()
    fun addKey(raw: String) {
        val k = foldChineseToSimplified(artistPortraitKey(raw))
        if (k.isNotBlank()) {
            keys += k
            val compact = k.replace(portraitCompactNoiseRegex, "")
            if (compact.length >= 2) keys += compact
        }
    }
    addKey(base)
    val bracketMatches = portraitBracketAliasRegex.findAll(base).toList()
    if (bracketMatches.isNotEmpty()) {
        val outside = portraitBracketAliasRegex.replace(base, " ").replace(Regex("\\s+"), " ").trim()
        if (outside.isNotBlank()) addKey(outside)
        for (match in bracketMatches) {
            val inside = match.groupValues.getOrNull(1)?.trim().orEmpty()
            if (inside.length >= 2) addKey(inside)
        }
    }
    val foldedBase = foldChineseToSimplified(base)
    val cjkPart = portraitCjkRunRegex.findAll(foldedBase).joinToString("") { it.value }.trim()
    val latinPart = portraitLatinRunRegex.findAll(foldedBase).joinToString(" ") { it.value }.trim()
    if (cjkPart.length >= 2 && latinPart.length >= 2) {
        addKey(cjkPart)
        addKey(latinPart)
    }
    return keys
}

private fun artistDirectKeys(name: String): Set<String> {
    val base = artistPortraitKey(name)
    if (base.isBlank()) return emptySet()
    val folded = foldChineseToSimplified(base)
    val out = linkedSetOf(folded)
    val compact = folded.replace(portraitCompactNoiseRegex, "")
    if (compact.length >= 2) out += compact
    val bracketMatches = portraitBracketAliasRegex.findAll(folded).toList()
    if (bracketMatches.isNotEmpty()) {
        val outside = portraitBracketAliasRegex.replace(folded, " ").replace(Regex("\\s+"), " ").trim()
        if (outside.isNotBlank()) {
            out += outside
            val compactOut = outside.replace(portraitCompactNoiseRegex, "")
            if (compactOut.length >= 2) out += compactOut
        }
        for (match in bracketMatches) {
            val inside = match.groupValues.getOrNull(1)?.trim().orEmpty()
            if (inside.length >= 2) {
                out += inside
                val compactIn = inside.replace(portraitCompactNoiseRegex, "")
                if (compactIn.length >= 2) out += compactIn
            }
        }
    }
    return out
}

internal fun artistPortraitQueries(name: String): List<String> {
    val safe = networkHint(name) ?: return emptyList()
    val normalized = Normalizer.normalize(safe, Normalizer.Form.NFKC).trim().replace(Regex("\\s+"), " ")
    if (normalized.isBlank()) return emptyList()
    val queries = linkedSetOf<String>()
    val bracketMatches = portraitBracketAliasRegex.findAll(normalized).toList()
    if (bracketMatches.isNotEmpty()) {
        val outside = portraitBracketAliasRegex.replace(normalized, " ").replace(Regex("\\s+"), " ").trim()
        if (outside.isNotBlank()) queries += outside
        for (match in bracketMatches) {
            val inside = match.groupValues.getOrNull(1)?.trim().orEmpty()
            if (inside.length >= 2) queries += inside
        }
    } else {
        queries += normalized
        val simplified = foldChineseToSimplified(normalized)
        if (simplified != normalized && simplified.isNotBlank()) queries += simplified
        val lower = simplified.lowercase(Locale.ROOT)
        val cjkPart = portraitCjkRunRegex.findAll(lower).joinToString("") { it.value }.trim()
        val latinPart = portraitLatinRunRegex.findAll(lower).joinToString(" ") { it.value }.trim()
        if (cjkPart.length >= 2 && latinPart.length >= 2 && normalized.contains(' ')) {
            queries += cjkPart
        }
    }
    return queries.mapNotNull(::networkHint).distinct().take(2)
}

private data class ScoredPortraitCandidate(
    val id: String,
    val tier: Int, // 0 = exact name, 1 = editorial trans/tns, 2 = mixed CJK/Latin core, 3 = alias
    val prominence: Long,
    val urls: List<String>,
)

private fun pickAutoPortraitUrls(
    candidates: List<ScoredPortraitCandidate>,
    dominanceRatio: Long = 4L,
    minProminenceForTieBreak: Long = 1L,
): List<String> {
    if (candidates.isEmpty()) return emptyList()
    if (candidates.size == 1) return candidates[0].urls
    val sorted = candidates.sortedByDescending { it.prominence }
    val top = sorted[0]
    val second = sorted[1]
    if (top.prominence >= minProminenceForTieBreak &&
        (second.prominence == 0L || top.prominence >= second.prominence * dominanceRatio)
    ) {
        return top.urls
    }
    return emptyList()
}

/** null means transport/data problem, empty means no defensible exact portrait. */
internal fun extractArtistPortraits(
    json: JSONObject,
    normalizedArtist: String,
    source: PortraitSource,
    manual: Boolean = false,
): List<String>? {
    if (source == PortraitSource.TheAudioDB) {
        return parseAudioDbImage(json, normalizedArtist, null)?.let { listOf(it) } ?: emptyList()
    }
    val artists = when (source) {
        PortraitSource.NetEase -> {
            if (json.optInt("code", 200) != 200) return null
            val result = json.optJSONObject("result") ?: return null
            result.optJSONArray("artists") ?: return emptyList()
        }
        PortraitSource.QqMusic -> {
            if (json.optInt("code", -1) != 0) return null
            json.optJSONObject("data")?.optJSONObject("singer")?.optJSONArray("itemlist") ?: return emptyList()
        }
        PortraitSource.Deezer -> json.optJSONArray("data") ?: return null
        PortraitSource.TheAudioDB -> return null
    }

    val directQueryKeys = artistDirectKeys(normalizedArtist)
    val allQueryKeys = artistPortraitMatchKeys(normalizedArtist)
    if (directQueryKeys.isEmpty()) return emptyList()

    val matched = mutableListOf<ScoredPortraitCandidate>()
    val seenIds = hashSetOf<String>()
    for (index in 0 until minOf(artists.length(), 20)) {
        val artist = artists.optJSONObject(index) ?: continue
        val id = artist.optIdString("id").ifBlank { artist.optNonNullString("mid") }
            .ifBlank { artist.toString() }
        if (!seenIds.add(id)) continue

        val urls = when (source) {
            PortraitSource.NetEase -> listOf("picUrl", "img1v1Url")
                .mapNotNull { portraitUrl(artist.optNonNullString(it), source) }
                .distinct()
            PortraitSource.QqMusic -> {
                val mid = artist.optNonNullString("mid")
                val rawPic = artist.optNonNullString("pic")
                if (rawPic.endsWith("_0.jpg", ignoreCase = true) ||
                    rawPic.endsWith("_0.png", ignoreCase = true) ||
                    rawPic.endsWith("_0.webp", ignoreCase = true) ||
                    (mid.isNotBlank() && !rawPic.contains(mid))
                ) {
                    emptyList()
                } else {
                    listOfNotNull(portraitUrl(rawPic, source))
                }
            }
            PortraitSource.Deezer -> listOf("picture_big", "picture_medium")
                .mapNotNull { portraitUrl(artist.optNonNullString(it), source) }
                .distinct()
            PortraitSource.TheAudioDB -> emptyList()
        }
        if (urls.isEmpty()) continue

        val rawName = artist.optNonNullString("name")
        val nameDirectKeys = artistDirectKeys(rawName)
        val nameAllKeys = artistPortraitMatchKeys(rawName)
        val albumSize = artist.optInt("albumSize", 0).coerceAtLeast(0).toLong()
        val mvSize = artist.optInt("mvSize", 0).coerceAtLeast(0).toLong()
        val prominence = when (source) {
            PortraitSource.NetEase -> albumSize * 4L + mvSize * 5L
            PortraitSource.QqMusic -> qqPortraitRevisionRegex.find(urls.first())?.groupValues?.getOrNull(1)?.toLongOrNull() ?: 0L
            PortraitSource.Deezer -> artist.optLong("nb_fan", 0L).coerceAtLeast(0L) +
                artist.optLong("nb_album", 0L).coerceAtLeast(0L) * 100L
            PortraitSource.TheAudioDB -> 0L
        }

        val tier = when {
            nameDirectKeys.any { it in directQueryKeys } -> 0
            source == PortraitSource.NetEase && matchesNetEaseTrans(artist, directQueryKeys) -> 1
            nameAllKeys.any { it in allQueryKeys } -> 2
            source == PortraitSource.NetEase && matchesNetEaseAlias(artist, directQueryKeys, albumSize, mvSize, manual) -> 3
            else -> -1
        }
        if (tier >= 0) {
            matched += ScoredPortraitCandidate(id = id, tier = tier, prominence = prominence, urls = urls)
        }
    }

    if (matched.isEmpty()) return emptyList()
    if (manual) {
        return matched.sortedWith(compareBy<ScoredPortraitCandidate> { it.tier }.thenByDescending { it.prominence })
            .flatMap { it.urls }
            .distinct()
    }

    val exact = matched.filter { it.tier == 0 }
    val trans = matched.filter { it.tier == 1 }
    val core = matched.filter { it.tier == 2 }
    val alias = matched.filter { it.tier == 3 }

    // On NetEase, fake 1-3 album accounts sometimes squat English/short names ("Jay Chou", "Eason Chan",
    // "A-Lin", "邓紫棋") while the official canonical artist sits in trans/CJK-core/alias with huge catalog.
    if (source == PortraitSource.NetEase && exact.isNotEmpty()) {
        val bestExact = exact.maxOf { it.prominence }
        val canonicalAlts = (trans + core + alias).filter { it.prominence >= 80L }
        val bestAlt = canonicalAlts.maxOfOrNull { it.prominence } ?: 0L
        if (bestExact <= 16L && bestAlt >= maxOf(1L, bestExact) * 5L) {
            return pickAutoPortraitUrls(canonicalAlts, dominanceRatio = 4L)
        }
    }

    val activePool = when {
        exact.isNotEmpty() -> exact
        trans.isNotEmpty() -> trans
        core.isNotEmpty() -> core
        else -> alias
    }
    return when (source) {
        PortraitSource.QqMusic -> pickAutoPortraitUrls(activePool, dominanceRatio = 2L, minProminenceForTieBreak = 4L)
        else -> pickAutoPortraitUrls(activePool, dominanceRatio = 4L, minProminenceForTieBreak = 1L)
    }
}

private fun matchesNetEaseTrans(artist: JSONObject, queryKeys: Set<String>): Boolean {
    val trans = artist.optNonNullString("trans")
    if (trans.isNotBlank() && artistDirectKeys(trans).any { it in queryKeys }) return true
    val tns = artist.optJSONArray("tns") ?: return false
    for (i in 0 until minOf(tns.length(), 8)) {
        val entry = tns.optString(i).takeIf { !tns.isNull(i) }?.trim().orEmpty()
        if (entry.isNotBlank() && artistDirectKeys(entry).any { it in queryKeys }) return true
    }
    return false
}

private fun matchesNetEaseAlias(
    artist: JSONObject,
    queryKeys: Set<String>,
    albumSize: Long,
    mvSize: Long,
    manual: Boolean,
): Boolean {
    val aliases = artist.optJSONArray("alias") ?: return false
    val count = aliases.length()
    if (count == 0) return false
    // Guard against NetEase spam accounts stuffing 5+ celebrity names into alias with zero MVs.
    if (!manual && count > 4 && mvSize == 0L) return false
    if (!manual && mvSize == 0L && albumSize < 5L) return false
    for (i in 0 until minOf(count, 10)) {
        val entry = aliases.optString(i).takeIf { !aliases.isNull(i) }?.trim().orEmpty()
        if (entry.isNotBlank() && artistDirectKeys(entry).any { it in queryKeys }) return true
    }
    return false
}

internal fun portraitUrl(value: String, source: PortraitSource): String? {
    val parsed = try { URI(value) } catch (_: Exception) { return null }
    val host = parsed.host?.lowercase(Locale.ROOT) ?: return null
    val domain = when (source) {
        PortraitSource.NetEase -> "music.126.net"
        PortraitSource.QqMusic -> "y.gtimg.cn"
        PortraitSource.Deezer -> "dzcdn.net"
        PortraitSource.TheAudioDB -> return publicImageUrl(value, true)
    }
    if (host != domain && !host.endsWith(".$domain")) return null
    if (parsed.scheme !in setOf("http","https") || parsed.userInfo != null || parsed.port !in setOf(-1,80,443)) return null
    var path = parsed.rawPath.orEmpty()
    if (path.isBlank() || path == "/" || path.contains("/artist//") ||
        path.contains("/d41d8cd98f00b204e9800998ecf8427e/") ||
        path.endsWith("/18686200114669622.jpg") || path.endsWith("/5639395138885805.jpg")) return null
    if (source == PortraitSource.QqMusic) {
        if (!path.startsWith("/music/photo_new/T001R") ||
            path.endsWith("_0.jpg", ignoreCase = true) ||
            path.endsWith("_0.png", ignoreCase = true) ||
            path.endsWith("_0.webp", ignoreCase = true)
        ) return null
        path = qqPortraitSizeRegex.replaceFirst(path, "/music/photo_new/T001R500x500M000")
    }
    // Keep provider-escaped signed paths/queries intact; upgrade old CDN URLs to HTTPS.
    val query = parsed.rawQuery ?: if (source == PortraitSource.NetEase) "param=480y480" else null
    return "https://$host$path" + (query?.let { "?$it" } ?: "")
}

private suspend fun readHttps(
    initial: String,
    maxBytes: Int,
    source: PortraitSource,
    image: Boolean,
    deadlineElapsedMs: Long,
): ByteArray {
    var url = initial
    repeat(3) {
        currentCoroutineContext().ensureActive()
        val current = URL(url)
        if (current.protocol != "https") throw PortraitLookupException(OnlineLookupFailure.TRANSIENT)
        val connection = current.openConnection() as HttpURLConnection
        var status: Int? = null
        var redirectHost: String? = null
        try {
            val budget = remainingTimeoutBudget(
                ARTIST_PORTRAIT_TIMEOUT,
                deadlineElapsedMs,
                android.os.SystemClock.elapsedRealtime(),
            ) ?: throw java.net.SocketTimeoutException()
            connection.instanceFollowRedirects = false
            connection.connectTimeout = budget.connectMillis
            connection.readTimeout = budget.readMillis
            connection.setRequestProperty("User-Agent", "PrismFlow/0.1 (https://github.com/shanbei2033/PrismWave)")
            connection.setRequestProperty("Accept", if (image) "image/*" else "application/json")
            if (source == PortraitSource.NetEase && !image)
                connection.setRequestProperty("Referer", "https://music.163.com/")
            else if (source == PortraitSource.QqMusic)
                connection.setRequestProperty("Referer", "https://y.qq.com/")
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
                    connection.readTimeout = remainingReadTimeout(
                        deadlineElapsedMs,
                        android.os.SystemClock.elapsedRealtime(),
                        ARTIST_PORTRAIT_TIMEOUT.readMillis,
                    ) ?: throw java.net.SocketTimeoutException()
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
