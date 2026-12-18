package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import org.junit.Test

class OnlineLookupDiagnosticsTest {
    @Test fun classifiesProviderOutcomesWithoutCollapsingFailureKinds() {
        assertEquals(OnlineLookupFailure.NONE, onlineLookupFailure(200))
        assertEquals(OnlineLookupFailure.NO_MATCH, onlineLookupFailure(404))
        assertEquals(OnlineLookupFailure.PERMISSION, onlineLookupFailure(401))
        assertEquals(OnlineLookupFailure.PERMISSION, onlineLookupFailure(403))
        assertEquals(OnlineLookupFailure.RATE_LIMIT, onlineLookupFailure(429))
        assertEquals(OnlineLookupFailure.PARSE, onlineLookupFailure(200, parseFailed = true))
        assertEquals(OnlineLookupFailure.TRANSIENT, onlineLookupFailure(500))
        assertEquals(OnlineLookupFailure.TRANSIENT, onlineLookupFailure(null, transientFailure = true))
        assertEquals(OnlineLookupFailure.OTHER, onlineLookupFailure(400))
    }

    @Test fun diagnosticsKeepOnlyBoundedProviderAndTransportFields() {
        val line = OnlineLookupDiagnostic(
            provider = "lrclib",
            status = 429,
            redirectHost = "api.lrclib.net",
            parse = "invalid",
            cache = "miss",
            retry = "rate-limited",
            elapsedMs = 900_000,
            failure = OnlineLookupFailure.RATE_LIMIT,
        ).toSanitizedLine()
        assertTrue(line.contains("provider=lrclib"))
        assertTrue(line.contains("status=429"))
        assertTrue(line.contains("redirectHost=api.lrclib.net"))
        assertTrue(line.contains("parse=invalid"))
        assertTrue(line.contains("cache=miss"))
        assertTrue(line.contains("retry=rate-limited"))
        assertTrue(line.contains("elapsedMs=300000"))

        val unsafe = OnlineLookupDiagnostic(
            provider = "lrclib?title=private-track",
            redirectHost = "lrclib.net/path?token=private",
        ).toSanitizedLine()
        assertFalse(unsafe.contains("private-track"))
        assertFalse(unsafe.contains("token"))
        assertTrue(unsafe.contains("provider=unknown"))
        assertTrue(unsafe.contains("redirectHost=none"))
    }

    @Test fun finalRetryDiagnosticsPreserveScheduledAndExhaustedClassifications() {
        val scheduled = OnlineLookupDiagnostic("metadata-enrichment", retry = "scheduled",
            failure = OnlineLookupFailure.RATE_LIMIT).toSanitizedLine()
        val exhausted = OnlineLookupDiagnostic("metadata-enrichment", retry = "exhausted",
            failure = OnlineLookupFailure.TRANSIENT).toSanitizedLine()
        assertTrue(scheduled.contains("retry=scheduled"))
        assertTrue(scheduled.contains("failure=rate_limit"))
        assertTrue(exhausted.contains("retry=exhausted"))
        assertTrue(exhausted.contains("failure=transient"))
    }
}
