package io.github.shanbei2033.prismwave.nativeapp.catalog

internal data class MetadataSourceOutcome(
    val rows: List<TrackMetadataCandidate> = emptyList(),
    val attempted: Boolean = false,
    val available: Boolean = false,
    val retryableFailure: Boolean = false,
    val retryAfterMillis: Long? = null,
)

internal fun metadataHasRetryableFailure(outcomes: List<MetadataSourceOutcome>): Boolean =
    outcomes.any { it.attempted && it.retryableFailure }

internal fun metadataFailureRetryable(failure: OnlineLookupFailure): Boolean =
    failure == OnlineLookupFailure.RATE_LIMIT || failure == OnlineLookupFailure.PARSE ||
        failure == OnlineLookupFailure.TRANSIENT

internal fun metadataRetryAfter(status: Int, header: String?, wallMilliseconds: Long): Long? =
    if (status == 429 || status == 503) parseRetryAfterMilliseconds(header, wallMilliseconds) else null

internal fun metadataArtworkOutcome(
    result: SupplementalArtImageResult,
    candidate: TrackMetadataCandidate? = null,
): MetadataSourceOutcome = when (result) {
    is SupplementalArtImageResult.Found -> MetadataSourceOutcome(
        rows = candidate?.let(::listOf).orEmpty(), attempted = true, available = true,
    )
    is SupplementalArtImageResult.Failed -> MetadataSourceOutcome(
        attempted = true,
        retryableFailure = metadataFailureRetryable(result.failure),
        retryAfterMillis = result.retryAfterMillis,
    )
    SupplementalArtImageResult.NoMatch -> MetadataSourceOutcome(attempted = true, available = true)
    SupplementalArtImageResult.Unavailable -> MetadataSourceOutcome(attempted = true, retryableFailure = true)
    SupplementalArtImageResult.Skipped -> MetadataSourceOutcome()
}

internal const val METADATA_RETRY_BASE_DELAY_MS = 45_000L
internal const val METADATA_NO_MATCH_COOLDOWN_MS = 15 * 60_000L
internal const val METADATA_RETRY_MAX_DELAY_MS = 24 * 60 * 60_000L
internal const val METADATA_RETRY_MAX_ATTEMPTS = 4

internal fun metadataRetryDelay(retryNumber: Int, retryAfterMillis: Long? = null): Long {
    val exponent = (retryNumber.coerceAtLeast(1) - 1).coerceAtMost(20)
    val backoff = (METADATA_RETRY_BASE_DELAY_MS * (1L shl exponent))
        .coerceAtMost(METADATA_RETRY_MAX_DELAY_MS)
    return maxOf(backoff, retryAfterMillis?.coerceAtLeast(0L) ?: 0L)
        .coerceAtMost(METADATA_RETRY_MAX_DELAY_MS)
}

internal fun interface MetadataRetryCancellable {
    fun cancel()
}

internal fun interface MetadataRetryScheduler {
    fun schedule(delayMillis: Long, task: () -> Unit): MetadataRetryCancellable
}

internal class MetadataRetryCoordinator(
    private val clock: () -> Long,
    private val scheduler: MetadataRetryScheduler,
    private val onDue: (String) -> Unit,
    private val maxAttempts: Int = METADATA_RETRY_MAX_ATTEMPTS,
) {
    private data class Entry(
        var attempts: Int,
        var dueAt: Long,
        var task: MetadataRetryCancellable? = null,
    )

    private val entries = linkedMapOf<String, Entry>()

    private fun makeRoom(key: String) {
        if (key !in entries && entries.size >= 384) {
            val oldestKey = entries.keys.first()
            entries.remove(oldestKey)?.task?.cancel()
        }
    }

    @Synchronized
    fun isDue(key: String): Boolean = entries[key]?.let {
        it.attempts <= maxAttempts && clock() >= it.dueAt
    } ?: true

    @Synchronized
    fun scheduleRetry(key: String, retryAfterMillis: Long? = null): Boolean {
        makeRoom(key)
        val previous = entries[key]
        previous?.task?.cancel()
        val attempts = previous?.attempts ?: 0
        if (attempts >= maxAttempts) {
            entries[key] = Entry(maxAttempts + 1, Long.MAX_VALUE)
            return false
        }
        val nextAttempt = attempts + 1
        val delayMillis = metadataRetryDelay(nextAttempt, retryAfterMillis)
        val currentTime = clock()
        val dueAt = if (currentTime > Long.MAX_VALUE - delayMillis) Long.MAX_VALUE else currentTime + delayMillis
        val entry = Entry(nextAttempt, dueAt)
        entries[key] = entry
        arm(key, entry, delayMillis)
        return true
    }

    @Synchronized
    fun deferWithoutRetry(key: String, delayMillis: Long = METADATA_NO_MATCH_COOLDOWN_MS) {
        makeRoom(key)
        val previous = entries.remove(key)
        previous?.task?.cancel()
        val boundedDelay = delayMillis.coerceIn(0L, METADATA_RETRY_MAX_DELAY_MS)
        val currentTime = clock()
        val dueAt = if (currentTime > Long.MAX_VALUE - boundedDelay) Long.MAX_VALUE else currentTime + boundedDelay
        entries[key] = Entry(previous?.attempts ?: 0, dueAt)
    }

    @Synchronized
    fun clear(key: String) {
        entries.remove(key)?.task?.cancel()
    }

    @Synchronized
    fun clearAll() {
        entries.values.forEach { it.task?.cancel() }
        entries.clear()
    }

    @Synchronized
    fun pause() {
        entries.values.forEach { entry ->
            entry.task?.cancel()
            entry.task = null
        }
    }

    @Synchronized
    fun resume() {
        entries.forEach { (key, entry) ->
            if (entry.attempts in 1..maxAttempts && entry.task == null) {
                arm(key, entry, (entry.dueAt - clock()).coerceAtLeast(0L))
            }
        }
    }

    @Synchronized
    fun attempts(key: String): Int = entries[key]?.attempts ?: 0

    private fun arm(key: String, entry: Entry, delayMillis: Long) {
        entry.task = scheduler.schedule(delayMillis) {
            val shouldRun = synchronized(this) {
                if (entries[key] !== entry) false
                else {
                    entry.task = null
                    entry.dueAt = clock()
                    true
                }
            }
            if (shouldRun) onDue(key)
        }
    }
}
