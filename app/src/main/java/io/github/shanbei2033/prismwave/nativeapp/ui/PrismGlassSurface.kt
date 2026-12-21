package io.github.shanbei2033.prismwave.nativeapp.ui

import android.os.Build
import android.animation.ValueAnimator
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.View
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import com.kyant.backdrop.backdrops.LayerBackdrop
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens
import com.kyant.backdrop.effects.vibrancy
import com.kyant.backdrop.highlight.Highlight
import com.kyant.backdrop.shadow.Shadow

enum class PrismGlassKind { Player, Navigation }

internal enum class PrismGlassRenderer { Off, CompatibilityVersion, CompatibilitySoftware, CompatibilityReducedMotion, Refracting }

internal fun prismGlassRenderer(enabled: Boolean, sdk: Int, hardwareAccelerated: Boolean, reducedMotion: Boolean): PrismGlassRenderer = when {
    !enabled -> PrismGlassRenderer.Off
    sdk < 33 -> PrismGlassRenderer.CompatibilityVersion
    !hardwareAccelerated -> PrismGlassRenderer.CompatibilitySoftware
    reducedMotion -> PrismGlassRenderer.CompatibilityReducedMotion
    else -> PrismGlassRenderer.Refracting
}

internal fun enablesPrismGlass(enabled: Boolean, sdk: Int, hardwareAccelerated: Boolean): Boolean =
    prismGlassRenderer(enabled, sdk, hardwareAccelerated, reducedMotion = false) == PrismGlassRenderer.Refracting

internal data class PrismGlassScene(val renderer: PrismGlassRenderer, val backdrop: LayerBackdrop?)

/**
 * Remember one shared scene recorder. Attach [capturePrismGlassBackdrop] to the scene-only
 * sibling, then render glass overlays later in the same Box. Never capture an ancestor that
 * includes the glass overlays: the backdrop must not record its own consumers.
 */
@Composable
internal fun rememberPrismGlassScene(enabled: Boolean): PrismGlassScene {
    val view = LocalView.current
    var hardware by remember(view) { mutableStateOf(view.isHardwareAccelerated) }
    var animationsEnabled by remember(view) { mutableStateOf(ValueAnimator.areAnimatorsEnabled()) }
    DisposableEffect(view) {
        val listener = object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) { hardware = v.isHardwareAccelerated }
            override fun onViewDetachedFromWindow(v: View) { hardware = false }
        }
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) {
                animationsEnabled = ValueAnimator.areAnimatorsEnabled()
            }
        }
        val resolver = view.context.contentResolver
        val observesPolicy = runCatching {
            resolver.registerContentObserver(Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE), false, observer)
        }.isSuccess
        view.addOnAttachStateChangeListener(listener)
        hardware = view.isHardwareAccelerated
        animationsEnabled = ValueAnimator.areAnimatorsEnabled()
        onDispose {
            view.removeOnAttachStateChangeListener(listener)
            if (observesPolicy) resolver.unregisterContentObserver(observer)
        }
    }
    val renderer = prismGlassRenderer(
        enabled = enabled,
        sdk = Build.VERSION.SDK_INT,
        hardwareAccelerated = hardware,
        reducedMotion = !animationsEnabled,
    )
    val backdrop = if (renderer == PrismGlassRenderer.Refracting) rememberLayerBackdrop() else null
    return PrismGlassScene(renderer, backdrop)
}

fun Modifier.capturePrismGlassBackdrop(backdrop: LayerBackdrop?): Modifier =
    if (backdrop == null) this else layerBackdrop(backdrop)

internal fun prismGlassTint(dark: Boolean, kind: PrismGlassKind, reduced: Boolean, refracted: Boolean = false): Color {
    val alpha = when {
        reduced -> 0.97f
        refracted && dark && kind == PrismGlassKind.Navigation -> 0.78f
        refracted && dark -> 0.74f
        refracted && kind == PrismGlassKind.Navigation -> 0.89f
        refracted -> 0.86f
        dark && kind == PrismGlassKind.Navigation -> 0.86f
        dark -> 0.81f
        kind == PrismGlassKind.Navigation -> 0.95f
        else -> 0.93f
    }
    return (if (dark) Color.Black else Color.White).copy(alpha = alpha)
}

/**
 * Draw only the dock-sized capsule through Backdrop on API 33+ hardware. Android 10–12, software
 * rendering, and reduce-effects paths get a real translucent scrim, not a pretend refraction.
 * Layout, insets, and transport semantics belong to [content] and are kept on both paths.
 */
@Composable
fun PrismGlassSurface(
    backdrop: LayerBackdrop?,
    dark: Boolean,
    modifier: Modifier = Modifier,
    shape: Shape = RoundedCornerShape(28.dp),
    kind: PrismGlassKind = PrismGlassKind.Player,
    reducedTransparency: Boolean = false,
    preferenceEnabled: Boolean = true,
    content: @Composable BoxScope.() -> Unit,
) {
    val animationsEnabled = rememberSystemAnimationsEnabled()
    val colorSpec = prismThemeColorSpec(animationsEnabled)
    val floatSpec = tween<Float>(prismThemeTransitionDurationMs(animationsEnabled), easing = FastOutSlowInEasing)
    val canRefract = preferenceEnabled && backdrop != null && !reducedTransparency && shape is CornerBasedShape
    val rawTint = prismGlassTint(dark, kind, reducedTransparency, refracted = canRefract)
    val tint by animateColorAsState(rawTint, colorSpec, label = "glass_tint")
    val plainBackground by animateColorAsState(
        if (dark) Color(0xFF171922) else Color(0xFFF8F8FE),
        colorSpec,
        label = "glass_plain_bg",
    )
    val shoulderAlpha = if (dark) 0.39f else 0.43f
    val shoulderTint by animateColorAsState(rawTint.copy(alpha = shoulderAlpha), colorSpec, label = "glass_shoulder")
    val opticalTint = remember(tint, shoulderTint) {
        // Reveal clear refracted shoulders, but keep the central strip under labels/buttons readable.
        Brush.verticalGradient(0f to shoulderTint, .13f to tint, .87f to tint, 1f to shoulderTint)
    }
    val highlightAlpha by animateFloatAsState(if (dark) 0.66f else 0.82f, floatSpec, label = "glass_highlight_alpha")
    val shadowAlpha by animateFloatAsState(if (dark) 0.30f else 0.13f, floatSpec, label = "glass_shadow_alpha")
    val bottomSheenAlpha by animateFloatAsState(if (dark) 0.055f else 0.04f, floatSpec, label = "glass_bottom_sheen")
    val topSheen by animateColorAsState(
        Color.White.copy(alpha = if (dark) 0.09f else 0.40f),
        colorSpec,
        label = "glass_top_sheen",
    )
    val borderShoulder by animateColorAsState(
        if (dark) Color.White.copy(alpha = 0.18f) else Color.White.copy(alpha = 0.85f),
        colorSpec,
        label = "glass_border_shoulder",
    )
    val borderLower by animateColorAsState(
        if (dark) Color.White.copy(alpha = 0.045f) else Color.Black.copy(alpha = 0.095f),
        colorSpec,
        label = "glass_border_lower",
    )
    val material = when {
        !preferenceEnabled -> Modifier
            .shadow(4.dp, shape, clip = false)
            .clip(shape)
            .background(plainBackground)
        backdrop != null && !reducedTransparency && shape is CornerBasedShape -> Modifier.drawBackdrop(
            backdrop = backdrop,
            shape = { shape },
            effects = {
                // Upstream observes effects on node attachment, before the first measured draw.
                if (size != Size.Unspecified && size.width > 0f && size.height > 0f) {
                    vibrancy()
                    blur(if (kind == PrismGlassKind.Player) 9.dp.toPx() else 7.dp.toPx())
                    lens(
                        refractionHeight = if (kind == PrismGlassKind.Player) 12.dp.toPx() else 10.dp.toPx(),
                        refractionAmount = if (kind == PrismGlassKind.Player) 21.dp.toPx() else 16.dp.toPx(),
                    )
                }
            },
            highlight = {
                Highlight(width = 1.dp, alpha = highlightAlpha)
            },
            shadow = {
                Shadow(radius = 14.dp, color = Color.Black.copy(alpha = shadowAlpha))
            },
            onDrawSurface = { drawRect(opticalTint) },
        )
        else -> {
            Modifier
                .shadow(if (kind == PrismGlassKind.Player) 7.dp else 4.dp, shape, clip = false)
                .clip(shape)
                .background(tint)
                .background(Brush.verticalGradient(listOf(
                    topSheen,
                    Color.Transparent,
                    Color.Black.copy(alpha = bottomSheenAlpha),
                )))
                .border(0.65.dp, Brush.verticalGradient(listOf(borderShoulder, borderLower)), shape)
        }
    }
    Box(modifier.then(material), content = content)
}
