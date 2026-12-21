package io.github.shanbei2033.prismwave.nativeapp.ui

internal const val PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA = .48f
internal const val PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA = .44f
internal const val PRISM_FULL_PLAY_QUEUE_SCRIM_ALPHA = .32f
internal const val PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA = 1f
internal const val PRISM_FULL_PLAY_LYRIC_MIN_ALPHA = .46f
internal const val PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR = .82f

/** Upper-bound ambient luminance emitted by PrismOrganicFieldRaster after highlight compression. */
internal fun prismOrganicCompressedLuminance(coverLuminance: Float): Float {
    val safe = coverLuminance.coerceIn(0f, 1f)
    val compression = .88f / (1f + kotlin.math.max(0f, safe - .38f) * 2.05f)
    return (safe * compression * compression).coerceIn(0f, 1f)
}

internal fun whiteInkContrastRatio(
    coverLuminance: Float,
    blackScrimAlpha: Float,
    foregroundAlpha: Float = 1f,
): Float {
    val background = coverLuminance.coerceIn(0f, 1f) * (1f - blackScrimAlpha.coerceIn(0f, 1f))
    val foreground = background * (1f - foregroundAlpha.coerceIn(0f, 1f)) + foregroundAlpha.coerceIn(0f, 1f)
    return (foreground + .05f) / (background + .05f)
}
