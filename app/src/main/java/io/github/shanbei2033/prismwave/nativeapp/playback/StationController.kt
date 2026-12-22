package io.github.shanbei2033.prismwave.nativeapp.playback

import android.content.Context
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry
import io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogTrack
import io.github.shanbei2033.prismwave.nativeapp.catalog.OnlineCoverFallback
import io.github.shanbei2033.prismwave.nativeapp.hits.*
import java.time.Instant
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal data class StationState(
    val position: HitsPosition? = null,
    val active: Boolean = false,
    val loading: Boolean = false,
    val error: Boolean = false,
    val queuedAfterStation: Int = 0,
    val buffering: Boolean = false,
    val upcoming: List<HitsProgram> = emptyList(),
    val channelId: String = PRISM_RADIO_DEFAULT_CHANNEL_ID,
    val channels: List<PrismRadioChannel> = emptyList(),
    val daypartKey: String? = null,
)

/** Main-thread, process-local link to the bound service; the service owns the only player and ticker. */
internal object NativeStation {
    private val mutable = MutableStateFlow(StationState())
    val state = mutable.asStateFlow()
    var controller: StationController? = null
    fun publish(state: StationState) { mutable.value = state }
    fun reset(owner: StationController) {
        if (controller !== owner) return
        controller = null
        publish(StationState())
    }
}

internal data class ResolvedRadioStream(
    val url: String,
    val headers: Map<String, String> = emptyMap(),
    val coverUrl: String? = null,
)

private val RadioChinaProviders = setOf("netease", "qq", "kuwo", "kugou", "migu", "joox")

internal fun radioCatalogTrack(program: HitsProgram): CatalogTrack {
    val normalizedProvider = program.provider.trim().lowercase(Locale.ROOT)
    val isChinaProvider = normalizedProvider in RadioChinaProviders
    return CatalogTrack(
        id = "hits:${program.id}",
        title = program.title,
        artist = program.artist,
        album = program.album,
        durationMs = program.durationMs,
        artworkUri = program.coverUrl,
        playbackUri = null, // Never pass overseas api.audius.co URL so China resolver runs first.
        provider = if (isChinaProvider) normalizedProvider else null,
        providerTrackId = if (isChinaProvider) program.providerTrackId?.takeIf(String::isNotBlank) else null,
    )
}

internal fun HitsSchedule.upcomingPrograms(
    now: Instant,
    current: HitsProgram? = null,
    limit: Int = 24,
): List<HitsProgram> = programs
    .asSequence()
    .filter { program ->
        val isCurrentSlot = current != null &&
            program.id == current.id &&
            program.window.start == current.window.start
        !isCurrentSlot &&
            (program.window.start.isAfter(now) || program.window.end.isAfter(now))
    }
    .sortedBy { it.window.start }
    .take(limit.coerceAtLeast(0))
    .toList()

internal fun computeSafeRadioOffsetMs(item: HitsProgram, now: Instant): Long? {
    if (!now.isBefore(item.window.end)) return null
    val elapsed = (now.toEpochMilli() - item.window.start.toEpochMilli()).coerceAtLeast(0L)
    val ceiling = if (item.durationMs > 2_000L) item.durationMs - 2_000L else item.durationMs
    return if (ceiling > 0L) elapsed.coerceAtMost(ceiling) else elapsed
}

private suspend fun resolveHitsProgramForChina(
    appContext: Context?,
    program: HitsProgram,
    excludedUrls: Set<String>,
): ResolvedRadioStream? {
    val ctx = appContext?.applicationContext
    if (ctx != null) {
        val catalogTrack = radioCatalogTrack(program)
        OnlineQueueCatalogRegistry.ensureBridge(ctx)
        OnlineQueueCatalogRegistry.remember(catalogTrack)
        val resolver = OnlineQueueCatalogRegistry.resolver(ctx)
        if (excludedUrls.isEmpty()) {
            val cached = resolver.cachedResolution(catalogTrack)
            if (cached != null && cached.playbackUrl.isNotBlank()) {
                OnlineMediaResolverBridge.rememberHeaders(cached.playbackUrl, cached.headers)
                return ResolvedRadioStream(
                    url = cached.playbackUrl,
                    headers = cached.headers,
                    coverUrl = cached.coverUrl ?: program.coverUrl,
                )
            }
        }
        val chinaHit = try {
            resolver.resolve(catalogTrack, excludedUrls = excludedUrls)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
        if (chinaHit != null && chinaHit.playbackUrl.isNotBlank()) {
            OnlineMediaResolverBridge.rememberHeaders(chinaHit.playbackUrl, chinaHit.headers)
            return ResolvedRadioStream(
                url = chinaHit.playbackUrl,
                headers = chinaHit.headers,
                coverUrl = chinaHit.coverUrl ?: program.coverUrl,
            )
        }
    }
    val fallbackUrl = program.audioUrl?.takeIf {
        it.startsWith("https://", ignoreCase = true) && it !in excludedUrls
    }
    return fallbackUrl?.let {
        ResolvedRadioStream(url = it, headers = emptyMap(), coverUrl = program.coverUrl)
    }
}

private suspend fun resolveRadioProgramCover(
    appContext: Context?,
    program: HitsProgram,
): String? {
    val existing = program.coverUrl?.takeIf(String::isNotBlank)
    if (existing != null) return existing
    val ctx = appContext?.applicationContext ?: return null
    val hd = try {
        OnlineCoverFallback.resolveHighResCover(
            title = program.title,
            artist = program.artist,
            album = program.album,
            durationMs = program.durationMs,
        )
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        null
    }
    if (!hd.isNullOrBlank()) return hd
    return try {
        OnlineCoverFallback.resolve(
            app = ctx,
            title = program.title,
            artist = program.artist,
            album = program.album,
            durationMs = program.durationMs,
        )
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        null
    }
}

private fun readPersistedRadioChannelId(
    appContext: Context?,
    catalog: PrismRadioCatalogEngine?,
): String {
    val saved = appContext?.applicationContext
        ?.getSharedPreferences("native-settings-v1", Context.MODE_PRIVATE)
        ?.getString("radio-channel-id", PRISM_RADIO_DEFAULT_CHANNEL_ID)
    return catalog?.channelOrDefault(saved)?.id
        ?: saved?.trim()?.takeIf(String::isNotEmpty)
        ?: PRISM_RADIO_DEFAULT_CHANNEL_ID
}

internal class StationController(
    private val player: Player,
    private val scope: CoroutineScope,
    private val beforeStart: () -> Unit,
    private val onQueueChanged: () -> Unit = {},
    private val appContext: Context? = null,
    private val resolveProgram: suspend (HitsProgram, Set<String>) -> ResolvedRadioStream? = { program, excluded ->
        resolveHitsProgramForChina(appContext, program, excluded)
    },
    private val isProgramCached: suspend (HitsProgram) -> Boolean = { program ->
        appContext != null && withContext(Dispatchers.IO) {
            NativeAudioCache.isCompletelyCached(
                appContext,
                OnlineMediaResolverBridge.canonicalTrackCacheKey("hits:${program.id}"),
            )
        }
    },
    private val invalidateProgram: (HitsProgram) -> Unit = { program ->
        appContext?.let { OnlineQueueCatalogRegistry.resolver(it).invalidate("hits:${program.id}") }
    },
    private val evictProgramCache: suspend (HitsProgram) -> Unit = { program ->
        appContext?.let {
            NativeAudioCache.evict(it, OnlineMediaResolverBridge.canonicalTrackCacheKey("hits:${program.id}"))
        }
    },
    private val precacheProgram: suspend (HitsProgram, ResolvedRadioStream) -> Unit = { program, stream ->
        val ctx = appContext
        if (ctx != null && stream.url.startsWith("https://", ignoreCase = true)) {
            NativeAudioCache.precache(
                context = ctx,
                url = stream.url,
                cacheKey = OnlineMediaResolverBridge.canonicalTrackCacheKey("hits:${program.id}"),
                headers = stream.headers,
                expectedDurationMs = program.durationMs,
            )
        }
    },
    private val nowProvider: () -> Instant = { Instant.now() },
    private val startTicker: Boolean = true,
    private val buildMediaItem: (PlaybackTrack) -> MediaItem = { it.toMediaItem() },
    private val radioCatalog: PrismRadioCatalogEngine? = appContext?.let(PrismRadioCatalogEngine::forContext),
    private val resolveProgramCover: suspend (HitsProgram) -> String? = { program ->
        resolveRadioProgramCover(appContext, program)
    },
    private val radioCatalogSync: (suspend (Boolean) -> Boolean)? = appContext?.let { ctx ->
        val repo = HitsScheduleRepository.forContext(ctx)
        val sync: suspend (Boolean) -> Boolean = { force -> repo.refreshCloudCatalogIfNeeded(force = force) }
        sync
    },
) : Player.Listener {
    private data class Queue(
        val items: List<MediaItem>, val index: Int, val position: Long,
        val autoplay: Boolean, val repeat: Int, val shuffle: Boolean
    )
    private var selectedChannelId: String = readPersistedRadioChannelId(appContext, radioCatalog)
    private var schedule: HitsSchedule? = null
    private var load: Job? = null
    private var cloudSyncJob: Job? = null
    private var resolveJob: Job? = null
    private var prewarmNextJob: Job? = null
    private var previewPrewarmJob: Job? = null
    private var coverWarmJob: Job? = null
    private var resolvingSlot: String? = null
    private var activeSlot: String? = null
    private var activeProgram: HitsProgram? = null
    private var activeResolvedUrl: String? = null
    private var fallbackAttemptedSlot: String? = null
    private var failedSlot: String? = null
    private var forceFreshNextResolve = false
    private var lastPrewarmedKey: String? = null
    private var lastPrewarmedEpoch = 0
    private var lastPrewarmedCompleted = false
    private var playbackReadySignal: CompletableDeferred<Unit>? = null
    private var previewPrewarmSlot: String? = null
    private var previewPrewarmEpoch = 0
    private var lastPreviewPrewarmedKey: String? = null
    private var completedPreviewPrewarmKey: String? = null
    private var inFlightPreviewDeferred: CompletableDeferred<ResolvedRadioStream?>? = null
    /** Used exclusively to finish an actively playing track after a mid-song cloud catalog hot-swap. */
    private var overrideProgram: HitsProgram? = null
    private var overrideStartedAt: Instant? = null
    private val resolvedCovers = object : LinkedHashMap<String, String>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, String>?): Boolean = size > 128
    }
    private var revision = 0
    private var lastFetchAt = 0L
    private var prior: Queue? = null
    private var pendingStart = false
    private var internalMutationDepth = 0
    private val queueEdits = StationQueueEdits<MediaItem>()
    private val session = newSession()
    val active: Boolean get() = session.active
    val currentChannelId: String get() = selectedChannelId

    private fun slotKey(program: HitsProgram): String = "${program.id}:${program.window.start}"

    private fun rememberCover(programId: String, coverUrl: String?) {
        val clean = coverUrl?.trim()?.takeIf(String::isNotEmpty) ?: return
        synchronized(resolvedCovers) { resolvedCovers[programId] = clean }
    }

    private fun cachedCover(program: HitsProgram): String? =
        program.coverUrl?.takeIf(String::isNotBlank)
            ?: synchronized(resolvedCovers) { resolvedCovers[program.id] }

    private fun decorateProgram(program: HitsProgram): HitsProgram {
        val cover = cachedCover(program)
        return if (cover != null && cover != program.coverUrl) program.copy(coverUrl = cover) else program
    }

    private fun decoratePosition(position: HitsPosition?): HitsPosition? = position?.copy(
        current = position.current?.let(::decorateProgram),
        next = position.next?.let(::decorateProgram),
    )

    private fun nextProgramAfter(loaded: HitsSchedule, current: HitsProgram): HitsProgram? {
        if (loaded.programs.isEmpty()) return null
        val idx = loaded.programs.indexOfFirst { it.id == current.id && it.window.start == current.window.start }
        if (idx < 0) return loaded.programs.firstOrNull { it.window.start.isAfter(current.window.start) }
        return loaded.programs.getOrNull(idx + 1) ?: loaded.programs.firstOrNull()?.takeIf { loaded.programs.size > 1 }
    }

    private fun effectiveOverridePosition(loaded: HitsSchedule, now: Instant): HitsPosition? {
        val current = overrideProgram ?: return null
        if (!now.isBefore(current.window.end)) return null
        val startedAt = overrideStartedAt ?: current.window.start
        val elapsedMs = (now.toEpochMilli() - startedAt.toEpochMilli()).coerceIn(0L, current.durationMs.coerceAtLeast(0L))
        val status = if (slotKey(current) == failedSlot) HitsStatus.PLAYBACK_FAILED else HitsStatus.LIVE
        return HitsPosition(
            status = status,
            current = current,
            next = nextProgramAfter(loaded, current),
            elapsedMs = elapsedMs,
        )
    }

    private fun clearPinnedAndFailedState() {
        overrideProgram = null
        overrideStartedAt = null
        failedSlot = null
    }

    private fun stopStationAudio() {
        cancelRadioTasks()
        guarded {
            player.pause()
            if (player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
                player.clearMediaItems()
            }
        }
    }

    private fun newSession() = HitsSession(
        snapshot = {
            val count = player.mediaItemCount
            val checkpoint = Queue(List(count) { player.getMediaItemAt(it) },
                player.currentMediaItemIndex, player.currentPosition,
                shouldResumeAfterStation(count, player.playWhenReady, player.playbackState == Player.STATE_ENDED),
                player.repeatMode, player.shuffleModeEnabled)
            prior = checkpoint
            queueEdits.begin()
            checkpoint
        },
        playAtOffset = { item, _ ->
            val slot = slotKey(item)
            val forceFresh = forceFreshNextResolve
            forceFreshNextResolve = false
            resolveJob?.cancel()
            resolveJob = null
            resolvingSlot = null
            if (forceFresh || previewPrewarmSlot != slot) {
                cancelPreviewPrewarm()
            }
            fallbackAttemptedSlot = null
            failedSlot = null
            activeSlot = slot
            activeProgram = item
            activeResolvedUrl = null
            // Stop any prior radio item immediately so tail audio never bleeds across slot/channel switches while resolving.
            if (player.currentMediaItem?.mediaId?.let { it.startsWith("hits:") && it != "hits:${item.id}" } == true) {
                guarded {
                    player.pause()
                    player.clearMediaItems()
                }
            }
            // Register metadata unconditionally so MainActivity.lookup("hits:${item.id}") works even on disk-cache hit.
            OnlineQueueCatalogRegistry.remember(radioCatalogTrack(item))
            appContext?.let(OnlineQueueCatalogRegistry::ensureBridge)
            startProgramResolution(
                item = item,
                slot = slot,
                excludedUrls = emptySet(),
                allowCacheHit = !forceFresh,
                evictCacheFirst = forceFresh,
            )
        },
        pauseStation = ::stopStationAudio,
        restorePrior = { saved ->
            cancelRadioTasks()
            // A deliberate command replacing the radio is authoritative instead of the old queue.
            if (prior === saved) guarded {
                player.pause()
                player.repeatMode = saved.repeat
                player.shuffleModeEnabled = saved.shuffle
                val ordinaryQueue = queueEdits.merge(saved.items)
                if (ordinaryQueue.isEmpty()) player.clearMediaItems()
                else {
                    player.setMediaItems(ordinaryQueue,
                        saved.index.coerceIn(ordinaryQueue.indices),
                        if (saved.items.isEmpty()) 0L else saved.position)
                    if (saved.autoplay) { player.prepare(); player.play() }
                }
            }
            queueEdits.finish()
            prior = null
        }
    )

    internal fun tickNow() {
        val loaded = schedule ?: return
        val previous = NativeStation.state.value
        val now = nowProvider()
        val position = if (active && overrideProgram != null) {
            val overridePos = effectiveOverridePosition(loaded, now)
            val activeOverride = overridePos?.current
            if (overridePos == null || (activeOverride != null && overridePos.elapsedMs >= activeOverride.durationMs)) {
                releasePinnedProgramAndTick(loaded, now)
            } else {
                overridePos
            }
        } else {
            reconcileSessionPosition(loaded, now, session.tick(loaded, now))
        }
        if (active && !isPlayerBuffering()) {
            playbackReadySignal?.complete(Unit)
        }
        // Do not freeze the programme clock while the schedule is being refreshed.
        publish(position, previous.loading, previous.error)
        if (active && position.status == HitsStatus.LIVE && resolvingSlot == null && activeResolvedUrl != null) {
            prewarmUpcomingIfNeeded(position)
        }
        if (position.status == HitsStatus.SCHEDULE_EXPIRED &&
            (radioCatalog != null ||
                (active && android.os.SystemClock.elapsedRealtime() - lastFetchAt >= 60_000))) {
            refresh(forceCloudRefresh = false)
        }
    }

    private val timer: Job? = if (startTicker) {
        scope.launch {
            while (true) {
                delay(1000)
                tickNow()
            }
        }
    } else null

    internal fun setScheduleForTest(nextSchedule: HitsSchedule) {
        schedule = nextSchedule
    }

    private fun isPlayerBuffering(): Boolean =
        player.playWhenReady && player.playbackState == Player.STATE_BUFFERING

    private fun startPlayerForProgram(
        item: HitsProgram,
        uri: String,
        coverUrl: String?,
        offsetMs: Long,
    ) {
        val readySignal = CompletableDeferred<Unit>()
        playbackReadySignal = readySignal
        guarded {
            player.repeatMode = Player.REPEAT_MODE_OFF
            player.shuffleModeEnabled = false
            val track = PlaybackTrack(
                id = "hits:${item.id}",
                title = item.title,
                artist = item.artist,
                album = item.album,
                uri = uri,
                artworkUri = coverUrl ?: cachedCover(item),
                durationMs = item.durationMs,
            )
            player.setMediaItem(buildMediaItem(track), offsetMs)
            player.prepare()
            player.play()
        }
        if (!isPlayerBuffering()) {
            readySignal.complete(Unit)
        }
    }

    private fun startProgramResolution(
        item: HitsProgram,
        slot: String,
        excludedUrls: Set<String>,
        allowCacheHit: Boolean = true,
        evictCacheFirst: Boolean = false,
    ) {
        resolveJob?.cancel()
        resolveJob = null
        cancelUpcomingPrewarm()
        coverWarmJob?.cancel()
        coverWarmJob = null
        playbackReadySignal = null
        resolvingSlot = slot
        publish(currentDisplayedPosition())
        val launched = scope.launch {
            if (!active || activeSlot != slot) return@launch
            if (evictCacheFirst) {
                try {
                    evictProgramCache(item)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    // Best-effort cache eviction before re-resolving.
                }
                if (!active || activeSlot != slot) return@launch
            }
            if (allowCacheHit) {
                val cached = try {
                    isProgramCached(item)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    false
                }
                if (!active || activeSlot != slot) return@launch
                if (cached) {
                    resolvingSlot = null
                    val now = nowProvider()
                    val liveOffsetMs = computeSafeRadioOffsetMs(item, now)
                    if (liveOffsetMs == null) {
                        rolloverAfterExpiredWindow(now)
                        return@launch
                    }
                    val cachedUri = virtualOnlineUri("hits:${item.id}", item.provider, item.providerTrackId)
                    activeResolvedUrl = cachedUri
                    startPlayerForProgram(item, cachedUri, cachedCover(item), liveOffsetMs)
                    val displayed = currentDisplayedPosition()
                    publish(displayed)
                    prewarmUpcomingIfNeeded(displayed)
                    warmScheduleCovers(displayed)
                    return@launch
                }
            }
            val coalescedPreview = if (allowCacheHit && excludedUrls.isEmpty() && previewPrewarmSlot == slot) {
                inFlightPreviewDeferred?.let { pending ->
                    try {
                        pending.await()
                    } catch (_: CancellationException) {
                        currentCoroutineContext().ensureActive()
                        null
                    } catch (_: Exception) {
                        null
                    }
                }
            } else null
            if (!active || activeSlot != slot) return@launch
            val resolved = coalescedPreview ?: try {
                resolveProgram(item, excludedUrls)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (!active || activeSlot != slot) return@launch
            resolvingSlot = null
            if (resolved == null) {
                markActiveSlotFailed(slot)
                return@launch
            }
            val now = nowProvider()
            val liveOffsetMs = computeSafeRadioOffsetMs(item, now)
            if (liveOffsetMs == null) {
                rolloverAfterExpiredWindow(now)
                return@launch
            }
            rememberCover(item.id, resolved.coverUrl)
            OnlineMediaResolverBridge.rememberHeaders(resolved.url, resolved.headers)
            activeResolvedUrl = resolved.url
            startPlayerForProgram(item, resolved.url, resolved.coverUrl ?: cachedCover(item), liveOffsetMs)
            val displayed = currentDisplayedPosition()
            publish(displayed)
            prewarmUpcomingIfNeeded(displayed)
            warmScheduleCovers(displayed)
        }
        if (launched.isActive) resolveJob = launched
    }

    private fun rolloverAfterExpiredWindow(now: Instant) {
        val loaded = schedule ?: return
        val nextPos = if (overrideProgram != null) {
            releasePinnedProgramAndTick(loaded, now)
        } else {
            reconcileSessionPosition(loaded, now, session.tick(loaded, now))
        }
        publish(nextPos)
        if (active && nextPos.status == HitsStatus.LIVE && resolvingSlot == null && activeResolvedUrl != null) {
            prewarmUpcomingIfNeeded(nextPos)
        }
    }

    private fun currentDisplayedPosition(now: Instant = nowProvider()): HitsPosition? {
        val loaded = schedule ?: return NativeStation.state.value.position
        if (active) {
            effectiveOverridePosition(loaded, now)?.let { return it }
        }
        val pos = loaded.position(now)
        if (active) {
            val slot = pos.current?.let(::slotKey)
            if (slot != null && slot == failedSlot) {
                return pos.copy(status = HitsStatus.PLAYBACK_FAILED)
            }
        }
        return pos
    }

    private fun reconcileSessionPosition(loaded: HitsSchedule, now: Instant, fallback: HitsPosition): HitsPosition {
        if (!active) return fallback
        effectiveOverridePosition(loaded, now)?.let { return it }
        val slot = fallback.current?.let(::slotKey)
        if (slot != null && slot == failedSlot) {
            return fallback.copy(status = HitsStatus.PLAYBACK_FAILED)
        }
        return fallback
    }

    private fun markActiveSlotFailed(slot: String) {
        failedSlot = slot
        session.playbackFailed()
        if (activeSlot != null || resolvingSlot != null || player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
            stopStationAudio()
        }
        val now = nowProvider()
        val displayed = if (overrideProgram != null) {
            schedule?.let { effectiveOverridePosition(it, now) } ?: currentDisplayedPosition(now)
        } else {
            schedule?.let { reconcileSessionPosition(it, now, session.tick(it, now)) }
                ?: NativeStation.state.value.position
        }
        publish(displayed)
    }

    private fun releasePinnedProgramAndTick(loaded: HitsSchedule, now: Instant): HitsPosition {
        overrideProgram = null
        overrideStartedAt = null
        failedSlot = null
        session.resetActiveSlot()
        return reconcileSessionPosition(loaded, now, session.tick(loaded, now))
    }

    private fun upcomingPrewarmTargets(position: HitsPosition?, limit: Int = UPCOMING_PREWARM_LIMIT): List<HitsProgram> {
        if (position == null || limit <= 0) return emptyList()
        val loaded = schedule
        val now = nowProvider()
        val currentKey = position.current?.let(::slotKey)
        val seen = LinkedHashSet<String>(limit + 1)
        val targets = ArrayList<HitsProgram>(limit)
        fun addIfNew(program: HitsProgram?) {
            if (program == null || targets.size >= limit) return
            val key = slotKey(program)
            if (key == currentKey || !seen.add(key)) return
            targets += program
        }
        addIfNew(position.next)
        if (loaded != null && targets.size < limit) {
            for (candidate in loaded.upcomingPrograms(now, position.current, limit = limit + 2)) {
                addIfNew(candidate)
                if (targets.size >= limit) break
            }
        }
        return targets
    }

    private fun cancelUpcomingPrewarm() {
        prewarmNextJob?.cancel()
        prewarmNextJob = null
        lastPrewarmedKey = null
        lastPrewarmedCompleted = false
    }

    private fun cancelPreviewPrewarm() {
        previewPrewarmJob?.cancel()
        previewPrewarmJob = null
        inFlightPreviewDeferred?.complete(null)
        inFlightPreviewDeferred = null
        previewPrewarmSlot = null
        lastPreviewPrewarmedKey = null
        completedPreviewPrewarmKey = null
    }

    /**
     * Lightly pre-resolves the current channel's live slot URL into OnlinePlaybackResolver cache
     * while previewing (Home / Radio idle) without auto-playing audio or running heavy disk precache.
     */
    private fun prewarmPreviewIfNeeded(position: HitsPosition?) {
        if (active) return
        val current = position?.takeIf { it.status == HitsStatus.LIVE }?.current ?: return
        val slot = slotKey(current)
        val cacheKey = OnlineMediaResolverBridge.canonicalTrackCacheKey("hits:${current.id}")
        val previewKey = "$slot:$cacheKey"
        if (previewKey == completedPreviewPrewarmKey) return
        if (previewKey == lastPreviewPrewarmedKey && previewPrewarmEpoch == revision && previewPrewarmJob?.isActive == true) {
            return
        }
        val epoch = revision
        val channelAtLaunch = selectedChannelId
        previewPrewarmJob?.cancel()
        previewPrewarmJob = null
        inFlightPreviewDeferred?.complete(null)
        val deferred = CompletableDeferred<ResolvedRadioStream?>()
        inFlightPreviewDeferred = deferred
        previewPrewarmSlot = slot
        previewPrewarmEpoch = epoch
        lastPreviewPrewarmedKey = previewKey
        val launched = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            var resolved: ResolvedRadioStream? = null
            try {
                if (active || revision != epoch || selectedChannelId != channelAtLaunch) return@launch
                OnlineQueueCatalogRegistry.remember(radioCatalogTrack(current))
                appContext?.let(OnlineQueueCatalogRegistry::ensureBridge)
                val alreadyCached = try {
                    isProgramCached(current)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    false
                }
                if (revision != epoch || selectedChannelId != channelAtLaunch) return@launch
                if (alreadyCached) {
                    completedPreviewPrewarmKey = previewKey
                    return@launch
                }
                val resolvedStream = try {
                    resolveProgram(current, emptySet())
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                resolved = resolvedStream
                if (revision != epoch || selectedChannelId != channelAtLaunch) return@launch
                if (resolvedStream != null) {
                    completedPreviewPrewarmKey = previewKey
                    OnlineMediaResolverBridge.rememberHeaders(resolvedStream.url, resolvedStream.headers)
                    val prevCover = cachedCover(current)
                    rememberCover(current.id, resolvedStream.coverUrl)
                    if (!active && prevCover == null && cachedCover(current) != null) {
                        publish(currentDisplayedPosition())
                    }
                }
            } finally {
                deferred.complete(resolved)
                if (inFlightPreviewDeferred === deferred) {
                    inFlightPreviewDeferred = null
                    previewPrewarmSlot = null
                }
            }
        }
        if (launched.isActive) {
            previewPrewarmJob = launched
        }
    }

    /**
     * Prewarms the next 1-2 upcoming slots sequentially once the active slot is no longer buffering,
     * keeping 100% of startup bandwidth for active audio while ensuring rollover hits
     * OnlinePlaybackResolver cache + NativeAudioCache in 0ms.
     */
    private fun prewarmUpcomingIfNeeded(position: HitsPosition?) {
        if (!active || resolvingSlot != null || activeResolvedUrl == null) return
        val targets = upcomingPrewarmTargets(position, limit = UPCOMING_PREWARM_LIMIT)
        if (targets.isEmpty()) return
        val batchKey = targets.joinToString("|") { program ->
            val cacheKey = OnlineMediaResolverBridge.canonicalTrackCacheKey("hits:${program.id}")
            "${slotKey(program)}:$cacheKey"
        }
        if (batchKey == lastPrewarmedKey &&
            (lastPrewarmedCompleted || (lastPrewarmedEpoch == revision && prewarmNextJob?.isActive == true))
        ) {
            return
        }
        val epoch = revision
        val slotAtLaunch = activeSlot
        val readySignal = playbackReadySignal
        lastPrewarmedKey = batchKey
        lastPrewarmedEpoch = epoch
        lastPrewarmedCompleted = false
        prewarmNextJob?.cancel()
        val launched = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            // Defer background prewarm (resolve + multi-MB audio precache) until current playback exits initial buffering.
            if (isPlayerBuffering() && readySignal != null) {
                readySignal.await()
            }
            if (!active || revision != epoch || activeSlot != slotAtLaunch) return@launch
            for (target in targets) {
                if (!active || revision != epoch || activeSlot != slotAtLaunch) return@launch
                val alreadyCached = try {
                    isProgramCached(target)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    false
                }
                if (!active || revision != epoch || activeSlot != slotAtLaunch) return@launch
                if (!alreadyCached) {
                    val resolved = try {
                        resolveProgram(target, emptySet())
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        null
                    }
                    if (!active || revision != epoch || activeSlot != slotAtLaunch) return@launch
                    if (resolved != null) {
                        rememberCover(target.id, resolved.coverUrl)
                        OnlineMediaResolverBridge.rememberHeaders(resolved.url, resolved.headers)
                        try {
                            precacheProgram(target, resolved)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            // Best-effort prewarm; playback resolves on demand if prewarm fails.
                        }
                    }
                }
                if (!active || revision != epoch || activeSlot != slotAtLaunch) return@launch
                if (cachedCover(target) == null) {
                    val cover = try {
                        resolveProgramCover(target)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        null
                    }
                    if (!active || revision != epoch || activeSlot != slotAtLaunch) return@launch
                    if (!cover.isNullOrBlank()) {
                        rememberCover(target.id, cover)
                        publish(currentDisplayedPosition())
                    }
                }
            }
            if (lastPrewarmedKey == batchKey && lastPrewarmedEpoch == epoch && active && activeSlot == slotAtLaunch) {
                lastPrewarmedCompleted = true
            }
        }
        prewarmNextJob = if (launched.isActive) launched else null
    }

    private fun warmScheduleCovers(position: HitsPosition?) {
        val loaded = schedule ?: return
        val now = nowProvider()
        val targets = buildList {
            position?.current?.let(::add)
            addAll(loaded.upcomingPrograms(now, position?.current, limit = 3))
        }.distinctBy { it.id }.filter { cachedCover(it) == null }
        if (targets.isEmpty()) return
        val epoch = revision
        val readySignal = if (active) playbackReadySignal else null
        coverWarmJob?.cancel()
        val launched = scope.launch {
            if (active && isPlayerBuffering() && readySignal != null) {
                readySignal.await()
            }
            if (revision != epoch) return@launch
            var updated = false
            for (program in targets) {
                if (revision != epoch) return@launch
                if (cachedCover(program) != null) continue
                val cover = try {
                    resolveProgramCover(program)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (revision != epoch) return@launch
                if (!cover.isNullOrBlank()) {
                    rememberCover(program.id, cover)
                    updated = true
                }
            }
            if (updated && revision == epoch) publish(currentDisplayedPosition())
        }
        coverWarmJob = if (launched.isActive) launched else null
    }

    private fun cancelRadioTasks() {
        resolveJob?.cancel()
        resolveJob = null
        resolvingSlot = null
        activeSlot = null
        activeProgram = null
        activeResolvedUrl = null
        fallbackAttemptedSlot = null
        playbackReadySignal = null
        cancelUpcomingPrewarm()
        cancelPreviewPrewarm()
        coverWarmJob?.cancel()
        coverWarmJob = null
    }

    fun selectChannel(channelId: String) {
        val catalog = radioCatalog
        val resolvedId = catalog?.channelOrDefault(channelId)?.id
            ?: channelId.trim().ifEmpty { PRISM_RADIO_DEFAULT_CHANNEL_ID }
        appContext?.applicationContext
            ?.getSharedPreferences("native-settings-v1", Context.MODE_PRIVATE)
            ?.edit()
            ?.putString("radio-channel-id", resolvedId)
            ?.apply()
        // Cancel any in-flight refresh or cloud sync so a stale async load for the old channel can never overwrite this selection.
        revision++
        load?.cancel()
        load = null
        cloudSyncJob?.cancel()
        cloudSyncJob = null
        pendingStart = false
        if (resolvedId == selectedChannelId && schedule != null) {
            val displayed = currentDisplayedPosition()
            publish(displayed)
            if (!active) {
                prewarmPreviewIfNeeded(displayed)
            } else if (displayed?.status == HitsStatus.LIVE && resolvingSlot == null && activeResolvedUrl != null) {
                prewarmUpcomingIfNeeded(displayed)
            }
            return
        }
        selectedChannelId = resolvedId
        clearPinnedAndFailedState()
        forceFreshNextResolve = false
        val wasActive = active
        if (wasActive) stopStationAudio() else cancelRadioTasks()
        if (catalog == null) {
            refresh()
            return
        }
        val now = nowProvider()
        val nextSchedule = catalog.generateSchedule(resolvedId, now)
        schedule = nextSchedule
        val rawPosition = if (wasActive) {
            session.resetActiveSlot()
            session.tick(nextSchedule, now)
        } else {
            nextSchedule.position(now)
        }
        val position = reconcileSessionPosition(nextSchedule, now, rawPosition)
        publish(position)
        if (!wasActive) {
            prewarmPreviewIfNeeded(position)
            warmScheduleCovers(position)
        }
    }

    fun preview() = ensureSchedule()

    fun ensureSchedule() {
        val now = nowProvider()
        val loaded = schedule
        if (loaded == null || loaded.date != now.atZone(loaded.zoneOffset).toLocalDate()) {
            if (radioCatalog != null || lastFetchAt == 0L ||
                android.os.SystemClock.elapsedRealtime() - lastFetchAt >= 15_000) {
                refresh(forceCloudRefresh = false)
            }
        } else {
            if (!active) {
                val pos = loaded.position(now)
                publish(pos)
                prewarmPreviewIfNeeded(pos)
                warmScheduleCovers(pos)
            }
            triggerCloudCatalogRefresh(force = false)
        }
    }

    private fun triggerCloudCatalogRefresh(force: Boolean) {
        val catalog = radioCatalog ?: return
        val sync = radioCatalogSync ?: return
        if (cloudSyncJob?.isActive == true) {
            if (!force) return
            cloudSyncJob?.cancel()
        }
        val channelAtLaunch = selectedChannelId
        val revisionAtLaunch = revision
        cloudSyncJob = scope.launch {
            val updated = try {
                sync(force)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                false
            }
            if (!updated) return@launch
            if (selectedChannelId != channelAtLaunch || revision != revisionAtLaunch) return@launch
            val now = nowProvider()
            val refreshed = withContext(Dispatchers.Default) {
                catalog.generateSchedule(channelAtLaunch, now)
            }
            if (selectedChannelId != channelAtLaunch || revision != revisionAtLaunch) return@launch
            applyCloudRefreshedSchedule(refreshed, now)
        }
    }

    private fun applyCloudRefreshedSchedule(refreshed: HitsSchedule, now: Instant) {
        if (active && overrideProgram == null) {
            val playing = activeProgram
            val refreshedCurrent = refreshed.position(now).current
            if (playing != null && now.isBefore(playing.window.end) && refreshedCurrent?.id != playing.id) {
                // Pin the currently playing track as an override until its window naturally ends so neither
                // audio nor now-playing metadata cuts off mid-song while upcoming/next reflect the new cloud catalog.
                overrideProgram = playing
                overrideStartedAt = playing.window.start
            }
        }
        schedule = refreshed
        if (!active) {
            val pos = refreshed.position(now)
            publish(pos)
            prewarmPreviewIfNeeded(pos)
            warmScheduleCovers(pos)
        } else {
            val displayed = currentDisplayedPosition()
            publish(displayed)
            if (displayed?.status == HitsStatus.LIVE && resolvingSlot == null && activeResolvedUrl != null) {
                prewarmUpcomingIfNeeded(displayed)
            }
        }
    }

    fun refresh(forceCloudRefresh: Boolean = true) {
        if (load?.isActive == true) return
        revision++
        val catalog = radioCatalog
        if (catalog != null) {
            // Serve the cached/bundled deterministic schedule immediately (0ms) while cloud refreshes in background.
            val now = nowProvider()
            val next = catalog.generateSchedule(selectedChannelId, now)
            schedule = next
            clearPinnedAndFailedState()
            if (pendingStart && !active) {
                pendingStart = false
                if (next.position(now).status == HitsStatus.LIVE) {
                    beforeStart()
                    val started = reconcileSessionPosition(next, now, session.start(next, now))
                    forceFreshNextResolve = false
                    publish(started)
                    triggerCloudCatalogRefresh(force = forceCloudRefresh)
                    return
                }
            }
            val tickedRaw = if (active) {
                session.resetActiveSlot()
                session.tick(next, now)
            } else {
                session.tick(next, now)
            }
            val ticked = reconcileSessionPosition(next, now, tickedRaw)
            publish(ticked)
            if (!active) {
                prewarmPreviewIfNeeded(ticked)
                warmScheduleCovers(ticked)
            }
            triggerCloudCatalogRefresh(force = forceCloudRefresh)
            return
        }
        val epoch = revision
        lastFetchAt = android.os.SystemClock.elapsedRealtime()
        NativeStation.publish(NativeStation.state.value.copy(loading = true, error = false))
        load = scope.launch {
            try {
                val next = HitsScheduleRepository().load()
                if (epoch != revision) return@launch
                schedule = next
                if (pendingStart && !active) {
                    pendingStart = false
                    val now = nowProvider()
                    if (next.position(now).status == HitsStatus.LIVE) {
                        beforeStart()
                        val started = session.start(next, now)
                        publish(started)
                        return@launch
                    }
                }
                val ticked = session.tick(next, nowProvider())
                publish(ticked)
                if (!active) {
                    prewarmPreviewIfNeeded(ticked)
                }
            } catch (ex: CancellationException) {
                throw ex
            } catch (_: Exception) {
                pendingStart = false
                if (epoch == revision) NativeStation.publish(NativeStation.state.value.copy(loading = false, error = true))
            }
        }
    }

    fun start() {
        if (active) return
        val now = nowProvider()
        val existingSchedule = schedule
        val generatedFromCatalog: Boolean
        val loaded: HitsSchedule = if (existingSchedule == null ||
            (radioCatalog != null && existingSchedule.position(now).status == HitsStatus.SCHEDULE_EXPIRED)
        ) {
            val catalog = radioCatalog
            if (catalog == null) {
                pendingStart = true
                refresh(forceCloudRefresh = false)
                return
            }
            // Start playing immediately from cached/bundled schedule while cloud refreshes in background.
            revision++
            load?.cancel()
            load = null
            generatedFromCatalog = true
            catalog.generateSchedule(selectedChannelId, now).also { schedule = it }
        } else {
            generatedFromCatalog = false
            existingSchedule
        }
        pendingStart = false
        if (loaded.position(now).status != HitsStatus.LIVE) {
            if (generatedFromCatalog) {
                publish(loaded.position(now))
                triggerCloudCatalogRefresh(force = false)
            }
            return
        }
        clearPinnedAndFailedState()
        beforeStart()
        val started = reconcileSessionPosition(loaded, now, session.start(loaded, now))
        forceFreshNextResolve = false
        publish(started)
        if (generatedFromCatalog) {
            triggerCloudCatalogRefresh(force = false)
        }
    }

    fun retry() {
        val state = NativeStation.state.value
        val now = nowProvider()
        val targetProgram = activeProgram ?: schedule?.position(now)?.current
        clearPinnedAndFailedState()
        cancelPreviewPrewarm()
        targetProgram?.let(invalidateProgram)
        if (state.error || state.position?.status == HitsStatus.SCHEDULE_EXPIRED) {
            forceFreshNextResolve = false
            refresh()
        } else schedule?.let { loaded ->
            if (!active && loaded.position(now).status == HitsStatus.LIVE) {
                forceFreshNextResolve = true
                start()
                return
            }
            forceFreshNextResolve = true
            session.resetActiveSlot()
            val retried = reconcileSessionPosition(loaded, now, session.retry(loaded, now))
            forceFreshNextResolve = false
            publish(retried)
        } ?: run {
            forceFreshNextResolve = false
            refresh()
        }
    }

    fun stop() {
        pendingStart = false
        forceFreshNextResolve = false
        clearPinnedAndFailedState()
        cancelRadioTasks()
        session.stop()
        publish(schedule?.position(nowProvider()))
    }

    /** "Add to queue" while live must not replace, stop or extend the radio timeline. */
    fun appendAfterStation(items: List<MediaItem>): Boolean {
        if (!active || !queueEdits.append(items)) return false
        NativeStation.publish(NativeStation.state.value.copy(queuedAfterStation = queueEdits.count))
        onQueueChanged()
        return true
    }

    fun adoptRestoredPrior(restored: PlaybackSnapshot) {
        if (!active) return
        val current = prior
        if (current != null && current.items.isNotEmpty()) return
        prior = Queue(
            items = restored.tracks.map { it.toMediaItem() },
            index = restored.index.coerceIn(0, (restored.tracks.size - 1).coerceAtLeast(0)),
            position = restored.positionMs,
            autoplay = false,
            repeat = restored.repeatMode,
            shuffle = restored.shuffle,
        )
    }

    /** Save only local ordinary songs, including additions made while the station is playing. */
    fun snapshotDuringStation(): PlaybackSnapshot? {
        if (!active) return null
        val checkpoint = prior ?: return null
        return snapshotLocalQueue(
            queueEdits.merge(checkpoint.items).map { it.toPlaybackTrack() },
            checkpoint.index,
            if (checkpoint.items.isEmpty()) 0L else checkpoint.position,
            checkpoint.shuffle,
            checkpoint.repeat
        )
    }

    /** Called before same-app playlist replacement; don't restore stale prior after user selects a new track. */
    fun dismissForNewQueue() {
        pendingStart = false
        cancelRadioTasks()
        if (!active) return
        val saved = prior
        prior = null
        if (saved != null) guarded {
            player.repeatMode = saved.repeat
            player.shuffleModeEnabled = saved.shuffle
        }
        stop()
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        if (!active) return
        if (playbackState == Player.STATE_READY) {
            playbackReadySignal?.complete(Unit)
        }
        if (playbackState == Player.STATE_ENDED && overrideProgram != null) {
            val loaded = schedule
            if (loaded != null) {
                val nextPos = releasePinnedProgramAndTick(loaded, nowProvider())
                publish(nextPos)
                if (nextPos.status == HitsStatus.LIVE && resolvingSlot == null && activeResolvedUrl != null) {
                    prewarmUpcomingIfNeeded(nextPos)
                }
                return
            }
        }
        val displayed = currentDisplayedPosition()
        publish(displayed)
        if (playbackState == Player.STATE_READY &&
            displayed?.status == HitsStatus.LIVE &&
            resolvingSlot == null &&
            activeResolvedUrl != null
        ) {
            prewarmUpcomingIfNeeded(displayed)
        }
    }

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        if (!active || internalMutationDepth > 0) return
        if (!playWhenReady && player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
            stop()
        } else {
            publish(currentDisplayedPosition())
        }
    }

    override fun onPlayerError(error: PlaybackException) = handleActivePlaybackError()

    internal fun handleActivePlaybackError() {
        if (!active) return
        val mediaId = player.currentMediaItem?.mediaId ?: return
        if (!mediaId.startsWith("hits:")) return
        val slot = activeSlot
        val item = activeProgram
        if (item != null && mediaId != "hits:${item.id}") return
        cancelPreviewPrewarm()
        if (slot != null && item != null && fallbackAttemptedSlot != slot) {
            fallbackAttemptedSlot = slot
            val failedUrl = activeResolvedUrl ?: player.currentMediaItem?.localConfiguration?.uri?.toString()
            invalidateProgram(item)
            val excluded = if (!failedUrl.isNullOrBlank() && failedUrl.startsWith("https://", ignoreCase = true)) {
                setOf(failedUrl)
            } else emptySet()
            startProgramResolution(
                item = item,
                slot = slot,
                excludedUrls = excluded,
                allowCacheHit = false,
                evictCacheFirst = true,
            )
            return
        }
        item?.let(invalidateProgram)
        if (slot != null) {
            markActiveSlotFailed(slot)
        } else {
            session.playbackFailed()
            schedule?.let { publish(session.tick(it, nowProvider())) }
        }
    }

    fun close() {
        pendingStart = false
        forceFreshNextResolve = false
        clearPinnedAndFailedState()
        revision++
        load?.cancel()
        cloudSyncJob?.cancel()
        cloudSyncJob = null
        cancelRadioTasks()
        timer?.cancel()
        queueEdits.finish()
        prior = null
        NativeStation.reset(this)
    }

    private inline fun guarded(block: () -> Unit) {
        internalMutationDepth++
        try { block() } finally { internalMutationDepth-- }
    }

    private fun publish(position: HitsPosition?, loading: Boolean = false, error: Boolean = false) {
        val now = nowProvider()
        val decorated = decoratePosition(position)
        val upcoming = schedule?.upcomingPrograms(
            now = now,
            current = decorated?.current,
            limit = 24,
        )
            ?.map(::decorateProgram)
            .orEmpty()
        val channels = radioCatalog?.channels() ?: PrismRadioCatalogEngine.DefaultFallbackChannels
        val activeChannel = channels.firstOrNull { it.id == selectedChannelId } ?: channels.firstOrNull()
        val daypartKey = if (activeChannel?.usesDayparts == true) {
            PrismRadioDaypart.forInstant(now).key
        } else null
        NativeStation.publish(
            StationState(
                position = decorated,
                active = active,
                loading = loading,
                error = error,
                queuedAfterStation = queueEdits.count,
                buffering = active && (resolvingSlot != null || isPlayerBuffering()),
                upcoming = upcoming,
                channelId = activeChannel?.id ?: selectedChannelId,
                channels = channels,
                daypartKey = daypartKey,
            ),
        )
    }

    private companion object {
        const val UPCOMING_PREWARM_LIMIT = 2
    }
}
