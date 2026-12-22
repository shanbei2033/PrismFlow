package io.github.shanbei2033.prismwave.nativeapp.playback

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.audio.AudioRendererEventListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import io.github.shanbei2033.prismwave.nativeapp.catalog.optNonNullString
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal const val PRISM_MIN_BUFFER_MS = 15_000
internal const val PRISM_MAX_BUFFER_MS = 50_000
internal const val PRISM_BUFFER_FOR_PLAYBACK_MS = 900
internal const val PRISM_BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS = 1_800

/** Tuned ExoPlayer load control for fast online and radio start/seek without starving weak networks. */
@OptIn(UnstableApi::class)
internal fun createPrismLoadControl(): DefaultLoadControl =
    DefaultLoadControl.Builder()
        .setBufferDurationsMs(
            PRISM_MIN_BUFFER_MS,
            PRISM_MAX_BUFFER_MS,
            PRISM_BUFFER_FOR_PLAYBACK_MS,
            PRISM_BUFFER_FOR_PLAYBACK_AFTER_REBUFFER_MS,
        )
        .build()

/** Single player/session authority. Android owns the MediaStyle notification and hardware controls. */
@OptIn(UnstableApi::class)
class PrismPlaybackService : MediaSessionService() {
    private val main = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var engine: ExoPlayer? = null
    private var station: StationController? = null
    private var session: MediaSession? = null
    private var restoreComplete = false
    private var queueTouched = false
    private lateinit var snapshots: SessionSnapshotStore
    private var lastSaved: PlaybackSnapshot? = null

    private val saveChanges = Runnable { saveSnapshot() }
    private val playedProgress = object : Runnable {
        override fun run() {
            if (engine?.isPlaying == true) saveSnapshot()
            if (engine != null) main.postDelayed(this, 5000L)
        }
    }
    private val persistenceListener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) {
            if (events.contains(Player.EVENT_TIMELINE_CHANGED) ||
                events.contains(Player.EVENT_POSITION_DISCONTINUITY) ||
                events.contains(Player.EVENT_PLAY_WHEN_READY_CHANGED) ||
                events.contains(Player.EVENT_REPEAT_MODE_CHANGED) ||
                events.contains(Player.EVENT_SHUFFLE_MODE_ENABLED_CHANGED)) {
                main.removeCallbacks(saveChanges)
                main.postDelayed(saveChanges, 350L)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        snapshots = SessionSnapshotStore(this)
        // Load persisted 10-band equalizer settings via shared process singleton before creating ExoPlayer.
        PrismEqualizerStore.shared(this)
        val equalizerProcessor = PrismEqualizerAudioProcessor()
        val renderersFactory = object : DefaultRenderersFactory(this) {
            override fun buildAudioRenderers(
                context: Context,
                extensionRendererMode: Int,
                mediaCodecSelector: MediaCodecSelector,
                enableDecoderFallback: Boolean,
                audioSink: AudioSink,
                eventHandler: Handler,
                eventListener: AudioRendererEventListener,
                out: ArrayList<Renderer>,
            ) {
                super.buildAudioRenderers(
                    context,
                    extensionRendererMode,
                    mediaCodecSelector,
                    enableDecoderFallback,
                    audioSink,
                    eventHandler,
                    eventListener,
                    out,
                )
                // Insert our pure-Kotlin ALAC renderer ahead of MediaCodecAudioRenderer (preserving
                // video renderers first) so .m4a ALAC tracks always decode bit-exactly even when
                // AOSP/vendor codecs omit audio/alac.
                val audioInsertIndex = out.indexOfFirst { it.trackType == C.TRACK_TYPE_AUDIO }
                    .takeIf { it >= 0 } ?: out.size
                out.add(audioInsertIndex, AlacAudioRenderer(eventHandler, eventListener, audioSink))
            }

            override fun buildAudioSink(
                context: Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParams: Boolean,
            ): AudioSink = DefaultAudioSink.Builder(context)
                .setEnableFloatOutput(enableFloatOutput)
                .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                .setAudioProcessors(arrayOf(equalizerProcessor))
                .build()
        }
            .setEnableDecoderFallback(true)

        val extractorsFactory = DefaultExtractorsFactory()
            .setConstantBitrateSeekingEnabled(true)

        val player = ExoPlayer.Builder(this, renderersFactory)
            .setLoadControl(createPrismLoadControl())
            .setMediaSourceFactory(
                DefaultMediaSourceFactory(this, extractorsFactory)
                    .setDataSourceFactory(NativeAudioCache.dataSourceFactory(this))
            )
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .build(),
                /* handleAudioFocus = */ true
            )
            .setHandleAudioBecomingNoisy(true)
            .build()
        engine = player
        player.addListener(persistenceListener)
        station = StationController(player, scope, ::saveSnapshot, ::saveSnapshot, applicationContext).also {
            player.addListener(it)
            NativeStation.controller = it
        }
        session = MediaSession.Builder(this, player)
            .setCallback(PlaybackSessionCallback())
            .apply {
                packageManager.getLaunchIntentForPackage(packageName)?.let { launch ->
                    launch.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
                    setSessionActivity(PendingIntent.getActivity(
                        this@PrismPlaybackService,
                        0,
                        launch,
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                    ))
                }
            }
            .build()

        scope.launch {
            val restored = withContext(Dispatchers.IO) { snapshots.read() }
            if (engine !== player) return@launch
            if (restored != null && restored.tracks.isNotEmpty()) {
                if (station?.active == true) {
                    station?.adoptRestoredPrior(restored)
                    lastSaved = restored
                } else if (!queueTouched && player.mediaItemCount == 0) {
                    player.applyPlaybackMode(PlaybackMode.fromFlags(restored.repeatMode, restored.shuffle))
                    player.playWhenReady = false
                    player.setMediaItems(
                        restored.tracks.map { it.toMediaItem() },
                        restored.index.coerceIn(0, restored.tracks.lastIndex),
                        restored.positionMs
                    )
                    // Leave IDLE until a deliberate play action, including on app/device reboot.
                    lastSaved = restored
                }
            }
            restoreComplete = true
            if (queueTouched) saveSnapshot()
        }
        main.postDelayed(playedProgress, 5000L)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        if (controllerInfo.packageName == packageName || controllerInfo.isTrusted) session else null

    override fun onTaskRemoved(rootIntent: Intent?) {
        saveSnapshot()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        saveSnapshot()
        main.removeCallbacks(saveChanges)
        main.removeCallbacks(playedProgress)
        station?.let { engine?.removeListener(it); it.close() }
        station = null
        scope.cancel()
        engine?.removeListener(persistenceListener)
        session?.release()
        session = null
        engine?.release()
        engine = null
        super.onDestroy()
    }

    private fun saveSnapshot() {
        val player = engine ?: return
        if (!restoreComplete) return
        val stationController = station
        val snapshot = if (stationController?.active == true) {
            // Do not overwrite the ordinary paused checkpoint with the live radio item.
            stationController.snapshotDuringStation() ?: return
        } else {
            val queue = List(player.mediaItemCount) { player.getMediaItemAt(it).toPlaybackTrack() }
            snapshotLocalQueue(
                queue,
                player.currentMediaItemIndex,
                player.currentPosition,
                player.shuffleModeEnabled,
                player.repeatMode
            )
        }
        if (snapshot == lastSaved) return
        lastSaved = snapshot
        snapshots.write(snapshot)
    }

    private inner class PlaybackSessionCallback : MediaSession.Callback {
        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo
        ): MediaSession.ConnectionResult {
            if (controller.packageName == packageName) {
                val commands = MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS.buildUpon()
                    .add(PlaybackSessionUiCommands.cycleMode)
                    .build()
                return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                    .setAvailableSessionCommands(commands)
                    .build()
            }
            if (!controller.isTrusted) return MediaSession.ConnectionResult.reject()
            // Lock screen/media-button controllers can control our queue, not replace its contents.
            val commands = MediaSession.ConnectionResult.DEFAULT_PLAYER_COMMANDS.buildUpon()
                .remove(Player.COMMAND_SET_MEDIA_ITEM)
                .remove(Player.COMMAND_CHANGE_MEDIA_ITEMS)
                .build()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                .setAvailablePlayerCommands(commands)
                .build()
        }

        override fun onCustomCommand(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
            customCommand: SessionCommand,
            args: Bundle
        ): ListenableFuture<SessionResult> {
            if (customCommand != PlaybackSessionUiCommands.cycleMode)
                return super.onCustomCommand(session, controller, customCommand, args)
            if (controller.packageName != packageName)
                return Futures.immediateFuture(SessionResult(SessionResult.RESULT_ERROR_PERMISSION_DENIED))
            val player = session.player
            if (station?.active == true || player.mediaItemCount == 0)
                return Futures.immediateFuture(SessionResult(SessionResult.RESULT_ERROR_INVALID_STATE))
            val nextMode = PlaybackMode.fromFlags(player.repeatMode, player.shuffleModeEnabled).next()
            player.applyPlaybackMode(nextMode)
            return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
        }

        override fun onAddMediaItems(
            mediaSession: MediaSession,
            controller: MediaSession.ControllerInfo,
            mediaItems: List<MediaItem>
        ): ListenableFuture<List<MediaItem>> {
            if (!areAuthorized(controller, mediaItems)) {
                return Futures.immediateFailedFuture(SecurityException("Playback source is not permitted"))
            }
            queueTouched = true
            if (station?.appendAfterStation(mediaItems) == true) {
                saveSnapshot()
                return Futures.immediateFuture(emptyList())
            }
            return Futures.immediateFuture(mediaItems)
        }

        // Media3 defaults set to onAddMediaItems, but replacing a timeline and appending a song
        // during an active station have deliberately different semantics.
        override fun onSetMediaItems(
            mediaSession: MediaSession,
            controller: MediaSession.ControllerInfo,
            mediaItems: List<MediaItem>,
            startIndex: Int,
            startPositionMs: Long
        ): ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
            if (!areAuthorized(controller, mediaItems)) {
                return Futures.immediateFailedFuture(SecurityException("Playback source is not permitted"))
            }
            station?.dismissForNewQueue()
            queueTouched = true
            return Futures.immediateFuture(
                MediaSession.MediaItemsWithStartPosition(mediaItems, startIndex, startPositionMs)
            )
        }

        private fun areAuthorized(controller: MediaSession.ControllerInfo, mediaItems: List<MediaItem>): Boolean =
            controller.packageName == packageName &&
                mediaItems.all { item -> item.localConfiguration?.uri?.let(::isSupportedMediaUri) == true }
    }
}

private class SessionSnapshotStore(context: Context) {
    private val state = context.getSharedPreferences("prismwave_playback_queue", Context.MODE_PRIVATE)

    fun read(): PlaybackSnapshot? = runCatching {
        val body = state.getString("snapshot", null)?.let(::JSONObject) ?: return@runCatching null
        val entries = body.getJSONArray("tracks")
        val list = buildList {
            for (index in 0 until entries.length().coerceAtMost(250)) {
                val item = entries.optJSONObject(index) ?: continue
                val uri = item.optNonNullString("uri")
                if (!uri.startsWith("content://") || !isSupportedMediaUri(Uri.parse(uri))) continue
                add(PlaybackTrack(
                    id = item.optNonNullString("id").ifBlank { uri },
                    title = item.optNonNullString("title"),
                    artist = item.optNonNullString("artist"),
                    album = item.optNonNullString("album"),
                    uri = uri,
                    artworkUri = item.optNonNullString("artworkUri").takeIf { it.startsWith("content://") },
                    durationMs = item.optLong("durationMs").coerceAtLeast(0L)
                ))
            }
        }
        PlaybackSnapshot(
            list,
            body.optInt("index").coerceIn(0, (list.size - 1).coerceAtLeast(0)),
            body.optLong("positionMs").coerceAtLeast(0L),
            body.optBoolean("shuffle"),
            body.optInt("repeatMode").takeIf {
                it == Player.REPEAT_MODE_ONE || it == Player.REPEAT_MODE_ALL
            } ?: Player.REPEAT_MODE_OFF
        )
    }.getOrNull()

    fun write(snapshot: PlaybackSnapshot) {
        val tracks = JSONArray()
        for (track in snapshot.tracks) tracks.put(JSONObject()
            .put("id", track.id)
            .put("title", track.title)
            .put("artist", track.artist)
            .put("album", track.album)
            .put("uri", track.uri)
            .put("artworkUri", track.artworkUri)
            .put("durationMs", track.durationMs)
        )
        state.edit().putString("snapshot", JSONObject()
            .put("tracks", tracks)
            .put("index", snapshot.index)
            .put("positionMs", snapshot.positionMs)
            .put("shuffle", snapshot.shuffle)
            .put("repeatMode", snapshot.repeatMode)
            .toString()
        ).apply()
    }
}
