package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import java.net.URI
import java.util.Locale

private data class ArtworkHostTier(val tier: Int, val provider: String)

private fun artworkHostTier(host: String): ArtworkHostTier = when {
    host == "music.126.net" || host.endsWith(".126.net") -> ArtworkHostTier(0, "netease")
    host == "y.gtimg.cn" || host.endsWith(".gtimg.cn") -> ArtworkHostTier(0, "qq")
    host == "mzstatic.com" || host.endsWith(".mzstatic.com") -> ArtworkHostTier(0, "itunes")
    host == "kuwo.cn" || host.endsWith(".kuwo.cn") -> ArtworkHostTier(0, "kuwo")
    host == "kugou.com" || host.endsWith(".kugou.com") -> ArtworkHostTier(0, "kugou")
    host == "migu.cn" || host.endsWith(".migu.cn") -> ArtworkHostTier(0, "migu")
    host == "joox.com" || host.endsWith(".joox.com") -> ArtworkHostTier(0, "joox")
    host == "gdstudio.xyz" || host.endsWith(".gdstudio.xyz") ||
        host == "gdstudio.org" || host.endsWith(".gdstudio.org") -> ArtworkHostTier(0, "gdstudio")
    host == "deezer.com" || host.endsWith(".deezer.com") ||
        host == "dzcdn.net" || host.endsWith(".dzcdn.net") -> ArtworkHostTier(2, "deezer")
    host == "audius.co" || host.endsWith(".audius.co") || host.contains("audius") -> ArtworkHostTier(2, "audius")
    host == "scdn.co" || host.endsWith(".scdn.co") ||
        host == "spotify.com" || host.endsWith(".spotify.com") -> ArtworkHostTier(2, "spotify")
    else -> ArtworkHostTier(1, host)
}

private fun isSafeLocalFileArtworkUri(raw: String): Boolean {
    if (!raw.startsWith("file://", ignoreCase = true)) return false
    val parsed = runCatching { URI(raw) }.getOrNull() ?: return false
    if (!parsed.scheme.equals("file", ignoreCase = true)) return false
    if (!parsed.rawAuthority.isNullOrEmpty() || parsed.rawQuery != null || parsed.rawFragment != null) return false
    val path = parsed.path ?: return false
    return path.startsWith("/") && path.length > 1 && !path.split('/').any { it == ".." }
}

private fun editorialHost(uri: String): String? = runCatching {
    val parsed = URI(uri)
    if (!parsed.scheme.equals("https", ignoreCase = true) || parsed.rawUserInfo != null) null
    else parsed.host?.lowercase(Locale.ROOT)?.takeIf { it.isNotBlank() }
}.getOrNull()

/** Returns true for safe local `file://` covers and Tier-0 China-fast CDN hosts. */
internal fun isChinaFastArtworkUrl(raw: String?): Boolean {
    val trimmed = raw?.trim()?.takeIf(String::isNotEmpty) ?: return false
    if (isSafeLocalFileArtworkUri(trimmed)) return true
    val normalized = if (trimmed.startsWith("http://", ignoreCase = true)) {
        "https://" + trimmed.substring(7)
    } else trimmed
    val host = editorialHost(normalized) ?: return false
    return artworkHostTier(host).tier == 0
}

/**
 * China-first multi-origin editorial candidate ordering matching iOS `prismVariedArtworkCandidates`:
 * local `file://` FIRST -> Tier-0 China-fast CDN (`music.126.net`, `y.gtimg.cn`, `mzstatic.com`,
 * `kuwo.cn`, `kugou.com`, `migu.cn`, `joox.com`) -> Tier-1 general -> Tier-2 slow overseas
 * (`deezer.com`, `dzcdn.net`, `audius.co`, `scdn.co`). Round-robins providers within each tier.
 */
internal fun variedArtworkCandidates(primary: String?, candidates: List<String>, limit: Int = 6): List<String> {
    val cap = limit.coerceIn(0, 8)
    if (cap == 0) return emptyList()

    val orderedInput = (listOfNotNull(primary) + candidates).take(96)
    val seen = LinkedHashSet<String>()
    val localCandidates = ArrayList<String>()
    val tierGrouped = arrayOf(
        LinkedHashMap<String, MutableList<String>>(),
        LinkedHashMap<String, MutableList<String>>(),
        LinkedHashMap<String, MutableList<String>>(),
    )

    for (raw in orderedInput) {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) continue
        if (isSafeLocalFileArtworkUri(trimmed)) {
            if (seen.add(trimmed)) localCandidates.add(trimmed)
            continue
        }
        val normalized = if (trimmed.startsWith("http://", ignoreCase = true)) {
            val upgraded = "https://" + trimmed.substring(7)
            val host = editorialHost(upgraded)
            if (host != null && artworkHostTier(host).tier == 0) upgraded else continue
        } else {
            trimmed
        }
        val host = editorialHost(normalized) ?: continue
        if (!seen.add(normalized)) continue
        val info = artworkHostTier(host)
        tierGrouped[info.tier].getOrPut(info.provider) { ArrayList() }.add(normalized)
    }

    val result = ArrayList<String>(cap)
    for (local in localCandidates) {
        result.add(local)
        if (result.size == cap) return result
    }
    for (grouped in tierGrouped) {
        if (grouped.isEmpty()) continue
        val groups = grouped.values
        for (i in 0 until cap) {
            for (group in groups) {
                val url = group.getOrNull(i) ?: continue
                result.add(url)
                if (result.size == cap) return result
            }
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
    rescueTitle: String? = null,
    rescueArtist: String? = null,
    rescueAlbum: String? = null,
    rescueDurationMs: Long = 0L,
) {
    Box(modifier.clip(RoundedCornerShape(18.dp))) {
        RemoteArtwork(
            urls = choices,
            modifier = Modifier.matchParentSize(),
            section = id,
            allowSyncDiskLookup = allowSyncDiskLookup,
            rescueTitle = rescueTitle,
            rescueArtist = rescueArtist,
            rescueAlbum = rescueAlbum,
            rescueDurationMs = rescueDurationMs,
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
