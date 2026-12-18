package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OnlineMaterialsTest {
    @Test fun defaultRequiresPrivateDebugBuildAndEverySourceFlag() {
        assertTrue(onlineMaterialsDefault(true, true, true, true, true))
        assertFalse(onlineMaterialsDefault(false, true, true, true, true))
        assertFalse(onlineMaterialsDefault(true, false, true, true, true))
        assertFalse(onlineMaterialsDefault(true, true, false, true, true))
        assertFalse(onlineMaterialsDefault(true, true, true, false, true))
        assertFalse(onlineMaterialsDefault(true, true, true, true, false))
    }

    @Test fun savedChoiceOverridesBuildDefault() {
        assertTrue(effectiveOnlineMaterialsEnabled(null, true))
        assertFalse(effectiveOnlineMaterialsEnabled(null, false))
        assertFalse(effectiveOnlineMaterialsEnabled(false, true))
        assertTrue(effectiveOnlineMaterialsEnabled(true, false))
        assertEquals(false, effectiveOnlineMaterialsEnabled(false, true))
    }
}
