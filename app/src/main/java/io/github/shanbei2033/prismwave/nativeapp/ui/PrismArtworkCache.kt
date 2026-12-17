package io.github.shanbei2033.prismwave.nativeapp.ui

import android.content.Context
import android.text.format.Formatter
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import coil.imageLoader
import io.github.shanbei2033.prismwave.nativeapp.BuildConfig
import io.github.shanbei2033.prismwave.nativeapp.catalog.SupplementalArt
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** Never enumerate filesDir, the local catalog thumbnails, audio, lyrics, or document URIs. */
internal fun automaticImageFiles(root: File): List<File> {
    val name = Regex("""[a-f0-9]{64}\.jpg(?:\.(?:bak|new))?""")
    return listOf("artist-portraits-v1","album-art-enrichment-v1").flatMap { bucket ->
        val folder = File(root,bucket)
        if (folder.canonicalFile != File(root.canonicalFile,bucket)) return@flatMap emptyList()
        folder.listFiles().orEmpty().filter { child ->
            name.matches(child.name) && child.isFile && child.canonicalFile == File(folder.canonicalFile,child.name)
        }
    }
}

@OptIn(coil.annotation.ExperimentalCoilApi::class)
internal object ArtworkCache {
    val revision = MutableStateFlow(0)
    private val lock = Mutex()

    private fun bytes(app: Context) = automaticImageFiles(app.cacheDir).sumOf(File::length) +
        (app.imageLoader.diskCache?.size ?: 0L)
    suspend fun size(app: Context) = withContext(Dispatchers.IO) { bytes(app) }

    suspend fun clear(app: Context): Long = lock.withLock {
        withContext(Dispatchers.IO) {
            val before = bytes(app)
            automaticImageFiles(app.cacheDir).forEach { it.delete() }
            // Coil's disk cache here contains only remote images; files and content://
            // are decoded by its file/content fetchers, not written to the HTTP cache.
            app.imageLoader.diskCache?.clear()
            app.imageLoader.memoryCache?.let { memory ->
                memory.keys.filter { it.key.startsWith("https://") || it.key.startsWith("cover-pixels:") ||
                    it.key.contains("/artist-portraits-v1/") || it.key.contains("/album-art-enrichment-v1/")
                }.forEach { memory.remove(it) }
            }
            app.getSharedPreferences(ArtworkLookup.STORE,Context.MODE_PRIVATE).edit().clear().apply()
            ArtworkLookup.resetBackoff()
            revision.value += 1
            (before - bytes(app)).coerceAtLeast(0L)
        }
    }
}

@Composable
internal fun ArtworkSettings(action: (PrismAction)->Unit) {
    val app = LocalContext.current.applicationContext
    val revision by ArtworkCache.revision.collectAsState()
    val size by produceState<Long?>(null,revision) {
        value = try { ArtworkCache.size(app) } catch (_: java.io.IOException) { null }
    }
    var clearing by remember { mutableStateOf(false) }
    var optingIn by remember { mutableStateOf(false) }
    var extra by remember { mutableStateOf(SupplementalArt.enabled(app)) }
    Column {
        SectionTitle(tr("封面与头像","Covers and portraits"))
        if (BuildConfig.PERSONAL_ARTWORK) OptionRow(Glyph.Album,tr("备用图库","Additional artwork sources"),
            subtitle = if (extra) tr("已开启 · 网易云音乐、TheAudioDB","On · NetEase and TheAudioDB")
            else tr("未开启 · 私测版可选","Off · optional for private testing")) {
            if (extra) {
                SupplementalArt.setEnabled(app,false)
                extra = false
                action(PrismAction.RetryArtwork)
            } else optingIn = true
        }
        OptionRow(Glyph.Trash,tr("清除封面缓存","Clear cached artwork"),
            subtitle=size?.let { Formatter.formatFileSize(app,it) }) { clearing=true }
    }
    if (clearing) ConfirmDialog(tr("清除封面缓存？","Clear cached artwork?"),
        tr("只清除自动下载的封面和头像。手动换过的图片、歌曲和资料都会保留。",
            "Removes downloaded artwork only. Keeps your selections, edits and music."), { clearing=false }) {
        clearing=false
        action(PrismAction.ClearArtworkCache)
    }
    if (optingIn) ConfirmDialog(tr("允许使用备用图库？","Allow additional artwork sources?"),
        tr("已允许自动补齐资料时，网易云音乐会收到当前或可见歌曲的歌名和艺人；TheAudioDB 会收到艺人和专辑名。已允许在线头像时，TheAudioDB 可查询可见或选中的艺人。流派封面可用公开榜单信息查图。不发送文件、路径或整份曲库。图片权利归原权利人，仅供个人私测。再次点击可关闭。",
           "With metadata lookup allowed, NetEase receives the visible or current song’s title and artist; TheAudioDB receives artist and album. With portrait lookup allowed, TheAudioDB can receive a visible or selected artist. Public genre data can be matched too. No files, paths or library lists. Images belong to their rightsholders. Private testing only. Tap again to disable."), { optingIn=false }) {
        SupplementalArt.setEnabled(app,true)
        extra = SupplementalArt.enabled(app)
        optingIn=false
        ArtworkLookup.resetBackoff()
        action(PrismAction.RetryArtwork)
    }
}
