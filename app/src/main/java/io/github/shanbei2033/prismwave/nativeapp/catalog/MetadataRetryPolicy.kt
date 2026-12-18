package io.github.shanbei2033.prismwave.nativeapp.catalog

internal data class MetadataSourceOutcome(
    val rows: List<TrackMetadataCandidate> = emptyList(),
    val attempted: Boolean = false,
    val available: Boolean = false,
    val retryableFailure: Boolean = false,
    val retryAfterMillis: Long? = null,
    val failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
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
        failure = result.failure,
    )
    SupplementalArtImageResult.NoMatch -> MetadataSourceOutcome(
        attempted = true, available = true, failure = OnlineLookupFailure.NO_MATCH,
    )
    SupplementalArtImageResult.Unavailable -> MetadataSourceOutcome(
        attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT,
    )
    SupplementalArtImageResult.Skipped -> MetadataSourceOutcome()
}

internal const val METADATA_RETRY_BASE_DELAY_MS = 45_000L
internal const val METADATA_NO_MATCH_COOLDOWN_MS = 15 * 60_000L
internal const val METADATA_RETRY_MAX_DELAY_MS = 24 * 60 * 60_000L
internal const val METADATA_RETRY_MAX_ATTEMPTS = 4
internal const val METADATA_RETRY_MAX_TRACKS = 384
internal const val RETRY_JITTER_FRACTION = 0.2

internal fun metadataRetryDelay(
    retryNumber: Int,
    retryAfterMillis: Long? = null,
    random: () -> Double = { Math.random() },
): Long {
    val exponent = (retryNumber.coerceAtLeast(1) - 1).coerceAtMost(20)
    val backoff = (METADATA_RETRY_BASE_DELAY_MS * (1L shl exponent))
        .coerceAtMost(METADATA_RETRY_MAX_DELAY_MS)
    val jittered = (backoff * (1.0 - RETRY_JITTER_FRACTION +
        2.0 * RETRY_JITTER_FRACTION * random().coerceIn(0.0, 1.0)))
        .toLong().coerceAtMost(METADATA_RETRY_MAX_DELAY_MS)
    return maxOf(jittered, retryAfterMillis?.coerceAtLeast(0L) ?: 0L)
        .coerceAtMost(METADATA_RETRY_MAX_DELAY_MS)
}

internal fun interface MetadataRetryCancellable {
    fun cancel()
}

internal fun interface MetadataRetryScheduler {
    fun schedule(delayMillis: Long, task: () -> Unit): MetadataRetryCancellable
}

internal enum class MetadataRetryState { TRANSIENT_PENDING, NO_MATCH_COOLDOWN, PERMANENT }

internal class MetadataRetryCoordinator(
    private val clock: () -> Long,
    private val scheduler: MetadataRetryScheduler,
    private val onDue: (String) -> Unit,
    private val maxAttempts: Int = METADATA_RETRY_MAX_ATTEMPTS,
    private val random: () -> Double = { Math.random() },
    private val onDecision: (OnlineLookupFailure, Boolean) -> Unit = { _, _ -> },
) {
    private data class Entry(
        val state: MetadataRetryState,
        var attempts: Int,
        var dueAt: Long,
        var task: MetadataRetryCancellable? = null,
    )

    private val entries = java.util.LinkedHashMap<String, Entry>(16, 0.75f, true)

    private fun makeRoom(key: String) {
        if (key !in entries && entries.size >= METADATA_RETRY_MAX_TRACKS) {
            val oldestKey = entries.keys.first()
            entries.remove(oldestKey)?.task?.cancel()
        }
    }

    @Synchronized
    fun isDue(key: String): Boolean = entries[key]?.let { entry ->
        when (entry.state) {
            MetadataRetryState.TRANSIENT_PENDING -> entry.attempts <= maxAttempts && clock() >= entry.dueAt
            MetadataRetryState.NO_MATCH_COOLDOWN -> clock() >= entry.dueAt
            MetadataRetryState.PERMANENT -> false
        }
    } ?: true

    @Synchronized
    fun state(key: String): MetadataRetryState? = entries[key]?.state

    @Synchronized
    fun scheduleRetry(
        key: String,
        retryAfterMillis: Long? = null,
        failure: OnlineLookupFailure = OnlineLookupFailure.TRANSIENT,
    ): Boolean {
        if (!metadataFailureRetryable(failure)) return false
        makeRoom(key)
        val previous = entries[key]
        previous?.task?.cancel()
        if (previous?.state == MetadataRetryState.PERMANENT) {
            if (previous.attempts > maxAttempts) onDecision(failure, false)
            return false
        }
        val attempts = previous?.attempts ?: 0
        if (attempts >= maxAttempts) {
            entries[key] = Entry(MetadataRetryState.PERMANENT, maxAttempts + 1, Long.MAX_VALUE)
            onDecision(failure, false)
            return false
        }
        val nextAttempt = attempts + 1
        val delayMillis = metadataRetryDelay(nextAttempt, retryAfterMillis, random)
        val currentTime = clock()
        val dueAt = if (currentTime > Long.MAX_VALUE - delayMillis) Long.MAX_VALUE else currentTime + delayMillis
        val entry = Entry(MetadataRetryState.TRANSIENT_PENDING, nextAttempt, dueAt)
        entries[key] = entry
        arm(key, entry, delayMillis)
        onDecision(failure, true)
        return true
    }

    @Synchronized
    fun deferWithoutRetry(key: String, delayMillis: Long = METADATA_NO_MATCH_COOLDOWN_MS) {
        makeRoom(key)
        val previous = entries[key]
        previous?.task?.cancel()
        val boundedDelay = delayMillis.coerceIn(0L, METADATA_RETRY_MAX_DELAY_MS)
        val currentTime = clock()
        val dueAt = if (currentTime > Long.MAX_VALUE - boundedDelay) Long.MAX_VALUE else currentTime + boundedDelay
        entries[key] = Entry(MetadataRetryState.NO_MATCH_COOLDOWN, previous?.attempts ?: 0, dueAt)
    }

    @Synchronized
    fun deferPermanently(key: String) {
        makeRoom(key)
        val previous = entries[key]
        previous?.task?.cancel()
        entries[key] = Entry(MetadataRetryState.PERMANENT, previous?.attempts ?: 0, Long.MAX_VALUE)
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
            if (entry.state == MetadataRetryState.TRANSIENT_PENDING &&
                entry.attempts in 1..maxAttempts && entry.task == null) {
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
