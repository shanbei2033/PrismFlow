package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal fun prismEffectiveLyricSources(state: PrismUiState, chinese: Boolean): List<PrismLyricSourceUi> {
    if (state.lyricSources.isNotEmpty()) {
        return state.lyricSources.filter { it.available }
    }
    return buildList {
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.AMLL,
                name = if (chinese) "AMLL 逐字歌词" else "AMLL Word-Synced",
                subtitle = if (chinese) "优先匹配 TTML 逐字时间轴" else "Prefer TTML word-by-word timelines",
                enabled = state.amllEnabled || !state.amllAvailable,
            ),
        )
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.LUNABEAT,
                name = if (chinese) "LunaBeat TTML 歌词库" else "LunaBeat TTML Hub",
                subtitle = if (chinese) "社区开源 TTML 逐字歌词与翻译" else "Community TTML word-synced lyrics",
                enabled = true,
            ),
        )
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.ZENNMN,
                name = if (chinese) "Zennmn AM 歌词库" else "Zennmn am-lyrics",
                subtitle = if (chinese) "Apple Music 社区 TTML 逐字镜像" else "Community Apple Music TTML mirror",
                enabled = true,
            ),
        )
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.NETEASE,
                name = if (chinese) "网易云歌词 (YRC/LRC)" else "NetEase Lyrics (YRC/LRC)",
                subtitle = if (chinese) "国内直连，支持逐字与中文翻译" else "Direct China routing with word timing & translations",
                enabled = state.privateNetEaseEnabled || !state.privateNetEaseAvailable,
            ),
        )
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.QQ,
                name = if (chinese) "QQ 音乐歌词 (LRC)" else "QQ Music Lyrics (LRC)",
                subtitle = if (chinese) "华语与流行公开 LRC 及翻译补充源" else "Public C-pop LRC & Chinese translation source",
                enabled = true,
            ),
        )
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.KUGOU,
                name = if (chinese) "酷狗歌词 (LRC)" else "Kugou Lyrics (LRC)",
                subtitle = if (chinese) "国内公开 LRC 歌词补充源" else "Public China LRC fallback source",
                enabled = true,
            ),
        )
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.LRCLIB,
                name = "LRCLIB",
                subtitle = if (chinese) "开源社区同步歌词库" else "Open community synced lyrics database",
                enabled = true,
            ),
        )
        add(
            PrismLyricSourceUi(
                id = PrismLyricSourceIds.GDSTUDIO,
                name = "GDStudio",
                subtitle = if (chinese) "仅作兜底备选歌词源" else "Fallback-only lyrics source",
                enabled = true,
            ),
        )
        if (state.privateUnisonAvailable) {
            add(
                PrismLyricSourceUi(
                    id = PrismLyricSourceIds.UNISON,
                    name = "Unison",
                    subtitle = if (chinese) "精选逐字歌词源" else "Curated word-timed lyrics",
                    enabled = state.privateUnisonEnabled,
                ),
            )
        }
    }
}

internal fun prismLyricsSettingsSummarySubtitle(
    state: PrismUiState,
    lyricSizeSp: Int,
    chinese: Boolean,
): String {
    val sources = prismEffectiveLyricSources(state, chinese)
    if (sources.isEmpty()) {
        return if (chinese) "歌词字号 ${lyricSizeSp} sp" else "Lyric size ${lyricSizeSp} sp"
    }
    val enabledCount = sources.count { it.enabled }
    return if (chinese) {
        "已启用 $enabledCount/${sources.size} 个来源 · ${lyricSizeSp} sp"
    } else {
        "$enabledCount/${sources.size} sources active · ${lyricSizeSp} sp"
    }
}

@Composable
internal fun PrismLyricsSettingsScreen(
    state: PrismUiState,
    bottom: Dp,
    action: (PrismAction) -> Unit,
    back: () -> Unit,
) {
    val isChinese = LocalPrismChinese.current
    val lyricSizeSp = rememberLyricSizeSp()
    val sources = remember(
        state.lyricSources,
        state.amllAvailable,
        state.amllEnabled,
        state.privateNetEaseAvailable,
        state.privateNetEaseEnabled,
        state.privateUnisonAvailable,
        state.privateUnisonEnabled,
        isChinese,
    ) {
        prismEffectiveLyricSources(state, isChinese)
    }
    val enabledCount = remember(sources) { sources.count { it.enabled } }

    LazyColumn(
        Modifier.fillMaxSize().testTag("prism_lyrics_settings_screen"),
        contentPadding = PaddingValues(bottom = bottom),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        item("lyrics-settings-title") {
            PageTitle(
                title = tr("歌词来源与显示", "Lyrics Sources & Display"),
                subtitle = tr(
                    "已启用 $enabledCount/${sources.size} 个在线歌词来源 · 本地与内嵌歌词始终优先",
                    "$enabledCount/${sources.size} online sources active · Local & embedded lyrics always checked first",
                ),
                back = back,
            )
        }

        item("lyrics-display-title") {
            SectionTitle(tr("歌词显示", "Display"))
        }

        item("lyrics-display-card") {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.62f))
                    .padding(vertical = 6.dp),
            ) {
                LyricSizeSetting()
                HorizontalDivider(
                    modifier = Modifier.padding(horizontal = 16.dp),
                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f),
                )
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 18.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        tr("预览效果", "Preview"),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    val previewSp = lyricSizeSp.coerceIn(20, 36)
                    Text(
                        tr("海风吹过灯塔的微光", "Ocean breeze across the lighthouse glow"),
                        fontSize = previewSp.sp,
                        lineHeight = (previewSp + 6).sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        tr("Ocean breeze across the lighthouse glow", "海风吹过灯塔的微光"),
                        fontSize = (previewSp / 2).coerceAtLeast(13).sp,
                        lineHeight = ((previewSp / 2).coerceAtLeast(13) + 5).sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }

        item("lyrics-sources-title") {
            SectionTitle(tr("在线歌词来源", "Online lyrics sources"))
        }

        if (!state.onlineEnabled) {
            item("lyrics-offline-note") {
                Text(
                    tr(
                        "当前处于离线状态，开关偏好会立即保存并在恢复联网后生效。",
                        "You’re currently offline. Your source preferences are saved and apply once reconnected.",
                    ),
                    Modifier.padding(horizontal = 22.dp),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        item("lyrics-sources-card") {
            Column(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.62f)),
            ) {
                sources.forEachIndexed { index, source ->
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 56.dp)
                            .testTag("prism_lyric_source_" + source.id)
                            .toggleable(
                                value = source.enabled,
                                role = Role.Switch,
                                onValueChange = { enabled ->
                                    action(PrismAction.ToggleLyricSource(source.id, enabled))
                                },
                            )
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                source.name,
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (source.subtitle.isNotBlank()) {
                                Text(
                                    source.subtitle,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        Switch(checked = source.enabled, onCheckedChange = null)
                    }
                    if (index < sources.lastIndex) {
                        HorizontalDivider(
                            modifier = Modifier.padding(horizontal = 16.dp),
                            color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.45f),
                        )
                    }
                }
            }
        }

        item("lyrics-sources-footnote") {
            Text(
                tr(
                    "播放歌曲时优先读取内嵌与本地 LRC 歌词；在线匹配会并行竞速，优先展示逐字歌词并自动补全外文中文翻译。",
                    "Embedded and local LRC files are checked first. Online sources race in parallel, preferring word-synced timelines with automatic Chinese translation backfill.",
                ),
                Modifier.padding(horizontal = 22.dp, vertical = 4.dp),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}
