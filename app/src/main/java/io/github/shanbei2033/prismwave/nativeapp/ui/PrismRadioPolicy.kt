package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.runtime.Immutable
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

@Immutable
data class PrismRadioChannelUi(
    val id: String,
    val nameZhHans: String,
    val nameZhHant: String,
    val nameEn: String,
    val taglineZhHans: String = "",
    val taglineZhHant: String = "",
    val taglineEn: String = "",
    val usesDayparts: Boolean = false,
)

@Immutable
data class PrismRadioUpcomingProgram(
    val id: String,
    val title: String,
    val artist: String = "",
    val artworkUri: String? = null,
    val startEpochMs: Long = 0L,
    val startTimeLabel: String = "",
    val durationMs: Long = 0L,
)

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
    val buffering: Boolean = false,
    val upcoming: List<PrismRadioUpcomingProgram> = emptyList(),
    val channelId: String = "curated-fm",
    val channelNameZhHans: String = "精选综合 FM",
    val channelNameZhHant: String = "精選綜合 FM",
    val channelNameEn: String = "Curated FM",
    val channelTaglineZhHans: String = "随北京时间变换早午晚与深夜氛围",
    val channelTaglineZhHant: String = "隨北京時間變換早午晚與深夜氛圍",
    val channelTaglineEn: String = "Daypart-curated vibes all day long",
    val daypartKey: String? = null,
    val channels: List<PrismRadioChannelUi> = emptyList(),
)

private val RadioBroadcastTimeFormatter: DateTimeFormatter =
    DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT)

internal fun formatRadioBroadcastTime(
    startEpochMs: Long,
    zoneId: ZoneId = ZoneId.systemDefault(),
): String {
    if (startEpochMs <= 0L) return ""
    return runCatching {
        Instant.ofEpochMilli(startEpochMs).atZone(zoneId).format(RadioBroadcastTimeFormatter)
    }.getOrDefault("")
}

internal fun PrismRadioUpcomingProgram.resolvedStartTimeLabel(
    zoneId: ZoneId = ZoneId.systemDefault(),
): String = startTimeLabel.trim().ifEmpty { formatRadioBroadcastTime(startEpochMs, zoneId) }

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

