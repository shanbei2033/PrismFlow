package io.github.shanbei2033.prismwave.nativeapp.ui

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class PrismRound7UiPolicyTest {

    @Test
    fun trackSwitchDirectionDetectsForwardBackwardWrapAndExplicitHints() {
        val queue = listOf("t0", "t1", "t2", "t3")
        // Initial open or identical track -> neutral (0)
        assertEquals(0, prismTrackSwitchDirection(null, "t1", queue))
        assertEquals(0, prismTrackSwitchDirection("t1", "t1", queue))

        // Sequential queue advances
        assertEquals(1, prismTrackSwitchDirection("t1", "t2", queue))
        assertEquals(-1, prismTrackSwitchDirection("t2", "t1", queue))

        // Wrap-around on repeat-all queues (>= 3 tracks)
        assertEquals(1, prismTrackSwitchDirection("t3", "t0", queue))
        assertEquals(-1, prismTrackSwitchDirection("t0", "t3", queue))

        // Explicit user Next/Prev hint takes precedence (e.g. shuffle mode)
        assertEquals(1, prismTrackSwitchDirection("t3", "t1", queue, explicitHint = 1))
        assertEquals(-1, prismTrackSwitchDirection("t0", "t2", queue, explicitHint = -1))

        // Unknown track outside queue defaults to gentle forward (+1)
        assertEquals(1, prismTrackSwitchDirection("a", "b", emptyList()))
    }

    @Test
    fun neighborPrewarmIndicesCoverLinearAndRepeatAllWrapAround() {
        assertEquals(emptyList<Int>(), prismNeighborTrackIndices(0, 0, wrapAround = true))
        assertEquals(emptyList<Int>(), prismNeighborTrackIndices(0, 1, wrapAround = true))
        assertEquals(listOf(1), prismNeighborTrackIndices(0, 4, wrapAround = false))
        assertEquals(listOf(1, 3), prismNeighborTrackIndices(0, 4, wrapAround = true))
        assertEquals(listOf(2), prismNeighborTrackIndices(3, 4, wrapAround = false))
        assertEquals(listOf(0, 2), prismNeighborTrackIndices(3, 4, wrapAround = true))
        assertEquals(listOf(2, 0), prismNeighborTrackIndices(1, 4, wrapAround = false))
        assertEquals(listOf(1), prismNeighborTrackIndices(0, 2, wrapAround = true))
    }

    @Test
    fun themeTransitionDurationAndColorSchemesRespectAnimations() {
        assertEquals(360, PRISM_THEME_TRANSITION_MS)
        assertEquals(360, prismThemeTransitionDurationMs(animationsEnabled = true))
        assertEquals(0, prismThemeTransitionDurationMs(animationsEnabled = false))
        assertEquals(360, prismThemeColorSpec(animationsEnabled = true).durationMillis)
        assertEquals(0, prismThemeColorSpec(animationsEnabled = false).durationMillis)
        assertNotEquals(PrismDarkColorScheme.background, PrismLightColorScheme.background)
        assertNotEquals(PrismDarkColorScheme.surface, PrismLightColorScheme.surface)
        assertNotEquals(PrismDarkColorScheme.onSurface, PrismLightColorScheme.onSurface)
        assertNotEquals(PrismDarkColorScheme.primary, PrismLightColorScheme.primary)
        assertEquals(PrismLightColorScheme, lerpPrismColorScheme(PrismLightColorScheme, PrismDarkColorScheme, 0f))
        assertEquals(PrismDarkColorScheme, lerpPrismColorScheme(PrismLightColorScheme, PrismDarkColorScheme, 1f))
        val mid = lerpPrismColorScheme(PrismLightColorScheme, PrismDarkColorScheme, 0.5f)
        assertNotEquals(PrismLightColorScheme.background, mid.background)
        assertNotEquals(PrismDarkColorScheme.background, mid.background)
        assertNotEquals(PrismLightColorScheme.inverseSurface, mid.inverseSurface)
        assertNotEquals(PrismDarkColorScheme.inverseSurface, mid.inverseSurface)
    }

    @Test
    fun remoteCoverCacheKeyNormalizesSchemesAndFindsPersistedFile() {
        val httpsUrl = "https://p2.music.126.net/abc/123.jpg"
        val httpUrl = "http://p2.music.126.net/abc/123.jpg"
        val protoRel = "  //p2.music.126.net/abc/123.jpg  "

        assertEquals(httpsUrl, normalizeRemoteCoverUrl(httpUrl))
        assertEquals(httpsUrl, normalizeRemoteCoverUrl(protoRel))
        val key = remoteCoverCacheKey(httpsUrl)
        assertEquals(64, key.length)
        assertEquals(key, remoteCoverCacheKey(httpUrl))
        assertEquals(key, remoteCoverCacheKey(protoRel))

        val dir = Files.createTempDirectory("prism-remote-covers-test").toFile()
        try {
            assertNull(RemoteCoverDiskCache.cachedFile(dir, httpsUrl))
            val stored = File(dir, "$key.jpg").apply { writeBytes(ByteArray(256) { 0x42 }) }
            assertEquals(stored, RemoteCoverDiskCache.cachedFile(dir, protoRel))
            // Tiny corrupt file rejected
            val tinyKey = remoteCoverCacheKey("https://p2.music.126.net/tiny.jpg")
            File(dir, "$tinyKey.jpg").writeBytes(ByteArray(3))
            assertNull(RemoteCoverDiskCache.cachedFile(dir, "https://p2.music.126.net/tiny.jpg"))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun netEaseStatusTextCoversAllStatesInChineseAndEnglish() {
        assertEquals("等待扫码", prismNetEaseStatusText(NetEaseAccountUiState(status = NetEaseAccountStatus.WaitingForScan), chinese = true))
        assertEquals("已扫码请确认", prismNetEaseStatusText(NetEaseAccountUiState(status = NetEaseAccountStatus.Scanned), chinese = true))
        assertEquals("已过期点击刷新", prismNetEaseStatusText(NetEaseAccountUiState(status = NetEaseAccountStatus.Expired), chinese = true))
        assertEquals("自定义状态", prismNetEaseStatusText(NetEaseAccountUiState(status = NetEaseAccountStatus.WaitingForScan, qrStatusText = "自定义状态"), chinese = true))
        assertEquals("网络超时", prismNetEaseStatusText(NetEaseAccountUiState(status = NetEaseAccountStatus.Error, errorMessage = "网络超时"), chinese = true))
        assertEquals("Signed in", prismNetEaseStatusText(NetEaseAccountUiState(status = NetEaseAccountStatus.Authenticated), chinese = false))
    }
}
