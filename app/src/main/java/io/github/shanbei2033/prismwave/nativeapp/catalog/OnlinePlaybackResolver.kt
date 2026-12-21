package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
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
    private val inFlight = ConcurrentHashMap<String, Deferred<OnlinePlaybackResolution?>>()
    private val prefetchGate = Semaphore(2)

    fun invalidate(trackId: String) {
        synchronized(cache) {
            cache.entries.removeAll { it.key.startsWith("$trackId:") }
        }
    }

    fun clearCache() {
        synchronized(cache) { cache.clear() }
    }

    fun cachedResolution(track: CatalogTrack): OnlinePlaybackResolution? {
        val cacheKey = "${track.id}:${sources.quality.code}"
        synchronized(cache) {
            val cached = cache[cacheKey]
            if (cached != null && clockMs() < cached.expiresAtMs) return cached.resolution
        }
        return null
    }

    suspend fun prefetch(tracks: List<CatalogTrack>, limit: Int = 3) = withContext(Dispatchers.IO) {
        val targets = tracks.asSequence()
            .filter { it.playbackUri.isNullOrBlank() && (it.provider != null || it.id.startsWith("editorial:")) }
            .distinctBy { it.id }
            .filter { cachedResolution(it) == null }
            .take(limit)
            .toList()
        if (targets.isEmpty()) return@withContext
        coroutineScope {
            targets.forEach { track ->
                launch {
                    prefetchGate.withPermit {
                        try {
                            resolve(track)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            // Prefetch is best-effort and never surfaces errors.
                        }
                    }
                }
            }
        }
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

        if (excludedUrls.isEmpty()) {
            inFlight[cacheKey]?.let { running ->
                val awaited = try {
                    running.await()
                } catch (_: CancellationException) {
                    // Only abort if OUR coroutine was cancelled; if a foreign background prefetch was cancelled,
                    // fall through cleanly to resolveUncached so active user playback never aborts!
                    currentCoroutineContext().ensureActive()
                    null
                } catch (_: Exception) {
                    null
                }
                if (awaited != null) return@withContext awaited
            }
        }

        coroutineScope {
            val task = async {
                resolveUncached(track, cacheKey, excludedUrls)
            }
            if (excludedUrls.isEmpty()) inFlight[cacheKey] = task
            try {
                task.await()
            } finally {
                if (excludedUrls.isEmpty()) inFlight.remove(cacheKey, task)
            }
        }
    }

    private suspend fun resolveUncached(
        track: CatalogTrack,
        cacheKey: String,
        excludedUrls: Set<String>,
    ): OnlinePlaybackResolution? {
        // 2. Direct provider ID resolution + 300ms speculative cross-platform race.
        val provider = track.provider?.lowercase(Locale.ROOT)
        val providerId = track.providerTrackId?.trim()?.takeIf(String::isNotBlank)
        if (provider != null && providerId != null && provider != "audius") {
            val raced = coroutineScope {
                val results = Channel<OnlinePlaybackResolution?>(2)
                val directJob = launch {
                    val hit = try {
                        sources.resolve(track, provider, providerId, excludedUrls)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        null
                    }
                    results.trySend(hit)
                }
                val crossJob = launch {
                    val speculativeDelayMs = if (provider == "netease" && NetEaseSessionProvider.hasSession()) 950L else 300L
                    delay(speculativeDelayMs)
                    val hit = try {
                        searchAndResolve(track, excludedUrls)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        null
                    }
                    results.trySend(hit)
                }
                try {
                    repeat(2) {
                        val winner = results.receive()
                        if (winner != null) return@coroutineScope winner
                    }
                    null
                } finally {
                    directJob.cancel()
                    crossJob.cancel()
                    results.close()
                }
            }
            if (raced != null) {
                remember(cacheKey, raced)
                return raced
            }
        } else {
            // 3. Cross-source search & resolve (for editorial/Home/Daily Album tracks).
            val searchResolved = searchAndResolve(track, excludedUrls)
            if (searchResolved != null) {
                remember(cacheKey, searchResolved)
                return searchResolved
            }
        }

        // 4. Local library exact fallback (preserves mix/live qualifiers and duration within ±2s).
        return findMatchingLocalTrack(track, excludedUrls)
    }

    private suspend fun searchAndResolve(
        track: CatalogTrack,
        excludedUrls: Set<String>,
    ): OnlinePlaybackResolution? {
        val cleanTitle = stripTitleBracketsAndSuffixes(track.title).ifBlank { track.title }.trim()
        val primaryArtist = primaryArtistHint(track.artist)
        val query = listOfNotNull(cleanTitle.takeIf(String::isNotBlank), primaryArtist).joinToString(" ").trim()
        if (query.isEmpty()) return null

        val searchSources = listOf("netease", "kuwo", "joox", "kugou", "migu")
        return withTimeoutOrNull(9_000L) {
            coroutineScope {
                val results = Channel<OnlinePlaybackResolution?>(searchSources.size)
                val jobs = searchSources.mapIndexed { index, gdSource ->
                    launch {
                        if (index > 0) delay(180L * index)
                        val resolved = try {
                            val candidates = gdStudio.search(gdSource, query, count = 8)
                            val matching = candidates.filter { hit -> matchesTargetTrack(track, hit) }
                            var winner: OnlinePlaybackResolution? = null
                            for (hit in matching.take(2)) {
                                currentCoroutineContext().ensureActive()
                                val hitProvider = gdStudioToProvider(hit.source)
                                val hitTrack = track.copy(
                                    provider = hitProvider,
                                    providerTrackId = hit.urlId,
                                    artworkUri = track.artworkUri ?: hit.coverUrl,
                                )
                                val attempt = sources.resolve(hitTrack, hitProvider, hit.urlId, excludedUrls)
                                if (attempt != null) {
                                    winner = attempt
                                    break
                                }
                            }
                            winner
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            null
                        }
                        results.trySend(resolved)
                    }
                }
                try {
                    repeat(jobs.size) {
                        val hit = results.receive()
                        if (hit != null) return@coroutineScope hit
                    }
                    null
                } finally {
                    jobs.forEach { it.cancel() }
                    results.close()
                }
            }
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
