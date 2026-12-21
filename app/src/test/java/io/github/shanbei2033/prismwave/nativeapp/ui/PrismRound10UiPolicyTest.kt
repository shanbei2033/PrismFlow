package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.*
import org.junit.Test

class PrismRound10UiPolicyTest {

    @Test
    fun isRemoteArtworkUriRecognizesHttpsHttpAndProtocolRelativeOnly() {
        assertTrue(isRemoteArtworkUri("https://p2.music.126.net/a/b.jpg"))
        assertTrue(isRemoteArtworkUri("http://p2.music.126.net/a/b.jpg"))
        assertTrue(isRemoteArtworkUri("  //p2.music.126.net/a/b.jpg  "))
        assertFalse(isRemoteArtworkUri("file:///data/user/0/app/cover.jpg"))
        assertFalse(isRemoteArtworkUri("content://media/external/audio/albumart/1"))
        assertFalse(isRemoteArtworkUri(""))
    }

    @Test
    fun fullQualityArtworkDelegatesToUpgradeHdArtworkUrlAndPreservesSignedQueries() {
        // Apple / iTunes mzstatic upgrades small thumbnails but never downgrades >= 1200px
        assertEquals(
            "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/1200x1200bb.jpg",
            fullQualityArtwork("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/100x100bb.jpg"),
        )
        assertEquals(
            "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/1200x1200bb.jpg",
            fullQualityArtwork("http://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/300x300bb-60.webp"),
        )
        assertEquals(
            "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/1500x1500bb.jpg",
            fullQualityArtwork("https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/1500x1500bb.jpg"),
        )

        // NetEase strips bare resize ?param=WxH to native full-res while preserving signed queries verbatim
        assertEquals(
            "https://p2.music.126.net/abc/12345.jpg",
            fullQualityArtwork("http://p2.music.126.net/abc/12345.jpg?param=130y130"),
        )
        val signedNetEase = "https://p2.music.126.net/abc/12345.jpg?param=130y130&auth_key=deadbeef"
        assertEquals(signedNetEase, fullQualityArtwork(signedNetEase))

        // QQ Music upgrades T002R150x150 / T002R300x300 to 800x800
        assertEquals(
            "https://y.gtimg.cn/music/photo_new/T002R800x800M000001abc.jpg",
            fullQualityArtwork("https://y.gtimg.cn/music/photo_new/T002R150x150M000001abc.jpg"),
        )

        // Deezer, Kugou, Kuwo
        assertEquals(
            "https://api.deezer.com/album/12345/image?size=xl",
            fullQualityArtwork("https://api.deezer.com/album/12345/image"),
        )
        assertEquals(
            "https://e-cdns-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg",
            fullQualityArtwork("https://e-cdns-images.dzcdn.net/images/cover/abc/250x250-000000-80-0-0.jpg"),
        )
        assertEquals(
            "https://imge.kugou.com/stdmusic/480/20240101/abc.jpg",
            fullQualityArtwork("https://imge.kugou.com/stdmusic/150/20240101/abc.jpg"),
        )
        assertEquals(
            "https://img4.kuwo.cn/star/albumcover/500/12/34/abc.jpg",
            fullQualityArtwork("https://img4.kuwo.cn/star/albumcover/120/12/34/abc.jpg"),
        )
    }

    @Test
    fun remoteCoverResolutionGatesPreventThumbnailPoisoningAndDowngrades() {
        // Row thumbnail (384px) satisfies minEdge=0 (Frame-0 / offline) but fails FullPlay HD gate (640px)
        assertTrue(remoteCoverMeetsMinEdge(384, 384, minEdge = 0, hdAttempted = false))
        assertFalse(remoteCoverMeetsMinEdge(384, 384, minEdge = 640, hdAttempted = false))
        // Once genuine upstream <640px cover was attempted online, stop looping
        assertTrue(remoteCoverMeetsMinEdge(480, 480, minEdge = 640, hdAttempted = true))
        // HD bitmap passes FullPlay gate immediately
        assertTrue(remoteCoverMeetsMinEdge(1024, 1024, minEdge = 640, hdAttempted = false))

        // Disk anti-downgrade: HD overwrites 384px thumbnail; 384px NEVER overwrites 1024px HD
        assertTrue(remoteCoverShouldOverwriteDisk(existingMax = 0, incomingMax = 384))
        assertTrue(remoteCoverShouldOverwriteDisk(existingMax = 384, incomingMax = 1024))
        assertFalse(remoteCoverShouldOverwriteDisk(existingMax = 1024, incomingMax = 384))
        assertFalse(remoteCoverShouldOverwriteDisk(existingMax = 1024, incomingMax = 1024))

        // Memory anti-downgrade + HARDWARE -> ARGB_8888 equal-res upgrade rule
        assertTrue(remoteCoverShouldUpgradeMemory(384, existingHardware = true, incomingMax = 1024, incomingHardware = false))
        assertFalse(remoteCoverShouldUpgradeMemory(1024, existingHardware = false, incomingMax = 384, incomingHardware = true))
        assertTrue(remoteCoverShouldUpgradeMemory(1024, existingHardware = true, incomingMax = 1024, incomingHardware = false))
        assertFalse(remoteCoverShouldUpgradeMemory(1024, existingHardware = false, incomingMax = 1024, incomingHardware = true))
    }

    @Test
    fun hdAttemptedTrackingDeduplicatesByNormalizedHdUrl() {
        RemoteCoverDiskCache.clearHdAttemptedForTests()
        try {
            val raw = "http://img4.kuwo.cn/star/albumcover/120/12/34/abc.jpg"
            val hd = "https://img4.kuwo.cn/star/albumcover/500/12/34/abc.jpg"
            assertFalse(RemoteCoverDiskCache.isHdAttempted(raw))
            RemoteCoverDiskCache.markHdAttempted(raw)
            assertTrue(RemoteCoverDiskCache.isHdAttempted(raw))
            assertTrue(RemoteCoverDiskCache.isHdAttempted(hd))
            // Disk eviction removes matching hash from hdAttemptedKeys
            RemoteCoverDiskCache.evictHdAttemptedKey(remoteCoverCacheKey(hd))
            assertFalse(RemoteCoverDiskCache.isHdAttempted(raw))
            assertFalse(RemoteCoverDiskCache.isHdAttempted(hd))
        } finally {
            RemoteCoverDiskCache.clearHdAttemptedForTests()
        }
    }

    @Test
    fun playerArtHdReadinessUpgradesOfflineThumbnailsOnceOnlineReturns() {
        val remote = "https://p2.music.126.net/abc/12345.jpg"
        // Offline 384px thumbnail is accepted so offline FullPlay renders without fallback flash
        assertTrue(isPlayerArtDimensionHdReady(384, 384, remote, edge = 1024, online = false, hdAttempted = false))
        // Once online returns, 384px is NOT HD-ready so recentPlayerArtCache does not trap FullPlay
        assertFalse(isPlayerArtDimensionHdReady(384, 384, remote, edge = 1024, online = true, hdAttempted = false))
        // Genuine <640px cover after primary HD attempt stops retrying
        assertTrue(isPlayerArtDimensionHdReady(480, 480, remote, edge = 1024, online = true, hdAttempted = true))
        // Crisp 1024px cover is HD-ready immediately
        assertTrue(isPlayerArtDimensionHdReady(1024, 1024, remote, edge = 1024, online = true, hdAttempted = false))
        // Local file covers are unaffected by remote HD gating
        assertTrue(isPlayerArtDimensionHdReady(384, 384, "file:///tmp/cover.jpg", edge = 1024, online = true, hdAttempted = false))
    }
}
