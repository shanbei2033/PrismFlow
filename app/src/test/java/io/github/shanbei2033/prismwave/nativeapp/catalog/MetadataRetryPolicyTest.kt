package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MetadataRetryPolicyTest {
    @Test fun transientProviderFailureIsNotHiddenByAnotherHealthyProvider() {
        val outcomes = listOf(
            MetadataSourceOutcome(attempted = true, available = true),
            MetadataSourceOutcome(attempted = true, available = false),
        )

        assertTrue(metadataHasRetryableFailure(outcomes))
        assertEquals(45_000L, metadataRetryDelay(metadataHasRetryableFailure(outcomes)))
    }

    @Test fun successfulNoMatchAndSkippedSourcesUseLongBoundedRetry() {
        val outcomes = listOf(
            MetadataSourceOutcome(attempted = true, available = true),
            MetadataSourceOutcome(attempted = false),
        )

        assertFalse(metadataHasRetryableFailure(outcomes))
        assertEquals(900_000L, metadataRetryDelay(metadataHasRetryableFailure(outcomes)))
    }

    @Test fun supplementalArtworkNoMatchIsSuccessAndLeavesOtherSourceFallbackAvailable() {
        val fallbackCandidate = TrackMetadataCandidate(
            "fallback", "title", "artist", "album", 180_000L, MetadataSource.Deezer,
        )
        val noMatch = metadataArtworkOutcome(SupplementalArtImageResult.NoMatch)
        val fallback = MetadataSourceOutcome(listOf(fallbackCandidate), attempted = true, available = true)
        val outcomes = listOf(noMatch, fallback)

        assertTrue(noMatch.attempted)
        assertTrue(noMatch.available)
        assertFalse(metadataHasRetryableFailure(outcomes))
        assertEquals(listOf(fallbackCandidate), outcomes.flatMap(MetadataSourceOutcome::rows))
    }

    @Test fun supplementalArtworkProviderFailureStillUsesShortRetry() {
        val failed = metadataArtworkOutcome(SupplementalArtImageResult.Unavailable)
        val fallback = MetadataSourceOutcome(attempted = true, available = true)

        assertTrue(failed.attempted)
        assertFalse(failed.available)
        assertTrue(metadataHasRetryableFailure(listOf(failed, fallback)))
        assertEquals(45_000L, metadataRetryDelay(metadataHasRetryableFailure(listOf(failed, fallback))))
    }

    @Test fun emptySuccessfulResponseIsNoMatchButBadProviderResponsesAreUnavailable() {
        assertEquals(
            SupplementalArtImageResult.NoMatch,
            supplementalArtImageResponse(200, "{\"album\":[]}", "artist", "album"),
        )
        assertEquals(
            SupplementalArtImageResult.Unavailable,
            supplementalArtImageResponse(503, "", "artist", "album"),
        )
        assertEquals(
            SupplementalArtImageResult.Unavailable,
            supplementalArtImageResponse(200, "not json", "artist", "album"),
        )
    }
}
