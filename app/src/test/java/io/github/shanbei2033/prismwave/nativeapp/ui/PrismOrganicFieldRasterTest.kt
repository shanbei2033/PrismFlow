package io.github.shanbei2033.prismwave.nativeapp.ui

import kotlin.math.abs
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismOrganicFieldRasterTest {
    private fun mesh() = PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { index ->
        val row = (index / 96) * 2 / 96
        val column = (index % 96) * 3 / 96
        when (row * 3 + column) {
            0 -> 0xffe94754.toInt()
            1 -> 0xff4dba7b.toInt()
            2 -> 0xff456bd2.toInt()
            3 -> 0xffd2a64c.toInt()
            4 -> 0xffa458b5.toInt()
            else -> 0xff43aebe.toInt()
        }
    })

    @Test fun organicFlowIsDeterministicSmoothAndSlow() {
        val colors = mesh()
        val raster = PrismOrganicFieldRaster(seed = 713)
        val buffer = raster.render(0f, colors)
        val first = buffer.copyOf()
        val repeatedBuffer = raster.render(0f, colors)
        val repeated = repeatedBuffer.copyOf()
        val next = raster.render(.042f, colors)

        assertSame(buffer, repeatedBuffer)
        assertArrayEquals(first, repeated)
        assertTrue(first.indices.maxOf { colorDistance(first[it], next[it]) } <= 8)
        for (row in 0 until raster.height - 1) for (column in 0 until raster.width - 1) {
            val index = row * raster.width + column
            assertTrue(colorDistance(first[index], first[index + 1]) <= 22)
            assertTrue(colorDistance(first[index], first[index + raster.width]) <= 22)
        }
    }

    @Test fun cachedBroadNoiseMatchesBaselineAcrossTimeLayerBoundary() {
        val colors = mesh()
        val raster = PrismOrganicFieldRaster(9, 13, 713)
        val checksums = LongArray(4)
        for ((index, seconds) in listOf(0f, 6.24f, 6.25f, 6.292f).withIndex()) {
            var checksum = 1L
            for (pixel in raster.render(seconds, colors)) checksum = checksum * 31 + pixel
            checksums[index] = checksum
        }
        assertArrayEquals(longArrayOf(
            1712171346578176226L,
            -2034465118399062389L,
            8919340534557218187L,
            837212452703889546L,
        ), checksums)
    }

    @Test fun controlWashLeavesPaletteCenterBrightAndKeepsEdgesDark() {
        assertTrue(organicControlScale(.02f) < organicControlScale(.45f))
        assertTrue(organicControlScale(.97f) < organicControlScale(.45f))
        assertTrue(organicControlScale(.45f) > .99f)
        assertTrue(organicControlScale(.02f) in .60f.. .63f)
        assertTrue(organicControlScale(.97f) in .41f.. .43f)
    }

    private fun colorDistance(first: Int, second: Int) = maxOf(
        abs((first shr 16 and 255) - (second shr 16 and 255)),
        abs((first shr 8 and 255) - (second shr 8 and 255)),
        abs((first and 255) - (second and 255)),
    )
}
