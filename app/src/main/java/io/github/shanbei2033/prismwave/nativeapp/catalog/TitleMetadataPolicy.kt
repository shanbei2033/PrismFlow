package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.text.Normalizer
import java.util.Locale
import org.json.JSONObject
import kotlin.math.abs

internal enum class MetadataSource { MusicBrainz, Deezer, NetEase, TheAudioDB }
internal data class TrackMetadataCandidate(
    val id: String, val title: String, val artist: String, val album: String,
    val durationMs: Long, val source: MetadataSource, val coverRef: String? = null,
    val alternateCovers: List<String> = emptyList()
)

private val trackNumber = Regex("""^\s*\d{1,3}(?:\s*[.\-–_]\s*|\s{2,})""")
private val audioSuffix = Regex("""\.(?:mp3|flac|m4a|aac|wav|opus|ogg|alac|wma)$""", RegexOption.IGNORE_CASE)
private val inexactTerms = Regex("""\b(?:live|karaoke|instrumental|remix|remaster(?:ed)?|sped up|slowed|acoustic|cover|radio edit|demo)\b""", RegexOption.IGNORE_CASE)
private val controls = Regex("[\\p{Cntrl}\\p{Cf}]")
private val unknown = setOf("unknown artist","unknown album","unknown","未知","未知艺术家","未知艺人","未知专辑","<unknown>","(unknown)")
internal fun usefulTag(value: String?): String? = value?.trim()?.takeIf {
    it.isNotBlank() && it.lowercase(Locale.ROOT) !in unknown
}
internal fun networkTitle(value: String): String? {
    // Only this track's title, never its local URI, directory, an email, or a URL.
    if (value.contains('/') || value.contains('\\') || value.contains('@') ||
        value.contains("://") || localPathHint.containsMatchIn(value.trim()) ||
        controls.containsMatchIn(value)) return null
    return usefulTag(value.replace(audioSuffix, "").replace(trackNumber, "").trim())?.takeIf {
        it.length <= 128 && if (it.codePointCount(0, it.length) == 1) Character.isLetter(it.codePointAt(0))
        else it.any(Char::isLetterOrDigit)
    }
}
private val localPathHint = Regex("""^(?:[/\\]|~[/\\]|[A-Za-z]:[/\\]|(?:file|content):)""", RegexOption.IGNORE_CASE)
internal fun networkHint(value: String?): String? = usefulTag(value)?.takeIf {
    it.length in 1..128 && !it.contains('@') && !it.contains("://") && !it.contains('\\') &&
        !localPathHint.containsMatchIn(it) && !controls.containsMatchIn(it)
}
internal fun normalizeTrackTag(value: String): String = Normalizer.normalize(value.trim(), Normalizer.Form.NFKC)
    .lowercase(Locale.ROOT).replace(Regex("""[\s\p{Pd}]+"""), " ")
    .replace(Regex("""[\p{Punct}\p{P}&&[^+&]]"""), "").trim().replace(Regex("\\s+"), " ")

private data class RankedMatch(val hit: TrackMetadataCandidate, val value: Int)
internal fun matchingTracks(
    title: String, artist: String?, album: String?, durationMs: Long, candidates: List<TrackMetadataCandidate>
): List<TrackMetadataCandidate> {
    val safeTitle = networkTitle(title) ?: return emptyList()
    val normalized = normalizeTrackTag(safeTitle)
    val knownArtist = networkHint(artist)?.let(::normalizeTrackTag)
    val knownAlbum = networkHint(album)?.let(::normalizeTrackTag)
    val strongVersion = inexactTerms.findAll(safeTitle.lowercase(Locale.ROOT)).map { it.value }.toSet()
    return candidates.mapNotNull { hit ->
        if (normalizeTrackTag(hit.title) != normalized) return@mapNotNull null
        val version = inexactTerms.findAll(hit.title.lowercase(Locale.ROOT)).map{it.value}.toSet()
        if (version != strongVersion) return@mapNotNull null
        if (knownArtist != null && knownArtist != normalizeTrackTag(hit.artist)) return@mapNotNull null
        val diff = if (durationMs > 0 && hit.durationMs > 0) abs(durationMs - hit.durationMs) else null
        if (diff != null && diff > 7_000) return@mapNotNull null
        val score = 30 + (if (knownArtist != null) 18 else 0) +
            (if (knownAlbum != null && knownAlbum == normalizeTrackTag(hit.album)) 12 else 0) +
            when { diff == null -> 0; diff <= 1_500 -> 15; diff <= 3_000 -> 10; else -> 3 }
        RankedMatch(hit, score)
    }.sortedByDescending(RankedMatch::value).map(RankedMatch::hit)
}

internal fun bestAutomaticMatch(
    title: String, artist: String?, album: String?, durationMs: Long, rows: List<TrackMetadataCandidate>
): TrackMetadataCandidate? {
    val matches = matchingTracks(title, artist, album, durationMs, rows)
    val best = matches.firstOrNull() ?: return null
    val artistKey = normalizeTrackTag(best.artist)
    val rivals = matches.filter { normalizeTrackTag(it.artist) != artistKey }
    // Do not fill an unrelated recording when the local file contains nothing but a common title.
    // A unique title result is still eligible; if unrelated same-title recordings survive the
    // duration filter, require the strongest result to be substantially closer.
    if (rivals.isNotEmpty() && (durationMs <= 0 || best.durationMs <= 0 ||
            rivals.any { it.durationMs <= 0 || abs(it.durationMs - durationMs) - abs(best.durationMs - durationMs) < 3_000 }))
        return null
    return best
}

internal fun titleMetadataRows(json: JSONObject, source: MetadataSource): List<TrackMetadataCandidate>? {
    val rows = when(source) {
        MetadataSource.MusicBrainz -> json.optJSONArray("recordings")
        MetadataSource.Deezer -> json.optJSONArray("data")
        MetadataSource.NetEase, MetadataSource.TheAudioDB -> return null // Typed, permission-gated lookup.
    } ?: return null
    val parsed = (0 until minOf(rows.length(), 24)).mapNotNull { index ->
        val row = rows.optJSONObject(index) ?: return@mapNotNull null
        val id = row.optString("id").takeIf { it.isNotBlank() } ?: return@mapNotNull null
        val title = usefulTag(row.optString("title")) ?: return@mapNotNull null
        if (source == MetadataSource.Deezer) {
            val albumData = row.optJSONObject("album")
            val name = usefulTag(row.optJSONObject("artist")?.optString("name")) ?: return@mapNotNull null
            val covers = listOf("cover_xl","cover_big","cover_medium").mapNotNull { field ->
                albumData?.optString(field)?.takeIf { it.startsWith("https://") }
            }.distinct()
            TrackMetadataCandidate(id,title,name,albumData?.optString("title").orEmpty(),
                row.optLong("duration") * 1000,source,covers.firstOrNull(),covers.drop(1))
        } else {
            val credit = row.optJSONArray("artist-credit") ?: return@mapNotNull null
            val name = buildString {
                for (i in 0 until minOf(credit.length(), 9)) {
                    val part = credit.optJSONObject(i) ?: continue
                    append(part.optString("name").ifBlank { part.optJSONObject("artist")?.optString("name").orEmpty() })
                    append(part.optString("joinphrase"))
                }
            }.trim().takeIf { it.isNotBlank() } ?: return@mapNotNull null
            val releases = row.optJSONArray("releases")
            val options = (0 until minOf(releases?.length() ?: 0, 16)).mapNotNull { releases?.optJSONObject(it) }
            val release = options.firstOrNull { it.optString("status").equals("Official", true) &&
                it.optJSONObject("release-group")?.optString("primary-type") in setOf("Album", "Single", "EP") }
                ?: options.firstOrNull { it.optString("status").equals("Official", true) } ?: options.firstOrNull()
            val releaseId = release?.optString("id")?.takeIf { it.matches(mbId) }
            val groupId = release?.optJSONObject("release-group")?.optString("id")?.takeIf { it.matches(mbId) }
            TrackMetadataCandidate(id,title,name,release?.optString("title").orEmpty(),row.optLong("length"),source,
                listOf(releaseId.orEmpty(),groupId.orEmpty()).joinToString(":").takeIf { releaseId != null || groupId != null })
        }
    }.distinctBy { it.id }
    return if (rows.length() > 0 && parsed.isEmpty()) null else parsed
}

private val mbId = Regex("[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
internal fun coverUrls(candidate: TrackMetadataCandidate): List<String> = when (candidate.source) {
    MetadataSource.Deezer -> (listOfNotNull(candidate.coverRef) + candidate.alternateCovers)
        .filter { it.startsWith("https://") }
    MetadataSource.NetEase -> listOfNotNull(candidate.coverRef?.let { publicImageUrl(it) })
    MetadataSource.TheAudioDB -> listOfNotNull(candidate.coverRef?.let { publicImageUrl(it,true) })
    MetadataSource.MusicBrainz -> {
        val (release, group) = (candidate.coverRef ?: ":").split(':', limit = 2).let { it.first() to it.getOrElse(1){""} }
        listOfNotNull(release.takeIf { it.matches(mbId) }?.let { "https://coverartarchive.org/release/$it/front-1200" },
            group.takeIf{it.matches(mbId)}?.let { "https://coverartarchive.org/release-group/$it/front-1200" })
    }
}
