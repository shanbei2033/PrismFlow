package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
private fun radioChannelName(state: PrismRadioState): String =
    tr(state.channelNameZhHans, state.channelNameZhHant, state.channelNameEn)

@Composable
private fun radioChannelTagline(state: PrismRadioState): String =
    tr(state.channelTaglineZhHans, state.channelTaglineZhHant, state.channelTaglineEn)

@Composable
private fun radioDaypartLabel(daypartKey: String?): String? = when (daypartKey?.trim()?.lowercase(java.util.Locale.ROOT)) {
    "morning" -> tr("早安时段", "早安時段", "Morning")
    "afternoon" -> tr("午后时段", "午後時段", "Afternoon")
    "evening" -> tr("傍晚通勤", "傍晚通勤", "Evening")
    "latenight" -> tr("深夜微醺", "深夜微醺", "Late Night")
    else -> null
}

private val DefaultRadioChannelsUi = listOf(
    PrismRadioChannelUi(
        id = "curated-fm",
        nameZhHans = "精选综合 FM",
        nameZhHant = "精選綜合 FM",
        nameEn = "Curated FM",
        taglineZhHans = "随北京时间变换早午晚与深夜氛围",
        taglineZhHant = "隨北京時間變換早午晚與深夜氛圍",
        taglineEn = "Daypart-curated vibes all day long",
        usesDayparts = true,
    ),
    PrismRadioChannelUi(
        id = "cpop-fm",
        nameZhHans = "华语金曲 FM",
        nameZhHant = "華語金曲 FM",
        nameEn = "Mandopop & Cantopop FM",
        taglineZhHans = "高口碑耐听华语与港乐经典",
        taglineZhHant = "高口碑耐聽華語與港樂經典",
        taglineEn = "Timeless Mandopop & Cantopop classics",
        usesDayparts = false,
    ),
    PrismRadioChannelUi(
        id = "western-fm",
        nameZhHans = "欧美流行 FM",
        nameZhHant = "歐美流行 FM",
        nameEn = "Global Pop & Classics FM",
        taglineZhHans = "高辨识度欧美流行与经典热单",
        taglineZhHant = "高辨識度歐美流行與經典熱單",
        taglineEn = "Iconic global pop & timeless hits",
        usesDayparts = false,
    ),
    PrismRadioChannelUi(
        id = "night-citypop-fm",
        nameZhHans = "深夜微醺 FM",
        nameZhHant = "深夜微醺 FM",
        nameEn = "Late Night & CityPop FM",
        taglineZhHans = "CityPop、日系精选与深夜 R&B 氛围",
        taglineZhHant = "CityPop、日系精選與深夜 R&B 氛圍",
        taglineEn = "CityPop, J-Pop gems & late-night R&B",
        usesDayparts = false,
    ),
)

/** The Home shortcut never starts audio without an explicit Play tap. */
@Composable
internal fun HomeRadioCard(state: PrismRadioState, action: (PrismAction) -> Unit, open: () -> Unit) {
    val controls = radioControls(state)
    val description = if (controls.showSchedule) {
        val trackTitle = state.title?.takeIf(String::isNotBlank)
        val artist = state.subtitle?.takeIf(String::isNotBlank)
        if (controls.phase == RadioPhase.PlaybackFailed) {
            val unavailable = tr("暂无可用音源", "暫無可用音源", "Track unavailable")
            if (trackTitle != null) "$trackTitle · $unavailable" else unavailable
        } else when {
            trackTitle != null && artist != null -> "$trackTitle · $artist"
            trackTitle != null -> trackTitle
            else -> null
        }
    } else null
    val shape = RoundedCornerShape(18.dp)
    val title = radioChannelName(state)
    Surface(
        color = MaterialTheme.colorScheme.surfaceVariant, shape = shape,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp).clip(shape)
            .clickable(role = Role.Button, onClick = open)
    ) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp).heightIn(min = 56.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            val cleanRadioArt = state.artworkUri?.takeIf(String::isNotBlank)
            val radioRescueTitle = state.title?.takeIf(String::isNotBlank)
            if (description != null && (cleanRadioArt != null || radioRescueTitle != null)) {
                if (cleanRadioArt != null && !isRemoteArtworkUri(cleanRadioArt)) {
                    PrismArtwork(cleanRadioArt, Modifier.size(48.dp), radius = 11.dp)
                } else {
                    Box(Modifier.size(48.dp).clip(RoundedCornerShape(11.dp))) {
                        RemoteArtwork(
                            urls = listOfNotNull(cleanRadioArt?.let(::normalizeRemoteCoverUrl)),
                            modifier = Modifier.matchParentSize(),
                            rescueTitle = radioRescueTitle,
                            rescueArtist = state.subtitle?.takeIf(String::isNotBlank),
                            rescueDurationMs = state.durationMs,
                        ) {
                            Box(
                                Modifier.matchParentSize().background(MaterialTheme.colorScheme.secondaryContainer),
                                contentAlignment = Alignment.Center,
                            ) {
                                PrismGlyph(Glyph.Radio, Modifier.size(23.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                            }
                        }
                    }
                }
            } else {
                Box(Modifier.size(48.dp).background(MaterialTheme.colorScheme.secondaryContainer,
                    RoundedCornerShape(12.dp)), contentAlignment = Alignment.Center) {
                    PrismGlyph(Glyph.Radio, Modifier.size(23.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                }
            }
            Column(Modifier.weight(1f)) {
                Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                Text(description ?: when (controls.phase) {
                    RadioPhase.Offline -> tr("网络未连接", "You’re offline")
                    RadioPhase.Loading -> tr("正在读取节目表", "Loading the schedule")
                    RadioPhase.Error -> tr("未能加载节目表", "Couldn’t load the schedule")
                    RadioPhase.OffAir -> tr("当前时段未开播", "Off air for now")
                    else -> tr("查看当前节目", "View the broadcast schedule")
                }, color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 13.sp,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            when {
                controls.canStop -> IconTap(Glyph.Close, tr("退出电台", "Leave station")) { action(PrismAction.RadioStop) }
                controls.canStart -> IconTap(Glyph.Play, tr("收听直播", "Listen live")) { action(PrismAction.RadioStart) }
                else -> IconTap(Glyph.Arrow, tr("打开电台", "Open radio"), onClick = open)
            }
        }
    }
}

/** This route requests schedule metadata on entry. Only its Start button starts the station. */
@Composable
internal fun PrismRadioPage(
    state: PrismRadioState,
    bottom: Dp,
    action: (PrismAction) -> Unit,
    back: () -> Unit,
    clockState: State<PrismPlaybackClock>? = null,
) {
    val dispatch by rememberUpdatedState(action)
    LaunchedEffect(Unit) { dispatch(PrismAction.RadioOpen) }
    val controls = remember(state) { radioControls(state) }
    val phase = controls.phase
    val title = radioChannelName(state)
    val tagline = radioChannelTagline(state)
    val daypartBadge = radioDaypartLabel(state.daypartKey)
    val channels = remember(state.channels) { state.channels.ifEmpty { DefaultRadioChannelsUi } }
    val upcoming = remember(state.upcoming) { state.upcoming.take(8) }
    val next = state.next?.takeIf { controls.showSchedule && it.isNotBlank() }
    LazyColumn(
        Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottom),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item("radio-title") {
            PageTitle(title, tagline.ifBlank { tr("电台", "電台", "Radio") }, back) {
                IconTap(Glyph.RadioRefresh, tr("刷新节目表", "重新整理節目表", "Refresh schedule"), enabled = phase != RadioPhase.Loading) {
                    action(PrismAction.RadioRefresh)
                }
            }
        }
        item("radio-channels") {
            LazyRow(
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("prism_radio_channel_row"),
                contentPadding = PaddingValues(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                items(channels, key = { it.id }) { channel ->
                    val selected = channel.id == state.channelId
                    val label = tr(channel.nameZhHans, channel.nameZhHant, channel.nameEn)
                    FilterChip(
                        selected = selected,
                        onClick = {
                            if (!selected) action(PrismAction.SelectRadioChannel(channel.id))
                        },
                        label = { Text(label, maxLines = 1, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal) },
                        modifier = Modifier.testTag("prism_radio_channel_${channel.id}"),
                    )
                }
            }
        }
        item("radio-editorial") {
            BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
                StationArtwork(
                    uri = state.artworkUri.takeIf { controls.showSchedule && !state.title.isNullOrBlank() },
                    modifier = Modifier.fillMaxWidth().height(if (maxWidth >= 520.dp) 238.dp else 205.dp),
                    showProgram = controls.showSchedule && !state.title.isNullOrBlank(),
                    program = state.title.orEmpty(),
                    artist = state.subtitle.orEmpty(),
                    durationMs = state.durationMs,
                    channelBadge = title,
                )
            }
        }
        item("radio-program") {
            Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    StatusPill(phase)
                    if (daypartBadge != null) {
                        DaypartBadge(daypartBadge)
                    }
                }
                val program = state.title?.takeIf { controls.showSchedule && it.isNotBlank() }
                Text(
                    program ?: when(phase) {
                        RadioPhase.OffAir -> tr("电台暂时停播", "電台暫時停播", "The station is off air")
                        RadioPhase.Standby -> tr("等待下个节目", "等待下個節目", "Waiting for the next program")
                        RadioPhase.Expired -> tr("节目表已过期", "節目表已過期", "The schedule has expired")
                        RadioPhase.Offline -> tr("网络未连接", "網路未連線", "You’re offline")
                        RadioPhase.Error -> tr("未能加载节目表", "未能載入節目表", "Couldn’t load the schedule")
                        RadioPhase.PlaybackFailed -> tr("暂时无法播放", "暫時無法播放", "Couldn’t play this broadcast")
                        RadioPhase.Unavailable -> tr("暂时没有可用音源", "暫時沒有可用音源", "No audio source is available")
                        RadioPhase.Loading -> tr("正在加载节目表", "正在載入節目表", "Loading the schedule")
                        else -> title
                    }, fontSize = 25.sp, lineHeight = 29.sp, fontWeight = FontWeight.Bold,
                    maxLines = 2, overflow = TextOverflow.Ellipsis
                )
                val detail = when (phase) {
                    RadioPhase.Live -> if (state.buffering) tr("正在连接音源…", "Connecting to audio…") else
                        state.subtitle?.takeIf(String::isNotBlank) ?: tr("按节目表实时收听。", "Listen live on the station schedule.")
                    RadioPhase.Unavailable -> tr(
                        "当前曲目暂无可用音源，可点击重试或等待下一首节目",
                        "當前曲目暫無可用音源，可點擊重試或等待下一首節目",
                        "Track unavailable — tap Retry or wait for the next program",
                    )
                    RadioPhase.OffAir -> tr("当前时段未开播。", "There’s no broadcast in this time slot.")
                    RadioPhase.Standby -> tr("开播后可加入直播。", "Join the station when the next program begins.")
                    RadioPhase.Expired -> tr("刷新节目表后再试。", "Refresh the schedule and try again.")
                    RadioPhase.Offline -> tr("连接网络后可刷新节目表。", "Connect to the internet and refresh the schedule.")
                    RadioPhase.Error -> tr("稍后可重试获取节目表。", "Try loading the schedule again in a moment.")
                    RadioPhase.PlaybackFailed -> tr(
                        "当前曲目暂无可用音源，可点击重试或等待下一首节目",
                        "當前曲目暫無可用音源，可點擊重試或等待下一首節目",
                        "Track unavailable — tap Retry or wait for the next program",
                    )
                    RadioPhase.Loading -> tr("正在确认当前节目与音源。", "Checking the current program and its audio source.")
                    RadioPhase.Idle -> tr("节目更新后即可查看当前播出内容。", "Current programming appears once the schedule loads.")
                }
                if ((phase == RadioPhase.PlaybackFailed || phase == RadioPhase.Unavailable) && !state.subtitle.isNullOrBlank()) {
                    Text(
                        state.subtitle,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        fontSize = 14.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Text(
                    detail,
                    color = if (phase == RadioPhase.PlaybackFailed) MaterialTheme.colorScheme.error
                    else MaterialTheme.colorScheme.onSurfaceVariant,
                    fontSize = 14.sp,
                    lineHeight = 21.sp,
                )
                RadioProgramProgress(state, phase, clockState)
            }
        }
        item("radio-controls") {
            Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (controls.canStop && controls.canRetry) {
                    Button(
                        onClick = { action(PrismAction.RadioRetry) },
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .testTag("prism_radio_retry_button"),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        PrismGlyph(Glyph.Refresh, Modifier.size(16.dp), MaterialTheme.colorScheme.onPrimary)
                        Spacer(Modifier.width(8.dp))
                        Text(tr("重试", "重試", "Retry"), fontWeight = FontWeight.SemiBold)
                    }
                    FilledTonalButton(
                        onClick = { action(PrismAction.RadioStop) },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        PrismGlyph(Glyph.Close, Modifier.size(16.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                        Spacer(Modifier.width(8.dp))
                        Text(tr("退出电台", "退出電台", "Leave station"), fontWeight = FontWeight.SemiBold)
                    }
                } else if (controls.canStart || controls.canStop) {
                    Button(
                        onClick = { action(if (controls.canStop) PrismAction.RadioStop else PrismAction.RadioStart) },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                        shape = RoundedCornerShape(16.dp),
                        colors = if (controls.canStop) ButtonDefaults.buttonColors(
                            containerColor = MaterialTheme.colorScheme.secondaryContainer, contentColor = MaterialTheme.colorScheme.onSecondaryContainer
                        ) else ButtonDefaults.buttonColors()
                    ) {
                        PrismGlyph(if (controls.canStop) Glyph.Close else Glyph.Play, Modifier.size(16.dp),
                            if (controls.canStop) MaterialTheme.colorScheme.onSecondaryContainer else MaterialTheme.colorScheme.onPrimary)
                        Spacer(Modifier.width(8.dp))
                        Text(if (controls.canStop) tr("退出电台", "退出電台", "Leave station") else tr("收听直播", "收聽直播", "Listen live"), fontWeight = FontWeight.SemiBold)
                    }
                } else if (controls.canRetry || phase == RadioPhase.Offline || phase == RadioPhase.Idle) {
                    FilledTonalButton(
                        onClick = { action(if (controls.canRetry) PrismAction.RadioRetry else PrismAction.RadioRefresh) },
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                        shape = RoundedCornerShape(16.dp),
                    ) {
                        Text(if (controls.canRetry) tr("重试", "重試", "Retry") else tr("刷新节目表", "重新整理節目表", "Refresh schedule"))
                    }
                } else if (phase == RadioPhase.Loading) {
                    Box(Modifier.fillMaxWidth().height(48.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                    }
                }
            }
        }
        if (upcoming.isNotEmpty() && controls.showSchedule) {
            item("radio-upcoming-header") {
                SectionTitle(tr("即将播出", "即將播出", "Up Next"))
            }
            itemsIndexed(upcoming, key = { idx, item -> "radio-upcoming:$idx:${item.id}" }) { _, program ->
                val timeLabel = remember(program.startTimeLabel, program.startEpochMs) {
                    program.resolvedStartTimeLabel()
                }
                Surface(
                    color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.72f),
                    shape = RoundedCornerShape(16.dp),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp),
                ) {
                    Row(
                        Modifier.padding(horizontal = 13.dp, vertical = 10.dp).heightIn(min = 48.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        PrismArtwork(
                            uri = program.artworkUri,
                            modifier = Modifier.size(42.dp),
                            radius = 10.dp,
                            variant = program.title.hashCode(),
                            rescueTitle = program.title.takeIf(String::isNotBlank),
                            rescueArtist = program.artist.takeIf(String::isNotBlank),
                        )
                        Spacer(Modifier.width(12.dp))
                        Column(Modifier.weight(1f)) {
                            Text(
                                program.title.ifBlank { tr("未知节目", "未知節目", "Unknown program") },
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            if (program.artist.isNotBlank()) {
                                Text(
                                    program.artist,
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                        if (timeLabel.isNotBlank()) {
                            Spacer(Modifier.width(8.dp))
                            Box(
                                Modifier
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.12f))
                                    .padding(horizontal = 8.dp, vertical = 4.dp),
                            ) {
                                Text(
                                    timeLabel,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    color = MaterialTheme.colorScheme.primary,
                                )
                            }
                        }
                    }
                }
            }
        } else if (next != null) item("radio-next") {
            Surface(
                color=MaterialTheme.colorScheme.surfaceVariant, shape=RoundedCornerShape(18.dp),
                modifier=Modifier.fillMaxWidth().padding(horizontal=20.dp)
            ) {
                Row(Modifier.padding(horizontal=15.dp, vertical=12.dp).heightIn(min=42.dp), verticalAlignment=Alignment.CenterVertically) {
                    Box(Modifier.size(38.dp).background(MaterialTheme.colorScheme.primaryContainer,RoundedCornerShape(12.dp)),contentAlignment=Alignment.Center) {
                        PrismGlyph(Glyph.Radio,Modifier.size(18.dp),MaterialTheme.colorScheme.primary)
                    }
                    Spacer(Modifier.width(11.dp))
                    Column(Modifier.weight(1f)) {
                        Text(tr("接下来", "接下來", "Next up"), fontSize=11.sp, color=MaterialTheme.colorScheme.onSurfaceVariant, fontWeight=FontWeight.Medium)
                        Text(next, fontSize=15.sp, fontWeight=FontWeight.SemiBold, maxLines=2, overflow=TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

@Composable
private fun RadioProgramProgress(
    state: PrismRadioState,
    phase: RadioPhase,
    clockState: State<PrismPlaybackClock>?,
) {
    val clock = clockState?.value
    val totalMs = (clock?.radioDurationMs?.takeIf { it > 0L } ?: state.durationMs)
    if (phase != RadioPhase.Live || totalMs <= 0L || state.title.isNullOrBlank()) return
    val elapsedMs = (clock?.radioElapsedMs ?: state.elapsedMs).coerceIn(0L, totalMs)
    val progress = (elapsedMs.toDouble() / totalMs.toDouble()).toFloat().coerceIn(0f, 1f)
    Spacer(Modifier.height(5.dp))
    val label = tr("节目进度", "Program progress")
    LinearProgressIndicator(
        progress = { progress },
        modifier = Modifier.fillMaxWidth().height(4.dp).semantics { contentDescription = label },
        drawStopIndicator = {},
    )
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(duration(elapsedMs), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(duration(totalMs), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun StatusPill(phase: RadioPhase) {
    val (label, tint) = when(phase) {
        RadioPhase.Live -> tr("直播时段", "ON AIR") to MaterialTheme.colorScheme.primary
        RadioPhase.OffAir -> tr("停播", "OFF AIR") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Expired -> tr("节目表过期", "OUTDATED SCHEDULE") to MaterialTheme.colorScheme.error
        RadioPhase.PlaybackFailed -> tr("暂无可用音源", "暫無可用音源", "TRACK UNAVAILABLE") to MaterialTheme.colorScheme.error
        RadioPhase.Error -> tr("节目表不可用", "SCHEDULE UNAVAILABLE") to MaterialTheme.colorScheme.error
        RadioPhase.Unavailable -> tr("音源不可用", "SOURCE UNAVAILABLE") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Loading -> tr("加载中", "LOADING") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Standby -> tr("待播", "STANDBY") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Offline -> tr("离线", "離線", "OFFLINE") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Idle -> tr("精选 FM", "精選 FM", "PRISM FM") to MaterialTheme.colorScheme.onSurfaceVariant
    }
    Row(Modifier.clip(RoundedCornerShape(9.dp)).background(tint.copy(alpha=.13f)).padding(horizontal=9.dp,vertical=5.dp),
        verticalAlignment=Alignment.CenterVertically) {
        Box(Modifier.size(6.dp).background(tint,CircleShape));Spacer(Modifier.width(6.dp))
        Text(label,color=tint,fontSize=10.sp,letterSpacing=.6.sp,fontWeight=FontWeight.SemiBold)
    }
}

@Composable
private fun DaypartBadge(label: String) {
    val tint = MaterialTheme.colorScheme.secondary
    Row(
        Modifier
            .clip(RoundedCornerShape(9.dp))
            .background(tint.copy(alpha = 0.14f))
            .padding(horizontal = 9.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, color = tint, fontSize = 10.sp, letterSpacing = 0.4.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** Branded illustration, not simulated song artwork or fake live indicators. */
@Composable
private fun StationArtwork(
    uri: String?,
    modifier: Modifier,
    showProgram: Boolean,
    program: String,
    artist: String = "",
    durationMs: Long = 0L,
    channelBadge: String = "FM",
) {
    val cleanUri = uri?.takeIf(String::isNotBlank)
    val canRescue = showProgram && program.isNotBlank()
    Box(modifier.clip(RoundedCornerShape(20.dp))) {
        val fallbackBackdrop: @Composable () -> Unit = {
            Canvas(Modifier.matchParentSize()) {
                drawRect(Brush.linearGradient(listOf(Color(0xFF272952), Color(0xFF141B37), Color(0xFF11131F))))
                val origin = Offset(size.width * .78f, size.height * .32f)
                val radius = size.minDimension * .68f
                drawCircle(Brush.radialGradient(listOf(Color(0x805259C8), Color.Transparent), origin, radius), radius, origin)
                for (i in 1..9) drawCircle(Color(0xFFB4B1FF).copy(alpha = .37f - i * .028f), radius * (.18f + i * .105f), origin, style = Stroke(1.dp.toPx()))
                drawCircle(Color(0xD8C8C8FF), size.minDimension * .03f, origin)
            }
        }
        when {
            cleanUri != null && !isRemoteArtworkUri(cleanUri) ->
                PrismArtwork(cleanUri, Modifier.matchParentSize(), radius = 20.dp, variant = 1)
            cleanUri != null || canRescue ->
                RemoteArtwork(
                    urls = listOfNotNull(cleanUri?.let(::normalizeRemoteCoverUrl)),
                    modifier = Modifier.matchParentSize(),
                    rescueTitle = program.takeIf { canRescue },
                    rescueArtist = artist.takeIf { canRescue && it.isNotBlank() },
                    rescueDurationMs = if (canRescue) durationMs else 0L,
                    fallback = fallbackBackdrop,
                )
            else -> fallbackBackdrop()
        }
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(listOf(Color.Transparent,Color(0x170A0D1D),Color(0xE4060812)))))
        Column(Modifier.align(Alignment.BottomStart).padding(horizontal=17.dp,vertical=15.dp)) {
            Text(
                if (showProgram && program.isNotBlank()) program else channelBadge,
                color = Color.White,
                fontSize = if (showProgram && program.isNotBlank()) 25.sp else 30.sp,
                lineHeight = if (showProgram && program.isNotBlank()) 29.sp else 34.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

