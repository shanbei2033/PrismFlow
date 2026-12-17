package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.*
import org.junit.Test

class PrismPlayerMotionTest {
    @Test fun tapAndPullShareSameArtworkEndpointsWithoutJump() {
        val cover = ArtworkFrame(22f, 92f, 340f, 340f)
        val dock = ArtworkFrame(15f, 711f, 43f, 43f)
        assertEquals(cover, prismArtworkFrame(cover, dock, 0f))
        assertEquals(dock, prismArtworkFrame(cover, dock, 1f))
        val release = prismPullProgress(140f, 800f)
        val before = prismArtworkFrame(cover, dock, release)
        val after = prismArtworkFrame(cover, dock, release + .001f)
        assertTrue(before.width in dock.width..cover.width)
        assertTrue(before.top in cover.top..dock.top)
        assertEquals(before.width, after.width, 1f)
        assertEquals(before.top, after.top, 1f)
    }

    @Test fun shortPullReturnsUnlessIntentionalFastFling() {
        assertFalse(prismShouldDismiss(45f, 115f, 100f, 920f))
        assertFalse(prismShouldDismiss(8f, 115f, 1500f, 920f))
        assertFalse(prismShouldDismiss(65f, 115f, -1300f, 920f))
        assertTrue(prismShouldDismiss(121f, 115f, 20f, 920f))
        assertTrue(prismShouldDismiss(49f, 115f, 970f, 920f))
        assertEquals(0f, prismPullProgress(-30f, 800f), 0f)
        assertEquals(1f, prismPullProgress(900f, 800f), 0f)
    }

    @Test fun greyAndWhiteCoverRetainsSmallAuthenticGoldAccent() {
        val pixels = IntArray(64 * 64) { pixel ->
            when (pixel % 64) {
                in 9..14 -> 0xFFB69346.toInt()
                in 32..63 -> 0xFF505760.toInt()
                else -> 0xFFF8F7F4.toInt()
            }
        }
        val colors = extractPalette(64, 64, pixels, "fallback may not color a real cover").colors
        assertTrue(colors.any { it.saturation >= .25f && it.hue in 32f..56f })
        assertTrue(colors.maxOf { it.lightness } - colors.minOf { it.lightness } >= .42f)
    }

    @Test fun singleHueHasTonalVariationWithoutInventingAnotherHue() {
        val swatches = extractPalette(40, 40, IntArray(1600) { 0xFF6B32BB.toInt() }, "arbitrary seed").colors
        assertEquals(1, swatches.map { it.hue }.distinct().size)
        assertEquals(3, swatches.map { it.lightness }.distinct().size)
    }
}
