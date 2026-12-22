package io.github.shanbei2033.prismwave.nativeapp.ui

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.BitmapDrawable
import android.net.Uri
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import coil.imageLoader
import coil.request.CachePolicy
import coil.request.ImageRequest
import coil.request.SuccessResult
import io.github.shanbei2033.prismwave.nativeapp.catalog.*
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.net.URI
import java.security.MessageDigest
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

internal val LocalArtworkOnline = compositionLocalOf { false }

internal fun isRemoteArtworkUri(uri: String): Boolean {
    val trimmed = uri.trim()
    return trimmed.startsWith("https://", ignoreCase = true) ||
        trimmed.startsWith("http://", ignoreCase = true) ||
        trimmed.startsWith("//")
}

internal fun normalizeRemoteCoverUrl(url: String): String {
    val trimmed = url.trim()
    return when {
        trimmed.startsWith("//") -> "https:$trimmed"
        trimmed.startsWith("http://", ignoreCase = true) -> "https://" + trimmed.substring(7)
        else -> trimmed
    }
}

internal fun remoteCoverMeetsMinEdge(
    width: Int,
    height: Int,
    minEdge: Int,
    hdAttempted: Boolean,
): Boolean = minEdge <= 0 || hdAttempted || maxOf(width, height) >= minEdge

internal fun remoteCoverShouldUpgradeMemory(
    existingMax: Int,
    existingHardware: Boolean,
    incomingMax: Int,
    incomingHardware: Boolean,
): Boolean = !(existingMax > incomingMax ||
    (existingMax == incomingMax && !existingHardware && incomingHardware))

internal fun remoteCoverShouldOverwriteDisk(existingMax: Int, incomingMax: Int): Boolean =
    existingMax < 32 || incomingMax > existingMax

internal fun remoteCoverCacheKey(url: String): String {
    val normalized = normalizeRemoteCoverUrl(url)
    return MessageDigest.getInstance("SHA-256")
        .digest(normalized.encodeToByteArray())
        .joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 255) }
}

/**
 * Persistent URL-keyed RemoteCovers disk + memory cache so cold-starting Home/Trends
 * renders previously fetched editorial artwork synchronously on Frame 0 with zero flash.
 * Scrolling rows (section == null) hit only the O(1) memory LRU to keep main-thread frames silky.
 */
internal object RemoteCoverDiskCache {
    private const val DIR_NAME = "remote-covers-v1"
    private const val MAX_FILES = 256
    private const val MAX_BYTES = 48L * 1024 * 1024
    private const val MIN_FILE_BYTES = 10L
    private const val MAX_FILE_BYTES = 4L * 1024 * 1024
    private const val MAX_ENCODE_EDGE = 1200
    private const val MAX_HD_ATTEMPTED = 256

    private val memory = object : LruCache<String, Bitmap>(12 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.allocationByteCount.coerceAtLeast(1)
    }

    private val writeLock = Any()
    private val hdLock = Any()
    private val hdAttemptedKeys = LinkedHashSet<String>(64)

    fun markHdAttempted(url: String) {
        val key = remoteCoverCacheKey(fullQualityArtwork(url))
        synchronized(hdLock) {
            hdAttemptedKeys.remove(key)
            hdAttemptedKeys.add(key)
            if (hdAttemptedKeys.size > MAX_HD_ATTEMPTED) {
                hdAttemptedKeys.iterator().let { it.next(); it.remove() }
            }
        }
    }

    fun isHdAttempted(url: String): Boolean {
        val key = remoteCoverCacheKey(fullQualityArtwork(url))
        return synchronized(hdLock) { key in hdAttemptedKeys }
    }

    internal fun evictHdAttemptedKey(keyHash: String) {
        synchronized(hdLock) { hdAttemptedKeys.remove(keyHash) }
    }

    internal fun clearHdAttemptedForTests() {
        synchronized(hdLock) { hdAttemptedKeys.clear() }
    }

    internal fun directory(app: Context): File {
        val base = app.noBackupFilesDir ?: app.cacheDir
        return File(base, DIR_NAME)
    }

    internal fun cachedFile(dir: File, url: String): File? {
        val file = File(dir, "${remoteCoverCacheKey(url)}.jpg")
        return file.takeIf { it.isFile && it.length() in MIN_FILE_BYTES..MAX_FILE_BYTES }
    }

    fun getMemorySync(url: String, requireSoftware: Boolean = false, minEdge: Int = 0): Bitmap? {
        val key = remoteCoverCacheKey(url)
        val hit = memory.get(key)?.takeUnless { it.isRecycled } ?: return null
        if (requireSoftware && hit.config == Bitmap.Config.HARDWARE) return null
        if (!remoteCoverMeetsMinEdge(hit.width, hit.height, minEdge, isHdAttempted(url))) return null
        return hit
    }

    fun putMemory(url: String, bitmap: Bitmap) {
        if (bitmap.isRecycled || minOf(bitmap.width, bitmap.height) < 32) return
        val key = remoteCoverCacheKey(url)
        val existing = memory.get(key)?.takeUnless { it.isRecycled }
        if (existing != null && !remoteCoverShouldUpgradeMemory(
                existingMax = maxOf(existing.width, existing.height),
                existingHardware = existing.config == Bitmap.Config.HARDWARE,
                incomingMax = maxOf(bitmap.width, bitmap.height),
                incomingHardware = bitmap.config == Bitmap.Config.HARDWARE,
            )
        ) {
            return
        }
        memory.put(key, bitmap)
    }

    fun getCachedBitmapSync(
        app: Context,
        choices: List<String>,
        section: String?,
        allowDiskDecode: Boolean,
        maxEdge: Int = 512,
        requireSoftware: Boolean = false,
        minEdge: Int = 0,
    ): Bitmap? {
        if (choices.isEmpty()) return null
        val ranked = if (section != null) {
            val prefs = app.getSharedPreferences(ArtworkLookup.STORE, Context.MODE_PRIVATE)
            val sectionKey = "section:" + ArtworkLookup.shortHash(section)
            val winner = prefs.getString(sectionKey, null)
            if (winner == null) choices else choices.sortedByDescending { ArtworkLookup.shortHash(it) == winner }
        } else {
            choices
        }

        // Pass 1: O(1) in-memory LRU hit (all callers, zero disk or SharedPreferences I/O on rows)
        for (url in ranked) {
            val full = fullQualityArtwork(url)
            getMemorySync(full, requireSoftware, minEdge)?.let { return it }
            if (full != url) getMemorySync(url, requireSoftware, minEdge)?.let { return it }
        }

        if (!allowDiskDecode) return null

        // Pass 2: Disk hit (strictly Hero Frame-0 or IO thread) with optional minEdge resolution gate
        val dir = directory(app)
        for (url in ranked) {
            if (url.startsWith("file://", ignoreCase = true)) {
                val localFile = Uri.parse(url).path?.let(::File)
                    ?.takeIf { it.isFile && it.length() in MIN_FILE_BYTES..MAX_FILE_BYTES }
                if (localFile != null) {
                    decodeFileSync(localFile, maxEdge, minEdge = 0)?.let { bmp ->
                        putMemory(url, bmp)
                        return bmp
                    }
                }
                continue
            }
            val full = fullQualityArtwork(url)
            val effectiveMinEdge = if (minEdge > 0 && !isHdAttempted(full) && !isHdAttempted(url)) minEdge else 0
            val file = cachedFile(dir, full)
                ?: (if (full != url) cachedFile(dir, url) else null)
                ?: PublicArtworkSeeds[url]?.let { hint ->
                    OnlineCoverFallback.cachedFileUri(app, hint.title, hint.artist)
                        ?.let { Uri.parse(it).path }
                        ?.let(::File)
                        ?.takeIf { it.isFile && it.length() in MIN_FILE_BYTES..MAX_FILE_BYTES }
                }
            if (file != null) {
                decodeFileSync(file, maxEdge, minEdge = effectiveMinEdge)?.let { bmp ->
                    putMemory(full, bmp)
                    if (full != url) putMemory(url, bmp)
                    return bmp
                }
            }
        }
        return null
    }

    private fun decodeFileSync(file: File, maxEdge: Int, minEdge: Int = 0): Bitmap? = runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        val srcW = bounds.outWidth
        val srcH = bounds.outHeight
        if (srcW < 32 || srcH < 32) return null
        if (minEdge > 0 && maxOf(srcW, srcH) < minEdge) return null
        var sample = 1
        while (maxOf(srcW / sample, srcH / sample) > maxEdge * 2) sample *= 2
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        BitmapFactory.decodeFile(file.absolutePath, opts)?.takeIf { minOf(it.width, it.height) >= 32 }
    }.getOrNull()

    fun persist(app: Context, url: String, bitmap: Bitmap) {
        if (bitmap.isRecycled || minOf(bitmap.width, bitmap.height) < 32) return
        putMemory(url, bitmap)
        val full = fullQualityArtwork(url)
        if (full != url) putMemory(full, bitmap)
        val incomingMax = maxOf(bitmap.width, bitmap.height)
        if (incomingMax >= 640) {
            val hdKey = remoteCoverCacheKey(full)
            synchronized(hdLock) { hdAttemptedKeys.remove(hdKey) }
        }
        synchronized(writeLock) {
            runCatching {
                val dir = directory(app)
                val target = File(dir, "${remoteCoverCacheKey(full)}.jpg")
                if (target.isFile && target.length() in MIN_FILE_BYTES..MAX_FILE_BYTES) {
                    val existingBounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(target.absolutePath, existingBounds)
                    val existingMax = maxOf(existingBounds.outWidth, existingBounds.outHeight)
                    if (!remoteCoverShouldOverwriteDisk(existingMax, incomingMax)) {
                        target.setLastModified(System.currentTimeMillis())
                        return
                    }
                }
                dir.mkdirs()
                val source = if (bitmap.config == Bitmap.Config.HARDWARE) {
                    bitmap.copy(Bitmap.Config.ARGB_8888, false)
                } else {
                    bitmap
                }
                val toEncode = try {
                    val maxDim = maxOf(source.width, source.height)
                    if (maxDim > MAX_ENCODE_EDGE) {
                        val scale = MAX_ENCODE_EDGE.toFloat() / maxDim
                        Bitmap.createScaledBitmap(
                            source,
                            (source.width * scale).toInt().coerceAtLeast(32),
                            (source.height * scale).toInt().coerceAtLeast(32),
                            true,
                        )
                    } else {
                        source
                    }
                } catch (_: Exception) {
                    source
                }
                val tmp = File(dir, "${target.name}.tmp")
                try {
                    FileOutputStream(tmp).use { out ->
                        toEncode.compress(Bitmap.CompressFormat.JPEG, 88, out)
                    }
                    if (tmp.isFile && tmp.length() in MIN_FILE_BYTES..MAX_FILE_BYTES) {
                        if (!tmp.renameTo(target)) {
                            tmp.copyTo(target, overwrite = true)
                            tmp.delete()
                        }
                    } else {
                        tmp.delete()
                    }
                } finally {
                    if (tmp.exists()) tmp.delete()
                    if (toEncode !== source && toEncode !== bitmap && !toEncode.isRecycled) toEncode.recycle()
                    if (source !== bitmap && !source.isRecycled) source.recycle()
                }
                pruneLocked(dir, target)
            }
        }
    }

    private fun pruneLocked(dir: File, keep: File) {
        val files = dir.listFiles { f -> f.isFile && f.extension == "jpg" }.orEmpty()
        var total = files.sumOf(File::length)
        var count = files.size
        if (total <= MAX_BYTES && count <= MAX_FILES) return
        for (old in files.filter { it != keep }.sortedBy(File::lastModified)) {
            if (total <= MAX_BYTES && count <= MAX_FILES) break
            val len = old.length()
            if (old.delete()) {
                evictHdAttemptedKey(old.nameWithoutExtension)
                total -= len
                count--
            }
        }
    }

    fun sizeBytes(app: Context): Long {
        val dir = directory(app)
        return dir.listFiles { f -> f.isFile && f.extension == "jpg" }?.sumOf(File::length) ?: 0L
    }

    fun clear(app: Context) {
        memory.evictAll()
        synchronized(hdLock) { hdAttemptedKeys.clear() }
        synchronized(writeLock) {
            runCatching {
                val dir = directory(app)
                dir.listFiles()?.forEach { child ->
                    if (child.isFile) child.delete()
                }
            }
        }
    }
}

/** Same size-independent HD URI for Coil's disk key and Full Play. Preserves signed URLs verbatim. */
internal fun fullQualityArtwork(uri: String): String = upgradeHdArtworkUrl(uri)

@Composable
internal fun RemoteArtwork(
    urls: List<String>,
    modifier: Modifier,
    section: String? = null,
    allowSyncDiskLookup: Boolean = false,
    rescueTitle: String? = null,
    rescueArtist: String? = null,
    rescueAlbum: String? = null,
    rescueDurationMs: Long = 0L,
    fallback: @Composable () -> Unit = {},
) {
    val rescueHint = remember(rescueTitle, rescueArtist, rescueAlbum, rescueDurationMs) {
        val safeTitle = rescueTitle?.let(::networkTitle) ?: return@remember null
        PublicArtworkHint(
            title = safeTitle,
            artist = networkHint(rescueArtist).orEmpty(),
            album = networkHint(rescueAlbum).orEmpty(),
            durationMs = rescueDurationMs.coerceAtLeast(0L),
        )
    }
    if (urls.isEmpty() && rescueHint == null) {
        fallback()
        return
    }
    val app = LocalContext.current.applicationContext
    val online = LocalArtworkOnline.current
    val cacheRevision by ArtworkCache.revision.collectAsState()
    val rescueSyntheticKey = remember(rescueHint) {
        rescueHint?.let { ArtworkLookup.rescueMemoryKey(it) }
    }
    val syncChoices = remember(urls, rescueSyntheticKey) {
        if (urls.isNotEmpty()) urls else listOfNotNull(rescueSyntheticKey)
    }
    key(urls, section, rescueHint, cacheRevision) {
        val initialBitmap = remember(app, syncChoices, section, allowSyncDiskLookup, cacheRevision) {
            RemoteCoverDiskCache.getCachedBitmapSync(
                app = app,
                choices = syncChoices,
                section = section,
                allowDiskDecode = allowSyncDiskLookup,
                maxEdge = if (allowSyncDiskLookup) 512 else 384,
            )
        }
        val art by produceState<Bitmap?>(initialBitmap, online, cacheRevision) {
            if (value != null && !value!!.isRecycled) return@produceState
            var loaded = ArtworkLookup.load(app, urls, section, online, rescueHint = rescueHint)
            if (loaded == null && online) {
                kotlinx.coroutines.delay(1_500L)
                loaded = ArtworkLookup.load(app, urls, section, online, rescueHint = rescueHint)
            }
            if (loaded != null || value == null) value = loaded
        }
        val ready = art?.takeUnless { it.isRecycled }
        if (ready == null) {
            fallback()
        } else {
            val imageBitmap = remember(ready) { ready.asImageBitmap() }
            Image(imageBitmap, null, modifier, contentScale = ContentScale.Crop)
        }
    }
}

/**
 * Coil keeps encoded originals on disk, respecting origin cache headers. Probe memory/disk
 * before making even a conditional network request, including alternate sources. Save only
 * fingerprints and validated static public image paths, never a URL with query parameters.
 */
internal object ArtworkLookup {
    private val locks = Array(43) { Mutex() }
    private val maySearch = Semaphore(3)
    private val retryAfter = object : LinkedHashMap<String,Long>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String,Long>?) = size > 128
    }
    const val STORE = "editorial-artwork-v2"
    fun resetBackoff() { synchronized(retryAfter) { retryAfter.clear() } }
    internal fun shortHash(value: String) = MessageDigest.getInstance("SHA-256")
        .digest(value.encodeToByteArray()).take(16).joinToString("") { "%02x".format(Locale.ROOT, it) }
    private fun hash(value: String) = shortHash(value)

    internal fun rescueMemoryKey(hint: PublicArtworkHint): String {
        val baseTitle = normalizeTrackTag(stripTitleBracketsAndSuffixes(hint.title).ifBlank { hint.title })
        val artistKey = primaryArtistHint(hint.artist)?.let(::normalizeTrackTag).orEmpty()
        return "https://prismwave.rescue.invalid/${shortHash("$baseTitle|$artistKey")}"
    }

    private fun remember(prefs: SharedPreferences, key: String, value: String) {
        if (prefs.getString(key, null) == value) return
        val edit = prefs.edit()
        val keys = prefs.all.keys
        if (keys.size >= 640) keys.take(64).forEach { edit.remove(it) }
        edit.putString(key, value).apply()
    }

    private fun chinaReferer(uri: String): String? {
        val host = runCatching { URI(uri).host?.lowercase(Locale.ROOT) }.getOrNull() ?: return null
        return when {
            host == "music.126.net" || host.endsWith(".126.net") -> "https://music.163.com/"
            host == "y.gtimg.cn" || host.endsWith(".gtimg.cn") -> "https://y.qq.com/"
            host == "kuwo.cn" || host.endsWith(".kuwo.cn") -> "https://www.kuwo.cn/"
            else -> null
        }
    }

    private suspend fun image(app: Context, uri: String, edge: Int, network: Boolean, software: Boolean): Bitmap? = try {
        val request = ImageRequest.Builder(app).data(uri).size(edge)
            .networkCachePolicy(if (network) CachePolicy.ENABLED else CachePolicy.DISABLED)
            .apply {
                chinaReferer(uri)?.let { addHeader("Referer", it) }
                // Full Play needs CPU pixels for palette sampling; retain a distinct memory
                // key while sharing the encoded source on disk with the Dock and cards.
                if (software) allowHardware(false).memoryCacheKey("cover-pixels:" + hash(uri) + ":$edge")
            }.build()
        val result = app.imageLoader.execute(request) as? SuccessResult
        (result?.drawable as? BitmapDrawable)?.bitmap?.takeIf { minOf(it.width,it.height) >= 32 }
    } catch (cancelled: CancellationException) { throw cancelled }
      catch (_: Exception) { null }

    private fun persistBitmapToFallbackDisk(app: Context, hint: PublicArtworkHint, bitmap: Bitmap) {
        if (bitmap.isRecycled || minOf(bitmap.width, bitmap.height) < 32) return
        runCatching {
            val source = if (bitmap.config == Bitmap.Config.HARDWARE) {
                bitmap.copy(Bitmap.Config.ARGB_8888, false)
            } else {
                bitmap
            }
            try {
                val out = ByteArrayOutputStream()
                if (source.compress(Bitmap.CompressFormat.JPEG, 90, out)) {
                    OnlineCoverFallback.persistNormalizedBytes(app, hint.title, hint.artist, out.toByteArray())
                }
            } finally {
                if (source !== bitmap && !source.isRecycled) source.recycle()
            }
        }
    }

    private suspend fun rescueChinaHdCover(
        app: Context,
        backoffKey: String,
        hint: PublicArtworkHint,
        already: String?,
        fetch: suspend (String) -> Bitmap?,
    ): Pair<String, Bitmap>? {
        if (!OnlineMaterials.enabled(app)) return null
        return maySearch.withPermit {
            if (!OnlineMaterials.enabled(app)) return@withPermit null
            val now = android.os.SystemClock.elapsedRealtime()
            if (synchronized(retryAfter) { (retryAfter[backoffKey] ?: 0L) > now }) return@withPermit null
            // Single-flight deduplicated per (title, artist) across iTunes (mzstatic) + NetEase (music.126.net) + QQ (y.gtimg.cn)
            val hdUrl = try {
                OnlineCoverFallback.resolveHighResCover(
                    title = hint.title,
                    artist = hint.artist.takeIf(String::isNotBlank),
                    album = hint.album.takeIf(String::isNotBlank),
                    durationMs = hint.durationMs,
                )
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (hdUrl != null && hdUrl != already) {
                fetch(hdUrl)?.let { art ->
                    persistBitmapToFallbackDisk(app, hint, art)
                    return@withPermit hdUrl to art
                }
            }
            if (hint.album.isNotBlank() && SupplementalArt.enabled(app)) {
                val extra = SupplementalArt.image(app, hint.artist, hint.album).urlOrNull()
                if (extra != null && extra != already && SupplementalArt.enabled(app)) {
                    fetch(extra)?.let { art ->
                        persistBitmapToFallbackDisk(app, hint, art)
                        return@withPermit extra to art
                    }
                }
            }
            synchronized(retryAfter) { retryAfter[backoffKey] = now + 60_000L }
            null
        }
    }

    suspend fun load(
        app: Context,
        choices: List<String>,
        section: String?,
        online: Boolean,
        edgeOverride: Int? = null,
        rescueHint: PublicArtworkHint? = null,
    ): Bitmap? =
        withContext(Dispatchers.IO) {
            try {
                val prefs = app.getSharedPreferences(STORE, Context.MODE_PRIVATE)
                val sectionKey = section?.let { "section:" + hash(it) }
                val winner = sectionKey?.let { prefs.getString(it, null) }
                val ranked = if (winner == null) choices else choices.sortedByDescending { hash(it) == winner }
                val software = edgeOverride != null
                val edge = edgeOverride?.coerceIn(32, 2048) ?: if (section != null) 1024 else 384
                val minEdge = if (online && edge >= 640) minOf(edge, 640) else 0
                fun meetsMin(url: String, bitmap: Bitmap): Boolean =
                    remoteCoverMeetsMinEdge(bitmap.width, bitmap.height, minEdge, RemoteCoverDiskCache.isHdAttempted(url))
                fun aliasKey(url: String) = "alt:" + hash(url)
                fun alias(url: String): String? {
                    if (!OnlineMaterials.enabled(app)) return null
                    val saved = prefs.getString(aliasKey(url), null) ?: return null
                    if (isChinaFastHdCoverUrl(saved) || publicImageUrl(saved) != null) return saved
                    return if (SupplementalArt.enabled(app)) publicImageUrl(saved, true) else null
                }
                fun routes(url: String) = if (url.startsWith("file://", ignoreCase = true)) {
                    listOf(url)
                } else {
                    listOfNotNull(alias(url), fullQualityArtwork(url),
                        url.takeUnless { software && online }).distinct()
                }
                fun selected(url: String, bitmap: Bitmap, markHdIfSmall: Boolean = false): Bitmap {
                    if (sectionKey != null) remember(prefs, sectionKey, hash(url))
                    if (url.startsWith("file://", ignoreCase = true)) {
                        RemoteCoverDiskCache.putMemory(url, bitmap)
                        return bitmap
                    }
                    if (markHdIfSmall && edge >= 640 && maxOf(bitmap.width, bitmap.height) < 640) {
                        RemoteCoverDiskCache.markHdAttempted(url)
                    }
                    RemoteCoverDiskCache.persist(app, url, bitmap)
                    return bitmap
                }
                RemoteCoverDiskCache.getCachedBitmapSync(
                    app = app,
                    choices = ranked,
                    section = section,
                    allowDiskDecode = true,
                    maxEdge = edge,
                    requireSoftware = software,
                    minEdge = minEdge,
                )?.let {
                    return@withContext it
                }
                for (url in ranked) {
                    for (candidate in routes(url)) {
                        image(app, candidate, edge, false, software)
                            ?.takeIf { url.startsWith("file://", ignoreCase = true) || meetsMin(url, it) }
                            ?.let { return@withContext selected(url, it) }
                    }
                    val seedHint = rescueHint ?: PublicArtworkSeeds[url]
                    seedHint?.let { hint ->
                        OnlineCoverFallback.cachedFileUri(app, hint.title, hint.artist)?.let { localUri ->
                            image(app, localUri, edge, false, software)
                                ?.takeIf { meetsMin(url, it) }
                                ?.let { return@withContext selected(url, it) }
                        }
                    }
                }
                // Handle empty remote URL list when a track hint is available (cached disk hit first, then online China HD rescue).
                if (ranked.isEmpty() && rescueHint != null) {
                    val syntheticKey = rescueMemoryKey(rescueHint)
                    RemoteCoverDiskCache.getCachedBitmapSync(
                        app = app,
                        choices = listOf(syntheticKey),
                        section = section,
                        allowDiskDecode = true,
                        maxEdge = edge,
                        requireSoftware = software,
                        minEdge = minEdge,
                    )?.let { return@withContext it }
                    OnlineCoverFallback.cachedFileUri(app, rescueHint.title, rescueHint.artist)?.let { localUri ->
                        image(app, localUri, edge, false, software)?.let { bmp ->
                            return@withContext selected(syntheticKey, bmp)
                        }
                    }
                    if (!online) return@withContext null
                    val rescued = locks[Math.floorMod(syntheticKey.hashCode(), locks.size)].withLock {
                        OnlineCoverFallback.cachedFileUri(app, rescueHint.title, rescueHint.artist)?.let { localUri ->
                            image(app, localUri, edge, false, software)?.let { return@withLock it }
                        }
                        suspend fun fetch(candidate: String): Bitmap? =
                            withTimeoutOrNull(if (edge > 512) 4_000L else 3_000L) {
                                image(app, candidate, edge, true, software)
                            }
                        val saved = alias(syntheticKey)?.let(::fullQualityArtwork)
                        if (saved != null) {
                            fetch(saved)?.let { return@withLock it }
                        }
                        rescueChinaHdCover(app, syntheticKey, rescueHint, saved, ::fetch)?.let { (alternative, art) ->
                            remember(prefs, aliasKey(syntheticKey), alternative)
                            RemoteCoverDiskCache.persist(app, alternative, art)
                            return@withLock art
                        }
                        null
                    }
                    if (rescued != null) return@withContext selected(syntheticKey, rescued, markHdIfSmall = true)
                    return@withContext null
                }
                if (!online) return@withContext null
                val remoteOnly = ranked.filterNot { it.startsWith("file://", ignoreCase = true) }
                val origins = remoteOnly.distinctBy { runCatching { URI(it).host }.getOrNull() }.take(3)
                val plan = (origins + remoteOnly).distinct()
                for ((index,url) in plan.withIndex()) {
                    var fetchedPrimaryHd = false
                    val bitmap = locks[Math.floorMod(url.hashCode(),locks.size)].withLock {
                        for (candidate in routes(url)) {
                            image(app, candidate, edge, false, software)
                                ?.takeIf { meetsMin(url, it) }
                                ?.let { return@withLock it }
                        }
                        val slowOverseas = isOverseasCoverUrl(url)
                        suspend fun fetch(candidate: String, overseasTight: Boolean = false): Bitmap? {
                            val timeoutMs = when {
                                overseasTight -> 1_800L
                                edge > 512 -> 4_500L
                                else -> 3_500L
                            }
                            return withTimeoutOrNull(timeoutMs) {
                                image(app, candidate, edge, true, software)
                            }
                        }
                        val primary = fullQualityArtwork(url)
                        val saved = alias(url)?.let(::fullQualityArtwork)
                        if (saved != null && OnlineMaterials.enabled(app)) {
                            fetch(saved)?.let {
                                fetchedPrimaryHd = true
                                return@withLock it
                            }
                        }
                        fetch(primary, overseasTight = slowOverseas)?.let {
                            fetchedPrimaryHd = true
                            return@withLock it
                        }
                        val hint = rescueHint ?: PublicArtworkSeeds[url]
                        if (hint != null && index < 3 && OnlineMaterials.enabled(app)) {
                            rescueChinaHdCover(app, url, hint, saved) { candidate ->
                                fetch(candidate, overseasTight = false)
                            }?.let { (alternative, art) ->
                                remember(prefs, aliasKey(url), alternative)
                                RemoteCoverDiskCache.persist(app, alternative, art)
                                return@withLock art
                            }
                        }
                        // Never mark hdAttempted on downgraded raw-URL fallback after primary HD failed/timed out.
                        if (primary != url) fetch(url, overseasTight = slowOverseas)?.let { return@withLock it }
                        if (hint != null && index < 3) {
                            val fallbackFile = OnlineCoverFallback.resolve(app, hint.title, hint.artist, hint.album, hint.durationMs)
                            if (fallbackFile != null) {
                                image(app, fallbackFile, edge, false, software)
                            } else null
                        } else null
                    }
                    if (bitmap != null) return@withContext selected(url, bitmap, markHdIfSmall = fetchedPrimaryHd)
                }
                // If online HD fetch failed transiently, gracefully fall back to any cached thumbnail.
                if (minEdge > 0) {
                    RemoteCoverDiskCache.getCachedBitmapSync(
                        app = app,
                        choices = ranked,
                        section = section,
                        allowDiskDecode = true,
                        maxEdge = edge,
                        requireSoftware = software,
                        minEdge = 0,
                    )?.let { return@withContext it }
                }
                null
            } catch (cancelled: CancellationException) { throw cancelled }
              catch (_: Exception) { null }
        }
}
