package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.net.SocketTimeoutException
import java.time.Instant
import kotlinx.coroutines.runBlocking

class ArtistPortraitRepositoryTest {
    @Test fun onlyExactUnambiguousArtistCanGetPicture() {
        val result = JSONObject("""{"data":[{"id":1,"name":"Miles Davis Quintet","picture_medium":"https://cdn-images.dzcdn.net/other"},
            {"id":2,"name":"Miles Davis","picture_medium":"https://cdn-images.dzcdn.net/correct"}]}""")
        assertEquals(listOf("https://cdn-images.dzcdn.net/correct"),
            extractArtistPortraits(result, artistPortraitKey("Ｍiles Davis"), PortraitSource.Deezer))
        result.getJSONArray("data").put(JSONObject("""{"id":3,"name":"Miles Davis","picture_medium":"https://cdn-images.dzcdn.net/ambiguous"}"""))
        assertEquals(emptyList<String>(), extractArtistPortraits(result,"miles davis",PortraitSource.Deezer))
        assertEquals(listOf("https://cdn-images.dzcdn.net/correct", "https://cdn-images.dzcdn.net/ambiguous"),
            extractArtistPortraits(result,"miles davis",PortraitSource.Deezer,manual=true))
    }

    @Test fun onlyProviderPhotoHostsAndRealCdnPathsAllowed() {
        val image = "http://p1.music.126.net/a%3Db/49.jpeg"
        assertEquals("https://p1.music.126.net/a%3Db/49.jpeg?param=480y480", portraitUrl(image,PortraitSource.NetEase))
        for (url in listOf("https://music.126.net.invalid.example/a.jpg","https://music.126.net:8443/a.jpg",
            "https://evil@music.126.net/a.jpg","http://127.0.0.1/a","file:///local","https://p1.music.126.net/18686200114669622.jpg")) {
            assertNull(url, portraitUrl(url,PortraitSource.NetEase))
        }
        assertNull(portraitUrl("https://cdn-images.dzcdn.net/images/artist//250x250.jpg",PortraitSource.Deezer))
    }

    @Test fun rateOrResponseFailureNotMatchedAsNoPortrait() {
        assertNull(extractArtistPortraits(JSONObject("""{"code":429}"""), "test", PortraitSource.NetEase))
        assertNull(extractArtistPortraits(JSONObject("""{"error":{"code":4}}"""), "test", PortraitSource.Deezer))
        assertEquals(emptyList<String>(),
            extractArtistPortraits(JSONObject("""{"code":200,"result":{"artistCount":0}}"""), "test", PortraitSource.NetEase))
    }

    @Test fun mockedPermissionRateLimitAndTimeoutEmitOneConsistentTypedDiagnostic() = runBlocking {
        data class Case(val status: Int?, val failure: OnlineLookupFailure, val retry: String, val retryAfter: Long? = null)
        val cases = listOf(
            Case(401, OnlineLookupFailure.PERMISSION, "none"),
            Case(403, OnlineLookupFailure.PERMISSION, "none"),
            Case(429, OnlineLookupFailure.RATE_LIMIT, "scheduled", 300_000L),
            Case(503, OnlineLookupFailure.TRANSIENT, "scheduled", 300_000L),
            Case(null, OnlineLookupFailure.TRANSIENT, "scheduled"),
        )
        val originalSink = OnlineLookupDiagnostics.sink
        try {
            for ((status, failure, retry, retryAfter) in cases) {
                val events = mutableListOf<OnlineLookupDiagnostic>()
                OnlineLookupDiagnostics.sink = events::add
                var now = 10L
                val backoff = PortraitBackoffCoordinator({ now }, random = { 0.5 })
                val outcome = recordPortraitLookup("deezer-portrait", { now++ }, finalizeRetry = { result ->
                    val state = backoff.record("artist|deezer", result)
                    when {
                        state.kind == PortraitBackoffKind.TRANSIENT_PENDING -> "scheduled"
                        result.retryable -> "exhausted"
                        else -> "none"
                    }
                }) {
                    when (status) {
                        null -> throw SocketTimeoutException()
                        else -> throw PortraitLookupException(onlineLookupFailure(status), status, retryAfter)
                    }
                }

                assertEquals(failure, outcome.failure)
                assertEquals(retryAfter, outcome.retryAfterMillis)
                assertEquals(failure in setOf(OnlineLookupFailure.RATE_LIMIT, OnlineLookupFailure.TRANSIENT), outcome.retryable)
                assertEquals(1, events.size)
                assertEquals(status, events.single().status)
                assertEquals(failure, events.single().failure)
                assertEquals(retry, events.single().retry)
            }
        } finally {
            OnlineLookupDiagnostics.sink = originalSink
        }
    }

    @Test fun permissionOutcomesAreNotAutomaticallyRetried() {
        for (status in listOf(401, 403)) {
            var now = 5_000L
            val backoff = PortraitBackoffCoordinator({ now }, random = { 0.5 })
            val state = backoff.record("artist|deezer", PortraitLookupOutcome(OnlineLookupFailure.PERMISSION, status))

            assertFalse(state.retryable)
            assertEquals(0, state.attempts)
            assertEquals(Long.MAX_VALUE, state.cooldownDeadlineElapsedMs)
            now += PORTRAIT_RETRY_MAX_DELAY_MS
            assertFalse(backoff.isDue("artist|deezer"))
            assertTrue(backoff.isDue("artist|deezer", force = true))
        }
    }

    @Test fun rateLimitHonorsDeltaSecondsAndFutureHttpDateRetryAfter() {
        val wallNow = Instant.parse("2025-01-01T00:00:00Z").toEpochMilli()
        var elapsed = 7_000L
        val backoff = PortraitBackoffCoordinator({ elapsed }, random = { 0.5 })

        val deltaMillis = parseRetryAfterMilliseconds("300", wallNow)
        val deltaState = backoff.record(
            "artist|netease",
            PortraitLookupOutcome(OnlineLookupFailure.RATE_LIMIT, 429, deltaMillis),
        )
        assertEquals(elapsed + 300_000L, deltaState.cooldownDeadlineElapsedMs)
        elapsed += 45_000L
        assertFalse(backoff.isDue("artist|netease"))
        elapsed += 255_000L
        assertTrue(backoff.isDue("artist|netease"))

        val futureMillis = parseRetryAfterMilliseconds("Wed, 01 Jan 2025 00:05:00 GMT", wallNow)
        assertEquals(300_000L, futureMillis)
        val futureState = backoff.record(
            "artist|deezer",
            PortraitLookupOutcome(OnlineLookupFailure.TRANSIENT, 503, futureMillis),
        )
        assertEquals(elapsed + 300_000L, futureState.cooldownDeadlineElapsedMs)
    }

    @Test fun pastHttpDateUsesBoundedBaseDelayAndNoMatchUsesLongCooldown() {
        val wallNow = Instant.parse("2025-01-01T00:00:00Z").toEpochMilli()
        val pastMillis = parseRetryAfterMilliseconds("Tue, 31 Dec 2024 23:59:00 GMT", wallNow)
        assertEquals(0L, pastMillis)
        var now = 20L
        val backoff = PortraitBackoffCoordinator({ now }, random = { 0.5 })
        val pastState = backoff.record(
            "artist|netease",
            PortraitLookupOutcome(OnlineLookupFailure.RATE_LIMIT, 429, pastMillis),
        )
        assertEquals(now + PORTRAIT_RETRY_BASE_DELAY_MS, pastState.cooldownDeadlineElapsedMs)

        val miss = backoff.record("artist|deezer", PortraitLookupOutcome(OnlineLookupFailure.NO_MATCH))
        assertFalse(miss.retryable)
        assertEquals(now + PORTRAIT_RETRY_NO_MATCH_COOLDOWN_MS, miss.cooldownDeadlineElapsedMs)
        now += PORTRAIT_RETRY_NO_MATCH_COOLDOWN_MS - 1
        assertFalse(backoff.isDue("artist|deezer"))
        now++
        assertTrue(backoff.isDue("artist|deezer"))
    }

    @Test fun timeoutRetriesStopAtTheFiniteAttemptLimit() {
        var now = 1_000L
        val backoff = PortraitBackoffCoordinator({ now }, random = { 0.5 })
        val key = "artist|deezer"

        repeat(PORTRAIT_RETRY_MAX_ATTEMPTS) { retryIndex ->
            val state = backoff.record(key, PortraitLookupOutcome(OnlineLookupFailure.TRANSIENT))
            assertEquals(retryIndex + 1, state.attempts)
            assertTrue(state.retryable)
            now = state.cooldownDeadlineElapsedMs
            assertTrue(backoff.isDue(key))
        }
        val exhausted = backoff.record(key, PortraitLookupOutcome(OnlineLookupFailure.TRANSIENT))
        assertFalse(exhausted.retryable)
        assertFalse(backoff.isDue(key))
        now += PORTRAIT_RETRY_MAX_DELAY_MS
        assertFalse(backoff.isDue(key))
    }

    @Test fun portraitJitterIsBoundedAndRetryAfterCannotBeShortened() {
        assertEquals(36_000L, portraitRetryDelay(1, random = { 0.0 }))
        assertEquals(54_000L, portraitRetryDelay(1, random = { 1.0 }))
        assertEquals(300_000L, portraitRetryDelay(1, 300_000L, random = { 0.0 }))
        assertEquals(PORTRAIT_RETRY_MAX_DELAY_MS,
            portraitRetryDelay(4, PORTRAIT_RETRY_MAX_DELAY_MS, random = { 1.0 }))
    }

    @Test fun boundedPortraitRegistryEvictsLeastRecentlyUsedRetryBudget() {
        var now = 0L
        val backoff = PortraitBackoffCoordinator({ now }, maxEntries = 2, random = { 0.5 })
        backoff.record("artist|one", PortraitLookupOutcome(OnlineLookupFailure.NO_MATCH))
        backoff.record("artist|two", PortraitLookupOutcome(OnlineLookupFailure.NO_MATCH))
        backoff.state("artist|one")
        backoff.record("artist|three", PortraitLookupOutcome(OnlineLookupFailure.NO_MATCH))
        assertNull(backoff.state("artist|two"))
        assertEquals(PortraitBackoffKind.NO_MATCH_COOLDOWN, backoff.state("artist|one")?.kind)
        now += PORTRAIT_RETRY_NO_MATCH_COOLDOWN_MS
        assertTrue(backoff.isDue("artist|one"))
    }

    @Test fun noMatchAndPermissionDoNotScheduleAutomaticPortraitRetry() = runBlocking {
        for (failure in listOf(OnlineLookupFailure.NO_MATCH, OnlineLookupFailure.PERMISSION)) {
            var now = 0L
            val backoff = PortraitBackoffCoordinator({ now }, random = { 0.5 })
            val events = mutableListOf<OnlineLookupDiagnostic>()
            val oldSink = OnlineLookupDiagnostics.sink
            try {
                OnlineLookupDiagnostics.sink = events::add
                recordPortraitLookup("deezer-portrait", { now }, finalizeRetry = { outcome ->
                    val state = backoff.record("artist|deezer", outcome)
                    if (state.kind == PortraitBackoffKind.TRANSIENT_PENDING) "scheduled" else "none"
                }) { failure }
                assertEquals("none", events.single().retry)
                assertFalse(backoff.state("artist|deezer")!!.retryable)
                assertEquals(
                    if (failure == OnlineLookupFailure.NO_MATCH) PortraitBackoffKind.NO_MATCH_COOLDOWN
                    else PortraitBackoffKind.PERMANENT,
                    backoff.state("artist|deezer")!!.kind,
                )
            } finally {
                OnlineLookupDiagnostics.sink = oldSink
            }
        }
    }

    @Test fun portraitFinalDiagnosticReportsExhaustionAfterFiniteScheduledRetries() = runBlocking {
        var now = 1_000L
        val backoff = PortraitBackoffCoordinator({ now }, random = { 0.5 })
        val events = mutableListOf<OnlineLookupDiagnostic>()
        val oldSink = OnlineLookupDiagnostics.sink
        try {
            OnlineLookupDiagnostics.sink = events::add
            repeat(PORTRAIT_RETRY_MAX_ATTEMPTS + 1) {
                recordPortraitLookup("deezer-portrait", { now }, finalizeRetry = { outcome ->
                    val state = backoff.record("artist|deezer", outcome)
                    if (state.kind == PortraitBackoffKind.TRANSIENT_PENDING) {
                        now = state.cooldownDeadlineElapsedMs
                        "scheduled"
                    } else if (outcome.retryable) "exhausted" else "none"
                }) { throw SocketTimeoutException() }
            }
            assertEquals(PORTRAIT_RETRY_MAX_ATTEMPTS + 1, events.size)
            assertEquals(List(PORTRAIT_RETRY_MAX_ATTEMPTS) { "scheduled" } + "exhausted", events.map { it.retry })
            assertEquals(OnlineLookupFailure.TRANSIENT, events.last().failure)
            assertFalse(backoff.isDue("artist|deezer"))
        } finally {
            OnlineLookupDiagnostics.sink = oldSink
        }
    }
}
