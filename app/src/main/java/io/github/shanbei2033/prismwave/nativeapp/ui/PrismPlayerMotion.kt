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
