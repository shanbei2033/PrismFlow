package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismFullPlayContrastTest {
    @Test fun queueAndLyricsPagesShareVividAmbientWithoutDarkScrim() {
        assertEquals(0f, PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA, 0.0001f)
        assertEquals(0f, PRISM_FULL_PLAY_QUEUE_SCRIM_ALPHA, 0.0001f)
    }

    @Test fun transportInkMeetsContrastOnDarkAndBrightArtwork() {
        for (coverLuminance in listOf(0f, .015f, .18f, .38f, .5f, 1f)) {
            val ambient = prismOrganicCompressedLuminance(coverLuminance)
            assertTrue(
                "control contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(ambient, PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA) >= 4.5f,
            )
        }
    }

    @Test fun lyricsAndTranslationsRemainReadableAcrossCoverTonesWithoutBlackScrim() {
        assertTrue(
            "inactive lyrics should visually recede below active white highlight",
            PRISM_FULL_PLAY_LYRIC_MIN_ALPHA in .50f.. .58f && PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA >= .98f,
        )
        // Include exact mathematical peak 0.38f of prismOrganicCompressedLuminance (~0.2943)
        for (coverLuminance in listOf(0f, .015f, .18f, .38f, .5f, 1f)) {
            val ambient = prismOrganicCompressedLuminance(coverLuminance)
            // Lyrics render at 20-44sp Bold (WCAG AA Large Text >= 3.0:1) plus local drop shadow
            assertTrue(
                "active lyric contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    ambient,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA,
                ) >= 3.0f,
            )
            assertTrue(
                "active translation contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    ambient,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA * PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR,
                ) >= 2.6f,
            )
        }
    }
}
