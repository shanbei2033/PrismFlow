package io.github.shanbei2033.prismwave.nativeapp

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Color
import android.media.AudioManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.os.Build
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import io.github.shanbei2033.prismwave.nativeapp.catalog.*
import io.github.shanbei2033.prismwave.nativeapp.playback.NativePlayback
import io.github.shanbei2033.prismwave.nativeapp.playback.NativeStation
import io.github.shanbei2033.prismwave.nativeapp.playback.StationState
import io.github.shanbei2033.prismwave.nativeapp.hits.HitsStatus
import io.github.shanbei2033.prismwave.nativeapp.hits.PRISM_RADIO_DEFAULT_CHANNEL_ID
import io.github.shanbei2033.prismwave.nativeapp.hits.PrismRadioCatalogEngine
import io.github.shanbei2033.prismwave.nativeapp.hits.PrismRadioDaypart
import io.github.shanbei2033.prismwave.nativeapp.playback.EqualizerPreset
import io.github.shanbei2033.prismwave.nativeapp.playback.NativeAudioCache
import io.github.shanbei2033.prismwave.nativeapp.playback.OnlineMediaResolverBridge
import io.github.shanbei2033.prismwave.nativeapp.playback.PlaybackTrack
import io.github.shanbei2033.prismwave.nativeapp.playback.PlaybackMode
import io.github.shanbei2033.prismwave.nativeapp.playback.PlaybackRepeatMode
import io.github.shanbei2033.prismwave.nativeapp.playback.PrismEqualizerBridge
import io.github.shanbei2033.prismwave.nativeapp.playback.PrismEqualizerStore
import io.github.shanbei2033.prismwave.nativeapp.playback.ResolvedOnlineMedia
import io.github.shanbei2033.prismwave.nativeapp.playback.isVirtualOnline
import io.github.shanbei2033.prismwave.nativeapp.playback.virtualOnlineUri
import io.github.shanbei2033.prismwave.nativeapp.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream

/**
 * Process-scoped registry & shared resolver for queued virtual `online://` tracks so Media3's
 * background DataSource resolves upcoming tracks even when MainActivity is backgrounded or recreated
 * (zero Activity leak, LRU eviction, never pins expired signed CDN URLs onto CatalogTrack).
 */
internal object OnlineQueueCatalogRegistry {
    private const val MAX_ENTRIES = 512
    private val tracks = object : LinkedHashMap<String, CatalogTrack>(128, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, CatalogTrack>?): Boolean =
            size > MAX_ENTRIES
    }
    @Volatile
    private var localTracks: List<CatalogTrack> = emptyList()
    @Volatile
    private var sharedSources: MusicSourcesRepository? = null
    @Volatile
    private var sharedResolver: OnlinePlaybackResolver? = null

    fun musicSources(appContext: Context): MusicSourcesRepository =
        sharedSources ?: synchronized(this) {
            sharedSources ?: MusicSourcesRepository(appContext.applicationContext).also { sharedSources = it }
        }

    fun resolver(appContext: Context): OnlinePlaybackResolver =
        sharedResolver ?: synchronized(this) {
            sharedResolver ?: OnlinePlaybackResolver(
                sources = musicSources(appContext.applicationContext),
                localTracksProvider = { localTracks },
            ).also { sharedResolver = it }
        }

    fun updateLocalTracks(items: List<CatalogTrack>) {
        localTracks = items
    }

    fun ensureBridge(appContext: Context) {
        val ctx = appContext.applicationContext
        val activeResolver = resolver(ctx)
        LunaBeatTtmlLyrics.configureCacheDir(ctx)
        ZennmnTtmlLyrics.configureCacheDir(ctx)
        OnlineMediaResolverBridge.cacheKeySuffixProvider = {
            val qualityCode = musicSources(ctx).quality.code
            val vipTag = if (NetEaseSessionProvider.isVip()) "-vip" else ""
            "$qualityCode$vipTag"
        }
        OnlineMediaResolverBridge.resolver = { trackId, _ ->
            val target = get(trackId)
            if (target != null) {
                activeResolver.resolve(target)?.let { res ->
                    // Never bake expiring signed CDN URLs onto CatalogTrack.playbackUri; only backfill cover/duration.
                    remember(
                        target.copy(
                            artworkUri = target.artworkUri ?: res.coverUrl,
                            durationMs = target.durationMs.takeIf { it > 0L } ?: res.durationMs,
                        ),
                    )
                    OnlineMediaResolverBridge.rememberHeaders(res.playbackUrl, res.headers)
                    ResolvedOnlineMedia(res.playbackUrl, res.headers)
                }
            } else null
        }
    }

    fun remember(track: CatalogTrack) {
        synchronized(tracks) {
            tracks[track.id] = track
        }
    }

    fun rememberAll(items: Iterable<CatalogTrack>) {
        synchronized(tracks) {
            for (item in items) tracks[item.id] = item
        }
    }

    fun get(id: String): CatalogTrack? = synchronized(tracks) { tracks[id] }

    internal fun clearForTests() {
        synchronized(tracks) { tracks.clear() }
        localTracks = emptyList()
    }
}

class MainActivity : ComponentActivity() {
    private val BYTES_PER_GB = 1024.0 * 1024 * 1024
    private val ui = MutableStateFlow(PrismUiState())
    private lateinit var catalog: CatalogRepository
    private lateinit var collections: NativeCollections
    private lateinit var diagnostics: NativeDiagnostics
    private lateinit var connectivity: NativeConnectivity
    private lateinit var playback: NativePlayback
    private val prefs by lazy { getSharedPreferences("native-settings-v1", Context.MODE_PRIVATE) }
    private val lyricsPrefs by lazy { getSharedPreferences("native-lyrics-v1", Context.MODE_PRIVATE) }
    private var snapshot = CatalogSnapshot()
    private var localTracksById = emptyMap<String, CatalogTrack>()
    private val savedOnlineTracks by lazy { SavedOnlineTracksStore.shared(applicationContext) }
    private var savedOnlineById = emptyMap<String, CatalogTrack>()
    private var projectedQueueSource: List<PlaybackTrack>? = null
    private var projectedQueue = emptyList<PrismTrack>()
    private var lastLocalRepairId: String? = null
    private var localMetadataRepair: Job? = null
    private val attemptedLocalRepairs = linkedSetOf<String>()
    private val metadataStore by lazy { MetadataOverrides(filesDir) }
    private var metadata = emptyMap<String, MetadataOverrides.Value>()
    private val titleMetadata by lazy { TitleMetadataRepository(applicationContext) }
    private var enriched = emptyMap<String, TrackMetadataPatch>()
    private var enrichmentVisible = emptyList<String>()
    private var enrichmentJob: Job? = null
    private var enrichmentFlushJob: Job? = null
    private val enrichmentInFlight = linkedSetOf<String>()
    private val panels = PrismPanelHost()
    private val enrichmentRetry: MetadataRetryCoordinator by lazy {
        MetadataRetryCoordinator(
            clock = { SystemClock.elapsedRealtime() },
            scheduler = MetadataRetryScheduler { delayMillis, task ->
                val job = lifecycleScope.launch {
                    delay(delayMillis)
                    task()
                }
                MetadataRetryCancellable { job.cancel() }
            },
            onDue = { trackId ->
                lifecycleScope.launch {
                    enrichmentJob?.takeIf { it.isActive }?.join()
                    if (enrichmentRetry.isDue(trackId) &&
                        ui.value.onlineEnabled && trackId in localTracksById)
                        considerEnrichment()
                }
            },
            onDecision = { failure, scheduled ->
                OnlineLookupDiagnostics.record(OnlineLookupDiagnostic(
                    provider = "metadata-enrichment",
                    cache = "miss",
                    retry = if (scheduled) "scheduled" else "exhausted",
                    failure = failure,
                ))
            },
        )
    }
    private val artworkCheckedAt = LinkedHashMap<String,Long>()
    private var artworkAuditJob: Job? = null
    private var pendingCoverTrack: String? = null
    private val chooseCover = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val trackId = pendingCoverTrack
        pendingCoverTrack = null
        if (uri != null && trackId != null) launchSafe("未能更换本机曲库封面。") {
            if (trackId !in localTracksById) return@launchSafe
            val ids = listOf(trackId)
            metadata = withContext(Dispatchers.IO) {
                metadataStore.replaceCover(ids, AndroidMetadataCover.decode(contentResolver, uri))
                metadataStore.snapshot()
            }
            publishCatalog(snapshot)
        }
    }
    private var homeFeed: PublicHomeFeed? = null
    private var dayAlbum: DailyAlbumEdition? = null
    private var activeLyricTrack: String? = null
    private var localLyricRequest: Job? = null
    private var onlineLyricRequest: Job? = null
    private var customLyricSearchJob: Job? = null
    private var lyricCandidateApplyJob: Job? = null
    private var customLyricSearchTrackId: String? = null
    private var activeLyricCandidates: List<OnlineLyricCandidate> = emptyList()
    private var localLyricsSettled: Long? = null
    private var autoOnlineAttempt: OnlineLyricKey? = null
    private var previewLyricKey: OnlineLyricKey? = null
    private var resolvedOnlineLyricKey: OnlineLyricKey? = null
    private var lyricPaneGeneration: Long? = null
    private var localLyricsUncertain = false
    private var explicitOnlineAttempt: Long? = null
    // A manual choice or a complete local word document is final. Ordinary local LRC
    // is held for the bounded word race, then wins any line/line tie without a file write.
    private var selectedLocalLyrics = false
    private var localLyricFallback: OnlineLyricResult.Found? = null
    private val lyricGeneration = java.util.concurrent.atomic.AtomicLong()
    private val localSidecar by lazy { LocalSidecarLyrics(applicationContext) }
    private val embeddedLyrics by lazy { EmbeddedLyricsReader(applicationContext) }
    private var pickLyricFor: String? = null
    private var radioOpen = false
    private var homeRequest: Job? = null
    private var recommendationRequest: Job? = null
    private var recommendationBatch: Int = 0
    private val recentRecommendationBatches = ArrayDeque<Set<String>>()
    private var hdCoverRescueJob: Job? = null
    private var lastHdCoverRescueTrackId: String? = null
    private var albumRequest: Job? = null
    private var searchJob: Job? = null
    private var lastSearch = ""
    private val searchRemote = LinkedHashMap<String, CatalogTrack>()
    private val publicSearch = PublicSearchRepository()
    private val musicSources by lazy { OnlineQueueCatalogRegistry.musicSources(applicationContext) }
    private val equalizerStore by lazy { PrismEqualizerStore.shared(applicationContext) }
    private val netEaseAccount by lazy { NetEaseAccountRepository(applicationContext) }
    private val onlinePlaybackResolver by lazy { OnlineQueueCatalogRegistry.resolver(applicationContext) }
    private val equalizerPersistMutex = kotlinx.coroutines.sync.Mutex()
    private var equalizerDirty = false
    private var lastPrefetchedQueueKey: String? = null
    private var playbackResolveJob: Job? = null
    private var onlineQueuePrefetchJob: Job? = null
    private var onlinePrefetchJob: Job? = null
    private var onlineCoverFallbackJob: Job? = null
    private var testAllSourcesJob: Job? = null
    private var portraitWarmJob: Job? = null
    private var equalizerPersistJob: Job? = null
    private var netEaseQrJob: Job? = null
    private var netEaseAccountJob: Job? = null
    private var portraitWarmedCount = -1
    private val sourceTestStatus = LinkedHashMap<String, String>()
    private val sourceTesting = LinkedHashSet<String>()
    private val remote = LinkedHashMap<String, CatalogTrack>()
    private val history = ArrayDeque<CatalogTrack>()
    private val audioManager by lazy { getSystemService(AudioManager::class.java) }
    private val audioDevices = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) = refreshOutputs()
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) = refreshOutputs()
    }

    override fun onStart() {
        super.onStart()
        runCatching { audioManager.registerAudioDeviceCallback(audioDevices, null) }
        refreshOutputs()
        enrichmentRetry.resume()
        considerEnrichment()
    }

    override fun onStop() {
        enrichmentJob?.cancel()
        enrichmentJob = null
        enrichmentRetry.pause()
        artworkAuditJob?.cancel()
        artworkAuditJob = null
        artworkCheckedAt.clear()
        if (equalizerDirty) {
            equalizerPersistJob?.cancel()
            equalizerDirty = false
            val eq = ui.value.equalizer
            lifecycleScope.launch(Dispatchers.IO + NonCancellable) {
                equalizerPersistMutex.lock()
                try {
                    runCatching { equalizerStore.apply(eq.enabled, EqualizerPreset.clampedGains(eq.gains)) }
                } finally {
                    equalizerPersistMutex.unlock()
                }
            }
        }
        runCatching { audioManager.unregisterAudioDeviceCallback(audioDevices) }
        super.onStop()
    }

    private fun refreshOutputs() { ui.update { it.copy(outputs = outputs()) } }

    private val chooseFiles = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { files ->
        if (files.isNotEmpty()) importMedia { catalog.importDocuments(files) }
    }
    private val chooseFolder = registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { folder ->
        folder?.let { importMedia { catalog.importTree(it) } }
    }
    private val chooseLyrics = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val id = pickLyricFor
        pickLyricFor = null
        if (uri != null && id != null) launchSafe("无法导入歌词。") {
            val lines = withContext(Dispatchers.IO) { readLyricFile(uri) }
            if (lines.isEmpty()) {
                notice(lyricText("没有读到有效的歌词。", "No readable lyrics were imported."))
            } else {
                persistLyrics(id, lines)
                if (activeLyricTrack == id) applyLyrics(id)
            }
        }
    }
    private val chooseMusicSource = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) launchSafe("无法导入音源文件，请检查格式。") {
            val text = withContext(Dispatchers.IO) {
                contentResolver.openInputStream(uri)?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buf = ByteArray(8192)
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        if (out.size() + n > 1_048_576) throw java.io.IOException("音源文件超过 1 MB")
                        out.write(buf, 0, n)
                    }
                    out.toString(Charsets.UTF_8.name())
                } ?: throw java.io.IOException("无法读取文件")
            }
            val imported = musicSources.importFromText(text)
            onlinePlaybackResolver.clearCache()
            publishMusicSources()
            notice("已导入音源：${imported.name}")
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
        catalog = CatalogRepository(applicationContext)
        collections = NativeCollections(applicationContext)
        diagnostics = NativeDiagnostics(applicationContext)
        OnlineLookupDiagnostics.sink = diagnostics::recordOnlineLookup
        connectivity = NativeConnectivity(applicationContext)
        playback = NativePlayback(applicationContext, lifecycleScope)
        pickLyricFor = savedInstanceState?.getString("lyrics-picker-track")
        pendingCoverTrack = savedInstanceState?.getString("cover-picker-track")
        history.addAll(readHistory())
        val theme = runCatching { PrismThemeMode.valueOf(prefs.getString("theme", "Dark")!!) }
            .getOrDefault(PrismThemeMode.Dark)
        val appLanguage = PrismAppLanguage.fromTag(prefs.getString("app-language", PrismAppLanguage.System.tag))
        val savedPage = savedInstanceState?.getString("initial-page")?.let { value ->
            runCatching { PrismPage.valueOf(value) }.getOrNull()
        }
        ui.update { it.copy(themeMode = theme, appLanguage = appLanguage, liquidGlass = prefs.getBoolean("liquid-glass-enabled", true),
            initialPage = savedPage, outputs = outputs(appLanguage),
            amllAvailable = true,
            amllEnabled = isLyricSourceEnabled(PrismLyricSourceIds.AMLL),
            privateNetEaseAvailable = true,
            privateNetEaseEnabled = isLyricSourceEnabled(PrismLyricSourceIds.NETEASE),
            privateUnisonAvailable = BuildConfig.PERSONAL_UNISON_LYRICS,
            privateUnisonEnabled = BuildConfig.PERSONAL_UNISON_LYRICS && isLyricSourceEnabled(PrismLyricSourceIds.UNISON),
            lyricSources = buildLyricSourcesUi(appLanguage)) }
        updateSystemBars(theme)
        setContent {
            val state = ui.collectAsStateWithLifecycle().value
            PrismNativeApp(state = state, onAction = ::handle, overlays = { panels.Render() })
        }
        diagnostics.record(NativeEvent.Started)
        OnlineQueueCatalogRegistry.ensureBridge(applicationContext)
        publishMusicSources()
        publishEqualizer()
        publishNetEaseProfile(netEaseAccount.currentProfile)
        connectivity.start()
        playback.connect()
        launchSafe("无法读取本地曲库。") {
            withContext(Dispatchers.IO) { savedOnlineTracks.ensureLoaded() }
            metadata = withContext(Dispatchers.IO) { runCatching { metadataStore.snapshot() }.getOrDefault(emptyMap()) }
            enriched = titleMetadata.read()
            publishCatalog(catalog.snapshot())
            considerEnrichment()
        }
        launchSafe("无法读取在线缓存用量。") { refreshCacheState() }
        lifecycleScope.launch {
            NativeAudioCache.usageBytes.collectLatest { used ->
                delay(250L)
                val usageText = "已使用 ${formatBytes(used)}"
                if (ui.value.cacheUsageText != usageText) {
                    ui.update { it.copy(cacheUsageText = usageText) }
                }
            }
        }
        lifecycleScope.launch {
            val initial = savedPage ?: if (connectivity.resolveInitialAvailability()) PrismPage.Home else PrismPage.Library
            val initialOnline = connectivity.available.value
            ui.update { it.copy(initialPage = initial, onlineEnabled = initialOnline) }
            diagnostics.record(if (initial == PrismPage.Home) NativeEvent.ConnectedRoute else NativeEvent.LocalRoute)
            if (initialOnline) {
                publishCatalog(snapshot)
                considerEnrichment()
                LunaBeatTtmlLyrics.shared.prewarm()
                ZennmnTtmlLyrics.shared.prewarm()
                requestOnlineLyricsForCurrent()
                refreshHome()
                if (netEaseAccount.currentProfile != null) {
                    lifecycleScope.launch {
                        val refreshed = runCatching { netEaseAccount.refreshProfile() }.getOrNull()
                        if (refreshed != null || netEaseAccount.currentProfile == null) {
                            publishNetEaseProfile(refreshed)
                        }
                    }
                }
            }
            connectivity.available.collect { available ->
                val wasAvailable = ui.value.onlineEnabled
                ui.update { it.copy(onlineEnabled = available) }
                if (available && !wasAvailable) {
                    ArtworkLookup.resetBackoff()
                    OnlineCoverFallback.clearNegativeCache()
                    titleMetadata.resetProviderHealth()
                    ItunesAppleMusicIdLookup.shared.resetCooldown()
                    LunaBeatTtmlLyrics.shared.resetCooldown()
                    ZennmnTtmlLyrics.shared.resetCooldown()
                    AmllStaticTtmlLyrics.shared.resetCooldown()
                    enrichmentRetry.resume()
                    considerEnrichment()
                    LunaBeatTtmlLyrics.shared.prewarm()
                    ZennmnTtmlLyrics.shared.prewarm()
                    requestOnlineLyricsForCurrent()
                    lastHdCoverRescueTrackId = null
                    playback.state.value.currentTrack?.let(::maybeRescueCurrentTrackHighResCover)
                    refreshHome()
                    if (lastSearch.isNotBlank()) search(lastSearch)
                } else if (!available && wasAvailable) {
                    hdCoverRescueJob?.cancel()
                    hdCoverRescueJob = null
                    LunaBeatTtmlLyrics.shared.cancelInFlightIndexLoad()
                    ZennmnTtmlLyrics.shared.cancelInFlightIndexLoad()
                    enrichmentJob?.cancel()
                    enrichmentJob = null
                    enrichmentFlushJob?.cancel()
                    enrichmentFlushJob = null
                    enrichmentRetry.pause()
                    searchJob?.cancel()
                    homeRequest?.cancel()
                    albumRequest?.cancel()
                    onlineLyricRequest?.cancel()
                    onlineLyricRequest = null
                    customLyricSearchJob?.cancel()
                    customLyricSearchJob = null
                    lyricCandidateApplyJob?.cancel()
                    lyricCandidateApplyJob = null
                    if (localLyricFallback != null && resolvedOnlineLyricKey == null) {
                        autoOnlineAttempt = null
                        showLocalFallback()
                    }
                    if (previewLyricKey != null || (ui.value.lyrics.isEmpty() && ui.value.plainLyrics.isEmpty()))
                        autoOnlineAttempt = null
                    ui.update { state -> state.copy(onlineSearch = emptyList(), isSearching = false,
                        home = state.home.copy(loading = false), onlineLyricsLoading = false,
                        lyricCandidatesLoading = false,
                        lyricCandidatesError = if (state.lyricCandidatesLoading) {
                            lyricText("当前处于离线状态，联网后可搜索在线歌词。", "You're offline. Connect to search online lyrics.")
                        } else state.lyricCandidatesError,
                        lyricAvailability = if (activeLyricTrack != null && state.lyrics.isEmpty() &&
                            state.plainLyrics.isEmpty() &&
                            localLyricsSettled == lyricGeneration.get()) PrismLyricAvailability.Offline else state.lyricAvailability) }
                }
                publishCatalog(snapshot)
                publishRadio(NativeStation.state.value)
                if (available && !wasAvailable && radioOpen) NativeStation.controller?.refresh()
            }
        }
        lifecycleScope.launch { NativeStation.state.collect(::publishRadio) }
        lifecycleScope.launch {
            playback.state.collect { player ->
                if (player.connected) {
                    val savedChannel = prefs.getString("radio-channel-id", PRISM_RADIO_DEFAULT_CHANNEL_ID)
                        ?.trim()?.takeIf(String::isNotEmpty) ?: PRISM_RADIO_DEFAULT_CHANNEL_ID
                    val ctrl = NativeStation.controller
                    if (ctrl != null && ctrl.currentChannelId != savedChannel) {
                        ctrl.selectChannel(savedChannel)
                    } else if (radioOpen && NativeStation.state.value.position == null &&
                        !NativeStation.state.value.error && ui.value.onlineEnabled) {
                        ctrl?.refresh()
                    }
                }
                val track = player.currentTrack
                if (track?.id != lastLocalRepairId) {
                    lastLocalRepairId = track?.id
                    repairSelectedMetadata(track?.id)
                    considerEnrichment()
                } else if (track != null && player.durationMs > 0L) {
                    val localTrack = localTracksById[track.id]
                    if (localTrack != null && localTrack.durationMs <= 0L &&
                        enrichmentRetry.state(track.id) == MetadataRetryState.NO_MATCH_COOLDOWN &&
                        needsEnrichment(projectMetadata(localTrack))
                    ) {
                        enrichmentRetry.clear(track.id)
                        considerEnrichment()
                    }
                }
                if (track?.id != lastHdCoverRescueTrackId) {
                    lastHdCoverRescueTrackId = track?.id
                    if (track != null) maybeRescueCurrentTrackHighResCover(track)
                    else {
                        hdCoverRescueJob?.cancel()
                        hdCoverRescueJob = null
                    }
                }
                if (projectedQueueSource !== player.queue) {
                    projectedQueueSource = player.queue
                    projectedQueue = player.queue.map(::playbackUiTrack)
                }
                if (ui.value.onlineEnabled && player.currentIndex >= 0 && player.queue.size > 1) {
                    val queueKey = "${player.currentIndex}:${player.currentTrack?.id}:${player.nextMediaItemIndex}:${player.queue.size}"
                    if (queueKey != lastPrefetchedQueueKey) {
                        lastPrefetchedQueueKey = queueKey
                        prefetchUpcomingVirtualQueue(player.queue, player.currentIndex, player.nextMediaItemIndex)
                    }
                }
                ui.update { it.copy(
                    current = track?.let(::playbackUiTrack), queue = projectedQueue,
                    playing = player.isPlaying, buffering = player.loading,
                    positionMs = player.positionMs, durationMs = player.durationMs, canSeek = player.canSeek,
                    error = player.error, shuffled = player.shuffleEnabled,
                    playbackMode = when (player.mode) {
                        PlaybackMode.SEQUENTIAL -> PrismPlaybackMode.SEQUENTIAL
                        PlaybackMode.REPEAT_ALL -> PrismPlaybackMode.REPEAT_ALL
                        PlaybackMode.REPEAT_ONE -> PrismPlaybackMode.REPEAT_ONE
                        PlaybackMode.SHUFFLE -> PrismPlaybackMode.SHUFFLE
                    }, canSkipPrevious = player.canSkipPrevious, canSkipNext = player.canSkipNext,
                    repeatMode = when (player.repeatMode) {
                        PlaybackRepeatMode.OFF -> 0
                        PlaybackRepeatMode.ALL -> 1
                        PlaybackRepeatMode.ONE -> 2
                    }
                ) }
                if (track?.id != activeLyricTrack) {
                    activeLyricTrack = track?.id
                    applyLyrics(activeLyricTrack)
                }
                // A selected (paused or buffering) recording is also eligible. Playback
                // ticks share one attempt keyed by its sanitized recording metadata.
                requestOnlineLyricsForCurrent()
                if (player.isPlaying && track != null && history.firstOrNull()?.id != track.id) {
                    history.removeAll { it.id == track.id }
                    history.addFirst(CatalogTrack(track.id, track.title, track.artist, track.album, track.durationMs))
                    while (history.size > 50) history.removeLast()
                    saveHistory()
                    publishRecommendations()
                }
            }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        ui.value.initialPage?.let { outState.putString("initial-page", it.name) }
        outState.putString("lyrics-picker-track", pickLyricFor)
        outState.putString("cover-picker-track", pendingCoverTrack)
        super.onSaveInstanceState(outState)
    }

    override fun onDestroy() {
        enrichmentRetry.clearAll()
        OnlineLookupDiagnostics.sink = null
        connectivity.close()
        playback.close()
        super.onDestroy()
    }

    private fun updateSystemBars(theme: PrismThemeMode) {
        val dark = when (theme) {
            PrismThemeMode.Dark -> true
            PrismThemeMode.Light -> false
            PrismThemeMode.System -> (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
                Configuration.UI_MODE_NIGHT_YES
        }
        if (dark) enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
        else enableEdgeToEdge(SystemBarStyle.light(Color.TRANSPARENT, Color.BLACK),
            SystemBarStyle.light(Color.TRANSPARENT, Color.BLACK))
    }

    private fun importMedia(call: suspend () -> CatalogImportResult) {
        if (ui.value.isImporting) return
        launchSafe("导入没有完成，请确认文件授权。") {
            ui.update { it.copy(isImporting = true) }
            try {
                val result = call()
                publishCatalog(result.snapshot)
                diagnostics.record(if (result.failed > 0) NativeEvent.CatalogImportError else NativeEvent.CatalogImported)
                diagnostics.recordCatalogMetadata(result.metadata)
                considerEnrichment()
                notice(result.warning ?: "已读取 ${result.imported} 首，${result.failed} 首未读取。")
            } finally { ui.update { it.copy(isImporting = false) } }
        }
    }

    private fun repairSelectedMetadata(trackId: String?) {
        localMetadataRepair?.cancel()
        val id = trackId ?: return
        val current = localTracksById[id] ?: return
        if (current.artist !in setOf("未知艺术家", "") && current.album !in setOf("未知专辑", "") &&
            (!current.artworkUri.isNullOrBlank() || metadata[id]?.artworkUri != null)) return
        if (id in attemptedLocalRepairs) return
        localMetadataRepair = lifecycleScope.launch {
            val repaired = try { catalog.repairSelected(id) }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { null }
            if (attemptedLocalRepairs.size >= 192) attemptedLocalRepairs.remove(attemptedLocalRepairs.first())
            attemptedLocalRepairs.add(id)
            if (repaired != null) publishCatalog(repaired)
        }
    }

    private fun launchSafe(message: String, block: suspend () -> Unit) {
        lifecycleScope.launch {
            try { block() }
            catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) { notice(message) }
        }
    }
    private fun notice(text: String) { ui.update { it.copy(notice = text, noticeId = it.noticeId + 1L) } }

    private fun publishCatalog(newSnapshot: CatalogSnapshot) {
        snapshot = newSnapshot
        localTracksById = snapshot.tracks.associateBy(CatalogTrack::id)
        val savedOnline = savedOnlineTracks.tracks.filter { it.id !in localTracksById }
        savedOnlineById = savedOnline.associateBy(CatalogTrack::id)
        val savedIds = savedOnlineById.keys.toSet()
        if (savedOnline.isNotEmpty()) {
            PublicArtworkSeeds.rememberTracks(savedOnline)
            OnlineQueueCatalogRegistry.rememberAll(savedOnline)
        }
        val player = playback.state.value
        val playingId = player.currentTrack?.id
        if (playingId != null && playingId in localTracksById && localMetadataRepair?.isActive != true)
            repairSelectedMetadata(playingId)
        projectedQueueSource = player.queue
        projectedQueue = player.queue.map(::playbackUiTrack)
        val mergedLibrary = (snapshot.tracks + savedOnline).map(::uiTrack)
        OnlineQueueCatalogRegistry.updateLocalTracks(snapshot.tracks)
        val resolver = PlaylistTrackResolver(
            snapshot.tracks,
            savedOnline + (if (ui.value.onlineEnabled) remote.values + searchRemote.values else emptyList()),
        )
        val savedOnlineFavIds = savedOnlineTracks.favoriteIds
        fun reprojectRow(row: PrismTrack): PrismTrack =
            lookup(row.id)?.let(::uiTrack) ?: row.copy(
                isSavedOnline = !row.isLocal && row.id in savedIds,
                isFavorite = row.id in snapshot.favoriteIds || row.id in savedOnlineFavIds,
            )
        fun reprojectFeature(f: PrismFeature): PrismFeature =
            f.copy(tracks = f.tracks.map(::reprojectRow))
        ui.update { state ->
            state.copy(
                library = mergedLibrary,
                savedOnlineIds = savedIds,
                onlineSearch = state.onlineSearch.map(::reprojectRow),
                home = state.home.copy(
                    today = state.home.today?.let(::reprojectFeature),
                    dailyAlbum = state.home.dailyAlbum?.let(::reprojectFeature),
                    channels = state.home.channels.map(::reprojectFeature),
                    explore = state.home.explore.map(::reprojectFeature),
                ),
                current = player.currentTrack?.let(::playbackUiTrack),
                queue = projectedQueue,
                playlists = collections.playlists.map { saved ->
                    val songs = resolver.resolve(saved).map { row -> uiTrack(row.track).copy(id = row.entry.trackId) }
                    PrismPlaylist(
                        saved.id, saved.name, saved.entries.size, songs.firstOrNull()?.artworkUri, songs,
                        collageTrackIds = saved.collageEntries.map { it.trackId },
                    )
                },
            )
        }
        publishRecommendations()
        requestOnlineLyricsForCurrent()
        val combinedTrackCount = snapshot.tracks.size + savedOnline.size
        if (combinedTrackCount != portraitWarmedCount) {
            portraitWarmedCount = combinedTrackCount
            val names = (snapshot.tracks + savedOnline).flatMap { prismArtistNames(it.artist) }.distinct()
            portraitWarmJob?.cancel()
            portraitWarmJob = lifecycleScope.launch {
                ArtistPortraitRepository(applicationContext).warmIndex(names)
            }
        }
    }

    private fun refreshHome(explicitlyRetried: Boolean = false) {
        if ((!explicitlyRetried && !ui.value.onlineEnabled) || homeRequest?.isActive == true) return
        homeRequest = lifecycleScope.launch {
            ui.update { it.copy(home = it.home.copy(loading = true, message = null)) }
            val language = resources.configuration.locales[0]?.toLanguageTag().orEmpty().let {
                when { it.startsWith("zh-Hant") || it in setOf("zh-TW", "zh-HK", "zh-MO") -> "zh-Hant"
                    it.startsWith("zh") -> "zh-Hans"; else -> "en-US" }
            }
            when (val result = PublicHomeRepository(applicationContext).load(language, explicitlyRetried)) {
                is PublicHomeResult.Loaded -> {
                    diagnostics.record(result.issue?.let(::homeFailureEvent) ?: when {
                        result.fromCache -> NativeEvent.HomeCached
                        result.data.trending == null -> NativeEvent.HomeEmpty
                        else -> NativeEvent.HomeLoaded
                    })
                    homeFeed = result.data
                    val existingDailyTracks = dayAlbum?.tracks.orEmpty()
                    remote.clear()
                    existingDailyTracks.forEach { track -> remote[track.id] = track }
                    val homeTracks = listOfNotNull(result.data.trending).plus(result.data.channels).plus(result.data.explore)
                        .flatMap(PublicHomeSection::tracks)
                    homeTracks.forEach { track -> remote[track.id] = track }
                    PublicArtworkSeeds.rememberTracks(homeTracks)
                    val rails = result.data.distinctRails(language)
                    ui.update { it.copy(home = it.home.copy(
                        today = result.data.trending?.let(::feature),
                        channels = rails.channels.map(::feature), explore = rails.explore.map(::feature),
                        loading = false, message = when {
                            result.fromCache && result.issue != null -> "${homeIssueText(result.issue)} · 正在显示上次榜单"
                            result.fromCache -> "今日榜单暂缺，正在显示上次榜单"
                            result.data.trending == null -> "今日暂无榜单，其他内容仍可浏览。"
                            else -> null
                        }
                    )) }
                    publishRecommendations()
                    val trendingTracks = result.data.trending?.tracks.orEmpty()
                    fillMissingOnlineCovers(trendingTracks + homeTracks.take(12), isSearch = false)
                    prefetchOnlineTracks(trendingTracks, limit = 3)
                    albumRequest?.cancel()
                    if (ui.value.onlineEnabled) albumRequest = lifecycleScope.launch {
                        dayAlbum = DailyAlbumRepository(applicationContext).load(result.data.albums, true)
                        val edition = dayAlbum
                        if (edition != null) {
                            edition.tracks.forEach { remote[it.id] = it }
                            PublicArtworkSeeds.rememberTracks(edition.tracks)
                            val model = PrismFeature(edition.album.id, edition.album.title, edition.album.artist,
                                edition.album.coverUri, edition.tracks.map(::uiTrack))
                            ui.update { it.copy(home = it.home.copy(dailyAlbum = model)) }
                        }
                    }
                }
                PublicHomeResult.Offline -> {
                    diagnostics.record(NativeEvent.HomeOffline)
                    ui.update { it.copy(home = it.home.copy(loading = false, message = "网络未连通，本地曲库仍可用。")) }
                }
                is PublicHomeResult.Unavailable -> {
                    diagnostics.record(homeFailureEvent(result.issue))
                    ui.update { it.copy(home = it.home.copy(loading = false, message = homeIssueText(result.issue))) }
                }
            }
        }
    }

    private fun homeIssueText(issue: PublicHomeIssue): String = when (issue) {
        PublicHomeIssue.TIMEOUT -> "今日趋势加载超时，可重试。"
        PublicHomeIssue.HTTP -> "今日趋势服务暂时不可用，可重试。"
        PublicHomeIssue.TLS -> "无法建立到榜单服务的安全连接。"
        PublicHomeIssue.NETWORK -> "暂时连不上榜单服务，请检查网络后重试。"
        PublicHomeIssue.FORMAT -> "榜单数据无法读取，可稍后重试。"
        PublicHomeIssue.SCHEMA -> "榜单版本暂不兼容，请检查应用是否有更新。"
        PublicHomeIssue.SIZE -> "榜单数据异常，暂时无法加载。"
    }

    private fun homeFailureEvent(issue: PublicHomeIssue): NativeEvent = when (issue) {
        PublicHomeIssue.TIMEOUT -> NativeEvent.HomeTimeout
        PublicHomeIssue.HTTP -> NativeEvent.HomeHttp
        PublicHomeIssue.TLS -> NativeEvent.HomeTls
        PublicHomeIssue.NETWORK -> NativeEvent.HomeNetwork
        PublicHomeIssue.FORMAT -> NativeEvent.HomeFormat
        PublicHomeIssue.SCHEMA -> NativeEvent.HomeSchema
        PublicHomeIssue.SIZE -> NativeEvent.HomeSize
    }

    // Seeds stay app-private; none of these fields carries an audio/cover URI, header, or token.
    private fun readHistory() = runCatching {
        val rows = JSONArray(prefs.getString("recommendation-seeds-v1", "[]"))
        (0 until rows.length().coerceAtMost(50)).mapNotNull { index ->
            val row = rows.optJSONObject(index) ?: return@mapNotNull null
            val id = cleanTrackId(row.optNonNullString("id")) ?: return@mapNotNull null
            CatalogTrack(id, row.optNonNullString("title").take(250), row.optNonNullString("artist").take(250),
                row.optNonNullString("album").take(250), 0)
        }
    }.getOrDefault(emptyList())

    private fun saveHistory() {
        val rows = JSONArray()
        history.filter { cleanTrackId(it.id) != null }.forEach { seed ->
            rows.put(JSONObject().put("id", seed.id).put("title", seed.title.take(250))
                .put("artist", seed.artist.take(250)).put("album", seed.album.take(250)))
        }
        prefs.edit().putString("recommendation-seeds-v1", rows.toString()).apply()
    }

    private fun publishRecommendations(advance: Boolean = false) {
        if (advance) {
            recommendationBatch++
            val shown = ui.value.home.recommended.map(PrismTrack::id).toSet()
            if (shown.isNotEmpty()) {
                recentRecommendationBatches.addLast(shown)
                while (recentRecommendationBatches.size > 3) recentRecommendationBatches.removeFirst()
            }
        }
        val feed = homeFeed
        val library = snapshot
        val recent = history.toList()
        val online = ui.value.onlineEnabled
        val batch = recommendationBatch
        val previous = recentRecommendationBatches.flatten().toSet()
        recommendationRequest?.cancel()
        recommendationRequest = lifecycleScope.launch {
            val mix = withContext(Dispatchers.Default) {
                mixHomeRecommendations(feed, library, recent, online, batch, previous)
            }
            if (advance && mix.tracks.isNotEmpty() && previous.isNotEmpty() &&
                mix.tracks.all { it.id in previous }
            ) {
                // Rolling history exhausted the available pool; reset older batches while keeping
                // the newly shown batch so the next tap rotates cleanly without ping-ponging.
                recentRecommendationBatches.clear()
                recentRecommendationBatches.addLast(mix.tracks.map(CatalogTrack::id).toSet())
            }
            val suggestions = mix.tracks.map(::uiTrack)
            ui.update { it.copy(home = it.home.copy(recommended = suggestions,
                recommendationsFromLibrary = mix.fromLibrary)) }
            if (online) {
                val onlineRecommended = mix.tracks.filter { it.playbackUri?.startsWith("content:") != true }
                if (onlineRecommended.isNotEmpty()) {
                    PublicArtworkSeeds.rememberTracks(onlineRecommended)
                    prefetchOnlineTracks(onlineRecommended, limit = 3)
                }
            }
        }
    }

    private fun feature(section: PublicHomeSection) = PrismFeature(section.id, section.title, section.subtitle,
        section.tracks.firstNotNullOfOrNull(CatalogTrack::artworkUri), section.tracks.map(::uiTrack))

    private fun projectMetadata(track: CatalogTrack): CatalogTrack {
        val hand = metadata[track.id]
        val suggestion = enriched[track.id]
        return track.copy(
            artist = hand?.artist ?: usefulTag(track.artist) ?: suggestion?.artist ?: track.artist,
            album = hand?.album ?: usefulTag(track.album) ?: suggestion?.album ?: track.album,
            artworkUri = preferredArtworkUri(hand?.artworkUri, track.artworkUri, suggestion?.cover)
        )
    }
    private fun savedOnlineMatchId(track: CatalogTrack): String? =
        if (track.id in savedOnlineById) track.id else savedOnlineTracks.findMatchingId(track)

    private fun uiTrack(track: CatalogTrack): PrismTrack {
        val clean = projectMetadata(track)
        val isLocalTrack = clean.playbackUri?.startsWith("content:") == true
        val matchedSavedId = if (!isLocalTrack) savedOnlineMatchId(clean) else null
        val isSavedOnline = matchedSavedId != null
        val isFav = clean.id in snapshot.favoriteIds ||
            (matchedSavedId != null && matchedSavedId in savedOnlineTracks.favoriteIds)
        return PrismTrack(clean.id, clean.title, usefulTag(clean.artist).orEmpty(),
            usefulTag(clean.album).orEmpty(), clean.artworkUri, clean.durationMs,
            isFav, clean.provider,
            isLocal = isLocalTrack,
            isSavedOnline = isSavedOnline,
            // Reopen only catalog thumbnails. A manually chosen cover always wins.
            embeddedArtSource = clean.playbackUri?.takeIf { source ->
                source.startsWith("content:") && metadata[track.id]?.artworkUri == null &&
                    clean.artworkUri?.contains("/catalog-cover-v1/") == true
            },
            isPlayable = clean.playbackUri?.let { !it.startsWith("https:") || ui.value.onlineEnabled }
                ?: (ui.value.onlineEnabled && (clean.provider != null || clean.id.startsWith("editorial:"))))
    }

    private fun playbackUiTrack(track: PlaybackTrack) = lookup(track.id)?.let(::uiTrack) ?:
        PrismTrack(track.id, track.title, usefulTag(track.artist).orEmpty(),
            usefulTag(track.album).orEmpty(), track.artworkUri, track.durationMs)

    private fun lookup(id: String): CatalogTrack? =
        localTracksById[id]
            ?: savedOnlineById[id]
            ?: searchRemote[id]
            ?: remote[id]
            ?: OnlineQueueCatalogRegistry.get(id)
            ?: collections.playlists.asSequence()
                .flatMap { it.entries.asSequence() }
                .firstOrNull { it.trackId == id }
                ?.metadataOnly()

    private fun search(query: String) {
        searchJob?.cancel()
        lastSearch = query.trim().take(100)
        val shouldSearch = lastSearch.isNotEmpty() && ui.value.onlineEnabled
        ui.update { it.copy(onlineSearch = emptyList(), isSearching = shouldSearch) }
        if (!shouldSearch) return
        val requested = lastSearch
        searchJob = lifecycleScope.launch {
            var latestResult = PublicSearchResult(emptyList(), emptyMap())
            var latestTracks: List<CatalogTrack> = emptyList()
            var emittedAnyTracks = false
            publicSearch.searchStreaming(requested, debounceMs = 0L).collect { batch ->
                latestResult = batch
                val searchTracks = batch.items.map { it.track }
                latestTracks = searchTracks
                if (searchTracks.isNotEmpty()) {
                    emittedAnyTracks = true
                    searchTracks.forEach { searchRemote[it.id] = it }
                    while (searchRemote.size > 180) searchRemote.remove(searchRemote.keys.first())
                    PublicArtworkSeeds.rememberTracks(searchTracks)
                    ui.update { state ->
                        state.copy(
                            onlineSearch = searchTracks.map(::uiTrack),
                            isSearching = false,
                        )
                    }
                }
            }
            if (!emittedAnyTracks) {
                ui.update { it.copy(onlineSearch = emptyList(), isSearching = false) }
            }
            if (latestTracks.isNotEmpty()) {
                fillMissingOnlineCovers(latestTracks, isSearch = true)
                prefetchOnlineTracks(latestTracks, limit = 3)
            } else if (latestResult.failures.isNotEmpty()) {
                val reason = latestResult.failures.entries.joinToString("；") { (source, why) ->
                    val name = when (source) {
                        PublicSource.NETEASE -> "网易云音乐"
                        PublicSource.AUDIUS -> "Audius"
                        PublicSource.QQ -> "QQ 音乐"
                        PublicSource.GDSTUDIO -> "GDStudio"
                        PublicSource.KUWO -> "酷我音乐"
                    }
                    val message = when (why) {
                        PublicSearchIssue.SIGN_IN_REQUIRED -> "需要登录"
                        PublicSearchIssue.ACCESS_DENIED -> "拒绝访问"
                        PublicSearchIssue.RATE_LIMITED -> "请求受限"
                        PublicSearchIssue.NETWORK_OR_PROTOCOL -> "暂不可用"
                    }
                    "$name：$message"
                }
                notice(reason)
            }
            publishCatalog(snapshot)
        }
    }
    private fun asPlaybackTrack(original: CatalogTrack): PlaybackTrack? {
        val uri = original.playbackUri ?: return null
        if (uri.startsWith("https:") && !ui.value.onlineEnabled) return null
        val displayed = uiTrack(original)
        return PlaybackTrack(original.id, displayed.title, displayed.artist, displayed.album, uri,
            displayed.artworkUri, original.durationMs)
    }

    /**
     * Converts any local, resolved online, or unresolved online track into a queueable [PlaybackTrack].
     * Unresolved online tracks receive a virtual `online://` URI so Up Next NEVER drops sibling songs.
     */
    private fun asQueuePlaybackTrack(original: CatalogTrack): PlaybackTrack? {
        asPlaybackTrack(original)?.let { return it }
        if (!ui.value.onlineEnabled) return null
        val canResolveOnline = original.provider != null || original.id.startsWith("editorial:")
        if (!canResolveOnline) return null
        OnlineQueueCatalogRegistry.remember(original)
        val displayed = uiTrack(original)
        return PlaybackTrack(
            id = original.id,
            title = displayed.title,
            artist = displayed.artist,
            album = displayed.album,
            uri = virtualOnlineUri(original.id, original.provider, original.providerTrackId),
            artworkUri = displayed.artworkUri,
            durationMs = original.durationMs,
        )
    }

    private fun publishRadio(state: StationState) {
        val position = state.position
        val current = position?.current
        val status = when {
            !ui.value.onlineEnabled -> "offline"
            state.loading -> "loading"
            state.error -> "error"
            else -> when (position?.status) {
                HitsStatus.LIVE -> "live"
                HitsStatus.SOURCE_UNAVAILABLE -> "unavailable"
                HitsStatus.STANDBY -> "standby"
                HitsStatus.OFF_AIR -> "off_air"
                HitsStatus.SCHEDULE_EXPIRED -> "expired"
                HitsStatus.PLAYBACK_FAILED -> "playback_failed"
                null -> "idle"
            }
        }
        val upcomingPrograms = state.upcoming.map { program ->
            val startMs = program.window.start.toEpochMilli()
            PrismRadioUpcomingProgram(
                id = "${program.id}:$startMs",
                title = program.title,
                artist = program.artist,
                artworkUri = program.coverUrl,
                startEpochMs = startMs,
                startTimeLabel = formatRadioBroadcastTime(startMs),
                durationMs = program.durationMs,
            )
        }
        val catalogChannels = state.channels.ifEmpty {
            PrismRadioCatalogEngine.forContext(applicationContext).channels()
        }
        val persistedChannelId = prefs.getString("radio-channel-id", PRISM_RADIO_DEFAULT_CHANNEL_ID)
            ?.trim()?.takeIf(String::isNotEmpty) ?: PRISM_RADIO_DEFAULT_CHANNEL_ID
        val effectiveChannelId = if (state.channels.isNotEmpty()) state.channelId else persistedChannelId
        val activeChannel = catalogChannels.firstOrNull { it.id == effectiveChannelId }
            ?: catalogChannels.firstOrNull()
        val channelUiList = catalogChannels.map { ch ->
            PrismRadioChannelUi(
                id = ch.id,
                nameZhHans = ch.nameZhHans,
                nameZhHant = ch.nameZhHant,
                nameEn = ch.nameEn,
                taglineZhHans = ch.taglineZhHans,
                taglineZhHant = ch.taglineZhHant,
                taglineEn = ch.taglineEn,
                usesDayparts = ch.usesDayparts,
            )
        }
        val daypartKey = state.daypartKey ?: if (activeChannel?.usesDayparts == true) {
            PrismRadioDaypart.forInstant(java.time.Instant.now()).key
        } else null
        ui.update { it.copy(radio = PrismRadioState(
            status = status, title = current?.title,
            subtitle = current?.artist?.takeIf(String::isNotBlank),
            next = position?.next?.title, active = state.active,
            canStart = ui.value.onlineEnabled && !state.loading && !state.error && position?.status == HitsStatus.LIVE,
            artworkUri = current?.coverUrl, elapsedMs = position?.elapsedMs ?: 0,
            durationMs = current?.durationMs ?: 0, buffering = state.buffering,
            upcoming = upcomingPrograms,
            channelId = activeChannel?.id ?: PRISM_RADIO_DEFAULT_CHANNEL_ID,
            channelNameZhHans = activeChannel?.nameZhHans ?: "精选综合 FM",
            channelNameZhHant = activeChannel?.nameZhHant ?: "精選綜合 FM",
            channelNameEn = activeChannel?.nameEn ?: "Curated FM",
            channelTaglineZhHans = activeChannel?.taglineZhHans ?: "随北京时间变换早午晚与深夜氛围",
            channelTaglineZhHant = activeChannel?.taglineZhHant ?: "隨北京時間變換早午晚與深夜氛圍",
            channelTaglineEn = activeChannel?.taglineEn ?: "Daypart-curated vibes all day long",
            daypartKey = daypartKey,
            channels = channelUiList,
        )) }
    }

    private fun handleRadio(action: PrismAction) {
        val controller = NativeStation.controller
        when (action) {
            PrismAction.RadioOpen, PrismAction.RadioPreview, PrismAction.RadioRefresh -> {
                radioOpen = true
                if (ui.value.onlineEnabled) {
                    if (action == PrismAction.RadioRefresh) controller?.refresh()
                    else controller?.ensureSchedule()
                }
                publishRadio(NativeStation.state.value)
            }
            is PrismAction.SelectRadioChannel -> {
                radioOpen = true
                val normalized = PrismRadioCatalogEngine.forContext(applicationContext)
                    .channelOrDefault(action.channelId).id
                prefs.edit().putString("radio-channel-id", normalized).apply()
                controller?.selectChannel(normalized)
                publishRadio(NativeStation.state.value)
            }
            PrismAction.RadioStart -> {
                cancelPendingOnlinePlayback()
                if (ui.value.onlineEnabled) controller?.start()
            }
            PrismAction.RadioStop -> controller?.stop()
            PrismAction.RadioRetry -> if (ui.value.onlineEnabled) controller?.retry() else Unit
            else -> Unit
        }
    }

    private fun prefetchOnlineTracks(tracks: List<CatalogTrack>, limit: Int = 3) {
        if (!ui.value.onlineEnabled) return
        val candidates = tracks.filter {
            it.playbackUri.isNullOrBlank() && (it.provider != null || it.id.startsWith("editorial:"))
        }.take(limit)
        if (candidates.isEmpty()) return
        onlinePrefetchJob?.cancel()
        onlinePrefetchJob = lifecycleScope.launch {
            try {
                onlinePlaybackResolver.prefetch(candidates, limit)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Prefetch is best-effort; never surface errors.
            }
        }
    }

    private fun maybeRescueCurrentTrackHighResCover(track: PlaybackTrack) {
        hdCoverRescueJob?.cancel()
        hdCoverRescueJob = null
        if (!ui.value.onlineEnabled) return
        if (track.id in localTracksById || track.uri.startsWith("content:", ignoreCase = true)) return
        val catalogTrack = lookup(track.id) ?: CatalogTrack(
            id = track.id,
            title = track.title,
            artist = track.artist,
            album = track.album,
            durationMs = track.durationMs,
            artworkUri = track.artworkUri,
        )
        if (catalogTrack.playbackUri?.startsWith("content:", ignoreCase = true) == true) return
        val currentCover = catalogTrack.artworkUri
        if (!currentCover.isNullOrBlank() && !isOverseasCoverUrl(currentCover)) return
        hdCoverRescueJob = lifecycleScope.launch {
            val hdUrl = try {
                titleMetadata.resolveHighResCover(catalogTrack)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                null
            } ?: return@launch
            if (isDestroyed || !ui.value.onlineEnabled || hdUrl == currentCover) return@launch
            applyRescuedOnlineCover(catalogTrack, hdUrl)
        }
    }

    private suspend fun applyRescuedOnlineCover(track: CatalogTrack, hdUrl: String) {
        val updated = track.copy(artworkUri = hdUrl)
        if (track.id in remote) remote[track.id] = updated
        if (track.id in searchRemote) searchRemote[track.id] = updated
        val matchedSavedId = savedOnlineMatchId(track)
        if (matchedSavedId != null) {
            withContext(Dispatchers.IO) { savedOnlineTracks.updateArtwork(matchedSavedId, hdUrl) }
            savedOnlineById[matchedSavedId]?.let { existing ->
                savedOnlineById = savedOnlineById + (matchedSavedId to existing.copy(artworkUri = hdUrl))
            }
        }
        OnlineQueueCatalogRegistry.remember(updated)
        PublicArtworkSeeds.rememberTracks(listOf(updated))
        val targetIds = setOfNotNull(track.id, matchedSavedId)
        homeFeed?.let { feed ->
            fun patchSection(sec: PublicHomeSection): PublicHomeSection =
                if (sec.tracks.any { it.id in targetIds }) {
                    sec.copy(tracks = sec.tracks.map { if (it.id in targetIds) it.copy(artworkUri = hdUrl) else it })
                } else sec
            homeFeed = feed.copy(
                trending = feed.trending?.let(::patchSection),
                channels = feed.channels.map(::patchSection),
                explore = feed.explore.map(::patchSection),
            )
        }
        fun patchUiRow(row: PrismTrack): PrismTrack = if (row.id in targetIds) row.copy(artworkUri = hdUrl) else row
        fun patchFeature(f: PrismFeature): PrismFeature =
            if (f.tracks.any { it.id in targetIds }) {
                val patched = f.tracks.map(::patchUiRow)
                f.copy(
                    artworkUri = if (f.tracks.firstOrNull()?.id in targetIds) hdUrl else f.artworkUri,
                    tracks = patched,
                )
            } else f
        projectedQueue = projectedQueue.map(::patchUiRow)
        ui.update { state ->
            state.copy(
                current = state.current?.let(::patchUiRow),
                queue = state.queue.map(::patchUiRow),
                library = state.library.map(::patchUiRow),
                onlineSearch = state.onlineSearch.map(::patchUiRow),
                home = state.home.copy(
                    today = state.home.today?.let(::patchFeature),
                    recommended = state.home.recommended.map(::patchUiRow),
                    dailyAlbum = state.home.dailyAlbum?.let(::patchFeature),
                    channels = state.home.channels.map(::patchFeature),
                    explore = state.home.explore.map(::patchFeature),
                ),
            )
        }
    }

    private fun fillMissingOnlineCovers(tracks: List<CatalogTrack>, isSearch: Boolean) {
        if (!ui.value.onlineEnabled) return
        val missing = tracks.filter { it.artworkUri.isNullOrBlank() && it.title.isNotBlank() }
            .distinctBy { it.id }
            .take(10)
        if (missing.isEmpty()) return
        onlineCoverFallbackJob?.cancel()
        onlineCoverFallbackJob = lifecycleScope.launch {
            val sem = kotlinx.coroutines.sync.Semaphore(3)
            var changed = false
            kotlinx.coroutines.coroutineScope {
                missing.map { track ->
                    launch {
                        sem.acquire()
                        try {
                            if (!ui.value.onlineEnabled) return@launch
                            val cover = OnlineCoverFallback.resolve(
                                applicationContext, track.title, track.artist, track.album, track.durationMs,
                            ) ?: return@launch
                            val updated = track.copy(artworkUri = cover)
                            if (track.id in searchRemote) searchRemote[track.id] = updated
                            if (track.id in remote) remote[track.id] = updated
                            changed = true
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                        } finally {
                            sem.release()
                        }
                    }
                }.forEach { it.join() }
            }
            if (changed && !isDestroyed) {
                if (isSearch) {
                    ui.update { state ->
                        state.copy(onlineSearch = state.onlineSearch.map { row ->
                            searchRemote[row.id]?.let(::uiTrack) ?: row
                        })
                    }
                } else {
                    val feed = homeFeed
                    if (feed != null) {
                        fun refreshSection(sec: PublicHomeSection) = sec.copy(
                            tracks = sec.tracks.map { remote[it.id] ?: it },
                        )
                        val refreshedFeed = feed.copy(
                            trending = feed.trending?.let(::refreshSection),
                            channels = feed.channels.map(::refreshSection),
                            explore = feed.explore.map(::refreshSection),
                        )
                        homeFeed = refreshedFeed
                        val language = resources.configuration.locales[0]?.toLanguageTag().orEmpty().let {
                            when {
                                it.startsWith("zh-Hant") || it in setOf("zh-TW", "zh-HK", "zh-MO") -> "zh-Hant"
                                it.startsWith("zh") -> "zh-Hans"
                                else -> "en-US"
                            }
                        }
                        val rails = refreshedFeed.distinctRails(language)
                        ui.update { state ->
                            state.copy(home = state.home.copy(
                                today = refreshedFeed.trending?.let(::feature),
                                channels = rails.channels.map(::feature),
                                explore = rails.explore.map(::feature),
                                recommended = state.home.recommended.map { row -> remote[row.id]?.let(::uiTrack) ?: row },
                            ))
                        }
                    }
                }
            }
        }
    }

    private fun formatSourceCheck(result: SourceCheckResult): String = when (result.outcome) {
        "ready" -> buildString {
            append("可用 · ")
            append(result.provider)
            result.title.takeIf(String::isNotBlank)?.let { append(" · "); append(it) }
            append(" · ")
            append(result.milliseconds)
            append(" ms")
        }
        "need-track" -> "请先播放或搜索匹配平台歌曲 (${result.provider})"
        else -> "不可用 (${result.outcome}${result.httpStatus?.let { " · HTTP $it" }.orEmpty()}) · ${result.milliseconds} ms"
    }

    private fun publishMusicSources() {
        val currentQuality = musicSources.quality.code
        val items = musicSources.groups.map { group ->
            PrismMusicSourceUi(
                name = group.name,
                providers = group.providers,
                enabled = group.enabled,
                builtIn = group.builtIn,
                isLxScript = group.isLxScript,
                subscription = group.subscription,
                testStatus = sourceTestStatus[group.name],
                testing = group.name in sourceTesting,
            )
        }
        ui.update { it.copy(onlineQuality = currentQuality, musicSources = items) }
    }

    private fun publishEqualizer() {
        val cfg = equalizerStore.config.value
        ui.update { state ->
            state.copy(
                equalizer = EqualizerState(
                    enabled = cfg.enabled,
                    gains = cfg.gains,
                    builtInPresets = EqualizerDefaults.BUILT_IN_PRESETS,
                    customPresets = cfg.saved.map { p -> EqualizerPresetUi(p.name, p.gains, builtIn = false) },
                ),
            )
        }
    }

    private fun publishNetEaseProfile(profile: NetEaseAccountProfile?) {
        ui.update { state ->
            state.copy(
                netEaseAccount = if (profile != null) {
                    NetEaseAccountUiState(
                        status = NetEaseAccountStatus.Authenticated,
                        nickname = profile.nickname,
                        avatarUrl = profile.avatarUrl,
                        isVip = profile.isVip,
                    )
                } else {
                    NetEaseAccountUiState(status = NetEaseAccountStatus.SignedOut)
                },
            )
        }
    }

    private fun startNetEaseQrLogin() {
        netEaseQrJob?.cancel()
        netEaseAccountJob?.cancel()
        ui.update { state ->
            state.copy(
                netEaseAccount = NetEaseAccountUiState(
                    status = NetEaseAccountStatus.QrLoading,
                    qrStatusText = "正在获取网易云二维码…",
                ),
            )
        }
        netEaseQrJob = lifecycleScope.launch {
            try {
                val challenge = netEaseAccount.createQrChallenge()
                ui.update { state ->
                    state.copy(
                        netEaseAccount = NetEaseAccountUiState(
                            status = NetEaseAccountStatus.WaitingForScan,
                            qrUrl = challenge.qrUrl,
                            qrStatusText = "请使用网易云音乐 App 扫码登录",
                        ),
                    )
                }
                while (System.currentTimeMillis() < challenge.expiresAtMs) {
                    delay(2_000L)
                    val poll = netEaseAccount.pollQrChallenge(challenge.unikey)
                    when (poll.status) {
                        NetEaseQrPollStatus.WAITING -> {
                            ui.update { state ->
                                state.copy(
                                    netEaseAccount = state.netEaseAccount.copy(
                                        status = NetEaseAccountStatus.WaitingForScan,
                                        qrUrl = challenge.qrUrl,
                                        qrStatusText = poll.message ?: "等待网易云音乐 App 扫码",
                                        errorMessage = null,
                                    ),
                                )
                            }
                        }
                        NetEaseQrPollStatus.SCANNED -> {
                            ui.update { state ->
                                state.copy(
                                    netEaseAccount = state.netEaseAccount.copy(
                                        status = NetEaseAccountStatus.Scanned,
                                        qrUrl = challenge.qrUrl,
                                        qrStatusText = poll.message ?: "已扫码，请在手机上确认登录",
                                        errorMessage = null,
                                    ),
                                )
                            }
                        }
                        NetEaseQrPollStatus.AUTHENTICATED -> {
                            publishNetEaseProfile(poll.profile)
                            onlinePlaybackResolver.clearCache()
                            notice("网易云账号已登录：${poll.profile?.nickname.orEmpty()}")
                            return@launch
                        }
                        NetEaseQrPollStatus.EXPIRED -> {
                            ui.update { state ->
                                state.copy(
                                    netEaseAccount = NetEaseAccountUiState(
                                        status = NetEaseAccountStatus.Expired,
                                        qrStatusText = poll.message ?: "二维码已过期，请点击刷新",
                                    ),
                                )
                            }
                            return@launch
                        }
                        NetEaseQrPollStatus.FAILED -> {
                            ui.update { state ->
                                state.copy(
                                    netEaseAccount = NetEaseAccountUiState(
                                        status = NetEaseAccountStatus.Error,
                                        qrStatusText = poll.message,
                                        errorMessage = poll.message ?: "扫码登录失败，请重试。",
                                    ),
                                )
                            }
                            return@launch
                        }
                    }
                }
                ui.update { state ->
                    state.copy(
                        netEaseAccount = NetEaseAccountUiState(
                            status = NetEaseAccountStatus.Expired,
                            qrStatusText = "二维码已过期，请点击刷新",
                        ),
                    )
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                ui.update { state ->
                    state.copy(
                        netEaseAccount = NetEaseAccountUiState(
                            status = NetEaseAccountStatus.Error,
                            errorMessage = error.message ?: "获取网易云二维码失败，请检查网络后重试。",
                        ),
                    )
                }
            }
        }
    }

    private fun resolveTrackForPlayback(
        track: CatalogTrack,
        resolution: OnlinePlaybackResolution,
    ): PlaybackTrack {
        // Never overwrite CatalogTrack.playbackUri with expiring signed CDN URLs; let OnlinePlaybackResolver's
        // 5-min quality-keyed cache own stream URLs, and only backfill cover/duration metadata.
        val updatedMeta = track.copy(
            artworkUri = track.artworkUri ?: resolution.coverUrl,
            durationMs = track.durationMs.takeIf { it > 0L } ?: resolution.durationMs,
        )
        if (track.id in searchRemote) searchRemote[track.id] = updatedMeta
        if (track.id in remote || track.id !in localTracksById) remote[track.id] = updatedMeta
        OnlineQueueCatalogRegistry.remember(updatedMeta)
        OnlineMediaResolverBridge.rememberHeaders(resolution.playbackUrl, resolution.headers)
        val displayed = uiTrack(updatedMeta)
        return PlaybackTrack(
            updatedMeta.id, displayed.title, displayed.artist, displayed.album,
            resolution.playbackUrl, displayed.artworkUri, updatedMeta.durationMs,
        )
    }

    private fun cancelPendingOnlinePlayback() {
        playbackResolveJob?.cancel()
        playbackResolveJob = null
        onlineQueuePrefetchJob?.cancel()
        onlineQueuePrefetchJob = null
        if (ui.value.resolvingPlayback || ui.value.resolvingTrackId != null) {
            ui.update { it.copy(resolvingPlayback = false, resolvingTrackId = null) }
        }
    }

    private fun resolveAndPlay(
        primary: CatalogTrack,
        contextTracks: List<CatalogTrack> = listOf(primary),
        selectedIndexInContext: Int = 0,
    ) {
        val queueSeed = contextTracks.ifEmpty { listOf(primary) }
        OnlineQueueCatalogRegistry.rememberAll(queueSeed)
        val builtQueue = queueSeed.mapNotNull(::asQueuePlaybackTrack)
        val resolvedIndex = builtQueue.indexOfFirst { it.id == primary.id }
            .takeIf { it >= 0 }
            ?: selectedIndexInContext.coerceIn(0, (builtQueue.size - 1).coerceAtLeast(0))

        val direct = asPlaybackTrack(primary)
        if (direct != null) {
            cancelPendingOnlinePlayback()
            val finalQueue = if (builtQueue.isNotEmpty()) {
                builtQueue.toMutableList().apply { this[resolvedIndex] = direct }
            } else listOf(direct)
            playback.replaceQueue(finalQueue, startIndex = resolvedIndex, play = true)
            if (ui.value.onlineEnabled) prefetchUpcomingVirtualQueue(finalQueue, resolvedIndex)
            return
        }
        if (!ui.value.onlineEnabled) {
            unavailable()
            return
        }
        cancelPendingOnlinePlayback()
        ui.update { it.copy(resolvingPlayback = true, resolvingTrackId = primary.id) }
        playbackResolveJob = lifecycleScope.launch {
            try {
                val resolved = onlinePlaybackResolver.resolve(primary)
                if (resolved == null) {
                    unavailable()
                    return@launch
                }
                val firstTrack = resolveTrackForPlayback(primary, resolved)
                val finalQueue = if (builtQueue.isNotEmpty()) {
                    builtQueue.toMutableList().apply { this[resolvedIndex] = firstTrack }
                } else listOf(firstTrack)
                playback.replaceQueue(finalQueue, startIndex = resolvedIndex, play = true)
                if (ui.value.onlineEnabled) prefetchUpcomingVirtualQueue(finalQueue, resolvedIndex)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                unavailable()
            } finally {
                ui.update { state ->
                    if (state.resolvingTrackId == primary.id) {
                        state.copy(resolvingPlayback = false, resolvingTrackId = null)
                    } else state
                }
            }
        }
    }

    private fun prefetchUpcomingVirtualQueue(
        queue: List<PlaybackTrack>,
        currentIndex: Int,
        nextMediaItemIndex: Int = -1,
    ) {
        if (!ui.value.onlineEnabled || queue.isEmpty()) return
        val candidateIndices = linkedSetOf<Int>()
        if (nextMediaItemIndex in queue.indices && nextMediaItemIndex != currentIndex) {
            candidateIndices += nextMediaItemIndex
        }
        for (offset in 1..2) {
            val idx = currentIndex + offset
            if (idx in queue.indices) candidateIndices += idx
        }
        val upcomingOnline = candidateIndices.mapNotNull { idx ->
            queue.getOrNull(idx)?.takeIf {
                it.isVirtualOnline || it.uri.startsWith("https://", ignoreCase = true)
            }
        }.take(2)
        if (upcomingOnline.isEmpty()) return
        onlineQueuePrefetchJob?.cancel()
        onlineQueuePrefetchJob = lifecycleScope.launch {
            // Let the active track settle before competing for China weak-network bandwidth.
            delay(1_500L)
            upcomingOnline.forEachIndexed { index, track ->
                if (!ui.value.onlineEnabled) return@launch
                val cacheKey = OnlineMediaResolverBridge.canonicalTrackCacheKey(track.id)
                if (track.isVirtualOnline) {
                    val catalogTrack = lookup(track.id) ?: return@forEachIndexed
                    val res = try { onlinePlaybackResolver.resolve(catalogTrack) }
                    catch (cancelled: CancellationException) { throw cancelled }
                    catch (_: Exception) { null } ?: return@forEachIndexed
                    val resolvedTrack = resolveTrackForPlayback(catalogTrack, res)
                    playback.updateQueuedTrack(resolvedTrack)
                    if (index == 0 && res.playbackUrl.startsWith("https://", ignoreCase = true)) {
                        NativeAudioCache.precache(
                            context = applicationContext,
                            url = res.playbackUrl,
                            cacheKey = cacheKey,
                            headers = res.headers,
                            expectedDurationMs = resolvedTrack.durationMs,
                        )
                    }
                } else if (index == 0 && track.uri.startsWith("https://", ignoreCase = true)) {
                    NativeAudioCache.precache(
                        context = applicationContext,
                        url = track.uri,
                        cacheKey = cacheKey,
                        headers = OnlineMediaResolverBridge.headersFor(track.uri),
                        expectedDurationMs = track.durationMs,
                    )
                }
            }
        }
    }

    private fun resolveAndAddToQueue(track: CatalogTrack) {
        val queued = asQueuePlaybackTrack(track)
        if (queued == null) {
            unavailable()
            return
        }
        playback.addToQueue(queued)
        if (queued.isVirtualOnline && ui.value.onlineEnabled) {
            lifecycleScope.launch {
                val res = try { onlinePlaybackResolver.resolve(track) }
                catch (cancelled: CancellationException) { throw cancelled }
                catch (_: Exception) { null } ?: return@launch
                playback.updateQueuedTrack(resolveTrackForPlayback(track, res))
            }
        }
    }

    private fun handle(action: PrismAction) {
        when (action) {
            is PrismAction.Play -> {
                val existing = playback.state.value.queue.indexOfFirst { it.id == action.track.id }
                if (existing >= 0) {
                    cancelPendingOnlinePlayback()
                    playback.playAt(existing)
                } else {
                    val catalogTrack = lookup(action.track.id) ?: CatalogTrack(
                        action.track.id, action.track.title, action.track.artist,
                        action.track.album, action.track.durationMs, action.track.artworkUri,
                        provider = action.track.sourceLabel,
                    )
                    resolveAndPlay(catalogTrack)
                }
            }
            is PrismAction.PlayFromContext -> {
                val contextCatalog = action.orderedTrackIds.mapNotNull(::lookup)
                val selectedIdx = contextCatalog.indexOfFirst { it.id == action.selectedId }
                val selected = contextCatalog.getOrNull(selectedIdx)
                if (selected != null) {
                    resolveAndPlay(selected, contextCatalog, selectedIdx)
                } else {
                    cancelPendingOnlinePlayback()
                    playback.playFromContext(action.orderedTrackIds, action.selectedId) { id ->
                        lookup(id)?.let(::asQueuePlaybackTrack)
                    }
                }
            }
            is PrismAction.PlayAll -> {
                val resolvedList = action.tracks.mapNotNull { row ->
                    lookup(row.id) ?: row.takeIf { it.isPlayable }?.let {
                        CatalogTrack(
                            it.id, it.title, it.artist, it.album, it.durationMs,
                            it.artworkUri, provider = it.sourceLabel,
                        )
                    }
                }
                val first = resolvedList.firstOrNull()
                if (first != null) resolveAndPlay(first, resolvedList, selectedIndexInContext = 0)
                else unavailable()
            }
            is PrismAction.AddToQueue -> {
                val track = lookup(action.track.id)
                if (track != null) resolveAndAddToQueue(track) else unavailable()
            }
            is PrismAction.PlayQueueIndex -> {
                cancelPendingOnlinePlayback()
                playback.playAt(action.index)
            }
            is PrismAction.RemoveQueueIndex -> playback.removeAt(action.index)
            is PrismAction.MoveQueueEntry -> playback.move(action.from, action.to)
            is PrismAction.Seek -> playback.seekTo(action.positionMs)
            is PrismAction.Favorite -> launchSafe("收藏没有更新。") {
                if (action.track.id in localTracksById) {
                    publishCatalog(catalog.setFavorite(action.track.id, action.track.id !in snapshot.favoriteIds))
                } else {
                    val catalogTrack = lookup(action.track.id) ?: CatalogTrack(
                        id = action.track.id,
                        title = action.track.title,
                        artist = action.track.artist,
                        album = action.track.album,
                        durationMs = action.track.durationMs,
                        artworkUri = action.track.artworkUri,
                        provider = action.track.sourceLabel,
                    )
                    val matchedSavedId = withContext(Dispatchers.IO) {
                        savedOnlineTracks.ensureLoaded()
                        savedOnlineTracks.findMatchingId(catalogTrack)
                    }
                    if (matchedSavedId != null) {
                        val updated = withContext(Dispatchers.IO) {
                            savedOnlineTracks.setFavorite(matchedSavedId, matchedSavedId !in savedOnlineTracks.favoriteIds)
                        }
                        if (updated) publishCatalog(snapshot)
                    } else {
                        notice("请先添加到曲库再收藏。")
                    }
                }
            }
            is PrismAction.ToggleSaveToLibrary -> launchSafe("曲库状态未能更新。") {
                if (action.track.isLocal || action.track.id in localTracksById) {
                    notice("本地歌曲已在曲库中。")
                } else {
                    val catalogTrack = lookup(action.track.id) ?: CatalogTrack(
                        id = action.track.id,
                        title = action.track.title,
                        artist = action.track.artist,
                        album = action.track.album,
                        durationMs = action.track.durationMs,
                        artworkUri = action.track.artworkUri,
                        provider = action.track.sourceLabel,
                    )
                    val outcome = withContext(Dispatchers.IO) {
                        savedOnlineTracks.ensureLoaded()
                        val existingId = savedOnlineTracks.findMatchingId(catalogTrack)
                        if (existingId != null) {
                            if (savedOnlineTracks.remove(existingId)) "removed" else "remove_failed"
                        } else if (savedOnlineTracks.add(catalogTrack)) {
                            "added"
                        } else {
                            "add_failed"
                        }
                    }
                    when (outcome) {
                        "removed" -> { publishCatalog(snapshot); notice("已从曲库移除。") }
                        "added" -> { publishCatalog(snapshot); notice("已添加到曲库。") }
                        "remove_failed" -> notice("未能从曲库移除。")
                        else -> notice("未能添加到曲库。")
                    }
                }
            }
            is PrismAction.Search -> search(action.query)
            is PrismAction.SetLiquidGlass -> {
                prefs.edit().putBoolean("liquid-glass-enabled", action.enabled).apply()
                ui.update { it.copy(liquidGlass = action.enabled) }
            }
            is PrismAction.SetTheme -> {
                prefs.edit().putString("theme", action.mode.name).apply()
                ui.update { it.copy(themeMode = action.mode) }
                updateSystemBars(action.mode)
            }
            is PrismAction.SetLanguage -> {
                prefs.edit().putString("app-language", action.language.tag).apply()
                ui.update {
                    it.copy(
                        appLanguage = action.language,
                        outputs = outputs(action.language),
                        lyricSources = buildLyricSourcesUi(action.language),
                    )
                }
            }
            is PrismAction.CreatePlaylist -> { collections.create(action.name); publishCatalog(snapshot) }
            is PrismAction.RenamePlaylist -> { collections.rename(action.playlistId, action.name); publishCatalog(snapshot) }
            is PrismAction.DeletePlaylist -> { collections.delete(action.playlistId); publishCatalog(snapshot) }
            is PrismAction.AddToPlaylist -> {
                val track = lookup(action.track.id)
                if (track == null) notice("该歌曲暂时不可用。")
                else if (collections.append(action.playlistId, track)) publishCatalog(snapshot)
                else notice("未能保存到歌单，或歌曲已在歌单中。")
            }
            is PrismAction.MovePlaylistTrack -> {
                if (collections.move(action.playlistId, action.from, action.to)) publishCatalog(snapshot)
            }
            is PrismAction.SetPlaylistCollage -> {
                val saved = collections.playlists.firstOrNull { it.id == action.playlistId }
                if (saved != null) {
                    val tracks = ui.value.playlists.firstOrNull { it.id == saved.id }?.tracks.orEmpty().associateBy(PrismTrack::id)
                    val selected = action.trackIds.mapNotNull { id -> saved.entries.firstOrNull { it.trackId == id } }
                    val covers = selected.mapNotNull { tracks[it.trackId]?.artworkUri }
                    if (action.trackIds.isEmpty()) {
                        if (collections.setCollage(saved.id, null)) publishCatalog(snapshot)
                    } else if (action.trackIds.size != 4 || selected.size != 4 || covers.distinct().size != 4) {
                        notice("请选择四张不同的可用封面。")
                    } else if (collections.setCollage(saved.id, selected.map { it.entryId })) publishCatalog(snapshot)
                }
            }
            is PrismAction.RemoveFromPlaylist -> { collections.remove(action.playlistId, action.trackId); publishCatalog(snapshot) }
            is PrismAction.SetOutput -> runCatching { startActivity(Intent(Settings.ACTION_SOUND_SETTINGS)) }
                .onFailure { notice("媒体输出由 Android 系统管理。") }
            is PrismAction.SetLyricOffset -> activeLyricTrack?.let { id ->
                val offset = action.offsetMs.coerceIn(-120_000L, 120_000L)
                lyricsPrefs.edit().putLong("offset:$id", offset).apply()
                ui.update { it.copy(lyricOffsetMs = offset) }
            }
            PrismAction.TogglePlay -> playback.togglePlayPause()
            PrismAction.Next -> { cancelPendingOnlinePlayback(); playback.next() }
            PrismAction.Previous -> { cancelPendingOnlinePlayback(); playback.previous() }
            PrismAction.CyclePlaybackMode -> playback.cyclePlaybackMode()
            PrismAction.ToggleShuffle -> playback.setShuffle(!playback.state.value.shuffleEnabled)
            PrismAction.CycleRepeat -> playback.cycleRepeat()
            is PrismAction.EnrichVisible -> {
                enrichmentVisible = action.trackIds.distinct().take(12)
                considerEnrichment()
            }
            is PrismAction.EditTrackMetadata -> showTrackMetadataOptions(action.track)
            is PrismAction.ChooseTrackCover -> showTrackCoverOptions(action.track)
            PrismAction.ImportFiles -> chooseFiles.launch(arrayOf("audio/*"))
            PrismAction.ImportFolder -> chooseFolder.launch(null)
            PrismAction.ManageSources -> showSources()
            PrismAction.Rescan -> importMedia { catalog.rescan() }
            PrismAction.ExportLog -> launchSafe("无法保存日志。") {
                val path = diagnostics.export()
                diagnostics.record(NativeEvent.LogExported)
                notice("已保存到 下载/PrismWave/$path")
            }
            PrismAction.ChooseLyrics -> activeLyricTrack?.let {
                pickLyricFor = it
                chooseLyrics.launch(arrayOf("text/*", "application/octet-stream"))
            } ?: notice("请先打开一首歌曲。")
            PrismAction.LyricsOpened -> {
                val generation = lyricGeneration.get()
                lyricPaneGeneration = generation
                if (onlineLyricRequest?.isActive != true &&
                    ui.value.lyricAvailability == PrismLyricAvailability.Retryable) autoOnlineAttempt = null
                requestOnlineLyricsForCurrent()
            }
            PrismAction.SearchLyrics -> openOnlineLyricPicker()
            is PrismAction.SearchLyricsCustom -> searchOnlineLyricCandidates(
                title = action.title,
                artist = action.artist,
                artistOnly = action.artistOnly,
            )
            is PrismAction.SelectLyricCandidate -> applySelectedLyricCandidate(action.candidateId)
            PrismAction.RefreshHome -> refreshHome(explicitlyRetried = true)
            PrismAction.RefreshRecommendations -> {
                publishRecommendations(advance = true)
                if (homeFeed == null && ui.value.onlineEnabled) refreshHome(explicitlyRetried = true)
            }
            PrismAction.RetryPlayback -> playback.togglePlayPause()
            PrismAction.DismissNotice -> ui.update { it.copy(notice = null) }
            is PrismAction.SetOnline -> Unit // Android uses validated network; no manual opt-out toggle in UI.
            is PrismAction.SetCacheLimit -> launchSafe("无法保存缓存上限。") {
                val gb = action.gb
                if (!gb.isFinite() || gb !in 0.5..1024.0) notice("请输入 0.5 到 1024 GB。")
                else {
                    NativeAudioCache.setLimitBytes(applicationContext, (gb * BYTES_PER_GB).toLong())
                    refreshCacheState()
                    notice("在线歌曲缓存上限已保存。")
                }
            }
            PrismAction.RetryArtwork -> {
                lastHdCoverRescueTrackId = null
                OnlineCoverFallback.clearNegativeCache()
                // Cancel partially completed enrichment before applying the new source list.
                enrichmentJob?.cancel()
                enrichmentJob = null
                enrichmentFlushJob?.cancel()
                enrichmentFlushJob = null
                enrichmentInFlight.clear()
                resetPortraitBackoff()
                titleMetadata.resetProviderHealth()
                enrichmentRetry.clearAll()
                considerEnrichment()
            }
            PrismAction.ClearArtworkCache -> launchSafe("封面缓存未能完全清除。") {
                enrichmentJob?.cancel()
                enrichmentJob?.join()
                enrichmentFlushJob?.cancel()
                enrichmentFlushJob = null
                enrichmentInFlight.clear()
                artworkAuditJob?.cancel()
                artworkAuditJob?.join()
                val freed = ArtworkCache.clear(applicationContext)
                titleMetadata.clearAlbumCoverCache()
                lastHdCoverRescueTrackId = null
                resetPortraitBackoff()
                portraitWarmedCount = -1
                val missing = titleMetadata.missingArtwork(enriched.values.mapNotNull { it.cover }.distinct())
                if (dropEnrichedArtwork(missing)) {
                    persistEnrichedArtwork()
                    publishCatalog(snapshot)
                }
                artworkCheckedAt.clear()
                notice("封面缓存已释放 ${formatBytes(freed)}。")
            }
            PrismAction.ClearCache -> launchSafe("清理未完成，请重试。") {
                val result = NativeAudioCache.clearOnlineAudio(applicationContext)
                refreshCacheState()
                notice("已释放 ${formatBytes(result.freedBytes)}。"+
                    if (result.pendingActiveTracks > 0) "使用中的歌曲将在停止使用后清理。" else "")
            }
            is PrismAction.RemoveFromLibrary -> launchSafe("未能从曲库移除。") {
                if (action.track.id in localTracksById) {
                    publishCatalog(catalog.remove(action.track.id))
                } else {
                    val catalogTrack = lookup(action.track.id) ?: CatalogTrack(
                        id = action.track.id,
                        title = action.track.title,
                        artist = action.track.artist,
                        album = action.track.album,
                        durationMs = action.track.durationMs,
                        artworkUri = action.track.artworkUri,
                        provider = action.track.sourceLabel,
                    )
                    val removed = withContext(Dispatchers.IO) {
                        savedOnlineTracks.ensureLoaded()
                        val matchedId = savedOnlineTracks.findMatchingId(catalogTrack)
                        matchedId != null && savedOnlineTracks.remove(matchedId)
                    }
                    if (removed) {
                        publishCatalog(snapshot)
                        notice("已从曲库移除。")
                    } else {
                        publishCatalog(catalog.remove(action.track.id))
                    }
                }
            }
            is PrismAction.ShowTrackInfo -> showTrackInfo(action.track)
            is PrismAction.SetOnlineQuality -> {
                val pref = OnlineQualityPreference.fromCode(action.code)
                musicSources.setQuality(pref)
                onlinePlaybackResolver.clearCache()
                publishMusicSources()
                notice("在线音质已切换为 ${pref.labelZh}")
            }
            is PrismAction.ToggleMusicSource -> lifecycleScope.launch {
                withContext(Dispatchers.IO) { musicSources.toggle(action.name) }
                onlinePlaybackResolver.clearCache()
                publishMusicSources()
            }
            is PrismAction.RemoveMusicSource -> lifecycleScope.launch {
                withContext(Dispatchers.IO) { musicSources.remove(action.name) }
                sourceTestStatus.remove(action.name)
                onlinePlaybackResolver.clearCache()
                publishMusicSources()
                notice("已删除音源：${action.name}")
            }
            PrismAction.ImportMusicSource -> {
                chooseMusicSource.launch(arrayOf("*/*"))
            }
            is PrismAction.SubscribeMusicSource -> launchSafe("订阅音源失败，请检查链接和网络。") {
                val imported = musicSources.subscribe(action.url)
                onlinePlaybackResolver.clearCache()
                publishMusicSources()
                notice("已订阅音源：${imported.name}")
            }
            is PrismAction.TestMusicSource -> {
                if (action.name in sourceTesting) return
                sourceTesting.add(action.name)
                sourceTestStatus[action.name] = "正在测速…"
                publishMusicSources()
                lifecycleScope.launch {
                    try {
                        val currentTrack = activeLyricTrack?.let(::lookup)
                        val result = musicSources.check(action.name, currentTrack)
                        sourceTestStatus[action.name] = formatSourceCheck(result)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        sourceTestStatus[action.name] = "测试失败"
                    } finally {
                        sourceTesting.remove(action.name)
                        publishMusicSources()
                    }
                }
            }
            PrismAction.TestAllMusicSources -> {
                if (testAllSourcesJob?.isActive == true || !ui.value.onlineEnabled) return
                val allNames = musicSources.groups.map { it.name }
                if (allNames.isEmpty()) return
                sourceTesting.addAll(allNames)
                allNames.forEach { sourceTestStatus[it] = "测速中…" }
                ui.update { it.copy(testingAllSources = true) }
                publishMusicSources()
                testAllSourcesJob = lifecycleScope.launch {
                    try {
                        val currentTrack = activeLyricTrack?.let(::lookup)
                        val results = musicSources.checkAll(currentTrack) { name, result ->
                            lifecycleScope.launch {
                                sourceTestStatus[name] = formatSourceCheck(result)
                                sourceTesting.remove(name)
                                publishMusicSources()
                            }
                        }
                        results.forEach { (name, result) ->
                            sourceTestStatus[name] = formatSourceCheck(result)
                        }
                        val readyCount = results.values.count { it.outcome == "ready" }
                        notice("测速完成：$readyCount/${results.size} 个音源可用")
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        notice("批量测速未完成，请重试。")
                    } finally {
                        sourceTesting.clear()
                        ui.update { it.copy(testingAllSources = false) }
                        publishMusicSources()
                    }
                }
            }
            is PrismAction.SetEqualizerEnabled -> {
                equalizerPersistJob?.cancel()
                val currentGains = EqualizerPreset.clampedGains(ui.value.equalizer.gains)
                PrismEqualizerBridge.update(action.enabled, currentGains)
                ui.update { it.copy(equalizer = it.equalizer.copy(enabled = action.enabled)) }
                equalizerDirty = true
                equalizerPersistJob = lifecycleScope.launch {
                    withContext(Dispatchers.IO) {
                        equalizerPersistMutex.lock()
                        try {
                            runCatching { equalizerStore.apply(action.enabled, currentGains) }
                        } finally {
                            equalizerPersistMutex.unlock()
                        }
                    }
                    equalizerDirty = false
                }
            }
            is PrismAction.SetEqualizerGains -> {
                val clamped = EqualizerPreset.clampedGains(action.gains)
                val enabled = ui.value.equalizer.enabled
                PrismEqualizerBridge.update(enabled, clamped)
                ui.update { it.copy(equalizer = it.equalizer.copy(gains = clamped)) }
                equalizerDirty = true
                equalizerPersistJob?.cancel()
                equalizerPersistJob = lifecycleScope.launch {
                    delay(120L)
                    val targetEnabled = ui.value.equalizer.enabled
                    val targetGains = EqualizerPreset.clampedGains(ui.value.equalizer.gains)
                    withContext(Dispatchers.IO) {
                        equalizerPersistMutex.lock()
                        try {
                            runCatching { equalizerStore.apply(targetEnabled, targetGains) }
                        } finally {
                            equalizerPersistMutex.unlock()
                        }
                    }
                    equalizerDirty = false
                }
            }
            is PrismAction.SaveEqualizerPreset -> {
                equalizerPersistJob?.cancel()
                equalizerDirty = false
                val latestEnabled = ui.value.equalizer.enabled
                val presetName = action.name.trim()
                val presetGains = EqualizerPreset.clampedGains(action.gains)
                lifecycleScope.launch {
                    val result = withContext(Dispatchers.IO) {
                        equalizerPersistMutex.lock()
                        try {
                            runCatching {
                                equalizerStore.apply(latestEnabled, presetGains)
                                equalizerStore.savePreset(EqualizerPreset(presetName, presetGains))
                            }
                        } finally {
                            equalizerPersistMutex.unlock()
                        }
                    }
                    result.onSuccess {
                        publishEqualizer()
                        notice("已保存预设：$presetName")
                    }.onFailure { err ->
                        notice(err.message ?: "无法保存均衡器预设。")
                    }
                }
            }
            is PrismAction.DeleteEqualizerPreset -> {
                equalizerPersistJob?.cancel()
                equalizerDirty = false
                val latestEnabled = ui.value.equalizer.enabled
                val latestGains = EqualizerPreset.clampedGains(ui.value.equalizer.gains)
                lifecycleScope.launch {
                    withContext(Dispatchers.IO) {
                        equalizerPersistMutex.lock()
                        try {
                            runCatching { equalizerStore.apply(latestEnabled, latestGains) }
                            equalizerStore.deletePreset(action.name)
                        } finally {
                            equalizerPersistMutex.unlock()
                        }
                    }
                    publishEqualizer()
                    notice("已删除预设：${action.name}")
                }
            }
            is PrismAction.ImportEqualizerPresetCode -> {
                equalizerPersistJob?.cancel()
                equalizerDirty = false
                lifecycleScope.launch {
                    val result = withContext(Dispatchers.IO) {
                        equalizerPersistMutex.lock()
                        try {
                            runCatching { equalizerStore.importPresetCode(action.code) }
                        } finally {
                            equalizerPersistMutex.unlock()
                        }
                    }
                    result.onSuccess { (preset, _) ->
                        publishEqualizer()
                        notice("已导入并应用预设：${preset.name}")
                    }.onFailure { err ->
                        notice(err.message ?: "分享码格式无效，请确认以 PW-EQ1: 开头。")
                    }
                }
            }
            PrismAction.StartNetEaseQrLogin -> startNetEaseQrLogin()
            PrismAction.CancelNetEaseQrLogin -> {
                netEaseQrJob?.cancel()
                netEaseQrJob = null
                publishNetEaseProfile(netEaseAccount.currentProfile)
            }
            is PrismAction.LoginNetEaseCookie -> {
                netEaseQrJob?.cancel()
                netEaseAccountJob?.cancel()
                ui.update { state ->
                    state.copy(
                        netEaseAccount = state.netEaseAccount.copy(
                            submittingCookie = true,
                            errorMessage = null,
                        ),
                    )
                }
                netEaseAccountJob = lifecycleScope.launch {
                    try {
                        val profile = netEaseAccount.loginWithCookie(action.rawCookie)
                        publishNetEaseProfile(profile)
                        onlinePlaybackResolver.clearCache()
                        notice("网易云账号已登录：${profile.nickname}")
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (err: Exception) {
                        ui.update { state ->
                            state.copy(
                                netEaseAccount = state.netEaseAccount.copy(
                                    status = NetEaseAccountStatus.Error,
                                    submittingCookie = false,
                                    errorMessage = err.message ?: "Cookie 登录失败，请检查后重试。",
                                ),
                            )
                        }
                    }
                }
            }
            PrismAction.RefreshNetEaseAccount -> {
                if (netEaseAccount.currentProfile == null || netEaseAccountJob?.isActive == true) return
                ui.update { state ->
                    state.copy(netEaseAccount = state.netEaseAccount.copy(refreshing = true, errorMessage = null))
                }
                netEaseAccountJob = lifecycleScope.launch {
                    try {
                        val refreshed = netEaseAccount.refreshProfile()
                        publishNetEaseProfile(refreshed)
                        onlinePlaybackResolver.clearCache()
                        notice(if (refreshed != null) "网易云账号信息已刷新" else "登录状态已失效，请重新登录")
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        publishNetEaseProfile(netEaseAccount.currentProfile)
                        notice("刷新账号失败，已保留本地会话。")
                    }
                }
            }
            PrismAction.SignOutNetEase -> {
                netEaseQrJob?.cancel()
                netEaseQrJob = null
                netEaseAccountJob?.cancel()
                netEaseAccountJob = null
                netEaseAccount.signOut()
                onlinePlaybackResolver.clearCache()
                publishNetEaseProfile(null)
                notice("已退出网易云账号")
            }
            is PrismAction.ToggleLyricSource -> {
                lyricsPrefs.edit().putBoolean("lyric-source:${action.id}", action.enabled).apply()
                ui.update { state ->
                    state.copy(
                        lyricSources = buildLyricSourcesUi(),
                        amllEnabled = isLyricSourceEnabled(PrismLyricSourceIds.AMLL),
                        privateNetEaseEnabled = isLyricSourceEnabled(PrismLyricSourceIds.NETEASE),
                        privateUnisonEnabled = BuildConfig.PERSONAL_UNISON_LYRICS &&
                            isLyricSourceEnabled(PrismLyricSourceIds.UNISON),
                    )
                }
                restartAfterSourceChange()
            }
            PrismAction.RadioOpen, PrismAction.RadioPreview, PrismAction.RadioRefresh, PrismAction.RadioStart, PrismAction.RadioStop,
            PrismAction.RadioRetry, is PrismAction.SelectRadioChannel -> handleRadio(action)
        }
    }

    private fun showSources() = launchSafe("无法读取已授权的文件夹。") {
        val sources = catalog.sources()
        if (isFinishing || isDestroyed) return@launchSafe
        panels.show { dismiss ->
            PrismSimpleSheet(tr("音乐位置", "Music folders"), dismiss) {
                if (sources.isEmpty()) PanelDescription(tr("没有添加文件夹。单独导入的歌曲仍在曲库中。",
                    "No folders added. Individually imported songs remain in your library."))
                sources.forEach { source ->
                    OptionRow(Glyph.Folder, source.displayName,
                        if (!source.hasPermission) tr("需重新授权", "Permission required") else null) {
                        panels.show { close ->
                            PrismSimpleSheet(source.displayName, close) {
                                PanelDescription(tr("移除后不再扫描此文件夹。不会删除原文件。",
                                    "Removing this folder stops scanning it. Your files will not be deleted."))
                                OptionRow(Glyph.Folder, tr("重新选择", "Choose again")) {
                                    close()
                                    chooseFolder.launch(null)
                                }
                                PanelActions(tr("移除", "Remove"), close) {
                                    close()
                                    launchSafe("未能移除音乐位置。") {
                                        publishCatalog(catalog.removeSource(source.id))
                                    }
                                }
                            }
                        }
                    }
                }
                OptionRow(Glyph.Add, tr("添加文件夹", "Add folder")) {
                    dismiss()
                    chooseFolder.launch(null)
                }
            }
        }
    }

    private suspend fun refreshCacheState() {
        val used = NativeAudioCache.usageBytes(applicationContext)
        val cap = NativeAudioCache.limitBytes(applicationContext)
        ui.update { it.copy(cacheLimitGb = cap / BYTES_PER_GB, cacheUsageText = "已使用 ${formatBytes(used)}") }
    }

    private fun formatBytes(bytes: Long): String =
        if (bytes < 1024L * 1024L) "${(bytes.coerceAtLeast(0) + 512L) / 1024} KB"
        else String.format(java.util.Locale.getDefault(), "%.1f MB", bytes / (1024.0 * 1024.0))

    private fun showTrackInfo(track: PrismTrack) {
        val original = lookup(track.id)
        val duration = track.durationMs.takeIf { it > 0 }?.div(1000)?.let { seconds ->
            "%d:%02d".format(seconds / 60, seconds % 60)
        } ?: "未知"
        val source = if (original?.playbackUri?.startsWith("content:") == true) "已授权的本地音乐"
            else original?.provider ?: track.sourceLabel ?: "未知"
        panels.show { dismiss ->
            PrismSimpleSheet(track.title, dismiss) {
                PanelDescription(listOf(
                    tr("艺人：", "Artist: ") + track.artist.ifBlank { "—" },
                    tr("专辑：", "Album: ") + track.album.ifBlank { "—" },
                    tr("时长：", "Length: ") + duration,
                    tr("来源：", "Source: ") + source
                ).joinToString("\n"))
                if (track.isLocal && original != null) {
                    OptionRow(Glyph.Artist, tr("编辑本机资料", "Edit local details")) {
                        dismiss()
                        showTrackMetadataOptions(track)
                    }
                }
            }
        }
    }

    private fun considerEnrichment() {
        if (!lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED) ||
            !ui.value.onlineEnabled ||
            enrichmentJob?.isActive == true) return
        val currentId = playback.state.value.currentTrack?.id
        val visible = (listOfNotNull(currentId) + enrichmentVisible).distinct().mapNotNull(localTracksById::get)
        checkEnrichedArtwork(visible)
        fun eligible(track: CatalogTrack): Boolean {
            val candidate = projectMetadata(track)
            return networkTitle(candidate.title) != null && needsEnrichment(candidate)
        }
        fun due(track: CatalogTrack) = eligible(track) && enrichmentRetry.isDue(track.id)
        if (snapshot.tracks.none(::due)) return
        if (!titleMetadata.allowed()) return
        enrichmentJob = lifecycleScope.launch {
            kotlinx.coroutines.delay(80)
            try {
                kotlinx.coroutines.coroutineScope {
                    repeat(5) {
                        launch {
                            while (ui.value.onlineEnabled && titleMetadata.allowed()) {
                                val playing = playback.state.value.currentTrack?.id
                                val order = snapshot.tracks.map(CatalogTrack::id)
                                val dueIds = snapshot.tracks.asSequence().filter(::due).map(CatalogTrack::id).toSet()
                                val requestId = nextAutomaticMetadataTrack(
                                    order, playing, enrichmentVisible, dueIds, excluded = enrichmentInFlight,
                                ) ?: break
                                enrichmentInFlight.add(requestId)
                                try {
                                    enrichSingleTrack(requestId)
                                } finally {
                                    enrichmentInFlight.remove(requestId)
                                }
                            }
                        }
                    }
                }
            } finally {
                enrichmentInFlight.clear()
                if (enrichmentFlushJob?.isActive == true) {
                    enrichmentFlushJob?.cancel()
                    enrichmentFlushJob = null
                    withContext(NonCancellable) {
                        persistEnrichedArtwork()
                    }
                    if (!isDestroyed) publishCatalog(snapshot)
                }
            }
        }
    }

    private suspend fun enrichSingleTrack(requestId: String) {
        val rawTrack = localTracksById[requestId] ?: return
        val known = projectMetadata(rawTrack)
        if (networkTitle(known.title) == null || !needsEnrichment(known)) return
        val playing = playback.state.value.currentTrack?.id
        val duration = known.durationMs.takeIf { it > 0 }
            ?: playback.state.value.durationMs.takeIf { requestId == playing && it > 0 } ?: 0
        val before = enriched[requestId] ?: TrackMetadataPatch()

        // Fast path: if artist + album are already known and only cover is missing, reuse session album cover cache.
        if (usefulTag(known.artist) != null && usefulTag(known.album) != null && known.artworkUri.isNullOrBlank()) {
            val cachedAlbumCover = titleMetadata.cachedAlbumCover(known.artist, known.album)
            if (cachedAlbumCover != null) {
                val latest = localTracksById[requestId]?.let(::projectMetadata) ?: return
                if (latest.title == known.title && latest.artist == known.artist && latest.album == known.album &&
                    latest.artworkUri.isNullOrBlank() && titleMetadata.allowed() && ui.value.onlineEnabled) {
                    val after = before.copy(cover = cachedAlbumCover)
                    enrichmentRetry.clear(requestId)
                    if (after != before) {
                        enriched = (enriched.toMutableMap().apply { remove(requestId); put(requestId, after) }).entries
                            .toList().takeLast(4096).associate { it.toPair() }
                        persistEnrichedArtwork()
                        publishCatalog(snapshot)
                    }
                    return
                }
            }
        }

        val response = titleMetadata.lookup(
            known.title, known.artist, known.album, durationMs = duration, needCover = known.artworkUri.isNullOrBlank(),
        )
        val now = localTracksById[requestId]?.let(::projectMetadata)
        if (now != null && (now.title != known.title || now.artist != known.artist || now.album != known.album)) {
            // A manual correction or a re-import won the race. Search the new identity, not the old one.
            return
        }
        val best = bestAutomaticMatch(known.title, known.artist, known.album, duration, response.rows)
        val candidates = if (best == null) emptyList() else {
            val allSameArtist = matchingTracks(known.title, known.artist, known.album, duration, response.rows)
                .filter { sameArtistEntity(it.artist, best.artist) }
            val targetAlbum = (usefulTag(known.album) ?: usefulTag(best.album))
                ?.let(::stripTitleBracketsAndSuffixes)?.let(::normalizeTrackTag)
            val sameAlbum = allSameArtist.filter {
                targetAlbum != null &&
                    usefulTag(it.album)?.let(::stripTitleBracketsAndSuffixes)?.let(::normalizeTrackTag) == targetAlbum
            }
            (listOf(best) + sameAlbum + allSameArtist).distinctBy { it.source to it.id }
        }
        val hasCoverSource = safeCoverCandidates(candidates).isNotEmpty()
        val coverResult = if (now != null && known.artworkUri.isNullOrBlank() && hasCoverSource)
            titleMetadata.cover(candidates) else null
        val cover = coverResult?.uri
        if (dropEnrichedArtwork(titleMetadata.takeEvictedArtwork())) {
            persistEnrichedArtwork()
            publishCatalog(snapshot)
        }
        val latest = localTracksById[requestId]?.let(::projectMetadata)
        if (latest == null || latest.title != known.title || latest.artist != known.artist || latest.album != known.album ||
            !titleMetadata.allowed() || !ui.value.onlineEnabled) return
        val after = TrackMetadataPatch(
            before.artist ?: best?.artist?.let(::usefulTag)?.takeIf { usefulTag(latest.artist) == null },
            before.album ?: best?.album?.let(::usefulTag)?.takeIf { usefulTag(latest.album) == null },
            cover?.takeIf { latest.artworkUri.isNullOrBlank() } ?: before.cover,
        )
        if (cover != null) {
            titleMetadata.rememberAlbumCover(
                after.artist ?: latest.artist,
                after.album ?: latest.album,
                cover,
            )
        }
        val projectedAfter = latest.copy(
            artist = usefulTag(latest.artist) ?: after.artist ?: latest.artist,
            album = usefulTag(latest.album) ?: after.album ?: latest.album,
            artworkUri = latest.artworkUri ?: after.cover,
        )
        val stillMissingAnything = needsEnrichment(projectedAfter)
        if (!stillMissingAnything) {
            enrichmentRetry.clear(requestId)
        } else {
            val retryableFailure = response.retryableFailure || coverResult?.retryableFailure == true
            val failures = buildList {
                add(MetadataFailureSignal(response.failure, response.status))
                coverResult?.let { add(MetadataFailureSignal(it.failure, it.status)) }
            }
            val decision = metadataEnrichmentDecision(
                failures,
                retryableFailure,
                hasAutomaticMatch = best != null,
                missingArtworkWithoutCandidate = projectedAfter.artworkUri.isNullOrBlank() && !hasCoverSource,
            )
            val retryAfterMillis = listOfNotNull(response.retryAfterMillis, coverResult?.retryAfterMillis).maxOrNull()
            when (decision.disposition) {
                MetadataEnrichmentDisposition.TRANSIENT_RETRY -> enrichmentRetry.scheduleRetry(
                    requestId,
                    retryAfterMillis,
                    decision.retryCause ?: decision.failure,
                    hasRetryableFailure = true,
                )
                MetadataEnrichmentDisposition.PERMANENT -> enrichmentRetry.deferPermanently(requestId)
                MetadataEnrichmentDisposition.NO_MATCH_COOLDOWN -> enrichmentRetry.deferWithoutRetry(requestId)
                MetadataEnrichmentDisposition.CLEAR -> enrichmentRetry.clear(requestId)
            }
        }
        if (after != before) {
            enriched = (enriched.toMutableMap().apply { remove(requestId); put(requestId, after) }).entries
                .toList().takeLast(4096).associate { it.toPair() }
            val isPriorityTrack = requestId == playback.state.value.currentTrack?.id || requestId in enrichmentVisible
            if (requestId == activeLyricTrack && !selectedLocalLyrics &&
                ui.value.lyrics.none { it.words.isNotEmpty() }
            ) {
                autoOnlineAttempt = null
                resolvedOnlineLyricKey = null
            }
            if (isPriorityTrack) {
                enrichmentFlushJob?.cancel()
                enrichmentFlushJob = null
                persistEnrichedArtwork()
                publishCatalog(snapshot)
            } else {
                scheduleBackgroundEnrichmentFlush()
            }
        }
    }

    private fun scheduleBackgroundEnrichmentFlush() {
        if (enrichmentFlushJob?.isActive == true) return
        enrichmentFlushJob = lifecycleScope.launch {
            delay(320)
            enrichmentFlushJob = null
            persistEnrichedArtwork()
            publishCatalog(snapshot)
        }
    }
    private fun checkEnrichedArtwork(visible: List<CatalogTrack>) {
        if (artworkAuditJob?.isActive == true) return
        val now = android.os.SystemClock.elapsedRealtime()
        val candidates = visible.mapNotNull { enriched[it.id]?.cover }.distinct()
            .filter { now - (artworkCheckedAt[it] ?: -120_000L) >= 30_000L }
        if (candidates.isEmpty()) return
        candidates.forEach { uri ->
            if (artworkCheckedAt.size >= 108) artworkCheckedAt.remove(artworkCheckedAt.keys.first())
            artworkCheckedAt[uri] = now
        }
        artworkAuditJob = lifecycleScope.launch {
            val missing = titleMetadata.missingArtwork(candidates)
            val changed = dropEnrichedArtwork(missing)
            if (changed) {
                persistEnrichedArtwork()
                publishCatalog(snapshot)
                considerEnrichment()
            }
        }
    }
    private suspend fun persistEnrichedArtwork() {
        try { titleMetadata.write(enriched) }
        catch (cancelled: CancellationException) { throw cancelled }
        catch (_: Exception) { /* A full or unavailable cache must not interrupt playback. */ }
    }
    private fun dropEnrichedArtwork(missing: Set<String>): Boolean {
        if (missing.isEmpty() || enriched.values.none { it.cover in missing }) return false
        enriched = enriched.mapValues { (id, row) ->
            if (row.cover in missing) { enrichmentRetry.clear(id); row.copy(cover = null) } else row
        }
        return true
    }

    private fun needsEnrichment(row: CatalogTrack) =
        usefulTag(row.artist) == null || usefulTag(row.album) == null || row.artworkUri.isNullOrBlank()

    private fun showTrackMetadataOptions(shown: PrismTrack) {
        val track = lookup(shown.id)?.takeIf { it.id in localTracksById } ?: return notice("目前仅能编辑本机曲目。")
        val projected = projectMetadata(track)
        fun edit(artist: Boolean) {
            val field = if (artist) usefulTag(projected.artist) else usefulTag(projected.album)
            panels.show { dismiss ->
                PrismTextEditor(
                    if (artist) tr("更改艺人", "Edit artist") else tr("更改专辑", "Edit album"),
                    if (artist) tr("艺人", "Artist") else tr("专辑", "Album"),
                    field.orEmpty(), 255, dismiss
                ) { value ->
                    dismiss()
                    launchSafe("请填写有效名称。") {
                        if (track.id !in localTracksById) return@launchSafe
                        metadata = withContext(Dispatchers.IO) {
                            if (artist) metadataStore.renameArtist(listOf(track.id), value)
                            else metadataStore.renameAlbum(listOf(track.id), value)
                            metadataStore.snapshot()
                        }
                        // New identity: invalidate automated suggestions, never edit file tags.
                        enriched = enriched - track.id
                        titleMetadata.write(enriched)
                        enrichmentRetry.clear(track.id)
                        publishCatalog(snapshot)
                        considerEnrichment()
                    }
                }
            }
        }
        panels.show { dismiss ->
            PrismSimpleSheet(tr("编辑本机资料", "Edit local details"), dismiss) {
                PanelDescription(shown.title)
                OptionRow(Glyph.Artist, tr("更改艺人", "Edit artist"), usefulTag(projected.artist)) { edit(true) }
                OptionRow(Glyph.Album, tr("更改专辑", "Edit album"), usefulTag(projected.album)) { edit(false) }
                OptionRow(Glyph.Music, tr("更换封面", "Change cover")) {
                    dismiss()
                    showTrackCoverOptions(shown)
                }
                OptionRow(Glyph.Trash, tr("清除这首歌的本机修改", "Clear local edits")) {
                    panels.confirm(lyricText("清除本机修改？", "Clear local edits?"),
                        lyricText("将重置这首歌的艺人、专辑和封面，不会删除原始音乐。",
                            "Resets the artist, album and cover for this song. Your music file stays intact."),
                        lyricText("清除", "Clear")) {
                        launchSafe("未能清除本机修改。") {
                            metadata = withContext(Dispatchers.IO) {
                                metadataStore.clear(listOf(track.id))
                                metadataStore.snapshot()
                            }
                            enriched = enriched - track.id
                            titleMetadata.write(enriched)
                            enrichmentRetry.clear(track.id)
                            publishCatalog(snapshot)
                            considerEnrichment()
                        }
                    }
                }
            }
        }
    }

    private fun showTrackCoverOptions(shown: PrismTrack) {
        val track = lookup(shown.id)?.takeIf { it.id in localTracksById } ?: return notice("目前仅能更换本机曲目封面。")
        panels.show { dismiss ->
            val online = ui.collectAsStateWithLifecycle().value.onlineEnabled
            PrismSimpleSheet(tr("更换封面", "Change cover"), dismiss) {
                PanelDescription(shown.title)
                OptionRow(Glyph.Folder, tr("从手机选图", "Choose from phone")) {
                    dismiss()
                    pendingCoverTrack = track.id
                    chooseCover.launch(arrayOf("image/*"))
                }
                OptionRow(Glyph.Search, tr("在线找封面", "Find artwork online"),
                    subtitle = when {
                        !online -> tr("联网后可用", "Connect to the internet to search")
                        else -> null
                    }, enabled = online) {
                    dismiss()
                    showOnlineCovers(track)
                }
            }
        }
    }

    private fun showOnlineCovers(track: CatalogTrack) {
        if (track.id !in localTracksById) return notice("这首歌已不在曲库中。")
        panels.show { dismiss ->
            PrismOnlineCovers(track.title, dismiss, fetch = { publish ->
                loadCoverPreviews(track, publish)
            }) { selected ->
                launchSafe("没有取得这张封面，可试另一项。") {
                    if (track.id !in localTracksById) return@launchSafe
                    metadata = withContext(Dispatchers.IO) {
                        val image = java.io.File(selected.path)
                        if (image.length() !in 10L..4_194_304L) throw java.io.IOException("封面已经过期")
                        metadataStore.replaceCover(listOf(track.id), image.readBytes())
                        metadataStore.snapshot()
                    }
                    // Also backfill blank artist/album from the chosen online cover candidate and re-trigger lyrics.
                    val latest = localTracksById[track.id]?.let(::projectMetadata)
                    if (latest != null) {
                        val prevPatch = enriched[track.id] ?: TrackMetadataPatch()
                        val filledArtist = prevPatch.artist ?: usefulTag(selected.artistName)?.takeIf { usefulTag(latest.artist) == null }
                        val filledAlbum = prevPatch.album ?: usefulTag(selected.albumName)?.takeIf { usefulTag(latest.album) == null }
                        val nextPatch = prevPatch.copy(artist = filledArtist, album = filledAlbum)
                        if (nextPatch != prevPatch) {
                            enriched = (enriched.toMutableMap().apply { remove(track.id); put(track.id, nextPatch) })
                                .entries.toList().takeLast(4096).associate { it.toPair() }
                            persistEnrichedArtwork()
                        }
                    }
                    enrichmentRetry.clear(track.id)
                    if (track.id == activeLyricTrack && !selectedLocalLyrics) {
                        autoOnlineAttempt = null
                        resolvedOnlineLyricKey = null
                    }
                    publishCatalog(snapshot)
                    considerEnrichment()
                }
            }
        }
    }

    private suspend fun loadCoverPreviews(track: CatalogTrack, publish: (CoverPreview) -> Unit): Boolean {
        fun canQuery() = titleMetadata.allowed() && ui.value.onlineEnabled && track.id in localTracksById &&
            lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)
        if (!canQuery()) return false
        val row = projectMetadata(track)
        val lookup = titleMetadata.lookup(row.title, row.artist, row.album, durationMs = row.durationMs, needCover = true)
        val candidates = matchingTracks(row.title, row.artist, row.album, row.durationMs, lookup.rows)
            .filter { coverUrls(it).isNotEmpty() }.distinctBy { Triple(it.source, it.artist, it.album) }.take(8)
        val shown = mutableSetOf<String>()
        for (hit in candidates) {
            if (shown.size >= 4) break
            if (!canQuery()) return false
            val coverResult = try { titleMetadata.cover(listOf(hit)) }
                catch (cancel: CancellationException) { throw cancel }
                catch (_: Exception) { null } ?: continue
            val found = coverResult.uri ?: continue
            val path = Uri.parse(found).path ?: continue
            if (path in shown) continue
            val bitmap = withContext(Dispatchers.IO) {
                val options = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
                android.graphics.BitmapFactory.decodeFile(path, options)
                if (options.outWidth !in 1..8192 || options.outHeight !in 1..8192) return@withContext null
                options.inJustDecodeBounds = false
                options.inSampleSize = 1
                while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize > 480) options.inSampleSize *= 2
                android.graphics.BitmapFactory.decodeFile(path, options)
            } ?: continue
            if (!canQuery()) {
                bitmap.recycle()
                return false
            }
            shown.add(path)
            publish(CoverPreview(hit.album.ifBlank { hit.title }, "${hit.artist} · ${hit.source}", path, bitmap, hit.artist, hit.album))
        }
        return lookup.providerAvailable && (candidates.isEmpty() || shown.isNotEmpty())
    }

    private fun outputs(language: PrismAppLanguage = ui.value.appLanguage): List<PrismOutput> {
        val system = PrismOutput("system", lyricText("系统声音设置", "System sound settings", language))
        val devices = runCatching { audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS) }
            .getOrDefault(emptyArray())
        return listOf(system) + devices.mapNotNull { device ->
            val label = when {
                device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> lyricText("手机扬声器", "Phone speaker", language)
                device.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES || device.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ->
                    lyricText("有线耳机", "Wired headphones", language)
                device.type == AudioDeviceInfo.TYPE_USB_DEVICE || device.type == AudioDeviceInfo.TYPE_USB_HEADSET ->
                    lyricText("USB 音频", "USB audio", language)
                device.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                    (Build.VERSION.SDK_INT >= 31 && (device.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                        device.type == AudioDeviceInfo.TYPE_BLE_SPEAKER)) -> lyricText("蓝牙音频", "Bluetooth audio", language)
                else -> null
            }
            label?.let { PrismOutput("device:${device.id}", it) }
        }.distinctBy(PrismOutput::label)
    }

    private fun unavailable() {
        diagnostics.record(NativeEvent.MediaUnavailable)
        notice("这条内容未返回可用音源；可选择其他歌曲。")
    }

    private fun readLyricFile(uri: Uri): LocalLyricText {
        val input = contentResolver.openInputStream(uri) ?: return LocalLyricText()
        return input.use {
            val bytes = ByteArrayOutputStream()
            val buffer = ByteArray(4096)
            while (true) {
                val count = it.read(buffer)
                if (count < 0) break
                if (bytes.size() + count > 512 * 1024) return LocalLyricText()
                bytes.write(buffer, 0, count)
            }
            decodeLocalLyricText(bytes.toByteArray())
        }
    }

    private fun isLyricSourceEnabled(id: String): Boolean =
        lyricsPrefs.getBoolean("lyric-source:$id", true)

    private fun buildLyricSourcesUi(language: PrismAppLanguage = ui.value.appLanguage): List<PrismLyricSourceUi> = buildList {
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.AMLL,
            name = lyricText("AMLL 逐字歌词", "AMLL Word-Synced", language),
            subtitle = lyricText("社区 TTML 逐字歌词库 (API + 静态镜像)", "Community TTML word-synced hub (API + static mirror)", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.AMLL),
            available = true,
        ))
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.LUNABEAT,
            name = "LunaBeat TTML",
            subtitle = lyricText("开源社区 TTML 逐字歌词索引", "Open community TTML word-synced index", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.LUNABEAT),
            available = true,
        ))
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.ZENNMN,
            name = "Zennmn AM-Lyrics",
            subtitle = lyricText("多节点镜像 TTML 逐字歌词库", "Multi-mirror TTML word-synced hub", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.ZENNMN),
            available = true,
        ))
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.NETEASE,
            name = lyricText("网易云音乐", "NetEase Cloud Music", language),
            subtitle = lyricText("YRC 逐字歌词与中文翻译", "YRC word timing & Chinese translations", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.NETEASE),
            available = true,
        ))
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.QQ,
            name = lyricText("QQ 音乐 LRC", "QQ Music LRC", language),
            subtitle = lyricText("公开 LRC 歌词与中文翻译", "Public LRC lyrics & Chinese translations", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.QQ),
            available = true,
        ))
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.KUGOU,
            name = lyricText("酷狗 LRC", "Kugou LRC", language),
            subtitle = lyricText("公开 LRC 歌词回退源", "Public LRC fallback source", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.KUGOU),
            available = true,
        ))
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.LRCLIB,
            name = "LRCLIB",
            subtitle = lyricText("国际公开同步歌词库", "International open synced lyrics database", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.LRCLIB),
            available = true,
        ))
        add(PrismLyricSourceUi(
            id = PrismLyricSourceIds.GDSTUDIO,
            name = "GDStudio",
            subtitle = lyricText("备用公开歌词接口（仅回退）", "Backup public lyrics API (fallback only)", language),
            enabled = isLyricSourceEnabled(PrismLyricSourceIds.GDSTUDIO),
            available = true,
        ))
        if (BuildConfig.PERSONAL_UNISON_LYRICS) {
            add(PrismLyricSourceUi(
                id = PrismLyricSourceIds.UNISON,
                name = "Unison",
                subtitle = lyricText("个人同步歌词扩展源", "Personal synced lyrics extension", language),
                enabled = isLyricSourceEnabled(PrismLyricSourceIds.UNISON),
                available = true,
            ))
        }
    }

    private fun persistLyrics(id: String, lyric: LocalLyricText) {
        val json = JSONArray()
        lyric.lines.forEach { line ->
            val row = JSONObject().put("ms", line.startMs).put("text", line.text)
            if (!line.translation.isNullOrBlank()) row.put("translation", line.translation)
            if (line.hasWordTiming) {
                val words = JSONArray()
                line.words.forEach { part ->
                    words.put(JSONArray().put(part.startMs).put(part.endMs).put(part.text))
                }
                row.put("words", words)
            }
            json.put(row)
        }
        val plain = JSONArray()
        lyric.plainLines.forEach { plain.put(it) }
        lyricsPrefs.edit().putString("lines:$id", json.toString())
            .putString("plain:$id", plain.toString()).apply()
    }

    private fun TimedLyric.toUiLyric() = PrismLyric(
        atMs = startMs,
        text = text,
        translation = translation,
        words = if (hasWordTiming) words.map { PrismLyricWord(it.startMs, it.endMs, it.text) } else emptyList(),
    )

    private fun showLocalFallback(): Boolean {
        val local = localLyricFallback ?: return false
        if (ui.value.lyrics.isEmpty() && ui.value.plainLyrics.isEmpty()) {
            ui.update { it.copy(lyrics = local.lines.map { line -> line.toUiLyric() },
                plainLyrics = local.plainLines, lyricAvailability = PrismLyricAvailability.Idle,
                onlineLyricsLoading = false, lyricCredit = null) }
        }
        return true
    }

    private fun applyLyrics(id: String?, paneOpen: Boolean = false) {
        localLyricRequest?.cancel()
        onlineLyricRequest?.cancel()
        onlineLyricRequest = null
        customLyricSearchJob?.cancel()
        customLyricSearchJob = null
        lyricCandidateApplyJob?.cancel()
        lyricCandidateApplyJob = null
        customLyricSearchTrackId = null
        activeLyricCandidates = emptyList()
        localLyricsSettled = null
        explicitOnlineAttempt = null
        autoOnlineAttempt = null
        previewLyricKey = null
        resolvedOnlineLyricKey = null
        selectedLocalLyrics = false
        localLyricFallback = null
        localLyricsUncertain = false
        val generation = lyricGeneration.incrementAndGet()
        lyricPaneGeneration = generation.takeIf { paneOpen }
        val lines = id?.let { value -> runCatching {
            val json = JSONArray(lyricsPrefs.getString("lines:$value", "[]"))
            (0 until json.length()).mapNotNull { i ->
                val row = json.getJSONObject(i)
                val text = row.getString("text")
                val words = row.optJSONArray("words")
                val parts = if (words == null || words.length() > 1024) emptyList()
                    else (0 until words.length()).mapNotNull tokenLoop@ { index ->
                        val token = words.optJSONArray(index) ?: return@tokenLoop null
                        TimedLyricWord(token.optLong(0, -1L), token.optLong(1, -1L), token.optNonNullString(2))
                    }
                val translation = row.optNonNullString("translation").takeIf(String::isNotBlank)
                if (text.isBlank()) null else TimedLyric(row.getLong("ms"), text, parts, translation).toUiLyric()
            }
        }.getOrNull() }.orEmpty()
        val plain = id?.let { value -> runCatching {
            val json = JSONArray(lyricsPrefs.getString("plain:$value", "[]"))
            List(minOf(json.length(), 2000)) { json.optNonNullString(it) }.filter { it.isNotBlank() }
        }.getOrNull() }.orEmpty()
        ui.update {
            it.copy(lyrics = lines, plainLyrics = plain, lyricCredit = null,
                lyricOffsetMs = id?.let { value -> lyricsPrefs.getLong("offset:$value", 0) } ?: 0,
                onlineLyricsLoading = false,
                lyricCandidates = emptyList(),
                lyricCandidatesLoading = false,
                lyricCandidatesError = null,
                lyricAvailability = if (id == null || lines.isNotEmpty() || plain.isNotEmpty())
                    PrismLyricAvailability.Idle else PrismLyricAvailability.CheckingLocal)
        }
        if (id == null) return
        if (lines.isNotEmpty() || plain.isNotEmpty()) {
            selectedLocalLyrics = true
            localLyricsSettled = generation
            return
        }
        val uri = localTracksById[id]?.playbackUri
            ?: playback.state.value.currentTrack?.takeIf { it.id == id }?.uri
        if (uri?.startsWith("content://") != true) {
            localLyricsSettled = generation
            requestOnlineLyricsForCurrent()
            return
        }
        localLyricRequest = lifecycleScope.launch {
            val isCurrent = { lyricGeneration.get() == generation && activeLyricTrack == id }
            // Both readers already dispatch blocking work to IO. Do not send a
            // request until we have ruled out an actual local word timeline.
            val embeddedRead = async { embeddedLyrics.load(uri, isCurrent) }
            val sidecar = localSidecar.load(uri, catalog.lyricTreeLocation(id), isCurrent)
            if (!isCurrent()) return@launch
            val sidecarFound = sidecar as? SidecarLyricsResult.Found
            val embedded = if (sidecarFound?.lines?.hasWordTiming == true) {
                embeddedRead.cancel()
                null
            } else embeddedRead.await()
            if (!isCurrent()) return@launch
            val embeddedFound = embedded as? SidecarLyricsResult.Found
            val found = listOfNotNull(sidecarFound, embeddedFound)
                .maxByOrNull { LocalLyricText(it.lines, it.plainLines).quality }
            if (found != null) {
                if (found.lines.hasWordTiming) {
                    selectedLocalLyrics = true
                    ui.update { it.copy(lyrics = found.lines.map { line -> line.toUiLyric() },
                        plainLyrics = found.plainLines, lyricAvailability = PrismLyricAvailability.Idle, lyricCredit = null) }
                } else localLyricFallback = OnlineLyricResult.Found(found.lines, found.plainLines)
            } else {
                localLyricsUncertain = listOfNotNull(embedded as? SidecarLyricsResult.Unavailable,
                    sidecar as? SidecarLyricsResult.Unavailable).any {
                    it.reason in setOf(SidecarFailure.IO, SidecarFailure.PERMISSION_LOST, SidecarFailure.LIMIT,
                        SidecarFailure.INVALID)
                }
            }
            localLyricsSettled = generation
            requestOnlineLyricsForCurrent()
        }
    }

    private fun lyricText(
        zh: String,
        en: String,
        language: PrismAppLanguage = ui.value.appLanguage,
    ): String {
        val systemLocale = resources.configuration.locales[0] ?: java.util.Locale.getDefault()
        val resolved = PrismLocalization.resolveLanguage(language, systemLocale)
        return PrismLocalization.translate(zh, en, resolved)
    }

    private fun openOnlineLyricPicker() {
        val id = activeLyricTrack ?: return notice(lyricText("请先打开一首歌曲。", "Open a song first."))
        if (!ui.value.onlineEnabled) {
            return notice(lyricText("当前处于离线状态，联网后可搜索在线歌词。", "You're offline. Connect to search online lyrics."))
        }
        val current = ui.value.current?.takeIf { it.id == id }
        val track = lookup(id)
        val initialTitle = current?.title ?: track?.title.orEmpty()
        val initialArtist = current?.artist ?: track?.artist?.let(::usefulTag).orEmpty()
        customLyricSearchTrackId = id
        panels.show { dismiss ->
            val liveState = ui.collectAsStateWithLifecycle().value
            PrismOnlineLyricPicker(
                initialTitle = initialTitle,
                initialArtist = initialArtist,
                candidates = liveState.lyricCandidates,
                loading = liveState.lyricCandidatesLoading,
                error = liveState.lyricCandidatesError,
                onSearch = { title, artist, artistOnly ->
                    handle(PrismAction.SearchLyricsCustom(title = title, artist = artist, artistOnly = artistOnly))
                },
                onSelect = { candidate ->
                    handle(PrismAction.SelectLyricCandidate(candidate.id))
                },
                dismiss = {
                    customLyricSearchJob?.cancel()
                    customLyricSearchJob = null
                    ui.update { it.copy(lyricCandidatesLoading = false) }
                    dismiss()
                },
            )
        }
        searchOnlineLyricCandidates(title = initialTitle, artist = initialArtist, artistOnly = false)
    }

    private fun searchOnlineLyricCandidates(title: String, artist: String, artistOnly: Boolean) {
        val id = activeLyricTrack ?: return notice(lyricText("请先打开一首歌曲。", "Open a song first."))
        if (!ui.value.onlineEnabled) {
            ui.update {
                it.copy(
                    lyricCandidatesLoading = false,
                    lyricCandidatesError = lyricText("当前处于离线状态，联网后可搜索在线歌词。", "You're offline. Connect to search online lyrics."),
                )
            }
            return
        }
        val effectiveArtistOnly = artistOnly || (title.isBlank() && artist.isNotBlank())
        val trimmedTitle = if (effectiveArtistOnly) "" else title.trim()
        val trimmedArtist = artist.trim()
        if (trimmedTitle.isEmpty() && trimmedArtist.isEmpty()) {
            ui.update {
                it.copy(
                    lyricCandidates = emptyList(),
                    lyricCandidatesLoading = false,
                    lyricCandidatesError = lyricText("请输入歌名或艺人名称。", "Enter a track title or artist name."),
                )
            }
            return
        }
        customLyricSearchJob?.cancel()
        customLyricSearchTrackId = id
        activeLyricCandidates = emptyList()
        ui.update {
            it.copy(
                lyricCandidates = emptyList(),
                lyricCandidatesLoading = true,
                lyricCandidatesError = null,
            )
        }
        val netEase = if (isLyricSourceEnabled(PrismLyricSourceIds.NETEASE)) DesktopNetEaseLyrics.shared else null
        val qq = if (isLyricSourceEnabled(PrismLyricSourceIds.QQ)) PublicQqLrcLyrics.shared else null
        val kugou = if (isLyricSourceEnabled(PrismLyricSourceIds.KUGOU)) PublicKugouLrcLyrics.shared else null
        val lrclib = if (isLyricSourceEnabled(PrismLyricSourceIds.LRCLIB)) OfficialOnlineLyrics.shared else null
        val generation = lyricGeneration.get()
        customLyricSearchJob = lifecycleScope.launch {
            val found = try {
                withContext(Dispatchers.Default) {
                    OnlineLyricSources.searchCustomCandidates(
                        title = trimmedTitle,
                        artist = trimmedArtist,
                        artistOnly = effectiveArtistOnly,
                        netEase = netEase,
                        qqPublicLrc = qq,
                        kugouPublicLrc = kugou,
                        lrclib = lrclib,
                    )
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                emptyList()
            }
            if (activeLyricTrack != id || lyricGeneration.get() != generation) return@launch
            activeLyricCandidates = found
            val projected = found.map { cand ->
                PrismLyricCandidateUi(
                    id = cand.id,
                    title = cand.title,
                    artist = cand.artist,
                    album = cand.album,
                    source = cand.source,
                    durationMs = cand.durationMs,
                    hasWordTiming = cand.hasWordTiming,
                    synced = cand.synced,
                    previewLine = cand.previewLine,
                )
            }
            ui.update {
                it.copy(
                    lyricCandidates = projected,
                    lyricCandidatesLoading = false,
                    lyricCandidatesError = null,
                )
            }
        }
    }

    private fun applySelectedLyricCandidate(candidateId: String) {
        val id = activeLyricTrack ?: return
        if (customLyricSearchTrackId != null && customLyricSearchTrackId != id) return
        val candidate = activeLyricCandidates.firstOrNull { it.id == candidateId } ?: return
        val generation = lyricGeneration.get()
        val previousAvailability = ui.value.lyricAvailability
        lyricCandidateApplyJob?.cancel()
        onlineLyricRequest?.cancel()
        onlineLyricRequest = null
        ui.update { it.copy(onlineLyricsLoading = true, lyricAvailability = PrismLyricAvailability.Searching) }
        fun restoreAvailability(issue: OnlineLyricIssue? = null): PrismLyricAvailability {
            val snapshotState = ui.value
            if (snapshotState.lyrics.isNotEmpty() || snapshotState.plainLyrics.isNotEmpty()) {
                return PrismLyricAvailability.Idle
            }
            if (issue != null) {
                return when {
                    issue == OnlineLyricIssue.ACCESS_DENIED -> PrismLyricAvailability.PermissionDenied
                    issue == OnlineLyricIssue.THROTTLED -> PrismLyricAvailability.RateLimited
                    issue == OnlineLyricIssue.INVALID_RESPONSE -> PrismLyricAvailability.ParseFailure
                    issue == OnlineLyricIssue.AMBIGUOUS || issue == OnlineLyricIssue.MISMATCH ->
                        PrismLyricAvailability.Ambiguous
                    issue.definitive && !localLyricsUncertain -> PrismLyricAvailability.NotFound
                    else -> PrismLyricAvailability.Retryable
                }
            }
            return if (previousAvailability == PrismLyricAvailability.Searching) {
                PrismLyricAvailability.NotFound
            } else {
                previousAvailability
            }
        }
        lyricCandidateApplyJob = lifecycleScope.launch {
            val resolved: OnlineLyricResult = if (candidate.lines.isNotEmpty() || candidate.plainLines.isNotEmpty()) {
                OnlineLyricResult.Found(candidate.lines, candidate.plainLines, candidate.credit)
            } else {
                val fetcher = candidate.fetchLyrics
                if (fetcher == null) {
                    OnlineLyricResult.Unavailable(OnlineLyricIssue.NOT_FOUND)
                } else {
                    try {
                        withContext(Dispatchers.Default) { fetcher() }
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        OnlineLyricResult.Unavailable(OnlineLyricIssue.NETWORK)
                    }
                }
            }
            if (activeLyricTrack != id || lyricGeneration.get() != generation) return@launch
            when (resolved) {
                is OnlineLyricResult.Found -> {
                    if (resolved.lines.isEmpty() && resolved.plainLines.isEmpty()) {
                        ui.update {
                            it.copy(
                                onlineLyricsLoading = false,
                                lyricAvailability = restoreAvailability(OnlineLyricIssue.NOT_FOUND),
                            )
                        }
                        notice(lyricText("该候选没有可用歌词，请尝试另一项。", "This candidate has no usable lyrics. Try another one."))
                        return@launch
                    }
                    selectedLocalLyrics = true
                    previewLyricKey = null
                    resolvedOnlineLyricKey = null
                    persistLyrics(id, LocalLyricText(resolved.lines, resolved.plainLines))
                    ui.update {
                        it.copy(
                            lyrics = resolved.lines.map { line -> line.toUiLyric() },
                            plainLyrics = resolved.plainLines,
                            lyricCredit = resolved.credit?.let { credit ->
                                PrismLyricCredit(credit.sourceUrl, credit.contributor, credit.contributorUrl, credit.sourceName)
                            },
                            onlineLyricsLoading = false,
                            lyricAvailability = PrismLyricAvailability.Idle,
                        )
                    }
                    notice(lyricText("已应用歌词：${candidate.title}", "Applied lyrics: ${candidate.title}"))
                }
                is OnlineLyricResult.Unavailable -> {
                    ui.update {
                        it.copy(
                            onlineLyricsLoading = false,
                            lyricAvailability = restoreAvailability(resolved.issue),
                        )
                    }
                    val msg = when (resolved.issue) {
                        OnlineLyricIssue.INSTRUMENTAL -> lyricText("该曲目为纯音乐，无歌词。", "This track is instrumental.")
                        OnlineLyricIssue.NOT_FOUND -> lyricText("该候选暂无歌词，请尝试其他候选。", "No lyrics found for this candidate. Try another.")
                        else -> lyricText("获取该候选歌词失败，请重试或换一项。", "Couldn't load this lyric candidate. Try another.")
                    }
                    notice(msg)
                }
            }
        }
    }

    private fun restartAfterSourceChange() {
        if (selectedLocalLyrics) return
        val open = lyricPaneGeneration == lyricGeneration.get()
        applyLyrics(activeLyricTrack, paneOpen = open)
    }

    private fun currentLyricKey(id: String): OnlineLyricKey? {
        val player = playback.state.value
        val played = player.currentTrack?.takeIf { it.id == id } ?: return null
        val projected = ui.value.current?.takeIf { it.id == id }
        val track = lookup(id)
        // Media3 discovers duration after the metadata-only current track has already arrived.
        val duration = player.durationMs.takeIf { it > 0 } ?: played.durationMs
        return OnlineLyricKey.from(projected?.title ?: track?.title ?: played.title,
            projected?.artist ?: track?.artist ?: played.artist, projected?.album ?: track?.album ?: played.album,
            duration.takeIf { it > 0 }?.let { ((it + 500) / 1000) * 1000 } ?: duration)
    }

    private fun requestOnlineLyricsForCurrent() {
        val id = activeLyricTrack ?: return
        val generation = lyricGeneration.get()
        if (localLyricsSettled != generation || selectedLocalLyrics) return
        // Never treat a provisional line as a manual pick or a completed word search.
        if (previewLyricKey != null && previewLyricKey != currentLyricKey(id)) {
            previewLyricKey = null
            ui.update { it.copy(lyrics = emptyList(), plainLyrics = emptyList(), lyricCredit = null) }
        }
        val hasLyrics = previewLyricKey == null && (ui.value.lyrics.isNotEmpty() || ui.value.plainLyrics.isNotEmpty())
        val explicit = explicitOnlineAttempt == generation
        if (hasLyrics) {
            val resolved = resolvedOnlineLyricKey
            if (resolved == null && localLyricFallback == null) return
            if (resolved != null) {
                val moreCertain = currentLyricKey(id) ?: return
                if (!explicit && !resolved.needsRecheckWith(moreCertain)) return
                resolvedOnlineLyricKey = null
                ui.update { it.copy(lyrics = emptyList(), plainLyrics = emptyList(), lyricCredit = null) }
            }
        }
        if (!ui.value.onlineEnabled) {
            if (showLocalFallback()) return
            if (ui.value.lyricAvailability != PrismLyricAvailability.NotFound) {
                ui.update { it.copy(lyricAvailability = PrismLyricAvailability.Offline) }
            }
            return
        }
        val key = currentLyricKey(id)
        if (onlineLyricRequest?.isActive == true) {
            if (autoOnlineAttempt == key && key != null) return
            // Tag repair or Media3 duration discovery made the old search stale.
            // Cancel its requests and pending delays, not just its eventual UI update.
            onlineLyricRequest?.cancel()
            onlineLyricRequest = null
            autoOnlineAttempt = null
        }
        if (key == null) {
            explicitOnlineAttempt = null
            if (showLocalFallback()) return
            ui.update { it.copy(onlineLyricsLoading = false, lyricAvailability = PrismLyricAvailability.Ambiguous) }
            return
        }
        if (!explicit && autoOnlineAttempt == key) return
        autoOnlineAttempt = key
        ui.update { it.copy(onlineLyricsLoading = true, lyricAvailability = PrismLyricAvailability.Searching) }
        val currentTrack = lookup(id)
        val amllEnabled = isLyricSourceEnabled(PrismLyricSourceIds.AMLL)
        val sources = OnlineLyricSources.desktop(
            amll = if (amllEnabled) AmllOnlineLyrics.shared else null,
            amllStatic = if (amllEnabled) AmllStaticTtmlLyrics.shared else null,
            amllIds = AmllIds.from(currentTrack),
            lunaBeat = if (isLyricSourceEnabled(PrismLyricSourceIds.LUNABEAT)) LunaBeatTtmlLyrics.shared else null,
            zennmn = if (isLyricSourceEnabled(PrismLyricSourceIds.ZENNMN)) ZennmnTtmlLyrics.shared else null,
            netEase = if (isLyricSourceEnabled(PrismLyricSourceIds.NETEASE)) DesktopNetEaseLyrics.shared else null,
            providerTrackId = netEaseTrackId(currentTrack),
            qqPublicLrc = if (isLyricSourceEnabled(PrismLyricSourceIds.QQ)) PublicQqLrcLyrics.shared else null,
            qqSongMid = currentTrack?.takeIf { it.provider.equals("qq", true) }?.providerTrackId,
            kugouPublicLrc = if (isLyricSourceEnabled(PrismLyricSourceIds.KUGOU)) PublicKugouLrcLyrics.shared else null,
            lrclib = if (isLyricSourceEnabled(PrismLyricSourceIds.LRCLIB)) OfficialOnlineLyrics.shared::get else null,
            gdStudio = if (isLyricSourceEnabled(PrismLyricSourceIds.GDSTUDIO)) GdStudioApi.shared else null,
            unison = if (BuildConfig.PERSONAL_UNISON_LYRICS && isLyricSourceEnabled(PrismLyricSourceIds.UNISON))
                UnisonOnlineLyrics.shared else null,
        )
        val local = localLyricFallback
        onlineLyricRequest = lifecycleScope.launch {
            val result = lookupWithRetry(automatic = !explicit, isCurrent = {
                lyricGeneration.get() == generation && activeLyricTrack == id && !selectedLocalLyrics &&
                    ui.value.onlineEnabled &&
                    currentLyricKey(id) == key
            }) {
                withContext(Dispatchers.Default) {
                    sources.get(key, local) { preview ->
                        withContext(Dispatchers.Main.immediate) {
                            if (lyricGeneration.get() == generation && activeLyricTrack == id &&
                                !selectedLocalLyrics && currentLyricKey(id) == key && ui.value.onlineEnabled) {
                                previewLyricKey = key
                                ui.update { it.copy(lyrics = preview.lines.map { line -> line.toUiLyric() },
                                    plainLyrics = preview.plainLines, lyricCredit = preview.credit?.let { credit ->
                                        PrismLyricCredit(credit.sourceUrl, credit.contributor, credit.contributorUrl, credit.sourceName)
                                    }) }
                            }
                        }
                    }
                }
            }
            if (lyricGeneration.get() != generation || activeLyricTrack != id || selectedLocalLyrics) return@launch
            onlineLyricRequest = null
            // Never stamp a now-obsolete match when in-flight metadata/artist corrections arrive.
            if (result == null || currentLyricKey(id) != key) {
                autoOnlineAttempt = null
                requestOnlineLyricsForCurrent()
                return@launch
            }
            explicitOnlineAttempt = null
            // Reconnecting may yield no new match. A previously shown, verified line
            // still belongs to this recording and may be searched again manually.
            if (previewLyricKey == key && result is OnlineLyricResult.Unavailable) {
                previewLyricKey = null
                resolvedOnlineLyricKey = key
                ui.update { it.copy(onlineLyricsLoading = false, lyricAvailability = PrismLyricAvailability.Idle) }
                return@launch
            }
            previewLyricKey = null
            if (result is OnlineLyricResult.Found && result !== local) resolvedOnlineLyricKey = key
            ui.update { previous ->
                when (result) {
                    is OnlineLyricResult.Found -> previous.copy(onlineLyricsLoading = false,
                        lyrics = result.lines.map { it.toUiLyric() },
                        plainLyrics = result.plainLines, lyricAvailability = PrismLyricAvailability.Idle,
                        lyricCredit = result.credit?.let { PrismLyricCredit(it.sourceUrl, it.contributor, it.contributorUrl, it.sourceName) })
                    is OnlineLyricResult.Unavailable -> previous.copy(onlineLyricsLoading = false,
                        lyricAvailability = when {
                            result.issue == OnlineLyricIssue.ACCESS_DENIED -> PrismLyricAvailability.PermissionDenied
                            result.issue == OnlineLyricIssue.THROTTLED -> PrismLyricAvailability.RateLimited
                            result.issue == OnlineLyricIssue.INVALID_RESPONSE -> PrismLyricAvailability.ParseFailure
                            result.issue == OnlineLyricIssue.AMBIGUOUS || result.issue == OnlineLyricIssue.MISMATCH ->
                                PrismLyricAvailability.Ambiguous
                            result.issue.definitive && !localLyricsUncertain -> PrismLyricAvailability.NotFound
                            else -> PrismLyricAvailability.Retryable
                        })
                }
            }
        }
    }
}
