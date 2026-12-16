package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.media3.common.Player

/** Logical modes. Shuffle uses Media3's stable randomized timeline with wrapping, like Desktop. */
enum class PlaybackMode(internal val repeatValue: Int, internal val shuffle: Boolean) {
    SEQUENTIAL(Player.REPEAT_MODE_OFF, false),
    REPEAT_ALL(Player.REPEAT_MODE_ALL, false),
    REPEAT_ONE(Player.REPEAT_MODE_ONE, false),
    SHUFFLE(Player.REPEAT_MODE_ALL, true);

    internal fun next(): PlaybackMode = when (this) {
        SEQUENTIAL -> REPEAT_ALL
        REPEAT_ALL -> REPEAT_ONE
        REPEAT_ONE -> SHUFFLE
        SHUFFLE -> SEQUENTIAL
    }

    internal companion object {
        /** Older Android builds stored independent flags. Keep audible shuffle intent on migration. */
        fun fromFlags(repeat: Int, shuffle: Boolean): PlaybackMode = when {
            shuffle -> SHUFFLE
            repeat == Player.REPEAT_MODE_ALL -> REPEAT_ALL
            repeat == Player.REPEAT_MODE_ONE -> REPEAT_ONE
            else -> SEQUENTIAL
        }
    }
}

/** Stable source-row identity is distinct from the reusable catalog/MediaItem identity. */
data class PlaybackContextEntry(val entryId: String, val trackId: String)

internal data class ContextPlaybackQueue(val tracks: List<PlaybackTrack>, val startIndex: Int)

/** Convenience for sources (the local catalog and saved playlists) whose track IDs are unique. */
internal fun contextPlaybackQueue(
    orderedTrackIds: List<String>,
    selectedId: String,
    resolveTrack: (String) -> PlaybackTrack?,
    isPlayable: (PlaybackTrack) -> Boolean
): ContextPlaybackQueue? = contextPlaybackEntries(
    orderedTrackIds.map { PlaybackContextEntry(it, it) }, selectedId, resolveTrack, isPlayable
)

/** Scope/order come from the clicked screen, not the previous timeline or a global catalog sort. */
internal fun contextPlaybackEntries(
    orderedEntries: List<PlaybackContextEntry>,
    selectedEntryId: String,
    resolveTrack: (String) -> PlaybackTrack?,
    isPlayable: (PlaybackTrack) -> Boolean
): ContextPlaybackQueue? {
    if (selectedEntryId.isBlank() || orderedEntries.none { it.entryId == selectedEntryId }) return null
    val seen = HashSet<String>()
    val playable = ArrayList<PlaybackTrack>()
    var selectedIndex = -1
    for ((entryId, trackId) in orderedEntries) {
        if (entryId.isBlank() || !seen.add(entryId)) continue
        val track = if (trackId.isBlank()) null else resolveTrack(trackId)?.takeIf { it.id == trackId && isPlayable(it) }
        // Never silently play a neighbor if the selected source became unavailable.
        if (track == null && entryId == selectedEntryId) return null
        if (track == null) continue
        if (entryId == selectedEntryId) selectedIndex = playable.size
        playable.add(track)
    }
    return ContextPlaybackQueue(playable, selectedIndex).takeIf { selectedIndex >= 0 }
}

/** Media3 handles repeat/shuffle ordering; no second list or manual arithmetic. */
internal fun distinctQueueNeighbor(currentIndex: Int, candidateIndex: Int, size: Int): Int? =
    candidateIndex.takeIf { currentIndex in 0 until size && candidateIndex in 0 until size && candidateIndex != currentIndex }
