package io.github.shanbei2033.prismwave.nativeapp.playback

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.DisposableHandle
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Activity/UI client. All underlying playback lives in the process-local MediaSessionService,
 * not this client; releasing this controller does not pause background music.
 */
@OptIn(UnstableApi::class)
class NativePlayback(context: Context, scope: CoroutineScope) : AutoCloseable {
    private val appContext = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val _state = MutableStateFlow(PlaybackUiState())
    val state: StateFlow<PlaybackUiState> = _state.asStateFlow()

    private var controller: MediaController? = null
    private var connection: ListenableFuture<MediaController>? = null
    private var closed = false
    private val pending = ArrayDeque<(MediaController) -> Unit>()
    private val knownTracks = LinkedHashMap<String, PlaybackTrack>()
    private var message: String? = null
    private var unsupportedAudioTrack = false

    private val listener = object : Player.Listener {
        override fun onTracksChanged(tracks: Tracks) {
            val wasUnsupported = unsupportedAudioTrack
            unsupportedAudioTrack = hasOnlyUnsupportedAudioTracks(tracks)
            if (unsupportedAudioTrack) {
                message = UNSUPPORTED_AUDIO_FORMAT_MESSAGE
                publish()
            } else if (wasUnsupported && message == UNSUPPORTED_AUDIO_FORMAT_MESSAGE) {
                message = null
                publish()
            }
        }

        override fun onEvents(player: Player, events: Player.Events) {
            if (events.contains(Player.EVENT_TRACKS_CHANGED)) {
                val wasUnsupported = unsupportedAudioTrack
                unsupportedAudioTrack = hasOnlyUnsupportedAudioTracks(player.currentTracks)
                if (!unsupportedAudioTrack && wasUnsupported && message == UNSUPPORTED_AUDIO_FORMAT_MESSAGE) {
                    message = null
                }
            } else if (events.contains(Player.EVENT_MEDIA_ITEM_TRANSITION)) {
                unsupportedAudioTrack = false
                if (message == UNSUPPORTED_AUDIO_FORMAT_MESSAGE) {
                    message = null
                }
            }
            if (unsupportedAudioTrack) {
                message = UNSUPPORTED_AUDIO_FORMAT_MESSAGE
            } else if (player.playerError == null && (player.isPlaying || player.playbackState == Player.STATE_READY)) {
                message = null
            }
            publish(rebuildQueue = events.contains(Player.EVENT_TIMELINE_CHANGED) ||
                events.contains(Player.EVENT_MEDIA_METADATA_CHANGED) ||
                events.contains(Player.EVENT_MEDIA_ITEM_TRANSITION))
            if (player.isPlaying) {
                main.removeCallbacks(tick)
                main.postDelayed(tick, 400L)
            } else {
                main.removeCallbacks(tick)
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            unsupportedAudioTrack = false
            message = when (error.errorCode) {
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
                PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT -> "网络连接失败，请稍后重试。"
                PlaybackException.ERROR_CODE_IO_NO_PERMISSION,
                PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND -> "无法读取这首歌曲，请确认文件存在并重新授权。"
                PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS,
                PlaybackException.ERROR_CODE_IO_INVALID_HTTP_CONTENT_TYPE -> "音源暂时无法播放，请稍后重试。"
                PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES,
                PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
                PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
                PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED -> UNSUPPORTED_AUDIO_FORMAT_MESSAGE
                else -> "暂时无法播放这首歌曲，请重试。"
            }
            publish()
        }
    }

    private val tick = object : Runnable {
        override fun run() {
            val active = controller ?: return
            if (active.isPlaying) {
                publish()
                main.postDelayed(this, 400L)
            }
        }
    }

    private val lifecycleRegistration: DisposableHandle? = scope.coroutineContext[Job]?.invokeOnCompletion { close() }

    fun connect() = onMain {
        if (closed || controller != null || connection != null) return@onMain
        message = null
        val token = SessionToken(appContext, ComponentName(appContext, PrismPlaybackService::class.java))
        val future = MediaController.Builder(appContext, token)
            .setListener(object : MediaController.Listener {
                override fun onDisconnected(disconnected: MediaController) {
                    if (controller !== disconnected) return
                    disconnected.removeListener(listener)
                    main.removeCallbacks(tick)
                    controller = null
                    connection = null
                    unsupportedAudioTrack = false
                    message = "播放器已断开，请重试。"
                    publish()
                }
            })
            .buildAsync()
        connection = future
        future.addListener({
            if (closed || connection !== future) return@addListener
            val connected = runCatching { future.get() }.getOrNull()
            if (connected == null) {
                connection = null
                pending.clear()
                message = "无法连接播放器，请重试。"
                publish()
                return@addListener
            }
            controller = connected
            connected.addListener(listener)
            unsupportedAudioTrack = hasOnlyUnsupportedAudioTracks(connected.currentTracks)
            if (unsupportedAudioTrack) {
                message = UNSUPPORTED_AUDIO_FORMAT_MESSAGE
            }
            publish(rebuildQueue = true)
            main.removeCallbacks(tick)
            main.post(tick)
            while (pending.isNotEmpty()) pending.removeFirst().invoke(connected)
        }, appContext.mainExecutor)
    }

    fun replaceQueue(tracks: List<PlaybackTrack>, startIndex: Int = 0, play: Boolean = true) = command { player ->
        message = null
        unsupportedAudioTrack = false
        if (tracks.isEmpty()) {
            if (NativeStation.state.value.active) NativeStation.controller?.dismissForNewQueue()
            player.pause()
            player.clearMediaItems()
            knownTracks.clear()
            publish(rebuildQueue = true)
        } else {
            val first = startIndex.coerceIn(0, tracks.lastIndex)
            val valid = tracks.withIndex().filter { (_, track) -> isSupportedMediaUri(Uri.parse(track.uri)) }
            val resolvedIndex = valid.indexOfFirst { it.index == first }
            if (resolvedIndex < 0) {
                message = "这首歌曲没有可播放的音源。"
                publish()
                return@command
            }

            installQueue(player, valid.map { it.value }, resolvedIndex, play)
        }
    }

    /**
     * A track click selects a fresh context even when that ID happens to exist in the old queue.
     * Callers should resolve from ID maps captured at click time, not a changing global search.
     */
    fun playFromContext(
        orderedTrackIds: List<String>,
        selectedId: String,
        resolveTrack: (String) -> PlaybackTrack?
    ) = installContext {
        contextPlaybackQueue(orderedTrackIds, selectedId, resolveTrack, ::isPlayableTrack)
    }

    /** Exact slot selection for a source that intentionally repeats a track as two stable entries. */
    fun playFromEntries(
        orderedEntries: List<PlaybackContextEntry>,
        selectedEntryId: String,
        resolveTrack: (String) -> PlaybackTrack?
    ) = installContext {
        contextPlaybackEntries(orderedEntries, selectedEntryId, resolveTrack, ::isPlayableTrack)
    }

    private fun installContext(select: () -> ContextPlaybackQueue?) = command { player ->
        val selected = select()
        if (selected == null) {
            message = "这首歌曲没有可播放的音源。"
            publish()
            return@command
        }
        installQueue(player, selected.tracks, selected.startIndex, play = true)
    }

    private fun isPlayableTrack(track: PlaybackTrack): Boolean = isSupportedMediaUri(Uri.parse(track.uri))

    private fun installQueue(player: MediaController, tracks: List<PlaybackTrack>, startIndex: Int, play: Boolean) {
        message = null
        unsupportedAudioTrack = false
        knownTracks.clear()
        tracks.forEach { knownTracks[it.id] = it }
        if (!play) player.pause()
        player.setMediaItems(tracks.map { it.toMediaItem() }, startIndex, C.TIME_UNSET)
        player.prepare()
        if (play) player.play()
        publish(rebuildQueue = true)
    }

    fun play(track: PlaybackTrack) = replaceQueue(listOf(track))

    fun addToQueue(track: PlaybackTrack) = command { player ->
        if (!isSupportedMediaUri(Uri.parse(track.uri))) {
            message = "这首歌曲没有可播放的音源。"
            publish()
            return@command
        }
        message = null
        knownTracks[track.id] = track
        if (NativeStation.state.value.active) {
            NativeStation.controller?.appendAfterStation(listOf(track.toMediaItem()))
            return@command
        }
        // A previously cleared/ended timeline may retain playWhenReady=true.
        // Appending to an empty/stopped queue is not an implicit playback command.
        if (player.mediaItemCount == 0 || player.playbackState == Player.STATE_ENDED) player.pause()
        player.addMediaItem(track.toMediaItem())
        publish(rebuildQueue = true)
    }

    fun togglePlayPause() = command { player ->
        if (player.mediaItemCount == 0) return@command
        message = null
        if (player.playWhenReady && player.playbackState != Player.STATE_ENDED && player.playerError == null) {
            if (NativeStation.state.value.active) NativeStation.controller?.stop()
            else player.pause()
        } else {
            when (player.playbackState) {
                Player.STATE_IDLE -> player.prepare()
                Player.STATE_ENDED -> player.seekToDefaultPosition()
            }
            player.play()
        }
        publish()
    }

    fun previous() = command { player ->
        if (previousTarget(player) != null) {
            message = null
            unsupportedAudioTrack = false
            // Explicit Previous must reach the previous song, not restart a >3s current track.
            player.seekToPreviousMediaItem()
            if (player.playbackState == Player.STATE_IDLE) player.prepare()
            publish()
        }
    }

    fun next() = command { player ->
        if (nextTarget(player) != null) {
            message = null
            unsupportedAudioTrack = false
            player.seekToNextMediaItem()
            if (player.playbackState == Player.STATE_IDLE) player.prepare()
            publish()
        }
    }

    private fun previousTarget(player: Player): Int? =
        if (!player.isCommandAvailable(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)) null
        else distinctQueueNeighbor(player.currentMediaItemIndex, player.previousMediaItemIndex, player.mediaItemCount)

    private fun nextTarget(player: Player): Int? =
        if (!player.isCommandAvailable(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)) null
        else distinctQueueNeighbor(player.currentMediaItemIndex, player.nextMediaItemIndex, player.mediaItemCount)

    fun seekTo(positionMs: Long) = command { player ->
        if (NativeStation.state.value.active) return@command
        if (player.mediaItemCount == 0 || !player.isCurrentMediaItemSeekable) return@command
        val requested = positionMs.coerceAtLeast(0L)
        player.seekTo(player.duration.takeIf { it > 0L }?.let { requested.coerceAtMost(it) } ?: requested)
        publish()
    }

    fun playAt(index: Int) = command { player ->
        if (index !in 0 until player.mediaItemCount) return@command
        message = null
        unsupportedAudioTrack = false
        player.seekToDefaultPosition(index)
        if (player.playbackState == Player.STATE_IDLE) player.prepare()
        player.play()
        publish()
    }

    /** Every tap is one command. The service computes the next mode from the actual player. */
    fun cyclePlaybackMode() = command { player ->
        player.sendCustomCommand(PlaybackSessionUiCommands.cycleMode, Bundle.EMPTY)
    }

    // Kept until all legacy UI entry points use the unified command.
    fun setShuffle(enabled: Boolean) = command {
        if (NativeStation.state.value.active) return@command
        it.shuffleModeEnabled = enabled
    }

    fun cycleRepeat() = command {
        if (NativeStation.state.value.active) return@command
        it.repeatMode = when (it.repeatMode) {
            Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
            Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
            else -> Player.REPEAT_MODE_OFF
        }
    }

    fun removeAt(index: Int) = command {
        message = null
        unsupportedAudioTrack = false
        if (NativeStation.state.value.active) {
            if (index == 0) NativeStation.controller?.stop()
            return@command
        }
        if (index in 0 until it.mediaItemCount) it.removeMediaItem(index)
    }

    fun move(from: Int, to: Int) = command {
        if (NativeStation.state.value.active) return@command
        if (from in 0 until it.mediaItemCount && to in 0 until it.mediaItemCount && from != to)
            it.moveMediaItem(from, to)
    }

    /**
     * Upgrades a queued virtual `online://` track in-place once background prefetch resolves its
     * HTTPS stream URL, without interrupting the currently playing item.
     */
    fun updateQueuedTrack(track: PlaybackTrack) = command { player ->
        if (NativeStation.state.value.active) return@command
        if (!isSupportedMediaUri(Uri.parse(track.uri))) return@command
        knownTracks[track.id] = track
        val currentIdx = player.currentMediaItemIndex
        var changed = false
        for (i in 0 until player.mediaItemCount) {
            if (i == currentIdx) continue
            val existing = player.getMediaItemAt(i)
            if (existing.mediaId == track.id &&
                isVirtualOnlineUri(existing.localConfiguration?.uri?.toString())
            ) {
                player.replaceMediaItem(i, track.toMediaItem())
                changed = true
            }
        }
        if (changed) publish(rebuildQueue = true)
    }

    fun stop() = command { player ->
        unsupportedAudioTrack = false
        if (NativeStation.state.value.active) {
            NativeStation.controller?.stop()
            publish()
            return@command
        }
        player.pause()
        player.stop()
        publish()
    }

    override fun close() = onMain {
        if (closed) return@onMain
        closed = true
        lifecycleRegistration?.dispose()
        controller?.removeListener(listener)
        controller = null
        connection?.let(MediaController::releaseFuture)
        connection = null
        pending.clear()
        knownTracks.clear()
        unsupportedAudioTrack = false
        main.removeCallbacks(tick)
    }

    private fun publish(rebuildQueue: Boolean = false) {
        val player = controller
        val previous = _state.value
        if (player == null) {
            _state.value = previous.copy(connected = false, isPlaying = false, loading = false, error = message,
                canSkipPrevious = false, canSkipNext = false)
            return
        }
        val queue = if (rebuildQueue || previous.queue.size != player.mediaItemCount) {
            List(player.mediaItemCount) { index ->
                val item = player.getMediaItemAt(index)
                item.toPlaybackTrack(knownTracks[item.mediaId])
            }
        } else previous.queue
        val index = if (queue.isEmpty()) -1 else player.currentMediaItemIndex.coerceIn(0, queue.lastIndex)
        _state.value = PlaybackUiState(
            queue = queue,
            currentIndex = index,
            positionMs = player.currentPosition.coerceAtLeast(0L),
            durationMs = player.duration.takeIf { it >= 0L } ?: queue.getOrNull(index)?.durationMs ?: 0L,
            isPlaying = player.isPlaying,
            shuffleEnabled = player.shuffleModeEnabled,
            repeatMode = when (player.repeatMode) {
                Player.REPEAT_MODE_ONE -> PlaybackRepeatMode.ONE
                Player.REPEAT_MODE_ALL -> PlaybackRepeatMode.ALL
                else -> PlaybackRepeatMode.OFF
            },
            loading = player.playWhenReady && player.playbackState == Player.STATE_BUFFERING,
            error = message,
            connected = true,
            canSeek = player.isCurrentMediaItemSeekable,
            canSkipPrevious = previousTarget(player) != null,
            canSkipNext = nextTarget(player) != null,
            nextMediaItemIndex = nextTarget(player) ?: -1,
        )
    }

    private fun command(action: (MediaController) -> Unit) = onMain {
        if (closed) return@onMain
        val player = controller
        if (player != null) action(player) else {
            if (pending.size >= 8) pending.removeFirst()
            pending.addLast(action)
            connect()
        }
    }

    private inline fun onMain(crossinline block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else main.post { block() }
    }

    private companion object {
        const val UNSUPPORTED_AUDIO_FORMAT_MESSAGE = "这台设备暂时不支持此音频格式。"
    }
}

/**
 * Pure decision helper for [hasOnlyUnsupportedAudioTracks], decoupled from Android framework
 * classes so JVM unit tests can exercise every audio-track support combination deterministically.
 */
internal fun hasOnlyUnsupportedAudioTrackStates(audioGroupSupported: Iterable<Boolean>): Boolean {
    var hasAudioGroup = false
    for (supported in audioGroupSupported) {
        hasAudioGroup = true
        if (supported) return false
    }
    return hasAudioGroup
}

/**
 * Returns true when the media exposes at least one audio track group, yet every audio track group
 * is unsupported by the available renderers (the silent-playback condition where ExoPlayer enters
 * `STATE_READY` and advances playback time with no audio renderer selected).
 */
internal fun hasOnlyUnsupportedAudioTracks(tracks: Tracks): Boolean =
    hasOnlyUnsupportedAudioTrackStates(
        tracks.groups.asSequence()
            .filter { it.type == C.TRACK_TYPE_AUDIO }
            .map { it.isSupported }
            .asIterable()
    )
