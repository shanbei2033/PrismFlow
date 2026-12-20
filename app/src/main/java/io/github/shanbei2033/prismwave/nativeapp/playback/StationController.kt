package io.github.shanbei2033.prismwave.nativeapp.playback

import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import io.github.shanbei2033.prismwave.nativeapp.hits.*
import java.time.Instant
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

internal data class StationState(
    val position: HitsPosition? = null,
    val active: Boolean = false,
    val loading: Boolean = false,
    val error: Boolean = false,
    val queuedAfterStation: Int = 0,
    val buffering: Boolean = false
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

internal class StationController(
    private val player: Player,
    private val scope: CoroutineScope,
    private val beforeStart: () -> Unit,
    private val onQueueChanged: () -> Unit = {},
) : Player.Listener {
    private data class Queue(
        val items: List<MediaItem>, val index: Int, val position: Long,
        val autoplay: Boolean, val repeat: Int, val shuffle: Boolean
    )
    private var schedule: HitsSchedule? = null
    private var load: Job? = null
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
        playAtOffset = { item, offset ->
            val uri = requireNotNull(item.audioUrl)
            guarded {
                player.repeatMode = Player.REPEAT_MODE_OFF
                player.shuffleModeEnabled = false
                val track = PlaybackTrack("hits:${item.id}", item.title, item.artist, item.album, uri,
                    item.coverUrl, item.durationMs)
                player.setMediaItem(track.toMediaItem(), offset)
                player.prepare()
                player.play()
            }
        },
        pauseStation = {
            guarded {
                player.pause()
                if (player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
                    player.clearMediaItems()
                }
            }
        },
        restorePrior = { saved ->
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
    private val timer = scope.launch {
        while (true) {
            delay(1000)
            val loaded = schedule ?: continue
            val previous = NativeStation.state.value
            val position = session.tick(loaded, Instant.now())
            // Do not freeze the programme clock while the schedule is being refreshed.
            publish(position, previous.loading, previous.error)
            if (active && position.status == HitsStatus.SCHEDULE_EXPIRED &&
                android.os.SystemClock.elapsedRealtime() - lastFetchAt >= 60_000) refresh()
        }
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
                    val now = Instant.now()
                    if (next.position(now).status == HitsStatus.LIVE) {
                        beforeStart()
                        publish(session.start(next, now))
                        return@launch
                    }
                }
                publish(session.tick(next, Instant.now()))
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
        val now = Instant.now()
        if (active || loaded.position(now).status != HitsStatus.LIVE) return
        beforeStart()
        publish(session.start(loaded, now))
    }

    fun retry() {
        val state = NativeStation.state.value
        if (state.error || state.position?.status == HitsStatus.SCHEDULE_EXPIRED) refresh()
        else schedule?.let { publish(session.retry(it, Instant.now())) } ?: refresh()
    }

    fun stop() {
        pendingStart = false
        session.stop()
        publish(schedule?.position(Instant.now()))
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

    override fun onPlayerError(error: PlaybackException) {
        if (active && player.currentMediaItem?.mediaId?.startsWith("hits:") == true) {
            session.playbackFailed()
            schedule?.let { publish(session.tick(it, Instant.now())) }
        }
    }

    fun close() {
        pendingStart = false
        revision++
        load?.cancel()
        timer.cancel()
        queueEdits.finish()
        prior = null
        NativeStation.reset(this)
    }

    private inline fun guarded(block: () -> Unit) {
        internalMutationDepth++
        try { block() } finally { internalMutationDepth-- }
    }

    private fun publish(position: HitsPosition?, loading: Boolean = false, error: Boolean = false) =
        NativeStation.publish(StationState(position, active, loading, error, queueEdits.count,
            buffering = active && player.playWhenReady && player.playbackState == Player.STATE_BUFFERING))
}
