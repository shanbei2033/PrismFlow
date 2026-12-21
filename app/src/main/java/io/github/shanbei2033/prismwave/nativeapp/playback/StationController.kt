package io.github.shanbei2033.prismwave.nativeapp.playback

import android.content.Context
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import io.github.shanbei2033.prismwave.nativeapp.OnlineQueueCatalogRegistry
import io.github.shanbei2033.prismwave.nativeapp.catalog.CatalogTrack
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
        !isCurrentSlot && (program.window.start.isAfter(now) || program.window.end.isAfter(now))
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
) : Player.Listener {
    private data class Queue(
        val items: List<MediaItem>, val index: Int, val position: Long,
        val autoplay: Boolean, val repeat: Int, val shuffle: Boolean
    )
    private var schedule: HitsSchedule? = null
    private var load: Job? = null
    private var resolveJob: Job? = null
    private var prewarmNextJob: Job? = null
    private var resolvingSlot: String? = null
    private var activeSlot: String? = null
    private var activeProgram: HitsProgram? = null
    private var activeResolvedUrl: String? = null
    private var fallbackAttemptedSlot: String? = null
    private var lastPrewarmedSlot: String? = null
    private var revision = 0
    private var lastFetchAt = 0L
    private var prior: Queue? = null
    private var pendingStart = false
    private var internalMutationDepth = 0
    private val queueEdits = StationQueueEdits<MediaItem>()
    private val session = newSession()
    val active: Boolean get() = session.active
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
                val position = session.tick(loaded, nowProvider())
                // Do not freeze the programme clock while the schedule is being refreshed.
                publish(position, previous.loading, previous.error)
                if (active) prewarmNextIfNeeded(position.next)
                if (active && position.status == HitsStatus.SCHEDULE_EXPIRED &&
                    android.os.SystemClock.elapsedRealtime() - lastFetchAt >= 60_000) refresh()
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
                artworkUri = coverUrl ?: item.coverUrl,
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
    ) {
        resolveJob?.cancel()
        resolvingSlot = slot
        publish(NativeStation.state.value.position)
        resolveJob = scope.launch {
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
                        schedule?.let { publish(session.tick(it, now)) }
                        return@launch
                    }
                    val cachedUri = virtualOnlineUri("hits:${item.id}", item.provider, item.providerTrackId)
                    activeResolvedUrl = cachedUri
                    startPlayerForProgram(item, cachedUri, item.coverUrl, liveOffsetMs)
                    publish(NativeStation.state.value.position)
                    return@launch
                }
            }
            val resolved = try {
                resolveProgram(item, excludedUrls)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            }
            if (!active || activeSlot != slot) return@launch
            resolvingSlot = null
            if (resolved == null) {
                session.playbackFailed()
                val now = nowProvider()
                schedule?.let { publish(session.tick(it, now)) } ?: publish(NativeStation.state.value.position)
                return@launch
            }
            val now = nowProvider()
            val liveOffsetMs = computeSafeRadioOffsetMs(item, now)
            if (liveOffsetMs == null) {
                schedule?.let { publish(session.tick(it, now)) }
                return@launch
            }
            OnlineMediaResolverBridge.rememberHeaders(resolved.url, resolved.headers)
            activeResolvedUrl = resolved.url
            startPlayerForProgram(item, resolved.url, resolved.coverUrl, liveOffsetMs)
            publish(NativeStation.state.value.position)
        }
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
            if (alreadyCached) return@launch
            val resolved = try {
                resolveProgram(next, emptySet())
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            } ?: return@launch
            if (!active) return@launch
            try {
                precacheProgram(next, resolved)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Best-effort prewarm; playback resolves on demand if prewarm fails.
            }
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
    }

    fun ensureSchedule() {
        val now = Instant.now()
        val loaded = schedule
        if (loaded == null || loaded.date != now.atZone(java.time.ZoneOffset.UTC).toLocalDate()) {
            if (lastFetchAt == 0L || android.os.SystemClock.elapsedRealtime() - lastFetchAt >= 15_000) refresh()
        }
    }

    fun refresh() {
        if (load?.isActive == true) return
        revision++
        lastFetchAt = android.os.SystemClock.elapsedRealtime()
        val epoch = revision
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
        val loaded = schedule
        if (loaded == null) {
            pendingStart = true
            refresh()
            return
        }
        pendingStart = false
        val now = nowProvider()
        if (active || loaded.position(now).status != HitsStatus.LIVE) return
        beforeStart()
        val started = session.start(loaded, now)
        publish(started)
        prewarmNextIfNeeded(started.next)
    }

    fun retry() {
        val state = NativeStation.state.value
        if (state.error || state.position?.status == HitsStatus.SCHEDULE_EXPIRED) refresh()
        else schedule?.let {
            val retried = session.retry(it, nowProvider())
            publish(retried)
            if (active) prewarmNextIfNeeded(retried.next)
        } ?: refresh()
    }

    fun stop() {
        pendingStart = false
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
        if (active) publish(NativeStation.state.value.position)
    }

    override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
        if (!active || internalMutationDepth > 0) return
        if (!playWhenReady && player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
            stop()
        } else {
            publish(NativeStation.state.value.position)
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
                )
                return
            }
            session.playbackFailed()
            schedule?.let { publish(session.tick(it, nowProvider())) }
        }
    }

    fun close() {
        pendingStart = false
        revision++
        load?.cancel()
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
        val upcoming = schedule?.upcomingPrograms(now, position?.current, limit = 24).orEmpty()
        NativeStation.publish(
            StationState(
                position = position,
                active = active,
                loading = loading,
                error = error,
                queuedAfterStation = queueEdits.count,
                buffering = active && (resolvingSlot != null ||
                    (player.playWhenReady && player.playbackState == Player.STATE_BUFFERING)),
                upcoming = upcoming,
            ),
        )
    }
}
