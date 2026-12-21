package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.SystemClock
import android.util.AtomicFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URI
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Locale

internal data class TrackMetadataPatch(val artist: String? = null, val album: String? = null, val cover: String? = null)
internal data class TrackMetadataLookup(
    val rows: List<TrackMetadataCandidate>,
    val providerAvailable: Boolean,
    val retryableFailure: Boolean = false,
    val retryAfterMillis: Long? = null,
    val failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
    val status: Int? = null,
)
internal data class TrackMetadataCoverLookup(
    val uri: String? = null,
    val retryableFailure: Boolean = false,
    val retryAfterMillis: Long? = null,
    val failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
    val status: Int? = null,
)

internal class MetadataHttpFailure(
    val status: Int,
    val failure: OnlineLookupFailure,
    val retryAfterMillis: Long? = null,
) : IOException()

internal class TitleMetadataRepository(context: Context) {
    private val app = context.applicationContext
    private val directory = File(app.cacheDir, "album-art-enrichment-v1")
    private val dataFile = AtomicFile(File(app.filesDir, "metadata-enrichment-v1.json"))
    private val writeGate = Mutex()
    private val evicted = LinkedHashSet<String>()
    private val albumCovers = object : LinkedHashMap<String, String>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?) = size > 512
    }

    private fun albumCacheKey(artist: String?, album: String?): String? {
        val a = primaryArtistHint(artist)?.let(::normalizeTrackTag)?.takeIf(String::isNotBlank) ?: return null
        val b = usefulTag(album)?.let(::stripTitleBracketsAndSuffixes)?.let(::normalizeTrackTag)?.takeIf(String::isNotBlank) ?: return null
        return "$a|$b"
    }

    suspend fun cachedAlbumCover(artist: String?, album: String?): String? = withContext(Dispatchers.IO) {
        val key = albumCacheKey(artist, album) ?: return@withContext null
        val uri = synchronized(albumCovers) { albumCovers[key] } ?: return@withContext null
        val parsed = Uri.parse(uri)
        val name = parsed.lastPathSegment
        val file = if (parsed.scheme == "file" && !name.isNullOrEmpty()) File(directory, name) else null
        if (file != null && parsed.path == file.absolutePath && usableArtworkFile(file)) {
            file.setLastModified(System.currentTimeMillis())
            uri
        } else {
            synchronized(albumCovers) { albumCovers.remove(key) }
            null
        }
    }

    fun rememberAlbumCover(artist: String?, album: String?, uri: String?) {
        if (uri.isNullOrBlank()) return
        val key = albumCacheKey(artist, album) ?: return
        synchronized(albumCovers) { albumCovers[key] = uri }
    }

    fun clearAlbumCoverCache() {
        synchronized(albumCovers) { albumCovers.clear() }
        OnlineCoverFallback.clearHighResCache()
    }

    /** China-fast HD cover rescue for overseas/Deezer/Trends tracks (`<= 2.6s`, iTunes 1200 + NetEase + QQ 800). */
    suspend fun resolveHighResCover(track: CatalogTrack): String? {
        if (!allowed()) return null
        return OnlineCoverFallback.resolveHighResCover(track)
    }

    fun resetProviderHealth() {
        synchronized(providerFailures) {
            providerFailures.clear()
            providerDegradedUntil.clear()
        }
    }

    fun takeEvictedArtwork(): Set<String> = synchronized(evicted) {
        evicted.toSet().also { dropped ->
            evicted.clear()
            if (dropped.isNotEmpty()) {
                synchronized(albumCovers) { albumCovers.entries.removeAll { it.value in dropped } }
            }
        }
    }
    suspend fun missingArtwork(uris: Collection<String>): Set<String> = withContext(Dispatchers.IO) {
        uris.filterTo(linkedSetOf()) { uri ->
            val parsed = Uri.parse(uri)
            val name = parsed.lastPathSegment
            parsed.scheme != "file" || name.isNullOrEmpty() || parsed.path != File(directory,name).absolutePath ||
                !usableArtworkFile(File(directory,name))
        }
    }
    fun allowed() = OnlineMaterials.enabled(app)

    suspend fun read(): Map<String, TrackMetadataPatch> = withContext(Dispatchers.IO) {
        runCatching {
            JSONArray(String(dataFile.readFully(), Charsets.UTF_8)).let { rows ->
                (0 until minOf(rows.length(), 4096)).mapNotNull { i ->
                    val row = rows.optJSONObject(i) ?: return@mapNotNull null
                    val key = row.optNonNullString("id").takeIf(String::isNotBlank) ?: return@mapNotNull null
                    key to TrackMetadataPatch(row.optNonNullString("artist").takeIf(String::isNotBlank),
                        row.optNonNullString("album").takeIf(String::isNotBlank), row.optNonNullString("cover").takeIf { it.matches(Regex("[a-f0-9]{64}\\.jpg")) && File(directory,it).run { isFile && length() in 10L..4_194_304L } }
                            ?.let { Uri.fromFile(File(directory,it)).toString() })
                }.toMap(LinkedHashMap())
            }
        }.getOrDefault(emptyMap())
    }
    suspend fun write(rows: Map<String, TrackMetadataPatch>) = writeGate.withLock { withContext(Dispatchers.IO) {
        val json = JSONArray()
        rows.entries.toList().takeLast(4096).forEach { (id,row) ->
            val path = row.cover?.let { Uri.parse(it).lastPathSegment }
            json.put(JSONObject().put("id",id).put("artist",row.artist.orEmpty()).put("album",row.album.orEmpty()).put("cover",path.orEmpty()))
        }
        val stream = dataFile.startWrite()
        try { stream.write(json.toString().encodeToByteArray()); dataFile.finishWrite(stream) }
        catch (failure: Throwable) { dataFile.failWrite(stream); throw failure }
    } }

    private fun isProviderDegraded(provider: MetadataSource, now: Long): Boolean = synchronized(providerFailures) {
        (providerDegradedUntil[provider] ?: 0L) > now
    }

    private fun recordProviderSuccess(provider: MetadataSource) = synchronized(providerFailures) {
        providerFailures.remove(provider)
        providerDegradedUntil.remove(provider)
    }

    private fun recordProviderTransientFailure(provider: MetadataSource, now: Long) = synchronized(providerFailures) {
        val count = (providerFailures[provider] ?: 0) + 1
        providerFailures[provider] = count
        if (count >= 2) {
            providerDegradedUntil[provider] = now + PROVIDER_DEGRADED_COOLDOWN_MS
        }
    }

    suspend fun lookup(
        title: String,
        artist: String?,
        album: String?,
        durationMs: Long = 0L,
        needCover: Boolean = true,
    ): TrackMetadataLookup = withContext(Dispatchers.IO) {
        val queryTitle = networkTitle(title) ?: return@withContext TrackMetadataLookup(
            emptyList(), true, failure = OnlineLookupFailure.NO_MATCH,
        )
        val queryArtist = networkHint(artist)
        val queryAlbum = networkHint(album)
        val baseTitle = stripTitleBracketsAndSuffixes(queryTitle).ifBlank { queryTitle }
        val primaryArtist = primaryArtistHint(queryArtist)
        val supplementalEnabled = SupplementalArt.enabled(app)
        val nowStart = SystemClock.elapsedRealtime()
        val cnPreferred = Locale.getDefault().country.equals("CN", true) ||
            containsCjk(queryTitle) || containsCjk(queryArtist)

        val fastWave = buildList {
            if (supplementalEnabled) add(MetadataSource.NetEase)
            add(MetadataSource.ITunes)
            add(MetadataSource.GdStudio)
            if (!cnPreferred) add(MetadataSource.Deezer)
        }
        val slowWave = MetadataSource.entries.filterNot { it in fastWave }

        val outcomes = mutableListOf<MetadataSourceOutcome>()
        val allRows = mutableListOf<TrackMetadataCandidate>()
        var earlyMatched = false

        suspend fun runWave(providers: List<MetadataSource>, graceMs: Long) {
            if (providers.isEmpty() || earlyMatched) return
            val hasHealthy = providers.any { !isProviderDegraded(it, SystemClock.elapsedRealtime()) }
            coroutineScope {
                val channel = Channel<MetadataSourceOutcome>(providers.size)
                val jobs = providers.map { provider ->
                    launch {
                        val outcome = queryProvider(
                            provider = provider,
                            queryTitle = queryTitle,
                            baseTitle = baseTitle,
                            queryArtist = queryArtist,
                            primaryArtist = primaryArtist,
                            queryAlbum = queryAlbum,
                            tightTimeout = hasHealthy && isProviderDegraded(provider, nowStart),
                        )
                        channel.trySend(outcome)
                    }
                }
                var received = 0
                val total = jobs.size
                while (received < total) {
                    val next = if (earlyMatched) {
                        if (graceMs <= 0L) break
                        withTimeoutOrNull(graceMs) { channel.receive() } ?: break
                    } else {
                        channel.receive()
                    }
                    received++
                    outcomes += next
                    if (next.rows.isNotEmpty()) {
                        allRows += next.rows
                        if (!earlyMatched) {
                            val best = bestAutomaticMatch(queryTitle, queryArtist, queryAlbum, durationMs, allRows)
                            if (best != null) {
                                val coverReady = !needCover || safeCoverCandidates(
                                    listOf(best) + matchingTracks(queryTitle, queryArtist, queryAlbum, durationMs, allRows)
                                        .filter { sameArtistEntity(it.artist, best.artist) }
                                ).isNotEmpty()
                                if (coverReady) earlyMatched = true
                            }
                        }
                    }
                }
                jobs.forEach { if (it.isActive) it.cancel() }
                channel.close()
            }
        }

        // Wave 1: fastest CN-friendly / global official sources (NetEase + iTunes).
        runWave(fastWave, EARLY_RETURN_GRACE_MS)
        // Wave 2: fallback sources (MusicBrainz, Deezer, TheAudioDB) ONLY if Wave 1 didn't complete the match + cover.
        if (!earlyMatched && allowed()) {
            runWave(slowWave, EARLY_RETURN_GRACE_MS)
        }
        if (!allowed()) return@withContext TrackMetadataLookup(
            emptyList(), false, failure = OnlineLookupFailure.PERMISSION,
        )
        val extraAllowed = SupplementalArt.enabled(app)
        val permitted = outcomes.flatMap(MetadataSourceOutcome::rows).filter {
            extraAllowed || (it.source != MetadataSource.NetEase && it.source != MetadataSource.TheAudioDB)
        }
        val failure = strongestMetadataFailure(outcomes.map {
            MetadataFailureSignal(it.failure, it.status)
        })
        TrackMetadataLookup(
            permitted,
            providerAvailable = outcomes.any { it.attempted && it.available },
            retryableFailure = if (earlyMatched) false else metadataHasRetryableFailure(outcomes),
            retryAfterMillis = outcomes.mapNotNull(MetadataSourceOutcome::retryAfterMillis).maxOrNull(),
            failure = if (earlyMatched) OnlineLookupFailure.NONE
                else failure.failure.takeIf { it != OnlineLookupFailure.NONE }
                    ?: if (permitted.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
            status = if (earlyMatched) 200 else failure.status,
        )
    }

    private suspend fun queryProvider(
        provider: MetadataSource,
        queryTitle: String,
        baseTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        queryAlbum: String?,
        tightTimeout: Boolean,
    ): MetadataSourceOutcome {
        val startedAt = SystemClock.elapsedRealtime()
        fun report(
            status: Int? = null,
            parse: String = "n/a",
            failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
        ) {
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(
                provider.name.lowercase(), status,
                parse = parse, cache = "bypass",
                elapsedMs = SystemClock.elapsedRealtime() - startedAt, failure = failure,
            ))
        }
        currentCoroutineContext().ensureActive()
        if (!allowed()) {
            report(failure = OnlineLookupFailure.PERMISSION)
            return MetadataSourceOutcome(failure = OnlineLookupFailure.PERMISSION)
        }
        return when (provider) {
            MetadataSource.NetEase -> {
                if (!SupplementalArt.enabled(app)) {
                    report(failure = OnlineLookupFailure.PERMISSION)
                    return MetadataSourceOutcome(failure = OnlineLookupFailure.PERMISSION)
                }
                try {
                    val rows = netEaseArtRows(queryTitle, queryArtist)
                    if (!allowed() || !SupplementalArt.enabled(app)) return MetadataSourceOutcome()
                    val candidates = rows.map { row ->
                        val art = row.artworkUri?.let { publicImageUrl(it) }
                        TrackMetadataCandidate(row.id, row.title, row.artist, row.album, row.durationMs, provider, art)
                    }
                    recordProviderSuccess(provider)
                    report(200, "valid", failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                    MetadataSourceOutcome(
                        candidates, attempted = true, available = true,
                        failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                        status = 200,
                    )
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: MetadataHttpFailure) {
                    if (failure.failure == OnlineLookupFailure.TRANSIENT) {
                        recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    }
                    report(failure.status, if (failure.failure == OnlineLookupFailure.PARSE) "invalid" else "n/a", failure = failure.failure)
                    MetadataSourceOutcome(
                        attempted = true,
                        retryableFailure = metadataFailureRetryable(failure.failure),
                        retryAfterMillis = failure.retryAfterMillis,
                        failure = failure.failure,
                        status = failure.status,
                    )
                } catch (_: JSONException) {
                    report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                    MetadataSourceOutcome(
                        attempted = true, retryableFailure = true,
                        failure = OnlineLookupFailure.PARSE, status = 200,
                    )
                } catch (_: Exception) {
                    recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
            }
            MetadataSource.GdStudio -> {
                val budgetMs = if (tightTimeout) DEGRADED_PROVIDER_TIMEOUT_MS else ITUNES_TIMEOUT_MS
                val dashPair = if (queryArtist == null) splitDashArtistTitle(queryTitle) else null
                val cleanTerm = when {
                    dashPair != null -> "${stripTitleBracketsAndSuffixes(dashPair.first)} ${stripTitleBracketsAndSuffixes(dashPair.second)}"
                    else -> listOfNotNull(baseTitle, primaryArtist).joinToString(" ")
                }.replace(Regex("\\s+"), " ").trim().take(100)
                try {
                    val candidates = withTimeoutOrNull(budgetMs) {
                        val hits = GdStudioApi.shared.search("netease", cleanTerm, count = 8)
                        var picBudgetLeft = 3
                        val targetNorm = normalizeTrackTag(baseTitle)
                        hits.map { hit ->
                            val titleMatches = targetNorm.isNotBlank() &&
                                normalizeTrackTag(stripTitleBracketsAndSuffixes(hit.title)) == targetNorm
                            val resolvedCover = hit.coverUrl ?: if (titleMatches && picBudgetLeft > 0 && hit.picId != null) {
                                picBudgetLeft--
                                withTimeoutOrNull(1_500L) { GdStudioApi.shared.resolvePic("netease", hit.picId, 500) }
                            } else null
                            TrackMetadataCandidate(
                                id = hit.urlId,
                                title = hit.title,
                                artist = hit.artist,
                                album = hit.album,
                                durationMs = 0L,
                                source = provider,
                                coverRef = resolvedCover?.let { publicImageUrl(it) ?: it.takeIf { u -> allowedMetadataUrl(u, true) != null } },
                            )
                        }
                    } ?: return MetadataSourceOutcome(
                        attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT,
                    )
                    recordProviderSuccess(provider)
                    report(200, "valid", failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                    MetadataSourceOutcome(
                        candidates, attempted = true, available = true,
                        failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                        status = 200,
                    )
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
            }
            MetadataSource.TheAudioDB -> {
                // Only supplement an already identified artist + album. Never use an album
                // match to assign a missing artist or invent a track on that album.
                if (queryArtist == null || queryAlbum == null || !SupplementalArt.enabled(app))
                    return MetadataSourceOutcome()
                try {
                    val image = SupplementalArt.image(app, primaryArtist ?: queryArtist, queryAlbum)
                    if (!allowed() || !SupplementalArt.enabled(app)) return MetadataSourceOutcome()
                    val candidate = (image as? SupplementalArtImageResult.Found)?.let {
                        TrackMetadataCandidate("album-art", queryTitle, queryArtist, queryAlbum, 0, provider, it.url)
                    }
                    if (image is SupplementalArtImageResult.Found || image is SupplementalArtImageResult.NoMatch) {
                        recordProviderSuccess(provider)
                    } else if (image is SupplementalArtImageResult.Unavailable) {
                        recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    }
                    metadataArtworkOutcome(image, candidate)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: MetadataHttpFailure) {
                    report(failure.status, failure = failure.failure)
                    MetadataSourceOutcome(
                        attempted = true,
                        retryableFailure = metadataFailureRetryable(failure.failure),
                        retryAfterMillis = failure.retryAfterMillis,
                        failure = failure.failure,
                        status = failure.status,
                    )
                } catch (_: JSONException) {
                    report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.PARSE, status = 200)
                } catch (_: Exception) {
                    recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
            }
            MetadataSource.ITunes -> {
                val budgetMs = if (tightTimeout) DEGRADED_PROVIDER_TIMEOUT_MS else ITUNES_TIMEOUT_MS
                val deadline = SystemClock.elapsedRealtime() + budgetMs
                val dashPair = if (queryArtist == null) splitDashArtistTitle(queryTitle) else null
                val cleanTerm = when {
                    dashPair != null -> "${stripTitleBracketsAndSuffixes(dashPair.first)} ${stripTitleBracketsAndSuffixes(dashPair.second)}"
                    else -> listOfNotNull(baseTitle, primaryArtist).joinToString(" ")
                }.replace(Regex("\\s+"), " ").trim().take(100)
                val isCjk = containsCjk(queryTitle) || containsCjk(queryArtist)
                // Apple disabled public iTunes search under country=CN; HK/TW return full CJK + HK/TW/JP/KR catalogs
                // quickly from mainland China, while US returns optimal rankings for Western/English tracks.
                val storefronts = if (isCjk) listOf("HK", "TW", "US") else listOf("US", "HK")
                try {
                    val found = mutableListOf<TrackMetadataCandidate>()
                    var invalid = false
                    var lastHttpFailure: MetadataHttpFailure? = null
                    var lastTransientFailure = false
                    val maxStores = if (tightTimeout) 1 else 2
                    for (country in storefronts.take(maxStores)) {
                        currentCoroutineContext().ensureActive()
                        if (remainingTimeoutBudget(METADATA_JSON_TIMEOUT, deadline, SystemClock.elapsedRealtime()) == null) break
                        val url = "https://itunes.apple.com/search?term=${escaped(cleanTerm)}&country=$country&media=music&entity=song&limit=12"
                        val parsed = try {
                            titleMetadataRows(
                                JSONObject(fetchMetadataHttps(url, 640 * 1024, false, deadlineElapsedMs = deadline).decodeToString()),
                                provider,
                            )
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (failure: MetadataHttpFailure) {
                            lastHttpFailure = failure
                            if (found.isEmpty()) throw failure
                            break
                        } catch (_: JSONException) {
                            invalid = true
                            continue
                        } catch (_: Exception) {
                            lastTransientFailure = true
                            if (found.isEmpty()) throw IOException("iTunes lookup failed")
                            break
                        }
                        if (parsed == null) {
                            invalid = true
                            continue
                        }
                        found += parsed
                        if (hasExactMetadataCandidate(queryTitle, queryArtist, parsed) ||
                            (dashPair != null && matchingTracks(queryTitle, queryArtist, queryAlbum, 0L, parsed).isNotEmpty())
                        ) break
                    }
                    if (found.isEmpty() && lastHttpFailure != null) {
                        throw lastHttpFailure
                    } else if (found.isEmpty() && lastTransientFailure) {
                        throw IOException("iTunes lookup timed out")
                    } else if (found.isEmpty() && invalid) {
                        report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                        MetadataSourceOutcome(
                            attempted = true, retryableFailure = true,
                            failure = OnlineLookupFailure.PARSE, status = 200,
                        )
                    } else {
                        val rows = found.distinctBy(TrackMetadataCandidate::id)
                        recordProviderSuccess(provider)
                        report(200, "valid", failure = if (rows.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                        MetadataSourceOutcome(
                            rows, attempted = true, available = true,
                            failure = if (rows.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                            status = 200,
                        )
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: MetadataHttpFailure) {
                    if (failure.failure == OnlineLookupFailure.TRANSIENT) {
                        recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    }
                    report(failure.status, failure = failure.failure)
                    MetadataSourceOutcome(
                        attempted = true,
                        retryableFailure = metadataFailureRetryable(failure.failure),
                        retryAfterMillis = failure.retryAfterMillis,
                        failure = failure.failure,
                        status = failure.status,
                    )
                } catch (_: JSONException) {
                    report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                    MetadataSourceOutcome(
                        attempted = true, retryableFailure = true,
                        failure = OnlineLookupFailure.PARSE, status = 200,
                    )
                } catch (_: Exception) {
                    recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(
                        attempted = true, retryableFailure = true,
                        failure = OnlineLookupFailure.TRANSIENT,
                    )
                }
            }
            MetadataSource.MusicBrainz, MetadataSource.Deezer -> {
                val budgetMs = if (tightTimeout) DEGRADED_PROVIDER_TIMEOUT_MS else METADATA_JSON_TIMEOUT.totalMillis.toLong()
                val deadline = SystemClock.elapsedRealtime() + budgetMs
                val urls = when (provider) {
                    MetadataSource.MusicBrainz -> {
                        val dashPair = if (queryArtist == null) splitDashArtistTitle(queryTitle) else null
                        val mbTitle = dashPair?.second?.let(::stripTitleBracketsAndSuffixes)?.ifBlank { baseTitle } ?: baseTitle
                        val mbArtist = primaryArtist ?: dashPair?.first?.let(::primaryArtistHint)
                        val expr = "recording:${literal(mbTitle)}" +
                            mbArtist?.let { " AND artist:${literal(it)}" }.orEmpty()
                        listOf("https://musicbrainz.org/ws/2/recording/?query=${escaped(expr)}&fmt=json&limit=18")
                    }
                    MetadataSource.Deezer -> metadataSearchTerms(queryTitle, queryArtist, queryAlbum).map {
                        "https://api.deezer.com/search?q=${escaped(it)}&limit=18"
                    }
                }
                try {
                    val rows = if (provider == MetadataSource.MusicBrainz) {
                        // Reserve the 1.05s rate-limit slot under the mutex, NEVER hold the mutex across network I/O.
                        val waitMs = mbGate.withLock {
                            val now = SystemClock.elapsedRealtime()
                            val slot = maxOf(now, lastMb + 1050L)
                            lastMb = slot
                            (slot - now).coerceAtLeast(0L)
                        }
                        if (waitMs > 0L) delay(waitMs)
                        currentCoroutineContext().ensureActive()
                        if (!allowed()) null
                        else {
                            val mbDeadline = SystemClock.elapsedRealtime() + budgetMs
                            titleMetadataRows(
                                JSONObject(fetchMetadataHttps(urls.first(), 640 * 1024, false, deadlineElapsedMs = mbDeadline).decodeToString()),
                                provider,
                            )
                        }
                    } else {
                        val found = mutableListOf<TrackMetadataCandidate>()
                        var invalid = false
                        val maxUrls = if (tightTimeout) 1 else minOf(urls.size, 3)
                        for (url in urls.take(maxUrls)) {
                            currentCoroutineContext().ensureActive()
                            if (remainingTimeoutBudget(
                                    METADATA_JSON_TIMEOUT,
                                    deadline,
                                    SystemClock.elapsedRealtime(),
                                ) == null
                            ) break
                            val parsed = try {
                                titleMetadataRows(
                                    JSONObject(fetchMetadataHttps(
                                        url,
                                        640 * 1024,
                                        false,
                                        deadlineElapsedMs = deadline,
                                    ).decodeToString()),
                                    provider,
                                )
                            } catch (cancelled: CancellationException) {
                                throw cancelled
                            } catch (failure: MetadataHttpFailure) {
                                if (found.isEmpty()) throw failure
                                break
                            } catch (_: JSONException) {
                                invalid = true
                                continue
                            } catch (error: Exception) {
                                if (found.isEmpty()) throw error
                                break
                            }
                            if (parsed == null) {
                                invalid = true
                                // Deezer geo-blocked empty data array with total>0: degrade quickly instead of repeating 3x.
                                recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                                break
                            }
                            found += parsed
                            if (hasExactMetadataCandidate(queryTitle, queryArtist, parsed)) break
                        }
                        if (found.isEmpty() && invalid) null else found.distinctBy(TrackMetadataCandidate::id)
                    }
                    if (rows == null) {
                        report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                        MetadataSourceOutcome(
                            attempted = true, retryableFailure = true,
                            failure = OnlineLookupFailure.PARSE, status = 200,
                        )
                    } else {
                        recordProviderSuccess(provider)
                        report(200, "valid", failure = if (rows.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                        MetadataSourceOutcome(
                            rows, attempted = true, available = true,
                            failure = if (rows.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                            status = 200,
                        )
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: MetadataHttpFailure) {
                    if (failure.failure == OnlineLookupFailure.TRANSIENT) {
                        recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    }
                    report(failure.status, failure = failure.failure)
                    MetadataSourceOutcome(
                        attempted = true,
                        retryableFailure = metadataFailureRetryable(failure.failure),
                        retryAfterMillis = failure.retryAfterMillis,
                        failure = failure.failure,
                        status = failure.status,
                    )
                } catch (_: JSONException) {
                    report(200, "invalid", failure = OnlineLookupFailure.PARSE)
                    MetadataSourceOutcome(
                        attempted = true, retryableFailure = true,
                        failure = OnlineLookupFailure.PARSE, status = 200,
                    )
                } catch (_: Exception) {
                    recordProviderTransientFailure(provider, SystemClock.elapsedRealtime())
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(
                        attempted = true, retryableFailure = true,
                        failure = OnlineLookupFailure.TRANSIENT,
                    )
                }
            }
        }
    }

    suspend fun cover(options: List<TrackMetadataCandidate>): TrackMetadataCoverLookup = withContext(Dispatchers.IO) {
        fun permitted(url: String) = allowed() &&
            ((publicImageUrl(url) == null && publicImageUrl(url,true) == null) || SupplementalArt.enabled(app))
        val deadline = SystemClock.elapsedRealtime() + METADATA_COVER_LOOKUP_TIMEOUT_MS
        val routes = safeCoverCandidates(options).filter(::permitted).associateWith { url ->
            val key = MessageDigest.getInstance("SHA-256").digest(url.encodeToByteArray()).joinToString("") {
                "%02x".format(Locale.ROOT,it.toInt() and 255)
            }
            File(directory,"$key.jpg")
        }
        for ((url,file) in routes) {
            currentCoroutineContext().ensureActive()
            if (permitted(url) && usableArtworkFile(file)) {
                file.setLastModified(System.currentTimeMillis())
                return@withContext TrackMetadataCoverLookup(uri = Uri.fromFile(file).toString())
            }
        }
        var retryableFailure = false
        var retryAfterMillis: Long? = null
        val failures = mutableListOf<MetadataFailureSignal>()
        val failedHosts = hashSetOf<String>()
        for ((url,file) in routes) {
            currentCoroutineContext().ensureActive()
            if (!permitted(url)) continue
            val host = runCatching { URI(url).host?.lowercase(Locale.ROOT) }.getOrNull()
            if (host != null && host in failedHosts) continue
            if (remainingOperationTimeout(deadline, SystemClock.elapsedRealtime()) == null) break
            val body = try {
                fetchMetadataHttps(url, 3 * 1024 * 1024, true, deadlineElapsedMs = deadline)
            }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (failure: MetadataHttpFailure) {
                    retryableFailure = retryableFailure || metadataFailureRetryable(failure.failure)
                    retryAfterMillis = listOfNotNull(retryAfterMillis, failure.retryAfterMillis).maxOrNull()
                    failures += MetadataFailureSignal(failure.failure, failure.status)
                    null
                }
                catch (_: Exception) {
                    retryableFailure = true
                    if (host != null) failedHosts += host
                    failures += MetadataFailureSignal(OnlineLookupFailure.TRANSIENT)
                    null
                } ?: continue
            val data = normalizedMetadataImage(body)
            if (data == null) {
                retryableFailure = true
                failures += MetadataFailureSignal(OnlineLookupFailure.PARSE)
                continue
            }
            currentCoroutineContext().ensureActive()
            if (!permitted(url)) continue
            try {
                directory.mkdirs()
                val image = AtomicFile(file)
                val out = image.startWrite()
                try { out.write(data); image.finishWrite(out) }
                catch (failure: Throwable) { image.failWrite(out); throw failure }
            } catch (cancelled: CancellationException) { throw cancelled }
              catch (_: Exception) { continue }
            val covers = directory.listFiles { row -> row.extension == "jpg" }.orEmpty()
            var size = covers.sumOf(File::length)
            var count = covers.size
            for (old in covers.filter { it != file }.sortedBy(File::lastModified)) {
                if (size <= 96 * 1024 * 1024L && count <= 500) break
                val length = old.length()
                if (old.delete()) {
                    synchronized(evicted) { evicted += Uri.fromFile(old).toString() }
                    size -= length; count--
                }
            }
            return@withContext TrackMetadataCoverLookup(uri = Uri.fromFile(file).toString())
        }
        val failure = strongestMetadataFailure(failures)
        TrackMetadataCoverLookup(
            retryableFailure = retryableFailure,
            retryAfterMillis = retryAfterMillis,
            failure = failure.failure.takeIf { it != OnlineLookupFailure.NONE } ?: OnlineLookupFailure.NO_MATCH,
            status = failure.status,
        )
    }
    private companion object {
        const val EARLY_RETURN_GRACE_MS = 100L
        const val ITUNES_TIMEOUT_MS = 5_500L
        const val DEGRADED_PROVIDER_TIMEOUT_MS = 2_200L
        const val PROVIDER_DEGRADED_COOLDOWN_MS = 120_000L
        val mbGate = Mutex()
        var lastMb = 0L
        val providerFailures = HashMap<MetadataSource, Int>()
        val providerDegradedUntil = HashMap<MetadataSource, Long>()
    }
}

internal fun safeCoverCandidates(options: List<TrackMetadataCandidate>): List<String> {
    val providers = if (Locale.getDefault().country.equals("CN",true))
        listOf(MetadataSource.NetEase, MetadataSource.GdStudio, MetadataSource.ITunes, MetadataSource.MusicBrainz, MetadataSource.Deezer, MetadataSource.TheAudioDB)
        else listOf(MetadataSource.MusicBrainz, MetadataSource.Deezer, MetadataSource.ITunes, MetadataSource.NetEase, MetadataSource.GdStudio, MetadataSource.TheAudioDB)
    val perSource = providers.map { source -> options.filter { it.source == source }.flatMap(::coverUrls).distinct() }
    return (0..2).flatMap { index -> perSource.mapNotNull { it.getOrNull(index) } }
        .distinct().filter { allowedMetadataUrl(it, true) != null }.take(8)
}
internal fun allowedMetadataUrl(value: String, image: Boolean): URI? {
    val uri = runCatching { URI(value) }.getOrNull() ?: return null
    val host = uri.host?.lowercase(Locale.ROOT) ?: return null
    if (uri.scheme != "https" || uri.userInfo != null || uri.fragment != null || uri.port !in setOf(-1,443) ||
        uri.rawPath.isNullOrBlank()) return null
    val rawPath = uri.rawPath.orEmpty()
    if (image && (rawPath.contains("/d41d8cd98f00b204e9800998ecf8427e/") || rawPath.contains("/cover//") ||
            rawPath.endsWith("/18686200114669622.jpg") || rawPath.endsWith("/5639395138885805.jpg"))) return null
    fun below(domain: String) = host == domain || host.endsWith(".$domain")
    return uri.takeIf { if (image) below("coverartarchive.org") || below("archive.org") || below("dzcdn.net") ||
        (below("mzstatic.com") && rawPath.startsWith("/image/thumb/")) ||
        below("music.126.net") || below("kuwo.cn") || below("y.gtimg.cn") ||
        publicImageUrl(value) != null || publicImageUrl(value,true) != null
      else host == "musicbrainz.org" || host == "api.deezer.com" || host == "itunes.apple.com" }
}
private fun imageOrigin(uri: URI) = when {
    publicImageUrl(uri.toString()) != null -> "netease"
    publicImageUrl(uri.toString(),true) != null -> "audiodb"
    uri.host.endsWith("mzstatic.com",true) -> "itunes"
    uri.host.endsWith("dzcdn.net",true) -> "deezer"
    else -> "archive"
}

internal fun usableArtworkFile(file: File): Boolean {
    if (!file.isFile || file.length() !in 10L..4_194_304L) return false
    val bitmap = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = 64 }) ?: return false
    bitmap.recycle()
    return true
}

private fun escaped(v: String) = URLEncoder.encode(v, Charsets.UTF_8.name())
private fun literal(v: String) = "\"" + v.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

private suspend fun fetchMetadataHttps(
    url: String,
    limit: Int,
    image: Boolean,
    deadlineElapsedMs: Long? = null,
): ByteArray {
    var uri = allowedMetadataUrl(url,image) ?: throw IOException("Unknown metadata host")
    val timeout = if (image) METADATA_IMAGE_TIMEOUT else METADATA_JSON_TIMEOUT
    val deadline = deadlineElapsedMs ?: (SystemClock.elapsedRealtime() + timeout.totalMillis)
    repeat(4) {
        currentCoroutineContext().ensureActive()
        val startedAt = SystemClock.elapsedRealtime()
        val provider = when {
            uri.host.equals("musicbrainz.org", true) -> "musicbrainz"
            uri.host.equals("api.deezer.com", true) || uri.host.endsWith("dzcdn.net", true) -> "deezer"
            uri.host.equals("itunes.apple.com", true) || uri.host.endsWith("mzstatic.com", true) -> "itunes"
            uri.host.equals("music.163.com", true) || uri.host.endsWith("music.126.net", true) -> "netease"
            uri.host.equals("www.theaudiodb.com", true) -> "audiodb"
            uri.host.equals("coverartarchive.org", true) || uri.host.endsWith("archive.org", true) -> "coverartarchive"
            else -> "metadata"
        }
        val request = uri.toURL().openConnection() as HttpURLConnection
        var status: Int? = null
        var redirectHost: String? = null
        try {
            val budget = remainingTimeoutBudget(timeout, deadline, SystemClock.elapsedRealtime())
                ?: throw SocketTimeoutException()
            request.instanceFollowRedirects = false
            request.connectTimeout = budget.connectMillis
            request.readTimeout = budget.readMillis
            request.setRequestProperty("Accept", if (image) "image/*" else "application/json")
            request.setRequestProperty("User-Agent", "PrismFlow/0.1 (Android music player; https://github.com/shanbei2033/PrismWave)")
            status = request.responseCode
            redirectHost = request.getHeaderField("Location")?.let { location ->
                runCatching { uri.resolve(location).host }.getOrNull()
            }
            if (image && status in 300..399) {
                OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                    parse = "n/a", cache = "bypass", elapsedMs = SystemClock.elapsedRealtime() - startedAt,
                    phase = "transport"))
                val location = request.getHeaderField("Location") ?: throw IOException("No cover redirect")
                val target = allowedMetadataUrl(uri.resolve(location).toASCIIString(),true) ?: throw IOException("Unknown cover redirect")
                if (imageOrigin(target) != imageOrigin(uri)) throw IOException("Unexpected provider change")
                uri = target
                return@repeat
            }
            if (status != 200 || request.contentLengthLong > limit) {
                val failure = if (status == 200) OnlineLookupFailure.PARSE else onlineLookupFailure(status)
                OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                    parse = if (failure == OnlineLookupFailure.PARSE) "invalid" else "n/a", cache = "bypass",
                    elapsedMs = SystemClock.elapsedRealtime() - startedAt, failure = failure,
                    phase = "transport"))
                val retryAfter = metadataRetryAfter(
                    status, request.getHeaderField("Retry-After"), System.currentTimeMillis(),
                )
                throw MetadataHttpFailure(status, failure, retryAfter)
            }
            val result = request.inputStream.use { input ->
                val bytes = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    request.readTimeout = remainingReadTimeout(
                        deadline,
                        SystemClock.elapsedRealtime(),
                        timeout.readMillis,
                    ) ?: throw SocketTimeoutException()
                    val n = input.read(buffer)
                    if (n == -1) break
                    if (n <= 0 || n > limit - bytes.size()) throw IOException("Metadata body exceeds limit")
                    bytes.write(buffer,0,n)
                }
                bytes.toByteArray()
            }
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                parse = "n/a", cache = "bypass", elapsedMs = SystemClock.elapsedRealtime() - startedAt,
                phase = "transport"))
            return result
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: MetadataHttpFailure) {
            throw failure
        } catch (failure: Exception) {
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(provider, status, redirectHost,
                parse = "n/a", cache = "bypass",
                elapsedMs = SystemClock.elapsedRealtime() - startedAt, failure = OnlineLookupFailure.TRANSIENT,
                phase = "transport"))
            throw failure
        } finally { request.disconnect() }
    }
    throw IOException("Too many artwork redirects")
}

internal fun normalizedMetadataImage(data: ByteArray): ByteArray? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(data,0,data.size,bounds)
    if (bounds.outWidth !in 32..8192 || bounds.outHeight !in 32..8192 ||
        bounds.outWidth.toLong() * bounds.outHeight > 24_000_000L) return null
    val edge = maxOf(bounds.outWidth,bounds.outHeight)
    var down = 1
    while (edge / down > 1536) down *= 2
    val bitmap = BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = down }) ?: return null
    return try {
        val output = ByteArrayOutputStream()
        if (!bitmap.compress(Bitmap.CompressFormat.JPEG,91,output)) null else output.toByteArray()
    } finally { bitmap.recycle() }
}
