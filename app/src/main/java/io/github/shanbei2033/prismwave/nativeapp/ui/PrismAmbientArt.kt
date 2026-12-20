package io.github.shanbei2033.prismwave.nativeapp.ui

import android.animation.ValueAnimator
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.RectF
import android.net.Uri
import android.util.LruCache
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalContext
import androidx.core.graphics.drawable.toBitmap
import androidx.lifecycle.compose.LifecycleResumeEffect
import coil.imageLoader
import coil.request.CachePolicy
import coil.request.ImageRequest
import coil.request.SuccessResult
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

private val paletteCache = LruCache<String,PrismPalette>(64)

@Composable
internal fun rememberPrismPalette(uri: String?, identity: String, retainDuringLoad: Boolean = false): State<PrismPalette> {
    val context = LocalContext.current.applicationContext
    val online = LocalArtworkOnline.current
    val fallback = remember(identity) { identityPalette(identity) }
    return produceState(fallback, uri, identity, retainDuringLoad, online) {
        if (!retainDuringLoad || uri.isNullOrBlank()) value = fallback
        if (uri.isNullOrBlank()) return@produceState
        val parsed = Uri.parse(uri)
        val localFile = parsed.path?.takeIf { parsed.scheme.equals("file", ignoreCase = true) }?.let(::File)
        var observedKey: String? = null
        var attempt = 0
        val retries = longArrayOf(400L, 1_100L)
        while (isActive) {
            // Imports and manual overrides can atomically replace the file behind the same cover URI.
            val revision = withContext(Dispatchers.IO) {
                localFile?.let { file -> "${file.lastModified()}:${file.length()}" }.orEmpty()
            }
            val key = "$uri|$revision"
            if (key != observedKey) {
                observedKey = key
                attempt = 0
            }
            if (attempt < 3) {
                val result = paletteCache.get(key) ?: withTimeoutOrNull(6_500L) {
                    withContext(Dispatchers.IO) {
                        runCatching {
                            val ownBitmap = localFile != null
                            val bitmap = if (localFile != null) decodeSmallPaletteBitmap(localFile)
                                else {
                                    val request = ImageRequest.Builder(context).data(parsed)
                                        .size(64, 64).allowHardware(false)
                                        .networkCachePolicy(if (online) CachePolicy.ENABLED else CachePolicy.DISABLED)
                                        .build()
                                    (context.imageLoader.execute(request) as? SuccessResult)
                                        ?.drawable?.toBitmap(64, 64, Bitmap.Config.ARGB_8888)
                                } ?: return@runCatching null
                            try {
                                val width = bitmap.width
                                val height = bitmap.height
                                val pixels = IntArray(width * height)
                                bitmap.getPixels(pixels, 0, width, 0, 0, width, height)
                                extractPalette(width, height, pixels, key).also { paletteCache.put(key, it) }
                            } finally {
                                if (ownBitmap) bitmap.recycle()
                            }
                        }.getOrElse { error ->
                            if (error is CancellationException) throw error
                            null
                        }
                    }
                }
                if (result != null) {
                    value = result
                    attempt = 3
                } else {
                    attempt++
                    if (retainDuringLoad && attempt < 3) {
                        delay(retries[attempt - 1])
                        continue
                    }
                    value = fallback
                    attempt = 3
                }
            }
            // Only the open player watches its active local file; lists do one bounded load.
            if (!retainDuringLoad || localFile == null) break
            delay(2_000L)
        }
    }
}

private fun decodeSmallPaletteBitmap(file: File): Bitmap? {
    val path = file.absolutePath
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(path, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 128) sample *= 2
    val decoded = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply {
        inSampleSize = sample
        inPreferredConfig = Bitmap.Config.ARGB_8888
    }) ?: return null
    val reduced = Bitmap.createScaledBitmap(decoded, 64, 64, true)
    if (reduced !== decoded) decoded.recycle()
    return reduced
}

internal fun PrismSwatch.color() = Color.hsl(hue, saturation, lightness)

internal fun prismAmbientSurfaceColor(mesh: PrismFlowMesh): Color {
    // Lower centre of the actual field, not the app's theme color.
    val colors = mesh.rgb
    return lerp(Color(0xFF111114), Color(colors[12] / 255f, colors[13] / 255f, colors[14] / 255f), .48f)
}

@Composable
internal fun PrismAmbientField(modifier: Modifier, mesh: PrismFlowMesh, movingAllowed: Boolean, landscape: Boolean) {
    var resumed by remember { mutableStateOf(false) }
    LifecycleResumeEffect(Unit) {
        resumed = true
        onPauseOrDispose { resumed = false }
    }
    val moving = resumed && movingAllowed && ValueAnimator.areAnimatorsEnabled()
    val frame = remember { mutableStateOf<Bitmap?>(null) }
    val paint = remember { Paint(Paint.FILTER_BITMAP_FLAG or Paint.DITHER_FLAG) }
    val destination = remember { RectF() }
    val clock = remember { mutableLongStateOf(0L) }
    val presented = remember { mutableStateOf(mesh) }
    LaunchedEffect(mesh, moving, movingAllowed, landscape) {
        if (!movingAllowed && frame.value != null) return@LaunchedEffect
        val field = if (landscape) PrismWaterRaster(104, 72) else PrismWaterRaster(72, 104)
        suspend fun render(colors: PrismFlowMesh, elapsed: Long): Bitmap = withContext(Dispatchers.Default) {
            val pixels = field.render(elapsed / 1_000_000_000f, colors)
            Bitmap.createBitmap(pixels, field.width, field.height, Bitmap.Config.ARGB_8888)
        }
        if (!moving) {
            frame.value = render(mesh, clock.longValue)
            presented.value = mesh
            return@LaunchedEffect
        }
        val base = withFrameNanos { it }
        val start = clock.longValue
        val prior = presented.value
        var previous = base - 42_000_000L
        while (isActive) {
            val now = withFrameNanos { it }
            if (now - previous < 42_000_000L) continue
            val t = ((now - base) / 680_000_000f).coerceIn(0f, 1f)
            val colors = prior.blend(mesh, t * t * (3f - 2f * t))
            val elapsed = start + now - base
            frame.value = render(colors, elapsed)
            presented.value = colors
            clock.longValue = elapsed
            previous = now
        }
    }
    Canvas(modifier) {
        if (size.width <= 0f || size.height <= 0f) return@Canvas
        val image = frame.value
        if (image == null) drawRect(prismAmbientSurfaceColor(mesh))
        else drawIntoCanvas {
            destination.set(0f, 0f, size.width, size.height)
            it.nativeCanvas.drawBitmap(image, null, destination, paint)
        }
    }
}

@Composable
internal fun PrismGeneratedCover(modifier: Modifier, identity: String, source: String?, subdued: Boolean = false) {
    val palette by rememberPrismPalette(source,identity)
    val ink=palette.colors.map { it.color() }
    Canvas(modifier) {
        if(size.width<=0||size.height<=0)return@Canvas
        val weight=if(subdued).34f else .83f
        val base=Color(0xFF303847)
        val shade=ink.map { lerp(base,it,weight) }
        val dx=(identity.hashCode().toUInt()%79u).toFloat()/100f+.1f
        drawRect(Brush.linearGradient(listOf(shade[0],shade[1],shade[2]),start=Offset(dx*size.width,0f),end=Offset((1f-dx)*size.width,size.height)))
        drawRect(Brush.radialGradient(listOf(ink[2].copy(alpha=if(subdued).19f else .48f),Color.Transparent),
            center=Offset(size.width*.78f,size.height*.34f),radius=maxOf(size.width,size.height)*.65f))
        drawRect(Brush.linearGradient(listOf(Color.Transparent,Color(0x28080A12),Color.Transparent),
            start=Offset(0f,size.height*.10f),end=Offset(size.width*.82f,size.height*.89f)))
    }
}

