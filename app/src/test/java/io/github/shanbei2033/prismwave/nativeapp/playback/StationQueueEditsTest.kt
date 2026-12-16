package io.github.shanbei2033.prismwave.nativeapp.playback

import io.github.shanbei2033.prismwave.nativeapp.hits.HitsProgram
import io.github.shanbei2033.prismwave.nativeapp.hits.HitsSchedule
import io.github.shanbei2033.prismwave.nativeapp.hits.HitsSession
import io.github.shanbei2033.prismwave.nativeapp.hits.HitsWindow
import java.time.Instant
import java.time.LocalDate
import org.junit.Assert.*
import org.junit.Test

class StationQueueEditsTest {
    private val at = Instant.parse("2026-01-08T08:01:00Z")
    private val schedule = HitsSchedule(LocalDate.parse("2026-01-08"), listOf(
        HitsProgram("s1", "radio", "", "", "fixture", "https://example.test/fixture", null,
            HitsWindow(at.minusSeconds(60), at.plusSeconds(120)), 180_000)
    ))
    private data class Queue(val tracks: List<String>, val index: Int, val position: Long, val autoplay: Boolean)

    @Test fun activeStationAppendDefersThenRestoresExactlyOrdinaryQueuePlusAddition() {
        val edits = StationQueueEdits<String>()
        val ordinary = Queue(listOf("a", "b"), 1, 5120, true)
        var parked: Queue? = null
        var current = ordinary
        val station = HitsSession(
            snapshot = { ordinary.also { parked = it; edits.begin() } },
            playAtOffset = {_, offset -> current = Queue(listOf("station"), 0, offset, true) },
            pauseStation = {},
            restorePrior = { old ->
                if (parked === old) current = old.copy(tracks = edits.merge(old.tracks))
                edits.finish()
                parked = null
            }
        )
        assertFalse(edits.append(listOf("before")))
        station.start(schedule, at)
        assertTrue(edits.append(listOf("c", "d")))
        assertEquals(2, edits.count)
        assertEquals(listOf("station"), current.tracks)
        assertEquals(listOf("a","b","c","d"), edits.merge(ordinary.tracks))
        station.stop()
        assertEquals(Queue(listOf("a","b","c","d"), 1, 5120, true), current)
        assertFalse(station.active)
        assertFalse(edits.append(listOf("after")))
    }

    @Test fun explicitReplacementDiscardsParkedItemsAndDoesNotUndoNewSelection() {
        val edits = StationQueueEdits<String>()
        var checkpoint: List<String>? = listOf("old")
        var current = checkpoint!!
        val station = HitsSession(
            snapshot = { checkpoint!!.also { edits.begin() } },
            playAtOffset = {_,_ -> current = listOf("radio") },
            pauseStation = {},
            restorePrior = { old ->
                if (checkpoint === old) current = edits.merge(old)
                edits.finish()
            }
        )
        station.start(schedule, at)
        assertTrue(edits.append(listOf("parked")))
        checkpoint = null // deliberate replacement cancels the suspended checkpoint
        station.stop()
        assertEquals(listOf("radio"), current) // no stale "old" or "parked" restoration
        current = listOf("new")
        assertEquals(listOf("new"), current)
        assertFalse(edits.append(listOf("later")))
        assertEquals(0, edits.count)
    }

    @Test fun emptyPausedOrCompletedPriorNeverAutoplaysDeferredEntries() {
        assertFalse(shouldResumeAfterStation(0, true, false))
        assertFalse(shouldResumeAfterStation(2, false, false))
        assertFalse(shouldResumeAfterStation(2, true, true))
        assertTrue(shouldResumeAfterStation(2, true, false))
        val edits = StationQueueEdits<String>()
        edits.begin()
        assertTrue(edits.append(listOf("later")))
        assertEquals(listOf("later"), edits.merge(emptyList()))
    }
}
