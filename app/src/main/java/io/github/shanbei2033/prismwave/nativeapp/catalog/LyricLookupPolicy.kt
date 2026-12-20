package io.github.shanbei2033.prismwave.nativeapp.catalog

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull

internal const val LYRIC_LOOKUP_TOTAL_TIMEOUT_MS = 12_000L

// The owning job is cancelled when the recording, network or metadata changes.
// Never retry a provider rate-limit, a mismatch or a definitive miss on a timer.
internal suspend fun lookupWithRetry(
    automatic: Boolean,
    isCurrent: () -> Boolean,
    pause: suspend (Long) -> Unit = { delay(it) },
    totalTimeoutMs: Long = LYRIC_LOOKUP_TOTAL_TIMEOUT_MS,
    lookup: suspend () -> OnlineLyricResult
): OnlineLyricResult? {
    var staleSelection = false
    val result: OnlineLyricResult? = withTimeoutOrNull(totalTimeoutMs.coerceAtLeast(1L)) {
        val backoff = longArrayOf(1_500L, 6_000L)
        var attempt = 0
        while (true) {
            currentCoroutineContext().ensureActive()
            if (!isCurrent()) {
                staleSelection = true
                return@withTimeoutOrNull null
            }
            val value = lookup()
            if (!automatic || value !is OnlineLyricResult.Unavailable || attempt >= backoff.size ||
                value.issue !in setOf(OnlineLyricIssue.NETWORK, OnlineLyricIssue.TIMEOUT, OnlineLyricIssue.PROVIDER)) {
                return@withTimeoutOrNull value
            }
            pause(backoff[attempt++])
        }
        null
    }
    if (staleSelection) return null
    return result ?: OnlineLyricResult.Unavailable(OnlineLyricIssue.TIMEOUT)
}
