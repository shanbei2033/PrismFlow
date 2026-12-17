package io.github.shanbei2033.prismwave.nativeapp.ui

import kotlin.math.abs
import org.junit.Assert.*
import org.junit.Test

class PrismWaterRasterTest {
    private val raster = PrismWaterRaster()
    private fun sample(vararg swatches: Int) = PrismFlowMesh.sample(96, 96, IntArray(96 * 96) {
        val region = it / 96 / 48 * 3 + it % 96 / 32
        swatches[region % swatches.size]
    })

    @Test fun sixSwatchesFollowTheirRegionsWithoutAveragingOppositeHues() {
        val source = intArrayOf(0xffee3344.toInt(), 0xff22d033.toInt(), 0xff3355ff.toInt(),
            0xff45cbdb.toInt(), 0xffe346d3.toInt(), 0xffffdd23.toInt())
        val mesh = sample(*source)
        val colors = mesh.rgb.take(18).chunked(3)
        assertEquals(6, colors.distinct().size)
        for (i in colors.indices) for (channel in 0..2) {
            val wasBright = (source[i] ushr (16 - channel * 8) and 255) > 128
            assertEquals(wasBright, colors[i][channel] > 128f)
        }
    }

    @Test fun monochromeDoesNotGrowUnrelatedHuesAndLightArtKeepsTextVisible() {
        val mesh = sample(0xfffafafa.toInt())
        assertEquals(1, mesh.rgb.take(18).distinct().size)
        val first = raster.render(0f, mesh).copyOf()
        val shifted = raster.render(3f, mesh)
        assertTrue(first.indices.count { first[it] != shifted[it] } > first.size * .65)
        assertTrue(first.all { it ushr 24 == 255 && (it ushr 8 and 255) < 145 })
    }

    @Test fun fieldKeepsMovingAcrossFormerLoopTimeWithoutReset() {
        val mesh = sample(0xff346452.toInt(), 0xff285d82.toInt(), 0xff436838.toInt())
        val first = raster.render(0f, mesh).copyOf()
        val before = raster.render(15.999f, mesh).copyOf()
        val after = raster.render(16f, mesh)
        assertTrue(first.indices.count { first[it] != after[it] } > first.size * .80)
        assertTrue(first.indices.maxOf { colorDistance(before[it], after[it]) } <= 2)
        assertTrue(after.all { it ushr 24 == 255 })
    }

    @Test fun differentCoverColorsBlendIntoBroadColorWithoutHardContours() {
        val mesh = sample(0xff346452.toInt(), 0xff285d82.toInt(), 0xff436838.toInt())
        val pixels = raster.render(.41f, mesh)
        for (y in 0 until raster.height - 1) for (x in 0 until raster.width - 1) {
            val i = y * raster.width + x
            assertTrue(colorDistance(pixels[i], pixels[i + 1]) <= 10)
            assertTrue(colorDistance(pixels[i], pixels[i + raster.width]) <= 10)
        }
        assertTrue(pixels.maxOf { it and 255 } - pixels.minOf { it and 255 } > 15)
    }

    @Test fun transparentPixelsCannotTintPaletteAndBothTextureAndColorsCrossfade() {
        val white = sample(0xffffffff.toInt())
        val transparent = sample(0x00ff0000)
        assertArrayEquals(floatArrayOf(42f, 45f, 52f), transparent.rgb.take(3).toFloatArray(), .001f)
        val middle = transparent.blend(white, .5f)
        assertSame(transparent, transparent.blend(white, 0f))
        assertSame(white, transparent.blend(white, 1f))
        assertTrue(middle.rgb.indices.all { middle.rgb[it] > transparent.rgb[it] && middle.rgb[it] < white.rgb[it] })
    }

    private fun colorDistance(a: Int, b: Int) = maxOf(
        abs((a shr 16 and 255) - (b shr 16 and 255)),
        abs((a shr 8 and 255) - (b shr 8 and 255)),
        abs((a and 255) - (b and 255)),
    )
}
