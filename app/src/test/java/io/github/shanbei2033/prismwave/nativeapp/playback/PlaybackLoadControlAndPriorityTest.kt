package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Timeline
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.LoadControl
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.source.MediaSource
import io.github.shanbei2033.prismwave.nativeapp.catalog.SourcePriority
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(UnstableApi::class)
class PlaybackLoadControlAndPriorityTest {

    @Test
    fun sourcePriorityExpiredCooldownProbesBehindHealthyRoutes() {
        var now = 10_000L
        val priority = SourcePriority { now }

        priority.ready("netease:healthy", 320.0)
        assertEquals(320.0, priority.rank("netease:healthy"), 0.01)
        assertEquals(1_500.0, priority.rank("netease:unseen"), 0.01)

        // Single failure demotes below healthy & unseen routes; second failure enters 5s cooldown.
        priority.failed("netease:broken")
        assertEquals(15_000.0, priority.rank("netease:broken"), 0.01)
        priority.failed("netease:broken")
        assertTrue(priority.rank("netease:broken").isInfinite())

        // Still cooled down 1ms before expiry.
        now += 4_999L
        assertTrue(priority.rank("netease:broken").isInfinite())

        // Expired cooldown returns neutral background probe rank (2_500.0), NEVER promoting ahead of healthy routes!
        now += 1L
        val expiredRank = priority.rank("netease:broken")
        assertEquals(2_500.0, expiredRank, 0.01)
        assertTrue("Expired failed group must rank behind healthy route", expiredRank > priority.rank("netease:healthy"))
        assertTrue("Expired failed group must rank behind unseen default route", expiredRank > priority.rank("netease:unseen"))
        assertTrue("Expired failed group must rank ahead of degraded route", expiredRank < 15_000.0)

        val ordered = listOf("netease:broken", "netease:unseen", "netease:healthy").sortedBy { priority.rank(it) }
        assertEquals(listOf("netease:healthy", "netease:unseen", "netease:broken"), ordered)

        // A failed background re-probe escalates cooldown to 10s.
        priority.failed("netease:broken")
        assertTrue(priority.rank("netease:broken").isInfinite())
        now += 9_999L
        assertTrue(priority.rank("netease:broken").isInfinite())
        now += 1L
        assertEquals(2_500.0, priority.rank("netease:broken"), 0.01)

        // A successful re-probe restores healthy latency-based ordering cleanly.
        priority.ready("netease:broken", 180.0)
        assertEquals(180.0, priority.rank("netease:broken"), 0.01)
        assertTrue(priority.rank("netease:broken") < priority.rank("netease:healthy"))
    }

    @Test
    fun createPrismLoadControlBuildsAndEnforcesFastStartAndRebufferThresholds() {
        assertEquals(15_000, PRISM_MIN_BUFFER_MS)
        assertEquals(50_000, PRISM_MAX_BUFFER_MS)
        assertEquals(900, PRISM_BUFFER_FOR_PLAYBACK_MS)
        assertEquals(1_800, PRISM_BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS)

        val loadControl = createPrismLoadControl()
        val playerId = PlayerId.UNSET
        val periodId = MediaSource.MediaPeriodId("prism-test-track")

        fun params(bufferedDurationMs: Long, rebuffering: Boolean = false): LoadControl.Parameters =
            LoadControl.Parameters(
                playerId,
                Timeline.EMPTY,
                periodId,
                /* playbackPositionUs = */ 0L,
                /* bufferedDurationUs = */ bufferedDurationMs * 1_000L,
                /* playbackSpeed = */ 1.0f,
                /* playWhenReady = */ true,
                /* rebuffering = */ rebuffering,
                /* targetLiveOffsetUs = */ C.TIME_UNSET,
                /* lastRebufferRealtimeMs = */ C.TIME_UNSET,
            )

        loadControl.onPrepared(playerId)
        try {
            // Initial audible start threshold = 900 ms.
            assertFalse(loadControl.shouldStartPlayback(params(899L, rebuffering = false)))
            assertTrue(loadControl.shouldStartPlayback(params(900L, rebuffering = false)))

            // Post-rebuffer resume threshold = 1_800 ms.
            assertFalse(loadControl.shouldStartPlayback(params(1_799L, rebuffering = true)))
            assertTrue(loadControl.shouldStartPlayback(params(1_800L, rebuffering = true)))

            // Min/max buffer hysteresis = 15_000 ms .. 50_000 ms.
            assertTrue(loadControl.shouldContinueLoading(params(14_999L)))
            assertTrue(loadControl.shouldContinueLoading(params(49_999L)))
            assertFalse(loadControl.shouldContinueLoading(params(50_000L)))
            assertFalse(loadControl.shouldContinueLoading(params(15_000L)))
            assertTrue(loadControl.shouldContinueLoading(params(14_999L)))
        } finally {
            loadControl.onReleased(playerId)
        }
    }

    @Test
    fun nativeAudioCacheTightensHttpConnectTimeoutWhilePreservingReadTimeout() {
        assertEquals(5_000, NativeAudioCache.HttpConnectTimeoutMs)
        assertEquals(12_000, NativeAudioCache.HttpReadTimeoutMs)
        assertTrue(NativeAudioCache.HttpConnectTimeoutMs < NativeAudioCache.HttpReadTimeoutMs)
    }
}
