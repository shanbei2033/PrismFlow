package io.github.shanbei2033.prismwave.nativeapp.playback

import org.junit.Assert.*
import org.junit.Test

class Round9AudioCachePolicyTest {
    @Test fun onlineAudioCacheAllowsChinaCdnNoCacheWhileRefusingNoStoreAndNonAudio() {
        assertTrue(responseAllowsOnlineAudioCache(emptyMap()))
        assertTrue(responseAllowsOnlineAudioCache(mapOf(
            "Cache-Control" to listOf("no-cache, max-age=0"),
            "Pragma" to listOf("no-cache"),
            "Content-Type" to listOf("audio/mpeg"),
        )))
        assertTrue(responseAllowsOnlineAudioCache(mapOf(
            "Content-Type" to listOf("application/octet-stream"),
        )))
        assertFalse(responseAllowsOnlineAudioCache(mapOf(
            "Cache-Control" to listOf("private, no-store"),
            "Content-Type" to listOf("audio/mpeg"),
        )))
        assertFalse(responseAllowsOnlineAudioCache(mapOf(
            "Content-Type" to listOf("text/html; charset=utf-8"),
        )))
        assertFalse(responseAllowsOnlineAudioCache(mapOf(
            "Content-Type" to listOf("application/json"),
        )))
        assertFalse(responseAllowsOnlineAudioCache(mapOf(
            "Content-Type" to listOf("application/vnd.apple.mpegurl"),
        )))
    }

    @Test fun shortAudioTrialSizeRejects30sVipClipsAndAcceptsFullTracks() {
        // 30s 320kbps VIP trial (~1.2 MB) for a 4-minute song -> rejected
        assertTrue(isShortAudioTrialSize(1_200_000L, 240_000L))
        // Tiny 300 KB error/preview -> rejected
        assertTrue(isShortAudioTrialSize(300_000L, 0L))
        // Full 4-minute 128kbps MP3 (~3.8 MB) -> accepted
        assertFalse(isShortAudioTrialSize(3_800_000L, 240_000L))
        // Short 40s interlude (320 KB) -> accepted
        assertFalse(isShortAudioTrialSize(320_000L, 40_000L))
    }

    @Test fun canonicalTrackCacheKeyIsStableAndQualityScoped() {
        val prev = OnlineMediaResolverBridge.cacheKeySuffixProvider
        try {
            OnlineMediaResolverBridge.cacheKeySuffixProvider = { "320k-vip" }
            val key1 = OnlineMediaResolverBridge.canonicalTrackCacheKey("netease:186016")
            assertEquals("track:netease:186016:320k-vip", key1)
            OnlineMediaResolverBridge.cacheKeySuffixProvider = { "flac" }
            val key2 = OnlineMediaResolverBridge.canonicalTrackCacheKey("netease:186016")
            assertEquals("track:netease:186016:flac", key2)
            assertNotEquals(key1, key2)
        } finally {
            OnlineMediaResolverBridge.cacheKeySuffixProvider = prev
        }
    }
}
