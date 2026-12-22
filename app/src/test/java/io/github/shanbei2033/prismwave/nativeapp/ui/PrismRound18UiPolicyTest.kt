package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PrismRound18UiPolicyTest {
    @Test fun noticeAutoDismissTimeoutIsWithinResponsiveRange() {
        assertTrue(
            "Expected PRISM_NOTICE_AUTO_DISMISS_MS in 1500..2200, got $PRISM_NOTICE_AUTO_DISMISS_MS",
            PRISM_NOTICE_AUTO_DISMISS_MS in 1_500L..2_200L,
        )
        assertEquals(1_800L, PRISM_NOTICE_AUTO_DISMISS_MS)
    }

    @Test fun stripClockForStaticStatePreservesNoticeAndNoticeId() {
        val defaultState = PrismUiState()
        assertEquals(0L, defaultState.noticeId)

        val tickingNotice = PrismUiState(
            positionMs = 45_200L,
            durationMs = 210_000L,
            radio = PrismRadioState(elapsedMs = 12_400L),
            notice = "已添加到曲库。",
            noticeId = 7L,
        )
        val stripped = stripClockForStaticState(tickingNotice)
        assertEquals(0L, stripped.positionMs)
        assertEquals(0L, stripped.durationMs)
        assertEquals(0L, stripped.radio.elapsedMs)
        assertEquals("已添加到曲库。", stripped.notice)
        assertEquals(7L, stripped.noticeId)

        // Clock ticks alone must keep static state equal so playback never resets notice timers.
        val nextTick = stripClockForStaticState(tickingNotice.copy(positionMs = 45_600L))
        assertEquals(stripped, nextTick)

        // Repeated identical notice text with incremented noticeId must produce a distinct static state
        // so LaunchedEffect(staticState.noticeId, staticState.notice) cleanly restarts auto-dismiss.
        val repeatedNotice = stripClockForStaticState(tickingNotice.copy(noticeId = 8L))
        assertNotEquals(stripped, repeatedNotice)
        assertEquals("已添加到曲库。", repeatedNotice.notice)
        assertEquals(8L, repeatedNotice.noticeId)
    }

    @Test fun velvetBaseSurfaceColorIsAlwaysFullyOpaque() {
        val meshes = listOf(
            PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { 0xffe94754.toInt() }),
            PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { 0xffffffff.toInt() }),
            PrismFlowMesh.sample(96, 96, IntArray(96 * 96) { 0xff000000.toInt() }),
        )
        for (mesh in meshes) {
            val base = prismVelvetSurfaceColor(mesh)
            assertEquals(1f, base.alpha, 1e-6f)
            assertTrue(base.red in 0f..1f && base.green in 0f..1f && base.blue in 0f..1f)
        }
    }
}
