package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import io.github.shanbei2033.prismwave.nativeapp.BuildConfig
import java.net.URI
import java.net.URLEncoder
import java.util.Locale
import org.json.JSONObject
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.withTimeoutOrNull

/** Only unedited data from the public genre feed enters this map. */
internal data class PublicArtworkHint(val title: String, val artist: String, val album: String, val durationMs: Long)
internal object PublicArtworkSeeds {
    private val records = object : LinkedHashMap<String, PublicArtworkHint>(128, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, PublicArtworkHint>?) = size > 768
    }
    private val deezerAlbum = Regex("""https://api\.deezer\.com/album/[0-9]{1,20}/image""")

    @Synchronized fun rememberSection(sectionId: String, tracks: List<CatalogTrack>) {
        if (!sectionId.startsWith("style-")) return
        for (track in tracks) {
            if (!track.id.startsWith("editorial:$sectionId:") || track.playbackUri != null) continue
            val link = track.artworkUri?.takeIf { it.matches(deezerAlbum) } ?: continue
            val title = networkTitle(track.title) ?: continue
            val artist = networkHint(track.artist) ?: continue
            if (title.length + artist.length > 99) continue
            records[link] = PublicArtworkHint(title, artist, networkHint(track.album).orEmpty(), track.durationMs)
        }
    }
    @Synchronized operator fun get(url: String): PublicArtworkHint? = records[url]
}

internal fun publicImageUrl(value: String, audioDb: Boolean = false): String? {
    val uri = runCatching { URI(value) }.getOrNull() ?: return null
    val host = uri.host?.lowercase(Locale.ROOT) ?: return null
    val path = uri.rawPath.orEmpty()
    val allowed = if (audioDb) host in setOf("www.theaudiodb.com","theaudiodb.com","r2.theaudiodb.com") &&
        (path.startsWith("/images/media/artist/thumb/") || path.startsWith("/images/media/album/thumb/"))
        else host.endsWith(".music.126.net")
    if (!allowed || uri.scheme != "https" || uri.port !in setOf(-1,443) || uri.rawUserInfo != null ||
        uri.rawFragment != null || uri.rawQuery != null || value.length > 512 ||
        path.endsWith("/18686200114669622.jpg") || path.endsWith("/5639395138885805.jpg") ||
        !path.replace("%3D","=",ignoreCase=true).matches(Regex("""/[A-Za-z0-9/_=-]+\.(?:jpe?g|png|webp)""",RegexOption.IGNORE_CASE))) return null
    return value
}

internal fun matchingPublicArtwork(hint: PublicArtworkHint, rows: List<CatalogTrack>): String? {
    val title = normalizeTrackTag(hint.title)
    val artist = normalizeTrackTag(hint.artist)
    if (title.isBlank() || artist.isBlank()) return null
    val album = normalizeTrackTag(hint.album)
    return rows.asSequence().filter {
        it.provider == "netease" && normalizeTrackTag(it.title) == title &&
            (normalizeTrackTag(it.artist) == artist || sameArtistEntity(hint.artist, it.artist)) &&
            (it.durationMs <= 0 || hint.durationMs <= 0 || abs(it.durationMs - hint.durationMs) <= 5_000L)
    }.sortedByDescending { album.isNotBlank() && normalizeTrackTag(it.album) == album }
        .firstNotNullOfOrNull { it.artworkUri?.let { value -> publicImageUrl(value) } }
}

internal sealed interface SupplementalArtImageResult {
    data class Found(val url: String) : SupplementalArtImageResult
    data class Failed(
        val status: Int,
        val failure: OnlineLookupFailure,
        val retryAfterMillis: Long? = null,
    ) : SupplementalArtImageResult
    data object NoMatch : SupplementalArtImageResult
    data object Unavailable : SupplementalArtImageResult
    data object Skipped : SupplementalArtImageResult
}

internal fun SupplementalArtImageResult.urlOrNull(): String? =
    (this as? SupplementalArtImageResult.Found)?.url

internal fun supplementalArtImageResponse(
    status: Int,
    body: String,
    artist: String,
    album: String?,
    retryAfter: String? = null,
    wallMilliseconds: Long = System.currentTimeMillis(),
): SupplementalArtImageResult {
    if (status != 200) return SupplementalArtImageResult.Failed(
        status = status,
        failure = onlineLookupFailure(status),
        retryAfterMillis = metadataRetryAfter(status, retryAfter, wallMilliseconds),
    )
    return try {
        parseAudioDbImage(JSONObject(body), artist, album)?.let(SupplementalArtImageResult::Found)
            ?: SupplementalArtImageResult.NoMatch
    } catch (_: Exception) {
        SupplementalArtImageResult.Failed(status, OnlineLookupFailure.PARSE)
    }
}

internal suspend fun netEaseArtRows(title: String, artist: String?): List<CatalogTrack> {
    val safe = networkTitle(title) ?: return emptyList()
    val safeArtist = networkHint(artist)
    val primaryArtist = primaryArtistHint(safeArtist)
    val base = stripTitleBracketsAndSuffixes(safe)
    val dashPair = if (safeArtist == null) splitDashArtistTitle(safe) else null
    val queries = buildList {
        if (dashPair != null) {
            add("${stripTitleBracketsAndSuffixes(dashPair.first)} ${stripTitleBracketsAndSuffixes(dashPair.second)}")
        }
        if (base.isNotBlank() && base != safe) {
            add(listOfNotNull(base, primaryArtist).joinToString(" "))
            add(listOfNotNull(safe, safeArtist).joinToString(" "))
        } else {
            add(listOfNotNull(safe, primaryArtist).joinToString(" "))
            if (safeArtist != null && safeArtist != primaryArtist) {
                add(listOfNotNull(safe, safeArtist).joinToString(" "))
            }
        }
    }.map { it.replace(Regex("\\s+"), " ").trim().take(100) }.filter(String::isNotBlank).distinct().take(2)

    val collected = mutableListOf<CatalogTrack>()
    var lastFailure: Throwable? = null
    for (term in queries) {
        val query = URLEncoder.encode(term, "UTF-8")
        val reply = requestPublicSearch("https://music.163.com/api/cloudsearch/pc?s=$query&type=1&limit=15")
        if (reply.status !in 200..299) {
            val error = MetadataHttpFailure(
                reply.status,
                onlineLookupFailure(reply.status),
                if (reply.status == 429 || reply.status == 503)
                    parseRetryAfterMilliseconds(reply.retryAfter, System.currentTimeMillis()) else null,
            )
            if (collected.isEmpty()) throw error
            lastFailure = error
            break
        }
        val result = parsePublicSearch(PublicSource.NETEASE, reply)
        if (result.failures.isNotEmpty()) {
            if (collected.isEmpty()) throw java.io.IOException("Artwork provider unavailable")
            break
        }
        val rows = result.items.map { it.track }
        collected += rows
        val asCandidates = rows.mapNotNull { row ->
            val art = row.artworkUri?.let { publicImageUrl(it) } ?: return@mapNotNull null
            TrackMetadataCandidate(row.id, row.title, row.artist, row.album, row.durationMs, MetadataSource.NetEase, art)
        }
        if (hasExactMetadataCandidate(safe, safeArtist, asCandidates)) break
    }
    if (collected.isEmpty() && lastFailure != null) throw lastFailure
    return collected.distinctBy(CatalogTrack::id)
}

/** TheAudioDB remains available only to the explicit private artwork build. */
internal object SupplementalArt {
    fun enabled(app: Context) = BuildConfig.PERSONAL_ARTWORK && OnlineMaterials.enabled(app)
    private val calls = ArrayDeque<Long>()
    private var blockedUntil = 0L
    @Synchronized private fun permit(): Boolean {
        val now = android.os.SystemClock.elapsedRealtime()
        while (calls.isNotEmpty() && now - calls.first() >= 60_000L) calls.removeFirst()
        if (calls.size >= 28 || now < blockedUntil) return false
        calls.addLast(now)
        return true
    }

    // Public v1 developer endpoint. Exact album/artist only. Do not upload local files.
    suspend fun image(app: Context, artist: String, album: String? = null): SupplementalArtImageResult {
        val a = networkHint(artist) ?: return SupplementalArtImageResult.Skipped
        val b = if (album == null) null else networkHint(album) ?: return SupplementalArtImageResult.Skipped
        if (!enabled(app)) return SupplementalArtImageResult.Skipped
        if (!permit()) return SupplementalArtImageResult.Unavailable
        val path = if (b == null) "search.php?s=" + URLEncoder.encode(a,"UTF-8")
            else "searchalbum.php?s=" + URLEncoder.encode(a,"UTF-8") + "&a=" + URLEncoder.encode(b,"UTF-8")
        return try {
            val answer = withTimeoutOrNull(3_400L) {
                requestPublicSearchQuietly("https://www.theaudiodb.com/api/v1/json/123/$path")
            } ?: return SupplementalArtImageResult.Unavailable
            if (answer.status == 429) synchronized(this) { blockedUntil = android.os.SystemClock.elapsedRealtime()+60_000L }
            if (!enabled(app)) SupplementalArtImageResult.Skipped
            else supplementalArtImageResponse(answer.status, answer.body, a, b, answer.retryAfter)
        } catch (cancelled: CancellationException) { throw cancelled }
          catch (_: Exception) { SupplementalArtImageResult.Unavailable }
    }
}

internal fun parseAudioDbImage(root: JSONObject, artist: String, album: String?): String? {
    val rows = root.optJSONArray(if (album == null) "artists" else "album") ?: return null
    val artistKey = artistPortraitKey(artist)
    if (artistKey.isBlank()) return null
    val artistMatchKeys = artistPortraitMatchKeys(artist)
    val albumKey = album?.let(::artistPortraitKey)
    val items = (0 until minOf(rows.length(), 20)).mapNotNull { rows.optJSONObject(it) }
    val exact = items.filter { row ->
        val rowArtist = row.optNonNullString("strArtist")
        val matchesArtist = artistPortraitKey(rowArtist) == artistKey ||
            (album == null && artistPortraitMatchKeys(rowArtist).any { it in artistMatchKeys })
        matchesArtist && (albumKey == null || artistPortraitKey(row.optNonNullString("strAlbum")) == albumKey)
    }
    val chosen = exact.singleOrNull() ?: if (album == null && exact.isEmpty()) {
        items.filter { row ->
            row.optNonNullString("strArtistAlternate")
                .split(',', ';', '/', '|')
                .any { alt -> alt.isNotBlank() && artistPortraitMatchKeys(alt).any { it in artistMatchKeys } }
        }.singleOrNull()
    } else null
    return chosen?.optNonNullString(if (album == null) "strArtistThumb" else "strAlbumThumb")
        ?.let { publicImageUrl(it, true) }
}
