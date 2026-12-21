package io.github.shanbei2033.prismwave.nativeapp.hits

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset

data class HitsWindow(val start: Instant, val end: Instant) {
    operator fun contains(now: Instant) = !now.isBefore(start) && now.isBefore(end)
}

data class HitsProgram(
    val id: String, val title: String, val artist: String, val album: String,
    val provider: String, val audioUrl: String?, val coverUrl: String?,
    val window: HitsWindow, val durationMs: Long,
    val providerTrackId: String? = null
)

enum class HitsStatus { LIVE, SOURCE_UNAVAILABLE, STANDBY, OFF_AIR, SCHEDULE_EXPIRED, PLAYBACK_FAILED }

data class HitsPosition(
    val status: HitsStatus, val current: HitsProgram? = null,
    val next: HitsProgram? = null, val elapsedMs: Long = 0
)

data class HitsSchedule(val date: LocalDate, val programs: List<HitsProgram>, val offAir: List<HitsWindow> = emptyList()) {
    fun position(now: Instant): HitsPosition {
        if (now.atZone(ZoneOffset.UTC).toLocalDate().isAfter(date)) return HitsPosition(HitsStatus.SCHEDULE_EXPIRED)
        val current = programs.firstOrNull { now in it.window }
        val next = programs.filter { it.window.start.isAfter(now) }.minByOrNull { it.window.start }
        val status = when {
            current != null -> if (current.audioUrl != null) HitsStatus.LIVE else HitsStatus.SOURCE_UNAVAILABLE
            offAir.any { now in it } -> HitsStatus.OFF_AIR
            else -> HitsStatus.STANDBY
        }
        return HitsPosition(status, current, next,
            current?.let { (now.toEpochMilli() - it.window.start.toEpochMilli()).coerceAtLeast(0) } ?: 0)
    }
}

/** Main-thread coordinator. Prior state should include queue, index, position, playing, repeat and shuffle. */
class HitsSession<P>(
    private val snapshot: () -> P,
    private val playAtOffset: (HitsProgram, Long) -> Unit,
    private val pauseStation: () -> Unit,
    private val restorePrior: (P) -> Unit
) {
    private data class Prior<P>(val value: P)
    private var saved: Prior<P>? = null
    private var currentSlot: String? = null
    private var playingSlot: String? = null
    private var failedSlot: String? = null
    val active: Boolean get() = saved != null

    fun start(schedule: HitsSchedule, now: Instant): HitsPosition {
        if (!active) saved = Prior(snapshot())
        return tick(schedule, now)
    }

    fun tick(schedule: HitsSchedule, now: Instant): HitsPosition {
        val position = schedule.position(now)
        if (!active) return position
        val program = position.current
        val slot = program?.let { "${it.id}:${it.window.start}" }
        if (slot != currentSlot) {
            failedSlot = null
            currentSlot = slot
        }
        if (program != null && slot != null && slot == failedSlot)
            return position.copy(status = HitsStatus.PLAYBACK_FAILED)
        if (program != null && slot != null && position.status == HitsStatus.LIVE) {
            if (playingSlot != slot) {
                playingSlot = slot
                playAtOffset(program, position.elapsedMs)
            }
        } else if (playingSlot != null) {
            playingSlot = null
            pauseStation()
        }
        return position
    }

    // Call only for the active station item, never for a stale player callback.
    fun playbackFailed() {
        if (active && playingSlot != null) {
            failedSlot = playingSlot
            playingSlot = null
            pauseStation()
        }
    }

    fun retry(schedule: HitsSchedule, now: Instant): HitsPosition {
        failedSlot = null
        return tick(schedule, now)
    }

    fun stop() {
        val prior = saved ?: return
        saved = null
        currentSlot = null
        playingSlot = null
        failedSlot = null
        restorePrior(prior.value)
    }
}
