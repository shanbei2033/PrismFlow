package io.github.shanbei2033.prismwave.nativeapp.catalog

internal data class MetadataSourceOutcome(
    val rows: List<TrackMetadataCandidate> = emptyList(),
    val attempted: Boolean = false,
    val available: Boolean = false,
)

internal fun metadataHasRetryableFailure(outcomes: List<MetadataSourceOutcome>): Boolean =
    outcomes.any { it.attempted && !it.available }

internal fun metadataRetryDelay(retryableFailure: Boolean): Long =
    if (retryableFailure) 45_000L else 15 * 60_000L
