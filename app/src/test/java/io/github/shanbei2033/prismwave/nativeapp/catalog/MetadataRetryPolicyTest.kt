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
}
