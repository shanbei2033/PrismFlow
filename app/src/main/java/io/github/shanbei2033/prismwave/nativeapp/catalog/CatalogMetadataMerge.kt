package io.github.shanbei2033.prismwave.nativeapp.catalog

internal fun mergeScannedMetadata(previous: CatalogTrack?, scan: CatalogTrack, preserveManualUri: Boolean): CatalogTrack {
    if (previous == null || previous.id != scan.id) return scan
    fun keep(fresh: String, old: String, fallback: String): String =
        if ((fresh.isBlank() || fresh == fallback) && old.isNotBlank() && old != fallback) old else fresh
    return scan.copy(
        title = keep(scan.title, previous.title, "音频"),
        artist = keep(scan.artist, previous.artist, "未知艺术家"),
        album = keep(scan.album, previous.album, "未知专辑"),
        durationMs = scan.durationMs.takeIf { it > 0 } ?: previous.durationMs,
        artworkUri = scan.artworkUri ?: previous.artworkUri,
        playbackUri = if (preserveManualUri) previous.playbackUri ?: scan.playbackUri else scan.playbackUri,
    )
}

internal fun dropMissingCachedCover(track: CatalogTrack, exists: (String) -> Boolean): CatalogTrack =
    if (track.artworkUri?.let(exists) != false) track else track.copy(artworkUri = null)
