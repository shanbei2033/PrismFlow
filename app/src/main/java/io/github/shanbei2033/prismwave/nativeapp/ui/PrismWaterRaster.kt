package io.github.shanbei2033.prismwave.nativeapp.ui

import kotlin.math.abs
import kotlin.math.sin

/**
 * PrismWave FullPlayColorField.RenderWater. The 3×2 mesh and soft texture
 * travel together; only the background is drawn at reduced resolution.
 */
internal class PrismWaterRaster(val width: Int = 112, val height: Int = 160) {
    init { require(width > 1 && height > 1) }
    private val output = IntArray(width * height)
    private val wave = FloatArray(width)
    private val eddy = FloatArray(width)
    private val rgb = FloatArray(3)
    private val shade = FloatArray(width) { ease(((it + .5f) / width - .28f) / .25f) }
    private val dither = FloatArray(width * height) { i ->
        val x = i % width
        val y = i / width
        val cell = (x * 39 + y * 53 + (x xor y) * 11) and 63
        (cell / 63f - .5f) * 1.35f + .5f
    }

    /** The returned array is reused; callers needing a snapshot must copy it. */
    fun render(seconds: Float, mesh: PrismFlowMesh): IntArray {
        val p = mesh.rgb
        val last = PrismFlowMesh.TEXTURE - 1
        val stride = PrismFlowMesh.TEXTURE * 3
        val sx = width.toFloat() / maxOf(width, height)
        val sy = height.toFloat() / maxOf(width, height)
        for (x in 0 until width) {
            val u = (x + .5f) / width
            wave[x] = sin(5.2f * u - .38f * seconds + .7f)
            eddy[x] = sin(8.3f * u + .27f * seconds)
        }
        for (y in 0 until height) {
            val v = (y + .5f) / height
            val drift = 4.6f * v + .31f * seconds
            val ripple = 7.7f * v - .43f * seconds
            val depth = .72f - .21f * v * v
            val band = ease(1f - abs(v - .5f) * 2f)
            for (x in 0 until width) {
                val u = (x + .5f) / width
                val curl = sin(drift + 1.35f * wave[x])
                val fx = u + .15f * curl + .078f * sin(ripple + 1.3f * eddy[x])
                val fy = v + .21f * wave[x] + .13f * sin(6.8f * fx + 2.4f * v + .29f * seconds)
                val across = fx * 2.25f - .125f
                val left = if (across < 1f) 0 else 1
                val mx = ease(across - left)
                val my = ease((fy - .09f) / .82f)
                val px = (.5f + (fx - .5f) * sx).coerceIn(0f, 1f) * last
                val py = (.5f + (fy - .5f) * sy).coerceIn(0f, 1f) * last
                val ix = px.toInt().coerceAtMost(last - 1)
                val iy = py.toInt().coerceAtMost(last - 1)
                val texel = PrismFlowMesh.OFFSET + iy * stride + ix * 3
                for (c in 0..2) {
                    val color = sample(p, left * 3 + c, 9, mx, my)
                    val texture = sample(p, texel + c, stride, px - ix, py - iy)
                    rgb[c] = color + (texture - color) * .18f
                }
                var crest = .5f + .5f * sin(10.5f * fy + 4.2f * fx - .36f * seconds + curl)
                crest *= crest
                val luma = (.213f * rgb[0] + .715f * rgb[1] + .072f * rgb[2]) / 255f
                val light = depth * (.74f + .29f * crest + .085f * eddy[x]) /
                    (1f + maxOf(0f, luma - .45f) * 1.65f)
                val attenuation = 1f - .26f * shade[x] * band
                val index = y * width + x
                val shine = 255f * .052f * crest * crest
                var packed = 0xff000000.toInt()
                for (c in 0..2) {
                    val shadow = if (c == 2) 19.89f else 16.83f
                    val channel = (shadow + (rgb[c] - shadow) * light + shine) * attenuation
                    packed = packed or ((channel + dither[index]).toInt().coerceIn(0, 255) shl (16 - c * 8))
                }
                output[index] = packed
            }
        }
        return output
    }

    private fun sample(p: FloatArray, i: Int, stride: Int, x: Float, y: Float): Float {
        val top = p[i] + (p[i + 3] - p[i]) * x
        val bottom = p[i + stride] + (p[i + stride + 3] - p[i + stride]) * x
        return top + (bottom - top) * y
    }

    private fun ease(value: Float): Float {
        val p = value.coerceIn(0f, 1f)
        return p * p * (3f - 2f * p)
    }
}
