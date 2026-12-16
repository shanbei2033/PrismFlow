package io.github.shanbei2033.prismwave.nativeapp.playback

import android.os.Bundle
import androidx.media3.common.Player
import androidx.media3.session.SessionCommand

internal object PlaybackSessionUiCommands {
    val cycleMode = SessionCommand("io.github.shanbei2033.prismwave.nativeapp.CYCLE_PLAYBACK_MODE", Bundle.EMPTY)
}

/** Only called from the session's application looper. Neither setter changes the selected song. */
internal fun Player.applyPlaybackMode(mode: PlaybackMode) {
    if (repeatMode != mode.repeatValue) repeatMode = mode.repeatValue
    if (shuffleModeEnabled != mode.shuffle) shuffleModeEnabled = mode.shuffle
}
