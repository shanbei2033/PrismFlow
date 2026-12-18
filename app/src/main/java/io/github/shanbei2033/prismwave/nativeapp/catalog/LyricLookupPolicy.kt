package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive

internal data class LyricOptIns(val automatic: Boolean, val amll: Boolean, val netEase: Boolean)

/** Only the owner's explicitly configured internal build may supply missing choices. */
internal fun lyricOptIns(
    debug: Boolean, owner: Boolean, personalNetEase: Boolean,
    automatic: Boolean?, amll: Boolean?, netEase: Boolean?
): LyricOptIns {
    val default = debug && owner && personalNetEase
    val online = automatic ?: default
    return LyricOptIns(online, online && debug && (amll ?: default),
        online && debug && personalNetEase && (netEase ?: default))
}

// The owning job is cancelled when the recording, network, global lookup switch or metadata changes.
// Never retry a provider rate-limit, a mismatch or a definitive miss on a timer.
internal suspend fun lookupWithRetry(
    automatic: Boolean,
    isCurrent: () -> Boolean,
    pause: suspend (Long) -> Unit = { delay(it) },
    lookup: suspend () -> OnlineLyricResult
): OnlineLyricResult? {
    val backoff = longArrayOf(1_500L, 6_000L)
    var attempt = 0
    while (true) {
        currentCoroutineContext().ensureActive()
        if (!isCurrent()) return null
        val result = lookup()
        if (!automatic || result !is OnlineLyricResult.Unavailable || attempt >= backoff.size ||
            result.issue !in setOf(OnlineLyricIssue.NETWORK, OnlineLyricIssue.TIMEOUT, OnlineLyricIssue.PROVIDER)) {
            return result
        }
        pause(backoff[attempt++])
    }
}
