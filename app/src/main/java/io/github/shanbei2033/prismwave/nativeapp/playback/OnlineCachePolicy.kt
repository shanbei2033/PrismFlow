package io.github.shanbei2033.prismwave.nativeapp.playback

import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

internal fun hashedAudioCacheKey(value: String): String {
    val digits = "0123456789abcdef"
    return buildString(64) {
        for (byte in MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8))) {
            val index = byte.toInt() and 0xff
            append(digits[index ushr 4])
            append(digits[index and 0x0f])
        }
    }
}

internal fun responseAllowsPrivateReplay(headers: Map<String, List<String>>): Boolean {
    val controls = headers.entries.filter { it.key.equals("Cache-Control", ignoreCase = true) }
        .flatMap { it.value }.flatMap { it.split(',') }
    if (controls.any {
        val directive = it.trim().substringBefore('=').trim().lowercase()
        directive == "no-store" || directive == "no-cache" ||
            (directive == "max-age" && it.substringAfter('=', "").trim().trim('"').toLongOrNull() == 0L)
    }) return false
    if (headers.entries.any { (name, values) ->
        name.equals("Pragma", ignoreCase = true) && values.any { it.contains("no-cache", ignoreCase = true) }
    }) return false
    return headers.entries.none { (name, values) ->
        name.equals("Vary", ignoreCase = true) && values.any { entry -> entry.split(',').any { it.trim() == "*" } }
    }
}

/**
 * Synchronously serializes a key's removal with opening its cache lease. cache evictor callbacks
 * can call [isLeased] without acquiring this guard, so they do not invert SimpleCache's lock order.
 */
internal class OnlineCacheLeases {
    private val active = ConcurrentHashMap<String, Int>()
    private val deferred = HashSet<String>()

    fun isLeased(key: String): Boolean = active.containsKey(key)

    @Synchronized fun acquire(key: String) {
        active[key] = (active[key] ?: 0) + 1
    }

    @Synchronized fun release(key: String, remove: (String) -> Unit) {
        val count = active[key] ?: return
        if (count > 1) {
            active[key] = count - 1
        } else {
            active.remove(key)
            if (key in deferred) {
                try { remove(key) } finally { deferred.remove(key) }
            }
        }
    }

    @Synchronized fun removeExisting(keys: Set<String>, remove: (String) -> Unit): Int {
        var pending = 0
        for (key in keys) {
            if (isLeased(key)) {
                deferred.add(key)
                pending++
            } else {
                remove(key)
                deferred.remove(key)
            }
        }
        return pending
    }
}
