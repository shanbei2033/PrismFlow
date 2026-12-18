package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MetadataRetryPolicyTest {
    @Test fun transientProviderFailureIsNotHiddenByAnotherHealthyProvider() {
        val outcomes = listOf(
            MetadataSourceOutcome(attempted = true, available = true),
            MetadataSourceOutcome(attempted = true, available = false, retryableFailure = true),
        )

        assertTrue(metadataHasRetryableFailure(outcomes))
        assertEquals(45_000L, metadataRetryDelay(1))
    }

    @Test fun successfulNoMatchAndSkippedSourcesUseLongBoundedCooldown() {
        val outcomes = listOf(
            MetadataSourceOutcome(attempted = true, available = true),
            MetadataSourceOutcome(attempted = false),
        )

        assertFalse(metadataHasRetryableFailure(outcomes))
        val scheduler = FakeScheduler()
        val coordinator = coordinator(scheduler, mutableListOf())
        coordinator.deferWithoutRetry("track-a")
        assertFalse(coordinator.isDue("track-a"))
        scheduler.advanceBy(METADATA_NO_MATCH_COOLDOWN_MS)
        assertTrue(coordinator.isDue("track-a"))
    }

    @Test fun permissionFailuresDoNotEnterTheTransientRetryPolicy() {
        assertFalse(metadataFailureRetryable(OnlineLookupFailure.PERMISSION))
        assertFalse(metadataFailureRetryable(OnlineLookupFailure.NO_MATCH))
        assertTrue(metadataFailureRetryable(OnlineLookupFailure.RATE_LIMIT))
        assertTrue(metadataFailureRetryable(OnlineLookupFailure.TRANSIENT))
        assertTrue(metadataFailureRetryable(OnlineLookupFailure.PARSE))
    }

    @Test fun retryRespectsRetryAfterLongerThanTheBaseCooldown() {
        assertEquals(300_000L, metadataRetryDelay(1, 300_000L))
        assertEquals(300_000L, metadataRetryDelay(1, parseRetryAfterMilliseconds("300", 0L)))
        assertEquals(300_000L, metadataRetryAfter(429, "300", 0L))
        assertEquals(300_000L, metadataRetryAfter(503, "300", 0L))
        assertNull(metadataRetryAfter(500, "300", 0L))
        assertEquals(METADATA_RETRY_MAX_DELAY_MS, metadataRetryDelay(1, Long.MAX_VALUE))
    }

    @Test fun retryRunsOnTheSamePageWithoutAnotherUiEvent() {
        val scheduler = FakeScheduler()
        val retries = mutableListOf<String>()
        val coordinator = coordinator(scheduler, retries)

        assertTrue(coordinator.scheduleRetry("track-a"))
        assertFalse(coordinator.isDue("track-a"))
        scheduler.advanceBy(44_999L)
        assertTrue(retries.isEmpty())
        scheduler.advanceBy(1L)

        assertEquals(listOf("track-a"), retries)
        assertTrue(coordinator.isDue("track-a"))
    }

    @Test fun scheduledTransientRetriesStopAtTheConfiguredAttemptLimit() {
        val scheduler = FakeScheduler()
        val retries = mutableListOf<String>()
        var activeTrack = "track-a"
        var online = true
        val coordinator = MetadataRetryCoordinator(
            clock = { scheduler.now },
            scheduler = scheduler,
            onDue = { trackId -> if (online && trackId == activeTrack) retries += trackId },
        )
        coordinator.deferWithoutRetry("track-b")

        repeat(METADATA_RETRY_MAX_ATTEMPTS) { attempt ->
            assertTrue(coordinator.scheduleRetry("track-a"))
            activeTrack = "track-b"
            online = false
            coordinator.pause()
            scheduler.advanceBy(10_000L)
            assertFalse(coordinator.isDue("track-b"))
            activeTrack = "track-a"
            online = true
            coordinator.resume()
            scheduler.advanceBy(metadataRetryDelay(attempt + 1) - 10_000L)
            assertEquals(attempt + 1, retries.size)
        }
        assertEquals(METADATA_RETRY_MAX_ATTEMPTS, coordinator.attempts("track-a"))
        assertFalse(coordinator.scheduleRetry("track-a"))
        repeat(3) {
            online = false
            coordinator.pause()
            scheduler.advanceBy(60_000L)
            online = true
            activeTrack = "track-b"
            coordinator.resume()
            activeTrack = "track-a"
        }
        scheduler.advanceBy(METADATA_RETRY_MAX_DELAY_MS)

        assertEquals(METADATA_RETRY_MAX_ATTEMPTS, retries.size)
        assertFalse(coordinator.isDue("track-a"))
    }

    @Test fun retryAfterOf300SecondsIsNotReplacedBy45SecondCooldown() {
        val scheduler = FakeScheduler()
        val retries = mutableListOf<String>()
        val coordinator = coordinator(scheduler, retries)

        assertTrue(coordinator.scheduleRetry("track-a", 300_000L))
        scheduler.advanceBy(45_000L)

        assertTrue(retries.isEmpty())
        assertFalse(coordinator.isDue("track-a"))
        scheduler.advanceBy(255_000L)
        assertEquals(listOf("track-a"), retries)
    }

    @Test fun noMatchCooldownAndRetryBudgetSurviveNoMatchAfterTransientFailure() {
        val scheduler = FakeScheduler()
        val retries = mutableListOf<String>()
        val coordinator = coordinator(scheduler, retries)

        assertTrue(coordinator.scheduleRetry("track-a"))
        scheduler.advanceBy(METADATA_RETRY_BASE_DELAY_MS)
        assertEquals(listOf("track-a"), retries)
        assertEquals(1, coordinator.attempts("track-a"))

        coordinator.deferWithoutRetry("track-a")
        assertEquals(1, coordinator.attempts("track-a"))
        assertFalse(coordinator.isDue("track-a"))
        scheduler.advanceBy(METADATA_NO_MATCH_COOLDOWN_MS - 1)
        assertFalse(coordinator.isDue("track-a"))
        scheduler.advanceBy(1)
        assertTrue(coordinator.isDue("track-a"))
        assertTrue(coordinator.scheduleRetry("track-a"))
        assertEquals(2, coordinator.attempts("track-a"))
    }

    @Test fun aToBToAAndRepeatedNetworkFlapsPreservePerTrackRetryAndNoMatchBudgets() {
        val scheduler = FakeScheduler()
        val retries = mutableListOf<String>()
        val coordinator = coordinator(scheduler, retries)

        coordinator.deferWithoutRetry("track-a")
        coordinator.deferWithoutRetry("track-b")
        var activeTrack = "track-a"
        assertFalse(coordinator.isDue(activeTrack))
        activeTrack = "track-b"
        assertFalse(coordinator.isDue(activeTrack))
        activeTrack = "track-a"
        assertFalse(coordinator.isDue(activeTrack))

        repeat(3) {
            coordinator.pause()
            scheduler.advanceBy(30_000L)
            coordinator.resume()
        }
        assertFalse(coordinator.isDue("track-a"))
        assertFalse(coordinator.isDue("track-b"))
        scheduler.advanceBy(METADATA_NO_MATCH_COOLDOWN_MS - 90_000L - 1L)
        assertFalse(coordinator.isDue("track-a"))
        scheduler.advanceBy(1L)
        assertTrue(coordinator.isDue("track-a"))

        coordinator.deferWithoutRetry("track-b")
        assertTrue(coordinator.scheduleRetry("track-a"))
        assertEquals(1, coordinator.attempts("track-a"))
        activeTrack = "track-b"
        assertFalse(coordinator.isDue(activeTrack))
        activeTrack = "track-a"
        assertFalse(coordinator.isDue(activeTrack))
        assertEquals(1, coordinator.attempts("track-a"))
    }

    @Test fun pauseResumePreservesBudgetAndFiresOverdueWorkImmediately() {
        val scheduler = FakeScheduler()
        val retries = mutableListOf<String>()
        val coordinator = coordinator(scheduler, retries)

        coordinator.scheduleRetry("track-a")
        coordinator.pause()
        scheduler.advanceBy(45_000L)
        assertTrue(retries.isEmpty())
        assertEquals(1, coordinator.attempts("track-a"))
        coordinator.resume()
        scheduler.advanceBy(0L)
        assertEquals(listOf("track-a"), retries)
        assertEquals(1, coordinator.attempts("track-a"))

        coordinator.scheduleRetry("track-b")
        coordinator.clearAll()
        scheduler.advanceBy(METADATA_RETRY_MAX_DELAY_MS)
        assertEquals(listOf("track-a"), retries)
        assertEquals(0, coordinator.attempts("track-b"))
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
        assertEquals(45_000L, metadataRetryDelay(1))
    }

    @Test fun emptySuccessfulResponseIsNoMatchButBadProviderResponsesAreUnavailable() {
        assertEquals(
            SupplementalArtImageResult.NoMatch,
            supplementalArtImageResponse(200, "{\"album\":[]}", "artist", "album"),
        )
        assertEquals(
            SupplementalArtImageResult.Failed(503, OnlineLookupFailure.TRANSIENT),
            supplementalArtImageResponse(503, "", "artist", "album"),
        )
        assertEquals(
            SupplementalArtImageResult.Failed(200, OnlineLookupFailure.PARSE),
            supplementalArtImageResponse(200, "not json", "artist", "album"),
        )
        assertEquals(
            300_000L,
            (supplementalArtImageResponse(429, "", "artist", "album", retryAfter = "300")
                as SupplementalArtImageResult.Failed).retryAfterMillis,
        )
    }

    private fun coordinator(scheduler: FakeScheduler, events: MutableList<String>) =
        MetadataRetryCoordinator({ scheduler.now }, scheduler, events::add)

    private class FakeScheduler : MetadataRetryScheduler {
        data class Pending(val dueAt: Long, val task: () -> Unit, var canceled: Boolean = false)

        var now = 0L
        private val pending = mutableListOf<Pending>()

        override fun schedule(delayMillis: Long, task: () -> Unit): MetadataRetryCancellable {
            val item = Pending(now + delayMillis, task)
            pending += item
            return MetadataRetryCancellable { item.canceled = true }
        }

        fun advanceBy(milliseconds: Long) {
            now += milliseconds
            while (true) {
                val next = pending.filter { !it.canceled && it.dueAt <= now }.minByOrNull(Pending::dueAt) ?: return
                next.canceled = true
                next.task()
            }
        }
    }
}
