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

    private fun contrast(a: Color, b: Color): Float {
        val x = a.luminance()
        val y = b.luminance()
        return (maxOf(x, y) + 0.05f) / (minOf(x, y) + 0.05f)
    }
}
