package io.github.shanbei2033.prismwave.nativeapp.catalog

internal data class MetadataSourceOutcome(
    val rows: List<TrackMetadataCandidate> = emptyList(),
    val attempted: Boolean = false,
    val available: Boolean = false,
)

internal fun metadataHasRetryableFailure(outcomes: List<MetadataSourceOutcome>): Boolean =
    outcomes.any { it.attempted && !it.available }

internal fun metadataArtworkOutcome(
    result: SupplementalArtImageResult,
    candidate: TrackMetadataCandidate? = null,
): MetadataSourceOutcome = when (result) {
    is SupplementalArtImageResult.Found -> MetadataSourceOutcome(
        rows = candidate?.let(::listOf).orEmpty(), attempted = true, available = true,
    )
    SupplementalArtImageResult.NoMatch -> MetadataSourceOutcome(attempted = true, available = true)
    SupplementalArtImageResult.Unavailable -> MetadataSourceOutcome(attempted = true)
    SupplementalArtImageResult.Skipped -> MetadataSourceOutcome()
}

internal fun metadataRetryDelay(retryableFailure: Boolean): Long =
    if (retryableFailure) 45_000L else 15 * 60_000L
