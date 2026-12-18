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

internal const val ONLINE_MATERIALS_PRIVACY_ZH =
    "缺少本地资料时，会自动匹配曲目信息、封面、艺人头像和计时歌词。为匹配用途，相关来源可能接收当前或可见曲目的歌名、艺人、专辑及时长；网易云歌词查询还可能接收网易云曲目 ID；AMLL 查询还可能使用已有的 QQ MID、网易云 ID 或 ISRC。各字段只会发送给确实需要它的来源。来源类别：曲目元数据与封面（MusicBrainz、Deezer，以及获准私测中的网易云／TheAudioDB）；艺人头像（网易云、Deezer，以及获准私测中的 TheAudioDB）；计时歌词（LRCLIB，以及获准私测中的网易云、AMLL、Unison）。不会上传音频、文件名、路径或整份曲库，诊断也不会记录具体查询值。联网会产生流量并遵守各来源条款；本地标签和手动修改优先，失败时保留现有资料。"
internal const val ONLINE_MATERIALS_PRIVACY_EN =
    "When local materials are missing, lookups automatically match track metadata, covers, artist portraits, and timed lyrics. For matching, applicable providers may receive the current or visible track’s title, artist, album, and duration; NetEase lyric lookups may also receive the NetEase track ID; AMLL may additionally use an available QQ MID, NetEase ID, or ISRC. Each field is sent only to sources that need it. Provider categories: metadata and covers (MusicBrainz and Deezer, plus NetEase/TheAudioDB artwork in authorized personal builds); artist portraits (NetEase and Deezer, plus TheAudioDB in authorized personal builds); timed lyrics (LRCLIB, plus NetEase, AMLL, and Unison in authorized personal builds). Audio, filenames, paths, and the full library are never uploaded, and diagnostics never store query values. Lookups use network data and follow each source’s terms. Local tags and manual edits take priority; failures keep existing data."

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
            tr("在线资料查询已关闭。可在设置的「在线资料」中统一启用。",
                "Online lookup is off. Enable it in Settings → Online Materials."), Glyph.Lyrics)
        PrismLyricAvailability.Searching -> InlineState(tr("正在查找歌词…", "Searching for lyrics…"),
            tr("正在核对这首歌及其版本。", "Matching this song and recording."), Glyph.Lyrics)
        PrismLyricAvailability.Offline -> InlineState(tr("离线，暂时无法查找", "Offline, unable to look up"),
            tr("联网后会继续查找，也可以先导入本地歌词。", "Lookup resumes online; you can also import a local file."),
            Glyph.Lyrics, tr("导入本地歌词", "Import lyrics")) { action(PrismAction.ChooseLyrics) }
        PrismLyricAvailability.Retryable -> InlineState(tr("歌词暂时没查完", "Lyrics lookup is incomplete"),
            tr("读取或在线查询未完成，不代表这首歌没有歌词。", "A local read or online request did not finish. Lyrics may still be available."),
            Glyph.Lyrics, tr("重试", "Retry")) { action(PrismAction.SearchLyrics) }
        PrismLyricAvailability.PermissionDenied -> InlineState(tr("来源拒绝了查询", "Provider denied the request"),
            tr("此来源返回权限拒绝；现有本地歌词与资料保持不变。", "A source denied access. Existing local lyrics and metadata remain unchanged."), Glyph.Lyrics,
            tr("导入本地歌词", "Import lyrics")) { action(PrismAction.ChooseLyrics) }
        PrismLyricAvailability.RateLimited -> InlineState(tr("来源暂时限流", "Provider rate limited"),
            tr("已尊重来源的限流等待，不会自动重试；稍后可手动查询。", "The provider’s rate limit is respected. No automatic retry is scheduled; try manually later."), Glyph.Lyrics,
            tr("稍后重试", "Try later")) { action(PrismAction.SearchLyrics) }
        PrismLyricAvailability.ParseFailure -> InlineState(tr("来源响应无法解析", "Provider response could not be parsed"),
            tr("响应格式异常，不代表没有歌词；本地内容未更改。", "The response format was invalid, not a confirmed miss. Local content is unchanged."), Glyph.Lyrics,
            tr("重试", "Retry")) { action(PrismAction.SearchLyrics) }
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
internal fun PrismOnlineMaterialsSetting(state: PrismUiState, action: (PrismAction) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 22.dp).toggleable(
        value = state.onlineMaterialsEnabled, role = Role.Switch,
        onValueChange = { action(PrismAction.SetOnlineMaterials(it)) }
    ).padding(vertical = 9.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(if (state.onlineMaterialsEnabled) tr("自动查找已开启", "Automatic lookup is on")
                else tr("自动查找已关闭", "Automatic lookup is off"), fontWeight = FontWeight.SemiBold)
            Text(tr(ONLINE_MATERIALS_PRIVACY_ZH, ONLINE_MATERIALS_PRIVACY_EN),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(checked = state.onlineMaterialsEnabled, onCheckedChange = null)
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
