package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.runtime.Immutable

/**
 * Isolated high-frequency playback & radio clock snapshot so 400 ms Media3 ticks and
 * 1 s HITS radio ticks only invalidate the tiny seek-bar / lyric-clock / radio-progress
 * leaves rather than recomposing Home, Artists, Library, Playlists, Dock, or FullPlay Cover.
 */
@Immutable
internal data class PrismPlaybackClock(
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val canSeek: Boolean = false,
    val playing: Boolean = false,
    val buffering: Boolean = false,
    val lyricOffsetMs: Long = 0L,
    val radioActive: Boolean = false,
    val radioElapsedMs: Long = 0L,
    val radioDurationMs: Long = 0L,
) {
    companion object {
        fun from(state: PrismUiState): PrismPlaybackClock = PrismPlaybackClock(
            positionMs = state.positionMs,
            durationMs = state.durationMs,
            canSeek = state.canSeek,
            playing = state.playing,
            buffering = state.buffering,
            lyricOffsetMs = state.lyricOffsetMs,
            radioActive = state.radio.active,
            radioElapsedMs = state.radio.elapsedMs,
            radioDurationMs = state.radio.durationMs,
        )
    }
}

/**
 * Strips ticking clock fields from [PrismUiState] for non-clock composables.
 * Because [PrismUiState] is [Immutable], Compose skips every screen, Dock, and
 * FullPlay Cover/Queue whenever only playback position or radio elapsed ticks.
 */
internal fun stripClockForStaticState(state: PrismUiState): PrismUiState {
    if (state.positionMs == 0L && state.durationMs == 0L && state.radio.elapsedMs == 0L) {
        return state
    }
    return state.copy(
        positionMs = 0L,
        durationMs = 0L,
        radio = if (state.radio.elapsedMs == 0L) state.radio else state.radio.copy(elapsedMs = 0L),
    )
}
