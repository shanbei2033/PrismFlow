package io.github.shanbei2033.prismwave.nativeapp.ui

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.core.graphics.drawable.toBitmap
import androidx.lifecycle.compose.LifecycleStartEffect
import coil.imageLoader
import coil.memory.MemoryCache
import coil.request.ImageRequest
import coil.request.SuccessResult
import coil.size.Scale
import io.github.shanbei2033.prismwave.nativeapp.catalog.AndroidMetadataCover
import io.github.shanbei2033.prismwave.nativeapp.catalog.MaxTagArtworkBytes
import io.github.shanbei2033.prismwave.nativeapp.catalog.OnlineCoverFallback
import io.github.shanbei2033.prismwave.nativeapp.catalog.readEmbeddedAudioTags
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

internal data class PrismPlayerArt(val bitmap: Bitmap?, val mesh: PrismFlowMesh)

// Avoid reading the same audio file on every expand/collapse. Eviction never
// recycles a bitmap, because the outgoing morph may still reference it.
private val embeddedCache = object : LruCache<String, Bitmap>(12 * 1024 * 1024) {
    override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
}

// Keep recent FullPlay resolved cover+mesh snapshots in memory so track switching
// (Next/Previous) renders cached covers immediately on Frame 0 without fallback flash.
private val recentPlayerArtCache = LruCache<String, PrismPlayerArt>(16)

private fun recentPlayerArtKey(trackId: String, uri: String?, edge: Int, cacheRevision: Int): String =
    "$trackId|${uri.orEmpty()}|$edge|$cacheRevision"

private fun quantizedPlayerArtEdge(widthPx: Int): Int =
    ((widthPx + 127) / 128 * 128).coerceIn(384, 1536)

internal fun fallbackPlayerArt(trackId: String): PrismPlayerArt {
    val ink = identityPalette(trackId).colors.map { it.color().toArgb() }
    return PrismPlayerArt(null, PrismFlowMesh.sample(24, 16, IntArray(384) { ink[(it % 24) / 8] }))
}

internal fun lookupCachedPlayerArtSync(track: PrismTrack, widthPx: Int): PrismPlayerArt? {
    val edge = quantizedPlayerArtEdge(widthPx)
    val key = recentPlayerArtKey(track.id, track.artworkUri, edge, ArtworkCache.revision.value)
    return recentPlayerArtCache.get(key)?.takeUnless { it.bitmap?.isRecycled == true }
}

internal const val FULL_PLAY_HD_RESCUE_MIN_EDGE = 600

private object HdRescueAttemptCache {
    private const val MAX_KEYS = 128
    private val lock = Any()
    private val completed = LinkedHashSet<String>(32)

    fun key(trackId: String, uri: String?, cacheRevision: Int): String =
        "$trackId|${uri.orEmpty()}|$cacheRevision"

    fun isCompleted(key: String): Boolean = synchronized(lock) { key in completed }

    fun markCompleted(key: String) {
        synchronized(lock) {
            completed.remove(key)
            completed.add(key)
            if (completed.size > MAX_KEYS) {
                completed.iterator().let { it.next(); it.remove() }
            }
        }
    }

    fun clear(key: String) {
        synchronized(lock) { completed.remove(key) }
    }
}

internal fun shouldTriggerFullPlayHdCoverRescue(
    width: Int,
    height: Int,
    isLocal: Boolean,
    online: Boolean,
    title: String,
    edge: Int,
    alreadyAttempted: Boolean = false,
): Boolean {
    if (alreadyAttempted || isLocal || !online || edge < FULL_PLAY_HD_RESCUE_MIN_EDGE || title.isBlank()) return false
    return maxOf(width, height) < FULL_PLAY_HD_RESCUE_MIN_EDGE
}

internal fun isPlayerArtDimensionHdReady(
    width: Int,
    height: Int,
    uri: String?,
    edge: Int,
    online: Boolean,
    hdAttempted: Boolean,
): Boolean {
    val clean = uri?.takeIf(String::isNotBlank) ?: return true
    if (!online || edge < 640 || !isRemoteArtworkUri(clean)) return true
    return remoteCoverMeetsMinEdge(width, height, minOf(edge, 640), hdAttempted)
}

private fun isPlayerArtHdReady(
    art: PrismPlayerArt,
    uri: String?,
    edge: Int,
    online: Boolean,
): Boolean {
    val bmp = art.bitmap?.takeUnless { it.isRecycled } ?: return false
    val clean = uri?.takeIf(String::isNotBlank) ?: return true
    val normalized = if (isRemoteArtworkUri(clean)) normalizeRemoteCoverUrl(clean) else clean
    return isPlayerArtDimensionHdReady(
        width = bmp.width,
        height = bmp.height,
        uri = normalized,
        edge = edge,
        online = online,
        hdAttempted = RemoteCoverDiskCache.isHdAttempted(normalized),
    )
}

/**
 * Pre-warms neighbor queue tracks (both remote HTTPS and local file/content artwork) into
 * [recentPlayerArtCache] off the main thread for zero-flash Next/Prev skips.
 */
internal suspend fun prewarmPlayerArt(context: Context, track: PrismTrack, widthPx: Int, online: Boolean) {
    val uri = track.artworkUri?.takeIf(String::isNotBlank) ?: return
    val edge = quantizedPlayerArtEdge(widthPx)
    val key = recentPlayerArtKey(track.id, uri, edge, ArtworkCache.revision.value)
    val existing = recentPlayerArtCache.get(key)
    if (existing != null && isPlayerArtHdReady(existing, uri, edge, online)) return
    if (isRemoteArtworkUri(uri)) {
        val normalizedUri = normalizeRemoteCoverUrl(uri)
        // ArtworkLookup.load checks RemoteCoverDiskCache + Coil disk cache even when offline.
        val remote = ArtworkLookup.load(context, listOf(normalizedUri), null, online, edgeOverride = edge) ?: return
        val resolved = withContext(Dispatchers.Default) {
            PrismPlayerArt(remote, bitmapPalette(remote))
        }
        recentPlayerArtCache.put(key, resolved)
        return
    }
    val parsed = Uri.parse(uri)
    val resolved = withContext(Dispatchers.IO) {
        val file = parsed.path?.takeIf { parsed.scheme.equals("file", ignoreCase = true) }?.let(::File)
        val revision = file?.let {
            if (it.isFile) "${it.lastModified()}:${it.length()}" else return@withContext null
        }.orEmpty()
        val audio = track.embeddedArtSource
        val original = if (audio != null) tryLoad {
            readOriginal(context, audio, "$audio|$uri|$revision|$edge", edge)
        } else null
        val bitmap = original ?: withTimeoutOrNull(5_000L) {
            tryLoad { decodeUri(context, uri, edge, revision) }
        }
        bitmap?.let { PrismPlayerArt(it, bitmapPalette(it)) }
    }
    if (resolved != null) {
        recentPlayerArtCache.put(key, resolved)
    }
}

private suspend fun readOriginal(context: Context, source: String, key: String, edge: Int): Bitmap? {
    embeddedCache.get(key)?.let { return it }
    val resolver = context.contentResolver
    val uri = Uri.parse(source)
    if (uri.scheme != "content") return null
    val native = try {
        MediaMetadataRetriever().use { reader ->
            resolver.openAssetFileDescriptor(uri, "r")?.use { fd ->
                if (fd.declaredLength >= 0L) reader.setDataSource(fd.fileDescriptor, fd.startOffset, fd.declaredLength)
                else reader.setDataSource(fd.fileDescriptor)
                reader.embeddedPicture?.takeIf { it.size in 1..MaxTagArtworkBytes }
            }
        }
    } catch (cancelled: CancellationException) { throw cancelled }
      catch (_: Exception) { null }
    currentCoroutineContext().ensureActive()
    val bytes = native ?: resolver.openInputStream(uri)?.buffered()?.use(::readEmbeddedAudioTags)?.artwork
        ?: return null
    currentCoroutineContext().ensureActive()
    return AndroidMetadataCover.decodeCover(bytes, edge).also { embeddedCache.put(key, it) }
}

private suspend fun decodeUri(context: Context, uri: String, edge: Int, revision: String): Bitmap? {
    val request = ImageRequest.Builder(context).data(uri).size(edge, edge)
        .scale(Scale.FIT).allowHardware(false)
        // The Dock's decoded thumbnail must never satisfy the full-size request.
        .memoryCacheKey("player-art:" + edge + ":" + uri + ":" + revision)
        .build()
    return (context.imageLoader.execute(request) as? SuccessResult)?.drawable?.toBitmap()
}

private suspend fun tryLoad(block: suspend () -> Bitmap?): Bitmap? = try {
    block()
} catch (cancelled: CancellationException) { throw cancelled }
  catch (_: Exception) { null }

private fun bitmapPalette(bitmap: Bitmap): PrismFlowMesh {
    val cpuBitmap = if (bitmap.config == Bitmap.Config.HARDWARE) {
        bitmap.copy(Bitmap.Config.ARGB_8888, false)
    } else {
        bitmap
    }
    val sample = Bitmap.createScaledBitmap(cpuBitmap, 96, 96, true)
    val pixels = IntArray(96 * 96)
    try {
        sample.getPixels(pixels, 0, 96, 0, 0, 96, 96)
    } finally {
        if (sample !== cpuBitmap && sample !== bitmap) sample.recycle()
        if (cpuBitmap !== bitmap && !cpuBitmap.isRecycled) cpuBitmap.recycle()
    }
    return PrismFlowMesh.sample(96, 96, pixels)
}

@Composable
internal fun rememberPlayerArt(track: PrismTrack, widthPx: Int): State<PrismPlayerArt> {
    val context = LocalContext.current.applicationContext
    val edge = quantizedPlayerArtEdge(widthPx)
    val online = LocalArtworkOnline.current
    val cacheRevision by ArtworkCache.revision.collectAsState()
    var foreground by remember { mutableStateOf(true) }
    LifecycleStartEffect(Unit) {
        foreground = true
        onStopOrDispose { foreground = false }
    }
    val uri = track.artworkUri
    val audio = track.embeddedArtSource
    val memoryKey = remember(track.id, uri, edge, cacheRevision) {
        recentPlayerArtKey(track.id, uri, edge, cacheRevision)
    }
    val fallback = remember(track.id) { fallbackPlayerArt(track.id) }
    // Key strictly on track.id so same-track artworkUri/edge/cacheRevision updates NEVER wipe
    // the visible cover back to AbstractCover while the replacement bitmap decodes.
    return key(track.id) {
        val loadedUri = remember(track.id) { mutableStateOf<String?>(null) }
        val initialArt = remember(track.id) {
            recentPlayerArtCache.get(memoryKey)?.takeUnless { it.bitmap?.isRecycled == true }
                ?.also { hit ->
                    if (isPlayerArtHdReady(hit, uri, edge, online)) {
                        loadedUri.value = uri?.let { if (isRemoteArtworkUri(it)) normalizeRemoteCoverUrl(it) else it }
                    }
                }
                ?: uri?.takeIf(String::isNotBlank)?.let { targetUri ->
                    if (isRemoteArtworkUri(targetUri)) {
                        val normalized = normalizeRemoteCoverUrl(targetUri)
                        // Allow any cached resolution / HARDWARE bitmap for instant Frame-0 render;
                        // produceState upgrades thumbnails to crisp HD off-main with zero flash.
                        val mem = RemoteCoverDiskCache.getMemorySync(fullQualityArtwork(normalized), requireSoftware = false, minEdge = 0)
                            ?: RemoteCoverDiskCache.getMemorySync(normalized, requireSoftware = false, minEdge = 0)
                        mem?.let { PrismPlayerArt(it, fallback.mesh) }
                    } else {
                        val coilMem = context.imageLoader.memoryCache
                            ?.get(MemoryCache.Key("prism-art:$targetUri:$cacheRevision"))
                            ?.bitmap
                            ?.takeUnless { it.isRecycled }
                        coilMem?.let { PrismPlayerArt(it, fallback.mesh) }
                    }
                }
                ?: fallback
        }
        produceState(initialArt, uri, audio, edge, online, foreground, cacheRevision) {
            val rescueKey = HdRescueAttemptCache.key(track.id, uri, cacheRevision)
            val rescueDone = HdRescueAttemptCache.isCompleted(rescueKey)
            if (uri.isNullOrBlank()) {
                val cachedBlank = recentPlayerArtCache.get(memoryKey)?.takeUnless { it.bitmap?.isRecycled == true }
                val cachedBmp = cachedBlank?.bitmap
                val cachedW = cachedBmp?.width ?: 0
                val cachedH = cachedBmp?.height ?: 0
                if (cachedBlank != null &&
                    !shouldTriggerFullPlayHdCoverRescue(cachedW, cachedH, track.isLocal, online, track.title, edge, rescueDone)
                ) {
                    value = cachedBlank
                    return@produceState
                }
                loadedUri.value = null
                if (shouldTriggerFullPlayHdCoverRescue(cachedW, cachedH, track.isLocal, online, track.title, edge, rescueDone)) {
                    val rescuedUrl = OnlineCoverFallback.resolveHighResCover(
                        title = track.title,
                        artist = track.artist,
                        album = track.album,
                        durationMs = track.durationMs,
                    )?.let(::normalizeRemoteCoverUrl)
                    val rescuedBitmap = if (rescuedUrl != null) {
                        ArtworkLookup.load(context, listOf(rescuedUrl), null, online = true, edgeOverride = edge)
                    } else null
                    if (rescuedBitmap != null && !rescuedBitmap.isRecycled) {
                        val rescuedMax = maxOf(rescuedBitmap.width, rescuedBitmap.height)
                        if (rescuedMax >= FULL_PLAY_HD_RESCUE_MIN_EDGE) HdRescueAttemptCache.clear(rescueKey)
                        else HdRescueAttemptCache.markCompleted(rescueKey)
                        val resolved = withContext(Dispatchers.Default) {
                            PrismPlayerArt(rescuedBitmap, bitmapPalette(rescuedBitmap))
                        }
                        loadedUri.value = rescuedUrl
                        recentPlayerArtCache.put(memoryKey, resolved)
                        value = resolved
                        return@produceState
                    } else {
                        HdRescueAttemptCache.markCompleted(rescueKey)
                    }
                }
                value = cachedBlank ?: fallback
                return@produceState
            }
            val exactHit = recentPlayerArtCache.get(memoryKey)?.takeUnless { it.bitmap?.isRecycled == true }
            if (exactHit != null) {
                val normalizedExact = if (isRemoteArtworkUri(uri)) normalizeRemoteCoverUrl(uri) else uri
                val exactBmp = exactHit.bitmap
                val exactNeedsRescue = exactBmp == null || shouldTriggerFullPlayHdCoverRescue(
                    width = exactBmp.width,
                    height = exactBmp.height,
                    isLocal = track.isLocal,
                    online = online,
                    title = track.title,
                    edge = edge,
                    alreadyAttempted = rescueDone,
                )
                if (isPlayerArtHdReady(exactHit, uri, edge, online) && !exactNeedsRescue) {
                    loadedUri.value = normalizedExact
                    value = exactHit
                    return@produceState
                }
                // Keep showing offline/thumbnail hit on screen while upgrading to HD online below.
                if (value.bitmap == null || value.mesh === fallback.mesh) {
                    value = exactHit
                }
            }
            if (isRemoteArtworkUri(uri)) {
                val normalizedUri = normalizeRemoteCoverUrl(uri)
                val seedBitmap = value.bitmap?.takeUnless { it.isRecycled }
                // If seeded from a thumbnail/hardware cache hit, compute palette immediately while keeping it displayed.
                if (seedBitmap != null && value.mesh === fallback.mesh) {
                    val seeded = withContext(Dispatchers.Default) {
                        PrismPlayerArt(seedBitmap, bitmapPalette(seedBitmap))
                    }
                    value = seeded
                }
                val sameUri = loadedUri.value == normalizedUri
                val minHdEdge = minOf(edge, 640)
                val seedTooSmall = seedBitmap != null && online &&
                    maxOf(seedBitmap.width, seedBitmap.height) < minHdEdge &&
                    !RemoteCoverDiskCache.isHdAttempted(normalizedUri)
                val needsFullRes = !sameUri || seedBitmap == null || seedTooSmall
                val fullRes = if (needsFullRes) {
                    ArtworkLookup.load(context, listOf(normalizedUri), null, online, edgeOverride = edge) ?: seedBitmap
                } else {
                    seedBitmap
                }
                if (fullRes != null && !fullRes.isRecycled) {
                    val resolved = if (fullRes === value.bitmap && value.mesh !== fallback.mesh) {
                        value
                    } else {
                        withContext(Dispatchers.Default) {
                            PrismPlayerArt(fullRes, bitmapPalette(fullRes))
                        }
                    }
                    loadedUri.value = normalizedUri
                    recentPlayerArtCache.put(memoryKey, resolved)
                    value = resolved
                }
                // China-fast HD cover rescue when Trends/Deezer FullPlay artwork failed or decoded < 600px.
                val currentBmp = fullRes?.takeUnless { it.isRecycled }
                val currentW = currentBmp?.width ?: 0
                val currentH = currentBmp?.height ?: 0
                if (shouldTriggerFullPlayHdCoverRescue(currentW, currentH, track.isLocal, online, track.title, edge, rescueDone)) {
                    val rescuedUrl = OnlineCoverFallback.resolveHighResCover(
                        title = track.title,
                        artist = track.artist,
                        album = track.album,
                        durationMs = track.durationMs,
                    )?.let(::normalizeRemoteCoverUrl)
                    var upgradedMax = maxOf(currentW, currentH)
                    if (rescuedUrl != null && rescuedUrl != normalizedUri) {
                        val rescuedBmp = ArtworkLookup.load(
                            app = context,
                            choices = listOf(rescuedUrl),
                            section = null,
                            online = true,
                            edgeOverride = edge,
                        )?.takeUnless { it.isRecycled }
                        val rescuedMax = rescuedBmp?.let { maxOf(it.width, it.height) } ?: 0
                        if (rescuedBmp != null && rescuedMax > upgradedMax) {
                            upgradedMax = rescuedMax
                            withContext(Dispatchers.IO) {
                                RemoteCoverDiskCache.persist(context, normalizedUri, rescuedBmp)
                            }
                            val upgraded = withContext(Dispatchers.Default) {
                                PrismPlayerArt(rescuedBmp, bitmapPalette(rescuedBmp))
                            }
                            loadedUri.value = normalizedUri
                            recentPlayerArtCache.put(memoryKey, upgraded)
                            value = upgraded
                        }
                    }
                    if (upgradedMax >= FULL_PLAY_HD_RESCUE_MIN_EDGE) {
                        HdRescueAttemptCache.clear(rescueKey)
                    } else {
                        HdRescueAttemptCache.markCompleted(rescueKey)
                    }
                }
                return@produceState
            }
            val parsed = Uri.parse(uri)
            val file = parsed.path?.takeIf { parsed.scheme.equals("file", ignoreCase = true) }?.let(::File)
            var loadedRevision: String? = null
            var attempts = 0
            while (isActive && foreground) {
                val revision = withContext(Dispatchers.IO) {
                    file?.let {
                        if (it.isFile) it.lastModified().toString() + ":" + it.length() else "missing"
                    }.orEmpty()
                }
                if (revision == "missing") {
                    if (value.bitmap != null) value = fallback
                    loadedRevision = revision
                    delay(2_000L)
                    continue
                }
                if (revision != loadedRevision) {
                    val art = withContext(Dispatchers.IO) {
                        val original = if (audio != null) tryLoad {
                            readOriginal(context, audio, audio + "|" + uri + "|" + revision + "|" + edge, edge)
                        } else null
                        val bitmap = original ?: withTimeoutOrNull(7_000L) {
                            tryLoad { decodeUri(context, uri, edge, revision) }
                        }
                        bitmap?.let { PrismPlayerArt(it, bitmapPalette(it)) }
                    }
                    if (art != null) {
                        recentPlayerArtCache.put(memoryKey, art)
                        value = art
                        loadedRevision = revision
                        attempts = 0
                    } else if (++attempts < 3) {
                        delay(if (attempts == 1) 500L else 1_500L)
                        continue
                    } else {
                        loadedRevision = revision
                        attempts = 0
                    }
                }
                if (file == null) break
                // Atomic replacements can retain their path. Watch just this visible file while foregrounded.
                delay(2_000L)
            }
        }
    }
}

private val playerScheme = darkColorScheme(
    onSurface = Color.White, onSurfaceVariant = Color.White.copy(alpha = .88f),
    primary = Color(0xFFDAD8FF), error = Color(0xFFFFDFD9)
)

/** The water field compresses highlights in either app theme. Settings keep the app theme. */
@Composable
internal fun PlayerForeground(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = playerScheme) {
        CompositionLocalProvider(LocalPrismDark provides true, LocalContentColor provides Color.White, content = content)
    }
}

@Composable
internal fun PlayerArtwork(art: PrismPlayerArt, track: PrismTrack, modifier: Modifier, radius: Dp) {
    val bitmap = art.bitmap?.takeUnless { it.isRecycled }
    if (bitmap == null) {
        // Avoid launching a competing AsyncImage/RemoteArtwork fetch while rememberPlayerArt
        // is already loading the full-resolution bitmap (prevents cold-cache double-swap flash).
        AbstractCover(modifier.clip(RoundedCornerShape(radius)), track.title.hashCode())
    } else {
        Image(remember(bitmap) { bitmap.asImageBitmap() }, contentDescription = null,
            modifier = modifier.clip(RoundedCornerShape(radius)), contentScale = ContentScale.Crop,
            filterQuality = FilterQuality.Medium)
    }
}
