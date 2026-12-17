package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismGlassPolicyTest {
    @Test fun shaderRequiresApi33HardwareAndOptIn() {
        for (sdk in 29..32) assertFalse(enablesPrismGlass(true, sdk, true))
        assertFalse(enablesPrismGlass(true, 33, false))
        assertFalse(enablesPrismGlass(false, 36, true))
        assertTrue(enablesPrismGlass(true, 33, true))
        assertTrue(enablesPrismGlass(true, 36, true))
    }

    @Test fun rendererStatusSeparatesPreferenceFromItsActualDrawingPath() {
        assertEquals(PrismGlassRenderer.Off, prismGlassRenderer(false, 35, true, false))
        assertEquals(PrismGlassRenderer.CompatibilityVersion, prismGlassRenderer(true, 30, true, false))
        assertEquals(PrismGlassRenderer.CompatibilitySoftware, prismGlassRenderer(true, 35, false, false))
        assertEquals(PrismGlassRenderer.CompatibilityReducedMotion, prismGlassRenderer(true, 35, true, true))
        assertEquals(PrismGlassRenderer.Refracting, prismGlassRenderer(true, 35, true, false))
    }

    @Test fun legacyMaterialsStayTranslucentAndRetainReadableForeground() {
        for (kind in PrismGlassKind.entries) {
            val dark = prismGlassTint(true, kind, false)
            val light = prismGlassTint(false, kind, false)
            assertTrue(dark.alpha in 0.65f..0.90f)
            assertTrue(light.alpha in 0.80f..0.95f)
            assertEquals(0f, dark.red, 0.001f)
            assertEquals(1f, light.red, 0.001f)
            val worstDarkBackground = dark.compositeOver(Color.White)
            val worstLightBackground = light.compositeOver(Color.Black)
            assertTrue(contrast(Color(0xFFBCBDCC), worstDarkBackground) >= 4.5f)
            assertTrue(contrast(Color(0xFF595C71), worstLightBackground) >= 4.5f)
            assertTrue(prismGlassTint(true, kind, true).alpha > dark.alpha)
        }
    }

    @Test fun refractionTintDoesNotCoverTheRecordedSceneOrLoseLegibility() {
        for (kind in PrismGlassKind.entries) {
            val dark = prismGlassTint(true, kind, true, refracted = false)
            val light = prismGlassTint(false, kind, true, refracted = false)
            assertEquals(dark, prismGlassTint(true, kind, true, refracted = true))
            assertEquals(light, prismGlassTint(false, kind, true, refracted = true))
            val glassDark = prismGlassTint(true, kind, false, refracted = true)
            val glassLight = prismGlassTint(false, kind, false, refracted = true)
            assertTrue(glassDark.alpha < prismGlassTint(true,kind,false).alpha)
            assertTrue(glassLight.alpha < prismGlassTint(false,kind,false).alpha)
            assertTrue(contrast(Color(0xFFBCBDCC), glassDark.compositeOver(Color.White)) >= 4.5f)
            assertTrue(contrast(Color(0xFF595C71), glassLight.compositeOver(Color.Black)) >= 4.5f)
        }
    }

    private fun contrast(a: Color, b: Color): Float {
        val x = a.luminance()
        val y = b.luminance()
        return (maxOf(x, y) + 0.05f) / (minOf(x, y) + 0.05f)
    }
}
