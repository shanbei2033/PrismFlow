package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test

class LyricLookupPolicyTest {
    private val missing = OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
    private val timeout = OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
    private val line = OnlineLyricResult.Found(listOf(TimedLyric(1000L, "Example")))
    private val key = OnlineLyricKey("Example", null, null, 120.0)

    @Test fun onlyOwnerBuildSuppliesMissingChoices() {
        for (debug in listOf(false, true)) for (owner in listOf(false, true)) for (personal in listOf(false, true)) {
            val expected = debug && owner && personal
            assertEquals(LyricOptIns(expected, expected, expected), lyricOptIns(debug, owner, personal, null, null, null))
        }
        assertEquals(LyricOptIns(false, false, false), lyricOptIns(true, true, true, false, null, null))
        assertEquals(LyricOptIns(true, false, true), lyricOptIns(true, true, true, true, false, null))
        assertEquals(LyricOptIns(true, true, false), lyricOptIns(true, true, true, null, null, false))
        assertEquals(LyricOptIns(true, true, false), lyricOptIns(true, false, false, true, true, true))
    }

    @Test fun retriesTransientErrorsOnlyAndStopsAfterSuccess() = runBlocking<Unit> {
        val pauses = mutableListOf<Long>()
        var attempts = 0
        assertSame(line, lookupWithRetry(true, { true }, { pauses.add(it) }) {
            if (++attempts == 1) timeout else line
        })
        assertEquals(listOf(1500L), pauses)
        assertEquals(2, attempts)
        assertSame(missing, lookupWithRetry(true, { true }, { fail("Definitive miss retried") }) { missing })
        assertSame(timeout, lookupWithRetry(false, { true }, { fail("Manual query retried") }) { timeout })
        for (problem in listOf(OnlineLyricIssue.AMBIGUOUS, OnlineLyricIssue.MISMATCH, OnlineLyricIssue.THROTTLED)) {
            val issue = OnlineLyricResult.Unavailable(problem)
            assertSame(issue, lookupWithRetry(true, { true }, { fail("Unexpected retry") }) { issue })
        }
    }

    @Test fun retryBudgetCannotBecomeAbsence() = runBlocking<Unit> {
        var attempts = 0
        assertSame(timeout, lookupWithRetry(true, { true }, { }) { attempts++; timeout })
        assertEquals(3, attempts)
    }

    @Test fun staleSelectionCancelsRetry() = runBlocking<Unit> {
        var current = true
        var attempts = 0
        assertNull(lookupWithRetry(true, { current }, { current = false }) { attempts++; timeout })
        assertEquals(1, attempts)
    }

    @Test fun provisionalLineDoesNotSuppressLateWordMatch() = runBlocking<Unit> {
        val words = OnlineLyricResult.Found(listOf(TimedLyric(1000L, "Example", listOf(
            TimedLyricWord(1000L, 1500L, "Ex"), TimedLyricWord(1500L, 1900L, "ample")))))
        for (local in listOf(null, line)) {
            val release = CompletableDeferred<Unit>()
            val shown = CompletableDeferred<OnlineLyricResult.Found>()
            val group = OnlineLyricSources(listOf({ line }, { release.await(); words }),
                sourceTimeoutMs = 12_500L, lineGraceMs = 25L)
            val result = async { group.get(key, local) { shown.complete(it) } }
            assertSame(line, withTimeout(2_000L) { shown.await() })
            assertFalse(result.isCompleted)
            release.complete(Unit)
            assertSame(words, result.await())
        }
    }

    @Test fun cancellingPreviewCancelsLateWordWork() = runBlocking<Unit> {
        val shown = CompletableDeferred<Unit>()
        val stopped = CompletableDeferred<Unit>()
        val group = OnlineLyricSources(listOf({ try { awaitCancellation() } finally { stopped.complete(Unit) } }),
            lineGraceMs = 25L)
        val task = async { group.get(key, line) { shown.complete(Unit) } }
        withTimeout(2_000L) { shown.await() }
        task.cancelAndJoin()
        assertTrue(stopped.isCompleted)
    }
}
