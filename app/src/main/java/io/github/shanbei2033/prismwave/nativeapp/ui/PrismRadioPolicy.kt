package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.runtime.Immutable

/** Radio window metadata. An active station session is not itself proof of audible playback. */
@Immutable
data class PrismRadioState(
    val status: String = "idle",
    val title: String? = null,
    val subtitle: String? = null,
    val next: String? = null,
    val active: Boolean = false,
    val canStart: Boolean = false,
    val artworkUri: String? = null,
    val elapsedMs: Long = 0L,
    val durationMs: Long = 0L,
    val buffering: Boolean = false
)

internal enum class RadioPhase {
    Idle, Loading, Offline, Error, Live, Unavailable, Standby, OffAir, Expired, PlaybackFailed
}
internal data class RadioControls(
    val phase: RadioPhase, val canStart: Boolean, val canStop: Boolean, val canRetry: Boolean,
    val progress: Float?, val showSchedule: Boolean
)

internal fun radioControls(state: PrismRadioState): RadioControls {
    val phase = when (state.status.trim().lowercase(java.util.Locale.ROOT)) {
        "loading" -> RadioPhase.Loading
        "offline" -> RadioPhase.Offline
        "error" -> RadioPhase.Error
        "live" -> RadioPhase.Live
        "unavailable", "source_unavailable" -> RadioPhase.Unavailable
        "standby" -> RadioPhase.Standby
        "off_air" -> RadioPhase.OffAir
        "expired", "schedule_expired" -> RadioPhase.Expired
        "playback_failed" -> RadioPhase.PlaybackFailed
        else -> RadioPhase.Idle
    }
    val canRetry = phase in setOf(RadioPhase.Error, RadioPhase.PlaybackFailed, RadioPhase.Expired)
    val showSchedule = phase in setOf(RadioPhase.Live, RadioPhase.Unavailable, RadioPhase.PlaybackFailed, RadioPhase.Standby, RadioPhase.OffAir)
    val progress = if (phase == RadioPhase.Live && state.durationMs > 0L && !state.title.isNullOrBlank()) {
        (state.elapsedMs.coerceIn(0L, state.durationMs).toDouble() / state.durationMs).toFloat()
    } else null
    return RadioControls(phase, phase == RadioPhase.Live && state.canStart && !state.active, state.active, canRetry, progress, showSchedule)
}

