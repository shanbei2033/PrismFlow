package io.github.shanbei2033.prismwave.nativeapp.ui

import android.os.Build
import android.view.View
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
import com.kyant.backdrop.highlight.Highlight
import com.kyant.backdrop.shadow.Shadow

enum class PrismGlassKind { Player, Navigation }

internal fun enablesPrismGlass(enabled: Boolean, sdk: Int, hardwareAccelerated: Boolean): Boolean =
    enabled && hardwareAccelerated && sdk >= 33

/**
 * Remember one shared scene recorder. Attach [capturePrismGlassBackdrop] to the scene-only
 * sibling, then render glass overlays later in the same Box. Never capture an ancestor that
 * includes the glass overlays: the backdrop must not record its own consumers.
 */
@Composable
fun rememberPrismGlassBackdrop(enabled: Boolean = true): LayerBackdrop? {
    if (!enabled || Build.VERSION.SDK_INT < 33) return null

    val view = LocalView.current
    var hardware by remember(view) { mutableStateOf(view.isHardwareAccelerated) }
    DisposableEffect(view) {
        val listener = object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) { hardware = v.isHardwareAccelerated }
            override fun onViewDetachedFromWindow(v: View) { hardware = false }
        }
        view.addOnAttachStateChangeListener(listener)
        hardware = view.isHardwareAccelerated
        onDispose { view.removeOnAttachStateChangeListener(listener) }
    }
    return if (enablesPrismGlass(enabled, Build.VERSION.SDK_INT, hardware)) {
        rememberLayerBackdrop()
    } else {
        null
    }
}

fun Modifier.capturePrismGlassBackdrop(backdrop: LayerBackdrop?): Modifier =
    if (backdrop == null) this else layerBackdrop(backdrop)

internal fun prismGlassTint(dark: Boolean, kind: PrismGlassKind, reduced: Boolean): Color {
    val alpha = when {
        reduced -> 0.97f
        dark && kind == PrismGlassKind.Navigation -> 0.79f
        dark -> 0.71f
        kind == PrismGlassKind.Navigation -> 0.91f
        else -> 0.88f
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
    content: @Composable BoxScope.() -> Unit,
) {
    val tint = prismGlassTint(dark, kind, reducedTransparency)
    val material = when {
        backdrop != null && !reducedTransparency && shape is CornerBasedShape -> Modifier.drawBackdrop(
            backdrop = backdrop,
            shape = { shape },
            effects = {
                // Upstream observes effects on node attachment, before the first measured draw.
                if (size != Size.Unspecified && size.width > 0f && size.height > 0f) {
                    blur(if (kind == PrismGlassKind.Player) 5.dp.toPx() else 4.dp.toPx())
                    lens(
                        refractionHeight = if (kind == PrismGlassKind.Player) 7.dp.toPx() else 5.dp.toPx(),
                        refractionAmount = if (kind == PrismGlassKind.Player) 13.dp.toPx() else 9.dp.toPx(),
                    )
                }
            },
            highlight = {
                Highlight(width = 0.65.dp, alpha = if (dark) 0.45f else 0.65f)
            },
            shadow = {
                Shadow(radius = 14.dp, color = Color.Black.copy(alpha = if (dark) 0.30f else 0.13f))
            },
            onDrawSurface = { drawRect(tint) },
        )
        else -> {
            val shoulder = if (dark) Color.White.copy(alpha = 0.18f) else Color.White.copy(alpha = 0.85f)
            val lowerEdge = if (dark) Color.White.copy(alpha = 0.045f) else Color.Black.copy(alpha = 0.095f)
            Modifier
                .shadow(if (kind == PrismGlassKind.Player) 7.dp else 4.dp, shape, clip = false)
                .clip(shape)
                .background(tint)
                .border(0.65.dp, Brush.verticalGradient(listOf(shoulder, lowerEdge)), shape)
        }
    }
    Box(modifier.then(material), content = content)
}
