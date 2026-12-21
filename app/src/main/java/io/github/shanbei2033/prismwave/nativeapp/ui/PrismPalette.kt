package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.TweenSpec
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp

internal const val PRISM_THEME_TRANSITION_MS = 360

internal val PrismDarkColorScheme: ColorScheme = darkColorScheme(
    primary = Color(0xFFB8B3FF),
    onPrimary = Color(0xFF201D45),
    primaryContainer = Color(0xFF39395E),
    onPrimaryContainer = Color(0xFFF1EFFF),
    secondary = Color(0xFFC5C4DD),
    onSecondary = Color(0xFF2E2F42),
    secondaryContainer = Color(0xFF31334A),
    onSecondaryContainer = Color(0xFFE3E2FA),
    background = Color(0xFF0E1017),
    onBackground = Color(0xFFF7F7FC),
    surface = Color(0xFF141721),
    onSurface = Color(0xFFF7F7FC),
    surfaceVariant = Color(0xFF1D202A),
    onSurfaceVariant = Color(0xFFBCBDCC),
    surfaceTint = Color.Transparent,
    surfaceContainerLowest = Color(0xFF0B0D14),
    surfaceContainerLow = Color(0xFF12151E),
    surfaceContainer = Color(0xFF161923),
    surfaceContainerHigh = Color(0xFF1D202B),
    surfaceContainerHighest = Color(0xFF252936),
    outline = Color(0xFF494D5E),
    outlineVariant = Color(0xFF343847),
    error = Color(0xFFFFABAA),
    onError = Color(0xFF561216),
)

internal val PrismLightColorScheme: ColorScheme = lightColorScheme(
    primary = Color(0xFF575398),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE5E2FF),
    onPrimaryContainer = Color(0xFF27244C),
    secondary = Color(0xFF5B5D72),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFE0E1F9),
    onSecondaryContainer = Color(0xFF181A2C),
    background = Color(0xFFF8F8FE),
    onBackground = Color(0xFF1C1E29),
    surface = Color.White,
    onSurface = Color(0xFF1C1E29),
    surfaceVariant = Color(0xFFEAEAF5),
    onSurfaceVariant = Color(0xFF595C71),
    surfaceTint = Color.Transparent,
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color(0xFFF4F4FC),
    surfaceContainer = Color(0xFFEEEEF8),
    surfaceContainerHigh = Color(0xFFE7E7F3),
    surfaceContainerHighest = Color(0xFFE0E0EE),
    outline = Color(0xFF777A8E),
    outlineVariant = Color(0xFFD8D9E7),
    error = Color(0xFFAC262C),
    onError = Color.White,
)

internal fun prismThemeTransitionDurationMs(animationsEnabled: Boolean): Int =
    if (animationsEnabled) PRISM_THEME_TRANSITION_MS else 0

internal fun prismThemeColorSpec(animationsEnabled: Boolean): TweenSpec<Color> =
    tween(durationMillis = prismThemeTransitionDurationMs(animationsEnabled), easing = FastOutSlowInEasing)

internal fun lerpPrismColorScheme(start: ColorScheme, stop: ColorScheme, fraction: Float): ColorScheme {
    val t = fraction.coerceIn(0f, 1f)
    if (t <= 0f) return start
    if (t >= 1f) return stop
    return start.copy(
        primary = lerp(start.primary, stop.primary, t),
        onPrimary = lerp(start.onPrimary, stop.onPrimary, t),
        primaryContainer = lerp(start.primaryContainer, stop.primaryContainer, t),
        onPrimaryContainer = lerp(start.onPrimaryContainer, stop.onPrimaryContainer, t),
        inversePrimary = lerp(start.inversePrimary, stop.inversePrimary, t),
        secondary = lerp(start.secondary, stop.secondary, t),
        onSecondary = lerp(start.onSecondary, stop.onSecondary, t),
        secondaryContainer = lerp(start.secondaryContainer, stop.secondaryContainer, t),
        onSecondaryContainer = lerp(start.onSecondaryContainer, stop.onSecondaryContainer, t),
        tertiary = lerp(start.tertiary, stop.tertiary, t),
        onTertiary = lerp(start.onTertiary, stop.onTertiary, t),
        tertiaryContainer = lerp(start.tertiaryContainer, stop.tertiaryContainer, t),
        onTertiaryContainer = lerp(start.onTertiaryContainer, stop.onTertiaryContainer, t),
        background = lerp(start.background, stop.background, t),
        onBackground = lerp(start.onBackground, stop.onBackground, t),
        surface = lerp(start.surface, stop.surface, t),
        onSurface = lerp(start.onSurface, stop.onSurface, t),
        surfaceVariant = lerp(start.surfaceVariant, stop.surfaceVariant, t),
        onSurfaceVariant = lerp(start.onSurfaceVariant, stop.onSurfaceVariant, t),
        surfaceTint = lerp(start.surfaceTint, stop.surfaceTint, t),
        inverseSurface = lerp(start.inverseSurface, stop.inverseSurface, t),
        inverseOnSurface = lerp(start.inverseOnSurface, stop.inverseOnSurface, t),
        error = lerp(start.error, stop.error, t),
        onError = lerp(start.onError, stop.onError, t),
        errorContainer = lerp(start.errorContainer, stop.errorContainer, t),
        onErrorContainer = lerp(start.onErrorContainer, stop.onErrorContainer, t),
        outline = lerp(start.outline, stop.outline, t),
        outlineVariant = lerp(start.outlineVariant, stop.outlineVariant, t),
        scrim = lerp(start.scrim, stop.scrim, t),
        surfaceBright = lerp(start.surfaceBright, stop.surfaceBright, t),
        surfaceDim = lerp(start.surfaceDim, stop.surfaceDim, t),
        surfaceContainer = lerp(start.surfaceContainer, stop.surfaceContainer, t),
        surfaceContainerHigh = lerp(start.surfaceContainerHigh, stop.surfaceContainerHigh, t),
        surfaceContainerHighest = lerp(start.surfaceContainerHighest, stop.surfaceContainerHighest, t),
        surfaceContainerLow = lerp(start.surfaceContainerLow, stop.surfaceContainerLow, t),
        surfaceContainerLowest = lerp(start.surfaceContainerLowest, stop.surfaceContainerLowest, t),
        primaryFixed = lerp(start.primaryFixed, stop.primaryFixed, t),
        primaryFixedDim = lerp(start.primaryFixedDim, stop.primaryFixedDim, t),
        onPrimaryFixed = lerp(start.onPrimaryFixed, stop.onPrimaryFixed, t),
        onPrimaryFixedVariant = lerp(start.onPrimaryFixedVariant, stop.onPrimaryFixedVariant, t),
        secondaryFixed = lerp(start.secondaryFixed, stop.secondaryFixed, t),
        secondaryFixedDim = lerp(start.secondaryFixedDim, stop.secondaryFixedDim, t),
        onSecondaryFixed = lerp(start.onSecondaryFixed, stop.onSecondaryFixed, t),
        onSecondaryFixedVariant = lerp(start.onSecondaryFixedVariant, stop.onSecondaryFixedVariant, t),
        tertiaryFixed = lerp(start.tertiaryFixed, stop.tertiaryFixed, t),
        tertiaryFixedDim = lerp(start.tertiaryFixedDim, stop.tertiaryFixedDim, t),
        onTertiaryFixed = lerp(start.onTertiaryFixed, stop.onTertiaryFixed, t),
        onTertiaryFixedVariant = lerp(start.onTertiaryFixedVariant, stop.onTertiaryFixedVariant, t),
    )
}

/**
 * Silky 360ms FastOutSlowIn theme cross-fade driven by a single float animation that
 * interpolates every Material3 ColorScheme token seamlessly with zero 1-frame snap.
 */
@Composable
internal fun animatedPrismColorScheme(dark: Boolean, animationsEnabled: Boolean): ColorScheme {
    val progress by animateFloatAsState(
        targetValue = if (dark) 1f else 0f,
        animationSpec = tween(
            durationMillis = prismThemeTransitionDurationMs(animationsEnabled),
            easing = FastOutSlowInEasing,
        ),
        label = "prism_theme_progress",
    )
    return remember(progress) {
        lerpPrismColorScheme(PrismLightColorScheme, PrismDarkColorScheme, progress)
    }
}

internal data class PrismSwatch(val hue: Float, val saturation: Float, val lightness: Float)
internal data class PrismPalette(val left: PrismSwatch, val right: PrismSwatch, val lower: PrismSwatch) {
    val colors: List<PrismSwatch> get() = listOf(left, right, lower)
}

/** Retain both photographic neutrals and smaller, genuine cover accents. A single
 * uniform hue is varied only in lightness; no unrelated hue is invented. */
internal fun extractPalette(width: Int, height: Int, argb: IntArray, seed: String): PrismPalette {
    if (width <= 0 || height <= 0 || width.toLong() * height > argb.size) return identityPalette(seed)
    class Bucket {
        var count = 0
        var r = 0
        var g = 0
        var b = 0
        fun average() = toHsl(r / (255f * count), g / (255f * count), b / (255f * count))
    }
    val buckets = mutableMapOf<Int, Bucket>()
    var weight = 0
    for (y in 0 until height step maxOf(1, height / 48)) {
        for (x in 0 until width step maxOf(1, width / 48)) {
            val p = argb[y * width + x]
            if (p ushr 24 < 160) continue
            val r = (p shr 16) and 255
            val g = (p shr 8) and 255
            val b = p and 255
            val tone = toHsl(r / 255f, g / 255f, b / 255f)
            val lightBin = (tone.lightness * 6).toInt().coerceIn(0, 5)
            // A slight color cast should not crowd genuine cover accent bins.
            val hasChroma = maxOf(r, g, b) - minOf(r, g, b) >= 23 && tone.saturation >= .16f
            val colorBin = if (hasChroma) 1 + (wrap(tone.hue + 12f) / 30f).toInt() else 0
            val bucket = buckets.getOrPut(colorBin * 6 + lightBin) { Bucket() }
            bucket.r += r; bucket.g += g; bucket.b += b; bucket.count++
            weight++
        }
    }
    val ranked = buckets.entries.sortedWith(compareByDescending<Map.Entry<Int, Bucket>> { it.value.count }
        .thenBy { it.key })
    val largest = ranked.firstOrNull() ?: return identityPalette(seed)
    val candidates = ranked.filter { it.value.count >= (weight / 30).coerceAtLeast(1) }
        .map { it.key to it.value.average() }
    val base = largest.value.average()
    val accent = candidates.firstOrNull { (key, color) -> key >= 6 && differs(color, base) }?.second
    val secondary = candidates.firstOrNull { (_, color) ->
        differs(color, base) && (accent == null || differs(color, accent))
    }?.second
    fun soften(color: PrismSwatch) = color.copy(
        hue = if (color.saturation < .09f) 0f else color.hue,
        saturation = if (color.saturation < .09f) 0f else color.saturation.coerceAtMost(.83f),
        lightness = color.lightness.coerceIn(.11f, .89f),
    )
    val a = soften(base)
    val lighter = base.lightness < .57f
    val second = accent ?: secondary
    val b = second?.let(::soften) ?: a.copy(lightness = (a.lightness + if (lighter) .15f else -.15f).coerceIn(.11f, .89f))
    val c = if (accent != null && secondary != null) soften(secondary)
        else if (accent != null) a.copy(lightness = (a.lightness + if (lighter) .15f else -.15f).coerceIn(.11f, .89f))
        else if (secondary != null) a.copy(lightness = (a.lightness + if (lighter) .13f else -.13f).coerceIn(.11f, .89f))
        else a.copy(lightness = (a.lightness + if (lighter) .29f else -.29f).coerceIn(.11f, .89f))
    return PrismPalette(a, b, c)
}

internal fun identityPalette(seed: String): PrismPalette {
    val h = ((seed.hashCode().toUInt() % 360u).toInt()).toFloat()
    return PrismPalette(PrismSwatch(wrap(h-14f),.53f,.38f),PrismSwatch(wrap(h+26f),.59f,.56f),PrismSwatch(wrap(h-46f),.44f,.44f))
}

private fun differs(color: PrismSwatch, other: PrismSwatch): Boolean {
    val hue = kotlin.math.abs(other.hue - color.hue).let { minOf(it, 360f - it) }
    return kotlin.math.abs(other.lightness - color.lightness) >= .16f ||
        kotlin.math.abs(other.saturation - color.saturation) >= .15f ||
        (minOf(other.saturation, color.saturation) >= .16f && hue >= 24f)
}
private fun wrap(value: Float)=(value+360f)%360f
private fun toHsl(r: Float,g: Float,b: Float): PrismSwatch {
    val max=maxOf(r,g,b);val min=minOf(r,g,b);val delta=max-min
    val l=(max+min)*.5f
    if(delta<.0001f)return PrismSwatch(0f,0f,l)
    val h=when(max){r->(g-b)/delta;g->2f+(b-r)/delta;else->4f+(r-g)/delta}*60f
    return PrismSwatch(wrap(h),delta/(1f-kotlin.math.abs(2f*l-1f)).coerceAtLeast(.0001f),l)
}

