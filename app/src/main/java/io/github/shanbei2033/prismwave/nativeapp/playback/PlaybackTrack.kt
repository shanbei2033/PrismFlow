package io.github.shanbei2033.prismwave.nativeapp.playback

import android.net.Uri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player

data class PlaybackTrack(
    val id: String,
    val title: String,
    val artist: String,
    val album: String,
    val uri: String,
    val artworkUri: String? = null,
    val durationMs: Long = 0L
)

enum class PlaybackRepeatMode { OFF, ONE, ALL }

data class PlaybackUiState(
    val queue: List<PlaybackTrack> = emptyList(),
    val currentIndex: Int = -1,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val isPlaying: Boolean = false,
    val shuffleEnabled: Boolean = false,
    val repeatMode: PlaybackRepeatMode = PlaybackRepeatMode.OFF,
    val loading: Boolean = false,
    val error: String? = null,
    val connected: Boolean = false,
    val canSeek: Boolean = false,
    val canSkipPrevious: Boolean = false,
    val canSkipNext: Boolean = false
) {
    val currentTrack: PlaybackTrack? get() = queue.getOrNull(currentIndex)
    val mode: PlaybackMode
        get() = PlaybackMode.fromFlags(when (repeatMode) {
            PlaybackRepeatMode.OFF -> Player.REPEAT_MODE_OFF
            PlaybackRepeatMode.ONE -> Player.REPEAT_MODE_ONE
            PlaybackRepeatMode.ALL -> Player.REPEAT_MODE_ALL
        }, shuffleEnabled)
}

private const val DurationMetadataKey = "io.github.shanbei2033.prismwave.nativeapp.duration_ms"

internal fun isSupportedMediaUri(uri: Uri): Boolean = when (uri.scheme) {
    "content" -> !uri.authority.isNullOrBlank()
    "https" -> !uri.host.isNullOrBlank() && uri.userInfo == null
    else -> false
}

internal fun PlaybackTrack.toMediaItem(): MediaItem {
    val metadata = MediaMetadata.Builder()
        .setTitle(title)
        .setArtist(artist)
        .setAlbumTitle(album)
        .setExtras(Bundle().apply { putLong(DurationMetadataKey, durationMs.coerceAtLeast(0L)) })
        .apply {
            artworkUri?.let(Uri::parse)?.takeIf(::isSupportedMediaUri)?.let { setArtworkUri(it) }
        }
        .build()
    return MediaItem.Builder().setMediaId(id).setUri(uri).setMediaMetadata(metadata).build()
}

internal fun MediaItem.toPlaybackTrack(known: PlaybackTrack? = null): PlaybackTrack {
    val metadata = mediaMetadata
    val extras = metadata.extras
    val duration = if (extras != null && extras.containsKey(DurationMetadataKey)) {
        extras.getLong(DurationMetadataKey)
    } else known?.durationMs ?: 0L
    return PlaybackTrack(
        id = mediaId,
        title = metadata.title?.toString() ?: known?.title.orEmpty(),
        artist = metadata.artist?.toString() ?: known?.artist.orEmpty(),
        album = metadata.albumTitle?.toString() ?: known?.album.orEmpty(),
        uri = localConfiguration?.uri?.toString() ?: known?.uri.orEmpty(),
        artworkUri = metadata.artworkUri?.toString() ?: known?.artworkUri,
        durationMs = duration.coerceAtLeast(0L)
    )
}
