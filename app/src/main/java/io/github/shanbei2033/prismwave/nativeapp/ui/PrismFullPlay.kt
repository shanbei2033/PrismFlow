package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import kotlin.math.roundToLong

@Composable
internal fun PrismFullPlay(state: PrismUiState, action: (PrismAction) -> Unit,
    coverMotion: (Modifier) -> Modifier = { it }, onClose: () -> Unit) {
    val track = state.current ?: return
    val pager = rememberPagerState(initialPage = 1) { 3 }
    val scope = rememberCoroutineScope()
    var menu by rememberSaveable { mutableStateOf(false) }
    var lyricTools by rememberSaveable { mutableStateOf(false) }
    var wideOptIn by rememberSaveable { mutableStateOf(false) }
    val dark = LocalPrismDark.current
    val palette by rememberPrismPalette(track.artworkUri, track.id, retainDuringLoad=true)
    BoxWithConstraints(Modifier.fillMaxSize()) {
        PrismAmbientField(Modifier.matchParentSize(), palette, dark, playing = state.playing)
        val isWide = maxWidth >= 560.dp && maxWidth > maxHeight
        LaunchedEffect(isWide) { if (!isWide) wideOptIn = false }
        val split = isWide && wideOptIn
        val backAction: () -> Unit = {
            if (lyricTools) lyricTools = false
            else if (menu) menu = false
            else if (!split && pager.currentPage != 1) scope.launch { pager.animateScrollToPage(1) }.let { }
            else onClose()
        }
        BackHandler(onBack = backAction)
        Column(
            Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)
        ) {
            Box(Modifier.fillMaxWidth().height(54.dp).padding(horizontal = 11.dp), contentAlignment = Alignment.Center) {
                IconTap(Glyph.Back,tr("返回","Back"),Modifier.align(Alignment.CenterStart),onClick=backAction)
                Text(
                    if(split)tr("正在播放","Now Playing") else when(pager.currentPage) {
                        0 -> tr("播放队列","Up Next")
                        2 -> tr("歌词","Lyrics")
                        else -> tr("正在播放","Now Playing")
                    },fontSize=16.sp,fontWeight=FontWeight.SemiBold
                )
                IconTap(Glyph.More,tr("播放选项","Playback options"),Modifier.align(Alignment.CenterEnd)){menu=true}
            }
            if(split) {
                Row(Modifier.fillMaxWidth().weight(1f)) {
                    Box(Modifier.weight(.98f).fillMaxHeight()) { CoverPage(state,action,compact=true,coverMotion=coverMotion) }
                    Box(Modifier.weight(1.02f).fillMaxHeight()) { LyricsPage(state,action){lyricTools=true} }
                }
            } else {
                // Page 0 is spatially left: a rightward swipe from cover exposes queue.
                // Page 2 is spatially right: a leftward swipe from cover exposes lyrics.
                HorizontalPager(state=pager,modifier=Modifier.fillMaxWidth().weight(1f),key={it}){ index ->
                    when(index) {
                        0->QueuePage(state,action)
                        2->LyricsPage(state,action){lyricTools=true}
                        else->CoverPage(state,action,compact=false,coverMotion=coverMotion)
                    }
                }
            }
        }
        if (menu) PrismSimpleSheet(tr("播放选项","Playback options"),{menu=false}) {
            OptionRow(Glyph.Music,tr("封面","Cover")){menu=false;wideOptIn=false;scope.launch{pager.animateScrollToPage(1)}}
            OptionRow(Glyph.Lyrics,tr("歌词","Lyrics")){menu=false;if(!split)scope.launch{pager.animateScrollToPage(2)}}
            OptionRow(Glyph.List,tr("播放队列","Up Next")){menu=false;wideOptIn=false;scope.launch{pager.animateScrollToPage(0)}}
            if(isWide)OptionRow(Glyph.Expand,if(split)tr("恢复单页","Return to single page")else tr("并排显示封面与歌词","Show cover and lyrics side by side")) {
                menu=false;wideOptIn=!wideOptIn
            }
            if(split || pager.currentPage==2)OptionRow(Glyph.Settings,tr("歌词工具","Lyric tools")){menu=false;lyricTools=true}
            OptionRow(if(track.isFavorite)Glyph.HeartFill else Glyph.Heart,
                if(track.isFavorite)tr("取消收藏","Remove favorite")else tr("收藏","Favorite")){menu=false;action(PrismAction.Favorite(track))}
        }
        if(lyricTools) PrismSimpleSheet(tr("歌词工具","Lyric tools"),{lyricTools=false}) {
            OptionRow(Glyph.Search,tr("搜索歌词","Search lyrics")){lyricTools=false;action(PrismAction.SearchLyrics)}
            OptionRow(Glyph.Lyrics,tr("选择歌词来源","Choose lyrics source")){lyricTools=false;action(PrismAction.ChooseLyrics)}
            OptionRow(Glyph.Prev,tr("歌词提前 0.2 秒","Show lyrics 0.2 s earlier")){action(PrismAction.SetLyricOffset((state.lyricOffsetMs-200).coerceAtLeast(-120_000L)))}
            OptionRow(Glyph.Next,tr("歌词延后 0.2 秒","Show lyrics 0.2 s later")){action(PrismAction.SetLyricOffset((state.lyricOffsetMs+200).coerceAtMost(120_000L)))}
            OptionRow(Glyph.Refresh,tr("重置歌词偏移","Reset lyric offset"),subtitle=offsetLabel(state.lyricOffsetMs)){action(PrismAction.SetLyricOffset(0))}
        }
    }
}

@Composable private fun offsetLabel(offset:Long):String {
    val value=java.lang.String.format(java.util.Locale.ROOT,"%+.1f",offset/1000.0)
    return tr("当前偏移 "+value+" 秒","Current offset "+value+" s")
}

@Composable
private fun CoverPage(state:PrismUiState,action:(PrismAction)->Unit,compact:Boolean,coverMotion:(Modifier)->Modifier) {
    val track=state.current?:return
    val coverScroll=rememberScrollState()
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val reserved = if (compact) 172.dp else 258.dp
        val artWidth = (maxHeight - reserved).coerceAtLeast(95.dp)
            .coerceAtMost((maxWidth - 44.dp).coerceAtLeast(1.dp)).coerceAtMost(400.dp)
        Column(Modifier.fillMaxSize().verticalScroll(coverScroll).padding(horizontal=22.dp)
            .padding(top=if(compact)8.dp else 22.dp,bottom=18.dp),horizontalAlignment=Alignment.CenterHorizontally) {
            ReactiveCover(track,coverMotion(Modifier.size(artWidth)))
            Spacer(Modifier.height(if(compact)10.dp else 24.dp))
            Text(track.title.ifBlank {tr("未知曲目","Unknown track")},fontSize=if(compact)21.sp else 30.sp,
                lineHeight=if(compact)25.sp else 34.sp,fontWeight=FontWeight.Bold,maxLines=2,overflow=TextOverflow.Ellipsis,
                textAlign=androidx.compose.ui.text.style.TextAlign.Center)
            if(track.artist.isNotBlank())Text(track.artist,Modifier.padding(top=4.dp),fontSize=if(compact)13.sp else 16.sp,
                lineHeight=20.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1,overflow=TextOverflow.Ellipsis)
            Spacer(Modifier.height(if(compact)3.dp else 16.dp))
            PlaybackSeek(state,action,Modifier.fillMaxWidth())
            Spacer(Modifier.height(if(compact)3.dp else 14.dp))
            Transport(state,action,compact)
            if(state.buffering) CircularProgressIndicator(Modifier.padding(top=8.dp).size(18.dp),strokeWidth=2.dp)
            if(!state.error.isNullOrBlank()) {
                Text(state.error,Modifier.padding(top=13.dp),style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.error,
                    textAlign=androidx.compose.ui.text.style.TextAlign.Center)
                TextButton(onClick={action(PrismAction.RetryPlayback)}){Text(tr("重试","Retry"))}
            }
        }
    }
}

@Composable
private fun ReactiveCover(track:PrismTrack, modifier:Modifier) {
    var pressed by remember { mutableStateOf(false) }
    var point by remember { mutableStateOf(Offset.Zero) }
    val tiltX by animateFloatAsState(if(pressed)-point.y*6f else 0f,spring(),label="cover tilt X")
    val tiltY by animateFloatAsState(if(pressed)point.x*6f else 0f,spring(),label="cover tilt Y")
    val scale by animateFloatAsState(if(pressed)1.025f else 1f,spring(),label="cover press scale")
    Box(modifier.pointerInput(track.id) {
        awaitEachGesture {
            val contact=awaitFirstDown(requireUnconsumed=false,pass=PointerEventPass.Initial)
            if(contact.type==PointerType.Touch) {
                fun update(pos: Offset) {
                    if(size.width>0&&size.height>0) point=Offset(
                        (pos.x/size.width*2f-1f).coerceIn(-1f,1f),(pos.y/size.height*2f-1f).coerceIn(-1f,1f))
                }
                pressed=true
                update(contact.position)
                try {
                    do {
                        val event = awaitPointerEvent(pass=PointerEventPass.Final)
                        val change = event.changes.firstOrNull { it.id==contact.id } ?: break
                        if(change.isConsumed || !change.pressed)break
                        update(change.position)
                    } while(true)
                } finally {
                    pressed=false; point=Offset.Zero
                }
            }
        }
    }) {
        PrismArtwork(track.artworkUri,Modifier.matchParentSize().graphicsLayer {
            rotationX=tiltX;rotationY=tiltY;scaleX=scale;scaleY=scale;cameraDistance=15f*density
        },radius=18.dp,variant=track.title.hashCode())
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PlaybackSeek(state:PrismUiState,action:(PrismAction)->Unit,modifier:Modifier) {
    val total = state.durationMs.takeIf { it > 0 } ?: state.current?.durationMs ?: 0L
    val seekable = total > 0L && !state.radio.active
    var pending by remember(state.current?.id, seekable) { mutableStateOf<Float?>(null) }
    val fraction = pending ?: if (seekable) (state.positionMs.toDouble() / total).toFloat().coerceIn(0f, 1f) else 0f
    val label = tr("播放进度", "Playback position")
    val needsDarkRim = !LocalPrismDark.current
    Column(modifier) {
        Slider(
            value = fraction,
            onValueChange = { pending = it },
            onValueChangeFinished = {
                if (seekable) pending?.let { action(PrismAction.Seek((it * total).roundToLong())) }
                pending = null
            },
            enabled = seekable,
            modifier = Modifier.fillMaxWidth().requiredHeightIn(min = 48.dp)
                .semantics { contentDescription = label },
            thumb = {
                Canvas(Modifier.size(width = 12.dp, height = 13.dp)) {
                    if (seekable) {
                        if (needsDarkRim) drawCircle(Color.Black.copy(alpha=.62f), 6.dp.toPx())
                        drawCircle(Color.White, 4.25.dp.toPx())
                    }
                }
            },
            track = {
                Canvas(Modifier.fillMaxWidth().height(13.dp)) {
                    val y = size.height / 2
                    val rtl = layoutDirection == LayoutDirection.Rtl
                    val start = Offset(if (rtl) size.width else 0f, y)
                    val end = Offset(if (rtl) 0f else size.width, y)
                    val active = Offset(if (rtl) size.width * (1 - fraction) else size.width * fraction, y)
                    if (needsDarkRim) drawLine(Color.Black.copy(alpha=.56f), start, end, 6.dp.toPx(), StrokeCap.Round)
                    drawLine(Color.White.copy(alpha=if(seekable).31f else .2f), start, end, 2.dp.toPx(), StrokeCap.Round)
                    if (seekable && fraction > 0f) drawLine(Color.White, start, active, 2.dp.toPx(), StrokeCap.Round)
                }
            },
        )
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(if (seekable) duration((fraction * total).roundToLong()) else "—:—",
                fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
            Text(if (state.radio.active) tr("直播","Live") else if (seekable) duration(total) else "—:—",
                fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun Transport(state:PrismUiState,action:(PrismAction)->Unit,compact:Boolean) {
    val primary=MaterialTheme.colorScheme.primary
    val active=if(compact)52.dp else 64.dp
    val playLabel = if (state.playing) tr("暂停", "Pause") else tr("播放", "Play")
    val (modeGlyph,modeLabel) = when (state.playbackMode) {
        PrismPlaybackMode.SEQUENTIAL -> Glyph.Sequential to tr("顺序播放","Sequential")
        PrismPlaybackMode.SHUFFLE -> Glyph.Shuffle to tr("随机播放","Shuffle")
        PrismPlaybackMode.REPEAT_ALL -> Glyph.Repeat to tr("列表循环","Repeat all")
        PrismPlaybackMode.REPEAT_ONE -> Glyph.RepeatOne to tr("单曲循环","Repeat one")
    }
    val track = state.current
    Row(Modifier.fillMaxWidth(), verticalAlignment=Alignment.CenterVertically, horizontalArrangement=Arrangement.SpaceEvenly) {
        IconTap(modeGlyph,modeLabel + tr("，切换播放模式",", change playback mode"),
            tint=if(state.playbackMode==PrismPlaybackMode.SEQUENTIAL)MaterialTheme.colorScheme.onSurface else primary) {
            action(PrismAction.CyclePlaybackMode)
        }
        IconTap(Glyph.Prev,tr("上一首","Previous"),enabled=state.canSkipPrevious){action(PrismAction.Previous)}
        FilledIconButton(onClick={action(PrismAction.TogglePlay)},modifier=Modifier.size(active).semantics{
            contentDescription=playLabel
        },colors=IconButtonDefaults.filledIconButtonColors(containerColor=primary,contentColor=MaterialTheme.colorScheme.onPrimary)){
            PrismGlyph(if(state.playing)Glyph.Pause else Glyph.Play,Modifier.size(26.dp),MaterialTheme.colorScheme.onPrimary)
        }
        IconTap(Glyph.Next,tr("下一首","Next"),enabled=state.canSkipNext){action(PrismAction.Next)}
        if (track != null) IconTap(if (track.isFavorite) Glyph.HeartFill else Glyph.Heart,
            if (track.isFavorite) tr("取消收藏","Remove favorite") else tr("收藏","Favorite"),
            tint = if(track.isFavorite) primary else MaterialTheme.colorScheme.onSurface) { action(PrismAction.Favorite(track)) }
    }
}

@Composable
private fun LyricsPage(state:PrismUiState,action:(PrismAction)->Unit,tools:()->Unit) {
    val lines=remember(state.lyrics){state.lyrics.sortedBy {it.atMs}}
    val ll=rememberLazyListState()
    val playback=(state.positionMs-state.lyricOffsetMs).coerceAtLeast(0)
    val active=lines.indexOfLast {it.atMs<=playback}.coerceAtLeast(0)
    var manualUntil by remember{mutableLongStateOf(0L)}
    LaunchedEffect(ll) {
        ll.interactionSource.interactions.collect { event ->
            if(event is DragInteraction.Start)manualUntil=android.os.SystemClock.elapsedRealtime()+6500L
        }
    }
    LaunchedEffect(active,lines) {
        if(lines.isNotEmpty() && !ll.isScrollInProgress && android.os.SystemClock.elapsedRealtime()>=manualUntil)
            ll.animateScrollToItem((active-1).coerceAtLeast(0))
    }
    Column(Modifier.fillMaxSize()) {
        if(lines.isEmpty()) {
            Box(Modifier.fillMaxWidth().weight(1f),contentAlignment=Alignment.Center) {
                InlineState(tr("没有歌词","No lyrics available"),tr("可以为这首歌导入 LRC 歌词文件。","You can import an LRC file for this song."),Glyph.Lyrics,
                    tr("导入歌词文件","Import lyric file")){action(PrismAction.ChooseLyrics)}
            }
        } else LazyColumn(
            Modifier.fillMaxWidth().weight(1f), state=ll,
            contentPadding=PaddingValues(horizontal=22.dp,vertical=22.dp),verticalArrangement=Arrangement.spacedBy(10.dp)
        ) {
            itemsIndexed(lines,key={i,line->i.toString()+":"+line.atMs}){ index,line ->
                val activeLine=index==active
                val normal=MaterialTheme.colorScheme.onSurface
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(13.dp)).combinedClickable(
                    onLongClick=tools,onClick={action(PrismAction.Seek((line.atMs+state.lyricOffsetMs).coerceAtLeast(0)))}
                ).padding(vertical=6.dp,horizontal=4.dp)) {
                    Text(line.text,fontSize=if(activeLine)25.sp else 20.sp,lineHeight=if(activeLine)33.sp else 28.sp,
                        color=normal.copy(alpha=if(activeLine)1f else .61f),fontWeight=if(activeLine)FontWeight.Bold else FontWeight.Medium)
                    if(!line.translation.isNullOrBlank())Text(line.translation,fontSize=13.sp,lineHeight=19.sp,
                        color=MaterialTheme.colorScheme.onSurfaceVariant,modifier=Modifier.padding(top=4.dp))
                }
            }
        }
        MiniPlayerFooter(state,action)
    }
}

@Composable
private fun QueuePage(state: PrismUiState, action:(PrismAction)->Unit) {
    var choice by remember {mutableStateOf<Int?>(null)}
    Column(Modifier.fillMaxSize()) {
        if(state.queue.isEmpty()) Box(Modifier.fillMaxWidth().weight(1f),contentAlignment=Alignment.Center) {
            InlineState(tr("队列是空的","Queue is empty"),tr("播放一首歌或把歌曲添加到队列。","Play a song or add tracks to the queue."),Glyph.List)
        } else LazyColumn(Modifier.fillMaxWidth().weight(1f),contentPadding=PaddingValues(vertical=10.dp)) {
            itemsIndexed(state.queue,key={index,track->index.toString()+":"+track.id}){ index,track ->
                Row(Modifier.fillMaxWidth().padding(horizontal=20.dp).heightIn(min=62.dp),verticalAlignment=Alignment.CenterVertically) {
                    Row(Modifier.weight(1f).heightIn(min=62.dp).clip(RoundedCornerShape(12.dp))
                        .combinedClickable(onClick={action(PrismAction.PlayQueueIndex(index))},onLongClick={choice=index}),verticalAlignment=Alignment.CenterVertically) {
                        PrismArtwork(track.artworkUri,Modifier.size(43.dp),radius=8.dp,variant=track.title.hashCode())
                        Column(Modifier.weight(1f).padding(start=11.dp)) {
                            Text(track.title,fontSize=14.sp,fontWeight=FontWeight.SemiBold,maxLines=2,overflow=TextOverflow.Ellipsis)
                            Text(track.artist,fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1,overflow=TextOverflow.Ellipsis)
                        }
                    }
                    IconTap(Glyph.More,tr("队列选项","Queue options")){choice=index}
                }
            }
        }
        MiniPlayerFooter(state,action)
    }
    choice?.takeIf { it in state.queue.indices }?.let { index ->
        PrismSimpleSheet(state.queue[index].title,{choice=null}) {
            OptionRow(Glyph.Play,tr("播放","Play")){choice=null;action(PrismAction.PlayQueueIndex(index))}
            if(index>0)OptionRow(Glyph.Prev,tr("上移","Move up")){choice=null;action(PrismAction.MoveQueueEntry(index,index-1))}
            if(index+1<state.queue.size)OptionRow(Glyph.Next,tr("下移","Move down")){choice=null;action(PrismAction.MoveQueueEntry(index,index+1))}
            OptionRow(Glyph.Trash,tr("从队列移除","Remove from queue")){choice=null;action(PrismAction.RemoveQueueIndex(index))}
        }
    }
}

@Composable
private fun MiniPlayerFooter(state:PrismUiState,action:(PrismAction)->Unit) {
    val track=state.current?:return
    Row(Modifier.fillMaxWidth().padding(start=20.dp,end=15.dp,bottom=8.dp,top=3.dp).heightIn(min=49.dp),verticalAlignment=Alignment.CenterVertically) {
        PrismArtwork(track.artworkUri,Modifier.size(39.dp),radius=8.dp)
        Column(Modifier.weight(1f).padding(start=10.dp)) {
            Text(track.title,fontSize=13.sp,fontWeight=FontWeight.SemiBold,maxLines=1,overflow=TextOverflow.Ellipsis)
            Text(track.artist,fontSize=11.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1,overflow=TextOverflow.Ellipsis)
        }
        IconTap(if(state.playing)Glyph.Pause else Glyph.Play,if(state.playing)tr("暂停","Pause")else tr("播放","Play")){action(PrismAction.TogglePlay)}
        IconTap(Glyph.Next,tr("下一首","Next"),enabled=state.canSkipNext){action(PrismAction.Next)}
    }
}
