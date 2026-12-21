package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.text.Normalizer
import java.util.Locale

internal data class HomeRecommendations(val tracks: List<CatalogTrack>, val fromLibrary: Boolean)

private fun normalized(text: String) = Normalizer.normalize(text, Normalizer.Form.NFKC)
    .trim().lowercase(Locale.ROOT).replace(Regex("\\s+"), " ")

private fun artistNames(text: String) = text.split(',', '，', '、', '/', ';', '；', '&', '＆')
    .map(::normalized)
    .filterNot { it in setOf("", "未知艺术家", "未知藝術家", "未知藝人", "unknown artist") }
    .toSet()

private fun trackKeys(track: CatalogTrack): Set<String> = buildSet {
    val title = normalized(track.title)
    val people = artistNames(track.artist)
    if (title.isNotEmpty() && people.isNotEmpty()) add("song:$title:${people.sorted().joinToString("|")}")
    val provider = track.provider?.let(::normalized)
    val providerId = track.providerTrackId
    if (!provider.isNullOrBlank() && !providerId.isNullOrBlank()) add("provider:$provider:$providerId")
    // Editorial IDs are stable for this feed; SAF IDs also distinguish unknown performers.
    if (isEmpty()) add("id:${track.id}")
}

private fun distinctSongs(items: Iterable<CatalogTrack>): List<CatalogTrack> {
    val seen = HashSet<String>()
    return items.filter { item ->
        val keys = trackKeys(item)
        if (keys.any(seen::contains)) false else { seen.addAll(keys); true }
    }
}

private fun albumName(track: CatalogTrack) = normalized(track.album)
    .takeUnless { it in setOf("", "未知专辑", "未知專輯", "unknown album") }

private fun isHomePlayable(track: CatalogTrack): Boolean =
    track.playbackUri != null || track.provider in SupportedOnlineProviders || track.id.startsWith("editorial:")

private data class HomeCandidate(val track: CatalogTrack, val score: Int, val fromLibrary: Boolean)

private fun recommendationTasteBand(score: Int): Int = when {
    score >= 50 -> 2
    score > 0 -> 1
    score == 0 -> 0
    else -> -1
}

private fun recommendationTieHash(id: String, batch: Int): Int {
    val mixed = ("$id:$batch").hashCode().rotateLeft(13) xor (id.hashCode() * (batch + 31))
    return mixed xor (mixed ushr 16)
}

/**
 * Like the desktop's Discover mix, prefer distinct editorial/style songs outside Today's Trending.
 * Only actual playable sources enter the carousel. All library matching runs on-device.
 */
internal fun mixHomeRecommendations(
    feed: PublicHomeFeed?,
    library: CatalogSnapshot,
    history: List<CatalogTrack>,
    online: Boolean,
    batch: Int = 0,
    previous: Set<String> = emptySet(),
    limit: Int = 7
): HomeRecommendations {
    val count = limit.coerceIn(0, 15)
    val playableLibrary = distinctSongs(library.tracks.filter { it.playbackUri?.startsWith("content:") == true })
    val taste = HashMap<String, Int>()
    val albums = HashSet<String>()
    fun seed(tracks: Iterable<CatalogTrack>, weight: Int) {
        tracks.forEach { track ->
            artistNames(track.artist).forEach { key -> taste[key] = ((taste[key] ?: 0) + weight).coerceAtMost(80) }
            albumName(track)?.let(albums::add)
        }
    }
    if (playableLibrary.isNotEmpty()) {
        seed(playableLibrary, 1)
        seed(library.favorites, 3)
        seed(history.take(20), 2)
    }
    val known = playableLibrary.flatMap(::trackKeys).toSet()
    val chart = feed?.trending?.tracks.orEmpty()
    val chartKeys = chart.flatMap(::trackKeys).toSet()
    val discovery = if (online) distinctSongs(
        (feed?.explore.orEmpty() + feed?.channels.orEmpty()).flatMap { it.tracks }.filter(::isHomePlayable)
    ).filter { row -> trackKeys(row).none { it in chartKeys || it in known } } else emptyList()

    val recent = history.take(15).flatMap(::trackKeys).toSet()
    val candidates = (discovery.map { track ->
        val fit = artistNames(track.artist).sumOf { taste[it] ?: 0 } * 3 + if (albumName(track) in albums) 1 else 0
        HomeCandidate(track, if (fit > 0) 50 + fit else 0, fit > 0)
    } + playableLibrary.map { track ->
        // When the catalog has no matching artist, prefer rediscovering a less-recent local track.
        HomeCandidate(track, 12 + (if (track.id in library.favoriteIds) 2 else 0) -
            (if (trackKeys(track).any(recent::contains)) 5 else 0), true)
    }).toMutableList()
    // Last resort feeds may contain only the chart. Never show an empty section if a valid source exists.
    if (online && candidates.size < count) {
        val seen = candidates.flatMap { trackKeys(it.track) }.toSet() + known
        candidates += distinctSongs(chart.filter(::isHomePlayable)).filter { row ->
            trackKeys(row).none(seen::contains)
        }.map { HomeCandidate(it, -1, false) }
    }
    val ranked = if (batch > 0 && previous.isNotEmpty()) {
        // On explicit "换一批" refreshes, rank all unseen tracks strictly ahead of previously shown
        // tracks while keeping broad taste bands + deterministic per-batch shuffling so distinct
        // taste scores never pin the first 6 slots forever.
        candidates.sortedWith(
            compareBy<HomeCandidate> { it.track.id in previous }
                .thenByDescending { recommendationTasteBand(it.score) }
                .thenBy { recommendationTieHash(it.track.id, batch) },
        )
    } else {
        candidates.sortedWith(
            compareByDescending<HomeCandidate> { Math.floorDiv(it.score, 5) }
                .thenBy { it.track.id in previous }
                .thenByDescending { it.score }
                .thenBy { recommendationTieHash(it.track.id, batch) },
        )
    }
    val chosen = ArrayList<HomeCandidate>(count)
    val seen = HashSet<String>()
    val artists = HashMap<String, Int>()
    for (maxPerArtist in listOf(2, Int.MAX_VALUE)) {
        for (candidate in ranked) {
            if (chosen.size == count) break
            val keys = trackKeys(candidate.track)
            val names = artistNames(candidate.track.artist)
            if (keys.any(seen::contains) || names.any { (artists[it] ?: 0) >= maxPerArtist }) continue
            chosen += candidate
            seen.addAll(keys)
            names.forEach { artists[it] = (artists[it] ?: 0) + 1 }
        }
    }
    return HomeRecommendations(chosen.map { it.track }, chosen.any { it.fromLibrary })
}

internal data class HomeRails(val channels: List<PublicHomeSection>, val explore: List<PublicHomeSection>)

private data class ChannelTheme(val zh: String, val tw: String, val en: String, val detailZh: String, val detailTw: String, val detailEn: String) {
    fun title(lang: String) = when (lang) { "zh-Hans" -> zh; "zh-Hant" -> tw; else -> en }
    fun detail(lang: String) = when (lang) { "zh-Hans" -> detailZh; "zh-Hant" -> detailTw; else -> detailEn }
}
private val channelThemes = mapOf(
    "style-ambient" to ChannelTheme("留白时刻", "留白時刻", "Quiet Corner", "氛围音乐，给自己一点留白", "氛圍音樂，給自己一點留白", "Ambient tracks with room to breathe"),
    "style-electronic" to ChannelTheme("电子夜航", "電子夜航", "Night Drive", "电子和合成器节拍", "電子與合成器節拍", "Electronic music and synth-driven rhythms"),
    "style-hiphop" to ChannelTheme("街头节拍", "街頭節拍", "Street Rhythms", "说唱与嘻哈节拍", "說唱與嘻哈節拍", "Rap and hip-hop beats"),
    "style-indie" to ChannelTheme("独立放映室", "獨立放映室", "Indie Corner", "探索独立音乐人的声音", "探索獨立音樂人的聲音", "Discover independent voices"),
    "style-jazz" to ChannelTheme("爵士小馆", "爵士小館", "Jazz Room", "爵士与即兴", "爵士與即興", "Jazz and improvisation")
)

/**
 * Assign a recording to the narrowest relevant rail first. Chart, album and artist views
 * keep their own editorial order. This removes overlap without removing unique tracks.
 */
internal fun PublicHomeFeed.distinctRails(language: String): HomeRails {
    val claimed = HashSet<String>()
    val playable = LinkedHashMap<String, CatalogTrack>()
    (explore + channels).flatMap { it.tracks }.filter(::isHomePlayable).forEach { track ->
        trackKeys(track).forEach { key -> playable.putIfAbsent(key, track) }
    }
    fun take(section: PublicHomeSection): PublicHomeSection? {
        // Avoid losing a published playable copy when an earlier metadata-only card is allocated.
        val rows = section.tracks.map { row ->
            if (!isHomePlayable(row)) trackKeys(row).firstNotNullOfOrNull(playable::get) ?: row else row
        }
        val unique = distinctSongs(rows).filter { row -> trackKeys(row).none(claimed::contains) }
        if (unique.isEmpty()) return null
        unique.forEach { claimed.addAll(trackKeys(it)) }
        return section.copy(tracks = unique)
    }
    val themedSources = explore.filter { source ->
        source.id in channelThemes && distinctSongs(source.tracks.filter(::isHomePlayable)).size >= 2
    }
    val newChannels = themedSources.mapNotNull { source ->
        val theme = channelThemes.getValue(source.id)
        take(source)?.copy(title = theme.title(language), subtitle = theme.detail(language))
    }
    val restExplore = explore.filter { source -> themedSources.none { it.id == source.id } }.mapNotNull(::take)
    val original = channels.sortedBy { it.tracks.size }.mapNotNull(::take).associateBy { it.id }
    return HomeRails(newChannels + channels.mapNotNull { original[it.id] }, restExplore)
}
