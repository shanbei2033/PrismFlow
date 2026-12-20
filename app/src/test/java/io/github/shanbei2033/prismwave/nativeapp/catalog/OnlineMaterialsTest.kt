package io.github.shanbei2033.prismwave.nativeapp.catalog

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class OnlineMaterialsTest {
    @Test fun savedOptOutAndBuildDefaultsCannotDisableAutomaticLookup() {
        assertTrue(effectiveOnlineMaterialsEnabled(null, false))
        assertTrue(effectiveOnlineMaterialsEnabled(false, false))
        assertTrue(effectiveOnlineMaterialsEnabled(false, true))
        assertTrue(effectiveOnlineMaterialsEnabled(true, false))
        assertEquals(true, effectiveOnlineMaterialsEnabled(false, true))
    }
}
