package io.github.shanbei2033.prismwave.nativeapp.ui

import android.graphics.Bitmap
import android.graphics.Paint
import android.graphics.RectF
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.lifecycle.compose.LifecycleResumeEffect
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlin.math.floor
import kotlin.math.max

internal class PrismOrganicFieldRaster(
    val width: Int = 72,
    val height: Int = 104,
    private val seed: Int = 0x51a7c3d9,
) {
    init { require(width > 1 && height > 1) }

    private val output = IntArray(width * height)
    private val color = FloatArray(3)
    private val broadFront = FloatArray(width * height)
    private val broadBack = FloatArray(width * height)
    private var broadCellZ = Int.MIN_VALUE
    private val dither = FloatArray(width * height) { index ->
        val column = index % width
        val row = index / width
        val cell = (column * 39 + row * 53 + (column xor row) * 11) and 63
        (cell / 63f - .5f) * .7f + .5f
    }

    fun render(seconds: Float, mesh: PrismFlowMesh): IntArray {
        val palette = mesh.rgb
        val last = PrismFlowMesh.TEXTURE - 1
        val stride = PrismFlowMesh.TEXTURE * 3
        val safeTime = if (seconds.isFinite()) seconds.coerceAtLeast(0f) else 0f
        val broadCoordinateZ = safeTime * .16f
        val currentBroadCellZ = floor(broadCoordinateZ).toInt()
        if (currentBroadCellZ != broadCellZ) {
            rebuildBroadNoiseLayers(currentBroadCellZ)
            broadCellZ = currentBroadCellZ
        }
        val broadBlendZ = smooth(broadCoordinateZ - currentBroadCellZ)

        for (row in 0 until height) {
            val normalizedY = (row + .5f) / height
            for (column in 0 until width) {
                val normalizedX = (column + .5f) / width
                val index = row * width + column
                val broad = mix(broadFront[index], broadBack[index], broadBlendZ) * 2f - 1f
                val detail = valueNoise(normalizedX * 3.2f + broad * .32f,
                    normalizedY * 3.4f - broad * .22f, safeTime * .24f, 0x2468ace1)
                val lower = valueNoise(normalizedX * 1.35f + detail * .16f,
                    normalizedY * 1.55f + broad * .18f, safeTime * .11f, 0x7f4a7c15)
                val flowX = normalizedX + broad * .12f + detail * .038f
                val flowY = normalizedY + broad * .085f + lower * .065f
                val across = flowX * 2.25f - .125f
                val left = if (across < 1f) 0 else 1
                val horizontal = ease(across - left)
                val vertical = ease((flowY - .09f) / .82f)
                val pixelX = ((.5f + (flowX - .5f) * width.toFloat() / maxOf(width, height))
                    .coerceIn(0f, 1f) * last)
                val pixelY = ((.5f + (flowY - .5f) * height.toFloat() / maxOf(width, height))
                    .coerceIn(0f, 1f) * last)
                val textureX = pixelX.toInt().coerceAtMost(last - 1)
                val textureY = pixelY.toInt().coerceAtMost(last - 1)
                val texel = PrismFlowMesh.OFFSET + textureY * stride + textureX * 3
                for (channel in 0..2) {
                    val fieldColor = sample(palette, left * 3 + channel, 9, horizontal, vertical)
                    val textureColor = sample(palette, texel + channel, stride,
                        pixelX - textureX, pixelY - textureY)
                    color[channel] = fieldColor + (textureColor - fieldColor) * .12f
                }
                val mean = (color[0] + color[1] + color[2]) / 3f
                for (channel in 0..2) {
                    color[channel] = (mean + (color[channel] - mean) * 1.15f).coerceIn(0f, 255f)
                }

                val luminance = (.213f * color[0] + .715f * color[1] + .072f * color[2]) / 255f
                val highlightCompression = .88f / (1f + max(0f, luminance - .38f) * 2.05f)
                val light = highlightCompression * (.985f + lower * .025f) * organicControlScale(normalizedY)
                val shimmer = 255f * .006f * (.5f + .5f * lower)
                var packed = 0xff000000.toInt()
                for (channel in 0..2) {
                    val value = color[channel] * light + shimmer + dither[index]
                    packed = packed or ((value.toInt().coerceIn(0, 255) shl (16 - channel * 8)))
                }
                output[index] = packed
            }
        }
        return output
    }

    private fun rebuildBroadNoiseLayers(cellZ: Int) {
        for (row in 0 until height) {
            val normalizedY = (row + .5f) / height
            val coordinateY = normalizedY * 2.0f
            val cellY = floor(coordinateY).toInt()
            val blendY = smooth(coordinateY - cellY)
            for (column in 0 until width) {
                val normalizedX = (column + .5f) / width
                val coordinateX = normalizedX * 1.8f
                val cellX = floor(coordinateX).toInt()
                val blendX = smooth(coordinateX - cellX)
                val index = row * width + column
                broadFront[index] = interpolateNoisePlane(
                    cellX, cellY, cellZ, 0x13579bdf, blendX, blendY,
                )
                broadBack[index] = interpolateNoisePlane(
                    cellX, cellY, cellZ + 1, 0x13579bdf, blendX, blendY,
                )
            }
        }
    }

    private fun valueNoise(coordinateX: Float, coordinateY: Float, coordinateZ: Float, salt: Int): Float {
        val cellX = floor(coordinateX).toInt()
        val cellY = floor(coordinateY).toInt()
        val cellZ = floor(coordinateZ).toInt()
        val blendX = smooth(coordinateX - cellX)
        val blendY = smooth(coordinateY - cellY)
        val blendZ = smooth(coordinateZ - cellZ)
        val front = interpolateNoisePlane(cellX, cellY, cellZ, salt, blendX, blendY)
        val back = interpolateNoisePlane(cellX, cellY, cellZ + 1, salt, blendX, blendY)
        return mix(front, back, blendZ) * 2f - 1f
    }

    private fun interpolateNoisePlane(
        cellX: Int,
        cellY: Int,
        cellZ: Int,
        salt: Int,
        blendX: Float,
        blendY: Float,
    ): Float {
        return mix(
            mix(lattice(cellX, cellY, cellZ, salt), lattice(cellX + 1, cellY, cellZ, salt), blendX),
            mix(lattice(cellX, cellY + 1, cellZ, salt), lattice(cellX + 1, cellY + 1, cellZ, salt), blendX),
            blendY,
        )
    }

    private fun lattice(cellX: Int, cellY: Int, cellZ: Int, salt: Int): Float =
        hash(cellX, cellY, cellZ, seed xor salt).toFloat() / Int.MAX_VALUE

    private fun hash(cellX: Int, cellY: Int, cellZ: Int, salt: Int): Int {
        var value = salt xor (cellX * 0x1f123bb5) xor (cellY * 0x5f356495) xor (cellZ * 0x6c8e9cf5)
        value = (value xor (value ushr 16)) * 0x7feb352d
        value = (value xor (value ushr 15)) * 0x846ca68b.toInt()
        return (value xor (value ushr 16)) ushr 1
    }

    private fun sample(palette: FloatArray, offset: Int, stride: Int, horizontal: Float, vertical: Float): Float {
        val top = palette[offset] + (palette[offset + 3] - palette[offset]) * horizontal
        val bottom = palette[offset + stride] + (palette[offset + stride + 3] - palette[offset + stride]) * horizontal
        return top + (bottom - top) * vertical
    }

    private fun mix(first: Float, second: Float, amount: Float) = first + (second - first) * amount
    private fun smooth(value: Float) = value * value * (3f - 2f * value)
    private fun ease(value: Float) = smooth(value.coerceIn(0f, 1f))
}

internal fun organicControlScale(normalizedY: Float): Float {
    val top = .38f * (1f - (normalizedY / .22f).coerceIn(0f, 1f))
    val bottom = .42f * ((normalizedY - .60f) / .30f).coerceIn(0f, 1f)
    return 1f - max(top, bottom)
}

@Composable
internal fun PrismOrganicAmbientField(modifier: Modifier, mesh: PrismFlowMesh, movingAllowed: Boolean, landscape: Boolean) {
    var resumed by remember { mutableStateOf(false) }
    LifecycleResumeEffect(Unit) {
        resumed = true
        onPauseOrDispose { resumed = false }
    }
    val systemAnimationsEnabled = rememberSystemAnimationsEnabled()
    val moving = resumed && movingAllowed && systemAnimationsEnabled
    val frame = remember(landscape) { mutableStateOf<Bitmap?>(null) }
    val frameRevision = remember(landscape) { mutableLongStateOf(0L) }
    val frameBitmaps = remember(landscape) {
        val w = if (landscape) 104 else 72
        val h = if (landscape) 72 else 104
        arrayOf(
            Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888),
            Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888),
        )
    }
    var bufferIndex by remember(landscape) { mutableIntStateOf(0) }
    DisposableEffect(frameBitmaps, frame) {
        onDispose {
            frame.value = null
            frameBitmaps.forEach { if (!it.isRecycled) it.recycle() }
        }
    }
    val scrimBrush = remember {
        Brush.verticalGradient(colorStops = arrayOf(
            0f to Color.Black.copy(alpha = .24f),
            .10f to Color.Black.copy(alpha = .10f),
            .22f to Color.Transparent,
            .66f to Color.Transparent,
            .86f to Color.Black.copy(alpha = PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA * .72f),
            1f to Color.Black.copy(alpha = PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA),
        ))
    }
    val paint = remember { Paint(Paint.FILTER_BITMAP_FLAG or Paint.DITHER_FLAG) }
    val destination = remember { RectF() }
    val clock = remember { mutableLongStateOf(0L) }
    val presented = remember { mutableStateOf(mesh) }
    val field = remember(landscape) {
        if (landscape) PrismOrganicFieldRaster(104, 72) else PrismOrganicFieldRaster(72, 104)
    }
    LaunchedEffect(mesh, moving, movingAllowed, landscape, frameBitmaps) {
        if (!movingAllowed) {
            if (frame.value != null) return@LaunchedEffect
        }
        suspend fun present(colors: PrismFlowMesh, elapsed: Long) {
            val pixels = withContext(Dispatchers.Default) {
                field.render(elapsed / 1_000_000_000f, colors)
            }
            withContext(Dispatchers.Main.immediate) {
                val target = frameBitmaps[bufferIndex]
                if (target.isRecycled) return@withContext
                target.setPixels(pixels, 0, field.width, 0, 0, field.width, field.height)
                bufferIndex = 1 - bufferIndex
                frame.value = target
                frameRevision.longValue += 1L
                presented.value = colors
                clock.longValue = elapsed
            }
        }
        if (!moving) {
            present(mesh, clock.longValue)
            return@LaunchedEffect
        }
        val base = System.nanoTime()
        val start = clock.longValue
        val prior = presented.value
        while (isActive) {
            val frameStart = System.nanoTime()
            val progress = ((frameStart - base) / 680_000_000f).coerceIn(0f, 1f)
            val blend = progress * progress * (3f - 2f * progress)
            val colors = prior.blend(mesh, blend)
            val elapsed = start + (frameStart - base)
            present(colors, elapsed)
            val targetMs = if (progress < 1f) 24L else 42L
            val spentMs = (System.nanoTime() - frameStart) / 1_000_000L
            delay((targetMs - spentMs).coerceAtLeast(8L))
        }
    }
    Canvas(modifier) {
        if (size.width <= 0f || size.height <= 0f) return@Canvas
        frameRevision.longValue
        val image = frame.value
        if (image == null || image.isRecycled) drawRect(prismAmbientSurfaceColor(mesh))
        else drawIntoCanvas {
            destination.set(0f, 0f, size.width, size.height)
            it.nativeCanvas.drawBitmap(image, null, destination, paint)
        }
        drawRect(scrimBrush)
    }
}
