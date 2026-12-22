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
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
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
    excludedSlotKeys: Set<String> = emptySet(),
): List<HitsProgram> = programs
    .asSequence()
    .filter { program ->
        val isCurrentSlot = current != null &&
            program.id == current.id &&
            program.window.start == current.window.start
        val slotKey = "${program.id}:${program.window.start}"
        !isCurrentSlot &&
            slotKey !in excludedSlotKeys &&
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
        val chinaHit = try {
            OnlineQueueCatalogRegistry.resolver(ctx).resolve(catalogTrack, excludedUrls = excludedUrls)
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
    private val maxConsecutiveAutoSkips: Int = 6,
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
    private var coverWarmJob: Job? = null
    private var resolvingSlot: String? = null
    private var activeSlot: String? = null
    private var activeProgram: HitsProgram? = null
    private var activeResolvedUrl: String? = null
    private var fallbackAttemptedSlot: String? = null
    private var lastPrewarmedSlot: String? = null
    private var overrideProgram: HitsProgram? = null
    private var overrideStartedAt: Instant? = null
    private var consecutiveAutoSkips = 0
    private val failedSlotKeys = LinkedHashSet<String>()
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

    private fun shouldAutoSkip(item: HitsProgram): Boolean =
        item.provider.equals(PRISM_FM_PROVIDER, ignoreCase = true) ||
            item.audioUrl?.startsWith("online://radio/", ignoreCase = true) == true

    private fun nextProgramAfter(loaded: HitsSchedule, current: HitsProgram): HitsProgram? {
        if (loaded.programs.isEmpty()) return null
        val idx = loaded.programs.indexOfFirst { it.id == current.id && it.window.start == current.window.start }
        if (idx < 0) return loaded.programs.firstOrNull { it.window.start.isAfter(current.window.start) }
        return loaded.programs.getOrNull(idx + 1) ?: loaded.programs.firstOrNull()?.takeIf { loaded.programs.size > 1 }
    }

    private fun findNextAutoSkipCandidate(
        loaded: HitsSchedule,
        failed: HitsProgram,
        excludedSlotKeys: Set<String>,
    ): HitsProgram? {
        val list = loaded.programs
        if (list.size <= 1) return null
        val startIdx = list.indexOfFirst { it.id == failed.id && it.window.start == failed.window.start }
            .let { if (it >= 0) it else 0 }
        for (step in 1 until list.size) {
            val candidate = list[(startIdx + step) % list.size]
            val candidateSlot = "${candidate.id}:${candidate.window.start}"
            if (candidateSlot !in excludedSlotKeys && candidate.audioUrl != null) {
                return candidate
            }
        }
        return null
    }

    private fun effectiveOverridePosition(loaded: HitsSchedule, now: Instant): HitsPosition? {
        val current = overrideProgram ?: return null
        val startedAt = overrideStartedAt ?: now
        val elapsedMs = (now.toEpochMilli() - startedAt.toEpochMilli()).coerceIn(0L, current.durationMs.coerceAtLeast(0L))
        return HitsPosition(
            status = HitsStatus.LIVE,
            current = current,
            next = nextProgramAfter(loaded, current),
            elapsedMs = elapsedMs,
        )
    }

    private fun clearAutoSkipState() {
        overrideProgram = null
        overrideStartedAt = null
        consecutiveAutoSkips = 0
        failedSlotKeys.clear()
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
            val slot = "${item.id}:${item.window.start}"
            resolveJob?.cancel()
            resolveJob = null
            resolvingSlot = null
            fallbackAttemptedSlot = null
            activeSlot = slot
            activeProgram = item
            activeResolvedUrl = null
            // Register metadata unconditionally so MainActivity.lookup("hits:${item.id}") works even on disk-cache hit.
            OnlineQueueCatalogRegistry.remember(radioCatalogTrack(item))
            appContext?.let(OnlineQueueCatalogRegistry::ensureBridge)
            startProgramResolution(item, slot, excludedUrls = emptySet(), allowCacheHit = true, evictCacheFirst = false)
        },
        pauseStation = {
            cancelRadioTasks()
            guarded {
                player.pause()
                if (player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
                    player.clearMediaItems()
                }
            }
        },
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
    private val timer: Job? = if (startTicker) {
        scope.launch {
            while (true) {
                delay(1000)
                val loaded = schedule ?: continue
                val previous = NativeStation.state.value
                val now = nowProvider()
                val overridePos = if (active) effectiveOverridePosition(loaded, now) else null
                val position = if (overridePos != null) {
                    val activeOverride = overridePos.current
                    if (activeOverride != null && overridePos.elapsedMs >= activeOverride.durationMs) {
                        advanceAfterOverrideEnded(loaded, now)
                    } else {
                        overridePos
                    }
                } else {
                    session.tick(loaded, now)
                }
                // Do not freeze the programme clock while the schedule is being refreshed.
                publish(position, previous.loading, previous.error)
                if (active) prewarmNextIfNeeded(position.next)
                if (position.status == HitsStatus.SCHEDULE_EXPIRED &&
                    (radioCatalog != null ||
                        (active && android.os.SystemClock.elapsedRealtime() - lastFetchAt >= 60_000))) {
                    refresh(forceCloudRefresh = false)
                }
            }
        }
    } else null

    internal fun setScheduleForTest(nextSchedule: HitsSchedule) {
        schedule = nextSchedule
    }

    private fun startPlayerForProgram(
        item: HitsProgram,
        uri: String,
        coverUrl: String?,
        offsetMs: Long,
    ) {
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
    }

    private fun startProgramResolution(
        item: HitsProgram,
        slot: String,
        excludedUrls: Set<String>,
        allowCacheHit: Boolean = true,
        evictCacheFirst: Boolean = false,
        startAtBeginning: Boolean = false,
    ) {
        resolveJob?.cancel()
        resolveJob = null
        resolvingSlot = slot
        publish(currentDisplayedPosition())
        val launched = scope.launch {
            var currentItem = item
            var currentSlot = slot
            var currentExcluded = excludedUrls
            var currentAllowCache = allowCacheHit
            var currentEvictCache = evictCacheFirst
            var currentStartAtBeginning = startAtBeginning

            while (active && activeSlot == currentSlot) {
                resolvingSlot = currentSlot
                if (currentEvictCache) {
                    try {
                        evictProgramCache(currentItem)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        // Best-effort cache eviction before re-resolving.
                    }
                    if (!active || activeSlot != currentSlot) return@launch
                }
                if (currentAllowCache) {
                    val cached = try {
                        isProgramCached(currentItem)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        false
                    }
                    if (!active || activeSlot != currentSlot) return@launch
                    if (cached) {
                        resolvingSlot = null
                        val now = nowProvider()
                        val liveOffsetMs = if (currentStartAtBeginning) 0L else computeSafeRadioOffsetMs(currentItem, now)
                        if (liveOffsetMs == null) {
                            schedule?.let { publish(session.tick(it, now)) }
                            return@launch
                        }
                        val cachedUri = virtualOnlineUri("hits:${currentItem.id}", currentItem.provider, currentItem.providerTrackId)
                        activeResolvedUrl = cachedUri
                        startPlayerForProgram(currentItem, cachedUri, cachedCover(currentItem), liveOffsetMs)
                        val displayed = currentDisplayedPosition()
                        publish(displayed)
                        prewarmNextIfNeeded(displayed?.next)
                        return@launch
                    }
                }
                val resolved = try {
                    resolveProgram(currentItem, currentExcluded)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (!active || activeSlot != currentSlot) return@launch
                resolvingSlot = null
                if (resolved == null) {
                    val next = advanceAutoSkip(currentItem, currentSlot)
                    if (next == null) {
                        markActiveSlotFailed()
                        return@launch
                    }
                    currentItem = next.first
                    currentSlot = next.second
                    currentExcluded = emptySet()
                    currentAllowCache = true
                    currentEvictCache = false
                    currentStartAtBeginning = true
                    continue
                }
                val now = nowProvider()
                val liveOffsetMs = if (currentStartAtBeginning) 0L else computeSafeRadioOffsetMs(currentItem, now)
                if (liveOffsetMs == null) {
                    schedule?.let { publish(session.tick(it, now)) }
                    return@launch
                }
                rememberCover(currentItem.id, resolved.coverUrl)
                OnlineMediaResolverBridge.rememberHeaders(resolved.url, resolved.headers)
                activeResolvedUrl = resolved.url
                startPlayerForProgram(currentItem, resolved.url, resolved.coverUrl ?: cachedCover(currentItem), liveOffsetMs)
                val displayed = currentDisplayedPosition()
                publish(displayed)
                prewarmNextIfNeeded(displayed?.next)
                return@launch
            }
        }
        if (launched.isActive) resolveJob = launched
    }

    private fun currentDisplayedPosition(): HitsPosition? {
        val loaded = schedule ?: return NativeStation.state.value.position
        val now = nowProvider()
        if (active) {
            effectiveOverridePosition(loaded, now)?.let { return it }
            val latest = NativeStation.state.value.position
            val latestSlot = latest?.current?.let { "${it.id}:${it.window.start}" }
            if (latest?.status == HitsStatus.PLAYBACK_FAILED && latestSlot == activeSlot) {
                return latest
            }
        }
        return loaded.position(now)
    }

    private fun reconcileSessionPosition(loaded: HitsSchedule, now: Instant, fallback: HitsPosition): HitsPosition {
        if (!active) return fallback
        effectiveOverridePosition(loaded, now)?.let { return it }
        val latest = NativeStation.state.value.position
        if (latest?.status == HitsStatus.PLAYBACK_FAILED) return latest
        return fallback
    }

    private fun advanceAutoSkip(item: HitsProgram, slot: String): Pair<HitsProgram, String>? {
        val loaded = schedule ?: return null
        if (!active || !shouldAutoSkip(item) || consecutiveAutoSkips >= maxConsecutiveAutoSkips) return null
        failedSlotKeys.add(slot)
        while (failedSlotKeys.size > 32) {
            failedSlotKeys.remove(failedSlotKeys.first())
        }
        val nextCandidate = findNextAutoSkipCandidate(loaded, item, failedSlotKeys) ?: return null
        consecutiveAutoSkips++
        val now = nowProvider()
        overrideProgram = nextCandidate
        overrideStartedAt = now
        val nextSlot = "${nextCandidate.id}:${nextCandidate.window.start}"
        fallbackAttemptedSlot = null
        activeSlot = nextSlot
        activeProgram = nextCandidate
        activeResolvedUrl = null
        OnlineQueueCatalogRegistry.remember(radioCatalogTrack(nextCandidate))
        appContext?.let(OnlineQueueCatalogRegistry::ensureBridge)
        publish(effectiveOverridePosition(loaded, now))
        return nextCandidate to nextSlot
    }

    private fun markActiveSlotFailed() {
        overrideProgram = null
        overrideStartedAt = null
        session.playbackFailed()
        val now = nowProvider()
        schedule?.let { publish(session.tick(it, now)) } ?: publish(NativeStation.state.value.position)
    }

    private fun handleUnplayableProgram(item: HitsProgram, slot: String) {
        val next = advanceAutoSkip(item, slot)
        if (next != null) {
            startProgramResolution(
                item = next.first,
                slot = next.second,
                excludedUrls = emptySet(),
                allowCacheHit = true,
                evictCacheFirst = false,
                startAtBeginning = true,
            )
            return
        }
        markActiveSlotFailed()
    }

    private fun advanceAfterOverrideEnded(loaded: HitsSchedule, now: Instant): HitsPosition {
        val livePos = loaded.position(now)
        val liveCurrent = livePos.current
        val liveSlot = liveCurrent?.let { "${it.id}:${it.window.start}" }
        if (liveCurrent != null && liveSlot != null && liveSlot !in failedSlotKeys) {
            overrideProgram = null
            overrideStartedAt = null
            session.resetActiveSlot()
            return session.tick(loaded, now)
        }
        val finished = overrideProgram
        val nextCandidate = finished?.let { findNextAutoSkipCandidate(loaded, it, failedSlotKeys) }
        if (nextCandidate != null) {
            overrideProgram = nextCandidate
            overrideStartedAt = now
            val nextSlot = "${nextCandidate.id}:${nextCandidate.window.start}"
            fallbackAttemptedSlot = null
            activeSlot = nextSlot
            activeProgram = nextCandidate
            activeResolvedUrl = null
            OnlineQueueCatalogRegistry.remember(radioCatalogTrack(nextCandidate))
            appContext?.let(OnlineQueueCatalogRegistry::ensureBridge)
            startProgramResolution(
                item = nextCandidate,
                slot = nextSlot,
                excludedUrls = emptySet(),
                allowCacheHit = true,
                evictCacheFirst = false,
                startAtBeginning = true,
            )
            return effectiveOverridePosition(loaded, now) ?: livePos
        }
        overrideProgram = null
        overrideStartedAt = null
        session.resetActiveSlot()
        return session.tick(loaded, now)
    }

    private fun prewarmNextIfNeeded(next: HitsProgram?) {
        if (!active || next == null) return
        val cacheKey = OnlineMediaResolverBridge.canonicalTrackCacheKey("hits:${next.id}")
        val nextSlot = "${next.id}:${next.window.start}:$cacheKey"
        if (nextSlot == lastPrewarmedSlot) return
        lastPrewarmedSlot = nextSlot
        prewarmNextJob?.cancel()
        prewarmNextJob = scope.launch {
            val alreadyCached = try {
                isProgramCached(next)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                false
            }
            if (!alreadyCached) {
                val resolved = try {
                    resolveProgram(next, emptySet())
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (resolved != null && active) {
                    rememberCover(next.id, resolved.coverUrl)
                    try {
                        precacheProgram(next, resolved)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        // Best-effort prewarm; playback resolves on demand if prewarm fails.
                    }
                }
            }
            if (!active) return@launch
            if (cachedCover(next) == null) {
                val cover = try {
                    resolveProgramCover(next)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (!cover.isNullOrBlank()) {
                    rememberCover(next.id, cover)
                    publish(currentDisplayedPosition())
                }
            }
        }
    }

    private fun warmScheduleCovers(position: HitsPosition?) {
        val loaded = schedule ?: return
        val now = nowProvider()
        val targets = buildList {
            position?.current?.let(::add)
            addAll(loaded.upcomingPrograms(now, position?.current, limit = 3))
        }.distinctBy { it.id }.filter { cachedCover(it) == null }
        if (targets.isEmpty()) return
        coverWarmJob?.cancel()
        coverWarmJob = scope.launch {
            var updated = false
            for (program in targets) {
                if (cachedCover(program) != null) continue
                val cover = try {
                    resolveProgramCover(program)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (!cover.isNullOrBlank()) {
                    rememberCover(program.id, cover)
                    updated = true
                }
            }
            if (updated) publish(currentDisplayedPosition())
        }
    }

    private fun cancelRadioTasks() {
        resolveJob?.cancel()
        resolveJob = null
        resolvingSlot = null
        activeSlot = null
        activeProgram = null
        activeResolvedUrl = null
        fallbackAttemptedSlot = null
        prewarmNextJob?.cancel()
        prewarmNextJob = null
        lastPrewarmedSlot = null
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
            publish(currentDisplayedPosition())
            return
        }
        selectedChannelId = resolvedId
        clearAutoSkipState()
        val wasActive = active
        cancelRadioTasks()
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
        if (wasActive && position.status == HitsStatus.LIVE) {
            prewarmNextIfNeeded(position.next)
        }
        warmScheduleCovers(position)
    }

    fun ensureSchedule() {
        val now = nowProvider()
        val loaded = schedule
        if (loaded == null || loaded.date != now.atZone(loaded.zoneOffset).toLocalDate()) {
            if (radioCatalog != null || lastFetchAt == 0L ||
                android.os.SystemClock.elapsedRealtime() - lastFetchAt >= 15_000) {
                refresh(forceCloudRefresh = false)
            }
        } else {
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
            warmScheduleCovers(pos)
        } else {
            val displayed = currentDisplayedPosition()
            publish(displayed)
            if (displayed?.status == HitsStatus.LIVE) {
                prewarmNextIfNeeded(displayed.next)
            }
        }
    }

    fun refresh(forceCloudRefresh: Boolean = true) {
        if (load?.isActive == true) return
        revision++
        val epoch = revision
        val catalog = radioCatalog
        if (catalog != null) {
            triggerCloudCatalogRefresh(force = forceCloudRefresh)
            load = scope.launch {
                val now = nowProvider()
                val next = withContext(Dispatchers.Default) {
                    catalog.generateSchedule(selectedChannelId, now)
                }
                if (epoch != revision) return@launch
                schedule = next
                clearAutoSkipState()
                if (pendingStart && !active) {
                    pendingStart = false
                    if (next.position(now).status == HitsStatus.LIVE) {
                        beforeStart()
                        val started = reconcileSessionPosition(next, now, session.start(next, now))
                        publish(started)
                        if (started.status == HitsStatus.LIVE) prewarmNextIfNeeded(started.next)
                        warmScheduleCovers(started)
                        return@launch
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
                if (active && ticked.status == HitsStatus.LIVE) prewarmNextIfNeeded(ticked.next)
                warmScheduleCovers(ticked)
            }
            return
        }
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
                        prewarmNextIfNeeded(started.next)
                        return@launch
                    }
                }
                val ticked = session.tick(next, nowProvider())
                publish(ticked)
                if (active) prewarmNextIfNeeded(ticked.next)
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
        val loaded = schedule
        if (loaded == null) {
            pendingStart = true
            refresh(forceCloudRefresh = false)
            return
        }
        pendingStart = false
        val now = nowProvider()
        if (loaded.position(now).status != HitsStatus.LIVE) return
        clearAutoSkipState()
        beforeStart()
        val started = reconcileSessionPosition(loaded, now, session.start(loaded, now))
        publish(started)
        if (started.status == HitsStatus.LIVE) prewarmNextIfNeeded(started.next)
        warmScheduleCovers(started)
    }

    fun retry() {
        val state = NativeStation.state.value
        clearAutoSkipState()
        if (state.error || state.position?.status == HitsStatus.SCHEDULE_EXPIRED) refresh()
        else schedule?.let {
            val now = nowProvider()
            val retried = reconcileSessionPosition(it, now, session.retry(it, now))
            publish(retried)
            if (active && retried.status == HitsStatus.LIVE) prewarmNextIfNeeded(retried.next)
        } ?: refresh()
    }

    fun stop() {
        pendingStart = false
        clearAutoSkipState()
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
        if (playbackState == Player.STATE_READY && player.playWhenReady &&
            player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
            consecutiveAutoSkips = 0
        } else if (playbackState == Player.STATE_ENDED && overrideProgram != null) {
            val loaded = schedule
            if (loaded != null) {
                val nextPos = advanceAfterOverrideEnded(loaded, nowProvider())
                publish(nextPos)
                prewarmNextIfNeeded(nextPos.next)
                return
            }
        }
        publish(currentDisplayedPosition())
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
        if (active && player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
            val slot = activeSlot
            val item = activeProgram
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
                    startAtBeginning = overrideProgram != null,
                )
                return
            }
            if (slot != null && item != null) {
                handleUnplayableProgram(item, slot)
            } else {
                session.playbackFailed()
                schedule?.let { publish(session.tick(it, nowProvider())) }
            }
        }
    }

    fun close() {
        pendingStart = false
        clearAutoSkipState()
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
            excludedSlotKeys = failedSlotKeys,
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
                buffering = active && (resolvingSlot != null ||
                    (player.playWhenReady && player.playbackState == Player.STATE_BUFFERING)),
                upcoming = upcoming,
                channelId = activeChannel?.id ?: selectedChannelId,
                channels = channels,
                daypartKey = daypartKey,
            ),
        )
    }
}
