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
import io.github.shanbei2033.prismwave.nativeapp.playback.NativeAudioCache
import io.github.shanbei2033.prismwave.nativeapp.playback.PlaybackTrack
import io.github.shanbei2033.prismwave.nativeapp.playback.PlaybackMode
import io.github.shanbei2033.prismwave.nativeapp.playback.PlaybackRepeatMode
import io.github.shanbei2033.prismwave.nativeapp.ui.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream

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
    private val panels = PrismPanelHost()
    private val enrichmentRetry = LinkedHashMap<String, Long>()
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
    private var avoidRecommendations = emptySet<String>()
    private var albumRequest: Job? = null
    private var searchJob: Job? = null
    private var lastSearch = ""
    private val searchRemote = LinkedHashMap<String, CatalogTrack>()
    private val publicSearch = PublicSearchRepository()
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
        considerEnrichment()
    }

    override fun onStop() {
        enrichmentJob?.cancel()
        enrichmentJob = null
        artworkAuditJob?.cancel()
        artworkAuditJob = null
        artworkCheckedAt.clear()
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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
        catalog = CatalogRepository(applicationContext)
        collections = NativeCollections(applicationContext)
        diagnostics = NativeDiagnostics(applicationContext)
        connectivity = NativeConnectivity(applicationContext)
        playback = NativePlayback(applicationContext, lifecycleScope)
        pickLyricFor = savedInstanceState?.getString("lyrics-picker-track")
        pendingCoverTrack = savedInstanceState?.getString("cover-picker-track")
        history.addAll(readHistory())
        val theme = runCatching { PrismThemeMode.valueOf(prefs.getString("theme", "Dark")!!) }
            .getOrDefault(PrismThemeMode.Dark)
        val savedPage = savedInstanceState?.getString("initial-page")?.let { value ->
            runCatching { PrismPage.valueOf(value) }.getOrNull()
        }
        fun choice(name: String) = if (lyricsPrefs.contains(name)) lyricsPrefs.getBoolean(name, false) else null
        val lyrics = lyricOptIns(BuildConfig.DEBUG, BuildConfig.OWNER_WORD_LYRICS_DEFAULTS,
            BuildConfig.PERSONAL_NETEASE_LYRICS, choice("automatic-online-lrclib"),
            choice("amll-word-lyrics"), choice("personal-netease-lyrics"))
        // A pre-existing global opt-out must survive even if LRCLIB alone is later enabled.
        if (BuildConfig.DEBUG && BuildConfig.OWNER_WORD_LYRICS_DEFAULTS && BuildConfig.PERSONAL_NETEASE_LYRICS &&
            !lyrics.automatic) {
            lyricsPrefs.edit().putBoolean("amll-word-lyrics", false)
                .putBoolean("personal-netease-lyrics", false).apply()
        }
        ui.update { it.copy(themeMode = theme, liquidGlass = prefs.getBoolean("liquid-glass-enabled", true),
            initialPage = savedPage, outputs = outputs(),
            automaticOnlineLyrics = lyrics.automatic,
            amllAvailable = BuildConfig.DEBUG,
            amllEnabled = lyrics.amll,
            privateNetEaseAvailable = BuildConfig.PERSONAL_NETEASE_LYRICS,
            privateNetEaseEnabled = lyrics.netEase,
            privateUnisonAvailable = BuildConfig.PERSONAL_UNISON_LYRICS,
            privateUnisonEnabled = BuildConfig.PERSONAL_UNISON_LYRICS &&
                lyricsPrefs.getBoolean("personal-unison-fallback", false)) }
        updateSystemBars(theme)
        setContent {
            val state = ui.collectAsStateWithLifecycle().value
            PrismNativeApp(state = state, onAction = ::handle, overlays = { panels.Render() })
        }
        diagnostics.record(NativeEvent.Started)
        connectivity.start()
        playback.connect()
        launchSafe("无法读取本地曲库。") {
            metadata = withContext(Dispatchers.IO) { runCatching { metadataStore.snapshot() }.getOrDefault(emptyMap()) }
            enriched = titleMetadata.read()
            publishCatalog(catalog.snapshot())
            considerEnrichment()
        }
        launchSafe("无法读取在线缓存用量。") { refreshCacheState() }
        lifecycleScope.launch {
            val initial = savedPage ?: if (connectivity.resolveInitialAvailability()) PrismPage.Home else PrismPage.Library
            ui.update { it.copy(initialPage = initial, onlineEnabled = connectivity.available.value) }
            diagnostics.record(if (initial == PrismPage.Home) NativeEvent.ConnectedRoute else NativeEvent.LocalRoute)
            if (connectivity.available.value) refreshHome()
            connectivity.available.collect { available ->
                val wasAvailable = ui.value.onlineEnabled
                ui.update { it.copy(onlineEnabled = available) }
                if (available && !wasAvailable) {
                    resetPortraitBackoff()
                    ArtworkLookup.resetBackoff()
                    enrichmentRetry.clear()
                    considerEnrichment()
                    requestOnlineLyricsForCurrent()
                    refreshHome()
                    if (lastSearch.isNotBlank()) search(lastSearch)
                } else if (!available && wasAvailable) {
                    enrichmentJob?.cancel()
                    enrichmentJob = null
                    searchJob?.cancel()
                    homeRequest?.cancel()
                    albumRequest?.cancel()
                    onlineLyricRequest?.cancel()
                    onlineLyricRequest = null
                    if (localLyricFallback != null && resolvedOnlineLyricKey == null) {
                        autoOnlineAttempt = null
                        showLocalFallback()
                    }
                    if (previewLyricKey != null || (ui.value.lyrics.isEmpty() && ui.value.plainLyrics.isEmpty()))
                        autoOnlineAttempt = null
                    ui.update { state -> state.copy(onlineSearch = emptyList(), isSearching = false,
                        home = state.home.copy(loading = false), onlineLyricsLoading = false,
                        lyricAvailability = if (activeLyricTrack != null && state.lyrics.isEmpty() &&
                            state.plainLyrics.isEmpty() && state.automaticOnlineLyrics &&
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
                if (player.connected && radioOpen && NativeStation.state.value.position == null &&
                    !NativeStation.state.value.error && ui.value.onlineEnabled) NativeStation.controller?.refresh()
                val track = player.currentTrack
                if (track?.id != lastLocalRepairId) {
                    lastLocalRepairId = track?.id
                    repairSelectedMetadata(track?.id)
                    considerEnrichment()
                }
                if (projectedQueueSource !== player.queue) {
                    projectedQueueSource = player.queue
                    projectedQueue = player.queue.map(::playbackUiTrack)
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
    private fun notice(text: String) { ui.update { it.copy(notice = text) } }

    private fun publishCatalog(newSnapshot: CatalogSnapshot) {
        snapshot = newSnapshot
        localTracksById = snapshot.tracks.associateBy(CatalogTrack::id)
        val player = playback.state.value
        val playingId = player.currentTrack?.id
        if (playingId != null && playingId in localTracksById && localMetadataRepair?.isActive != true)
            repairSelectedMetadata(playingId)
        projectedQueueSource = player.queue
        projectedQueue = player.queue.map(::playbackUiTrack)
        val local = snapshot.tracks.map(::uiTrack)
        val resolver = PlaylistTrackResolver(snapshot.tracks,
            if (ui.value.onlineEnabled) remote.values + searchRemote.values else emptyList())
        ui.update { it.copy(library = local, current = player.currentTrack?.let(::playbackUiTrack),
            queue = projectedQueue, playlists = collections.playlists.map { saved ->
            val songs = resolver.resolve(saved).map { row -> uiTrack(row.track).copy(id = row.entry.trackId) }
            PrismPlaylist(saved.id, saved.name, saved.entries.size, songs.firstOrNull()?.artworkUri, songs,
                collageTrackIds = saved.collageEntries.map { it.trackId })
        }) }
        publishRecommendations()
        requestOnlineLyricsForCurrent()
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
                    remote.clear()
                    listOfNotNull(result.data.trending).plus(result.data.channels).plus(result.data.explore)
                        .flatMap(PublicHomeSection::tracks).forEach { track -> remote[track.id] = track }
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
                    albumRequest?.cancel()
                    if (ui.value.onlineEnabled) albumRequest = lifecycleScope.launch {
                        dayAlbum = DailyAlbumRepository(applicationContext).load(result.data.albums, true)
                        val edition = dayAlbum
                        if (edition != null) {
                            edition.tracks.forEach { remote[it.id] = it }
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
            val id = cleanTrackId(row.optString("id")) ?: return@mapNotNull null
            CatalogTrack(id, row.optString("title").take(250), row.optString("artist").take(250),
                row.optString("album").take(250), 0)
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
            avoidRecommendations = ui.value.home.recommended.map(PrismTrack::id).toSet()
        }
        val feed = homeFeed
        val library = snapshot
        val recent = history.toList()
        val online = ui.value.onlineEnabled
        val batch = recommendationBatch
        val previous = avoidRecommendations
        recommendationRequest?.cancel()
        recommendationRequest = lifecycleScope.launch {
            val mix = withContext(Dispatchers.Default) {
                mixHomeRecommendations(feed, library, recent, online, batch, previous)
            }
            val suggestions = mix.tracks.map(::uiTrack)
            ui.update { it.copy(home = it.home.copy(recommended = suggestions,
                recommendationsFromLibrary = mix.fromLibrary)) }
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
    private fun uiTrack(track: CatalogTrack): PrismTrack {
        val clean = projectMetadata(track)
        return PrismTrack(clean.id, clean.title, usefulTag(clean.artist).orEmpty(),
            usefulTag(clean.album).orEmpty(), clean.artworkUri, clean.durationMs,
            clean.id in snapshot.favoriteIds, clean.provider,
            isLocal = clean.playbackUri?.startsWith("content:") == true,
            // Reopen only catalog thumbnails. A manually chosen cover always wins.
            embeddedArtSource = clean.playbackUri?.takeIf { source ->
                source.startsWith("content:") && metadata[track.id]?.artworkUri == null &&
                    clean.artworkUri?.contains("/catalog-cover-v1/") == true
            },
            isPlayable = clean.playbackUri?.let { !it.startsWith("https:") || ui.value.onlineEnabled } == true)
    }

    private fun playbackUiTrack(track: PlaybackTrack) = lookup(track.id)?.let(::uiTrack) ?:
        PrismTrack(track.id, track.title, usefulTag(track.artist).orEmpty(),
            usefulTag(track.album).orEmpty(), track.artworkUri, track.durationMs)

    private fun lookup(id: String): CatalogTrack? = localTracksById[id] ?: searchRemote[id] ?: remote[id]

    private fun search(query: String) {
        searchJob?.cancel()
        lastSearch = query.trim().take(100)
        val shouldSearch = lastSearch.isNotEmpty() && ui.value.onlineEnabled
        ui.update { it.copy(onlineSearch = emptyList(), isSearching = shouldSearch) }
        if (!shouldSearch) return
        val requested = lastSearch
        searchJob = lifecycleScope.launch {
            val result = publicSearch.search(requested)
            result.items.forEach { searchRemote[it.track.id] = it.track }
            while (searchRemote.size > 180) searchRemote.remove(searchRemote.keys.first())
            ui.update { it.copy(onlineSearch = result.items.map { item -> uiTrack(item.track) }, isSearching = false) }
            if (result.failures.isNotEmpty()) {
                val reason = result.failures.entries.joinToString("；") { (source, why) ->
                    val name = when (source) {
                        PublicSource.NETEASE -> "网易云音乐"
                        PublicSource.AUDIUS -> "Audius"
                        PublicSource.QQ -> "QQ 音乐"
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
    private fun playbackTrack(track: PrismTrack): PlaybackTrack? = lookup(track.id)?.let(::asPlaybackTrack)

    private fun asPlaybackTrack(original: CatalogTrack): PlaybackTrack? {
        val uri = original.playbackUri ?: return null
        if (uri.startsWith("https:") && !ui.value.onlineEnabled) return null
        val displayed = uiTrack(original)
        return PlaybackTrack(original.id, displayed.title, displayed.artist, displayed.album, uri,
            displayed.artworkUri, original.durationMs)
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
        ui.update { it.copy(radio = PrismRadioState(
            status = status, title = current?.title,
            subtitle = current?.artist?.takeIf(String::isNotBlank),
            next = position?.next?.title, active = state.active,
            canStart = ui.value.onlineEnabled && !state.loading && !state.error && position?.status == HitsStatus.LIVE,
            artworkUri = current?.coverUrl, elapsedMs = position?.elapsedMs ?: 0,
            durationMs = current?.durationMs ?: 0, buffering = state.buffering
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
            PrismAction.RadioStart -> if (ui.value.onlineEnabled) controller?.start() else Unit
            PrismAction.RadioStop -> controller?.stop()
            PrismAction.RadioRetry -> if (ui.value.onlineEnabled) controller?.retry() else Unit
            else -> Unit
        }
    }

    private fun handle(action: PrismAction) {
        when (action) {
            is PrismAction.Play -> {
                val existing = playback.state.value.queue.indexOfFirst { it.id == action.track.id }
                if (existing >= 0) playback.playAt(existing)
                else playbackTrack(action.track)?.let(playback::play) ?: unavailable()
            }
            is PrismAction.PlayFromContext -> {
                val local = localTracksById
                playback.playFromContext(action.orderedTrackIds, action.selectedId) { id ->
                    (local[id] ?: searchRemote[id] ?: remote[id])?.let(::asPlaybackTrack)
                }
            }
            is PrismAction.PlayAll -> action.tracks.mapNotNull(::playbackTrack)
                .takeIf { it.isNotEmpty() }?.let { playback.replaceQueue(it) } ?: unavailable()
            is PrismAction.AddToQueue -> playbackTrack(action.track)?.let(playback::addToQueue) ?: unavailable()
            is PrismAction.PlayQueueIndex -> playback.playAt(action.index)
            is PrismAction.RemoveQueueIndex -> playback.removeAt(action.index)
            is PrismAction.MoveQueueEntry -> playback.move(action.from, action.to)
            is PrismAction.Seek -> playback.seekTo(action.positionMs)
            is PrismAction.Favorite -> launchSafe("收藏没有更新。") {
                if (snapshot.tracks.none { it.id == action.track.id }) notice("当前可收藏已导入的本地歌曲。")
                else publishCatalog(catalog.setFavorite(action.track.id, action.track.id !in snapshot.favoriteIds))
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
            PrismAction.Next -> playback.next()
            PrismAction.Previous -> playback.previous()
            PrismAction.CyclePlaybackMode -> playback.cyclePlaybackMode()
            PrismAction.ToggleShuffle -> playback.setShuffle(!playback.state.value.shuffleEnabled)
            PrismAction.CycleRepeat -> playback.cycleRepeat()
            is PrismAction.EnrichVisible -> {
                enrichmentVisible = action.trackIds.distinct().take(12)
                considerEnrichment()
            }
            is PrismAction.EditTrackMetadata -> showTrackMetadataOptions(action.track)
            is PrismAction.ChooseTrackCover -> showTrackCoverOptions(action.track)
            PrismAction.ConfigureMetadataEnrichment -> showMetadataConsent()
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
            PrismAction.SearchLyrics -> confirmOnlineLyricLookup()
            is PrismAction.SetAutomaticOnlineLyrics -> setAutomaticOnlineLyrics(action.enabled)
            is PrismAction.SetAmllLyrics -> setAmllLyrics(action.enabled)
            is PrismAction.SetPrivateNetEaseLyrics -> setPrivateNetEaseLyrics(action.enabled)
            is PrismAction.SetPrivateUnisonLyrics -> setPrivateUnisonLyrics(action.enabled)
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
                // Cancel partially completed enrichment before applying the new source list.
                enrichmentJob?.cancel()
                enrichmentJob = null
                resetPortraitBackoff()
                enrichmentRetry.clear()
                considerEnrichment()
            }
            PrismAction.ClearArtworkCache -> launchSafe("封面缓存未能完全清除。") {
                enrichmentJob?.cancel()
                enrichmentJob?.join()
                artworkAuditJob?.cancel()
                artworkAuditJob?.join()
                val freed = ArtworkCache.clear(applicationContext)
                resetPortraitBackoff()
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
                publishCatalog(catalog.remove(action.track.id))
            }
            is PrismAction.ShowTrackInfo -> showTrackInfo(action.track)
            PrismAction.RadioOpen, PrismAction.RadioPreview, PrismAction.RadioRefresh, PrismAction.RadioStart, PrismAction.RadioStop,
            PrismAction.RadioRetry -> handleRadio(action)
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
        if (!lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED) || !ui.value.onlineEnabled ||
            enrichmentJob?.isActive == true) return
        val currentId = playback.state.value.currentTrack?.id
        val visible = (listOfNotNull(currentId) + enrichmentVisible).distinct().mapNotNull(localTracksById::get)
        checkEnrichedArtwork(visible)
        fun due(track: CatalogTrack): Boolean {
            val candidate = projectMetadata(track)
            if (networkTitle(candidate.title) == null || !needsEnrichment(candidate)) return false
            return (enrichmentRetry[track.id] ?: 0) <= android.os.SystemClock.elapsedRealtime()
        }
        if (visible.none(::due)) return
        if (!titleMetadata.allowed()) {
            if (!titleMetadata.prompted()) showMetadataConsent()
            return
        }
        enrichmentJob = lifecycleScope.launch {
            // Merge rapid viewport updates so a fling does not query every tile it passes.
            kotlinx.coroutines.delay(260)
            while (ui.value.onlineEnabled && titleMetadata.allowed()) {
                val playing = playback.state.value.currentTrack?.id
                val request = (listOfNotNull(playing) + enrichmentVisible).distinct()
                    .mapNotNull(localTracksById::get).firstOrNull(::due) ?: break
                val known = projectMetadata(request)
                val duration = known.durationMs.takeIf { it > 0 }
                    ?: playback.state.value.durationMs.takeIf { request.id == playing && it > 0 } ?: 0
                val before = enriched[request.id] ?: TrackMetadataPatch()
                val response = titleMetadata.lookup(known.title, known.artist, known.album)
                val now = localTracksById[request.id]?.let(::projectMetadata)
                if (now != null && (now.title != known.title || now.artist != known.artist || now.album != known.album)) {
                    // A manual correction or a re-import won the race. Search the new identity, not the old one.
                    continue
                }
                val best = bestAutomaticMatch(known.title, known.artist, known.album, duration, response.rows)
                val candidates = if (best == null) emptyList() else listOf(best) +
                    matchingTracks(known.title, known.artist, known.album, duration,response.rows)
                        .filter { normalizeTrackTag(it.artist) == normalizeTrackTag(best.artist) &&
                            (usefulTag(known.album) ?: usefulTag(best.album))?.let(::normalizeTrackTag) ==
                                usefulTag(it.album)?.let(::normalizeTrackTag) }
                val hasCoverSource = safeCoverCandidates(candidates).isNotEmpty()
                val cover = if (now != null && known.artworkUri.isNullOrBlank() && hasCoverSource)
                    titleMetadata.cover(candidates) else null
                if (dropEnrichedArtwork(titleMetadata.takeEvictedArtwork())) {
                    persistEnrichedArtwork()
                    publishCatalog(snapshot)
                }
                val latest = localTracksById[request.id]?.let(::projectMetadata)
                if (latest == null || latest.title != known.title || latest.artist != known.artist || latest.album != known.album ||
                    !titleMetadata.allowed() || !ui.value.onlineEnabled) continue
                val after = TrackMetadataPatch(
                    before.artist ?: best?.artist?.let(::usefulTag)?.takeIf { usefulTag(latest.artist) == null },
                    before.album ?: best?.album?.let(::usefulTag)?.takeIf { usefulTag(latest.album) == null },
                    cover?.takeIf { latest.artworkUri.isNullOrBlank() } ?: before.cover
                )
                if (enrichmentRetry.size >= 384) enrichmentRetry.remove(enrichmentRetry.keys.first())
                val retryableFailure = response.retryableFailure || !response.providerAvailable ||
                    (latest.artworkUri.isNullOrBlank() && hasCoverSource && cover == null)
                enrichmentRetry[request.id] = android.os.SystemClock.elapsedRealtime() +
                    metadataRetryDelay(retryableFailure)
                if (after != before) {
                    enriched = (enriched.toMutableMap().apply { remove(request.id); put(request.id,after) }).entries
                        .toList().takeLast(1024).associate { it.toPair() }
                    persistEnrichedArtwork()
                    publishCatalog(snapshot)
                }
            }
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
            if (row.cover in missing) { enrichmentRetry.remove(id); row.copy(cover = null) } else row
        }
        return true
    }

    private fun needsEnrichment(row: CatalogTrack) =
        usefulTag(row.artist) == null || usefulTag(row.album) == null || row.artworkUri.isNullOrBlank()

    private fun showMetadataConsent(onAllowed: () -> Unit = {}) {
        // A background scan must not replace the editor the user is interacting with.
        if (isFinishing || isDestroyed || panels.visible) return
        val enabled = titleMetadata.allowed()
        titleMetadata.rememberPrompt()
        panels.confirm(
            lyricText("自动联网补齐歌曲资料", "Fill in missing track details"),
            lyricText("将当前播放或显示歌曲的歌名、已有艺人或专辑发送给 MusicBrainz 和 Deezer；封面由 Cover Art Archive 或 Deezer 提供。在设置里单独开启备用图库后，还会向网易云音乐、TheAudioDB 发送歌名、艺人或专辑，且只查启用的来源。不发送文件、路径或整份曲库，不修改原文件。可随时关闭。",
                "MusicBrainz and Deezer receive the title and known artist or album of the playing or displayed song. Cover Art Archive and Deezer provide artwork. Optional sources in Settings receive title, artist or album only when enabled: NetEase Cloud Music and TheAudioDB. No files, paths or library lists are shared. Originals stay unchanged. You can turn this off anytime."),
            if (enabled) lyricText("停止自动查找", "Turn off") else lyricText("允许自动查找", "Allow lookup")
        ) {
            titleMetadata.setConsent(!enabled)
            enrichmentRetry.clear()
            if (enabled) { enrichmentJob?.cancel(); enrichmentJob = null }
            else {
                onAllowed()
                considerEnrichment()
            }
        }
    }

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
                        enrichmentRetry.remove(track.id)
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
                OptionRow(Glyph.Settings, tr("自动联网补齐设置", "Online lookup settings")) {
                    dismiss()
                    showMetadataConsent()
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
                            enrichmentRetry.remove(track.id)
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
                    subtitle = if (online) null else tr("联网后可用", "Connect to the internet to search"), enabled = online) {
                    dismiss()
                    if (!titleMetadata.allowed()) showMetadataConsent { showOnlineCovers(track) }
                    else showOnlineCovers(track)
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
                    publishCatalog(snapshot)
                }
            }
        }
    }

    private suspend fun loadCoverPreviews(track: CatalogTrack, publish: (CoverPreview) -> Unit): Boolean {
        fun canQuery() = titleMetadata.allowed() && ui.value.onlineEnabled && track.id in localTracksById &&
            lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)
        if (!canQuery()) return false
        val row = projectMetadata(track)
        val lookup = titleMetadata.lookup(row.title, row.artist, row.album)
        val candidates = matchingTracks(row.title, row.artist, row.album, row.durationMs, lookup.rows)
            .filter { coverUrls(it).isNotEmpty() }.distinctBy { Triple(it.source, it.artist, it.album) }.take(8)
        val shown = mutableSetOf<String>()
        for (hit in candidates) {
            if (shown.size >= 4) break
            if (!canQuery()) return false
            val found = try { titleMetadata.cover(listOf(hit)) }
                catch (cancel: CancellationException) { throw cancel }
                catch (_: Exception) { null } ?: continue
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
            if (!canQuery()) return false
            shown.add(path)
            publish(CoverPreview(hit.album.ifBlank { hit.title }, "${hit.artist} · ${hit.source}", path, bitmap))
        }
        return lookup.providerAvailable && (candidates.isEmpty() || shown.isNotEmpty())
    }

    private fun outputs(): List<PrismOutput> {
        val system = PrismOutput("system", "系统声音设置")
        val devices = runCatching { audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS) }
            .getOrDefault(emptyArray())
        return listOf(system) + devices.mapNotNull { device ->
            val label = when {
                device.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "手机扬声器"
                device.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES || device.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ->
                    "有线耳机"
                device.type == AudioDeviceInfo.TYPE_USB_DEVICE || device.type == AudioDeviceInfo.TYPE_USB_HEADSET ->
                    "USB 音频"
                device.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                    (Build.VERSION.SDK_INT >= 31 && (device.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                        device.type == AudioDeviceInfo.TYPE_BLE_SPEAKER)) -> "蓝牙音频"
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

    private fun persistLyrics(id: String, lyric: LocalLyricText) {
        val json = JSONArray()
        lyric.lines.forEach { line ->
            val row = JSONObject().put("ms", line.startMs).put("text", line.text)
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

    private fun TimedLyric.toUiLyric() = PrismLyric(startMs, text, words =
        if (hasWordTiming) words.map { PrismLyricWord(it.startMs, it.endMs, it.text) } else emptyList())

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
                        TimedLyricWord(token.optLong(0, -1L), token.optLong(1, -1L), token.optString(2, ""))
                    }
                if (text.isBlank()) null else TimedLyric(row.getLong("ms"), text, parts).toUiLyric()
            }
        }.getOrNull() }.orEmpty()
        val plain = id?.let { value -> runCatching {
            val json = JSONArray(lyricsPrefs.getString("plain:$value", "[]"))
            List(minOf(json.length(), 2000)) { json.optString(it) }.filter { it.isNotBlank() }
        }.getOrNull() }.orEmpty()
        ui.update {
            it.copy(lyrics = lines, plainLyrics = plain, lyricCredit = null,
                lyricOffsetMs = id?.let { value -> lyricsPrefs.getLong("offset:$value", 0) } ?: 0,
                onlineLyricsLoading = false,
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

    private fun lyricText(zh: String, en: String): String =
        if (resources.configuration.locales[0]?.language == "zh") zh else en

    private fun confirmOnlineLyricLookup() {
        val id = activeLyricTrack ?: return notice(lyricText("请先打开一首歌曲。", "Open a song first."))
        if (selectedLocalLyrics) return notice(lyricText("正在使用本地歌词，不会被在线结果覆盖。",
            "Local lyrics are in use and won't be replaced by online results."))
        val generation = lyricGeneration.get()
        val fetch = {
            if (activeLyricTrack == id && lyricGeneration.get() == generation) {
                explicitOnlineAttempt = generation
                requestOnlineLyricsForCurrent()
            }
        }
        if (ui.value.automaticOnlineLyrics) fetch()
        else panels.confirm(lyricText("在 LRCLIB 搜索歌词", "Search LRCLIB for lyrics"),
            lyricText("仅把当前歌曲的歌名、歌手、专辑和时长发给 LRCLIB，不发送音乐文件。",
                "Only this song's title, artist, album and duration are sent to LRCLIB. No music files are uploaded."),
            lyricText("查询这首", "Look up this song")) { fetch() }
    }

    private fun restartAfterSourceChange() {
        if (selectedLocalLyrics) return
        val open = lyricPaneGeneration == lyricGeneration.get()
        applyLyrics(activeLyricTrack, paneOpen = open)
    }

    private fun setAutomaticOnlineLyrics(enabled: Boolean) {
        if (ui.value.automaticOnlineLyrics == enabled) return
        val removeAmll = !enabled && ui.value.amllEnabled
        val removeNetEase = !enabled && ui.value.privateNetEaseEnabled
        lyricsPrefs.edit().apply {
            putBoolean("automatic-online-lrclib", enabled)
            if (removeAmll) putBoolean("amll-word-lyrics", false)
            if (removeNetEase) putBoolean("personal-netease-lyrics", false)
        }.apply()
        ui.update { it.copy(automaticOnlineLyrics = enabled,
            amllEnabled = enabled && it.amllEnabled,
            privateNetEaseEnabled = enabled && it.privateNetEaseEnabled) }
        restartAfterSourceChange()
        if (removeAmll) lifecycleScope.launch { AmllOnlineLyrics.shared.clear() }
        if (removeNetEase) lifecycleScope.launch { DesktopNetEaseLyrics.shared.clear() }
    }

    private fun setAmllLyrics(enabled: Boolean) {
        if (!BuildConfig.DEBUG || ui.value.amllEnabled == enabled) return
        fun save() {
            val automatic = enabled || ui.value.automaticOnlineLyrics
            lyricsPrefs.edit().putBoolean("amll-word-lyrics", enabled)
                .putBoolean("automatic-online-lrclib", automatic).apply()
            ui.update { it.copy(amllEnabled = enabled, automaticOnlineLyrics = automatic) }
            restartAfterSourceChange()
            if (!enabled) lifecycleScope.launch { AmllOnlineLyrics.shared.clear() }
        }
        if (!enabled) { save(); return }
        panels.confirm(lyricText("启用 AMLL 逐字歌词", "Enable AMLL word-synced lyrics"),
            lyricText(
                "当前歌曲缺少本地逐字歌词时，自动向 AMLL 社区查询歌曲编号、ISRC 或歌名和艺人。也会启用 LRCLIB，向它发送歌名、艺人、专辑和时长。不发送音乐文件、路径或整份曲库。你可以随时关闭。",
                "When no local word sync exists, AMLL receives this song’s catalog ID, ISRC, or title and artist. This also enables LRCLIB, which receives title, artist, album and duration. No audio, paths or library lists. You can turn this off anytime."),
            lyricText("同意启用", "Enable")) { save() }
    }

    private fun setPrivateNetEaseLyrics(enabled: Boolean) {
        if (!BuildConfig.PERSONAL_NETEASE_LYRICS || ui.value.privateNetEaseEnabled == enabled) return
        fun save() {
            val automatic = enabled || ui.value.automaticOnlineLyrics
            lyricsPrefs.edit().putBoolean("personal-netease-lyrics", enabled)
                .putBoolean("automatic-online-lrclib", automatic).apply()
            ui.update { it.copy(privateNetEaseEnabled = enabled, automaticOnlineLyrics = automatic) }
            restartAfterSourceChange()
            if (!enabled) lifecycleScope.launch { DesktopNetEaseLyrics.shared.clear() }
        }
        if (!enabled) { save(); return }
        panels.confirm(lyricText("启用网易云音乐歌词", "Enable NetEase Cloud Music lyrics"),
            lyricText(
                "仅供个人试用。开启自动查找后，如当前歌曲没有本地逐字歌词，向网易云音乐查询歌名、艺人或歌曲编号，同时向 LRCLIB 查询歌名、艺人、专辑和时长。不会发送文件、路径或整个曲库。可在设置中关闭。",
                "Personal testing only. Enable automatic lookup when this song has no local word timing. NetEase receives its title and artist or its NetEase song ID. LRCLIB receives title, artist, album and duration. No files, paths or library lists are sent. Disable in Settings."),
            lyricText("同意启用", "Enable")) { save() }
    }

    private fun setPrivateUnisonLyrics(enabled: Boolean) {
        if (!BuildConfig.PERSONAL_UNISON_LYRICS || ui.value.privateUnisonEnabled == enabled) return
        fun save() {
            lyricsPrefs.edit().putBoolean("personal-unison-fallback", enabled).apply()
            onlineLyricRequest?.cancel()
            onlineLyricRequest = null
            autoOnlineAttempt = null
            val state = ui.value
            val eraseUnison = !enabled && state.lyricCredit?.sourceName == "Unison"
            if (eraseUnison) resolvedOnlineLyricKey = null
            ui.update { previous -> previous.copy(privateUnisonEnabled = enabled, onlineLyricsLoading = false,
                lyrics = if (eraseUnison) emptyList() else previous.lyrics,
                plainLyrics = if (eraseUnison) emptyList() else previous.plainLyrics,
                lyricCredit = if (eraseUnison) null else previous.lyricCredit) }
            requestOnlineLyricsForCurrent()
        }
        if (!enabled) { save(); return }
        panels.confirm(lyricText("启用 Unison 私人试用歌词", "Enable Unison for personal testing"),
            lyricText(
                "仅用于个人、非商业试用。自动查词时，LRCLIB 未匹配到时间轴，会向 Unison 查询本首歌。只发送歌名和已有的艺人、专辑、时长，不发送文件或播放记录。可随时关闭。",
                "For personal, non-commercial testing only. If automatic LRCLIB lookup returns no timed match, Unison receives this song's title and available artist, album and duration. No files or listening history are sent. You can turn it off."),
            lyricText("同意启用", "Enable")) { save() }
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
        val automatic = ui.value.automaticOnlineLyrics
        // Preserve the scope of pre-existing LRCLIB consent. Word upgrades over an
        // automatic local match require the new explicit desktop lookup opt-in.
        if (!explicit && !ui.value.amllEnabled && !ui.value.privateNetEaseEnabled && localLyricFallback != null &&
            resolvedOnlineLyricKey == null && onlineLyricRequest?.isActive != true && showLocalFallback()) return
        if (hasLyrics) {
            val resolved = resolvedOnlineLyricKey
            if (resolved == null && localLyricFallback == null) return
            if (resolved != null) {
                val moreCertain = currentLyricKey(id) ?: return
                if (!explicit && (!automatic || !resolved.needsRecheckWith(moreCertain))) return
                resolvedOnlineLyricKey = null
                ui.update { it.copy(lyrics = emptyList(), plainLyrics = emptyList(), lyricCredit = null) }
            }
        }
        if (!explicit && !automatic) {
            if (showLocalFallback()) return
            ui.update { it.copy(lyricAvailability = PrismLyricAvailability.AwaitingConsent) }
            return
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
        val sources = OnlineLyricSources.desktop(
            amll = if (automatic && BuildConfig.DEBUG && ui.value.amllEnabled) AmllOnlineLyrics.shared else null,
            amllIds = AmllIds.from(currentTrack),
            netEase = if (automatic && BuildConfig.PERSONAL_NETEASE_LYRICS && ui.value.privateNetEaseEnabled)
                DesktopNetEaseLyrics.shared else null,
            providerTrackId = netEaseTrackId(currentTrack),
            unison = if (automatic && BuildConfig.PERSONAL_UNISON_LYRICS && ui.value.privateUnisonEnabled)
                UnisonOnlineLyrics.shared else null
        )
        val local = localLyricFallback
        onlineLyricRequest = lifecycleScope.launch {
            val result = lookupWithRetry(automatic = automatic && !explicit, isCurrent = {
                lyricGeneration.get() == generation && activeLyricTrack == id && !selectedLocalLyrics &&
                    ui.value.onlineEnabled && (ui.value.automaticOnlineLyrics || explicitOnlineAttempt == generation) &&
                    currentLyricKey(id) == key
            }) {
                withContext(Dispatchers.Default) {
                    sources.get(key, local) { preview ->
                        withContext(Dispatchers.Main.immediate) {
                            if (lyricGeneration.get() == generation && activeLyricTrack == id &&
                                !selectedLocalLyrics && currentLyricKey(id) == key && ui.value.onlineEnabled &&
                                (ui.value.automaticOnlineLyrics || explicitOnlineAttempt == generation)) {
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
