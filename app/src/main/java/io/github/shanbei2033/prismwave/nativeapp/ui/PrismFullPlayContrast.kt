package io.github.shanbei2033.prismwave.nativeapp.ui

internal const val PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA = .84f
internal const val PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA = .90f
internal const val PRISM_FULL_PLAY_LYRIC_MIN_ALPHA = .82f
internal const val PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR = .88f

internal fun whiteInkContrastRatio(
    coverLuminance: Float,
    blackScrimAlpha: Float,
    foregroundAlpha: Float = 1f,
): Float {
    val background = coverLuminance.coerceIn(0f, 1f) * (1f - blackScrimAlpha.coerceIn(0f, 1f))
    val foreground = background * (1f - foregroundAlpha.coerceIn(0f, 1f)) + foregroundAlpha.coerceIn(0f, 1f)
    return (foreground + .05f) / (background + .05f)
}
