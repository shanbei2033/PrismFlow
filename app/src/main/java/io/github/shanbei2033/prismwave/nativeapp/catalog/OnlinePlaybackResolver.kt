package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Unified on-demand online playback resolver matching desktop OnlinePlaybackResolver.cs.
 * Resolves any online track (GDStudio, NetEase, QQ, Kuwo, Joox, Audius, Home, HITS)
 * through enabled MusicSources (GDStudio + OIAPI + Xunhuisi + LX JS scripts), falling back
 * to cross-source search-and-resolve and matching local tracks when available.
 */
internal class OnlinePlaybackResolver(
    private val sources: MusicSourcesRepository,
    private val gdStudio: GdStudioApi = GdStudioApi.shared,
    private val localTracksProvider: () -> List<CatalogTrack> = { emptyList() },
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    private data class CachedEntry(val resolution: OnlinePlaybackResolution, val expiresAtMs: Long)

    private val cache = object : LinkedHashMap<String, CachedEntry>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, CachedEntry>?): Boolean = size > 256
    }

    fun invalidate(trackId: String) {
        synchronized(cache) {
            cache.entries.removeAll { it.key.startsWith("$trackId:") }
        }
    }

    fun clearCache() {
        synchronized(cache) { cache.clear() }
    }

    suspend fun resolve(
        track: CatalogTrack,
        excludedUrls: Set<String> = emptySet(),
    ): OnlinePlaybackResolution? = withContext(Dispatchers.IO) {
        currentCoroutineContext().ensureActive()

        // 1. Direct local content URI or already-resolved direct HTTPS URL (e.g., Audius stream).
        val existingUri = track.playbackUri?.trim()
        if (!existingUri.isNullOrBlank()) {
            if (existingUri.startsWith("content://")) {
                return@withContext OnlinePlaybackResolution(
                    playbackUrl = existingUri,
                    provider = track.provider ?: "local",
                    providerTrackId = track.providerTrackId,
                    coverUrl = track.artworkUri,
                    durationMs = track.durationMs,
                    candidateKey = "local:${track.id}",
                )
            }
            if (isPublicHttpsUrl(existingUri) && existingUri !in excludedUrls) {
                return@withContext OnlinePlaybackResolution(
                    playbackUrl = existingUri,
                    provider = track.provider ?: "online",
                    providerTrackId = track.providerTrackId,
                    headers = providerPlaybackHeaders(track.provider),
                    coverUrl = track.artworkUri,
                    durationMs = track.durationMs,
                    candidateKey = "direct:${track.id}",
                )
            }
        }

        val cacheKey = "${track.id}:${sources.quality.code}"
        synchronized(cache) {
            val cached = cache[cacheKey]
            if (cached != null && clockMs() < cached.expiresAtMs && cached.resolution.playbackUrl !in excludedUrls) {
                return@withContext cached.resolution
            }
        }

        // 2. Direct provider ID resolution via enabled MusicSources (GDStudio + OIAPI + Xunhuisi + LX scripts).
        val provider = track.provider?.lowercase(Locale.ROOT)
        val providerId = track.providerTrackId?.trim()?.takeIf(String::isNotBlank)
        if (provider != null && providerId != null && provider != "audius") {
            val direct = sources.resolve(track, provider, providerId, excludedUrls)
            if (direct != null) {
                remember(cacheKey, direct)
                return@withContext direct
            }
        }

        // 3. Cross-source search & resolve (for editorial/Home/Daily Album tracks or when direct source misses).
        val searchResolved = searchAndResolve(track, excludedUrls)
        if (searchResolved != null) {
            remember(cacheKey, searchResolved)
            return@withContext searchResolved
        }

        // 4. Local library exact fallback (preserves mix/live qualifiers and duration within ±2s).
        findMatchingLocalTrack(track, excludedUrls)
    }

    private suspend fun searchAndResolve(
        track: CatalogTrack,
        excludedUrls: Set<String>,
    ): OnlinePlaybackResolution? {
        val cleanTitle = stripTitleBracketsAndSuffixes(track.title).ifBlank { track.title }.trim()
        val primaryArtist = primaryArtistHint(track.artist)
        val query = listOfNotNull(cleanTitle.takeIf(String::isNotBlank), primaryArtist).joinToString(" ").trim()
        if (query.isEmpty()) return null

        val searchSources = listOf("netease", "kuwo", "joox")
        return withTimeoutOrNull(10_000L) {
            for (gdSource in searchSources) {
                currentCoroutineContext().ensureActive()
                val candidates = try {
                    gdStudio.search(gdSource, query, count = 8)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    continue
                }
                val matching = candidates.filter { hit -> matchesTargetTrack(track, hit) }
                for (hit in matching.take(2)) {
                    currentCoroutineContext().ensureActive()
                    val hitProvider = gdStudioToProvider(hit.source)
                    val hitTrack = track.copy(
                        provider = hitProvider,
                        providerTrackId = hit.urlId,
                        artworkUri = track.artworkUri ?: hit.coverUrl,
                    )
                    val resolved = sources.resolve(hitTrack, hitProvider, hit.urlId, excludedUrls)
                    if (resolved != null) return@withTimeoutOrNull resolved
                }
            }
            null
        }
    }

    internal fun matchesTargetTrack(target: CatalogTrack, candidate: GdStudioTrack): Boolean {
        val targetNorm = normalizeTrackTag(target.title)
        val targetBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(target.title))
        val candNorm = normalizeTrackTag(candidate.title)
        val candBase = normalizeTrackTag(stripTitleBracketsAndSuffixes(candidate.title))
        val titleOk = candNorm == targetNorm || (targetBase.isNotBlank() && candBase == targetBase)
        if (!titleOk) return false

        val localWantsNoise = isCoverOrTributeNoise(target.title, target.album)
        if (!localWantsNoise && isCoverOrTributeNoise(candidate.title, candidate.album, candidate.artist)) {
            return false
        }
        val targetArtist = usefulTag(target.artist)
        if (targetArtist != null && !sameArtistEntity(targetArtist, candidate.artist)) {
            return false
        }
        return true
    }

    private fun findMatchingLocalTrack(
        target: CatalogTrack,
        excludedUrls: Set<String>,
    ): OnlinePlaybackResolution? {
        val title = target.title.trim()
        val artist = usefulTag(target.artist) ?: return null
        if (title.isEmpty() || target.durationMs <= 0L) return null
        val local = localTracksProvider().asSequence()
            .filter { row ->
                val uri = row.playbackUri
                uri != null && uri.startsWith("content://") && uri !in excludedUrls &&
                    row.durationMs > 0L && abs(row.durationMs - target.durationMs) <= 2_000L &&
                    row.title.trim().equals(title, ignoreCase = true) &&
                    sameArtistEntity(artist, row.artist)
            }
            .sortedWith(
                compareByDescending<CatalogTrack> { it.album.equals(target.album, ignoreCase = true) }
                    .thenBy { abs(it.durationMs - target.durationMs) },
            )
            .firstOrNull() ?: return null
        return OnlinePlaybackResolution(
            playbackUrl = local.playbackUri!!,
            provider = "local",
            providerTrackId = local.id,
            coverUrl = target.artworkUri ?: local.artworkUri,
            durationMs = local.durationMs,
            candidateKey = "local-fallback:${local.id}",
        )
    }

    private fun remember(key: String, resolution: OnlinePlaybackResolution) {
        synchronized(cache) {
            cache[key] = CachedEntry(resolution, clockMs() + CACHE_TTL_MS)
        }
    }

    private companion object {
        const val CACHE_TTL_MS = 5 * 60_000L
    }
}
