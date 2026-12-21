package io.github.shanbei2033.prismwave.nativeapp.ui

internal data class ArtworkFrame(val left: Float, val top: Float, val width: Float, val height: Float)

internal fun prismUnitLerp(start: Float, end: Float, fraction: Float): Float =
    start + (end - start) * fraction.coerceIn(0f, 1f)

internal fun prismArtworkFrame(start: ArtworkFrame, dock: ArtworkFrame, fraction: Float): ArtworkFrame =
    ArtworkFrame(
        prismUnitLerp(start.left, dock.left, fraction),
        prismUnitLerp(start.top, dock.top, fraction),
        prismUnitLerp(start.width, dock.width, fraction),
        prismUnitLerp(start.height, dock.height, fraction),
    )

internal fun prismPullProgress(pull: Float, height: Float): Float =
    (pull / height.coerceAtLeast(1f)).coerceIn(0f, 1f)

internal fun prismShouldDismiss(distance: Float, threshold: Float, velocity: Float, fling: Float): Boolean =
    distance >= threshold || (distance >= threshold * .32f && velocity >= fling)

/**
 * Determines the directional glide for FullPlay track-switch motion:
 * `+1` = forward (skip next, incoming slides from right -> left),
 * `-1` = backward (skip previous, incoming slides from left -> right),
 * `0` = neutral / initial presentation.
 */
internal fun prismTrackSwitchDirection(
    previousTrackId: String?,
    currentTrackId: String,
    queueIds: List<String>,
    explicitHint: Int = 0,
): Int {
    if (previousTrackId == null || previousTrackId == currentTrackId) return 0
    if (explicitHint > 0) return 1
    if (explicitHint < 0) return -1
    val prevIdx = queueIds.indexOf(previousTrackId)
    val currIdx = queueIds.indexOf(currentTrackId)
    if (prevIdx >= 0 && currIdx >= 0 && prevIdx != currIdx) {
        if (queueIds.size >= 3) {
            if (prevIdx == queueIds.lastIndex && currIdx == 0) return 1
            if (prevIdx == 0 && currIdx == queueIds.lastIndex) return -1
        }
        return if (currIdx > prevIdx) 1 else -1
    }
    return 1
}

/**
 * Returns the distinct neighbor queue indices (next first, then previous) to pre-warm
 * FullPlay cover bitmaps & ambient palettes for zero-flash Next/Prev track switching,
 * including wrap-around neighbors when [wrapAround] (e.g. REPEAT_ALL) is active.
 */
internal fun prismNeighborTrackIndices(
    currentIndex: Int,
    queueSize: Int,
    wrapAround: Boolean,
): List<Int> {
    if (queueSize <= 1 || currentIndex !in 0 until queueSize) return emptyList()
    val nextIdx = when {
        currentIndex + 1 < queueSize -> currentIndex + 1
        wrapAround -> 0
        else -> null
    }
    val prevIdx = when {
        currentIndex - 1 >= 0 -> currentIndex - 1
        wrapAround -> queueSize - 1
        else -> null
    }
    return listOfNotNull(nextIdx, prevIdx).filter { it != currentIndex }.distinct()
}
