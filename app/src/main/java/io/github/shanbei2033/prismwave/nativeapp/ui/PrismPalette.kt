package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.TweenSpec
import androidx.compose.animation.core.tween
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.Color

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

/**
 * Silky 360ms FastOutSlowIn theme cross-fade across all Material3 surface, backdrop,
 * primary, foreground, container, and outline tokens so Light <-> Dark <-> System switches
 * glide seamlessly with zero 1-frame snap. Respects system Reduce Animations.
 */
@Composable
internal fun animatedPrismColorScheme(dark: Boolean, animationsEnabled: Boolean): ColorScheme {
    val target = if (dark) PrismDarkColorScheme else PrismLightColorScheme
    val spec = prismThemeColorSpec(animationsEnabled)
    val primary by animateColorAsState(target.primary, spec, label = "theme_primary")
    val onPrimary by animateColorAsState(target.onPrimary, spec, label = "theme_onPrimary")
    val primaryContainer by animateColorAsState(target.primaryContainer, spec, label = "theme_primaryContainer")
    val onPrimaryContainer by animateColorAsState(target.onPrimaryContainer, spec, label = "theme_onPrimaryContainer")
    val secondary by animateColorAsState(target.secondary, spec, label = "theme_secondary")
    val onSecondary by animateColorAsState(target.onSecondary, spec, label = "theme_onSecondary")
    val secondaryContainer by animateColorAsState(target.secondaryContainer, spec, label = "theme_secondaryContainer")
    val onSecondaryContainer by animateColorAsState(target.onSecondaryContainer, spec, label = "theme_onSecondaryContainer")
    val background by animateColorAsState(target.background, spec, label = "theme_background")
    val onBackground by animateColorAsState(target.onBackground, spec, label = "theme_onBackground")
    val surface by animateColorAsState(target.surface, spec, label = "theme_surface")
    val onSurface by animateColorAsState(target.onSurface, spec, label = "theme_onSurface")
    val surfaceVariant by animateColorAsState(target.surfaceVariant, spec, label = "theme_surfaceVariant")
    val onSurfaceVariant by animateColorAsState(target.onSurfaceVariant, spec, label = "theme_onSurfaceVariant")
    val surfaceContainerLowest by animateColorAsState(target.surfaceContainerLowest, spec, label = "theme_surfaceLowest")
    val surfaceContainerLow by animateColorAsState(target.surfaceContainerLow, spec, label = "theme_surfaceLow")
    val surfaceContainer by animateColorAsState(target.surfaceContainer, spec, label = "theme_surfaceContainer")
    val surfaceContainerHigh by animateColorAsState(target.surfaceContainerHigh, spec, label = "theme_surfaceHigh")
    val surfaceContainerHighest by animateColorAsState(target.surfaceContainerHighest, spec, label = "theme_surfaceHighest")
    val outline by animateColorAsState(target.outline, spec, label = "theme_outline")
    val outlineVariant by animateColorAsState(target.outlineVariant, spec, label = "theme_outlineVariant")
    val error by animateColorAsState(target.error, spec, label = "theme_error")
    val onError by animateColorAsState(target.onError, spec, label = "theme_onError")

    return target.copy(
        primary = primary,
        onPrimary = onPrimary,
        primaryContainer = primaryContainer,
        onPrimaryContainer = onPrimaryContainer,
        secondary = secondary,
        onSecondary = onSecondary,
        secondaryContainer = secondaryContainer,
        onSecondaryContainer = onSecondaryContainer,
        background = background,
        onBackground = onBackground,
        surface = surface,
        onSurface = onSurface,
        surfaceVariant = surfaceVariant,
        onSurfaceVariant = onSurfaceVariant,
        surfaceContainerLowest = surfaceContainerLowest,
        surfaceContainerLow = surfaceContainerLow,
        surfaceContainer = surfaceContainer,
        surfaceContainerHigh = surfaceContainerHigh,
        surfaceContainerHighest = surfaceContainerHighest,
        outline = outline,
        outlineVariant = outlineVariant,
        error = error,
        onError = onError,
    )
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

