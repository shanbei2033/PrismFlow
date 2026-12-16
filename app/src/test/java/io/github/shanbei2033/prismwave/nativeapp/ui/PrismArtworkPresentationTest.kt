package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.*
import org.junit.Test
import kotlin.math.abs

class PrismArtworkPresentationTest {
    @Test fun transparentAndInvalidBitmapsHaveStableIdentityColors() {
        val invalid = extractPalette(3,3,intArrayOf(0),"first")
        assertEquals(identityPalette("first"),invalid)
        assertEquals(invalid,extractPalette(3,3,IntArray(9),"first"))
        assertNotEquals(invalid,extractPalette(3,3,IntArray(9),"different"))
    }
    @Test fun greyscaleAlbumStaysNeutralWithTonalSeparation() {
        val colors = extractPalette(8,8,IntArray(64){0xFF878787.toInt()},"neutral").colors
        assertTrue(colors.all { it.saturation==0f })
        assertEquals(3, colors.map { it.lightness }.distinct().size)
    }
    @Test fun differentArtworkRegionsSupplyDistinctBoundedColors() {
        val pixels=IntArray(48*48){ index ->
            val row=index/48; val col=index%48
            when {
                row>=26 -> 0xFF3048E7.toInt()
                col<24 -> 0xFFE64C29.toInt()
                else -> 0xFF49CE4D.toInt()
            }
        }
        val palette=extractPalette(48,48,pixels,"cover")
        assertTrue(palette.colors.all{it.saturation in .20f.. .86f && it.lightness in .23f.. .70f})
        assertTrue(abs(palette.left.hue-palette.right.hue)>45)
        assertTrue(abs(palette.lower.hue-palette.right.hue)>45)
    }
    @Test fun opaqueBlackDoesNotIntroduceAFalseHue() {
        val p=extractPalette(4,4,IntArray(16){0xFF000000.toInt()},"art")
        assertTrue(p.colors.all{it.saturation==0f})
    }
    @Test fun artistCreditsSplitCollaborationButKeepDecoratedStageNames() {
        assertEquals(listOf("AC/DC","Jay Chou","Tyler, the Creator","Rin"),
            prismArtistNames("AC/DC；Jay Chou (feat. Tyler, the Creator) × Rin"))
        assertEquals(listOf("A","B"),prismArtistNames("Ａ ／ B、a"))
        assertEquals(emptyList<String>(),prismArtistNames("Unknown Artist"))
    }
}
