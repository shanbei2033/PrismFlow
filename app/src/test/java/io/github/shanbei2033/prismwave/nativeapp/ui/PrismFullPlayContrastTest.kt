package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertTrue
import org.junit.Test

class PrismFullPlayContrastTest {
    @Test fun transportInkMeetsContrastOnDarkAndBrightArtwork() {
        for (coverLuminance in listOf(0f, .015f, .18f, .5f, 1f)) {
            assertTrue(
                "control contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(coverLuminance, PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA) >= 4.5f,
            )
        }
    }

    @Test fun lyricsAndTranslationsRemainReadableAcrossCoverTones() {
        for (coverLuminance in listOf(0f, .015f, .18f, .5f, 1f)) {
            assertTrue(
                "lyric contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    coverLuminance,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    PRISM_FULL_PLAY_LYRIC_MIN_ALPHA,
                ) >= 4.5f,
            )
            assertTrue(
                "translation contrast on cover luminance $coverLuminance",
                whiteInkContrastRatio(
                    coverLuminance,
                    PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA,
                    PRISM_FULL_PLAY_LYRIC_MIN_ALPHA * PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR,
                ) >= 4.5f,
            )
        }
    }
}
