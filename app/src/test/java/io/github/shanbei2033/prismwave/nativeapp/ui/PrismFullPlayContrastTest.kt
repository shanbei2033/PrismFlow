package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismFullPlayContrastTest {
    @Test fun queueAndLyricsPagesShareVividAmbientWithoutDarkScrim() {
        assertEquals(0f, PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA, 0.0001f)
        assertEquals(0f, PRISM_FULL_PLAY_QUEUE_SCRIM_ALPHA, 0.0001f)
    }

    @Test fun adaptiveVelvetCeilingGuaranteesHighContrastAcrossFullLuminanceRange() {
        for (step in 0..100) {
            val coverLuminance = step / 100f
            val ambient = prismOrganicCompressedLuminance(coverLuminance)
            val unguardedContrast = whiteInkContrastRatio(
                coverLuminance = ambient,
                blackScrimAlpha = PRISM_FULL_PLAY_QUEUE_SCRIM_ALPHA,
                foregroundAlpha = 1f,
            )
            assertTrue(
                "un-scrimmed white-ink contrast on cover luminance $coverLuminance was $unguardedContrast (< 5.5)",
                unguardedContrast >= 5.5f,
            )
            val controlContrast = whiteInkContrastRatio(
                coverLuminance = ambient,
                blackScrimAlpha = PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA,
                foregroundAlpha = 1f,
            )
            assertTrue(
                "control contrast on cover luminance $coverLuminance was $controlContrast (< 7.0)",
                controlContrast >= 7.0f,
            )
        }
    }

    @Test fun adaptiveBrightFactorPreservesDarkCoversAndCompressesPaleCovers() {
        assertEquals(0f, prismCoverBrightFactor(0f), 0.0001f)
        assertEquals(0f, prismCoverBrightFactor(.28f), 0.0001f)
        assertEquals(1f, prismCoverBrightFactor(.78f), 0.0001f)
        assertEquals(1f, prismCoverBrightFactor(1f), 0.0001f)
        assertTrue(prismCoverBrightFactor(.53f) in .45f.. .55f)

        val darkScale = prismOrganicVelvetScale(pixelLuminance = .18f, brightFactor = 0f)
        val paleScale = prismOrganicVelvetScale(pixelLuminance = .95f, brightFactor = 1f)
        assertTrue("Dark covers must stay luminous (scale=$darkScale)", darkScale >= .88f)
        assertTrue("Pale covers must compress strongly into velvet (scale=$paleScale)", paleScale <= .36f)
    }

    @Test fun renderedPixelsForPureWhitePaleAndVibrantCoversMeetWcagContrast() {
        val pureWhiteMesh = PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { 0xffffffff.toInt() })
        val paleSnowMesh = PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { i ->
            if (i % 7 == 0) 0xff30323a.toInt() else 0xffeceef2.toInt()
        })
        val vividMesh = PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { i ->
            when (((i / 96) * 2 / 96) * 3 + ((i % 96) * 3 / 96)) {
                0 -> 0xffff2d55.toInt()
                1 -> 0xff34c759.toInt()
                2 -> 0xff007aff.toInt()
                3 -> 0xffffcc00.toInt()
                4 -> 0xffff2dff.toInt()
                else -> 0xff00e5ff.toInt()
            }
        })

        val raster = PrismOrganicFieldRaster(seed = 713)
        for ((label, mesh) in listOf("white" to pureWhiteMesh, "pale" to paleSnowMesh, "vivid" to vividMesh)) {
            val pixels = raster.render(1.8f, mesh)
            var peakWcagLuma = 0f
            for (argb in pixels) {
                val y = prismPixelWcagLuminance(argb)
                if (y > peakWcagLuma) peakWcagLuma = y
            }
            val worstContrast = whiteInkContrastRatio(peakWcagLuma, blackScrimAlpha = 0f, foregroundAlpha = 1f)
            assertTrue(
                "Expected rendered $label cover peak pixel WCAG contrast >= 5.5:1, got $worstContrast (peakY=$peakWcagLuma)",
                worstContrast >= 5.5f,
            )
        }
    }

    @Test fun glowMusicPureWhiteLyricAlphaAndDofBlurProgressionMatchesSpec() {
        assertEquals(1f, PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA, 0.0001f)
        assertEquals(.42f, PRISM_FULL_PLAY_LYRIC_UNSUNG_ALPHA, 0.0001f)
        assertEquals(.80f, PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR, 0.0001f)

        // Active line: full pure white, 0dp blur
        assertEquals(1f, prismLyricLineAlpha(distance = 0, emphasize = true, browsing = false), 0.0001f)
        assertEquals(0f, prismLyricDofBlurDp(distance = 0, emphasize = true, browsing = false), 0.0001f)

        // Inactive optical DOF progression: monotonically receding alpha & increasing blur
        val a1 = prismLyricLineAlpha(distance = 1, emphasize = false, browsing = false)
        val a2 = prismLyricLineAlpha(distance = 2, emphasize = false, browsing = false)
        val a3 = prismLyricLineAlpha(distance = 3, emphasize = false, browsing = false)
        val a8 = prismLyricLineAlpha(distance = 8, emphasize = false, browsing = false)
        assertEquals(.44f, a1, 0.0001f)
        assertEquals(.35f, a2, 0.0001f)
        assertEquals(.27f, a3, 0.0001f)
        assertEquals(a3, a8, 0.0001f)
        assertTrue(1f > a1 && a1 > a2 && a2 > a3)

        val b1 = prismLyricDofBlurDp(distance = 1, emphasize = false, browsing = false)
        val b2 = prismLyricDofBlurDp(distance = 2, emphasize = false, browsing = false)
        val b3 = prismLyricDofBlurDp(distance = 3, emphasize = false, browsing = false)
        val b8 = prismLyricDofBlurDp(distance = 8, emphasize = false, browsing = false)
        assertTrue(b1 > 0f && b2 > b1 && b3 > b2)
        assertEquals(b3, b8, 0.0001f)

        // Dragging / browsing: instant 0dp sharpen + 0.68f white lift across all inactive distances
        for (d in listOf(1, 2, 3, 7)) {
            assertEquals(0f, prismLyricDofBlurDp(distance = d, emphasize = false, browsing = true), 0.0001f)
            assertEquals(.68f, prismLyricLineAlpha(distance = d, emphasize = false, browsing = true), 0.0001f)
        }

        // Translation opacity strictly scales line alpha by 0.80f
        assertEquals(.80f, prismLyricTranslationAlpha(1f), 0.0001f)
        assertEquals(.44f * .80f, prismLyricTranslationAlpha(a1), 0.0001f)
        assertEquals(.27f * .80f, prismLyricTranslationAlpha(a3), 0.0001f)

        // Active lyrics & translations remain readable across all cover luminances with zero dark scrim
        for (coverLuminance in listOf(0f, .015f, .18f, .38f, .5f, .78f, 1f)) {
            val ambient = prismOrganicCompressedLuminance(coverLuminance)
            assertTrue(
                "active lyric contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(ambient, PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA, PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA) >= 5.5f,
            )
            assertTrue(
                "active translation contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    ambient,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    prismLyricTranslationAlpha(PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA),
                ) >= 4.2f,
            )
        }
    }
}
