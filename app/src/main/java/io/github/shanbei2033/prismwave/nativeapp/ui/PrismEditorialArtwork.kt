package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import java.net.URI
import java.util.Locale

private fun editorialHost(uri: String): String? = runCatching {
    val parsed = URI(uri)
    if (!parsed.scheme.equals("https", ignoreCase = true) || parsed.rawUserInfo != null) null
    else parsed.host?.lowercase(Locale.ROOT)?.takeIf { it.isNotBlank() }
}.getOrNull()

private fun editorialProvider(host: String): String = when {
    host == "deezer.com" || host.endsWith(".deezer.com") || host == "dzcdn.net" || host.endsWith(".dzcdn.net") -> "deezer"
    host == "audius.co" || host.endsWith(".audius.co") -> "audius"
    host == "mzstatic.com" || host.endsWith(".mzstatic.com") -> "itunes"
    else -> host
}

/** Explicit art wins initially; then alternate origins before repeating any one service. */
internal fun variedArtworkCandidates(primary: String?, candidates: List<String>, limit: Int = 6): List<String> {
    val cap = limit.coerceIn(0, 8)
    if (cap == 0) return emptyList()
    val series = (listOfNotNull(primary) + candidates).map(String::trim).distinct().asSequence()
        .mapNotNull { cover -> editorialHost(cover)?.let { cover to editorialProvider(it) } }.take(96).toList()
    val bySource = series.groupBy({ it.second }, { it.first }).values
    val result = ArrayList<String>(cap)
    for (i in 0 until cap) {
        for (group in bySource) {
            val url = group.getOrNull(i) ?: continue
            result.add(url)
            if (result.size == cap) return result
        }
    }
    return result
}

@Composable
internal fun PrismEditorialArtwork(
    id: String,
    choices: List<String>,
    modifier: Modifier,
    variant: Int,
    allowSyncDiskLookup: Boolean = false,
) {
    Box(modifier.clip(RoundedCornerShape(18.dp))) {
        RemoteArtwork(
            urls = choices,
            modifier = Modifier.matchParentSize(),
            section = id,
            allowSyncDiskLookup = allowSyncDiskLookup,
        ) {
            AbstractCover(Modifier.matchParentSize(), variant)
        }
    }
}

internal data class PrismAlbumGroup(val key: String, val title: String, val artist: String, val artwork: String?, val tracks: List<PrismTrack>)

/** Key includes artist to avoid collapsing unrelated albums with the same display name. */
internal fun albumsForLibrary(tracks: List<PrismTrack>): List<PrismAlbumGroup> = tracks.asSequence()
    .filter { it.album.isNotBlank() && !it.album.equals("unknown", ignoreCase = true) &&
        !it.album.equals("unknown album", ignoreCase = true) && !it.album.equals("未知专辑") }
    .groupBy { it.album.trim().lowercase(Locale.ROOT) + "\u001f" + it.artist.trim().lowercase(Locale.ROOT) }
    .map { (key, group) ->
        val first = group.first()
        PrismAlbumGroup(key, first.album.trim(), first.artist.trim(), group.firstNotNullOfOrNull {
            it.artworkUri?.takeIf(String::isNotBlank)
        }, group)
    }.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.title })
