package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** The Home shortcut never starts audio without an explicit Play tap. */
@Composable
internal fun HomeRadioCard(state: PrismRadioState, action: (PrismAction) -> Unit, open: () -> Unit) {
    val controls = radioControls(state)
    val description = if (controls.showSchedule) state.title?.takeIf(String::isNotBlank) else null
    val shape = RoundedCornerShape(18.dp)
    val title = tr("HITS 电台", "HITS Radio")
    Surface(
        color = MaterialTheme.colorScheme.surfaceVariant, shape = shape,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp).clip(shape)
            .clickable(role = Role.Button, onClick = open)
    ) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp).heightIn(min = 56.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            if (description != null && state.artworkUri != null) {
                PrismArtwork(state.artworkUri, Modifier.size(48.dp), radius = 11.dp)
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
    val title = tr("HITS 电台", "HITS Radio")
    val next = state.next?.takeIf { controls.showSchedule && it.isNotBlank() }
    LazyColumn(
        Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottom),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item("radio-title") {
            PageTitle(title, tr("电台", "Radio"), back) {
                IconTap(Glyph.RadioRefresh, tr("刷新节目表", "Refresh schedule"), enabled = phase != RadioPhase.Loading) {
                    action(PrismAction.RadioRefresh)
                }
            }
        }
        item("radio-editorial") {
            BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
                StationArtwork(
                    state.artworkUri.takeIf { controls.showSchedule && !state.title.isNullOrBlank() },
                    Modifier.fillMaxWidth().height(if (maxWidth >= 520.dp) 238.dp else 205.dp),
                    showProgram = controls.showSchedule && !state.title.isNullOrBlank(),
                    program = state.title.orEmpty()
                )
            }
        }
        item("radio-program") {
            Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                StatusPill(phase)
                val program = state.title?.takeIf { controls.showSchedule && it.isNotBlank() }
                Text(
                    program ?: when(phase) {
                        RadioPhase.OffAir -> tr("电台暂时停播", "The station is off air")
                        RadioPhase.Standby -> tr("等待下个节目", "Waiting for the next program")
                        RadioPhase.Expired -> tr("节目表已过期", "The schedule has expired")
                        RadioPhase.Offline -> tr("网络未连接", "You’re offline")
                        RadioPhase.Error -> tr("未能加载节目表", "Couldn’t load the schedule")
                        RadioPhase.PlaybackFailed -> tr("暂时无法播放", "Couldn’t play this broadcast")
                        RadioPhase.Unavailable -> tr("暂时没有可用音源", "No audio source is available")
                        RadioPhase.Loading -> tr("正在加载节目表", "Loading the schedule")
                        else -> tr("HITS 直播电台", "HITS Live Radio")
                    }, fontSize = 25.sp, lineHeight = 29.sp, fontWeight = FontWeight.Bold,
                    maxLines = 2, overflow = TextOverflow.Ellipsis
                )
                val detail = when (phase) {
                    RadioPhase.Live -> if (state.buffering) tr("正在连接音源…", "Connecting to audio…") else
                        state.subtitle?.takeIf(String::isNotBlank) ?: tr("按节目表实时收听。","Listen live on the station schedule.")
                    RadioPhase.Unavailable -> tr("该节目已排播，暂没有可播放的音源。","This program is scheduled, but it has no playable source.")
                    RadioPhase.OffAir -> tr("当前时段未开播。","There’s no broadcast in this time slot.")
                    RadioPhase.Standby -> tr("开播后可加入直播。","Join the station when the next program begins.")
                    RadioPhase.Expired -> tr("刷新节目表后再试。","Refresh the schedule and try again.")
                    RadioPhase.Offline -> tr("连接网络后可刷新节目表。","Connect to the internet and refresh the schedule.")
                    RadioPhase.Error -> tr("稍后可重试获取节目表。","Try loading the schedule again in a moment.")
                    RadioPhase.PlaybackFailed -> tr("可以重试当前节目，也可以退出电台。","Retry the current program or leave the station.")
                    RadioPhase.Loading -> tr("正在确认当前节目与音源。","Checking the current program and its audio source.")
                    RadioPhase.Idle -> tr("节目更新后即可查看当前播出内容。","Current programming appears once the schedule loads.")
                }
                Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 14.sp, lineHeight = 21.sp)
                RadioProgramProgress(state, phase, clockState)
            }
        }
        item("radio-controls") {
            Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                if (controls.canStart || controls.canStop) {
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
                        Text(if (controls.canStop) tr("退出电台","Leave station") else tr("收听直播","Listen live"), fontWeight = FontWeight.SemiBold)
                    }
                    if (controls.canRetry) TextButton(onClick={action(PrismAction.RadioRetry)}, modifier=Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                        Text(tr("重试","Retry"))
                    }
                } else if (controls.canRetry || phase == RadioPhase.Offline || phase == RadioPhase.Idle) {
                    FilledTonalButton(onClick={action(if(controls.canRetry)PrismAction.RadioRetry else PrismAction.RadioRefresh)},
                        modifier=Modifier.fillMaxWidth().heightIn(min=48.dp), shape=RoundedCornerShape(16.dp)) {
                        Text(if(controls.canRetry)tr("重试","Retry") else tr("刷新节目表","Refresh schedule"))
                    }
                } else if(phase == RadioPhase.Loading) {
                    Box(Modifier.fillMaxWidth().height(48.dp),contentAlignment=Alignment.Center){ CircularProgressIndicator(Modifier.size(22.dp),strokeWidth=2.dp) }
                }
            }
        }
        if (next != null) item("radio-next") {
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
                        Text(tr("接下来", "Next up"), fontSize=11.sp, color=MaterialTheme.colorScheme.onSurfaceVariant, fontWeight=FontWeight.Medium)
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
        RadioPhase.PlaybackFailed -> tr("播放失败", "PLAYBACK ERROR") to MaterialTheme.colorScheme.error
        RadioPhase.Error -> tr("节目表不可用", "SCHEDULE UNAVAILABLE") to MaterialTheme.colorScheme.error
        RadioPhase.Unavailable -> tr("音源不可用", "SOURCE UNAVAILABLE") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Loading -> tr("加载中", "LOADING") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Standby -> tr("待播", "STANDBY") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Offline -> tr("离线", "OFFLINE") to MaterialTheme.colorScheme.onSurfaceVariant
        RadioPhase.Idle -> tr("HITS 电台", "HITS RADIO") to MaterialTheme.colorScheme.onSurfaceVariant
    }
    Row(Modifier.clip(RoundedCornerShape(9.dp)).background(tint.copy(alpha=.13f)).padding(horizontal=9.dp,vertical=5.dp),
        verticalAlignment=Alignment.CenterVertically) {
        Box(Modifier.size(6.dp).background(tint,CircleShape));Spacer(Modifier.width(6.dp))
        Text(label,color=tint,fontSize=10.sp,letterSpacing=.6.sp,fontWeight=FontWeight.SemiBold)
    }
}

/** Branded illustration, not simulated song artwork or fake live indicators. */
@Composable
private fun StationArtwork(uri: String?, modifier: Modifier, showProgram: Boolean, program: String) {
    Box(modifier.clip(RoundedCornerShape(20.dp))) {
        if (!uri.isNullOrBlank()) PrismArtwork(uri,Modifier.matchParentSize(),radius=20.dp,variant=1)
        else Canvas(Modifier.matchParentSize()) {
            drawRect(Brush.linearGradient(listOf(Color(0xFF272952),Color(0xFF141B37),Color(0xFF11131F))))
            val origin=Offset(size.width*.78f,size.height*.32f)
            val radius=size.minDimension*.68f
            drawCircle(Brush.radialGradient(listOf(Color(0x805259C8),Color.Transparent),origin,radius),radius,origin)
            for(i in 1..9)drawCircle(Color(0xFFB4B1FF).copy(alpha=.37f-i*.028f),radius*(.18f+i*.105f),origin,style=Stroke(1.dp.toPx()))
            drawCircle(Color(0xD8C8C8FF),size.minDimension*.03f,origin)
        }
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(listOf(Color.Transparent,Color(0x170A0D1D),Color(0xE4060812)))))
        Column(Modifier.align(Alignment.BottomStart).padding(horizontal=17.dp,vertical=15.dp)) {
            Text(if(showProgram && uri!=null)program else "HITS",color=Color.White,fontSize=if(showProgram && uri!=null)25.sp else 36.sp,
                lineHeight=if(showProgram && uri!=null)29.sp else 38.sp,fontWeight=FontWeight.Bold,maxLines=1,overflow=TextOverflow.Ellipsis)
        }
    }
}

