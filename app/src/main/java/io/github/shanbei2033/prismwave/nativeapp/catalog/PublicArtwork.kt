package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.net.Uri
import android.util.AtomicFile
import io.github.shanbei2033.prismwave.nativeapp.BuildConfig
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import org.json.JSONObject
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** Only unedited data from the public feed/search enters this map. */
internal data class PublicArtworkHint(val title: String, val artist: String, val album: String, val durationMs: Long)
internal object PublicArtworkSeeds {
    private val records = object : LinkedHashMap<String, PublicArtworkHint>(128, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, PublicArtworkHint>?) = size > 1024
    }

    @Synchronized fun rememberSection(@Suppress("UNUSED_PARAMETER") sectionId: String, tracks: List<CatalogTrack>) {
        rememberTracks(tracks)
    }

    @Synchronized fun rememberTracks(tracks: List<CatalogTrack>) {
        for (track in tracks) {
            if (track.playbackUri?.startsWith("content:") == true) continue
            if (track.id.startsWith("local:") || track.id.startsWith("saf:")) continue
            val isPublic = track.id.startsWith("editorial:") || !track.provider.isNullOrBlank()
            if (!isPublic) continue
            val title = networkTitle(track.title) ?: continue
            val artist = networkHint(track.artist) ?: continue
            if (title.length + artist.length > 110) continue
            val hint = PublicArtworkHint(title, artist, networkHint(track.album).orEmpty(), track.durationMs)
            track.artworkUri?.takeIf { it.startsWith("https://", ignoreCase = true) }?.let { link ->
                records[link] = hint
            }
            records["track:${track.id}"] = hint
        }
    }
    @Synchronized operator fun get(urlOrKey: String): PublicArtworkHint? = records[urlOrKey]
}

internal object OnlineCoverFallback {
    private const val DIR_NAME = "online-cover-fallback-v1"
    private const val HD_RESCUE_BUDGET_MS = 2_600L
    private const val HD_RESCUE_GRACE_MS = 250L
    private const val HD_NEGATIVE_TTL_MS = 60_000L
    private val hdRescueScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val negativeCache = object : LinkedHashMap<String, Long>(64, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?) = size > 256
    }
    private val hdUrlCache = object : LinkedHashMap<String, String>(64, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?) = size > 256
    }
    private val hdNegativeCache = object : LinkedHashMap<String, Long>(64, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?) = size > 256
    }
    private val hdInFlight = ConcurrentHashMap<String, Deferred<String?>>()

    private fun monotonicNowMs(): Long = System.nanoTime() / 1_000_000L

    private fun cacheKey(title: String, artist: String?): String {
        val raw = "${normalizeTrackTag(title)}|${artist?.let(::primaryArtistHint)?.let(::normalizeTrackTag).orEmpty()}"
        return MessageDigest.getInstance("SHA-256").digest(raw.encodeToByteArray())
            .joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 255) }
    }

    private fun hdRescueKey(title: String, artist: String?): String {
        val base = stripTitleBracketsAndSuffixes(title).ifBlank { title }
        val versions = ttmlVersionTags(title).sorted().joinToString(",")
        val raw = "${normalizeTrackTag(base)}|$versions|${artist?.let(::primaryArtistHint)?.let(::normalizeTrackTag).orEmpty()}"
        return MessageDigest.getInstance("SHA-256").digest(raw.encodeToByteArray())
            .joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 255) }
    }

    fun clearNegativeCache() {
        synchronized(negativeCache) { negativeCache.clear() }
        synchronized(hdNegativeCache) { hdNegativeCache.clear() }
    }

    fun clearHighResCache() {
        synchronized(hdUrlCache) { hdUrlCache.clear() }
        synchronized(hdNegativeCache) { hdNegativeCache.clear() }
    }

    /**
     * China-fast HD cover rescue for overseas/Deezer/Trends tracks whose cover fails or decodes < 600px.
     * Single-flight coalesced per normalized (title, artist) with a <= 2.6s concurrent race across:
     * Apple iTunes (1200x1200bb.jpg) + NetEase (original >= 1000px) + QQ Music (800x800).
     */
    suspend fun resolveHighResCover(
        track: CatalogTrack,
        budgetMs: Long = HD_RESCUE_BUDGET_MS,
        itunesLookup: suspend (PublicArtworkHint) -> String? = ::defaultItunesHighResCover,
        netEaseLookup: suspend (PublicArtworkHint) -> String? = ::defaultNetEaseHighResCover,
        qqLookup: suspend (PublicArtworkHint) -> String? = ::defaultQqHighResCover,
    ): String? = resolveHighResCover(
        title = track.title,
        artist = track.artist,
        album = track.album,
        durationMs = track.durationMs,
        budgetMs = budgetMs,
        itunesLookup = itunesLookup,
        netEaseLookup = netEaseLookup,
        qqLookup = qqLookup,
    )

    suspend fun resolveHighResCover(
        title: String,
        artist: String?,
        album: String? = null,
        durationMs: Long = 0L,
        budgetMs: Long = HD_RESCUE_BUDGET_MS,
        itunesLookup: suspend (PublicArtworkHint) -> String? = ::defaultItunesHighResCover,
        netEaseLookup: suspend (PublicArtworkHint) -> String? = ::defaultNetEaseHighResCover,
        qqLookup: suspend (PublicArtworkHint) -> String? = ::defaultQqHighResCover,
    ): String? {
        val safeTitle = networkTitle(title) ?: return null
        val safeArtist = networkHint(artist)
        val safeAlbum = networkHint(album).orEmpty()
        val key = hdRescueKey(safeTitle, safeArtist)
        synchronized(hdUrlCache) { hdUrlCache[key] }?.let { return it }
        val now = monotonicNowMs()
        if (synchronized(hdNegativeCache) { (hdNegativeCache[key] ?: 0L) > now }) return null

        val hint = PublicArtworkHint(safeTitle, safeArtist.orEmpty(), safeAlbum, durationMs.coerceAtLeast(0L))
        val created = hdRescueScope.async(start = CoroutineStart.LAZY) {
            val outcome = raceHighResCoverProvidersWithOutcome(
                hint = hint,
                budgetMs = budgetMs.coerceIn(250L, 4_000L),
                itunesLookup = itunesLookup,
                netEaseLookup = netEaseLookup,
                qqLookup = qqLookup,
            )
            if (outcome.url != null) {
                synchronized(hdUrlCache) { hdUrlCache[key] = outcome.url }
                synchronized(hdNegativeCache) { hdNegativeCache.remove(key) }
            } else if (!outcome.timedOut && !outcome.hadTransientError) {
                synchronized(hdNegativeCache) { hdNegativeCache[key] = monotonicNowMs() + HD_NEGATIVE_TTL_MS }
            }
            outcome.url
        }
        val existing = hdInFlight.putIfAbsent(key, created)
        if (existing != null) {
            created.cancel()
            return try {
                existing.await()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
        }
        created.invokeOnCompletion { hdInFlight.remove(key, created) }
        created.start()
        return try {
            created.await()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
    }

    internal data class HighResCoverCandidate(val url: String, val confidence: Int)
    internal data class HighResCoverRaceOutcome(
        val url: String?,
        val timedOut: Boolean,
        val hadTransientError: Boolean = false,
    )
    private data class HighResProviderReply(
        val isTopTier: Boolean,
        val candidate: HighResCoverCandidate?,
        val hadError: Boolean,
    )

    internal suspend fun raceHighResCoverProviders(
        hint: PublicArtworkHint,
        budgetMs: Long = HD_RESCUE_BUDGET_MS,
        itunesLookup: suspend (PublicArtworkHint) -> String?,
        netEaseLookup: suspend (PublicArtworkHint) -> String?,
        qqLookup: suspend (PublicArtworkHint) -> String?,
    ): String? = raceHighResCoverProvidersWithOutcome(
        hint = hint,
        budgetMs = budgetMs,
        itunesLookup = itunesLookup,
        netEaseLookup = netEaseLookup,
        qqLookup = qqLookup,
    ).url

    private suspend fun raceHighResCoverProvidersWithOutcome(
        hint: PublicArtworkHint,
        budgetMs: Long,
        itunesLookup: suspend (PublicArtworkHint) -> String?,
        netEaseLookup: suspend (PublicArtworkHint) -> String?,
        qqLookup: suspend (PublicArtworkHint) -> String?,
    ): HighResCoverRaceOutcome {
        val outcome = withTimeoutOrNull(budgetMs) {
            coroutineScope {
                val channel = Channel<HighResProviderReply>(3)
                suspend fun runProvider(
                    isTopTier: Boolean,
                    confidence: Int,
                    block: suspend (PublicArtworkHint) -> String?,
                ) {
                    var hadError = false
                    val url = try {
                        block(hint)?.let(::upgradeHdArtworkUrl)?.takeIf(::isChinaFastHdCoverUrl)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        hadError = true
                        null
                    }
                    channel.trySend(HighResProviderReply(isTopTier, url?.let { HighResCoverCandidate(it, confidence) }, hadError))
                }
                val jobs = listOf(
                    launch { runProvider(true, 100, itunesLookup) },
                    launch { runProvider(false, 95, netEaseLookup) },
                    launch { runProvider(false, 90, qqLookup) },
                )
                var best: HighResCoverCandidate? = null
                var topTierDone = false
                var hadTransientError = false
                try {
                    var received = 0
                    while (received < jobs.size) {
                        val reply = if (best != null) {
                            withTimeoutOrNull(HD_RESCUE_GRACE_MS) { channel.receive() } ?: break
                        } else {
                            channel.receive()
                        }
                        received++
                        if (reply.isTopTier) topTierDone = true
                        if (reply.hadError) hadTransientError = true
                        val next = reply.candidate
                        if (next != null && (best == null || next.confidence > best.confidence)) {
                            best = next
                        }
                        // Return immediately once top-tier (1200px Apple) hits, or once top-tier missed and NetEase (>=95) already won.
                        if (best != null && (best.confidence >= 100 || (topTierDone && best.confidence >= 95))) break
                    }
                } finally {
                    jobs.forEach { if (it.isActive) it.cancel() }
                    channel.close()
                }
                HighResCoverRaceOutcome(best?.url, timedOut = false, hadTransientError = hadTransientError)
            }
        }
        return outcome ?: HighResCoverRaceOutcome(null, timedOut = true, hadTransientError = true)
    }

    private suspend fun defaultItunesHighResCover(hint: PublicArtworkHint): String? {
        val durationSec = if (hint.durationMs > 0L) hint.durationMs / 1000.0 else null
        val key = OnlineLyricKey(
            title = hint.title,
            artist = hint.artist,
            album = hint.album.takeIf(String::isNotBlank),
            durationSeconds = durationSec,
        )
        return ItunesAppleMusicIdLookup.shared.lookupIdentity(key)?.artworkUrl1200
    }

    private suspend fun defaultNetEaseHighResCover(hint: PublicArtworkHint): String? {
        val rows = netEaseArtRows(hint.title, hint.artist.takeIf(String::isNotBlank))
        val expectedVersions = ttmlVersionTags(hint.title)
        val targetBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(hint.title))
        if (targetBase.isBlank()) return null
        val targetAlbum = normalizeTrackTag(hint.album)
        val targetRaw = normalizeTrackTag(hint.title)
        return rows.asSequence()
            .filter { row ->
                row.provider == "netease" &&
                    !isCoverOrTributeNoise(row.title, row.album, row.artist) &&
                    ttmlVersionTags(row.title) == expectedVersions &&
                    (normalizeTrackTag(row.title) == targetRaw ||
                        normalizeTrackTag(stripTitleBracketsAndSuffixes(row.title)) == targetBase) &&
                    (hint.artist.isBlank() ||
                        normalizeTrackTag(row.artist) == normalizeTrackTag(hint.artist) ||
                        sameArtistEntity(hint.artist, row.artist)) &&
                    (row.durationMs <= 0L || hint.durationMs <= 0L || abs(row.durationMs - hint.durationMs) <= 8_000L)
            }
            .sortedByDescending { targetAlbum.isNotBlank() && normalizeTrackTag(it.album) == targetAlbum }
            .firstNotNullOfOrNull { row ->
                row.artworkUri?.let(::upgradeHdArtworkUrl)?.takeIf(::isChinaFastHdCoverUrl)
            }
    }

    private suspend fun defaultQqHighResCover(hint: PublicArtworkHint): String? {
        val rows = qqArtRows(hint.title, hint.artist.takeIf(String::isNotBlank))
        return matchingQqArtwork(hint, rows)
    }

    fun cachedFileUri(app: Context, title: String, artist: String?): String? {
        val file = File(File(app.cacheDir, DIR_NAME), "${cacheKey(title, artist)}.jpg")
        return if (file.isFile && file.length() in 10L..4_194_304L) Uri.fromFile(file).toString() else null
    }

    suspend fun resolve(
        app: Context,
        title: String,
        artist: String?,
        album: String? = null,
        durationMs: Long = 0L,
    ): String? = withContext(Dispatchers.IO) {
        val safeTitle = networkTitle(title) ?: return@withContext null
        val safeArtist = networkHint(artist)
        val key = cacheKey(safeTitle, safeArtist)
        val dir = File(app.cacheDir, DIR_NAME)
        val file = File(dir, "$key.jpg")
        if (usableArtworkFile(file)) {
            file.setLastModified(System.currentTimeMillis())
            return@withContext Uri.fromFile(file).toString()
        }
        val now = android.os.SystemClock.elapsedRealtime()
        if (synchronized(negativeCache) { (negativeCache[key] ?: 0L) > now }) return@withContext null

        val hint = PublicArtworkHint(safeTitle, safeArtist.orEmpty(), networkHint(album).orEmpty(), durationMs)
        // Prefer fast concurrent China-first HD race (iTunes 1200 + NetEase + QQ 800) before GDStudio fallback.
        val imageUrl = resolveHighResCover(
            title = hint.title,
            artist = hint.artist.takeIf(String::isNotBlank),
            album = hint.album.takeIf(String::isNotBlank),
            durationMs = hint.durationMs,
        ) ?: withTimeoutOrNull(3_200L) {
            findOnlineCoverUrl(hint)
        }
        if (imageUrl == null) {
            synchronized(negativeCache) { negativeCache[key] = now + 90_000L }
            return@withContext null
        }
        val downloaded = withTimeoutOrNull(4_000L) {
            downloadSmallCover(imageUrl)
        }
        val normalized = downloaded?.let(::normalizedMetadataImage)
        if (normalized == null) {
            // Even if disk normalization fails, return the verified HTTPS cover URL so Coil can try it.
            return@withContext imageUrl
        }
        persistNormalizedBytes(app, safeTitle, safeArtist, normalized)
        if (file.isFile && file.length() > 10L) Uri.fromFile(file).toString() else imageUrl
    }

    internal fun persistNormalizedBytes(app: Context, title: String, artist: String?, normalizedJpeg: ByteArray): String? {
        if (normalizedJpeg.size !in 10..4_194_304) return null
        val safeTitle = networkTitle(title) ?: return null
        val safeArtist = networkHint(artist)
        val key = cacheKey(safeTitle, safeArtist)
        val dir = File(app.cacheDir, DIR_NAME)
        val file = File(dir, "$key.jpg")
        runCatching {
            dir.mkdirs()
            val atomic = AtomicFile(file)
            val out = atomic.startWrite()
            try {
                out.write(normalizedJpeg)
                atomic.finishWrite(out)
            } catch (e: Throwable) {
                atomic.failWrite(out)
                throw e
            }
            val files = dir.listFiles { f -> f.isFile && f.extension == "jpg" }.orEmpty()
            var totalBytes = files.sumOf(File::length)
            var count = files.size
            for (old in files.filter { it != file }.sortedBy(File::lastModified)) {
                if (totalBytes <= 32L * 1024 * 1024 && count <= 256) break
                val len = old.length()
                if (old.delete()) {
                    totalBytes -= len
                    count--
                }
            }
        }
        return if (file.isFile && file.length() > 10L) Uri.fromFile(file).toString() else null
    }

    internal suspend fun findOnlineCoverUrl(
        hint: PublicArtworkHint,
        gdStudio: GdStudioApi = GdStudioApi.shared,
        netEaseRows: suspend (String, String?) -> List<CatalogTrack> = ::netEaseArtRows,
        itunesLookup: suspend (String, String) -> String? = { query, country ->
            val encoded = URLEncoder.encode(query, "UTF-8")
            val reply = requestPublicSearchQuietly(
                "https://itunes.apple.com/search?term=$encoded&country=$country&media=music&entity=song&limit=6",
            )
            if (reply.status == 200) {
                val rows = titleMetadataRows(JSONObject(reply.body), MetadataSource.ITunes).orEmpty()
                val best = bestAutomaticMatch(hint.title, hint.artist, hint.album, hint.durationMs, rows)
                    ?: rows.firstOrNull()
                best?.let(::coverUrls)?.firstOrNull()
            } else null
        },
    ): String? {
        // 1. Fast China NetEase search
        val neHit = try {
            matchingPublicArtwork(hint, netEaseRows(hint.title, hint.artist.takeIf(String::isNotBlank)))
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
        if (neHit != null) return neHit

        // 2. Bounded GDStudio search + pic (skipped immediately in 0ms when GDStudio is rate-limited)
        val query = listOf(stripTitleBracketsAndSuffixes(hint.title), primaryArtistHint(hint.artist).orEmpty())
            .filter(String::isNotBlank).joinToString(" ").trim()
        if (query.isNotEmpty() && !gdStudio.isRateLimitedNow()) {
            val gdHit = try {
                val rows = gdStudio.search("netease", query, count = 6)
                val best = rows.firstOrNull { row ->
                    val titleMatch = normalizeTrackTag(stripTitleBracketsAndSuffixes(row.title)) ==
                        normalizeTrackTag(stripTitleBracketsAndSuffixes(hint.title))
                    val artistMatch = hint.artist.isBlank() || sameArtistEntity(hint.artist, row.artist)
                    titleMatch && artistMatch && !isCoverOrTributeNoise(row.title, row.album, row.artist)
                } ?: rows.firstOrNull()
                best?.coverUrl?.let(::upgradeHdArtworkUrl)
                    ?: best?.picId?.let { gdStudio.resolvePic("netease", it, 500)?.let(::upgradeHdArtworkUrl) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (gdHit != null && allowedMetadataUrl(gdHit, true) != null) return gdHit
        }

        // 3. iTunes HK / US fallback (upgraded to 1200x1200bb.jpg HD cover)
        if (query.isNotEmpty()) {
            val country = if (containsCjk(hint.title) || containsCjk(hint.artist)) "HK" else "US"
            val itunesHit = try {
                itunesLookup(query, country)?.let(::upgradeHdArtworkUrl)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (itunesHit != null && allowedMetadataUrl(itunesHit, true) != null) return itunesHit
        }
        return null
    }

    private fun downloadSmallCover(url: String): ByteArray? {
        if (allowedMetadataUrl(url, true) == null) return null
        val conn = URL(url).openConnection() as? HttpURLConnection ?: return null
        return try {
            conn.connectTimeout = 3_000
            conn.readTimeout = 3_500
            conn.instanceFollowRedirects = true
            conn.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android)")
            val host = runCatching { URI(url).host?.lowercase(Locale.ROOT) }.getOrNull().orEmpty()
            when {
                host == "music.126.net" || host.endsWith(".126.net") ->
                    conn.setRequestProperty("Referer", "https://music.163.com/")
                host == "y.gtimg.cn" || host.endsWith(".gtimg.cn") ->
                    conn.setRequestProperty("Referer", "https://y.qq.com/")
                host == "kuwo.cn" || host.endsWith(".kuwo.cn") ->
                    conn.setRequestProperty("Referer", "https://www.kuwo.cn/")
            }
            if (conn.responseCode != 200 || conn.contentLengthLong > 3 * 1024 * 1024L) return null
            conn.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(8192)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    if (out.size() + n > 3 * 1024 * 1024) return null
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            }
        } catch (_: Exception) {
            null
        } finally {
            conn.disconnect()
        }
    }
}

private val hdAppleThumbRegex = Regex("""/(\d{2,4})x(\d{2,4})bb(?:-\d+)?\.(?:png|jpe?g|webp)$""", RegexOption.IGNORE_CASE)
private val hdNetEaseParamRegex = Regex("""^param=(\d{2,4})y(\d{2,4})(?:&quality=\d{1,3})?$""", RegexOption.IGNORE_CASE)
private val hdQqThumbRegex = Regex("""T00([12])R(?:68|90|120|150|180|300|500)x\d+""", RegexOption.IGNORE_CASE)
private val hdDeezerAlbumPathRegex = Regex("""/album/\d+/image""")
private val hdDzcdnThumbRegex = Regex("""/(?:56|120|250|500)x(?:56|120|250|500)-""")
private val hdKugouSizePlaceholderRegex = Regex("""/\{size\}/""", RegexOption.IGNORE_CASE)
private val hdKugouThumbRegex = Regex("""/stdmusic/(?:100|150|200|240|400|\{size\})/""", RegexOption.IGNORE_CASE)
private val hdKuwoThumbRegex = Regex("""/star/albumcover/(?:70|100|120|150|240|300)/""", RegexOption.IGNORE_CASE)

/**
 * Single source of truth for upgrading known public cover CDN thumbnail URLs to HD (800px–1200px).
 * Never downgrades already-larger images and preserves signed/authenticated query URLs verbatim.
 */
internal fun upgradeHdArtworkUrl(uri: String): String {
    val trimmed = uri.trim()
    if (trimmed.isEmpty()) return uri
    val rawNormalized = when {
        trimmed.startsWith("//") -> "https:$trimmed"
        trimmed.startsWith("http://", ignoreCase = true) -> "https://" + trimmed.substring(7)
        else -> trimmed
    }
    // Kugou APIs often emit literal `{size}` templates which fail strict java.net.URI parsing unless substituted first.
    val normalized = if (rawNormalized.contains("{size}", ignoreCase = true) &&
        rawNormalized.contains(".kugou.com", ignoreCase = true)
    ) {
        hdKugouSizePlaceholderRegex.replace(rawNormalized, "/480/")
    } else rawNormalized
    val parsed = runCatching { URI(normalized) }.getOrNull() ?: return uri
    if (parsed.scheme != "https" || parsed.rawUserInfo != null ||
        parsed.rawFragment != null || parsed.port !in setOf(-1, 443)
    ) return uri
    val host = parsed.host?.lowercase(Locale.ROOT) ?: return uri
    val path = parsed.rawPath.orEmpty()
    val query = parsed.rawQuery

    if (host.endsWith(".music.126.net")) {
        if (query != null) {
            val match = hdNetEaseParamRegex.matchEntire(query) ?: return normalized
            val w = match.groupValues[1].toIntOrNull() ?: return normalized
            val h = match.groupValues[2].toIntOrNull() ?: return normalized
            return if (minOf(w, h) < 1000) normalized.substringBefore('?') else normalized
        }
        return normalized
    }

    if (query != null) return normalized

    return when {
        host.endsWith(".mzstatic.com") && path.startsWith("/image/thumb/") -> {
            val match = hdAppleThumbRegex.find(normalized) ?: return normalized
            val w = match.groupValues[1].toIntOrNull() ?: return normalized
            val h = match.groupValues[2].toIntOrNull() ?: return normalized
            if (maxOf(w, h) < 1200) {
                normalized.substring(0, match.range.first) + "/1200x1200bb.jpg"
            } else normalized
        }
        host == "y.gtimg.cn" || host == "y.qq.com" || host.endsWith(".gtimg.cn") ->
            hdQqThumbRegex.replace(normalized) { m -> "T00${m.groupValues[1]}R800x800" }
        host == "api.deezer.com" && hdDeezerAlbumPathRegex.matches(path) ->
            "$normalized?size=xl"
        host.endsWith(".dzcdn.net") ->
            hdDzcdnThumbRegex.replace(normalized, "/1000x1000-")
        host.endsWith(".kugou.com") ->
            hdKugouThumbRegex.replace(normalized, "/stdmusic/480/")
        host.endsWith(".kuwo.cn") ->
            hdKuwoThumbRegex.replace(normalized, "/star/albumcover/500/")
        else -> normalized
    }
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

internal fun isChinaFastHdCoverUrl(url: String): Boolean {
    val uri = allowedMetadataUrl(url, image = true) ?: return false
    val host = uri.host?.lowercase(Locale.ROOT) ?: return false
    val path = uri.rawPath.orEmpty()
    if (path.endsWith("/109951165647004069.jpg") ||
        path.endsWith("/18686200114669622.jpg") ||
        path.endsWith("/5639395138885805.jpg") ||
        path.endsWith("M000.jpg", ignoreCase = true) ||
        path.endsWith("_0.jpg", ignoreCase = true)
    ) return false
    return (host.endsWith(".mzstatic.com") && path.startsWith("/image/thumb/")) ||
        host.endsWith(".music.126.net") ||
        host == "y.gtimg.cn" || host == "y.qq.com" || host.endsWith(".gtimg.cn")
}

internal fun isOverseasCoverUrl(url: String?): Boolean {
    val trimmed = url?.trim()?.takeIf(String::isNotBlank) ?: return false
    val host = runCatching { URI(trimmed).host?.lowercase(Locale.ROOT) }.getOrNull() ?: return false
    return host == "api.deezer.com" || host == "deezer.com" || host.endsWith(".deezer.com") ||
        host.endsWith(".dzcdn.net") || host == "dzcdn.net" ||
        host.endsWith(".coverartarchive.org") || host == "coverartarchive.org" ||
        host.endsWith(".theaudiodb.com") || host == "theaudiodb.com" ||
        host.endsWith(".scdn.co") || host == "scdn.co" ||
        host.endsWith(".spotify.com") || host == "spotify.com" ||
        host.endsWith(".audius.co") || host == "audius.co"
}

internal fun matchingQqArtwork(hint: PublicArtworkHint, rows: List<CatalogTrack>): String? {
    val targetRaw = normalizeTrackTag(hint.title)
    val targetBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(hint.title))
    val targetArtist = normalizeTrackTag(hint.artist)
    if (targetBase.isBlank()) return null
    val targetAlbum = normalizeTrackTag(hint.album)
    val expectedVersions = ttmlVersionTags(hint.title)
    return rows.asSequence()
        .filter { row ->
            row.provider == "qq" &&
                !isCoverOrTributeNoise(row.title, row.album, row.artist) &&
                ttmlVersionTags(row.title) == expectedVersions &&
                (normalizeTrackTag(row.title) == targetRaw ||
                    normalizeTrackTag(stripTitleBracketsAndSuffixes(row.title)) == targetBase) &&
                (targetArtist.isBlank() ||
                    normalizeTrackTag(row.artist) == targetArtist ||
                    sameArtistEntity(hint.artist, row.artist)) &&
                (row.durationMs <= 0L || hint.durationMs <= 0L || abs(row.durationMs - hint.durationMs) <= 8_000L)
        }
        .sortedByDescending { targetAlbum.isNotBlank() && normalizeTrackTag(it.album) == targetAlbum }
        .firstNotNullOfOrNull { row ->
            row.artworkUri?.let(::upgradeHdArtworkUrl)?.takeIf(::isChinaFastHdCoverUrl)
        }
}

internal suspend fun qqArtRows(title: String, artist: String?): List<CatalogTrack> {
    val safe = networkTitle(title) ?: return emptyList()
    val safeArtist = networkHint(artist)
    val primaryArtist = primaryArtistHint(safeArtist)
    val base = stripTitleBracketsAndSuffixes(safe).ifBlank { safe }
    val term = listOfNotNull(base, primaryArtist).joinToString(" ")
        .replace(Regex("\\s+"), " ").trim().take(100)
    if (term.isBlank()) return emptyList()
    val encoded = URLEncoder.encode(term, Charsets.UTF_8.name())
    val endpoints = listOf(
        "https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=8&format=json&new_json=1",
        "https://shc.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=8&format=json&new_json=1",
        "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=8&format=json&new_json=1",
    )
    for (endpoint in endpoints) {
        val reply = try {
            withTimeoutOrNull(2_400L) { requestPublicSearchQuietly(endpoint) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        } ?: continue
        if (reply.status !in 200..299) continue
        val parsed = runCatching { parsePublicSearch(PublicSource.QQ, reply) }.getOrNull() ?: continue
        if (parsed.items.isNotEmpty()) return parsed.items.map { it.track }
    }
    return emptyList()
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
