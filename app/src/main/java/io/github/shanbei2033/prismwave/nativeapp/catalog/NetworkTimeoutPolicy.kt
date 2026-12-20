package io.github.shanbei2033.prismwave.nativeapp.catalog

internal data class NetworkTimeoutBudget(
    val connectMillis: Int,
    val readMillis: Int,
    val totalMillis: Int,
)

internal val METADATA_JSON_TIMEOUT = NetworkTimeoutBudget(
    connectMillis = 4_000,
    readMillis = 8_000,
    totalMillis = 12_000,
)
internal val METADATA_IMAGE_TIMEOUT = NetworkTimeoutBudget(
    connectMillis = 3_000,
    readMillis = 5_000,
    totalMillis = 8_000,
)
internal val ARTIST_PORTRAIT_TIMEOUT = NetworkTimeoutBudget(
    connectMillis = 3_000,
    readMillis = 5_000,
    totalMillis = 8_000,
)
internal const val ARTIST_PORTRAIT_LOOKUP_TIMEOUT_MS = 24_000L
internal const val METADATA_COVER_LOOKUP_TIMEOUT_MS = 24_000L

internal fun remainingOperationTimeout(
    deadlineElapsedMs: Long,
    nowElapsedMs: Long,
): Long? = (deadlineElapsedMs - nowElapsedMs).takeIf { it > 0L }

internal fun remainingReadTimeout(
    deadlineElapsedMs: Long,
    nowElapsedMs: Long,
    maximumReadMillis: Int,
): Int? {
    val remaining = deadlineElapsedMs - nowElapsedMs
    if (remaining <= 0L) return null
    return minOf(remaining, maximumReadMillis.toLong()).toInt().coerceAtLeast(1)
}

internal fun remainingTimeoutBudget(
    base: NetworkTimeoutBudget,
    deadlineElapsedMs: Long,
    nowElapsedMs: Long,
): NetworkTimeoutBudget? {
    val remaining = (deadlineElapsedMs - nowElapsedMs)
        .coerceAtMost(base.totalMillis.toLong())
    if (remaining < 2L) return null

    val total = remaining.toInt()
    val connect = minOf(
        base.connectMillis,
        maxOf(1, total * base.connectMillis / base.totalMillis),
    )
    val read = minOf(base.readMillis, maxOf(1, total - connect))
    return NetworkTimeoutBudget(connect, read, total)
}
