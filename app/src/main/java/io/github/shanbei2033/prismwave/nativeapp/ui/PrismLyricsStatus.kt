package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.TextButton
import androidx.compose.ui.platform.LocalUriHandler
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
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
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
    val shadowRadius = with(LocalDensity.current) { 2.5.dp.toPx() }
    val textShadow = remember(shadowRadius) {
        Shadow(Color.Black.copy(alpha = .42f), Offset(0f, 1.5f), shadowRadius * 1.4f)
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 24.dp, end = 24.dp, top = 30.dp, bottom = 84.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            Text(heading, modifier = Modifier.padding(bottom = 4.dp),
                style = MaterialTheme.typography.labelMedium.copy(shadow = textShadow),
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        itemsIndexed(lines, key = { i, _ -> i }) { _, line ->
            Text(line, modifier = Modifier.fillMaxWidth().combinedClickable(onClick = tools,
                onLongClick = tools, onLongClickLabel = toolsLabel),
                fontSize = size.sp, lineHeight = (size + 8).sp, fontWeight = FontWeight.SemiBold,
                color = Color.White, style = TextStyle(shadow = textShadow))
        }
        if (credit != null) item { PrismLyricsCredit(credit) }
    }
}

@Composable
internal fun PrismLyricsCredit(credit: PrismLyricCredit) {
    val uri = LocalUriHandler.current
    val shadowRadius = with(LocalDensity.current) { 2.5.dp.toPx() }
    val creditShadow = remember(shadowRadius) {
        Shadow(Color.Black.copy(alpha = .40f), Offset(0f, 1f), shadowRadius)
    }
    Column(Modifier.fillMaxWidth().padding(top = 10.dp)) {
        TextButton(onClick = { runCatching { uri.openUri(credit.sourceUrl) } }) {
            Text(tr("歌词来自 ", "Lyrics from ") + credit.sourceName, color = Color.White, style = TextStyle(shadow = creditShadow))
        }
        TextButton(onClick = { runCatching { uri.openUri(credit.contributorUrl) } }) {
            Text(tr("提交者：", "Submitted by: ") + credit.contributor, color = Color.White, style = TextStyle(shadow = creditShadow))
        }
    }
}
