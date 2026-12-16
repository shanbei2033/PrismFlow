package io.github.shanbei2033.prismwave.nativeapp

import android.app.AlertDialog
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
import android.widget.EditText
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
    private val metadataStore by lazy { MetadataOverrides(filesDir) }
    private var metadata = emptyMap<String, MetadataOverrides.Value>()
    private var pendingCoverTrack: String? = null
    private val chooseCover = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val trackId = pendingCoverTrack
        pendingCoverTrack = null
        if (uri != null && trackId != null) launchSafe("未能更换本机曲库封面。") {
            val ids = albumTracks(trackId)
            if (ids.isEmpty()) return@launchSafe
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
    private val lyricGeneration = java.util.concurrent.atomic.AtomicLong()
    private val localSidecar by lazy { LocalSidecarLyrics(applicationContext) }
    private val embeddedLyrics by lazy { EmbeddedLyricsReader(applicationContext) }
    private var pickLyricFor: String? = null
    private var radioOpen = false
    private var homeRequest: Job? = null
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
    }

    override fun onStop() {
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
                notice("没有读到有效的 LRC 时间轴歌词。")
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
        ui.update { it.copy(themeMode = theme, initialPage = savedPage, outputs = outputs()) }
        updateSystemBars(theme)
        setContent {
            val state = ui.collectAsStateWithLifecycle().value
            PrismNativeApp(state = state, onAction = ::handle)
        }
        diagnostics.record(NativeEvent.Started)
        connectivity.start()
        playback.connect()
        launchSafe("无法读取本地曲库。") {
            metadata = withContext(Dispatchers.IO) { runCatching { metadataStore.snapshot() }.getOrDefault(emptyMap()) }
            publishCatalog(catalog.snapshot())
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
                    refreshHome()
                    if (lastSearch.isNotBlank()) search(lastSearch)
                } else if (!available && wasAvailable) {
                    searchJob?.cancel()
                    homeRequest?.cancel()
                    albumRequest?.cancel()
                    ui.update { it.copy(onlineSearch = emptyList(), isSearching = false,
                        home = it.home.copy(loading = false)) }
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
                if (projectedQueueSource !== player.queue) {
                    projectedQueueSource = player.queue
                    projectedQueue = player.queue.map(::playbackUiTrack)
                }
                ui.update { it.copy(
                    current = track?.let(::playbackUiTrack), queue = projectedQueue,
                    playing = player.isPlaying, buffering = player.loading,
                    positionMs = player.positionMs, durationMs = player.durationMs,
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
                notice(result.warning ?: "已读取 ${result.imported} 首，${result.failed} 首未读取。")
            } finally { ui.update { it.copy(isImporting = false) } }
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
    }

    private fun refreshHome(explicitlyRetried: Boolean = false) {
        if ((!explicitlyRetried && !ui.value.onlineEnabled) || homeRequest?.isActive == true) return
        homeRequest = lifecycleScope.launch {
            ui.update { it.copy(home = it.home.copy(loading = true, message = null)) }
            when (val result = PublicHomeRepository(applicationContext).load(
                language = resources.configuration.locales[0]?.toLanguageTag().orEmpty().let {
                    when { it.startsWith("zh-Hant") || it in setOf("zh-TW", "zh-HK") -> "zh-Hant"
                        it.startsWith("zh") -> "zh-Hans"; else -> "en-US" }
                }, explicitlyRetried = explicitlyRetried
            )) {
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
                    ui.update { it.copy(home = it.home.copy(
                        today = result.data.trending?.let(::feature),
                        channels = result.data.channels.map(::feature), explore = result.data.explore.map(::feature),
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

    private fun publishRecommendations() {
        val feed = homeFeed ?: return
        val suggested = feed.recommendFrom((snapshot.favorites + history).distinctBy(CatalogTrack::id)).map(::uiTrack)
        ui.update { it.copy(home = it.home.copy(recommended = suggested)) }
    }

    private fun feature(section: PublicHomeSection) = PrismFeature(section.id, section.title, section.subtitle,
        section.tracks.firstNotNullOfOrNull(CatalogTrack::artworkUri), section.tracks.map(::uiTrack))

    private fun uiTrack(track: CatalogTrack) = PrismTrack(track.id, track.title, track.artist,
        metadata[track.id]?.album ?: track.album, metadata[track.id]?.artworkUri ?: track.artworkUri, track.durationMs, track.id in snapshot.favoriteIds, track.provider,
        isLocal = track.playbackUri?.startsWith("content:") == true,
        isPlayable = track.playbackUri?.let { !it.startsWith("https:") || ui.value.onlineEnabled } == true)

    private fun playbackUiTrack(track: PlaybackTrack) = lookup(track.id)?.let(::uiTrack) ?:
        PrismTrack(track.id, track.title, track.artist, track.album, track.artworkUri, track.durationMs)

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
        return PlaybackTrack(original.id, original.title, original.artist, original.album, uri,
            original.artworkUri, original.durationMs)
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
            durationMs = current?.durationMs ?: 0
        )) }
    }

    private fun handleRadio(action: PrismAction) {
        val controller = NativeStation.controller
        when (action) {
            PrismAction.RadioOpen, PrismAction.RadioRefresh -> {
                radioOpen = true
                if (ui.value.onlineEnabled) controller?.refresh()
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
            PrismAction.SearchLyrics -> notice("当前可导入本地 LRC 歌词；尚未配置在线歌词来源。")
            PrismAction.RefreshHome -> refreshHome(explicitlyRetried = true)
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
            PrismAction.RadioOpen, PrismAction.RadioRefresh, PrismAction.RadioStart, PrismAction.RadioStop,
            PrismAction.RadioRetry -> handleRadio(action)
        }
    }

    private fun showSources() = launchSafe("无法读取已授权的文件夹。") {
        val sources = catalog.sources()
        val dialog = AlertDialog.Builder(this)
            .setTitle("音乐位置")
            .setNegativeButton("关闭", null)
            .setPositiveButton("添加文件夹") { _, _ -> chooseFolder.launch(null) }
        if (sources.isEmpty()) dialog.setMessage("没有添加文件夹。单独导入的歌曲仍在曲库中。")
        else dialog.setItems(sources.map { it.displayName + if (it.hasPermission) "" else "（需重新授权）" }
            .toTypedArray()) { _, index ->
            val source = sources[index]
            AlertDialog.Builder(this)
                .setTitle(source.displayName)
                .setMessage("移除后不再扫描此文件夹。不会删除原文件。")
                .setNegativeButton("取消", null)
                .setNeutralButton("重新选择") { _, _ -> chooseFolder.launch(null) }
                .setPositiveButton("移除") { _, _ -> launchSafe("未能移除音乐位置。") {
                    publishCatalog(catalog.removeSource(source.id))
                } }
                .show()
        }
        if (!isFinishing) dialog.show()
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
        val dialog = AlertDialog.Builder(this).setTitle(track.title)
            .setMessage(listOf(
                "艺人：${track.artist.ifBlank { "未知" }}",
                "专辑：${track.album.ifBlank { "未知" }}",
                "时长：$duration",
                "来源：$source"
            ).joinToString("\n"))
            .setPositiveButton("关闭", null)
        if (track.isLocal && original != null) dialog.setNeutralButton("本机专辑与封面") { _, _ ->
            val ids = albumTracks(track.id)
            if (ids.isEmpty()) return@setNeutralButton
            AlertDialog.Builder(this).setTitle("仅修改本机曲库，不修改原文件")
                .setItems(arrayOf("编辑专辑名称", "从手机更换封面", "清除本机修改")) { _, which ->
                    when (which) {
                        0 -> {
                            val input = EditText(this).apply { setSingleLine(); setText(track.album) }
                            AlertDialog.Builder(this).setTitle("仅修改本机专辑名称").setView(input)
                                .setNegativeButton("取消", null).setPositiveButton("保存") { _, _ ->
                                    launchSafe("请填写有效的专辑名称。") {
                                        metadata = withContext(Dispatchers.IO) {
                                            metadataStore.renameAlbum(ids, input.text.toString())
                                            metadataStore.snapshot()
                                        }
                                        publishCatalog(snapshot)
                                    }
                                }.show()
                        }
                        1 -> {
                            pendingCoverTrack = track.id
                            chooseCover.launch(arrayOf("image/*"))
                        }
                        2 -> launchSafe("未能清除本机修改。") {
                            metadata = withContext(Dispatchers.IO) {
                                metadataStore.clear(ids)
                                metadataStore.snapshot()
                            }
                            publishCatalog(snapshot)
                        }
                    }
                }.setNegativeButton("取消", null).show()
        }
        dialog.show()
    }

    private fun albumTracks(id: String): List<String> {
        val selected = snapshot.tracks.firstOrNull { it.id == id } ?: return emptyList()
        val album = metadata[id]?.album ?: selected.album
        if (album.isBlank() || album in setOf("未知专辑", "Unknown Album")) return listOf(id)
        return snapshot.tracks.filter { (metadata[it.id]?.album ?: it.album) == album && it.artist == selected.artist }
            .map(CatalogTrack::id)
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

    private fun readLyricFile(uri: Uri): List<TimedLyric> {
        val input = contentResolver.openInputStream(uri) ?: return emptyList()
        return input.use {
            val bytes = ByteArrayOutputStream()
            val buffer = ByteArray(4096)
            while (true) {
                val count = it.read(buffer)
                if (count < 0) break
                if (bytes.size() + count > 512 * 1024) return emptyList()
                bytes.write(buffer, 0, count)
            }
            parseLrc(bytes.toString(Charsets.UTF_8.name()).removePrefix("\uFEFF"))
        }
    }

    private fun persistLyrics(id: String, lines: List<TimedLyric>) {
        val json = JSONArray()
        lines.forEach { line -> json.put(JSONObject().put("ms", line.startMs).put("text", line.text)) }
        lyricsPrefs.edit().putString("lines:$id", json.toString()).apply()
    }

    private fun applyLyrics(id: String?) {
        localLyricRequest?.cancel()
        val generation = lyricGeneration.incrementAndGet()
        val lines = id?.let { value -> runCatching {
            val json = JSONArray(lyricsPrefs.getString("lines:$value", "[]"))
            (0 until json.length()).map { i ->
                val row = json.getJSONObject(i)
                PrismLyric(row.getLong("ms"), row.getString("text"))
            }
        }.getOrNull() }.orEmpty()
        ui.update {
            it.copy(lyrics = lines, lyricOffsetMs = id?.let { value -> lyricsPrefs.getLong("offset:$value", 0) } ?: 0)
        }
        if (id == null || lyricsPrefs.contains("lines:$id")) return
        val uri = snapshot.tracks.firstOrNull { it.id == id }?.playbackUri
            ?: playback.state.value.currentTrack?.takeIf { it.id == id }?.uri ?: return
        if (!uri.startsWith("content://")) return
        localLyricRequest = lifecycleScope.launch {
            val isCurrent = { lyricGeneration.get() == generation }
            val embedded = embeddedLyrics.load(uri, isCurrent)
            val result = if (embedded is SidecarLyricsResult.Found) embedded else {
                if (!isCurrent()) return@launch
                localSidecar.load(uri, catalog.lyricTreeLocation(id), isCurrent)
            }
            if (result !is SidecarLyricsResult.Found || lyricGeneration.get() != generation ||
                activeLyricTrack != id || lyricsPrefs.contains("lines:$id")) return@launch
            ui.update { current ->
                current.copy(lyrics = result.lines.map { line -> PrismLyric(line.startMs, line.text) })
            }
        }
    }
}
