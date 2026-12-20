package io.github.shanbei2033.prismwave.nativeapp.ui

/** Presentation types only. These do not promise that a remote track is playable. */
enum class PrismThemeMode { System, Dark, Light }
enum class PrismPlaybackMode { SEQUENTIAL, SHUFFLE, REPEAT_ALL, REPEAT_ONE }
enum class PrismLyricAvailability {
    Idle, CheckingLocal, Searching, Offline, Retryable, PermissionDenied, RateLimited,
    ParseFailure, Ambiguous, NotFound
}
enum class PrismPage { Home, Search, Library, Playlists, More, Settings, OnlineSources, Radio, Favorites, Albums, Artists }

data class PrismLyricCredit(val sourceUrl: String, val contributor: String, val contributorUrl: String, val sourceName: String = "Unison")
data class PrismLyricWord(val startMs: Long, val endMs: Long, val text: String)
data class PrismLyric(val atMs: Long, val text: String, val translation: String? = null,
    val words: List<PrismLyricWord> = emptyList())
data class PrismTrack(
    val id: String,
    val title: String,
    val artist: String = "",
    val album: String = "",
    val artworkUri: String? = null,
    val durationMs: Long = 0,
    val isFavorite: Boolean = false,
    val sourceLabel: String? = null,
    val isPlayable: Boolean = true,
    val isLocal: Boolean = false,
    // Granted local document only. Never used as an artwork URL or for provider searches.
    val embeddedArtSource: String? = null
)
data class PrismPlaylist(
    val id: String,
    val title: String,
    val trackCount: Int,
    val artworkUri: String? = null,
    val tracks: List<PrismTrack> = emptyList(),
    val isSystem: Boolean = false,
    val collageTrackIds: List<String> = emptyList()
)
data class PrismFeature(
    val id: String,
    val title: String,
    val subtitle: String = "",
    val artworkUri: String? = null,
    val tracks: List<PrismTrack> = emptyList()
)
data class PrismHomeContent(
    val today: PrismFeature? = null,
    val recommended: List<PrismTrack> = emptyList(),
    val recommendationsFromLibrary: Boolean = false,
    val dailyAlbum: PrismFeature? = null,
    val channels: List<PrismFeature> = emptyList(),
    val explore: List<PrismFeature> = emptyList(),
    val loading: Boolean = false,
    val message: String? = null
)
data class PrismOutput(val id: String, val label: String, val selected: Boolean = false)
data class PrismMusicSourceUi(
    val name: String,
    val providers: List<String>,
    val enabled: Boolean,
    val builtIn: Boolean,
    val isLxScript: Boolean,
    val subscription: String? = null,
    val testStatus: String? = null,
    val testing: Boolean = false,
)
data class PrismUiState(
    val themeMode: PrismThemeMode = PrismThemeMode.Dark,
    val liquidGlass: Boolean = true,
    val initialPage: PrismPage? = null,
    val home: PrismHomeContent = PrismHomeContent(),
    val library: List<PrismTrack> = emptyList(),
    val playlists: List<PrismPlaylist> = emptyList(),
    val features: List<PrismFeature> = emptyList(),
    val onlineSearch: List<PrismTrack> = emptyList(),
    val onlineEnabled: Boolean = false,
    val isSearching: Boolean = false,
    val isImporting: Boolean = false,
    val current: PrismTrack? = null,
    val queue: List<PrismTrack> = emptyList(),
    val playing: Boolean = false,
    val buffering: Boolean = false,
    val positionMs: Long = 0,
    val canSeek: Boolean = false,
    val durationMs: Long = 0,
    val lyrics: List<PrismLyric> = emptyList(),
    val plainLyrics: List<String> = emptyList(),
    val lyricCredit: PrismLyricCredit? = null,
    val amllAvailable: Boolean = false,
    val amllEnabled: Boolean = false,
    val privateNetEaseAvailable: Boolean = false,
    val privateNetEaseEnabled: Boolean = false,
    val privateUnisonAvailable: Boolean = false,
    val privateUnisonEnabled: Boolean = false,
    val lyricAvailability: PrismLyricAvailability = PrismLyricAvailability.Idle,
    val onlineLyricsLoading: Boolean = false,
    val lyricOffsetMs: Long = 0,
    val error: String? = null,
    val notice: String? = null,
    val outputs: List<PrismOutput> = emptyList(),
    val cacheLimitGb: Double = 2.0,
    val cacheUsageText: String? = null,
    val shuffled: Boolean = false,
    val repeatMode: Int = 0,
    val playbackMode: PrismPlaybackMode = PrismPlaybackMode.SEQUENTIAL,
    val canSkipPrevious: Boolean = false,
    val canSkipNext: Boolean = false,
    val artistArtwork: Map<String, String> = emptyMap(),
    val radio: PrismRadioState = PrismRadioState(),
    val onlineQuality: String = "320k",
    val musicSources: List<PrismMusicSourceUi> = emptyList(),
    val testingAllSources: Boolean = false,
    val resolvingPlayback: Boolean = false,
    val resolvingTrackId: String? = null,
)

sealed interface PrismAction {
    data object RadioPreview : PrismAction
    data object RadioOpen : PrismAction
    data object RadioStart : PrismAction
    data object RadioStop : PrismAction
    data object RadioRetry : PrismAction
    data object RadioRefresh : PrismAction

    data class Play(val track: PrismTrack) : PrismAction
    data class PlayFromContext(val selectedId: String, val orderedTrackIds: List<String>) : PrismAction
    data class PlayAll(val tracks: List<PrismTrack>) : PrismAction
    data class Seek(val positionMs: Long) : PrismAction
    data class PlayQueueIndex(val index: Int) : PrismAction
    data class RemoveQueueIndex(val index: Int) : PrismAction
    data class MoveQueueEntry(val from: Int, val to: Int) : PrismAction
    data class Favorite(val track: PrismTrack) : PrismAction
    data class RemoveFromLibrary(val track: PrismTrack) : PrismAction
    data class ShowTrackInfo(val track: PrismTrack) : PrismAction
    data class Search(val query: String) : PrismAction
    data class SetTheme(val mode: PrismThemeMode) : PrismAction
    data class SetLiquidGlass(val enabled: Boolean) : PrismAction
    data class SetOnline(val enabled: Boolean) : PrismAction
    data class SetCacheLimit(val gb: Double) : PrismAction
    data class SetOutput(val id: String) : PrismAction
    data class SetLyricOffset(val offsetMs: Long) : PrismAction
    data class AddToQueue(val track: PrismTrack) : PrismAction
    data class AddToPlaylist(val playlistId: String, val track: PrismTrack) : PrismAction
    data class CreatePlaylist(val name: String) : PrismAction
    data class RemoveFromPlaylist(val playlistId: String, val trackId: String) : PrismAction
    data class MovePlaylistTrack(val playlistId: String, val from: Int, val to: Int) : PrismAction
    data class SetPlaylistCollage(val playlistId: String, val trackIds: List<String>) : PrismAction
    data class RenamePlaylist(val playlistId: String, val name: String) : PrismAction
    data class DeletePlaylist(val playlistId: String) : PrismAction
    data object TogglePlay : PrismAction
    data object Next : PrismAction
    data object Previous : PrismAction
    data object ToggleShuffle : PrismAction
    data object CycleRepeat : PrismAction
    data object CyclePlaybackMode : PrismAction
    data class EnrichVisible(val trackIds: List<String>) : PrismAction
    data class EditTrackMetadata(val track: PrismTrack) : PrismAction
    data class ChooseTrackCover(val track: PrismTrack) : PrismAction
    data object ImportFiles : PrismAction
    data object ImportFolder : PrismAction
    data object ManageSources : PrismAction
    data object Rescan : PrismAction
    data object ClearArtworkCache : PrismAction
    data object RetryArtwork : PrismAction
    data object ClearCache : PrismAction
    data object ExportLog : PrismAction
    data object LyricsOpened : PrismAction
    data object SearchLyrics : PrismAction
    data object ChooseLyrics : PrismAction
    data object RefreshHome : PrismAction
    data object RefreshRecommendations : PrismAction
    data object RetryPlayback : PrismAction
    data object DismissNotice : PrismAction
    data class SetOnlineQuality(val code: String) : PrismAction
    data class ToggleMusicSource(val name: String) : PrismAction
    data class RemoveMusicSource(val name: String) : PrismAction
    data class TestMusicSource(val name: String) : PrismAction
    data object TestAllMusicSources : PrismAction
    data object ImportMusicSource : PrismAction
    data class SubscribeMusicSource(val url: String) : PrismAction
}
