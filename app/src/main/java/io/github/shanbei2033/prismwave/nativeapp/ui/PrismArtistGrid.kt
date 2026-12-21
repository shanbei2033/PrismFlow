package io.github.shanbei2033.prismwave.nativeapp.ui

import android.graphics.drawable.BitmapDrawable
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import coil.compose.AsyncImage
import coil.request.CachePolicy
import coil.request.ImageRequest
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import io.github.shanbei2033.prismwave.nativeapp.catalog.ArtistPortraitRepository
import io.github.shanbei2033.prismwave.nativeapp.catalog.artistPortraitKey
import io.github.shanbei2033.prismwave.nativeapp.catalog.resetPortraitBackoff
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Immutable
private data class ArtistGroup(val key:String,val name:String,val tracks: List<PrismTrack>)
private data class ArtistLift(val group: ArtistGroup, val photo: String?, val photoRevision: Int,
    val anchor: Offset, val diameter: Int, val finger: Offset)
private class ArtistCoordsHolder {
    var coords: LayoutCoordinates? = null
    fun positionInRoot(): Offset = coords?.takeIf { it.isAttached }?.positionInRoot() ?: Offset.Zero
}

@Composable
internal fun PrismArtists(state: PrismUiState,bottom:Dp,action:(PrismAction)->Unit,menu:(PrismTrackMenuRequest)->Unit) {
    val groups=remember(state.library) {
        val items=linkedMapOf<String,Pair<String,MutableList<PrismTrack>>>()
        state.library.forEach { track ->
            prismArtistNames(track.artist).forEach{ name ->
                val key=artistPortraitKey(name)
                items.getOrPut(key){name to mutableListOf()}.second.add(track)
            }
        }
        val names=java.text.Collator.getInstance()
        items.map{(id,pair)->ArtistGroup(id,pair.first,pair.second.distinctBy{it.id})}.sortedWith{a,b->names.compare(a.name,b.name)}
    }
    var chosen by rememberSaveable{mutableStateOf<String?>(null)}
    val galleryScroll=rememberLazyGridState()
    val context = LocalContext.current.applicationContext
    val portraitLookup = remember(context) { ArtistPortraitRepository(context) }
    val scope = rememberCoroutineScope()
    val lifecycleStatus by LocalLifecycleOwner.current.lifecycle.currentStateFlow.collectAsState()
    val foreground = lifecycleStatus.isAtLeast(Lifecycle.State.STARTED)
    var editing by rememberSaveable { mutableStateOf<String?>(null) }
    var pendingArtist by rememberSaveable { mutableStateOf<String?>(null) }
    var revision by remember { mutableIntStateOf(0) }
    var refresh by remember { mutableIntStateOf(0) }
    var refreshScope by remember { mutableStateOf(emptySet<String>()) }
    val lastRefreshByKey = remember { mutableMapOf<String, Int>() }
    val preloadedPortraits by produceState<Map<String, Pair<String?, Int>>>(
        initialValue = emptyMap(),
        groups,
        portraitLookup,
        revision,
    ) {
        value = withContext(Dispatchers.IO) {
            portraitLookup.preloadCachedPortraits(groups.map { it.name })
        }
    }
    val resolvedPortraits = remember { mutableStateMapOf<String, Pair<String?, Int>>() }
    fun putResolved(key: String, next: Pair<String?, Int>) {
        if (resolvedPortraits[key] != next) resolvedPortraits[key] = next
    }
    val inFlightResolutions = remember { mutableMapOf<String, Job>() }
    var lift by remember { mutableStateOf<ArtistLift?>(null) }
    val rootCoords = remember { ArtistCoordsHolder() }
    var options by remember { mutableStateOf<List<ArtistPortraitRepository.Option>?>(null) }
    var optionError by remember { mutableStateOf(false) }
    var requesting by remember { mutableStateOf(false) }
    var savingPortrait by remember { mutableStateOf(false) }
    LaunchedEffect(foreground, state.onlineEnabled) {
        if (!foreground || !state.onlineEnabled) {
            inFlightResolutions.values.forEach { it.cancel() }
            inFlightResolutions.clear()
        }
    }
    fun closeEditor() { editing = null; options = null; requesting = false; optionError = false }
    fun savePortrait(artist: String, save: suspend () -> Unit) {
        if (savingPortrait || editing != artist) return
        savingPortrait = true
        requesting = false
        optionError = false
        scope.launch {
            try {
                save()
                val key = artistPortraitKey(artist)
                val updated = portraitLookup.cachedLocalUri(artist)
                putResolved(key, updated to portraitLookup.imageVersion(updated))
                revision++
                if (editing == artist) closeEditor()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                if (editing == artist) optionError = true
            } finally {
                savingPortrait = false
            }
        }
    }
    val choosePortrait = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val artist = pendingArtist
        pendingArtist = null
        if (artist != null && uri != null) savePortrait(artist) { portraitLookup.replaceFromPhone(artist, uri) }
    }
    val visibleKeys by remember(galleryScroll) {
        derivedStateOf { galleryScroll.layoutInfo.visibleItemsInfo.mapNotNull { it.key as? String }.toSet() }
    }
    fun refreshShown() {
        lift = null
        resetPortraitBackoff()
        refreshScope = visibleKeys.filter { it != "artist-title" && it != "artist-empty" }.toSet()
        refresh++
    }
    val artist=groups.firstOrNull{it.key==chosen}
    BackHandler(enabled=artist!=null){chosen=null}
    editing?.let { name ->
        LaunchedEffect(name, requesting, state.onlineEnabled, foreground) {
            if (requesting && foreground) {
                if (!state.onlineEnabled) options = emptyList()
                else try {
                    options = portraitLookup.artistOptions(name, true)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    optionError = true
                }
                requesting = false
            }
        }
        PrismSimpleSheet(name, ::closeEditor) {
            PanelDescription(when {
                savingPortrait -> tr("正在保存头像…", "Saving portrait…")
                requesting -> tr("正在查找头像…", "Searching for portraits…")
                optionError -> tr("图片暂时无法打开，请重试。", "Couldn’t open the image. Please try again.")
                options?.isEmpty() == true -> tr("没有找到可用头像，或来源暂不可用。", "No matches or provider unavailable.")
                !options.isNullOrEmpty() -> tr("轻触图片即可更换头像", "Tap a portrait to use it")
                else -> tr("更换艺人头像", "Change artist portrait")
            })
            options?.takeIf { it.isNotEmpty() }?.let { choices ->
                LazyRow(contentPadding = PaddingValues(horizontal = 18.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    items(choices, key = { it.cachedUri }) { item ->
                        Column(Modifier.width(104.dp).clip(RoundedCornerShape(20.dp))
                            .combinedClickable(enabled = !savingPortrait, role = Role.Button, onClick = {
                                savePortrait(name) { portraitLookup.replaceFromCandidate(name, item) }
                            }).padding(vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            AsyncImage(item.cachedUri, tr("选择头像", "Select portrait"),
                                Modifier.size(96.dp).clip(CircleShape), contentScale = ContentScale.Crop)
                        }
                    }
                }
            }
            OptionRow(Glyph.Search, tr("查找在线头像", "Find online portraits"), enabled = !requesting && !savingPortrait) {
                optionError = false
                options = null
                if (!state.onlineEnabled) options = emptyList()
                else requesting = true
            }
            OptionRow(Glyph.Folder, tr("从手机选图", "Choose from phone"), enabled = !savingPortrait) {
                pendingArtist = name
                choosePortrait.launch(arrayOf("image/*"))
            }
            OptionRow(Glyph.Refresh, tr("恢复自动头像", "Restore automatic portrait"), enabled = !savingPortrait) {
                savePortrait(name) { portraitLookup.discardManual(name) }
            }
        }
    }
    Box(Modifier.fillMaxSize().onGloballyPositioned { rootCoords.coords = it }) {
        AnimatedContent(targetState=chosen,transitionSpec={ fadeIn() togetherWith fadeOut() },
            label="Artist detail") { id ->
            val detail = groups.firstOrNull { it.key == id }
            if (detail != null) {
                PrismTrackPage(detail.name,detail.tracks,bottom,action,menu,back={chosen=null},currentTrackId=state.current?.id)
            } else {
                LazyVerticalGrid(columns=GridCells.Adaptive(122.dp),state=galleryScroll,modifier=Modifier.fillMaxSize(),
                    contentPadding=PaddingValues(start=19.dp,end=19.dp,bottom=bottom),verticalArrangement=Arrangement.spacedBy(17.dp),
                    horizontalArrangement=Arrangement.spacedBy(13.dp)) {
                    item(key="artist-title",span={GridItemSpan(maxLineSpan)}) {
                        Row(Modifier.fillMaxWidth().padding(top=17.dp,bottom=4.dp), verticalAlignment=Alignment.CenterVertically) {
                            Text(tr("艺人","Artists"),Modifier.weight(1f),fontSize=31.sp,fontWeight=FontWeight.Bold)
                            if (groups.isNotEmpty()) ArtistRefresh(onRefresh=::refreshShown)
                        }
                    }
                    if(groups.isEmpty())item(key="artist-empty",span={GridItemSpan(maxLineSpan)}) {
                        InlineState(tr("还没有艺人","No artists yet"),tr("从曲库已导入歌曲的艺人标签整理。","Artists appear from the tags in your library."),Glyph.Artist)
                    }
                    gridItems(groups, key = { it.key }, contentType = { "artist" }) { group ->
                        val shown by remember(group.key, artist) {
                            derivedStateOf { group.key in visibleKeys && artist == null }
                        }
                        val cachedEntry = resolvedPortraits[group.key] ?: preloadedPortraits[group.key]
                        val supplied = state.artistArtwork[group.key] ?: state.artistArtwork[group.name]
                        val displayedPhoto = cachedEntry?.first ?: supplied
                        val photoRevision = cachedEntry?.second ?: 0
                        LaunchedEffect(group.key, shown, state.onlineEnabled,
                            supplied, revision, refresh, foreground) {
                            val force = foreground && group.key in refreshScope && lastRefreshByKey[group.key] != refresh
                            if (supplied != null) {
                                putResolved(group.key, supplied to portraitLookup.imageVersion(supplied))
                                return@LaunchedEffect
                            }
                            if (!force && cachedEntry?.first != null) {
                                return@LaunchedEffect
                            }
                            val manual = portraitLookup.manualUri(group.name)
                            if (manual != null) {
                                putResolved(group.key, manual to portraitLookup.imageVersion(manual))
                                return@LaunchedEffect
                            }
                            if (cachedEntry?.first == null) {
                                portraitLookup.cachedLocalUri(group.name)?.let { local ->
                                    putResolved(group.key, local to portraitLookup.imageVersion(local))
                                }
                            }
                            if (!shown) return@LaunchedEffect
                            val needsOnline = force || (resolvedPortraits[group.key]?.first == null && state.onlineEnabled && foreground)
                            if (!needsOnline) return@LaunchedEffect
                            if (force) {
                                lastRefreshByKey[group.key] = refresh
                                inFlightResolutions.remove(group.key)?.cancel()
                            } else if (inFlightResolutions[group.key]?.isActive == true) {
                                return@LaunchedEffect
                            }
                            val job = scope.launch {
                                try {
                                    val fresh = portraitLookup.resolve(
                                        group.name,
                                        online = state.onlineEnabled && foreground,
                                        refresh = force,
                                    )
                                    putResolved(group.key, fresh to portraitLookup.imageVersion(fresh))
                                } catch (cancelled: CancellationException) {
                                    throw cancelled
                                } catch (_: Exception) {
                                    // Keep current fallback until next eligible retry or refresh.
                                } finally {
                                    if (inFlightResolutions[group.key] == coroutineContext[Job]) {
                                        inFlightResolutions.remove(group.key)
                                    }
                                }
                            }
                            inFlightResolutions[group.key] = job
                        }
                        ArtistPortraitCard(group, displayedPhoto, photoRevision, portraitLookup, hidden = lift?.group?.key == group.key,
                            open={lift=null;chosen=group.key},edit={lift=null;options=null;optionError=false;editing=group.name},
                            onLift={lift=it})
                    }
                }
            }
        }
        // Draw above the entire viewport, never in the cell's rounded/clipped clickable layer.
        val reduced = !rememberSystemAnimationsEnabled()
        lift?.let { selected ->
            val density = LocalDensity.current
            val dia = with(density) { selected.diameter.toDp() }
            val rootAt = rootCoords.positionInRoot()
            ArtistPortrait(selected.group, selected.photo, selected.photoRevision, portraitLookup, Modifier.zIndex(5f)
                .offset { IntOffset((selected.anchor.x - rootAt.x).roundToInt(), (selected.anchor.y - rootAt.y).roundToInt()) }
                .size(dia).graphicsLayer {
                    if (!reduced) {
                        scaleX=1.07f; scaleY=1.07f; cameraDistance=14* this.density
                        translationX=selected.finger.x * this.density * 5f
                        translationY=selected.finger.y * this.density * 5f
                        rotationX=-selected.finger.y*8f; rotationY=selected.finger.x*8f
                    }
                })
        }
    }
}

@Composable
private fun ArtistRefresh(onRefresh: () -> Unit) {
    val ink = MaterialTheme.colorScheme.onSurfaceVariant
    val label = tr("刷新艺人头像","Refresh artist portraits")
    Box(Modifier.size(48.dp).semantics { contentDescription=label }
        .combinedClickable(role=Role.Button,onClick=onRefresh),
        contentAlignment=Alignment.Center) {
        Canvas(Modifier.size(21.dp)) {
            val w=size.width; val h = size.height; val stroke=1.85.dp.toPx()
            drawArc(ink,startAngle=38f,sweepAngle=285f,useCenter=false,topLeft=Offset(w*.14f,h*.14f),
                size=Size(w*.72f,h*.72f),style=Stroke(stroke,cap=StrokeCap.Round))
            drawLine(ink,Offset(w*.86f,h*.14f),Offset(w*.86f,h*.44f),stroke,StrokeCap.Round)
            drawLine(ink,Offset(w*.86f,h*.44f),Offset(w*.57f,h*.44f),stroke,StrokeCap.Round)
        }
    }
}

@Composable
private fun ArtistPortraitCard(group: ArtistGroup, photo: String?, photoRevision: Int, portraitLookup: ArtistPortraitRepository, hidden: Boolean, open: ()->Unit, edit: ()->Unit, onLift:(ArtistLift?)->Unit) {
    val haptic = LocalHapticFeedback.current
    val currentGroup by rememberUpdatedState(group)
    val currentPhoto by rememberUpdatedState(photo)
    val currentRevision by rememberUpdatedState(photoRevision)
    val onOpen by rememberUpdatedState(open)
    val onEdit by rememberUpdatedState(edit)
    val showLift by rememberUpdatedState(onLift)
    val anchorCoords = remember { ArtistCoordsHolder() }
    val openText=tr("打开艺人","Open artist")
    val editText=tr("更换艺人头像","Change artist portrait")
    Column(Modifier.fillMaxWidth(), horizontalAlignment=Alignment.CenterHorizontally) {
        ArtistPortrait(group,photo,photoRevision,portraitLookup,Modifier.fillMaxWidth().aspectRatio(1f).onGloballyPositioned{anchorCoords.coords=it}
            .semantics {
                contentDescription=group.name; role=Role.Button
                onClick(openText) { onOpen(); true }
                onLongClick(editText) { onEdit(); true }
            }
            .pointerInput(group.key) {
                coroutineScope {
                    awaitEachGesture {
                        val first = awaitFirstDown(requireUnconsumed=false,pass=PointerEventPass.Main)
                        var held=false
                        var dialogOpened=false
                        var finger=first.position
                        fun position()=Offset(
                            (finger.x / size.width.coerceAtLeast(1) * 2f - 1).coerceIn(-1f,1f),
                            (finger.y / size.height.coerceAtLeast(1) * 2f - 1).coerceIn(-1f,1f))
                        fun display()=showLift(ArtistLift(currentGroup,currentPhoto,currentRevision,anchorCoords.positionInRoot(),size.width,position()))
                        val timer=launch {
                            delay(470)
                            held=true
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            display()
                            delay(1_530)
                            dialogOpened=true
                            showLift(null)
                            onEdit()
                        }
                        try {
                            while (true) {
                                val event=awaitPointerEvent(PointerEventPass.Main)
                                val change=event.changes.firstOrNull { it.id==first.id } ?: break
                                if (event.changes.count{it.pressed}>1) break
                                if (!change.pressed) {
                                    if (!held && !dialogOpened && !change.isConsumed &&
                                        (change.position-first.position).getDistance() <= viewConfiguration.touchSlop) {
                                        change.consume();onOpen()
                                    }
                                    break
                                }
                                finger=change.position
                                if (!held && (change.isConsumed || (finger-first.position).getDistance()>viewConfiguration.touchSlop)) break
                                if (held && !dialogOpened) {change.consume();display()}
                            }
                        } finally {timer.cancel();if (held) showLift(null)}
                    }
                }
            }.alpha(if (hidden) 0f else 1f))
        Text(group.name, Modifier.padding(top=7.dp,start=2.dp,end=2.dp)
            .combinedClickable(role=Role.Button,onClick=open,onLongClickLabel=editText,onLongClick=edit),
            fontSize=15.sp,fontWeight=FontWeight.SemiBold,maxLines=2,textAlign=TextAlign.Center,overflow=TextOverflow.Ellipsis)
        Text(tr("${group.tracks.size} 首歌曲","${group.tracks.size} tracks"),fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun ArtistPortrait(
    group: ArtistGroup,
    photo: String?,
    photoRevision: Int,
    portraitLookup: ArtistPortraitRepository,
    modifier: Modifier,
) {
    val context = LocalContext.current
    val syncBitmap = remember(photo, photoRevision) {
        photo?.takeIf(String::isNotBlank)?.let(portraitLookup::cachedBitmapSync)
    }
    val model = remember(context, photo, photoRevision, syncBitmap) {
        if (syncBitmap != null) null
        else photo?.takeIf(String::isNotBlank)?.let { uri ->
            ImageRequest.Builder(context).data(uri)
                .memoryCacheKey("artist-portrait:$uri:$photoRevision")
                // The repository already persists decoded local images; avoid a stale
                // second disk entry surviving app restart while this path has new bytes.
                .diskCachePolicy(CachePolicy.DISABLED)
                .build()
        }
    }
    val source = group.tracks.firstNotNullOfOrNull { it.artworkUri?.takeIf(String::isNotBlank) }
    Box(modifier.clip(CircleShape), contentAlignment = Alignment.Center) {
        if (syncBitmap != null) {
            val imageBitmap = remember(syncBitmap) { syncBitmap.asImageBitmap() }
            Image(imageBitmap, null, Modifier.matchParentSize(), contentScale = ContentScale.Crop)
        } else {
            var imageShown by remember(model) { mutableStateOf(false) }
            if (!imageShown) {
                PrismGeneratedCover(Modifier.matchParentSize(), "artist:" + group.key, source, subdued = true)
                val initial = if (group.name.isEmpty()) "?"
                    else group.name.substring(0, group.name.offsetByCodePoints(0, 1)).uppercase(Locale.ROOT)
                Text(initial, color = Color(0xFFF6F5FF), fontSize = 37.sp, fontWeight = FontWeight.SemiBold)
            }
            if (model != null) key(photo, photoRevision) {
                AsyncImage(
                    model = model,
                    contentDescription = null,
                    modifier = Modifier.matchParentSize(),
                    contentScale = ContentScale.Crop,
                    onSuccess = { result ->
                        imageShown = true
                        val bmp = (result.result.drawable as? BitmapDrawable)?.bitmap
                        if (bmp != null && !photo.isNullOrBlank()) {
                            portraitLookup.rememberDecodedBitmap(photo, bmp)
                        }
                    },
                    onError = { imageShown = false },
                )
            }
        }
    }
}
