package io.github.shanbei2033.prismwave.nativeapp.hits

import java.time.Instant
import java.time.LocalDate
import org.junit.Assert.*
import org.junit.Test

class HitsScheduleTest {
    private val start = Instant.parse("2026-01-01T02:00:00Z")
    private fun program(id: String, offset: Long, audio: String? = "https://example.org/test.mp3") =
        HitsProgram(id, id, "Test", "", "Fixture", audio, null,
            HitsWindow(start.plusSeconds(offset), start.plusSeconds(offset + 60)), 60000)
    private val schedule = HitsSchedule(LocalDate.parse("2026-01-01"),
        listOf(program("a", 0), program("b", 60, null), program("c", 120)),
        listOf(HitsWindow(start.plusSeconds(180), start.plusSeconds(200))))

    @Test fun wallClockControlsProgramOffsetAndOffAir() {
        val pos = schedule.position(start.plusSeconds(17))
        assertEquals("a", pos.current?.id)
        assertEquals("b", pos.next?.id)
        assertEquals(17000L, pos.elapsedMs)
        assertEquals(HitsStatus.SOURCE_UNAVAILABLE, schedule.position(start.plusSeconds(60)).status)
        assertEquals(HitsStatus.OFF_AIR, schedule.position(start.plusSeconds(181)).status)
        assertEquals(HitsStatus.SCHEDULE_EXPIRED, schedule.position(start.plusSeconds(86400)).status)
    }

    @Test fun stationCapturesQueueOnceAndRestoresOnExit() {
        val events = mutableListOf<String>()
        val session = HitsSession({ events += "save"; "prior queue" },
            { item, ms -> events += "${item.id}:$ms" }, { events += "pause" }, { events += it })
        session.start(schedule, start.plusSeconds(4))
        session.tick(schedule, start.plusSeconds(5))
        session.tick(schedule, start.plusSeconds(61))
        session.tick(schedule, start.plusSeconds(122))
        session.stop()
        session.stop()
        assertEquals(listOf("save", "a:4000", "pause", "c:2000", "prior queue"), events)
    }

    @Test fun aFailedSlotDoesNotLoopAndCanRetryOrRecover() {
        val events = mutableListOf<String>()
        val session = HitsSession({ Unit }, { item, _ -> events += item.id }, {}, {})
        session.start(schedule, start)
        session.playbackFailed()
        assertEquals(HitsStatus.PLAYBACK_FAILED, session.tick(schedule, start.plusSeconds(5)).status)
        assertEquals(listOf("a"), events)
        session.retry(schedule, start.plusSeconds(6))
        session.playbackFailed()
        assertEquals(HitsStatus.LIVE, session.tick(schedule, start.plusSeconds(120)).status)
        assertEquals(listOf("a", "a", "c"), events)
    }
}
