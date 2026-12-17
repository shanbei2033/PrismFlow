package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.TextButton
import androidx.compose.material3.Switch
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Used inside the playback-pager's empty-state surface; never reports a transient state as absence. */
@Composable
internal fun PrismLyricsEmpty(state: PrismUiState, action: (PrismAction) -> Unit) {
    if (state.current == null) {
        InlineState(tr("请先选择一首歌", "Choose a song first"),
            tr("播放后会显示这首歌的歌词。", "Lyrics appear here for the current song."), Glyph.Lyrics)
        return
    }
    when (state.lyricAvailability) {
        PrismLyricAvailability.Idle,
        PrismLyricAvailability.CheckingLocal -> InlineState(tr("正在读取歌词…", "Reading lyrics…"),
            tr("先检查内嵌歌词和本地 LRC。", "Checking embedded lyrics and local LRC first."), Glyph.Lyrics)
        PrismLyricAvailability.AwaitingConsent -> InlineState(tr("自动匹配歌词", "Automatic lyrics"),
            tr("未读到本地歌词时，只将当前歌曲的歌名及可用的艺人、专辑、时长发送给 LRCLIB，不会上传文件。",
                "If local lyrics are missing, only this song's title and available artist, album and duration go to LRCLIB. Files are never uploaded."),
            Glyph.Lyrics, tr("启用自动查找", "Enable automatic lookup")) {
                action(PrismAction.SetAutomaticOnlineLyrics(true))
            }
        PrismLyricAvailability.Searching -> InlineState(tr("正在查找歌词…", "Searching for lyrics…"),
            tr("正在核对这首歌及其版本。", "Matching this song and recording."), Glyph.Lyrics)
        PrismLyricAvailability.Offline -> InlineState(tr("离线，暂时无法查找", "Offline, unable to look up"),
            tr("联网后会继续查找，也可以先导入本地歌词。", "Lookup resumes online; you can also import a local file."),
            Glyph.Lyrics, tr("导入本地歌词", "Import lyrics")) { action(PrismAction.ChooseLyrics) }
        PrismLyricAvailability.Retryable -> InlineState(tr("歌词暂时没查完", "Lyrics lookup is incomplete"),
            tr("读取或在线查询未完成，不代表这首歌没有歌词。", "A local read or online request did not finish. Lyrics may still be available."),
            Glyph.Lyrics, tr("重试", "Retry")) { action(PrismAction.SearchLyrics) }
        PrismLyricAvailability.Ambiguous -> InlineState(tr("还没配准这首歌", "Recording not matched yet"),
            tr("缺少歌曲信息或有多个版本，可补齐歌名、艺人或导入本地歌词。",
                "Track details are incomplete or several recordings match. Add the artist or import a lyric file."),
            Glyph.Lyrics, tr("导入本地歌词", "Import lyrics")) { action(PrismAction.ChooseLyrics) }
        PrismLyricAvailability.NotFound -> InlineState(tr("可用来源未找到歌词", "No match in available sources"),
            tr("已查完可用来源。你可以导入本地歌词。", "The available sources have been checked. You can import a lyric file."),
            Glyph.Lyrics, tr("导入本地歌词", "Import lyrics")) { action(PrismAction.ChooseLyrics) }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun PrismPlainLyrics(lines: List<String>, tools: () -> Unit, credit: PrismLyricCredit?, size: Int) {
    val heading = tr("纯文本歌词", "Plain-text lyrics")
    val toolsLabel = tr("歌词工具", "Lyric tools")
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 24.dp, end = 24.dp, top = 30.dp, bottom = 84.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            Text(heading, modifier = Modifier.padding(bottom = 4.dp),
                style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        itemsIndexed(lines, key = { i, _ -> i }) { _, line ->
            Text(line, modifier = Modifier.fillMaxWidth().combinedClickable(onClick = tools,
                onLongClick = tools, onLongClickLabel = toolsLabel),
                fontSize = size.sp, lineHeight = (size + 8).sp, fontWeight = FontWeight.SemiBold,
                color = Color.White)
        }
        if (credit != null) item { PrismLyricsCredit(credit) }
    }
}

@Composable
internal fun PrismPrivateUnisonSetting(state: PrismUiState, action: (PrismAction) -> Unit) {
    if (!state.privateUnisonAvailable) return
    Row(Modifier.fillMaxWidth().toggleable(value = state.privateUnisonEnabled, role = Role.Switch,
        onValueChange = { action(PrismAction.SetPrivateUnisonLyrics(it)) }).padding(vertical = 11.dp, horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(tr("Unison 备用歌词（私人试用）", "Unison fallback (personal testing)"))
            Text(tr("需启用自动查找。仅发送当前歌曲资料，不发文件。", "Requires automatic lookup. Shares only current song metadata, never files."),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked = state.privateUnisonEnabled, onCheckedChange = null)
    }
}

@Composable
internal fun PrismLyricsCredit(credit: PrismLyricCredit) {
    val uri = LocalUriHandler.current
    Column(Modifier.fillMaxWidth().padding(top = 10.dp)) {
        TextButton(onClick = { runCatching { uri.openUri(credit.sourceUrl) } }) {
            Text(tr("歌词来自 ", "Lyrics from ") + credit.sourceName, color = Color.White)
        }
        TextButton(onClick = { runCatching { uri.openUri(credit.contributorUrl) } }) {
            Text(tr("提交者：", "Submitted by: ") + credit.contributor, color = Color.White)
        }
    }
}

@Composable
internal fun PrismAmllSetting(state: PrismUiState, action: (PrismAction) -> Unit) {
    if (!state.amllAvailable) return
    Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp)
        .toggleable(value = state.amllEnabled, role = Role.Switch,
            onValueChange = { action(PrismAction.SetAmllLyrics(it)) })
        .padding(vertical = 11.dp, horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(tr("AMLL 逐字歌词", "AMLL word-synced lyrics"))
            Text(tr("缺少本地逐字歌词时，自动查找社区制作的时间轴。",
                "Look up community timing when the current song has no local word sync."),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked = state.amllEnabled, onCheckedChange = null)
    }
}

@Composable
internal fun PrismPrivateNetEaseSetting(state: PrismUiState, action: (PrismAction) -> Unit) {
    if (!state.privateNetEaseAvailable) return
    Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp)
        .toggleable(value = state.privateNetEaseEnabled, role = Role.Switch,
            onValueChange = { action(PrismAction.SetPrivateNetEaseLyrics(it)) })
        .padding(vertical = 11.dp, horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(tr("网易云音乐歌词", "NetEase Cloud Music lyrics"))
            Text(tr("优先查找当前歌曲的逐字歌词，与 LRCLIB 自动配合。",
                "Prioritize word timing for the current song alongside LRCLIB."),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked = state.privateNetEaseEnabled, onCheckedChange = null)
    }
}
