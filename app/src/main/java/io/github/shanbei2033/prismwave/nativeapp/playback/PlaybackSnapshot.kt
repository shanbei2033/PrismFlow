package io.github.shanbei2033.prismwave.nativeapp.playback

private const val MaximumRememberedTracks = 250

internal data class PlaybackSnapshot(
    val tracks: List<PlaybackTrack>,
    val index: Int,
    val positionMs: Long,
    val shuffle: Boolean,
    val repeatMode: Int
)

internal fun snapshotLocalQueue(
    queue: List<PlaybackTrack>,
    currentIndex: Int,
    positionMs: Long,
    shuffle: Boolean,
    repeatMode: Int
): PlaybackSnapshot {
    val locals = queue.withIndex().filter { (_, track) -> track.uri.startsWith("content://") }
    val focusedLocalIndex = locals.indexOfFirst { it.index == currentIndex }
    val offset = if (focusedLocalIndex >= MaximumRememberedTracks) {
        (focusedLocalIndex - MaximumRememberedTracks / 2)
            .coerceAtMost((locals.size - MaximumRememberedTracks).coerceAtLeast(0))
    } else 0
    val tracks = locals.drop(offset).take(MaximumRememberedTracks).map { (_, track) ->
        // Online artwork can also contain a signed URL; never write one into the resume snapshot.
        track.copy(artworkUri = track.artworkUri?.takeIf { it.startsWith("content://") })
    }
    return PlaybackSnapshot(
        tracks = tracks,
        index = (focusedLocalIndex - offset).coerceAtLeast(0),
        positionMs = if (focusedLocalIndex >= 0) positionMs.coerceAtLeast(0L) else 0L,
        shuffle = shuffle,
        repeatMode = repeatMode
    )
}
