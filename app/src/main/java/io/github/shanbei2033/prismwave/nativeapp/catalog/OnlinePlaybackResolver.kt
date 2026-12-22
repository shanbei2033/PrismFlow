package io.github.shanbei2033.prismwave.nativeapp.catalog

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URI
import java.net.URLEncoder
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.HttpsURLConnection
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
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
import org.json.JSONObject

internal data class DirectCatalogHit(
    val provider: String,
    val trackId: String,
    val title: String,
    val artist: String,
    val album: String = "",
    val durationMs: Long = 0L,
    val coverUrl: String? = null,
)

internal fun interface ChinaDirectCatalogSearcher {
    suspend fun search(provider: String, query: String): List<DirectCatalogHit>
}

/**
 * Unified on-demand online playback resolver matching desktop OnlinePlaybackResolver.cs.
 * Resolves any online track (NetEase, QQ, Kuwo, GDStudio, Joox, Audius, Home, HITS)
 * through enabled MusicSources (NetEase/Kuwo/Migu direct + OIAPI + Xunhuisi + LX JS scripts + bounded GDStudio),
 * racing China-fast direct catalog searches alongside bounded GDStudio and falling back to local tracks.
 */
internal class OnlinePlaybackResolver(
    private val sources: MusicSourcesRepository,
    private val gdStudio: GdStudioApi = GdStudioApi.shared,
    private val localTracksProvider: () -> List<CatalogTrack> = { emptyList() },
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val directSearcher: ChinaDirectCatalogSearcher = ChinaDirectCatalogSearcher(::defaultChinaDirectSearch),
) {
    private data class CachedEntry(val resolution: OnlinePlaybackResolution, val expiresAtMs: Long)
    private data class SearchCacheEntry(val hits: List<DirectCatalogHit>, val expiresAtMs: Long)

    private val cache = object : LinkedHashMap<String, CachedEntry>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, CachedEntry>?): Boolean = size > 256
    }
    private val directSearchCache = object : LinkedHashMap<String, SearchCacheEntry>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, SearchCacheEntry>?): Boolean = size > 96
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
        synchronized(directSearchCache) { directSearchCache.clear() }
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
        PublicArtworkSeeds.rememberTracks(listOf(track))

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
        // 2. Direct provider ID resolution + speculative cross-platform race (wakes immediately if pinned misses).
        val provider = track.provider?.lowercase(Locale.ROOT)
        val providerId = track.providerTrackId?.trim()?.takeIf(String::isNotBlank)
        if (provider != null && providerId != null && provider != "audius") {
            val raced = coroutineScope {
                val results = Channel<OnlinePlaybackResolution?>(2)
                val directMissed = CompletableDeferred<Unit>()
                val directJob = launch {
                    val hit = try {
                        sources.resolve(track, provider, providerId, excludedUrls)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        null
                    }
                    if (hit == null) directMissed.complete(Unit)
                    results.trySend(hit)
                }
                val crossJob = launch {
                    val speculativeDelayMs = if (provider == "netease" && NetEaseSessionProvider.isVip()) 950L else 150L
                    withTimeoutOrNull(speculativeDelayMs) { directMissed.await() }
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
            // 3. Cross-source search & resolve (for editorial/Home/Daily Album/Radio tracks).
            val searchResolved = searchAndResolve(track, excludedUrls)
            if (searchResolved != null) {
                remember(cacheKey, searchResolved)
                return searchResolved
            }
        }

        // 4. Local library exact fallback (preserves mix/live qualifiers and duration within ±2s).
        return findMatchingLocalTrack(track, excludedUrls)
    }

    private suspend fun cachedDirectSearch(provider: String, query: String): List<DirectCatalogHit> {
        val key = "$provider:${query.lowercase(Locale.ROOT)}"
        val now = clockMs()
        synchronized(directSearchCache) {
            val cached = directSearchCache[key]
            if (cached != null && now < cached.expiresAtMs) return cached.hits
        }
        val fresh = directSearcher.search(provider, query)
        if (fresh.isNotEmpty()) {
            synchronized(directSearchCache) {
                directSearchCache[key] = SearchCacheEntry(fresh, clockMs() + DIRECT_SEARCH_CACHE_TTL_MS)
            }
        }
        return fresh
    }

    private suspend fun searchAndResolve(
        track: CatalogTrack,
        excludedUrls: Set<String>,
    ): OnlinePlaybackResolution? {
        val cleanTitle = stripTitleBracketsAndSuffixes(track.title).ifBlank { track.title }.trim()
        val primaryArtist = primaryArtistHint(track.artist)
        val query = listOfNotNull(cleanTitle.takeIf(String::isNotBlank), primaryArtist).joinToString(" ").trim()
        if (query.isEmpty()) return null

        val directProviders = listOf("netease", "qq", "kuwo")
        val gdSources = if (gdStudio.isRateLimitedNow()) {
            emptyList()
        } else {
            selectGdStudioComplementSources(track.provider)
        }
        val totalLanes = directProviders.size + gdSources.size

        return withTimeoutOrNull(8_500L) {
            coroutineScope {
                val results = Channel<OnlinePlaybackResolution?>(totalLanes)
                val jobs = buildList {
                    // 1-3. China-fast direct catalog searches: NetEase, QQ Music, Kuwo (0ms stagger, parallel).
                    directProviders.forEach { directProvider ->
                        add(launch {
                            val resolved = try {
                                val hits = cachedDirectSearch(directProvider, query)
                                val matching = rankDirectHits(track, hits)
                                resolveTopDirectCandidates(track, directProvider, matching.take(2), excludedUrls)
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (_: Exception) {
                                null
                            }
                            results.trySend(resolved)
                        })
                    }

                    // 4. Bounded GDStudio search: skipped when rate-limited; otherwise max 2 complementary sources.
                    gdSources.forEachIndexed { index, gdSource ->
                        add(launch {
                            delay(150L + 160L * index)
                            if (gdStudio.isRateLimitedNow()) {
                                results.trySend(null)
                                return@launch
                            }
                            val resolved = try {
                                val candidates = gdStudio.search(gdSource, query, count = 6)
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
                        })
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

    private suspend fun resolveDirectCandidate(
        track: CatalogTrack,
        directProvider: String,
        hit: DirectCatalogHit,
        excludedUrls: Set<String>,
    ): OnlinePlaybackResolution? {
        currentCoroutineContext().ensureActive()
        val effectiveDuration = track.durationMs.takeIf { it > 0L } ?: hit.durationMs
        val hitTrack = track.copy(
            provider = directProvider,
            providerTrackId = hit.trackId,
            durationMs = effectiveDuration,
            artworkUri = track.artworkUri ?: hit.coverUrl,
        )
        val attempt = sources.resolve(hitTrack, directProvider, hit.trackId, excludedUrls) ?: return null
        return attempt.copy(
            coverUrl = attempt.coverUrl ?: track.artworkUri ?: hit.coverUrl,
            durationMs = attempt.durationMs.takeIf { it > 0L } ?: effectiveDuration,
        )
    }

    private suspend fun resolveTopDirectCandidates(
        track: CatalogTrack,
        directProvider: String,
        candidates: List<DirectCatalogHit>,
        excludedUrls: Set<String>,
    ): OnlinePlaybackResolution? {
        if (candidates.isEmpty()) return null
        if (candidates.size == 1) {
            return resolveDirectCandidate(track, directProvider, candidates[0], excludedUrls)
        }
        val first = candidates[0]
        val second = candidates[1]
        return coroutineScope {
            val results = Channel<OnlinePlaybackResolution?>(2)
            val firstMissed = CompletableDeferred<Unit>()
            val firstJob = launch {
                val hit = try {
                    resolveDirectCandidate(track, directProvider, first, excludedUrls)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (hit == null) firstMissed.complete(Unit)
                results.trySend(hit)
            }
            val secondJob = launch {
                withTimeoutOrNull(DIRECT_CANDIDATE_SPECULATIVE_DELAY_MS) { firstMissed.await() }
                val hit = try {
                    resolveDirectCandidate(track, directProvider, second, excludedUrls)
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
                firstJob.cancel()
                secondJob.cancel()
                results.close()
            }
        }
    }

    internal fun matchesDirectHit(target: CatalogTrack, candidate: DirectCatalogHit): Boolean {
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
        val targetVersions = ttmlVersionTags(target.title)
        val candVersions = ttmlVersionTags(candidate.title)
        if (targetVersions.isEmpty() && candVersions.isNotEmpty()) return false

        val targetArtist = usefulTag(target.artist)
        if (targetArtist != null && !sameArtistEntity(targetArtist, candidate.artist)) {
            return false
        }
        // Reject <= 45s VIP preview hits on known full or unknown-duration tracks and enforce strict ±12s duration match.
        if (candidate.durationMs > 0L) {
            if ((target.durationMs == 0L || target.durationMs >= 90_000L) && candidate.durationMs <= 45_000L) return false
            if (target.durationMs > 0L && abs(candidate.durationMs - target.durationMs) > MAX_DURATION_DIFF_MS) return false
        }
        return true
    }

    private fun rankDirectHits(target: CatalogTrack, hits: List<DirectCatalogHit>): List<DirectCatalogHit> {
        val targetNorm = normalizeTrackTag(target.title)
        val targetAlbum = usefulTag(target.album)?.let(::normalizeTrackTag)
        return hits.asSequence()
            .filter { matchesDirectHit(target, it) }
            .sortedWith(
                compareByDescending<DirectCatalogHit> { normalizeTrackTag(it.title) == targetNorm }
                    .thenByDescending { targetAlbum != null && normalizeTrackTag(it.album) == targetAlbum }
                    .thenBy { hit ->
                        if (target.durationMs > 0L && hit.durationMs > 0L) abs(hit.durationMs - target.durationMs)
                        else Long.MAX_VALUE / 2
                    },
            )
            .toList()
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

    internal companion object {
        const val CACHE_TTL_MS = 5 * 60_000L
        const val DIRECT_SEARCH_CACHE_TTL_MS = 2 * 60_000L
        const val MAX_DURATION_DIFF_MS = 12_000L
        const val DIRECT_CANDIDATE_SPECULATIVE_DELAY_MS = 220L
    }
}

internal fun selectGdStudioComplementSources(currentProvider: String?): List<String> =
    when (currentProvider?.lowercase(Locale.ROOT)) {
        "netease", "wy" -> listOf("kuwo", "joox")
        "kuwo", "kw" -> listOf("netease", "joox")
        else -> listOf("kuwo", "netease")
    }

private suspend fun defaultChinaDirectSearch(provider: String, query: String): List<DirectCatalogHit> =
    when (provider.lowercase(Locale.ROOT)) {
        "netease" -> NetEaseCatalogProvider.searchPublicDirect(query, limit = 10).mapNotNull { track ->
            val trackId = track.providerTrackId?.takeIf(String::isNotBlank) ?: return@mapNotNull null
            DirectCatalogHit(
                provider = "netease",
                trackId = trackId,
                title = track.title,
                artist = track.artist,
                album = track.album,
                durationMs = track.durationMs,
                coverUrl = track.artworkUri?.let(::upgradeHdArtworkUrl),
            )
        }
        "qq" -> searchQqDirectHits(query)
        "kuwo" -> searchKuwoDirectHits(query)
        else -> emptyList()
    }

private const val QQ_RICH_GRACE_WINDOW_MS = 250L
private const val QQ_SEARCH_ENDPOINT_TIMEOUT_MS = 2_800L

internal fun mergeDirectCatalogHits(
    primary: List<DirectCatalogHit>,
    secondary: List<DirectCatalogHit>,
): List<DirectCatalogHit> {
    if (primary.isEmpty()) return secondary
    if (secondary.isEmpty()) return primary
    val merged = LinkedHashMap<String, DirectCatalogHit>(primary.size + secondary.size)
    for (hit in primary) {
        merged.putIfAbsent(hit.trackId, hit)
    }
    for (hit in secondary) {
        val existing = merged[hit.trackId]
        if (existing == null) {
            merged[hit.trackId] = hit
        } else {
            val enriched = existing.copy(
                artist = existing.artist.ifBlank { hit.artist },
                album = existing.album.ifBlank { hit.album },
                durationMs = if (existing.durationMs > 0L) existing.durationMs else hit.durationMs,
                coverUrl = existing.coverUrl?.takeIf(String::isNotBlank)
                    ?: hit.coverUrl?.takeIf(String::isNotBlank),
            )
            if (enriched != existing) merged[hit.trackId] = enriched
        }
    }
    return merged.values.toList()
}

internal suspend fun searchQqDirectHits(
    query: String,
    transport: suspend (String) -> PublicSearchResponse = ::requestPublicSearch,
    richGraceWindowMs: Long = QQ_RICH_GRACE_WINDOW_MS,
    endpointTimeoutMs: Long = QQ_SEARCH_ENDPOINT_TIMEOUT_MS,
): List<DirectCatalogHit> {
    val clean = query.trim().take(100)
    if (clean.isEmpty()) return emptyList()
    val encoded = URLEncoder.encode(clean, Charsets.UTF_8.name())
    val shc6Endpoint = "https://shc6.y.qq.com/soso/fcgi-bin/client_search_cp?w=$encoded&p=1&n=10&format=json&new_json=1"
    val smartboxEndpoint = "https://c.y.qq.com/splcloud/fcgi-bin/smartbox_new.fcg?key=$encoded&format=json"

    suspend fun fetchHits(endpoint: String): List<DirectCatalogHit> {
        val reply = try {
            withTimeoutOrNull(endpointTimeoutMs) { transport(endpoint) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        } ?: return emptyList()
        if (reply.status !in 200..299) return emptyList()
        return parseQqDirectSearchHits(reply.body)
    }

    return coroutineScope {
        val done = Channel<Boolean>(2) // true = shc6, false = smartbox
        val shc6Deferred = async {
            try {
                fetchHits(shc6Endpoint)
            } finally {
                done.trySend(true)
            }
        }
        val smartboxDeferred = async {
            try {
                fetchHits(smartboxEndpoint)
            } finally {
                done.trySend(false)
            }
        }
        try {
            val firstIsShc6 = done.receive()
            if (firstIsShc6) {
                val shc6Hits = shc6Deferred.await()
                if (shc6Hits.isNotEmpty()) {
                    return@coroutineScope shc6Hits
                }
                return@coroutineScope smartboxDeferred.await()
            } else {
                val smartboxHits = smartboxDeferred.await()
                if (smartboxHits.isEmpty()) {
                    return@coroutineScope shc6Deferred.await()
                }
                val shc6Hits = if (shc6Deferred.isCompleted) {
                    shc6Deferred.await()
                } else {
                    withTimeoutOrNull(richGraceWindowMs.coerceAtLeast(0L)) {
                        shc6Deferred.await()
                    }.orEmpty()
                }
                if (shc6Hits.isNotEmpty()) {
                    return@coroutineScope mergeDirectCatalogHits(shc6Hits, smartboxHits)
                }
                return@coroutineScope smartboxHits
            }
        } finally {
            shc6Deferred.cancel()
            smartboxDeferred.cancel()
            done.close()
        }
    }
}

private val qqDirectIdPattern = Regex("[A-Za-z0-9]{1,32}")

internal fun parseQqDirectSearchHits(body: String): List<DirectCatalogHit> {
    val reply = PublicSearchResponse(200, body)
    val parsed = runCatching { parsePublicSearch(PublicSource.QQ, reply) }.getOrNull()
    if (parsed != null && parsed.items.isNotEmpty()) {
        return parsed.items.mapNotNull { item ->
            val track = item.track
            val mid = track.providerTrackId?.takeIf(String::isNotBlank) ?: return@mapNotNull null
            DirectCatalogHit(
                provider = "qq",
                trackId = mid,
                title = track.title,
                artist = track.artist,
                album = track.album,
                durationMs = track.durationMs,
                coverUrl = track.artworkUri?.let(::upgradeHdArtworkUrl),
            )
        }
    }
    // Support u.y.qq.com DoSearchForQQMusicDesktop payload (`req.data.body.song.list`) as well.
    val root = runCatching { JSONObject(stripOptionalJsonp(body)) }.getOrNull() ?: return emptyList()
    val list = root.optJSONObject("req")
        ?.optJSONObject("data")
        ?.optJSONObject("body")
        ?.optJSONObject("song")
        ?.optJSONArray("list")
        ?: return emptyList()
    return (0 until minOf(list.length(), 15)).mapNotNull { i ->
        val row = list.optJSONObject(i) ?: return@mapNotNull null
        val mid = row.optNonNullString("mid").ifBlank { row.optNonNullString("songmid") }
            .takeIf { qqDirectIdPattern.matches(it) } ?: return@mapNotNull null
        val title = row.optNonNullString("title").ifBlank { row.optNonNullString("name") }
            .trim().takeIf(String::isNotBlank) ?: return@mapNotNull null
        val singers = row.optJSONArray("singer")
        val artist = if (singers != null) {
            (0 until minOf(singers.length(), 10)).mapNotNull { s ->
                singers.optJSONObject(s)?.optNonNullString("name")?.trim()?.takeIf(String::isNotBlank)
            }.joinToString(", ")
        } else row.optNonNullString("singer").trim()
        val albumObj = row.optJSONObject("album")
        val albumName = albumObj?.optNonNullString("name")?.trim().orEmpty()
        val albumMid = albumObj?.optNonNullString("mid")?.takeIf { qqDirectIdPattern.matches(it) }
        val cover = albumMid?.let { "https://y.gtimg.cn/music/photo_new/T002R800x800M000$it.jpg" }
        val durationMs = row.optLong("interval", 0L).coerceAtLeast(0L) * 1000L
        DirectCatalogHit("qq", mid, title, artist, albumName, durationMs, cover)
    }.distinctBy(DirectCatalogHit::trackId)
}

private suspend fun searchKuwoDirectHits(query: String): List<DirectCatalogHit> = withContext(Dispatchers.IO) {
    val clean = query.trim().take(100)
    if (clean.isEmpty()) return@withContext emptyList()
    val encoded = URLEncoder.encode(clean, Charsets.UTF_8.name())
    val url = "https://search.kuwo.cn/r.s?client=kt&all=$encoded&ft=music&cluster=0&strategy=2012&encoding=utf8&rformat=json&mobi=1&issubtitle=1&show_copyright_off=1&pn=0&rn=10"
    val body = withTimeoutOrNull(2_800L) { fetchKuwoSearchJson(url) } ?: return@withContext emptyList()
    parseKuwoDirectSearchHits(body)
}

private suspend fun fetchKuwoSearchJson(endpoint: String): String? = withContext(Dispatchers.IO) {
    val uri = runCatching { URI(endpoint) }.getOrNull() ?: return@withContext null
    if (uri.scheme != "https" || uri.host != "search.kuwo.cn" || uri.port !in setOf(-1, 443)) return@withContext null
    val startedAt = System.nanoTime()
    val conn = uri.toURL().openConnection() as HttpsURLConnection
    try {
        conn.connectTimeout = 2_400
        conn.readTimeout = 2_800
        conn.instanceFollowRedirects = false
        conn.setRequestProperty("User-Agent", "Mozilla/5.0 PrismWave/1.0.0")
        conn.setRequestProperty("Referer", "https://www.kuwo.cn/")
        conn.setRequestProperty("Accept", "application/json, text/plain;q=0.8")
        val status = conn.responseCode
        OnlineLookupDiagnostics.record(
            OnlineLookupDiagnostic(
                provider = "kuwo",
                status = status,
                parse = "n/a",
                cache = "bypass",
                elapsedMs = (System.nanoTime() - startedAt) / 1_000_000L,
                failure = onlineLookupFailure(status),
                phase = "transport",
            ),
        )
        if (status !in 200..299) return@withContext null
        if (conn.contentLength > 524_288) throw IOException("Kuwo search payload too large")
        val bytes = conn.inputStream.use { input ->
            val out = ByteArrayOutputStream()
            val buf = ByteArray(8192)
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buf)
                if (n < 0) break
                if (out.size() + n > 524_288) throw IOException("Kuwo search payload exceeds limit")
                out.write(buf, 0, n)
            }
            out.toByteArray()
        }
        bytes.toString(Charsets.UTF_8)
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        null
    } finally {
        conn.disconnect()
    }
}

private fun decodeKuwoText(raw: String): String = raw
    .replace("&amp;", "&")
    .replace("&apos;", "'")
    .replace("&#39;", "'")
    .replace("&quot;", "\"")
    .replace("&nbsp;", " ")
    .trim()

internal fun parseKuwoDirectSearchHits(body: String): List<DirectCatalogHit> {
    val trimmed = body.trimStart('\uFEFF').trim()
    if (!trimmed.startsWith('{')) return emptyList()
    val root = runCatching { JSONObject(trimmed) }.getOrNull() ?: return emptyList()
    val rows = root.optJSONArray("abslist")
        ?: root.optJSONObject("data")?.optJSONArray("list")
        ?: return emptyList()
    return (0 until minOf(rows.length(), 15)).mapNotNull { index ->
        val item = rows.optJSONObject(index) ?: return@mapNotNull null
        val rawRid = item.optNonNullString("MUSICRID")
            .ifBlank { item.optIdString("rid") }
            .ifBlank { item.optIdString("DC_TARGETID") }
            .trim()
        val trackId = rawRid.removePrefix("MUSIC_").removePrefix("music_").trim()
        if (trackId.isEmpty() || !trackId.all { it in '0'..'9' }) return@mapNotNull null
        val title = decodeKuwoText(
            item.optNonNullString("SONGNAME")
                .ifBlank { item.optNonNullString("NAME") }
                .ifBlank { item.optNonNullString("name") },
        ).takeIf(String::isNotBlank) ?: return@mapNotNull null
        val artist = decodeKuwoText(
            item.optNonNullString("ARTIST").ifBlank { item.optNonNullString("artist") },
        ).replace("&", ", ")
        val album = decodeKuwoText(
            item.optNonNullString("ALBUM").ifBlank { item.optNonNullString("album") },
        )
        val durationSec = item.optNonNullString("DURATION").toLongOrNull()
            ?: item.optLong("DURATION", item.optLong("duration", 0L))
        val durationMs = durationSec.coerceAtLeast(0L) * 1000L
        val rawCover = item.optNonNullString("hts_MVPIC")
            .ifBlank { item.optNonNullString("pic") }
            .ifBlank {
                val shortPath = item.optNonNullString("web_albumpic_short").trim().trimStart('/')
                if (shortPath.isNotEmpty()) "https://img4.kuwo.cn/star/albumcover/$shortPath" else ""
            }
        val cover = normalizeHttpsMediaUrl(rawCover)?.let(::upgradeHdArtworkUrl)
        DirectCatalogHit("kuwo", trackId, title, artist, album, durationMs, cover)
    }.distinctBy(DirectCatalogHit::trackId)
}
