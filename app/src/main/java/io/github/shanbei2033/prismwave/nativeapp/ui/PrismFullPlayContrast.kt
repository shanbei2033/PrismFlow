package io.github.shanbei2033.prismwave.nativeapp.ui

import kotlin.math.pow
import kotlin.math.sqrt

internal const val PRISM_FULL_PLAY_CONTROL_SCRIM_ALPHA = .48f
internal const val PRISM_FULL_PLAY_LYRICS_SCRIM_ALPHA = 0f
internal const val PRISM_FULL_PLAY_QUEUE_SCRIM_ALPHA = 0f
internal const val PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA = 1f
internal const val PRISM_FULL_PLAY_LYRIC_UNSUNG_ALPHA = .42f
internal const val PRISM_FULL_PLAY_LYRIC_BROWSING_ALPHA = .68f
internal const val PRISM_FULL_PLAY_LYRIC_DISTANCE_1_ALPHA = .44f
internal const val PRISM_FULL_PLAY_LYRIC_DISTANCE_2_ALPHA = .35f
internal const val PRISM_FULL_PLAY_LYRIC_MIN_ALPHA = .27f
internal const val PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR = .80f

internal fun prismSmoothstep(edge0: Float, edge1: Float, value: Float): Float {
    if (edge1 <= edge0) return if (value >= edge1) 1f else 0f
    val t = ((value - edge0) / (edge1 - edge0)).coerceIn(0f, 1f)
    return t * t * (3f - 2f * t)
}

/** Adaptive pale-cover brightness factor in [0, 1] derived from cover swatch luminance. */
internal fun prismCoverBrightFactor(coverLuminance: Float): Float =
    prismSmoothstep(.28f, .78f, coverLuminance.coerceIn(0f, 1f))

/**
 * Smooth C1-continuous velvet luminance multiplier for an effective pixel luminance [pixelLuminance]
 * under a cover with [brightFactor] in [0, 1].
 * Preserves rich dark/vibrant covers while smoothly capping pale/white covers across the full canvas
 * so white typography maintains >= 5.5:1 WCAG contrast without a flat dark page scrim.
 */
internal fun prismOrganicVelvetScale(pixelLuminance: Float, brightFactor: Float): Float {
    val luma = pixelLuminance.coerceIn(0f, 1f)
    val bright = brightFactor.coerceIn(0f, 1f)
    val coverVelvet = 1f - (.10f + bright * .20f)
    val ceiling = .405f - bright * .035f
    val kneeStart = .20f
    val base = luma * coverVelvet
    if (base <= kneeStart || luma <= 1e-4f) return coverVelvet
    val headroom = (ceiling - kneeStart).coerceAtLeast(.05f)
    val excess = base - kneeStart
    val compressed = kneeStart + headroom * (excess / (excess + headroom))
    return (compressed / luma).coerceIn(0f, 1f)
}

/** Exact sRGB channel [0, 1] to WCAG relative linear luminance component. */
internal fun prismSrgbChannelToLinear(channel: Float): Float {
    val c = channel.coerceIn(0f, 1f)
    return if (c <= 0.04045f) c / 12.92f else ((c + 0.055f) / 1.055f).pow(2.4f)
}

/** Exact WCAG relative linear luminance of an ARGB pixel. */
internal fun prismPixelWcagLuminance(argb: Int): Float {
    val r = prismSrgbChannelToLinear(((argb ushr 16) and 255) / 255f)
    val g = prismSrgbChannelToLinear(((argb ushr 8) and 255) / 255f)
    val b = prismSrgbChannelToLinear((argb and 255) / 255f)
    return .2126f * r + .7152f * g + .0722f * b
}

/**
 * Upper-bound WCAG linear ambient luminance emitted by [PrismOrganicFieldRaster] after adaptive
 * velvet luminance compression across the full canvas (including the un-scrimmed center band).
 */
internal fun prismOrganicCompressedLuminance(coverLuminance: Float): Float {
    val safeLinear = coverLuminance.coerceIn(0f, 1f)
    val effectiveLuma = sqrt(safeLinear)
    val brightFactor = prismCoverBrightFactor(effectiveLuma)
    val velvetScale = prismOrganicVelvetScale(effectiveLuma, brightFactor)
    val shimmerMax = .006f * (1f - brightFactor * .65f)
    val outEffective = (effectiveLuma * velvetScale * 1.01f + shimmerMax).coerceIn(0f, 1f)
    return (outEffective * outEffective).coerceIn(0f, 1f)
}

/** GlowMusic-style pure-white lyric opacity progression by line distance from the active line. */
internal fun prismLyricLineAlpha(
    distance: Int,
    emphasize: Boolean,
    browsing: Boolean,
): Float = when {
    emphasize -> PRISM_FULL_PLAY_LYRIC_ACTIVE_ALPHA
    browsing -> PRISM_FULL_PLAY_LYRIC_BROWSING_ALPHA
    distance <= 1 -> PRISM_FULL_PLAY_LYRIC_DISTANCE_1_ALPHA
    distance == 2 -> PRISM_FULL_PLAY_LYRIC_DISTANCE_2_ALPHA
    else -> PRISM_FULL_PLAY_LYRIC_MIN_ALPHA
}

/** GlowMusic-style progressive optical depth-of-field blur radius (dp) for API 31+. */
internal fun prismLyricDofBlurDp(
    distance: Int,
    emphasize: Boolean,
    browsing: Boolean,
): Float = when {
    emphasize || browsing -> 0f
    distance <= 1 -> 1.8f
    distance == 2 -> 2.7f
    else -> 3.5f
}

/** Pure-white translation opacity scaled proportionally to its parent lyric line. */
internal fun prismLyricTranslationAlpha(lineAlpha: Float): Float =
    (lineAlpha.coerceIn(0f, 1f) * PRISM_FULL_PLAY_TRANSLATION_ALPHA_FACTOR).coerceIn(0f, 1f)

internal fun whiteInkContrastRatio(
    coverLuminance: Float,
    blackScrimAlpha: Float,
    foregroundAlpha: Float = 1f,
): Float {
    val background = coverLuminance.coerceIn(0f, 1f) * (1f - blackScrimAlpha.coerceIn(0f, 1f))
    val foreground = background * (1f - foregroundAlpha.coerceIn(0f, 1f)) + foregroundAlpha.coerceIn(0f, 1f)
    return (foreground + .05f) / (background + .05f)
}
