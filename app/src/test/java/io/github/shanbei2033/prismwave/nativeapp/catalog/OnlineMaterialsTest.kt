package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import io.github.shanbei2033.prismwave.nativeapp.BuildConfig

class OnlineMaterialsTest {
    @Test fun generatedBuildConfigEnablesTheUnifiedFirstRunDefault() {
        assertTrue(BuildConfig.ONLINE_MATERIALS_DEFAULT)
    }

    @Test fun savedChoiceOverridesBuildDefault() {
        assertTrue(effectiveOnlineMaterialsEnabled(null, true))
        assertFalse(effectiveOnlineMaterialsEnabled(null, false))
        assertFalse(effectiveOnlineMaterialsEnabled(false, true))
        assertTrue(effectiveOnlineMaterialsEnabled(true, false))
        assertEquals(false, effectiveOnlineMaterialsEnabled(false, true))
    }
}
