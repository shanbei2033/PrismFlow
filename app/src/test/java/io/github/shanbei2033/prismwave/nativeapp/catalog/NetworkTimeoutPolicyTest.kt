package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class NetworkTimeoutPolicyTest {
    @Test fun catalogTimeoutMatchesDesktopRequestBudgetAndKeepsImageFallbackBounded() {
        assertEquals(12_000, METADATA_JSON_TIMEOUT.totalMillis)
        assertEquals(12_000, METADATA_JSON_TIMEOUT.readMillis + METADATA_JSON_TIMEOUT.connectMillis)
        assertEquals(8_000, METADATA_IMAGE_TIMEOUT.totalMillis)
        assertEquals(ARTIST_PORTRAIT_TIMEOUT.totalMillis, 8_000)
        assertEquals(24_000L, ARTIST_PORTRAIT_LOOKUP_TIMEOUT_MS)
        assertEquals(24_000L, METADATA_COVER_LOOKUP_TIMEOUT_MS)
    }

    @Test fun bodyReadsUseTheRemainingTotalBudget() {
        assertEquals(3_000, remainingReadTimeout(9_000L, 6_000L, 8_000))
        assertEquals(2_000, remainingReadTimeout(9_000L, 6_000L, 2_000))
        assertNull(remainingReadTimeout(9_000L, 9_000L, 8_000))
    }

    @Test fun fallbackRequestsShareRemainingConnectionAndReadBudget() {
        val budget = remainingTimeoutBudget(METADATA_JSON_TIMEOUT, 12_000L, 7_000L)

        assertEquals(NetworkTimeoutBudget(1_666, 3_334, 5_000), budget)
        assertNull(remainingTimeoutBudget(METADATA_JSON_TIMEOUT, 12_000L, 12_000L))
    }

    @Test fun fallbackCandidatesConsumeOneSharedOperationDeadline() {
        val deadline = 24_000L

        assertEquals(16_000L, remainingOperationTimeout(deadline, 8_000L))
        assertEquals(1L, remainingOperationTimeout(deadline, 23_999L))
        assertNull(remainingOperationTimeout(deadline, 24_000L))
        assertNull(remainingOperationTimeout(deadline, 25_000L))
    }
}
