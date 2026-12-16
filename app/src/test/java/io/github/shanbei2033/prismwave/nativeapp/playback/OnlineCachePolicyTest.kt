package io.github.shanbei2033.prismwave.nativeapp.playback

import org.junit.Assert.*
import org.junit.Test

class OnlineCachePolicyTest {
    @Test fun cacheKeyRetainsNoPlainProviderUrlOrSecret() {
        val uri = "https://example.test/audio?a=secret"
        val key = hashedAudioCacheKey(uri)
        assertEquals(64, key.length)
        assertEquals(key, hashedAudioCacheKey(uri))
        assertNotEquals(key, hashedAudioCacheKey(uri + "suffix"))
        assertFalse(key.contains("secret"))
    }

    @Test fun honorsProviderCacheDirectives() {
        assertTrue(responseAllowsPrivateReplay(emptyMap()))
        assertTrue(responseAllowsPrivateReplay(mapOf("Cache-Control" to listOf("private, max-age=300"))))
        assertFalse(responseAllowsPrivateReplay(mapOf("cache-control" to listOf("No-Store"))))
        assertFalse(responseAllowsPrivateReplay(mapOf("Cache-Control" to listOf("private, no-cache"))))
        assertFalse(responseAllowsPrivateReplay(mapOf("Cache-Control" to listOf("public, max-age = \"0\""))))
        assertFalse(responseAllowsPrivateReplay(mapOf("Pragma" to listOf("no-cache"))))
        assertFalse(responseAllowsPrivateReplay(mapOf("Vary" to listOf("Accept, *"))))
    }

    @Test fun clearDefersOnlyOriginallyActiveCacheKeysUntilLastLeaseEnds() {
        val keys = OnlineCacheLeases()
        val removed = mutableListOf<String>()
        keys.acquire("playing")
        keys.acquire("playing")
        assertEquals(1, keys.removeExisting(linkedSetOf("playing", "cold"), removed::add))
        assertEquals(listOf("cold"), removed)
        keys.acquire("new-track")
        keys.release("playing", removed::add)
        assertTrue(keys.isLeased("playing"))
        assertEquals(listOf("cold"), removed)
        keys.release("playing", removed::add)
        keys.release("new-track", removed::add)
        assertFalse(keys.isLeased("playing"))
        assertEquals(listOf("cold", "playing"), removed)
    }
}
