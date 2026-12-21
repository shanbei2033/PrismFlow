package io.github.shanbei2033.prismwave.nativeapp.ui

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException

/** Activity-owned callbacks, composed under the same theme as the player.
 * A replacement is a new destination: an old sheet finishing dismissal cannot close it.
 */
internal class PrismPanelHost {
    private class Page(val render: @Composable (dismiss: () -> Unit) -> Unit)
    private var current by mutableStateOf<Page?>(null)
    val visible get() = current != null

    fun show(content: @Composable (dismiss: () -> Unit) -> Unit) {
        current = Page(content)
    }

    fun confirm(title: String, message: String, label: String, onConfirm: () -> Unit) {
        show { dismiss ->
            PrismConfirmSheet(title, message, label, dismiss) {
                dismiss()
                onConfirm()
            }
        }
    }

    @Composable
    fun Render() {
        val page = current ?: return
        key(page) {
            page.render { if (current === page) current = null }
        }
    }
}

@Composable
internal fun PanelDescription(text: String) {
    Text(text, modifier = Modifier.padding(horizontal = 22.dp, vertical = 6.dp),
        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
internal fun PanelActions(label: String, dismiss: () -> Unit, enabled: Boolean = true, submit: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        FilledTonalButton(onClick = dismiss, modifier = Modifier.weight(1f).heightIn(min = 48.dp)) {
            Text(tr("取消", "Cancel"))
        }
        Button(onClick = submit, enabled = enabled, modifier = Modifier.weight(1.35f).heightIn(min = 48.dp)) {
            Text(label)
        }
    }
}

@Composable
internal fun PrismConfirmSheet(title: String, detail: String, label: String, dismiss: () -> Unit, confirm: () -> Unit) {
    PrismSimpleSheet(title, dismiss) {
        PanelDescription(detail)
        PanelActions(label, dismiss, submit = confirm)
    }
}

@Composable
internal fun PrismTextEditor(
    title: String, label: String, initial: String, limit: Int, dismiss: () -> Unit, submit: (String) -> Unit,
) {
    var text by rememberSaveable(initial) { mutableStateOf(initial) }
    val trimmed = text.trim()
    val valid = trimmed.isNotEmpty() && trimmed.length <= limit && trimmed.none { it.isISOControl() }
    var saved by remember { mutableStateOf(false) }
    val save: () -> Unit = {
        if (valid && !saved) {
            saved = true
            submit(trimmed)
        }
    }
    PrismSimpleSheet(title, dismiss) {
        OutlinedTextField(
            value = text, onValueChange = { text = it.take(limit) }, singleLine = true,
            label = { Text(label) }, shape = RoundedCornerShape(16.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 6.dp),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { save() }),
        )
        PanelActions(tr("保存", "Save"), dismiss, valid, save)
    }
}

internal data class CoverPreview(
    val album: String,
    val credit: String,
    val path: String,
    val image: Bitmap,
    val artistName: String = "",
    val albumName: String = "",
)

/** This sheet owns the lookup job. A dismissed picker never reappears after an HTTP callback. */
@Composable
internal fun PrismOnlineCovers(
    title: String,
    dismiss: () -> Unit,
    fetch: suspend (publish: (CoverPreview) -> Unit) -> Boolean,
    choose: (CoverPreview) -> Unit,
) {
    var attempt by remember { mutableIntStateOf(0) }
    val previews = remember(attempt) { mutableStateListOf<CoverPreview>() }
    var loading by remember(attempt) { mutableStateOf(true) }
    var available by remember(attempt) { mutableStateOf(false) }
    var selected by remember { mutableStateOf(false) }
    LaunchedEffect(attempt) {
        available = try {
            fetch { previews.add(it) }
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (_: Exception) {
            false
        }
        loading = false
    }
    PrismSimpleSheet(tr("选择在线封面", "Choose online artwork"), dismiss) {
        PanelDescription(title)
        previews.forEach { item ->
            Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp).clip(RoundedCornerShape(16.dp))
                .clickable(enabled = !selected, role = Role.Button) {
                    if (!selected) {
                        selected = true
                        dismiss()
                        choose(item)
                    }
                }.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                val bitmap = remember(item.image) { item.image.asImageBitmap() }
                Image(bitmap, contentDescription = null,
                    modifier = Modifier.size(84.dp).clip(RoundedCornerShape(13.dp)), contentScale = ContentScale.Crop)
                Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                    Text(item.album, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(item.credit, style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                PrismGlyph(Glyph.Arrow, Modifier.size(18.dp), MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (loading) {
            Row(Modifier.padding(horizontal = 22.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Spacer(Modifier.width(12.dp))
                Text(tr("正在查找封面…", "Finding artwork…"))
            }
        } else {
            if (previews.isEmpty()) {
                PanelDescription(if (available) tr("没有找到匹配的封面。", "No matching artwork.")
                    else tr("暂时无法加载封面，请检查网络后重试。", "Artwork unavailable. Check your connection and try again."))
            }
            OptionRow(Glyph.Refresh, tr("重新查找", "Search again")) { attempt++ }
        }
    }
}

/**
 * Editable online lyric candidate picker with Title + Artist inputs, regular Search,
 * and 1-tap "Search by artist" for translated song titles whose original-language lyrics
 * are indexed under the artist's catalog.
 */
@Composable
internal fun PrismOnlineLyricPicker(
    initialTitle: String,
    initialArtist: String,
    candidates: List<PrismLyricCandidateUi>,
    loading: Boolean,
    error: String?,
    onSearch: (title: String, artist: String, artistOnly: Boolean) -> Unit,
    onSelect: (PrismLyricCandidateUi) -> Unit,
    dismiss: () -> Unit,
) {
    var titleText by rememberSaveable(initialTitle) { mutableStateOf(initialTitle) }
    var artistText by rememberSaveable(initialArtist) { mutableStateOf(initialArtist) }
    var artistOnlyActive by rememberSaveable(initialTitle, initialArtist) { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val trimmedTitle = titleText.trim()
    val trimmedArtist = artistText.trim()
    // Keep Search and Search-by-Artist tappable while loading so users can cancel slow auto-search immediately.
    val canSearch = trimmedTitle.isNotEmpty() || trimmedArtist.isNotEmpty()
    val canArtistOnly = trimmedArtist.isNotEmpty()

    val submitStandardSearch: () -> Unit = {
        if (canSearch) {
            focus.clearFocus()
            artistOnlyActive = trimmedTitle.isEmpty() && trimmedArtist.isNotEmpty()
            onSearch(trimmedTitle, trimmedArtist, artistOnlyActive)
        }
    }

    PrismSimpleSheet(tr("选择在线歌词", "選擇線上歌詞", "Choose online lyrics"), dismiss) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 4.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedTextField(
                value = titleText,
                onValueChange = { titleText = it.take(240) },
                singleLine = true,
                label = { Text(tr("歌名", "歌名", "Title")) },
                placeholder = { Text(tr("可输入原语言歌名", "可輸入原語言歌名", "Enter original title")) },
                trailingIcon = if (titleText.isNotBlank()) {
                    { IconTap(Glyph.Close, tr("清空", "清空", "Clear")) { titleText = "" } }
                } else null,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("prism_lyric_picker_title_input"),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { submitStandardSearch() }),
            )
            OutlinedTextField(
                value = artistText,
                onValueChange = { artistText = it.take(240) },
                singleLine = true,
                label = { Text(tr("艺人", "藝人", "Artist")) },
                placeholder = { Text(tr("输入歌手名称", "輸入歌手名稱", "Artist name")) },
                trailingIcon = if (artistText.isNotBlank()) {
                    { IconTap(Glyph.Close, tr("清空", "清空", "Clear")) { artistText = "" } }
                } else null,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("prism_lyric_picker_artist_input"),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { submitStandardSearch() }),
            )
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Button(
                    onClick = submitStandardSearch,
                    enabled = canSearch,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 46.dp)
                        .testTag("prism_lyric_picker_search_button"),
                ) {
                    Text(tr("搜索", "搜尋", "Search"), maxLines = 1)
                }
                FilledTonalButton(
                    onClick = {
                        if (canArtistOnly) {
                            focus.clearFocus()
                            artistOnlyActive = true
                            onSearch("", trimmedArtist, true)
                        }
                    },
                    enabled = canArtistOnly,
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier
                        .weight(1.35f)
                        .heightIn(min = 46.dp)
                        .testTag("prism_lyric_picker_artist_only_button"),
                ) {
                    Text(
                        tr("仅搜艺人歌词", "僅搜藝人歌詞", "Search by artist"),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }

        if (loading) {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 22.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Spacer(Modifier.width(12.dp))
                Text(
                    if (artistOnlyActive) {
                        tr("正在按艺人查找歌词…", "正在依藝人尋找歌詞…", "Searching artist lyrics…")
                    } else {
                        tr("正在查找在线歌词候选…", "正在尋找線上歌詞候選…", "Searching online lyric candidates…")
                    },
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
        } else if (candidates.isEmpty()) {
            PanelDescription(
                error?.takeIf(String::isNotBlank)
                    ?: tr(
                        "翻译歌名搜不到时，点「仅搜艺人歌词」或输入原语言歌名。",
                        "翻譯歌名搜不到時，點「僅搜藝人歌詞」或輸入原語言歌名。",
                        "If a translated title has no match, tap \"Search by artist\" or enter the original title.",
                    ),
            )
        } else {
            val currentLang = LocalPrismLanguage.current
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 4.dp)
                    .testTag("prism_lyric_picker_candidates"),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                candidates.forEach { item ->
                    val meta = buildList {
                        if (item.artist.isNotBlank()) add(item.artist)
                        if (item.album.isNotBlank() && item.album != item.title) add(item.album)
                    }.joinToString(" · ")
                    val syncBadge = when {
                        item.hasWordTiming -> tr("逐字", "逐字", "Word")
                        item.synced -> tr("同步", "同步", "Synced")
                        else -> tr("纯文本", "純文字", "Plain")
                    }
                    val sourceLabel = prismLyricSourceDisplayLabel(item.source, currentLang)
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f))
                            .clickable(role = Role.Button) {
                                dismiss()
                                onSelect(item)
                            }
                            .padding(horizontal = 14.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(
                                text = item.title.ifBlank { tr("未知曲目", "未知曲目", "Unknown track") },
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (meta.isNotBlank()) {
                                Text(
                                    text = meta,
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Row(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (sourceLabel.isNotBlank()) {
                                    LyricMetaPill(
                                        text = sourceLabel,
                                        highlight = false,
                                    )
                                }
                                LyricMetaPill(
                                    text = syncBadge,
                                    highlight = item.hasWordTiming,
                                )
                                if (item.durationMs > 0L) {
                                    Text(
                                        text = duration(item.durationMs),
                                        fontSize = 11.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                            if (item.previewLine.isNotBlank()) {
                                Text(
                                    text = item.previewLine,
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.86f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        Spacer(Modifier.width(8.dp))
                        PrismGlyph(Glyph.Arrow, Modifier.size(17.dp), MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

@Composable
private fun LyricMetaPill(text: String, highlight: Boolean) {
    val bg = if (highlight) {
        MaterialTheme.colorScheme.primary.copy(alpha = 0.16f)
    } else {
        MaterialTheme.colorScheme.onSurface.copy(alpha = 0.08f)
    }
    val fg = if (highlight) {
        MaterialTheme.colorScheme.primary
    } else {
        MaterialTheme.colorScheme.onSurfaceVariant
    }
    Box(
        Modifier
            .clip(RoundedCornerShape(6.dp))
            .background(bg)
            .padding(horizontal = 6.dp, vertical = 2.dp),
    ) {
        Text(
            text = text,
            fontSize = 10.sp,
            fontWeight = FontWeight.SemiBold,
            color = fg,
            maxLines = 1,
        )
    }
}

internal fun prismLyricSourceDisplayLabel(
    source: String,
    language: PrismAppLanguage,
): String = when (source.trim()) {
    "网易云音乐" -> PrismLocalization.translate("网易云音乐", "網易雲音樂", "NetEase Cloud Music", language)
    "QQ 音乐" -> PrismLocalization.translate("QQ 音乐", "QQ 音樂", "QQ Music", language)
    "酷狗音乐" -> PrismLocalization.translate("酷狗音乐", "酷狗音樂", "Kugou Music", language)
    else -> PrismLocalization.localizeZh(source, language)
}
