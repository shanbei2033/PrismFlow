package io.github.shanbei2033.prismwave.nativeapp

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeConnectivityTest {
    @Test fun partialInternetCanAttemptProviderRequestsWithoutSystemValidation() {
        assertTrue(canAttemptOnlineLookups(hasInternet = true, captivePortal = false))
    }

    @Test fun disconnectedAndCaptiveNetworksRemainUnavailable() {
        assertFalse(canAttemptOnlineLookups(hasInternet = false, captivePortal = false))
        assertFalse(canAttemptOnlineLookups(hasInternet = true, captivePortal = true))
    }
}
