package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.*
import org.junit.Test

class PrismRadioPolicyTest {
    @Test fun liveStartDoesNotShowUntilReadyAndDoesNotReplaceActiveStop() {
        assertFalse(radioControls(PrismRadioState(status="live")).canStart)
        assertTrue(radioControls(PrismRadioState(status="LIVE",canStart=true)).canStart)
        val active=radioControls(PrismRadioState(status="live",active=true,canStart=true))
        assertFalse(active.canStart)
        assertTrue(active.canStop)
    }
    @Test fun offAirExpiredAndOfflineDoNotPresentFalseStart() {
        listOf("off_air","schedule_expired","offline","standby","source_unavailable","loading","error").forEach{
            assertFalse(radioControls(PrismRadioState(status=it,canStart=true)).canStart)
        }
    }
    @Test fun failuresCanRetryAndActiveStationCanAlwaysLeave() {
        val failure=radioControls(PrismRadioState(status="playback_failed",active=true,canStart=true,title="Fixture"))
        assertTrue(failure.canStop && failure.canRetry && failure.showSchedule)
        assertFalse(failure.canStart)
        val expired=radioControls(PrismRadioState(status="expired",active=true,title="Stale fixture"))
        assertTrue(expired.canStop && expired.canRetry)
        assertFalse(expired.showSchedule)
    }
    @Test fun programProgressNeedsGenuineCurrentWindowAndClamps() {
        assertNull(radioControls(PrismRadioState(status="live",title="Fixture")).progress)
        assertNull(radioControls(PrismRadioState(status="live",durationMs=250)).progress)
        assertNull(radioControls(PrismRadioState(status="playback_failed",title="Fixture",elapsedMs=100,durationMs=250)).progress)
        val live=PrismRadioState(status="live",title="Fixture",elapsedMs=100,durationMs=250)
        assertEquals(.4f,radioControls(live).progress!!,0.0001f)
        assertEquals(0f,radioControls(live.copy(elapsedMs=-20)).progress!!,0f)
        assertEquals(1f,radioControls(live.copy(elapsedMs=270)).progress!!,0f)
    }
}

