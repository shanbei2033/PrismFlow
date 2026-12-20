package io.github.shanbei2033.prismwave.nativeapp.ui

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.drawable.BitmapDrawable
import androidx.compose.foundation.Image
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import coil.imageLoader
import coil.request.CachePolicy
import coil.request.ImageRequest
import coil.request.SuccessResult
import io.github.shanbei2033.prismwave.nativeapp.catalog.*
import java.net.URI
import java.security.MessageDigest
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

internal val LocalArtworkOnline = compositionLocalOf { false }
private val deezerAlbumPath = Regex("""/album/\d+/image""")
private val appleSmall = Regex("""/(?:60|100|170|200|250|300|400|500|600)x\d+bb\.(?:png|jpg|jpeg)$""")

/** Same size-independent URI for Coil's disk key and Full Play. Preserve signed URLs verbatim. */
internal fun fullQualityArtwork(uri: String): String {
    val u = runCatching { URI(uri) }.getOrNull() ?: return uri
    if (u.scheme != "https" || u.rawQuery != null || u.rawUserInfo != null ||
        u.rawFragment != null || u.port !in setOf(-1,443)) return uri
    val host = u.host?.lowercase(Locale.ROOT) ?: return uri
    return when {
        // Desktop RemoteCoverStore: bare album/image returns a small thumbnail.
        host == "api.deezer.com" && deezerAlbumPath.matches(u.rawPath.orEmpty()) -> "$uri?size=xl"
        host.endsWith(".mzstatic.com") && u.rawPath.orEmpty().startsWith("/image/thumb/") ->
            uri.replace(appleSmall, "/1200x1200bb.jpg")
        else -> uri
    }
}

@Composable
internal fun RemoteArtwork(urls: List<String>, modifier: Modifier, section: String? = null) {
    if (urls.isEmpty()) return
    val app = LocalContext.current.applicationContext
    val online = LocalArtworkOnline.current
    val cacheRevision by ArtworkCache.revision.collectAsState()
    key(urls, section, cacheRevision) {
        val art by produceState<Bitmap?>(null, online, cacheRevision) {
            var loaded = ArtworkLookup.load(app, urls, section, online)
            if (loaded == null && online) {
                kotlinx.coroutines.delay(1_500L)
                loaded = ArtworkLookup.load(app, urls, section, online)
            }
            if (loaded != null || value == null) value = loaded
        }
        art?.let { bitmap ->
            val imageBitmap = remember(bitmap) { bitmap.asImageBitmap() }
            Image(imageBitmap, null, modifier, contentScale = ContentScale.Crop)
        }
    }
}

/**
 * Coil keeps encoded originals on disk, respecting origin cache headers. Probe memory/disk
 * before making even a conditional network request, including alternate sources. Save only
 * fingerprints and validated static public image paths, never a URL with query parameters.
 */
internal object ArtworkLookup {
    private val locks = Array(43) { Mutex() }
    private val maySearch = Semaphore(2)
    private val retryAfter = object : LinkedHashMap<String,Long>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String,Long>?) = size > 128
    }
    const val STORE = "editorial-artwork-v2"
    fun resetBackoff() { synchronized(retryAfter) { retryAfter.clear() } }
    private fun hash(value: String) = MessageDigest.getInstance("SHA-256")
        .digest(value.encodeToByteArray()).take(16).joinToString("") { "%02x".format(Locale.ROOT, it) }

    private fun remember(prefs: SharedPreferences, key: String, value: String) {
        if (prefs.getString(key, null) == value) return
        val edit = prefs.edit()
        val keys = prefs.all.keys
        if (keys.size >= 640) keys.take(64).forEach { edit.remove(it) }
        edit.putString(key, value).apply()
    }

    private suspend fun image(app: Context, uri: String, edge: Int, network: Boolean, software: Boolean): Bitmap? = try {
        val request = ImageRequest.Builder(app).data(uri).size(edge)
            .networkCachePolicy(if (network) CachePolicy.ENABLED else CachePolicy.DISABLED)
            .apply {
                // Full Play needs CPU pixels for palette sampling; retain a distinct memory
                // key while sharing the encoded source on disk with the Dock and cards.
                if (software) allowHardware(false).memoryCacheKey("cover-pixels:" + hash(uri) + ":$edge")
            }.build()
        val result = app.imageLoader.execute(request) as? SuccessResult
        (result?.drawable as? BitmapDrawable)?.bitmap?.takeIf { minOf(it.width,it.height) >= 32 }
    } catch (cancelled: CancellationException) { throw cancelled }
      catch (_: Exception) { null }

    private suspend fun alternate(app: Context, url: String, already: String?, fetch: suspend (String)->Bitmap?): Pair<String,Bitmap>? {
        if (!SupplementalArt.enabled(app)) return null
        val hint = PublicArtworkSeeds[url] ?: return null
        return maySearch.withPermit {
            if (!SupplementalArt.enabled(app)) return@withPermit null
            val now = android.os.SystemClock.elapsedRealtime()
            if (synchronized(retryAfter) { (retryAfter[url] ?: 0L) > now }) return@withPermit null
            val matched = try {
                withTimeoutOrNull(3_200) {
                    if (SupplementalArt.enabled(app)) matchingPublicArtwork(hint, netEaseArtRows(hint.title,hint.artist))
                    else null
                }
            } catch (cancelled: CancellationException) { throw cancelled }
              catch (_: Exception) { null }
            if (!SupplementalArt.enabled(app)) return@withPermit null
            if (matched != null && matched != already) fetch(matched)?.let {
                return@withPermit if (SupplementalArt.enabled(app)) matched to it else null
            }
            if (hint.album.isNotBlank() && SupplementalArt.enabled(app)) {
                val extra = SupplementalArt.image(app,hint.artist,hint.album).urlOrNull()
                if (extra != null && extra != already && SupplementalArt.enabled(app))
                    fetch(extra)?.let { return@withPermit if (SupplementalArt.enabled(app)) extra to it else null }
            }
            synchronized(retryAfter) { retryAfter[url] = now + 60_000L }
            null
        }
    }

    suspend fun load(app: Context, choices: List<String>, section: String?, online: Boolean, edgeOverride: Int? = null): Bitmap? =
        withContext(Dispatchers.IO) {
            try {
                val prefs = app.getSharedPreferences(STORE, Context.MODE_PRIVATE)
                val sectionKey = section?.let { "section:" + hash(it) }
                val winner = sectionKey?.let { prefs.getString(it, null) }
                val ranked = if (winner == null) choices else choices.sortedByDescending { hash(it) == winner }
                val software = edgeOverride != null
                val edge = edgeOverride?.coerceIn(32, 2048) ?: if (section != null) 1024 else 384
                fun aliasKey(url: String) = "alt:" + hash(url)
                fun alias(url: String): String? {
                    if (!SupplementalArt.enabled(app)) return null
                    val saved = prefs.getString(aliasKey(url), null) ?: return null
                    return publicImageUrl(saved) ?: publicImageUrl(saved, true)
                }
                fun routes(url: String) = listOfNotNull(alias(url), fullQualityArtwork(url),
                    url.takeUnless { software && online }).distinct()
                fun selected(url: String, bitmap: Bitmap): Bitmap {
                    if (sectionKey != null) remember(prefs, sectionKey, hash(url))
                    return bitmap
                }
                for (url in ranked) {
                    for (candidate in routes(url)) {
                        image(app, candidate, edge, false, software)?.let { return@withContext selected(url, it) }
                    }
                    PublicArtworkSeeds[url]?.let { hint ->
                        OnlineCoverFallback.cachedFileUri(app, hint.title, hint.artist)?.let { localUri ->
                            image(app, localUri, edge, false, software)?.let { return@withContext selected(url, it) }
                        }
                    }
                }
                if (!online) return@withContext null
                val origins = ranked.distinctBy { runCatching { URI(it).host }.getOrNull() }.take(3)
                val plan = (origins + ranked).distinct()
                for ((index,url) in plan.withIndex()) {
                    val bitmap = locks[Math.floorMod(url.hashCode(),locks.size)].withLock {
                        for (candidate in routes(url)) {
                            image(app,candidate,edge,false,software)?.let { return@withLock it }
                        }
                        suspend fun fetch(candidate: String): Bitmap? =
                            withTimeoutOrNull(if (edge > 512) 4_500L else 3_500L) { image(app,candidate,edge,true,software) }
                        val primary = fullQualityArtwork(url)
                        val saved = alias(url)
                        if (saved != null && SupplementalArt.enabled(app)) {
                            fetch(saved)?.takeIf { SupplementalArt.enabled(app) }?.let { return@withLock it }
                        }
                        fetch(primary)?.let { return@withLock it }
                        if (index < 3 && SupplementalArt.enabled(app)) {
                            alternate(app,url,saved,::fetch)?.let { (alternative, art) ->
                                remember(prefs,aliasKey(url),alternative)
                                return@withLock art
                            }
                        }
                        if (primary != url) fetch(url)?.let { return@withLock it }
                        val hint = PublicArtworkSeeds[url]
                        if (hint != null && index < 3) {
                            val fallbackFile = OnlineCoverFallback.resolve(app, hint.title, hint.artist, hint.album, hint.durationMs)
                            if (fallbackFile != null) image(app, fallbackFile, edge, false, software) else null
                        } else null
                    }
                    if (bitmap != null) return@withContext selected(url,bitmap)
                }
                null
            } catch (cancelled: CancellationException) { throw cancelled }
              catch (_: Exception) { null }
        }
}
