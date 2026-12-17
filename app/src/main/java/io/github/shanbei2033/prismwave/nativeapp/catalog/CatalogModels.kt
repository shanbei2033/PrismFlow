package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.util.Locale

data class CatalogTrack(
    val id: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
    val artworkUri: String? = null,
    val playbackUri: String? = null,
    val provider: String? = null,
    val providerTrackId: String? = null,
    val isrc: String? = null
)

data class CatalogSnapshot(
    val tracks: List<CatalogTrack> = emptyList(),
    val favoriteIds: Set<String> = emptySet()
) {
    val favorites: List<CatalogTrack> get() = tracks.filter { it.id in favoriteIds }

    fun search(query: String): List<CatalogTrack> {
        val parts = query.trim().lowercase(Locale.ROOT).split(Regex("\\s+")).filter(String::isNotEmpty)
        if (parts.isEmpty()) return tracks
        return tracks.filter { track ->
            val text = "${track.title} ${track.artist} ${track.album}".lowercase(Locale.ROOT)
            parts.all { it in text }
        }
    }
}

data class CatalogImportResult(
    val snapshot: CatalogSnapshot,
    /** Number of successfully scanned documents, including previously imported URIs. */
    val imported: Int,
    val failed: Int,
    /** SAF providers can omit persistent grants or disallow tree access. */
    val warning: String? = null,
    /** Count-only diagnostics: no media name, path, tag text, or provider URI. */
    val metadata: CatalogMetadataStats = CatalogMetadataStats()
)

data class CatalogMetadataStats(
    val fallbackRecovered: Int = 0,
    val noTagsDetected: Int = 0,
    val partialTags: Int = 0,
    val lookupIssues: Int = 0,
    val readerIssues: Int = 0,
    val permissionFailures: Int = 0,
    val readFailures: Int = 0
) {
    internal operator fun plus(other: CatalogMetadataStats) = CatalogMetadataStats(
        fallbackRecovered + other.fallbackRecovered, noTagsDetected + other.noTagsDetected,
        partialTags + other.partialTags, lookupIssues + other.lookupIssues, readerIssues + other.readerIssues,
        permissionFailures + other.permissionFailures, readFailures + other.readFailures
    )
}

/** The catalog identity and playback entitlement are separate, even for the same provider. */
interface CatalogProvider {
    val id: String
    suspend fun search(query: String): List<CatalogTrack>
    suspend fun playback(track: CatalogTrack): ProviderPlaybackResult
}

sealed interface ProviderPlaybackResult {
    data class Ready(val mediaUri: String, val headers: Map<String, String> = emptyMap()) : ProviderPlaybackResult
    data class Failed(val reason: ProviderPlaybackFailure) : ProviderPlaybackResult
}

enum class ProviderPlaybackFailure { SIGN_IN, ACCESS_DENIED, NETWORK, PREVIEW_ONLY, UNAVAILABLE }

/** Only real artist/album seeds and chart candidates. Empty when no matching evidence. */
fun PublicHomeFeed.recommendFrom(seeds: List<CatalogTrack>, limit: Int = 15): List<CatalogTrack> {
    fun normalize(value: String) = value.trim().lowercase(Locale.ROOT)
    fun artists(value: String) = value.split(',', '、', '/', ';').map(::normalize)
        .filter { it.isNotBlank() && it != "未知艺术家" && it != "unknown artist" }
    val artistWeights = seeds.flatMap { artists(it.artist) }.groupingBy { it }.eachCount()
    val albums = seeds.map { normalize(it.album) }.filter { it.isNotBlank() && it !in setOf("未知专辑", "unknown album") }.toSet()
    val known = seeds.map { normalize(it.title) to normalize(it.artist) }.toSet()
    return (listOfNotNull(trending) + channels + explore).flatMap { it.tracks }
        .filter { it.playbackUri != null && (normalize(it.title) to normalize(it.artist)) !in known }
        .distinctBy { normalize(it.title) to normalize(it.artist) }
        .map { it to (artists(it.artist).sumOf { key -> artistWeights[key] ?: 0 } * 3 +
            if (normalize(it.album) in albums) 1 else 0) }
        .filter { it.second > 0 }.sortedByDescending { it.second }.take(limit.coerceIn(0, 50)).map { it.first }
}

data class CatalogSource(val id: String, val displayName: String, val uri: String, val hasPermission: Boolean)
