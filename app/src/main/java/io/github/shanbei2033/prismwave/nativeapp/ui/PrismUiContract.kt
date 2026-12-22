package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.runtime.Immutable
import org.json.JSONObject
import java.util.Locale

/** Presentation types only. These do not promise that a remote track is playable. */
enum class PrismThemeMode { System, Dark, Light }

enum class PrismAppLanguage(val tag: String) {
    System("system"),
    ZhHans("zh-Hans"),
    ZhHant("zh-Hant"),
    En("en");

    companion object {
        fun fromTag(raw: String?): PrismAppLanguage {
            val normalized = raw?.trim().orEmpty()
            if (normalized.isEmpty()) return System
            entries.firstOrNull { it.tag.equals(normalized, ignoreCase = true) }?.let { return it }
            entries.firstOrNull { it.name.equals(normalized, ignoreCase = true) }?.let { return it }
            val lower = normalized.lowercase(Locale.ROOT)
            return when {
                lower == "system" || lower == "auto" -> System
                lower.startsWith("en") -> En
                lower.startsWith("zh") && lower.contains("hans") -> ZhHans
                lower.startsWith("zh") && (
                    lower.contains("hant") ||
                        lower.contains("tw") ||
                        lower.contains("hk") ||
                        lower.contains("mo")
                    ) -> ZhHant
                lower.startsWith("zh") -> ZhHans
                else -> System
            }
        }
    }
}
enum class PrismPlaybackMode { SEQUENTIAL, SHUFFLE, REPEAT_ALL, REPEAT_ONE }
enum class PrismLyricAvailability {
    Idle, CheckingLocal, Searching, Offline, Retryable, PermissionDenied, RateLimited,
    ParseFailure, Ambiguous, NotFound
}
enum class PrismPage { Home, Search, Library, Playlists, More, Settings, OnlineSources, Equalizer, LyricsSettings, Radio, Favorites, Albums, Artists }

object PrismLyricSourceIds {
    const val AMLL = "amll"
    const val LUNABEAT = "lunabeat"
    const val ZENNMN = "zennmn"
    const val NETEASE = "netease"
    const val QQ = "qq"
    const val KUGOU = "kugou"
    const val LRCLIB = "lrclib"
    const val GDSTUDIO = "gdstudio"
    const val UNISON = "unison"
}

@Immutable
data class PrismLyricSourceUi(
    val id: String,
    val name: String,
    val subtitle: String,
    val enabled: Boolean,
    val available: Boolean = true,
)

@Immutable
data class EqualizerPresetUi(
    val name: String,
    val gains: List<Int>,
    val builtIn: Boolean = false,
)

object EqualizerDefaults {
    const val BAND_COUNT = 10
    const val MIN_GAIN_DB = -12
    const val MAX_GAIN_DB = 12
    const val MAX_NAME_LENGTH = 24
    const val MAX_SHARE_CODE_LENGTH = 512
    const val SHARE_PREFIX = "PW-EQ1:"

    val FREQUENCIES_HZ: List<Int> = listOf(31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000)
    val FLAT_GAINS: List<Int> = List(BAND_COUNT) { 0 }
    val BUILT_IN_PRESETS: List<EqualizerPresetUi> = listOf(
        EqualizerPresetUi("平直", listOf(0, 0, 0, 0, 0, 0, 0, 0, 0, 0), builtIn = true),
        EqualizerPresetUi("低音增强", listOf(6, 5, 3, 1, 0, 0, 0, 0, 0, 0), builtIn = true),
        EqualizerPresetUi("清晰人声", listOf(-3, -2, -1, 0, 2, 3, 4, 2, 0, -1), builtIn = true),
        EqualizerPresetUi("流行", listOf(-1, 1, 2, 2, 1, 0, 2, 3, 2, 1), builtIn = true),
        EqualizerPresetUi("摇滚", listOf(4, 3, 2, 0, -2, -1, 1, 3, 4, 3), builtIn = true),
        EqualizerPresetUi("古典", listOf(3, 2, 1, 0, -1, -1, 0, 1, 2, 3), builtIn = true),
    )

    fun isValidGains(gains: List<Int>): Boolean =
        gains.size == BAND_COUNT && gains.all { it in MIN_GAIN_DB..MAX_GAIN_DB }

    fun normalizedGains(gains: List<Int>): List<Int> =
        List(BAND_COUNT) { index -> (gains.getOrNull(index) ?: 0).coerceIn(MIN_GAIN_DB, MAX_GAIN_DB) }

    fun isValidPresetName(name: String): Boolean =
        name.length in 1..MAX_NAME_LENGTH && name.trim() == name && name.none { it.isISOControl() }

    /** Outputs exact Desktop PrismWave format: `PW-EQ1:{"Name":"...","Gains":[...]}`. */
    fun encodeShareCode(name: String, gains: List<Int>): String {
        val safeName = name.trim().filterNot { it.isISOControl() }.take(MAX_NAME_LENGTH).ifEmpty { "自定义" }
        val safeGains = normalizedGains(gains)
        val escapedName = buildString(safeName.length + 4) {
            for (ch in safeName) {
                when (ch) {
                    '"' -> append("\\\"")
                    '\\' -> append("\\\\")
                    '\b' -> append("\\b")
                    '\u000C' -> append("\\f")
                    '\n' -> append("\\n")
                    '\r' -> append("\\r")
                    '\t' -> append("\\t")
                    else -> append(ch)
                }
            }
        }
        return "$SHARE_PREFIX{\"Name\":\"$escapedName\",\"Gains\":[${safeGains.joinToString(",")}]}"
    }

    /** Parses Desktop PrismWave `PW-EQ1:` share codes safely (accepts PascalCase and camelCase keys). */
    fun parseShareCode(code: String?): EqualizerPresetUi? {
        if (code == null || code.length > MAX_SHARE_CODE_LENGTH) return null
        val trimmed = code.trim()
        if (!trimmed.startsWith(SHARE_PREFIX)) return null
        val payload = trimmed.substring(SHARE_PREFIX.length)
        return try {
            val obj = JSONObject(payload)
            val rawName = when {
                obj.has("Name") && !obj.isNull("Name") -> obj.opt("Name") as? String
                obj.has("name") && !obj.isNull("name") -> obj.opt("name") as? String
                else -> null
            } ?: return null
            if (!isValidPresetName(rawName)) return null
            val rawGains = obj.optJSONArray("Gains") ?: obj.optJSONArray("gains") ?: return null
            if (rawGains.length() != BAND_COUNT) return null
            val parsedGains = ArrayList<Int>(BAND_COUNT)
            for (i in 0 until BAND_COUNT) {
                val item = rawGains.opt(i)
                val gain = when (item) {
                    is Int -> item
                    is Long -> if (item in MIN_GAIN_DB..MAX_GAIN_DB) item.toInt() else return null
                    is Double -> if (item.isFinite() && item == kotlin.math.truncate(item)) item.toInt() else return null
                    else -> return null
                }
                if (gain !in MIN_GAIN_DB..MAX_GAIN_DB) return null
                parsedGains.add(gain)
            }
            EqualizerPresetUi(name = rawName, gains = parsedGains, builtIn = false)
        } catch (_: Exception) {
            null
        }
    }
}

@Immutable
data class EqualizerState(
    val enabled: Boolean = false,
    val gains: List<Int> = EqualizerDefaults.FLAT_GAINS,
    val builtInPresets: List<EqualizerPresetUi> = EqualizerDefaults.BUILT_IN_PRESETS,
    val customPresets: List<EqualizerPresetUi> = emptyList(),
)

enum class NetEaseAccountStatus {
    SignedOut,
    QrLoading,
    WaitingForScan,
    Scanned,
    Expired,
    Authenticated,
    Error,
}

@Immutable
data class NetEaseAccountUiState(
    val status: NetEaseAccountStatus = NetEaseAccountStatus.SignedOut,
    val nickname: String = "",
    val avatarUrl: String? = null,
    val isVip: Boolean = false,
    val qrUrl: String? = null,
    val qrStatusText: String? = null,
    val errorMessage: String? = null,
    val refreshing: Boolean = false,
    val submittingCookie: Boolean = false,
) {
    val isAuthenticated: Boolean get() = status == NetEaseAccountStatus.Authenticated
}

@Immutable
data class PrismLyricCandidateUi(
    val id: String,
    val title: String,
    val artist: String,
    val album: String = "",
    val source: String = "",
    val durationMs: Long = 0L,
    val hasWordTiming: Boolean = false,
    val synced: Boolean = true,
    val previewLine: String = "",
)

@Immutable
data class PrismLyricCredit(val sourceUrl: String, val contributor: String, val contributorUrl: String, val sourceName: String = "Unison")
@Immutable
data class PrismLyricWord(val startMs: Long, val endMs: Long, val text: String)
@Immutable
data class PrismLyric(val atMs: Long, val text: String, val translation: String? = null,
    val words: List<PrismLyricWord> = emptyList())
@Immutable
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
    val isSavedOnline: Boolean = false,
    // Granted local document only. Never used as an artwork URL or for provider searches.
    val embeddedArtSource: String? = null
)
@Immutable
data class PrismPlaylist(
    val id: String,
    val title: String,
    val trackCount: Int,
    val artworkUri: String? = null,
    val tracks: List<PrismTrack> = emptyList(),
    val isSystem: Boolean = false,
    val collageTrackIds: List<String> = emptyList()
)
@Immutable
data class PrismFeature(
    val id: String,
    val title: String,
    val subtitle: String = "",
    val artworkUri: String? = null,
    val tracks: List<PrismTrack> = emptyList()
)
@Immutable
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
@Immutable
data class PrismOutput(val id: String, val label: String, val selected: Boolean = false)
@Immutable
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
/** Auto-dismiss timeout for transient top notice banners. */
internal const val PRISM_NOTICE_AUTO_DISMISS_MS = 1_800L

@Immutable
data class PrismUiState(
    val themeMode: PrismThemeMode = PrismThemeMode.Dark,
    val appLanguage: PrismAppLanguage = PrismAppLanguage.System,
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
    val noticeId: Long = 0L,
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
    val equalizer: EqualizerState = EqualizerState(),
    val netEaseAccount: NetEaseAccountUiState = NetEaseAccountUiState(),
    val lyricSources: List<PrismLyricSourceUi> = emptyList(),
    val savedOnlineIds: Set<String> = emptySet(),
    val lyricCandidates: List<PrismLyricCandidateUi> = emptyList(),
    val lyricCandidatesLoading: Boolean = false,
    val lyricCandidatesError: String? = null,
)

sealed interface PrismAction {
    data object RadioPreview : PrismAction
    data object RadioOpen : PrismAction
    data object RadioStart : PrismAction
    data object RadioStop : PrismAction
    data object RadioRetry : PrismAction
    data object RadioRefresh : PrismAction
    data class SelectRadioChannel(val channelId: String) : PrismAction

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
    data class SetLanguage(val language: PrismAppLanguage) : PrismAction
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
    data class SearchLyricsCustom(
        val title: String,
        val artist: String,
        val artistOnly: Boolean = false,
    ) : PrismAction
    data class SelectLyricCandidate(val candidateId: String) : PrismAction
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

    // 10-Band Equalizer (Windows PrismWave parity)
    data class SetEqualizerEnabled(val enabled: Boolean) : PrismAction
    data class SetEqualizerGains(val gains: List<Int>) : PrismAction
    data class SaveEqualizerPreset(val name: String, val gains: List<Int>) : PrismAction
    data class DeleteEqualizerPreset(val name: String) : PrismAction
    data class ImportEqualizerPresetCode(val code: String) : PrismAction

    // NetEase Cloud Music Account (VIP priority QR + Cookie login)
    data object StartNetEaseQrLogin : PrismAction
    data object CancelNetEaseQrLogin : PrismAction
    data class LoginNetEaseCookie(val rawCookie: String) : PrismAction
    data object RefreshNetEaseAccount : PrismAction
    data object SignOutNetEase : PrismAction

    // Online Lyrics Sources Settings
    data class ToggleLyricSource(val id: String, val enabled: Boolean) : PrismAction

    // Online-to-Library Persistence
    data class ToggleSaveToLibrary(val track: PrismTrack) : PrismAction
}
