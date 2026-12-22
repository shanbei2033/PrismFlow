package io.github.shanbei2033.prismwave.nativeapp.catalog

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.SystemClock
import android.util.AtomicFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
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

internal enum class MetadataLookupChannel {
    ITunes,
    NetEase,
    QqMusic,
    GdStudio,
    Deezer,
    MusicBrainz,
    TheAudioDB,
}

/**
 * Thread-safe transient-failure circuit breaker for slow overseas providers (Deezer, MusicBrainz)
 * and cover hosts. After [failureThreshold] consecutive timeouts/transient errors, cools down for [cooldownMs] (60s).
 */
internal class MetadataProviderHealth(
    private val cooldownMs: Long = OVERSEAS_PROVIDER_COOLDOWN_MS,
    private val failureThreshold: Int = 2,
) {
    private val lock = Any()
    private val consecutiveFailures = HashMap<MetadataLookupChannel, Int>()
    private val cooledDownUntil = HashMap<MetadataLookupChannel, Long>()

    fun isInCooldown(channel: MetadataLookupChannel, nowMs: Long): Boolean = synchronized(lock) {
        (cooledDownUntil[channel] ?: 0L) > nowMs
    }

    fun recordSuccess(channel: MetadataLookupChannel) = synchronized(lock) {
        consecutiveFailures.remove(channel)
        cooledDownUntil.remove(channel)
    }

    fun recordTransientFailure(channel: MetadataLookupChannel, nowMs: Long) = synchronized(lock) {
        val count = (consecutiveFailures[channel] ?: 0) + 1
        consecutiveFailures[channel] = count
        if (count >= failureThreshold) {
            val nextUntil = if (nowMs > Long.MAX_VALUE - cooldownMs) Long.MAX_VALUE else nowMs + cooldownMs
            cooledDownUntil[channel] = nextUntil
        }
    }

    fun reset() = synchronized(lock) {
        consecutiveFailures.clear()
        cooledDownUntil.clear()
    }

    internal companion object {
        const val OVERSEAS_PROVIDER_COOLDOWN_MS = 60_000L
    }
}

/**
 * Two-wave China-first metadata & cover lookup engine:
 * - Wave 1 (concurrent, 2.8s): iTunes (HK/TW/US) + NetEase + QQ Music
 * - Bounded GDStudio fallback (2.2s): ONLY if Wave 1 misses AND GDStudio is not rate-limited
 * - Wave 2 (concurrent, 1.8s): Deezer + MusicBrainz (+ TheAudioDB if personal artwork enabled)
 *   ONLY if Wave 1 + optional GDStudio returned zero complete matches, skipping cooled-down overseas providers in 0ms.
 */
internal suspend fun executeMetadataLookupWaves(
    queryTitle: String,
    queryArtist: String?,
    queryAlbum: String?,
    durationMs: Long,
    needCover: Boolean,
    supplementalAudioDbEnabled: Boolean,
    providerHealth: MetadataProviderHealth,
    clockMs: () -> Long,
    isAllowed: () -> Boolean = { true },
    isGdStudioRateLimited: () -> Boolean = { GdStudioApi.shared.isRateLimitedNow() },
    wave1TimeoutMs: Long = METADATA_WAVE1_TIMEOUT_MS,
    gdStudioTimeoutMs: Long = METADATA_GDSTUDIO_TIMEOUT_MS,
    wave2TimeoutMs: Long = METADATA_WAVE2_OVERSEAS_TIMEOUT_MS,
    graceMs: Long = METADATA_EARLY_RETURN_GRACE_MS,
    queryChannel: suspend (MetadataLookupChannel, Long) -> MetadataSourceOutcome,
): TrackMetadataLookup {
    val outcomes = mutableListOf<MetadataSourceOutcome>()
    val allRows = mutableListOf<TrackMetadataCandidate>()
    var earlyMatched = false

    fun hasCompleteMatch(): Boolean {
        val best = bestAutomaticMatch(queryTitle, queryArtist, queryAlbum, durationMs, allRows) ?: return false
        if (!needCover) return true
        val matching = listOf(best) + matchingTracks(queryTitle, queryArtist, queryAlbum, durationMs, allRows)
            .filter { sameArtistEntity(it.artist, best.artist) }
        return safeCoverCandidates(matching).isNotEmpty()
    }

    suspend fun runWave(channels: List<MetadataLookupChannel>, timeoutMs: Long, skipCooledDown: Boolean) {
        if (channels.isEmpty() || earlyMatched || !isAllowed()) return
        val now = clockMs()
        val activeChannels = if (skipCooledDown) {
            channels.filterNot { providerHealth.isInCooldown(it, now) }
        } else {
            channels
        }
        if (activeChannels.isEmpty()) return

        coroutineScope {
            val channel = Channel<Pair<MetadataLookupChannel, MetadataSourceOutcome>>(activeChannels.size)
            val jobs = activeChannels.map { provider ->
                launch {
                    val outcome = try {
                        withTimeoutOrNull(timeoutMs) {
                            queryChannel(provider, timeoutMs)
                        } ?: MetadataSourceOutcome(
                            attempted = true,
                            retryableFailure = true,
                            failure = OnlineLookupFailure.TRANSIENT,
                        )
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        MetadataSourceOutcome(
                            attempted = true,
                            retryableFailure = true,
                            failure = OnlineLookupFailure.TRANSIENT,
                        )
                    }
                    if (outcome.attempted) {
                        if (outcome.available && outcome.failure != OnlineLookupFailure.TRANSIENT) {
                            providerHealth.recordSuccess(provider)
                        } else if (outcome.failure == OnlineLookupFailure.TRANSIENT) {
                            providerHealth.recordTransientFailure(provider, clockMs())
                        }
                    }
                    channel.trySend(provider to outcome)
                }
            }
            var received = 0
            val total = jobs.size
            try {
                while (received < total) {
                    val (_, next) = if (earlyMatched) {
                        if (graceMs <= 0L) break
                        withTimeoutOrNull(graceMs) { channel.receive() } ?: break
                    } else {
                        channel.receive()
                    }
                    received++
                    outcomes += next
                    if (next.rows.isNotEmpty()) {
                        allRows += next.rows
                        if (!earlyMatched && hasCompleteMatch()) {
                            earlyMatched = true
                        }
                    }
                }
            } finally {
                jobs.forEach { if (it.isActive) it.cancel() }
                channel.close()
            }
        }
    }

    // Wave 1: concurrent China-fast direct providers (iTunes HK/TW/US + NetEase + QQ Music).
    runWave(
        channels = listOf(MetadataLookupChannel.ITunes, MetadataLookupChannel.NetEase, MetadataLookupChannel.QqMusic),
        timeoutMs = wave1TimeoutMs,
        skipCooledDown = false,
    )

    // Bounded GDStudio fallback ONLY if Wave 1 missed AND GDStudio is not rate-limited.
    if (!earlyMatched && isAllowed() && !isGdStudioRateLimited()) {
        runWave(
            channels = listOf(MetadataLookupChannel.GdStudio),
            timeoutMs = gdStudioTimeoutMs,
            skipCooledDown = false,
        )
    }

    // Wave 2: overseas fallback (Deezer + MusicBrainz, tight 1.8s + 60s circuit breaker) ONLY when Wave 1 missed.
    if (!earlyMatched && isAllowed()) {
        val wave2 = buildList {
            add(MetadataLookupChannel.Deezer)
            add(MetadataLookupChannel.MusicBrainz)
            if (supplementalAudioDbEnabled) add(MetadataLookupChannel.TheAudioDB)
        }
        runWave(channels = wave2, timeoutMs = wave2TimeoutMs, skipCooledDown = true)
    }

    if (!isAllowed()) {
        return TrackMetadataLookup(emptyList(), false, failure = OnlineLookupFailure.PERMISSION)
    }

    val permitted = outcomes.flatMap(MetadataSourceOutcome::rows).filter {
        isStandardOnlineArtworkSourceAllowed(
            source = it.source,
            onlineMaterialsEnabled = true,
            personalArtworkEnabled = supplementalAudioDbEnabled,
        )
    }
    val failure = strongestMetadataFailure(outcomes.map {
        MetadataFailureSignal(it.failure, it.status)
    })
    return TrackMetadataLookup(
        rows = permitted,
        providerAvailable = outcomes.any { it.attempted && it.available },
        retryableFailure = if (earlyMatched) false else metadataHasRetryableFailure(outcomes),
        retryAfterMillis = outcomes.mapNotNull(MetadataSourceOutcome::retryAfterMillis).maxOrNull(),
        failure = if (earlyMatched) OnlineLookupFailure.NONE
            else failure.failure.takeIf { it != OnlineLookupFailure.NONE }
                ?: if (permitted.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
        status = if (earlyMatched) 200 else failure.status,
    )
}

internal const val METADATA_EARLY_RETURN_GRACE_MS = 100L
internal const val METADATA_WAVE1_TIMEOUT_MS = 2_800L
internal const val METADATA_GDSTUDIO_TIMEOUT_MS = 2_200L
internal const val METADATA_WAVE2_OVERSEAS_TIMEOUT_MS = 1_800L
internal const val METADATA_OVERSEAS_IMAGE_TIMEOUT_MS = 2_500L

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
        providerHealth.reset()
        synchronized(overseasHostFailures) {
            overseasHostFailures.clear()
            overseasHostCooledUntil.clear()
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
        executeMetadataLookupWaves(
            queryTitle = queryTitle,
            queryArtist = queryArtist,
            queryAlbum = queryAlbum,
            durationMs = durationMs,
            needCover = needCover,
            supplementalAudioDbEnabled = SupplementalArt.enabled(app),
            providerHealth = providerHealth,
            clockMs = { SystemClock.elapsedRealtime() },
            isAllowed = { allowed() },
            isGdStudioRateLimited = { GdStudioApi.shared.isRateLimitedNow() },
            queryChannel = { channel, budgetMs ->
                queryChannel(
                    channel = channel,
                    queryTitle = queryTitle,
                    baseTitle = baseTitle,
                    queryArtist = queryArtist,
                    primaryArtist = primaryArtist,
                    queryAlbum = queryAlbum,
                    budgetMs = budgetMs,
                )
            },
        )
    }

    private suspend fun queryChannel(
        channel: MetadataLookupChannel,
        queryTitle: String,
        baseTitle: String,
        queryArtist: String?,
        primaryArtist: String?,
        queryAlbum: String?,
        budgetMs: Long,
    ): MetadataSourceOutcome {
        val startedAt = SystemClock.elapsedRealtime()
        val diagnosticProvider = when (channel) {
            MetadataLookupChannel.QqMusic -> "qq"
            else -> channel.name.lowercase(Locale.ROOT)
        }
        fun report(
            status: Int? = null,
            parse: String = "n/a",
            failure: OnlineLookupFailure = OnlineLookupFailure.NONE,
        ) {
            OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(
                diagnosticProvider, status,
                parse = parse, cache = "bypass",
                elapsedMs = SystemClock.elapsedRealtime() - startedAt, failure = failure,
            ))
        }
        currentCoroutineContext().ensureActive()
        if (!allowed()) {
            report(failure = OnlineLookupFailure.PERMISSION)
            return MetadataSourceOutcome(failure = OnlineLookupFailure.PERMISSION)
        }
        return when (channel) {
            MetadataLookupChannel.NetEase -> {
                try {
                    val rows = netEaseArtRows(queryTitle, queryArtist)
                    if (!allowed()) return MetadataSourceOutcome()
                    val candidates = rows.map { row ->
                        val art = row.artworkUri?.let(::upgradeHdArtworkUrl)?.let { publicImageUrl(it) }
                        TrackMetadataCandidate(row.id, row.title, row.artist, row.album, row.durationMs, MetadataSource.NetEase, art)
                    }
                    report(200, "valid", failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                    MetadataSourceOutcome(
                        candidates, attempted = true, available = true,
                        failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                        status = 200,
                    )
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: MetadataHttpFailure) {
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
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
            }
            MetadataLookupChannel.QqMusic -> {
                try {
                    val rows = qqArtRows(queryTitle, queryArtist)
                    if (!allowed()) return MetadataSourceOutcome()
                    val candidates = rows.map { row ->
                        val art = row.artworkUri?.let(::upgradeHdArtworkUrl)?.takeIf { allowedMetadataUrl(it, true) != null }
                        TrackMetadataCandidate(
                            id = "qq:${row.providerTrackId ?: row.id}",
                            title = row.title,
                            artist = row.artist,
                            album = row.album,
                            durationMs = row.durationMs,
                            source = MetadataSource.GdStudio,
                            coverRef = art,
                        )
                    }
                    report(200, "valid", failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                    MetadataSourceOutcome(
                        candidates, attempted = true, available = true,
                        failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                        status = 200,
                    )
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
            }
            MetadataLookupChannel.GdStudio -> {
                if (GdStudioApi.shared.isRateLimitedNow()) {
                    return MetadataSourceOutcome(attempted = false)
                }
                val dashPair = if (queryArtist == null) splitDashArtistTitle(queryTitle) else null
                val cleanTerm = when {
                    dashPair != null -> "${stripTitleBracketsAndSuffixes(dashPair.first)} ${stripTitleBracketsAndSuffixes(dashPair.second)}"
                    else -> listOfNotNull(baseTitle, primaryArtist).joinToString(" ")
                }.replace(Regex("\\s+"), " ").trim().take(100)
                try {
                    val candidates = withTimeoutOrNull(budgetMs) {
                        val hits = GdStudioApi.shared.search("netease", cleanTerm, count = 6)
                        var picBudgetLeft = 1
                        val targetNorm = normalizeTrackTag(baseTitle)
                        hits.map { hit ->
                            val titleMatches = targetNorm.isNotBlank() &&
                                normalizeTrackTag(stripTitleBracketsAndSuffixes(hit.title)) == targetNorm
                            val resolvedCover = hit.coverUrl ?: if (titleMatches && picBudgetLeft > 0 && hit.picId != null && !GdStudioApi.shared.isRateLimitedNow()) {
                                picBudgetLeft--
                                withTimeoutOrNull(1_000L) { GdStudioApi.shared.resolvePic("netease", hit.picId, 500) }
                            } else null
                            TrackMetadataCandidate(
                                id = hit.urlId,
                                title = hit.title,
                                artist = hit.artist,
                                album = hit.album,
                                durationMs = 0L,
                                source = MetadataSource.GdStudio,
                                coverRef = resolvedCover?.let { publicImageUrl(it) ?: it.takeIf { u -> allowedMetadataUrl(u, true) != null } },
                            )
                        }
                    } ?: return MetadataSourceOutcome(
                        attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT,
                    )
                    report(200, "valid", failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE)
                    MetadataSourceOutcome(
                        candidates, attempted = true, available = true,
                        failure = if (candidates.isEmpty()) OnlineLookupFailure.NO_MATCH else OnlineLookupFailure.NONE,
                        status = 200,
                    )
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
            }
            MetadataLookupChannel.TheAudioDB -> {
                // Only supplement an already identified artist + album. Never use an album
                // match to assign a missing artist or invent a track on that album.
                if (queryArtist == null || queryAlbum == null || !SupplementalArt.enabled(app))
                    return MetadataSourceOutcome()
                try {
                    val image = SupplementalArt.image(app, primaryArtist ?: queryArtist, queryAlbum)
                    if (!allowed() || !SupplementalArt.enabled(app)) return MetadataSourceOutcome()
                    val candidate = (image as? SupplementalArtImageResult.Found)?.let {
                        TrackMetadataCandidate("album-art", queryTitle, queryArtist, queryAlbum, 0, MetadataSource.TheAudioDB, it.url)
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
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(attempted = true, retryableFailure = true, failure = OnlineLookupFailure.TRANSIENT)
                }
            }
            MetadataLookupChannel.ITunes -> {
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
                    for (country in storefronts.take(2)) {
                        currentCoroutineContext().ensureActive()
                        if (remainingTimeoutBudget(METADATA_JSON_TIMEOUT, deadline, SystemClock.elapsedRealtime()) == null) break
                        val url = "https://itunes.apple.com/search?term=${escaped(cleanTerm)}&country=$country&media=music&entity=song&limit=12"
                        val parsed = try {
                            titleMetadataRows(
                                JSONObject(fetchMetadataHttps(url, 640 * 1024, false, deadlineElapsedMs = deadline).decodeToString()),
                                MetadataSource.ITunes,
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
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(
                        attempted = true, retryableFailure = true,
                        failure = OnlineLookupFailure.TRANSIENT,
                    )
                }
            }
            MetadataLookupChannel.MusicBrainz, MetadataLookupChannel.Deezer -> {
                val source = if (channel == MetadataLookupChannel.MusicBrainz) MetadataSource.MusicBrainz else MetadataSource.Deezer
                val deadline = SystemClock.elapsedRealtime() + budgetMs
                val urls = when (channel) {
                    MetadataLookupChannel.MusicBrainz -> {
                        val dashPair = if (queryArtist == null) splitDashArtistTitle(queryTitle) else null
                        val mbTitle = dashPair?.second?.let(::stripTitleBracketsAndSuffixes)?.ifBlank { baseTitle } ?: baseTitle
                        val mbArtist = primaryArtist ?: dashPair?.first?.let(::primaryArtistHint)
                        val expr = "recording:${literal(mbTitle)}" +
                            mbArtist?.let { " AND artist:${literal(it)}" }.orEmpty()
                        listOf("https://musicbrainz.org/ws/2/recording/?query=${escaped(expr)}&fmt=json&limit=18")
                    }
                    MetadataLookupChannel.Deezer -> metadataSearchTerms(queryTitle, queryArtist, queryAlbum).map {
                        "https://api.deezer.com/search?q=${escaped(it)}&limit=18"
                    }
                }
                try {
                    val rows = if (channel == MetadataLookupChannel.MusicBrainz) {
                        val waitMs = mbGate.withLock {
                            val now = SystemClock.elapsedRealtime()
                            val slot = maxOf(now, lastMb + 1050L)
                            lastMb = slot
                            (slot - now).coerceAtLeast(0L)
                        }
                        if (waitMs > 0L) delay(waitMs)
                        currentCoroutineContext().ensureActive()
                        if (!allowed() || remainingTimeoutBudget(METADATA_JSON_TIMEOUT, deadline, SystemClock.elapsedRealtime()) == null) null
                        else {
                            titleMetadataRows(
                                JSONObject(fetchMetadataHttps(urls.first(), 640 * 1024, false, deadlineElapsedMs = deadline).decodeToString()),
                                source,
                            )
                        }
                    } else {
                        val found = mutableListOf<TrackMetadataCandidate>()
                        var invalid = false
                        // Under tight 1.8s Wave-2 budget, probe at most the top search query for Deezer.
                        for (url in urls.take(1)) {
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
                                    source,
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
                    report(failure = OnlineLookupFailure.TRANSIENT)
                    MetadataSourceOutcome(
                        attempted = true, retryableFailure = true,
                        failure = OnlineLookupFailure.TRANSIENT,
                    )
                }
            }
        }
    }

    private fun isOverseasHostCooledDown(host: String, now: Long): Boolean = synchronized(overseasHostFailures) {
        (overseasHostCooledUntil[host] ?: 0L) > now
    }

    private fun recordOverseasHostSuccess(host: String) = synchronized(overseasHostFailures) {
        overseasHostFailures.remove(host)
        overseasHostCooledUntil.remove(host)
    }

    private fun recordOverseasHostFailure(host: String, now: Long) = synchronized(overseasHostFailures) {
        val count = (overseasHostFailures[host] ?: 0) + 1
        overseasHostFailures[host] = count
        if (count >= 2) {
            overseasHostCooledUntil[host] = now + MetadataProviderHealth.OVERSEAS_PROVIDER_COOLDOWN_MS
        }
    }

    suspend fun cover(options: List<TrackMetadataCandidate>): TrackMetadataCoverLookup = withContext(Dispatchers.IO) {
        fun permitted(url: String) = isMetadataCoverUrlPermitted(url, allowed(), SupplementalArt.enabled(app))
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
            val overseas = isOverseasCoverUrl(url)
            val nowMs = SystemClock.elapsedRealtime()
            if (overseas && host != null && isOverseasHostCooledDown(host, nowMs)) continue
            if (remainingOperationTimeout(deadline, nowMs) == null) break
            val attemptDeadline = if (overseas) minOf(deadline, nowMs + METADATA_OVERSEAS_IMAGE_TIMEOUT_MS) else deadline
            val body = try {
                fetchMetadataHttps(url, 3 * 1024 * 1024, true, deadlineElapsedMs = attemptDeadline).also {
                    if (overseas && host != null) recordOverseasHostSuccess(host)
                }
            }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (failure: MetadataHttpFailure) {
                    retryableFailure = retryableFailure || metadataFailureRetryable(failure.failure)
                    retryAfterMillis = listOfNotNull(retryAfterMillis, failure.retryAfterMillis).maxOrNull()
                    if (overseas && host != null && failure.failure == OnlineLookupFailure.TRANSIENT) {
                        recordOverseasHostFailure(host, SystemClock.elapsedRealtime())
                    }
                    failures += MetadataFailureSignal(failure.failure, failure.status)
                    null
                }
                catch (_: Exception) {
                    retryableFailure = true
                    if (host != null) {
                        failedHosts += host
                        if (overseas) recordOverseasHostFailure(host, SystemClock.elapsedRealtime())
                    }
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
        val mbGate = Mutex()
        var lastMb = 0L
        val providerHealth = MetadataProviderHealth()
        val overseasHostFailures = HashMap<String, Int>()
        val overseasHostCooledUntil = HashMap<String, Long>()
    }
}

internal fun safeCoverCandidates(options: List<TrackMetadataCandidate>): List<String> {
    val providers = if (Locale.getDefault().country.equals("CN", true)) {
        listOf(
            MetadataSource.NetEase,
            MetadataSource.ITunes,
            MetadataSource.GdStudio,
            MetadataSource.MusicBrainz,
            MetadataSource.Deezer,
            MetadataSource.TheAudioDB,
        )
    } else {
        listOf(
            MetadataSource.ITunes,
            MetadataSource.NetEase,
            MetadataSource.GdStudio,
            MetadataSource.MusicBrainz,
            MetadataSource.Deezer,
            MetadataSource.TheAudioDB,
        )
    }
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
        below("music.126.net") || below("kuwo.cn") || below("y.gtimg.cn") || below("gtimg.cn") ||
        publicImageUrl(value) != null || publicImageUrl(value,true) != null
      else host == "musicbrainz.org" || host == "api.deezer.com" || host == "itunes.apple.com" }
}
private fun imageOrigin(uri: URI) = when {
    publicImageUrl(uri.toString()) != null -> "netease"
    publicImageUrl(uri.toString(),true) != null -> "audiodb"
    uri.host.endsWith("mzstatic.com",true) -> "itunes"
    uri.host.endsWith("gtimg.cn",true) -> "qq"
    uri.host.endsWith("kuwo.cn",true) -> "kuwo"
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
            uri.host.endsWith("gtimg.cn", true) -> "qq"
            uri.host.endsWith("kuwo.cn", true) -> "kuwo"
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
            if (image) {
                val h = uri.host?.lowercase(Locale.ROOT).orEmpty()
                when {
                    h == "music.126.net" || h.endsWith(".126.net") ->
                        request.setRequestProperty("Referer", "https://music.163.com/")
                    h == "y.gtimg.cn" || h.endsWith(".gtimg.cn") ->
                        request.setRequestProperty("Referer", "https://y.qq.com/")
                    h == "kuwo.cn" || h.endsWith(".kuwo.cn") ->
                        request.setRequestProperty("Referer", "https://www.kuwo.cn/")
                }
            }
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
