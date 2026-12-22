package io.github.shanbei2033.prismwave.nativeapp.ui

import kotlin.math.abs
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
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
        val cached = PrismOrganicFieldRaster(9, 13, 713)
        val timestamps = listOf(0f, 6.24f, 6.25f, 6.292f)
        var prevFrame: IntArray? = null
        for (seconds in timestamps) {
            val cachedFrame = cached.render(seconds, colors).copyOf()
            // Fresh raster instance must produce identical pixels at every timestamp across cellZ boundaries.
            val freshFrame = PrismOrganicFieldRaster(9, 13, 713).render(seconds, colors).copyOf()
            assertArrayEquals("Mismatch at t=$seconds", freshFrame, cachedFrame)
            val prev = prevFrame
            if (seconds == 6.25f && prev != null) {
                assertTrue(
                    "Broad noise boundary jump too large across 6.24 -> 6.25",
                    cachedFrame.indices.maxOf { colorDistance(prev[it], cachedFrame[it]) } <= 8,
                )
            }
            prevFrame = cachedFrame
        }
    }

    @Test fun vibrantCoverRetainsRichChromaAndMonochromeStaysNeutral() {
        val vividMesh = mesh()
        val raster = PrismOrganicFieldRaster(seed = 713)
        val vividPixels = raster.render(1.5f, vividMesh)
        val centerRow = raster.height / 2
        val centerChroma = (0 until raster.width).map { x ->
            val p = vividPixels[centerRow * raster.width + x]
            val r = p shr 16 and 255
            val g = p shr 8 and 255
            val b = p and 255
            maxOf(r, g, b) - minOf(r, g, b)
        }.average()
        assertTrue("Expected rich non-gray chroma in center band, got $centerChroma", centerChroma >= 42.0)

        val monoMesh = PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { 0xffb0b0b0.toInt() })
        val monoPixels = raster.render(1.5f, monoMesh)
        for (p in monoPixels) {
            val r = p shr 16 and 255
            val g = p shr 8 and 255
            val b = p and 255
            assertTrue("Monochrome cover must remain neutral", maxOf(r, g, b) - minOf(r, g, b) <= 1)
        }
    }

    @Test fun controlWashLeavesPaletteCenterBrightAndKeepsEdgesDark() {
        assertTrue(organicControlScale(.02f) < organicControlScale(.45f))
        assertTrue(organicControlScale(.97f) < organicControlScale(.45f))
        assertTrue(organicControlScale(.45f) > .99f)
        assertTrue(organicControlScale(.02f) in .64f.. .68f)
        assertTrue(organicControlScale(.97f) in .57f.. .59f)
    }

    @Test fun initialAnimatedAndLandscapeFramesAreFullyOpaqueValidArgb() {
        val meshes = listOf(
            mesh(),
            PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { 0xffffffff.toInt() }),
            PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { 0xff08080c.toInt() }),
        )
        val timestamps = listOf(0f, 0.042f, 1.5f, 7.25f, -3.0f, Float.NaN, Float.POSITIVE_INFINITY)
        val rasters = listOf(
            PrismOrganicFieldRaster(72, 104, seed = 713),
            PrismOrganicFieldRaster(104, 72, seed = 713),
        )
        for (raster in rasters) {
            val expectedCount = raster.width * raster.height
            for (sampleMesh in meshes) {
                for (seconds in timestamps) {
                    val pixels = raster.render(seconds, sampleMesh)
                    assertEquals(expectedCount, pixels.size)
                    for (pixel in pixels) {
                        val alpha = (pixel ushr 24) and 0xFF
                        assertEquals("Expected opaque ARGB pixel at t=$seconds", 0xFF, alpha)
                        assertTrue(
                            "Unexpected Skia missing-texture magenta pixel at t=$seconds",
                            pixel != 0xFFFF00FF.toInt(),
                        )
                    }
                }
            }
        }
    }

    private fun colorDistance(first: Int, second: Int) = maxOf(
        abs((first shr 16 and 255) - (second shr 16 and 255)),
        abs((first shr 8 and 255) - (second shr 8 and 255)),
        abs((first and 255) - (second and 255)),
    )
}
