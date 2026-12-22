package io.github.shanbei2033.prismwave.nativeapp.ui

import androidx.activity.compose.BackHandler
import android.os.Build
import android.os.SystemClock
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.DragInteraction
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.roundToLong

private enum class PlayerTransition { Opening, Idle, Pulling, Returning, Closing }

private class ArtworkAnchors {
    var scene: LayoutCoordinates? = null
    var cover: LayoutCoordinates? = null
}

private class TrackSwitchTracker {
    var lastTrackId: String? = null
    var pendingHint: Int = 0
    var direction: Int = 0
}

@Immutable
internal data class PrismSeekDisplay(
    val elapsedMs: Long,
    val totalMs: Long,
    val fraction: Float,
    val showsProgress: Boolean,
    val seekable: Boolean,
)

internal fun prismFullPlaySeekDisplay(
    clock: PrismPlaybackClock,
    fallbackDurationMs: Long,
): PrismSeekDisplay {
    val useRadioSchedulePair = clock.radioActive && clock.durationMs <= 0L && clock.radioDurationMs > 0L
    val totalMs = when {
        useRadioSchedulePair -> clock.radioDurationMs
        clock.durationMs > 0L -> clock.durationMs
        fallbackDurationMs > 0L -> fallbackDurationMs
        else -> 0L
    }
    val rawElapsed = when {
        useRadioSchedulePair -> clock.radioElapsedMs
        clock.radioActive && clock.positionMs <= 0L && clock.radioElapsedMs > 0L -> clock.radioElapsedMs
        else -> clock.positionMs
    }
    val elapsedMs = if (totalMs > 0L) rawElapsed.coerceIn(0L, totalMs) else rawElapsed.coerceAtLeast(0L)
    val showsProgress = totalMs > 0L
    val seekable = showsProgress && clock.canSeek && !clock.radioActive
    val fraction = if (showsProgress) (elapsedMs.toDouble() / totalMs.toDouble()).toFloat().coerceIn(0f, 1f) else 0f
    return PrismSeekDisplay(
        elapsedMs = elapsedMs,
        totalMs = totalMs,
        fraction = fraction,
        showsProgress = showsProgress,
        seekable = seekable,
    )
}

internal fun prismShowPlaybackModeControl(radioActive: Boolean): Boolean = !radioActive

@Composable
internal fun PrismFullPlay(
    state: PrismUiState,
    action: (PrismAction) -> Unit,
    // Kept for the previous app-shell call until the new measured Dock supplies its bounds.
    coverMotion: (Modifier) -> Modifier = { it },
    dockCoverBounds: Rect = Rect.Zero,
    onOpenEqualizer: () -> Unit = {},
    clockState: State<PrismPlaybackClock>? = null,
    onClose: () -> Unit,
) {
    val track = state.current ?: return
    val resolvedClockState = clockState ?: rememberUpdatedState(PrismPlaybackClock.from(state))
    val pager = rememberPagerState(initialPage = 1) { 3 }
    val scope = rememberCoroutineScope()
    var menu by rememberSaveable { mutableStateOf(false) }
    var lyricTools by rememberSaveable(track.id) { mutableStateOf(false) }
    var queueChoice by remember { mutableStateOf<Int?>(null) }
    var wideOptIn by rememberSaveable { mutableStateOf(false) }
    var pendingQueueJump by remember { mutableStateOf(false) }
    LaunchedEffect(state.radio.active) {
        if (state.radio.active) queueChoice = null
    }
    val latestClose by rememberUpdatedState(onClose)
    val density = LocalDensity.current
    val moves = rememberSystemAnimationsEnabled()
    val progress = remember { mutableFloatStateOf(if (moves) 1f else 0f) }
    var motion by remember { mutableStateOf(if (moves) PlayerTransition.Opening else PlayerTransition.Idle) }
    var settleJob by remember { mutableStateOf<Job?>(null) }
    var rawPull by remember { mutableFloatStateOf(0f) }
    var fullCoverBounds by remember { mutableStateOf(Rect.Zero) }
    var hostOrigin by remember { mutableStateOf(Offset.Zero) }
    val anchors = remember { ArtworkAnchors() }

    fun settle(shouldClose: Boolean, springBack: Boolean) {
        settleJob?.cancel()
        motion = when {
            shouldClose -> PlayerTransition.Closing
            springBack -> PlayerTransition.Returning
            else -> PlayerTransition.Opening
        }
        if (!moves) {
            progress.floatValue = if (shouldClose) 1f else 0f
            if (shouldClose) latestClose() else motion = PlayerTransition.Idle
            return
        }
        settleJob = scope.launch {
            val target = if (shouldClose) 1f else 0f
            val remaining = abs(target - progress.floatValue)
            val time = (320f * (.55f + remaining * .45f)).roundToInt()
            val animation = if (springBack) spring<Float>(stiffness = 480f, dampingRatio = .86f)
                else tween(durationMillis = time, easing = FastOutSlowInEasing)
            animate(progress.floatValue, target, animationSpec = animation) { value, _ ->
                progress.floatValue = value.coerceIn(0f, 1f)
            }
            if (shouldClose) latestClose() else motion = PlayerTransition.Idle
        }
    }

    LaunchedEffect(Unit) {
        if (motion == PlayerTransition.Opening) settle(shouldClose = false, springBack = false)
    }
    LaunchedEffect(moves) {
        if (moves || motion == PlayerTransition.Idle || motion == PlayerTransition.Pulling) return@LaunchedEffect
        settleJob?.cancel()
        when (motion) {
            PlayerTransition.Opening, PlayerTransition.Returning -> {
                progress.floatValue = 0f
                motion = PlayerTransition.Idle
            }
            PlayerTransition.Closing -> {
                progress.floatValue = 1f
                motion = PlayerTransition.Idle
                latestClose()
            }
            else -> Unit
        }
    }

    BoxWithConstraints(
        Modifier.fillMaxSize().clipToBounds().onGloballyPositioned {
            val next = it.positionInRoot()
            if (hostOrigin != next) hostOrigin = next
        }
            .testTag("prism_full_play").pointerInput(Unit) {
                // The top overlay wins sibling hit testing even where its scene has moved.
                // Do not consume here: this ancestor is also in the player controls' hit path.
                awaitPointerEventScope {
                    while (true) awaitPointerEvent(PointerEventPass.Final)
                }
            },
    ) {
        val heightPx = with(density) { maxHeight.toPx() }.coerceAtLeast(1f)
        val dismissDistance = with(density) { 116.dp.toPx() }.coerceAtMost(heightPx * .32f)
        val dismissVelocity = with(density) { 920.dp.toPx() }
        val pull = FullPlayPull(
            canStart = { motion == PlayerTransition.Idle && !menu && !lyricTools && queueChoice == null },
            onStart = {
                settleJob?.cancel()
                rawPull = 0f
                motion = PlayerTransition.Pulling
            },
            onDrag = { delta ->
                rawPull = (rawPull + delta).coerceIn(0f, heightPx)
                progress.floatValue = prismPullProgress(rawPull, heightPx)
            },
            onFinish = { velocity, cancelled ->
                if (motion == PlayerTransition.Pulling) {
                    val dismiss = !cancelled && prismShouldDismiss(rawPull, dismissDistance, velocity, dismissVelocity)
                    settle(shouldClose = dismiss, springBack = !dismiss)
                }
            },
        )
        val isWide = maxWidth >= 560.dp && maxWidth > maxHeight
        LaunchedEffect(isWide) { if (!isWide) wideOptIn = false }
        val split = isWide && wideOptIn
        LaunchedEffect(split, pendingQueueJump) {
            if (!split && pendingQueueJump) {
                pendingQueueJump = false
                pager.animateScrollToPage(0)
            }
        }
        val backAction: () -> Unit = {
            if (queueChoice != null) queueChoice = null
            else if (lyricTools) lyricTools = false
            else if (menu) menu = false
            else if (motion == PlayerTransition.Closing) Unit
            else if (!split && pager.currentPage != 1) scope.launch { pager.animateScrollToPage(1) }.let { }
            else settle(shouldClose = true, springBack = false)
        }
        BackHandler(onBack = backAction)
        val morphing = moves && motion != PlayerTransition.Idle && (split || pager.settledPage == 1) &&
            dockCoverBounds.width > 0f && dockCoverBounds.height > 0f &&
            fullCoverBounds.width > 0f && fullCoverBounds.height > 0f
        val refreshArtworkBounds: () -> Unit = {
            // Position within the same translated scene: neither the scene's graphics layer
            // nor gesture-driven vertical offset is part of these logical layout bounds.
            val scene = anchors.scene?.takeIf { it.isAttached }
            val cover = anchors.cover?.takeIf { it.isAttached }
            if (scene != null && cover != null &&
                (motion == PlayerTransition.Idle || motion == PlayerTransition.Opening)) {
                val point = hostOrigin + scene.localPositionOf(cover, Offset.Zero)
                val next = Rect(point.x, point.y, point.x + cover.size.width, point.y + cover.size.height)
                if (fullCoverBounds != next) fullCoverBounds = next
            }
        }
        val marker: (LayoutCoordinates) -> Unit = {
            anchors.cover = it
            refreshArtworkBounds()
        }
        // The Dock, queue and lists keep their small images. Only the foreground
        // and its closing morph use this screen-sized, original-resolution load.
        val artEdge = with(density) { (maxWidth - 44.dp).coerceIn(1.dp, 400.dp).roundToPx() }
        val art by rememberPlayerArt(track, artEdge)
        val appContext = LocalContext.current.applicationContext
        val artOnline = LocalArtworkOnline.current
        LaunchedEffect(track.id, state.queue, state.playbackMode, artEdge, artOnline) {
            if (state.queue.size <= 1) return@LaunchedEffect
            val idx = state.queue.indexOfFirst { it.id == track.id }
            if (idx < 0) return@LaunchedEffect
            val wrapAround = state.playbackMode == PrismPlaybackMode.REPEAT_ALL
            val neighborIndices = prismNeighborTrackIndices(idx, state.queue.size, wrapAround)
            for (neighborIdx in neighborIndices) {
                val neighbor = state.queue.getOrNull(neighborIdx) ?: continue
                prewarmPlayerArt(appContext, neighbor, artEdge, artOnline)
            }
        }
        val artHistory = remember { LinkedHashMap<String, PrismPlayerArt>(16) }
        if (art.bitmap != null || track.id !in artHistory) {
            artHistory[track.id] = art
        }
        if (artHistory.size > 12) {
            val oldest = artHistory.keys.firstOrNull { it != track.id }
            if (oldest != null) artHistory.remove(oldest)
        }
        val switchTracker = remember { TrackSwitchTracker() }
        if (switchTracker.lastTrackId != track.id) {
            val queueIds = state.queue.map(PrismTrack::id)
            switchTracker.direction = prismTrackSwitchDirection(
                previousTrackId = switchTracker.lastTrackId,
                currentTrackId = track.id,
                queueIds = queueIds,
                explicitHint = switchTracker.pendingHint,
            )
            switchTracker.lastTrackId = track.id
            switchTracker.pendingHint = 0
        }
        val trackSwitchDirection = switchTracker.direction
        var ambientMesh by remember { mutableStateOf(art.mesh) }
        LaunchedEffect(track.id, art.bitmap, art.mesh) {
            if (art.bitmap != null || track.artworkUri.isNullOrBlank()) {
                ambientMesh = art.mesh
            } else {
                delay(650L)
                ambientMesh = art.mesh
            }
        }
        val restingSurface by animateColorAsState(
            targetValue = prismVelvetSurfaceColor(ambientMesh),
            animationSpec = tween(if (moves) 520 else 0, easing = FastOutSlowInEasing),
            label = "fullplay_surface",
        )
        val appLanguage = LocalPrismLanguage.current
        val isChinese = LocalPrismChinese.current
        val onSkipHint: (Int) -> Unit = { dir -> switchTracker.pendingHint = dir }
        val lyricsVisible by remember(pager, split) {
            derivedStateOf {
                split || pager.currentPage == 2 || (pager.currentPage == 1 && pager.currentPageOffsetFraction > 0.05f)
            }
        }
        val ambientMovingAllowed by remember(pager) {
            derivedStateOf { motion == PlayerTransition.Idle && !pager.isScrollInProgress }
        }
        Box(Modifier.fillMaxSize().graphicsLayer {
            val amount = progress.floatValue
            translationY = heightPx * amount
        }.onGloballyPositioned {
            anchors.scene = it
            refreshArtworkBounds()
        }) {
            // Queue, Cover, Lyrics and split mode share the exact same adaptive velvet ambient backdrop
            // with zero dark/black page scrim; white typography relies on adaptive velvet compression & pure-white lyric glow.
            PrismOrganicAmbientField(Modifier.matchParentSize(), ambientMesh, movingAllowed = ambientMovingAllowed, landscape = isWide)
            PlayerForeground {
                Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
                    Box(Modifier.fillMaxWidth().height(54.dp).fullPlayPullDown(pull).padding(horizontal = 11.dp),
                        contentAlignment = Alignment.Center) {
                        IconTap(Glyph.Back, tr("返回", "Back"), Modifier.align(Alignment.CenterStart), onClick = backAction)
                        if (!split) {
                            Box(contentAlignment = Alignment.Center) {
                                Text(
                                    if (state.radio.active) tr("电台节目表", "Radio Schedule") else tr("播放队列", "Up Next"),
                                    fontSize = 16.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier
                                        .then(if (pager.settledPage != 0) Modifier.clearAndSetSemantics {} else Modifier)
                                        .graphicsLayer {
                                            val pagePosition = (pager.currentPage + pager.currentPageOffsetFraction).coerceIn(0f, 2f)
                                            alpha = (1f - pagePosition * 2f).coerceIn(0f, 1f)
                                        },
                                )
                                Canvas(Modifier.width(44.dp).height(6.dp)) {
                                    val pagePosition = (pager.currentPage + pager.currentPageOffsetFraction).coerceIn(0f, 2f)
                                    val groupAlpha = ((pagePosition - .5f) * 2f).coerceIn(0f, 1f)
                                    if (groupAlpha <= 0.005f) return@Canvas
                                    val dotH = 4.dp.toPx()
                                    val gap = 6.dp.toPx()
                                    val radius = dotH / 2f
                                    val y = (size.height - dotH) / 2f
                                    val c0 = (1f - abs(pagePosition - 0f)).coerceIn(0f, 1f)
                                    val c1 = (1f - abs(pagePosition - 1f)).coerceIn(0f, 1f)
                                    val c2 = (1f - abs(pagePosition - 2f)).coerceIn(0f, 1f)
                                    val w0 = (5f + 13f * c0).dp.toPx()
                                    val w1 = (5f + 13f * c1).dp.toPx()
                                    val w2 = (5f + 13f * c2).dp.toPx()
                                    var x = (size.width - (w0 + w1 + w2 + gap * 2f)) / 2f
                                    drawRoundRect(Color.White.copy(alpha = (.28f + .62f * c0) * groupAlpha), Offset(x, y), Size(w0, dotH), CornerRadius(radius))
                                    x += w0 + gap
                                    drawRoundRect(Color.White.copy(alpha = (.28f + .62f * c1) * groupAlpha), Offset(x, y), Size(w1, dotH), CornerRadius(radius))
                                    x += w1 + gap
                                    drawRoundRect(Color.White.copy(alpha = (.28f + .62f * c2) * groupAlpha), Offset(x, y), Size(w2, dotH), CornerRadius(radius))
                                }
                            }
                        }
                        IconTap(Glyph.More, tr("播放选项", "Playback options"), Modifier.align(Alignment.CenterEnd)) { menu = true }
                    }
                    if (split) {
                        Row(Modifier.fillMaxWidth().weight(1f)) {
                            Box(Modifier.weight(.98f).fillMaxHeight()) {
                                CoverPage(state, resolvedClockState, action, art, artHistory, artEdge, trackSwitchDirection, moves, compact = true, coverMotion = coverMotion, pull = pull,
                                    surface = restingSurface, hiddenArtwork = morphing, onSkipHint = onSkipHint, onCoverMeasured = marker)
                            }
                            Box(Modifier.weight(1.02f).fillMaxHeight()) {
                                LyricsPage(state, resolvedClockState, action, moves, isVisible = lyricsVisible) { lyricTools = true }
                            }
                        }
                    } else {
                        HorizontalPager(
                            state = pager,
                            modifier = Modifier.fillMaxWidth().weight(1f),
                            beyondViewportPageCount = if (motion == PlayerTransition.Opening) 0 else 1,
                            key = { it },
                        ) { index ->
                            Box(
                                Modifier.fillMaxSize().graphicsLayer {
                                    if (!moves) return@graphicsLayer
                                    val rawOffset = (pager.currentPage - index) + pager.currentPageOffsetFraction
                                    val fraction = abs(rawOffset).coerceIn(0f, 1f)
                                    val eased = FastOutSlowInEasing.transform(fraction)
                                    alpha = 1f - eased * .58f
                                    val scale = 1f - eased * .045f
                                    scaleX = scale
                                    scaleY = scale
                                    translationX = -rawOffset * size.width * .06f
                                },
                            ) {
                                when (index) {
                                    0 -> QueuePage(state, action, onSkipHint) { queueChoice = it }
                                    2 -> LyricsPage(state, resolvedClockState, action, moves, isVisible = lyricsVisible) { lyricTools = true }
                                    else -> CoverPage(state, resolvedClockState, action, art, artHistory, artEdge, trackSwitchDirection, moves, compact = false, coverMotion = coverMotion, pull = pull,
                                        surface = restingSurface, hiddenArtwork = morphing, onSkipHint = onSkipHint, onCoverMeasured = marker)
                                }
                            }
                        }
                    }
                }
            }
        }
        if (morphing) {
            val source = fullCoverBounds
            val end = dockCoverBounds
            val width = with(density) { source.width.toDp() }
            val height = with(density) { source.height.toDp() }
            val baseX = (source.left - hostOrigin.x).roundToInt()
            val baseY = (source.top - hostOrigin.y).roundToInt()
            PlayerArtwork(art, track, Modifier.absoluteOffset { IntOffset(baseX, baseY) }
                .requiredSize(width, height).graphicsLayer {
                    val t = progress.floatValue
                    val frame = prismArtworkFrame(
                        ArtworkFrame(source.left, source.top, source.width, source.height),
                        ArtworkFrame(end.left, end.top, end.width, end.height),
                        t,
                    )
                    scaleX = (frame.width / source.width).coerceAtLeast(.01f)
                    scaleY = (frame.height / source.height).coerceAtLeast(.01f)
                    transformOrigin = TransformOrigin(0f, 0f)
                    translationX = frame.left - hostOrigin.x - baseX
                    translationY = frame.top - hostOrigin.y - baseY
                    shape = RoundedCornerShape((prismUnitLerp(18f, 10f, t) / scaleX).dp)
                    clip = true
                }, radius = 0.dp)
        }
        if (menu) PrismSimpleSheet(tr("播放选项","Playback options"),{menu=false}) {
            if (track.isLocal) {
                OptionRow(Glyph.Music, tr("更换封面", "Change cover")) {
                    menu = false
                    scope.launch {
                        withFrameNanos { }
                        action(PrismAction.ChooseTrackCover(track))
                    }
                }
                OptionRow(Glyph.Artist, tr("编辑艺人和专辑", "Edit artist and album")) {
                    menu = false
                    scope.launch {
                        withFrameNanos { }
                        action(PrismAction.EditTrackMetadata(track))
                    }
                }
            }
            if (prismCanToggleSaveToLibrary(track, state.radio.active)) {
                val savedOnline = prismIsTrackSavedOnline(track, state.savedOnlineIds)
                OptionRow(
                    icon = if (savedOnline) Glyph.Check else Glyph.Cloud,
                    title = if (savedOnline) tr("从曲库移除", "Remove from library") else tr("添加到曲库", "Add to library"),
                    subtitle = if (savedOnline) {
                        tr("已保存在曲库中的在线歌曲", "Saved online track in your library")
                    } else {
                        tr("保存到曲库、艺人及专辑", "Save to Library, Artists & Albums")
                    },
                ) {
                    menu = false
                    action(PrismAction.ToggleSaveToLibrary(track))
                }
            }
            // Jumping to the current pager index used to dismiss the menu without opening anything.
            // Keep one destination on the cover, queue, lyrics and wide split layouts alike.
            OptionRow(Glyph.Lyrics, tr("歌词", "Lyrics"), tr("调整歌词 · 重新查找", "Adjust lyrics · Search again")) {
                menu = false
                lyricTools = true
                if (!split && pager.currentPage != 2) scope.launch { pager.animateScrollToPage(2) }
            }
            OptionRow(
                Glyph.Equalizer,
                tr("10段EQ", "10-Band EQ"),
                PrismLocalization.localizeZh(prismEqualizerSummarySubtitle(state.equalizer, isChinese), appLanguage),
            ) {
                menu = false
                onOpenEqualizer()
            }
            OptionRow(Glyph.List, if (state.radio.active) tr("电台节目表", "Radio Schedule") else tr("播放队列", "Up Next")) {
                menu = false
                if (split) {
                    wideOptIn = false
                    pendingQueueJump = true
                } else scope.launch { pager.animateScrollToPage(0) }
            }
            if(isWide)OptionRow(Glyph.Expand,if(split)tr("恢复单页","Return to single page")else tr("并排显示封面与歌词","Show cover and lyrics side by side")) {
                menu=false;wideOptIn=!wideOptIn
            }
            OptionRow(if(track.isFavorite)Glyph.HeartFill else Glyph.Heart,
                if(track.isFavorite)tr("取消收藏","Remove favorite")else tr("收藏","Favorite")){menu=false;action(PrismAction.Favorite(track))}
        }
        if (lyricTools) PrismSimpleSheet(tr("调整歌词", "Adjust lyrics"), { lyricTools = false }) {
            PanelDescription(track.title)
            LyricSizeSetting()
            LyricTiming(state.lyricOffsetMs) { action(PrismAction.SetLyricOffset(it)) }
            OptionRow(Glyph.Search,
                if (state.onlineLyricsLoading) tr("正在找歌词…", "Searching for lyrics…")
                else tr("重新查找歌词","Search online again"), enabled = !state.onlineLyricsLoading) {
                lyricTools = false
                action(PrismAction.SearchLyrics)
            }
            OptionRow(Glyph.Lyrics, tr("选择本地歌词文件", "Choose local lyrics file")) {
                lyricTools = false
                action(PrismAction.ChooseLyrics)
            }
        }
        // Keep queue options sheet outside PlayerForeground so Light Mode uses clean white surface.
        queueChoice?.takeIf { !state.radio.active && it in state.queue.indices }?.let { index ->
            PrismSimpleSheet(state.queue[index].title, { queueChoice = null }) {
                OptionRow(Glyph.Play, tr("播放", "Play")) { queueChoice = null; action(PrismAction.PlayQueueIndex(index)) }
                if (index > 0) OptionRow(Glyph.Prev, tr("上移", "Move up")) { queueChoice = null; action(PrismAction.MoveQueueEntry(index, index - 1)) }
                if (index + 1 < state.queue.size) OptionRow(Glyph.Next, tr("下移", "Move down")) { queueChoice = null; action(PrismAction.MoveQueueEntry(index, index + 1)) }
                OptionRow(Glyph.Trash, tr("从队列移除", "Remove from queue")) { queueChoice = null; action(PrismAction.RemoveQueueIndex(index)) }
            }
        }
    }
}

@Composable
private fun LyricTiming(offset: Long, update: (Long) -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(offsetLabel(offset), Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
            TextButton(onClick = { update(0) }, enabled = offset != 0L) { Text(tr("重置", "Reset")) }
        }
        Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            FilledTonalButton(onClick = { update((offset - 200).coerceAtLeast(-120_000L)) },
                modifier = Modifier.weight(1f).heightIn(min = 48.dp), enabled = offset > -120_000L) {
                Text(tr("提前 0.2 秒", "0.2 s earlier"))
            }
            FilledTonalButton(onClick = { update((offset + 200).coerceAtMost(120_000L)) },
                modifier = Modifier.weight(1f).heightIn(min = 48.dp), enabled = offset < 120_000L) {
                Text(tr("延后 0.2 秒", "0.2 s later"))
            }
        }
    }
}

@Composable private fun offsetLabel(offset:Long):String {
    val value=java.lang.String.format(java.util.Locale.ROOT,"%+.1f",offset/1000.0)
    return tr("当前偏移 "+value+" 秒","Current offset "+value+" s")
}

private class FullPlayPull(
    val canStart: () -> Boolean,
    val onStart: () -> Unit,
    val onDrag: (Float) -> Unit,
    val onFinish: (velocity: Float, cancelled: Boolean) -> Unit,
)

/** Only the header and artwork/title region handle a downward pull. Seek, lyric scroll,
 * queue scroll, user navigation and the pager never have to share a vertical drag target. */
@Composable
private fun Modifier.fullPlayPullDown(pull: FullPlayPull): Modifier {
    val current by rememberUpdatedState(pull)
    return pointerInput(Unit) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            if (down.type != PointerType.Touch || !current.canStart()) return@awaitEachGesture
            val velocity = VelocityTracker()
            var velocityPosition = down.position
            velocity.addPosition(down.uptimeMillis, velocityPosition)
            val slop = viewConfiguration.touchSlop
            var captured = false
            var released = false
            try {
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    val contact = event.changes.firstOrNull { it.id == down.id } ?: break
                    if (event.changes.count { it.pressed } > 1 || contact.isConsumed) break
                    // Track displacement in a stable frame even as the whole page follows the touch.
                    velocityPosition += contact.position - contact.previousPosition
                    velocity.addPosition(contact.uptimeMillis, velocityPosition)
                    if (!contact.pressed) {
                        if (captured) {
                            contact.consume()
                            released = true
                            current.onFinish(velocity.calculateVelocity().y, false)
                        }
                        break
                    }
                    if (captured) {
                        current.onDrag(contact.position.y - contact.previousPosition.y)
                        contact.consume()
                    } else {
                        val delta = contact.position - down.position
                        if (delta.y > slop && delta.y > abs(delta.x) * 1.25f) {
                            current.onStart()
                            captured = true
                            current.onDrag(delta.y - slop)
                            contact.consume()
                        } else if (abs(delta.x) > slop || delta.y < -slop) break
                    }
                }
            } finally {
                if (captured && !released) current.onFinish(0f, true)
            }
        }
    }
}

@Composable
private fun CoverPage(
    state: PrismUiState,
    clockState: State<PrismPlaybackClock>,
    action: (PrismAction) -> Unit,
    art: PrismPlayerArt,
    artHistory: Map<String, PrismPlayerArt>,
    artEdge: Int,
    trackSwitchDirection: Int,
    animationsEnabled: Boolean,
    compact: Boolean,
    coverMotion: (Modifier) -> Modifier,
    pull: FullPlayPull,
    surface: Color,
    hiddenArtwork: Boolean,
    onSkipHint: (Int) -> Unit,
    onCoverMeasured: (LayoutCoordinates) -> Unit,
) {
    val track = state.current ?: return
    val coverScroll = rememberScrollState()
    val density = LocalDensity.current
    val titleSlidePx = with(density) { 26.dp.roundToPx() }
    val artistSlidePx = with(density) { 18.dp.roundToPx() }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val reserved = if (compact) 172.dp else 258.dp
        val artWidth = (maxHeight - reserved).coerceAtLeast(95.dp)
            .coerceAtMost((maxWidth - 44.dp).coerceAtLeast(1.dp)).coerceAtMost(400.dp)
        Column(
            Modifier.fillMaxSize().verticalScroll(coverScroll).padding(horizontal = 22.dp)
                .padding(top = if (compact) 8.dp else 22.dp, bottom = 18.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Column(
                Modifier.fillMaxWidth().fullPlayPullDown(FullPlayPull(
                    canStart = { coverScroll.value == 0 && pull.canStart() },
                    onStart = pull.onStart, onDrag = pull.onDrag, onFinish = pull.onFinish,
                )),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                // Stable outer slot keeps Dock <-> FullPlay zoom bounds 0.00px aligned while
                // the inner cover glides directionally with spring scale (0.90 -> 1.0) + fade.
                Box(
                    coverMotion(Modifier.size(artWidth).onGloballyPositioned(onCoverMeasured))
                        .graphicsLayer { alpha = if (hiddenArtwork) 0f else 1f },
                    contentAlignment = Alignment.Center,
                ) {
                    AnimatedContent(
                        targetState = track,
                        contentKey = { it.id },
                        transitionSpec = {
                            if (!animationsEnabled || trackSwitchDirection == 0) {
                                (fadeIn(tween(0)) togetherWith fadeOut(tween(0)))
                                    .using(SizeTransform(clip = false))
                            } else {
                                val dir = trackSwitchDirection
                                val springSlide = spring<IntOffset>(dampingRatio = 0.82f, stiffness = 360f)
                                val springScale = spring<Float>(dampingRatio = 0.82f, stiffness = 360f)
                                val enter = slideInHorizontally(springSlide) { (dir * it * 0.22f).roundToInt() } +
                                    scaleIn(initialScale = 0.90f, animationSpec = springScale) +
                                    fadeIn(tween(240, easing = FastOutSlowInEasing))
                                val exit = slideOutHorizontally(tween(230, easing = FastOutSlowInEasing)) { (-dir * it * 0.18f).roundToInt() } +
                                    scaleOut(targetScale = 0.90f, animationSpec = tween(230, easing = FastOutSlowInEasing)) +
                                    fadeOut(tween(180, easing = FastOutSlowInEasing))
                                (enter togetherWith exit).using(SizeTransform(clip = false))
                            }
                        },
                        label = "fullplay_cover_switch",
                    ) { slotTrack ->
                        // Outgoing slot strictly keeps its own track artwork (never borrowing incoming track's art).
                        val slotArt = if (slotTrack.id == track.id) art
                            else artHistory[slotTrack.id]
                                ?: lookupCachedPlayerArtSync(slotTrack, artEdge)
                                ?: fallbackPlayerArt(slotTrack.id)
                        ReactiveCover(slotTrack, slotArt, Modifier.fillMaxSize())
                    }
                }
                Spacer(Modifier.height(if (compact) 10.dp else 24.dp))
                // Fixed min-height title slot prevents vertical layout jumps between 1-line and 2-line titles.
                Box(
                    Modifier.fillMaxWidth().heightIn(min = if (compact) 50.dp else 68.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    AnimatedContent(
                        targetState = track,
                        contentKey = { it.id },
                        transitionSpec = {
                            if (!animationsEnabled || trackSwitchDirection == 0) {
                                (fadeIn(tween(0)) togetherWith fadeOut(tween(0)))
                                    .using(SizeTransform(clip = false))
                            } else {
                                val dir = trackSwitchDirection
                                val enter = slideInHorizontally(tween(280, delayMillis = 40, easing = FastOutSlowInEasing)) { dir * titleSlidePx } +
                                    fadeIn(tween(240, delayMillis = 40, easing = FastOutSlowInEasing))
                                val exit = slideOutHorizontally(tween(180, easing = FastOutSlowInEasing)) { -dir * (titleSlidePx * 3 / 4) } +
                                    fadeOut(tween(140, easing = FastOutSlowInEasing))
                                (enter togetherWith exit).using(SizeTransform(clip = false))
                            }
                        },
                        label = "fullplay_title_switch",
                    ) { slotTrack ->
                        Text(
                            slotTrack.title.ifBlank { tr("未知曲目", "Unknown track") },
                            Modifier.fillMaxWidth(),
                            fontSize = if (compact) 21.sp else 30.sp,
                            lineHeight = if (compact) 25.sp else 34.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                        )
                    }
                }
                AnimatedContent(
                    targetState = track,
                    contentKey = { it.id },
                    transitionSpec = {
                        if (!animationsEnabled || trackSwitchDirection == 0) {
                            (fadeIn(tween(0)) togetherWith fadeOut(tween(0)))
                                .using(SizeTransform(clip = false))
                        } else {
                            val dir = trackSwitchDirection
                            val enter = slideInHorizontally(tween(280, delayMillis = 80, easing = FastOutSlowInEasing)) { dir * artistSlidePx } +
                                fadeIn(tween(240, delayMillis = 80, easing = FastOutSlowInEasing))
                            val exit = slideOutHorizontally(tween(170, easing = FastOutSlowInEasing)) { -dir * (artistSlidePx * 3 / 4) } +
                                fadeOut(tween(130, easing = FastOutSlowInEasing))
                            (enter togetherWith exit).using(SizeTransform(clip = false))
                        }
                    },
                    label = "fullplay_artist_switch",
                ) { slotTrack ->
                    Box(Modifier.fillMaxWidth().heightIn(min = 24.dp).padding(top = 4.dp), contentAlignment = Alignment.Center) {
                        if (slotTrack.artist.isNotBlank()) {
                            Text(
                                slotTrack.artist,
                                fontSize = if (compact) 13.sp else 16.sp,
                                lineHeight = 20.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
            Spacer(Modifier.height(if (compact) 3.dp else 16.dp))
            PlaybackSeek(track.id, track.durationMs, clockState, action, Modifier.fillMaxWidth(), surface)
            Spacer(Modifier.height(if (compact) 3.dp else 14.dp))
            Transport(state, action, compact, onSkipHint)
            if (!state.error.isNullOrBlank()) {
                Text(
                    PrismLocalization.localizeZh(state.error, LocalPrismLanguage.current),
                    Modifier.padding(top = 13.dp),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
                TextButton(onClick = { action(PrismAction.RetryPlayback) }) { Text(tr("重试", "Retry")) }
            }
        }
    }
}

@Composable
private fun ReactiveCover(track:PrismTrack, art:PrismPlayerArt, modifier:Modifier) {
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
        PlayerArtwork(art,track,Modifier.matchParentSize().graphicsLayer {
            rotationX=tiltX;rotationY=tiltY;scaleX=scale;scaleY=scale;cameraDistance=15f*density
        },radius=18.dp)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PlaybackSeek(
    trackId: String,
    fallbackDurationMs: Long,
    clockState: State<PrismPlaybackClock>,
    action: (PrismAction) -> Unit,
    modifier: Modifier,
    surface: Color,
) {
    val clock = clockState.value
    val display = prismFullPlaySeekDisplay(clock, fallbackDurationMs)
    val total = display.totalMs
    val showsProgress = display.showsProgress
    val seekable = display.seekable
    var pending by remember(trackId, seekable) { mutableStateOf<Float?>(null) }
    var settlingTargetMs by remember(trackId, seekable) { mutableStateOf<Long?>(null) }
    LaunchedEffect(settlingTargetMs) {
        if (settlingTargetMs != null) {
            delay(650L)
            pending = null
            settlingTargetMs = null
        }
    }
    LaunchedEffect(settlingTargetMs, clock.positionMs) {
        val targetMs = settlingTargetMs ?: return@LaunchedEffect
        if (abs(clock.positionMs - targetMs) <= 1_500L) {
            pending = null
            settlingTargetMs = null
        }
    }
    val fraction = pending ?: display.fraction
    val displayedElapsedMs = pending?.let { (it * total).roundToLong().coerceIn(0L, total) } ?: display.elapsedMs
    val label = tr("播放进度", "Playback position")
    val pale = surface.luminance() >= .39f
    val seekTrack = lerp(surface, if (pale) Color(0xFF9293A2) else Color.White,
        if (pale) .36f else if (seekable) .31f else .24f)
    val interaction = remember { MutableInteractionSource() }
    val dragging by interaction.collectIsDraggedAsState()
    val pressed by interaction.collectIsPressedAsState()
    val height by animateFloatAsState(
        if (seekable && (dragging || pressed)) 13f else 6f,
        animationSpec = spring(stiffness = 560f), label = "seek track thickness",
    )
    Column(modifier) {
        Slider(
            value = fraction,
            onValueChange = {
                settlingTargetMs = null
                pending = it
            },
            onValueChangeFinished = {
                val chosen = pending
                if (seekable && chosen != null) {
                    val targetMs = (chosen * total).roundToLong()
                    settlingTargetMs = targetMs
                    action(PrismAction.Seek(targetMs))
                } else {
                    pending = null
                }
            },
            enabled = seekable,
            interactionSource = interaction,
            modifier = Modifier.fillMaxWidth().requiredHeightIn(min = 48.dp)
                .semantics { contentDescription = label },
            // The fill edge is the position indicator; reserve no space for a thumb.
            thumb = { Spacer(Modifier.size(0.dp)) },
            track = {
                Canvas(Modifier.fillMaxWidth().height(16.dp)) {
                    val h = height.dp.toPx().coerceIn(1f, size.height)
                    val y = (size.height - h) / 2f
                    val rtl = layoutDirection == LayoutDirection.Rtl
                    drawRoundRect(seekTrack,
                        Offset(0f, y), Size(size.width, h), CornerRadius(h / 2f))
                    val progress = (size.width * fraction).coerceIn(0f, size.width)
                    if (showsProgress && progress > 0f) {
                        drawRoundRect(Color.White, Offset(if (rtl) size.width - progress else 0f, y),
                            Size(progress, h), CornerRadius(minOf(progress, h) / 2f))
                    }
                }
            },
        )
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(
                if (showsProgress) duration(displayedElapsedMs) else "—:—",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Text(
                if (showsProgress) duration(total) else "—:—",
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun Transport(
    state: PrismUiState,
    action: (PrismAction) -> Unit,
    compact: Boolean,
    onSkipHint: (Int) -> Unit = {},
) {
    val controlInk=MaterialTheme.colorScheme.onSurface
    val active=if(compact)52.dp else 64.dp
    val playLabel = if (state.playing) tr("暂停", "Pause") else tr("播放", "Play")
    val (modeGlyph,modeLabel) = when (state.playbackMode) {
        PrismPlaybackMode.SEQUENTIAL -> Glyph.Sequential to tr("顺序播放","Sequential")
        PrismPlaybackMode.SHUFFLE -> Glyph.Shuffle to tr("随机播放","Shuffle")
        PrismPlaybackMode.REPEAT_ALL -> Glyph.Repeat to tr("列表循环","Repeat all")
        PrismPlaybackMode.REPEAT_ONE -> Glyph.RepeatOne to tr("单曲循环","Repeat one")
    }
    val track = state.current
    val showModeControl = prismShowPlaybackModeControl(state.radio.active)
    Row(Modifier.fillMaxWidth(), verticalAlignment=Alignment.CenterVertically, horizontalArrangement=Arrangement.SpaceEvenly) {
        if (showModeControl) {
            IconTap(
                modeGlyph,
                modeLabel + tr("，切换播放模式", ", change playback mode"),
                modifier = Modifier.testTag("prism_transport_mode_button"),
                tint = controlInk,
            ) {
                action(PrismAction.CyclePlaybackMode)
            }
        } else {
            Spacer(Modifier.size(48.dp))
        }
        IconTap(Glyph.Prev,tr("上一首","Previous"),enabled=state.canSkipPrevious){
            onSkipHint(-1)
            action(PrismAction.Previous)
        }
        FilledIconButton(onClick={action(PrismAction.TogglePlay)},modifier=Modifier.size(active).semantics{
            contentDescription=playLabel
        },colors=IconButtonDefaults.filledIconButtonColors(containerColor=Color.White,contentColor=Color(0xFF181922))){
            PrismGlyph(if(state.playing)Glyph.Pause else Glyph.Play,Modifier.size(26.dp),Color(0xFF181922))
        }
        IconTap(Glyph.Next,tr("下一首","Next"),enabled=state.canSkipNext){
            onSkipHint(1)
            action(PrismAction.Next)
        }
        if (track != null) IconTap(if (track.isFavorite) Glyph.HeartFill else Glyph.Heart,
            if (track.isFavorite) tr("取消收藏","Remove favorite") else tr("收藏","Favorite"),
            tint = controlInk) { action(PrismAction.Favorite(track)) }
    }
}

@Composable
private fun LyricsPage(
    state: PrismUiState,
    clockState: State<PrismPlaybackClock>,
    action: (PrismAction) -> Unit,
    animationsEnabled: Boolean,
    isVisible: Boolean = true,
    tools: () -> Unit,
) {
    LaunchedEffect(state.current?.id, isVisible) {
        if (isVisible) action(PrismAction.LyricsOpened)
    }
    val size = rememberLyricSizeSp()
    val lines = remember(state.lyrics) { state.lyrics.sortedBy { it.atMs } }
    val ll = key(state.current?.id) { rememberLazyListState() }
    val wordTimed = remember(lines) { lines.any { it.words.isNotEmpty() } }
    val timed = wordTimed || remember(lines) { lines.any { it.atMs > 0L } }
    val clock = rememberLyricClock(clockState, trackId = state.current?.id, wordTimed = wordTimed, active = isVisible)
    val active by remember(lines, clock) {
        derivedStateOf { activeLyricIndex(lines, clock.longValue) }
    }
    var dragging by remember(ll) { mutableStateOf(false) }
    var browsing by remember(ll) { mutableStateOf(false) }
    var resumeAt by remember(ll) { mutableLongStateOf(0L) }
    LaunchedEffect(ll) {
        ll.interactionSource.interactions.collect { event ->
            when (event) {
                is DragInteraction.Start -> {
                    dragging = true
                    browsing = true
                }
                is DragInteraction.Stop, is DragInteraction.Cancel -> {
                    dragging = false
                    resumeAt = SystemClock.elapsedRealtime() + 6500L
                }
                else -> Unit
            }
        }
    }
    LaunchedEffect(dragging, resumeAt) {
        if (!dragging && browsing) {
            delay(2_200L)
            browsing = false
        }
    }
    LaunchedEffect(ll, active, lines, dragging, resumeAt, animationsEnabled) {
        if (active < 0 || dragging || !timed) return@LaunchedEffect
        delay((resumeAt - SystemClock.elapsedRealtime()).coerceAtLeast(0L))
        if (animationsEnabled) ll.animateScrollToItem(active)
        else ll.scrollToItem(active)
    }
    val edgeFadeBrush = remember {
        Brush.verticalGradient(
            0f to Color.Transparent,
            .075f to Color.Black,
            .88f to Color.Black,
            1f to Color.Transparent,
        )
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        if (lines.isEmpty() && state.plainLyrics.isNotEmpty()) {
            PrismPlainLyrics(state.plainLyrics, tools, state.lyricCredit, size)
        } else if (lines.isEmpty()) {
            Box(Modifier.fillMaxSize().combinedClickable(onClick = tools, onLongClick = tools,
                onLongClickLabel = tr("歌词工具", "Lyric tools")).padding(horizontal = 24.dp),
                contentAlignment = Alignment.Center) {
                PrismLyricsEmpty(state, action)
            }
        } else {
            val canBlur = Build.VERSION.SDK_INT >= 31
            val blurEdgeTreatment = if (Build.VERSION.SDK_INT >= 33) TileMode.Decal else TileMode.Clamp
            LazyColumn(
                Modifier
                    .fillMaxSize()
                    .graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen)
                    .drawWithContent {
                        drawContent()
                        drawRect(brush = edgeFadeBrush, blendMode = BlendMode.DstIn)
                    },
                state = ll,
                contentPadding = PaddingValues(start = 24.dp, end = 24.dp, top = maxHeight * .30f,
                    bottom = maxHeight * .58f),
                verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                itemsIndexed(lines, key = { i, line -> i.toString() + ":" + line.atMs }, contentType = { _, _ -> "lyric_line" }) { index, line ->
                    // Fixed font metrics prevent neighboring lines from moving when highlight changes.
                    val emphasize = !timed || index == active || (active < 0 && index == 0)
                    val intensity by animateFloatAsState(
                        if (emphasize) 1f else 0f,
                        tween(if (animationsEnabled) 260 else 0, easing = FastOutSlowInEasing),
                        label = "lyric focus",
                    )
                    val distance = if (active >= 0) abs(index - active) else index
                    val targetBlur = prismLyricDofBlurDp(distance = distance, emphasize = emphasize, browsing = browsing)
                    val blurDpState = animateFloatAsState(
                        targetBlur,
                        tween(if (!animationsEnabled || dragging) 0 else 280, easing = FastOutSlowInEasing),
                        label = "lyric blur",
                    )
                    val targetAlpha = prismLyricLineAlpha(distance = distance, emphasize = emphasize, browsing = browsing)
                    val alpha by animateFloatAsState(
                        targetAlpha,
                        tween(if (!animationsEnabled || dragging) 0 else 260, easing = FastOutSlowInEasing),
                        label = "lyric alpha",
                    )
                    val lineColor = Color.White.copy(alpha = alpha)
                    val activeGlow = if (intensity > .02f) {
                        Shadow(
                            color = Color.White.copy(alpha = .28f * intensity),
                            offset = Offset.Zero,
                            blurRadius = 14f,
                        )
                    } else {
                        null
                    }
                    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(11.dp)).combinedClickable(
                        onLongClickLabel = tr("歌词工具", "Lyric tools"), onLongClick = tools,
                        onClick = if (timed && !state.radio.active) { { action(PrismAction.Seek((line.atMs + state.lyricOffsetMs).coerceAtLeast(0))) } }
                            else tools,
                    ).padding(vertical = 6.dp, horizontal = 3.dp).graphicsLayer {
                        val scale = .965f + .035f * intensity
                        scaleX = scale
                        scaleY = scale
                        transformOrigin = TransformOrigin(0f, .5f)
                        val blurDp = blurDpState.value
                        val blurPx = if (canBlur && isVisible && blurDp > .05f) blurDp.dp.toPx() else 0f
                        renderEffect = if (blurPx > 0f) BlurEffect(blurPx, blurPx, blurEdgeTreatment) else null
                    }) {
                        if (emphasize && line.words.isNotEmpty()) {
                            PrismWordLyric(line, clock, Modifier, Color.White, activeGlow, size)
                        } else {
                            Text(line.text, fontSize = size.sp, lineHeight = (size + 8).sp,
                                color = lineColor, fontWeight = FontWeight.Bold,
                                style = TextStyle(shadow = activeGlow))
                        }
                        if (!line.translation.isNullOrBlank()) {
                            Text(line.translation, fontSize = (size / 2).coerceAtLeast(13).sp,
                                lineHeight = ((size / 2).coerceAtLeast(13) + 6).sp,
                                color = Color.White.copy(alpha = prismLyricTranslationAlpha(alpha)),
                                modifier = Modifier.padding(top = 5.dp),
                                style = TextStyle(shadow = activeGlow))
                        }
                    }
                }
                state.lyricCredit?.let { credit -> item { PrismLyricsCredit(credit) } }
            }
            if (state.onlineLyricsLoading && state.lyricAvailability == PrismLyricAvailability.Searching &&
                lines.none { it.words.isNotEmpty() }) {
                Text(tr("正在匹配逐字歌词…", "Looking for word timing…"),
                    modifier = Modifier.align(Alignment.TopCenter).padding(top = 6.dp)
                        .background(Color.White.copy(alpha = .16f), RoundedCornerShape(16.dp))
                        .padding(horizontal = 12.dp, vertical = 5.dp),
                    fontSize = 12.sp, color = Color.White)
            }
        }
    }
}

internal fun prismRadioUpcomingDisplayPrograms(
    radio: PrismRadioState,
    limit: Int = 24,
): List<PrismRadioUpcomingProgram> = radio.upcoming.take(limit.coerceAtLeast(0))

@Composable
private fun QueuePage(
    state: PrismUiState,
    action: (PrismAction) -> Unit,
    onSkipHint: (Int) -> Unit = {},
    onSelectQueueItem: (Int) -> Unit = {},
) {
    val listState = rememberLazyListState()
    val queueShadowRadius = with(LocalDensity.current) { 2.5.dp.toPx() }
    val queueTextShadow = remember(queueShadowRadius) {
        Shadow(Color.Black.copy(alpha = .40f), Offset(0f, 1f), queueShadowRadius)
    }
    if (state.radio.active) {
        Column(Modifier.fillMaxSize()) {
            RadioScheduleQueue(state, queueTextShadow, Modifier.fillMaxWidth().weight(1f))
            MiniPlayerFooter(state, action, onSkipHint)
        }
        return
    }
    val currentId = state.current?.id
    val currentIdx = remember(state.queue, currentId) {
        if (currentId == null) -1 else state.queue.indexOfFirst { it.id == currentId }
    }
    LaunchedEffect(currentIdx, state.queue.size) {
        if (currentIdx >= 0 && currentIdx < state.queue.size) {
            listState.scrollToItem(maxOf(0, currentIdx))
        }
    }
    Column(Modifier.fillMaxSize()) {
        if (state.queue.isEmpty()) Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            InlineState(tr("队列是空的", "Queue is empty"), tr("播放一首歌或把歌曲添加到队列。", "Play a song or add tracks to the queue."), Glyph.List)
        } else LazyColumn(Modifier.fillMaxWidth().weight(1f), state = listState, contentPadding = PaddingValues(vertical = 8.dp)) {
            item("queue-header") {
                val upcoming = if (currentIdx >= 0) (state.queue.size - currentIdx - 1).coerceAtLeast(0) else state.queue.size
                Text(
                    if (upcoming > 0) tr("接下来播放 · 共 ${state.queue.size} 首（后续 $upcoming 首）", "Up Next · ${state.queue.size} tracks ($upcoming upcoming)")
                    else tr("当前队列 · 共 ${state.queue.size} 首", "Queue · ${state.queue.size} tracks"),
                    Modifier.padding(horizontal = 22.dp, vertical = 6.dp),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    color = Color.White.copy(alpha = .84f),
                    style = TextStyle(shadow = queueTextShadow),
                )
            }
            itemsIndexed(state.queue, key = { index, track -> index.toString() + ":" + track.id }, contentType = { _, _ -> "queue_item" }) { index, track ->
                val active = currentIdx >= 0 && index == currentIdx
                val resolving = state.resolvingTrackId != null && state.resolvingTrackId == track.id
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 2.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(if (active) Color.White.copy(alpha = 0.14f) else Color.Transparent)
                        .heightIn(min = 60.dp)
                        .padding(start = 6.dp, end = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(
                        Modifier
                            .weight(1f)
                            .heightIn(min = 58.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .combinedClickable(
                                onClick = { action(PrismAction.PlayQueueIndex(index)) },
                                onLongClick = { onSelectQueueItem(index) },
                            )
                            .padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val onlineQueueTrack = track.takeUnless { it.isLocal }
                        PrismArtwork(
                            uri = track.artworkUri,
                            modifier = Modifier.size(43.dp),
                            radius = 8.dp,
                            variant = track.title.hashCode(),
                            rescueTitle = onlineQueueTrack?.title,
                            rescueArtist = onlineQueueTrack?.artist,
                            rescueAlbum = onlineQueueTrack?.album,
                            rescueDurationMs = onlineQueueTrack?.durationMs ?: 0L,
                        )
                        Column(Modifier.weight(1f).padding(start = 11.dp)) {
                            Text(
                                track.title.ifBlank { tr("未知曲目", "Unknown track") },
                                fontSize = 14.sp,
                                fontWeight = if (active) FontWeight.Bold else FontWeight.SemiBold,
                                color = Color.White,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                style = TextStyle(shadow = queueTextShadow),
                            )
                            val sub = buildString {
                                if (active) append(tr("正在播放", "Now playing"))
                                if (track.artist.isNotBlank()) {
                                    if (isNotEmpty()) append(" · ")
                                    append(track.artist)
                                }
                            }
                            if (sub.isNotBlank()) {
                                Text(
                                    sub,
                                    fontSize = 12.sp,
                                    color = Color.White.copy(alpha = .84f),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    style = TextStyle(shadow = queueTextShadow),
                                )
                            }
                        }
                        if (resolving) {
                            Spacer(Modifier.width(8.dp))
                            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = Color.White)
                        }
                    }
                    IconTap(Glyph.More, tr("队列选项", "Queue options")) { onSelectQueueItem(index) }
                }
            }
        }
        MiniPlayerFooter(state, action, onSkipHint)
    }
}

@Composable
private fun RadioScheduleQueue(
    state: PrismUiState,
    textShadow: Shadow,
    modifier: Modifier,
) {
    val upcoming = remember(state.radio.upcoming) { prismRadioUpcomingDisplayPrograms(state.radio) }
    val liveTitle = state.radio.title?.takeIf(String::isNotBlank) ?: state.current?.title?.takeIf(String::isNotBlank)
    val liveArtist = state.radio.subtitle?.takeIf(String::isNotBlank) ?: state.current?.artist?.takeIf(String::isNotBlank)
    val liveCover = state.radio.artworkUri?.takeIf(String::isNotBlank) ?: state.current?.artworkUri
    LazyColumn(
        modifier = modifier.testTag("prism_radio_schedule_queue"),
        contentPadding = PaddingValues(vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        item("radio-schedule-header") {
            Text(
                if (upcoming.isNotEmpty()) {
                    tr("电台节目表 · 接下来 ${upcoming.size} 首", "Radio Schedule · ${upcoming.size} upcoming")
                } else {
                    tr("HITS 电台节目表", "HITS Radio Schedule")
                },
                Modifier.padding(horizontal = 22.dp, vertical = 6.dp),
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                color = Color.White.copy(alpha = .84f),
                style = TextStyle(shadow = textShadow),
            )
        }
        if (liveTitle != null) {
            item("radio-schedule-now") {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 3.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(Color.White.copy(alpha = 0.14f))
                        .heightIn(min = 62.dp)
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    PrismArtwork(
                        uri = liveCover,
                        modifier = Modifier.size(43.dp),
                        radius = 8.dp,
                        variant = liveTitle.hashCode(),
                        rescueTitle = liveTitle,
                        rescueArtist = liveArtist,
                        rescueDurationMs = state.radio.durationMs,
                    )
                    Column(Modifier.weight(1f).padding(start = 11.dp, end = 8.dp)) {
                        Text(
                            liveTitle,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.White,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            style = TextStyle(shadow = textShadow),
                        )
                        if (!liveArtist.isNullOrBlank()) {
                            Text(
                                liveArtist,
                                fontSize = 12.sp,
                                color = Color.White.copy(alpha = .84f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                style = TextStyle(shadow = textShadow),
                            )
                        }
                    }
                    Row(
                        Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .background(Color.White.copy(alpha = 0.14f))
                            .padding(horizontal = 8.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Box(Modifier.size(6.dp).clip(CircleShape).background(Color(0xFF4ADE80)))
                        Text(
                            tr("直播中", "LIVE"),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.White,
                            style = TextStyle(shadow = textShadow),
                        )
                    }
                }
            }
        }
        if (upcoming.isNotEmpty()) {
            item("radio-upcoming-section") {
                Text(
                    tr("即将播出", "Up Next"),
                    Modifier.padding(start = 22.dp, end = 22.dp, top = 10.dp, bottom = 4.dp),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White.copy(alpha = .84f),
                    style = TextStyle(shadow = textShadow),
                )
            }
            itemsIndexed(
                items = upcoming,
                key = { idx, item -> "radio-up:$idx:${item.id}" },
                contentType = { _, _ -> "radio_upcoming_program" },
            ) { _, program ->
                val timeLabel = remember(program.startTimeLabel, program.startEpochMs) {
                    program.resolvedStartTimeLabel()
                }
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 2.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .heightIn(min = 60.dp)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    PrismArtwork(
                        uri = program.artworkUri,
                        modifier = Modifier.size(43.dp),
                        radius = 8.dp,
                        variant = program.title.hashCode(),
                        rescueTitle = program.title.takeIf(String::isNotBlank),
                        rescueArtist = program.artist.takeIf(String::isNotBlank),
                    )
                    Column(Modifier.weight(1f).padding(start = 11.dp, end = 8.dp)) {
                        Text(
                            program.title.ifBlank { tr("未知节目", "Unknown program") },
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.White,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            style = TextStyle(shadow = textShadow),
                        )
                        if (program.artist.isNotBlank()) {
                            Text(
                                program.artist,
                                fontSize = 12.sp,
                                color = Color.White.copy(alpha = .84f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                style = TextStyle(shadow = textShadow),
                            )
                        }
                    }
                    if (timeLabel.isNotBlank()) {
                        Box(
                            Modifier
                                .clip(RoundedCornerShape(8.dp))
                                .background(Color.White.copy(alpha = 0.13f))
                                .padding(horizontal = 8.dp, vertical = 4.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                timeLabel,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = Color.White,
                                style = TextStyle(shadow = textShadow),
                            )
                        }
                    }
                }
            }
        } else if (!state.radio.next.isNullOrBlank()) {
            item("radio-next-fallback") {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(Color.White.copy(alpha = 0.08f))
                        .padding(horizontal = 12.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    PrismGlyph(Glyph.Radio, Modifier.size(18.dp), Color.White)
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            tr("接下来", "Next up"),
                            fontSize = 11.sp,
                            color = Color.White.copy(alpha = .84f),
                            style = TextStyle(shadow = textShadow),
                        )
                        Text(
                            state.radio.next,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.White,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            style = TextStyle(shadow = textShadow),
                        )
                    }
                }
            }
        } else {
            item("radio-upcoming-empty") {
                Text(
                    tr("当前时段暂无更多排播节目。", "No more scheduled programs in this broadcast window."),
                    Modifier.padding(horizontal = 22.dp, vertical = 18.dp),
                    fontSize = 13.sp,
                    color = Color.White.copy(alpha = .84f),
                    style = TextStyle(shadow = textShadow),
                )
            }
        }
    }
}

@Composable
private fun MiniPlayerFooter(state: PrismUiState, action: (PrismAction) -> Unit, onSkipHint: (Int) -> Unit = {}) {
    val track = state.current ?: return
    val shadowRadius = with(LocalDensity.current) { 2.5.dp.toPx() }
    val footerShadow = remember(shadowRadius) {
        Shadow(Color.Black.copy(alpha = .40f), Offset(0f, 1f), shadowRadius)
    }
    Row(Modifier.fillMaxWidth().padding(start=20.dp,end=15.dp,bottom=8.dp,top=3.dp).heightIn(min=49.dp),verticalAlignment=Alignment.CenterVertically) {
        val onlineFooterTrack = track.takeUnless { it.isLocal }
        PrismArtwork(
            uri = track.artworkUri,
            modifier = Modifier.size(39.dp),
            radius = 8.dp,
            variant = track.title.hashCode(),
            rescueTitle = onlineFooterTrack?.title,
            rescueArtist = onlineFooterTrack?.artist,
            rescueAlbum = onlineFooterTrack?.album,
            rescueDurationMs = onlineFooterTrack?.durationMs ?: 0L,
        )
        Column(Modifier.weight(1f).padding(start=10.dp)) {
            Text(track.title,fontSize=13.sp,fontWeight=FontWeight.SemiBold,color=Color.White,maxLines=1,overflow=TextOverflow.Ellipsis,
                style = TextStyle(shadow = footerShadow))
            Text(track.artist,fontSize=11.sp,color=Color.White.copy(alpha = .84f),maxLines=1,overflow=TextOverflow.Ellipsis,
                style = TextStyle(shadow = footerShadow))
        }
        IconTap(if(state.playing)Glyph.Pause else Glyph.Play,if(state.playing)tr("暂停","Pause")else tr("播放","Play")){action(PrismAction.TogglePlay)}
        IconTap(Glyph.Next,tr("下一首","Next"),enabled=state.canSkipNext && !state.radio.active){
            onSkipHint(1)
            action(PrismAction.Next)
        }
    }
}
