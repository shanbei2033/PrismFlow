package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertTrue
import org.junit.Test

class PrismFullPlayContrastTest {
    @Test fun transportInkMeetsContrastOnDarkAndBrightArtwork() {
        for (coverLuminance in listOf(0f, .015f, .18f, .5f, 1f)) {
            val ambient = prismOrganicCompressedLuminance(coverLuminance)
            assertTrue(
                "control contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(ambient, PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA) >= 4.5f,
            )
        }
    }

    @Test fun lyricsAndTranslationsRemainReadableAcrossCoverTones() {
        assertTrue(
            "inactive lyrics should visually recede below active white highlight",
            PRISM_FULL_PLAY_LYRIC_MIN_ALPHA <= .52f && PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA >= .98f,
        )
        for (coverLuminance in listOf(0f, .015f, .18f, .5f, 1f)) {
            val ambient = prismOrganicCompressedLuminance(coverLuminance)
            assertTrue(
                "active lyric contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    ambient,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA,
                ) >= 4.5f,
            )
            assertTrue(
                "inactive lyric legibility on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    ambient,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    PRISM_FULL_PLAY_LYRIC_MIN_ALPHA,
                ) >= 3.0f,
            )
            assertTrue(
                "active translation contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    ambient,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA * PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR,
                ) >= 4.5f,
            )
        }
    }
}
