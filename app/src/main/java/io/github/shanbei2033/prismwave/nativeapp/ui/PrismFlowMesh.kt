package io.github.shanbei2033.prismwave.nativeapp.ui

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Full Play only. PrismWave FullPlayArtworkProcessor.ExtractFlowPalette (13d6b523).
 * Six regional swatches followed by an intentionally blurred texture. RGB channels
 * stay in 0..255; the inner draw loop does not allocate objects.
 */
internal class PrismFlowMesh private constructor(val rgb: FloatArray) {
    companion object {
        const val SAMPLES = 6
        const val TEXTURE = 16
        const val OFFSET = 3 * SAMPLES
        private const val BINS = 512
        private const val RADIUS = 11
        // Desktop sigma = 22 on a 96px source, applied on a prefiltered 16px texture.
        private val kernel = FloatArray(2 * RADIUS + 1) {
            val x = (it - RADIUS) / (22f * TEXTURE / 96f)
            exp(-.5f * x * x)
        }.apply {
            val total = sum()
            for (i in indices) this[i] /= total
        }

        fun sample(width: Int, height: Int, argb: IntArray): PrismFlowMesh {
            require(width in 1..512 && height in 1..512 && argb.size >= width * height)
            val counts = IntArray(BINS)
            val local = IntArray(BINS * SAMPLES)
            val bins = FloatArray(BINS * 3)
            val tex = FloatArray(TEXTURE * TEXTURE * 3)
            val weights = IntArray(TEXTURE * TEXTURE)
            for (y in 0 until height) for (x in 0 until width) {
                val c = argb[y * width + x]
                val r = c ushr 16 and 255
                val g = c ushr 8 and 255
                val b = c and 255
                val cell = y * TEXTURE / height * TEXTURE + x * TEXTURE / width
                val opacity = (c ushr 24) / 255f
                tex[cell * 3] += r * opacity
                tex[cell * 3 + 1] += g * opacity
                tex[cell * 3 + 2] += b * opacity
                weights[cell]++
                if (c ushr 24 < 24) continue
                val bin = (r shr 5) * 64 + (g shr 5) * 8 + (b shr 5)
                bins[bin * 3] += r.toFloat()
                bins[bin * 3 + 1] += g.toFloat()
                bins[bin * 3 + 2] += b.toFloat()
                counts[bin]++
                val region = y * 2 / height * 3 + x * 3 / width
                local[region * BINS + bin]++
            }
            for (i in counts.indices) {
                if (counts[i] == 0) continue
                val j = i * 3
                val r = (bins[j] / counts[i]).toInt() / 255f
                val g = (bins[j + 1] / counts[i]).toInt() / 255f
                val b = (bins[j + 2] / counts[i]).toInt() / 255f
                // Hue remains fixed: scale chroma around the old and new HSL lightness.
                val hi = maxOf(r, g, b)
                val lo = minOf(r, g, b)
                val l = (hi + lo) * .5f
                val d = hi - lo
                val s = if (d == 0f) 0f else d / (1f - abs(2f * l - 1f))
                val newS = if (s < .08f || l < .04f || l > .96f) 0f else minOf(.94f, maxOf(s * 1.38f, s + .16f))
                val newL = (.18f + l * .68f).coerceIn(.20f, .66f)
                val scale = if (d == 0f) 0f else (1f - abs(2f * newL - 1f)) * newS / d
                bins[j] = ((newL + (r - l) * scale) * 255f).roundToInt().toFloat()
                bins[j + 1] = ((newL + (g - l) * scale) * 255f).roundToInt().toFloat()
                bins[j + 2] = ((newL + (b - l) * scale) * 255f).roundToInt().toFloat()
            }
            val result = FloatArray(OFFSET + tex.size)
            for (region in 0 until SAMPLES) {
                var bestScore = 0f
                var pick = -1
                for (i in counts.indices) {
                    if (counts[i] == 0) continue
                    val j = i * 3
                    val r = bins[j]
                    val g = bins[j + 1]
                    val b = bins[j + 2]
                    var distance = 1f
                    for (n in 0 until region) {
                        val dr = r - result[n * 3]
                        val dg = g - result[n * 3 + 1]
                        val db = b - result[n * 3 + 2]
                        distance = minOf(distance, (dr * dr + dg * dg + db * db) / (96f * 96f))
                    }
                    val chroma = maxOf(r, g, b) - minOf(r, g, b)
                    val weight = local[region * BINS + i] + counts[i] * .06f
                    val score = sqrt(weight) * (.075f + distance) * (1f + chroma / 110f)
                    if (score > bestScore) { bestScore = score; pick = j }
                }
                if (pick >= 0) bins.copyInto(result, region * 3, pick, pick + 3)
                else floatArrayOf(42f, 45f, 52f).copyInto(result, region * 3)
            }
            for (i in tex.indices) tex[i] /= weights[i / 3].coerceAtLeast(1).toFloat()
            val horizontal = FloatArray(tex.size)
            for (y in 0 until TEXTURE) for (x in 0 until TEXTURE) for (k in -RADIUS..RADIUS) {
                val offset = (y * TEXTURE + (x + k).coerceIn(0, TEXTURE - 1)) * 3
                val out = (y * TEXTURE + x) * 3
                for (c in 0..2) horizontal[out + c] += kernel[k + RADIUS] * tex[offset + c]
            }
            for (y in 0 until TEXTURE) for (x in 0 until TEXTURE) for (k in -RADIUS..RADIUS) {
                val offset = ((y + k).coerceIn(0, TEXTURE - 1) * TEXTURE + x) * 3
                val out = OFFSET + (y * TEXTURE + x) * 3
                for (c in 0..2) result[out + c] += kernel[k + RADIUS] * horizontal[offset + c]
            }
            return PrismFlowMesh(result)
        }
    }

    fun blend(other: PrismFlowMesh, t: Float): PrismFlowMesh {
        if (this === other || t <= 0f) return this
        if (t >= 1f) return other
        return PrismFlowMesh(FloatArray(rgb.size) { rgb[it] + (other.rgb[it] - rgb[it]) * t })
    }
}
