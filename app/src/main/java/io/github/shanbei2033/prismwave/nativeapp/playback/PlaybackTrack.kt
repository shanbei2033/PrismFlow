package io.github.shanbei2033.prismwave.nativeapp.playback

import android.net.Uri
import android.os.Bundle
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Locale

data class PlaybackTrack(
    val id: String,
    val title: String,
    val artist: String,
    val album: String,
    val uri: String,
    val artworkUri: String? = null,
    val durationMs: Long = 0L
)

enum class PlaybackRepeatMode { OFF, ONE, ALL }

data class PlaybackUiState(
    val queue: List<PlaybackTrack> = emptyList(),
    val currentIndex: Int = -1,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val isPlaying: Boolean = false,
    val shuffleEnabled: Boolean = false,
    val repeatMode: PlaybackRepeatMode = PlaybackRepeatMode.OFF,
    val loading: Boolean = false,
    val error: String? = null,
    val connected: Boolean = false,
    val canSeek: Boolean = false,
    val canSkipPrevious: Boolean = false,
    val canSkipNext: Boolean = false,
    val nextMediaItemIndex: Int = -1,
) {
    val currentTrack: PlaybackTrack? get() = queue.getOrNull(currentIndex)
    val mode: PlaybackMode
        get() = PlaybackMode.fromFlags(when (repeatMode) {
            PlaybackRepeatMode.OFF -> Player.REPEAT_MODE_OFF
            PlaybackRepeatMode.ONE -> Player.REPEAT_MODE_ONE
            PlaybackRepeatMode.ALL -> Player.REPEAT_MODE_ALL
        }, shuffleEnabled)
}

private const val DurationMetadataKey = "io.github.shanbei2033.prismwave.nativeapp.duration_ms"
internal const val VIRTUAL_ONLINE_SCHEME = "online"

internal fun isVirtualOnlineUri(uri: String?): Boolean =
    uri?.startsWith("$VIRTUAL_ONLINE_SCHEME://", ignoreCase = true) == true

internal val PlaybackTrack.isVirtualOnline: Boolean
    get() = isVirtualOnlineUri(uri)

internal fun virtualOnlineUri(
    trackId: String,
    provider: String? = null,
    providerTrackId: String? = null,
): String {
    val safeHost = provider?.trim()?.lowercase(Locale.ROOT)
        ?.takeIf { it.matches(Regex("[a-z0-9-]+")) }
        ?: "resolve"
    val safeSegment = providerTrackId?.trim()?.takeIf(String::isNotBlank)
        ?.let { URLEncoder.encode(it, "UTF-8") }
        ?: "track"
    val encodedId = URLEncoder.encode(trackId, "UTF-8")
    return "$VIRTUAL_ONLINE_SCHEME://$safeHost/$safeSegment?tid=$encodedId"
}

internal fun extractVirtualOnlineTrackId(uriString: String): String? {
    val parsed = runCatching { URI(uriString) }.getOrNull() ?: return null
    if (!parsed.scheme.equals(VIRTUAL_ONLINE_SCHEME, ignoreCase = true)) return null
    val query = parsed.rawQuery ?: return null
    for (pair in query.split('&')) {
        val eq = pair.indexOf('=')
        if (eq > 0 && pair.substring(0, eq) == "tid") {
            return runCatching { URLDecoder.decode(pair.substring(eq + 1), "UTF-8") }.getOrNull()
                ?.takeIf(String::isNotBlank)
        }
    }
    return null
}

internal data class ResolvedOnlineMedia(
    val url: String,
    val headers: Map<String, String> = emptyMap(),
)

/**
 * Process-wide bridge allowing Media3's [NativeAudioCache] DataSource to transparently resolve
 * queued `online://` tracks on-demand (on skip, Up Next tap, auto-advance, or lock-screen Next).
 */
internal object OnlineMediaResolverBridge {
    private val streamHeaders = object : LinkedHashMap<String, Map<String, String>>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Map<String, String>>?): Boolean = size > 256
    }

    @Volatile
    var resolver: (suspend (trackId: String, virtualUri: String) -> ResolvedOnlineMedia?)? = null

    @Volatile
    var cacheKeySuffixProvider: (() -> String)? = null

    fun canonicalTrackCacheKey(trackId: String): String {
        val suffix = cacheKeySuffixProvider?.invoke()?.takeIf(String::isNotBlank) ?: "default"
        return "track:$trackId:$suffix"
    }

    fun rememberHeaders(url: String, headers: Map<String, String>) {
        if (url.isBlank() || headers.isEmpty()) return
        synchronized(streamHeaders) {
            streamHeaders[url] = LinkedHashMap(headers)
        }
    }

    fun headersFor(url: String): Map<String, String> = synchronized(streamHeaders) {
        streamHeaders[url]?.let(::LinkedHashMap) ?: emptyMap()
    }

    fun clearHeaders() {
        synchronized(streamHeaders) { streamHeaders.clear() }
    }

    suspend fun resolve(trackId: String, virtualUri: String): ResolvedOnlineMedia? =
        resolver?.invoke(trackId, virtualUri)?.also { resolved ->
            rememberHeaders(resolved.url, resolved.headers)
        }
}

internal fun isSupportedMediaUri(uri: Uri): Boolean = when (uri.scheme) {
    "content" -> !uri.authority.isNullOrBlank()
    "https" -> !uri.host.isNullOrBlank() && uri.userInfo == null
    VIRTUAL_ONLINE_SCHEME -> !uri.host.isNullOrBlank()
    else -> false
}

internal fun PlaybackTrack.toMediaItem(): MediaItem {
    val metadata = MediaMetadata.Builder()
        .setTitle(title)
        .setArtist(artist)
        .setAlbumTitle(album)
        .setExtras(Bundle().apply { putLong(DurationMetadataKey, durationMs.coerceAtLeast(0L)) })
        .apply {
            artworkUri?.let(Uri::parse)
                ?.takeIf { !it.scheme.equals(VIRTUAL_ONLINE_SCHEME, ignoreCase = true) && isSupportedMediaUri(it) }
                ?.let { setArtworkUri(it) }
        }
        .build()
    return MediaItem.Builder()
        .setMediaId(id)
        .setUri(uri)
        .apply {
            if (!uri.startsWith("content://", ignoreCase = true) && id.isNotBlank()) {
                setCustomCacheKey(OnlineMediaResolverBridge.canonicalTrackCacheKey(id))
            }
        }
        .setMediaMetadata(metadata)
        .build()
}

internal fun MediaItem.toPlaybackTrack(known: PlaybackTrack? = null): PlaybackTrack {
    val metadata = mediaMetadata
    val extras = metadata.extras
    val duration = if (extras != null && extras.containsKey(DurationMetadataKey)) {
        extras.getLong(DurationMetadataKey)
    } else known?.durationMs ?: 0L
    return PlaybackTrack(
        id = mediaId,
        title = metadata.title?.toString() ?: known?.title.orEmpty(),
        artist = metadata.artist?.toString() ?: known?.artist.orEmpty(),
        album = metadata.albumTitle?.toString() ?: known?.album.orEmpty(),
        uri = localConfiguration?.uri?.toString() ?: known?.uri.orEmpty(),
        artworkUri = metadata.artworkUri?.toString() ?: known?.artworkUri,
        durationMs = duration.coerceAtLeast(0L)
    )
}
