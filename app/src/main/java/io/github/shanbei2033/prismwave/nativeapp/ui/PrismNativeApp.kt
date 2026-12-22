package io.github.shanbei2033.prismwave.nativeapp.ui

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.core.view.WindowCompat
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.imageLoader
import coil.memory.MemoryCache
import java.util.Locale
import kotlinx.coroutines.delay

internal val LocalPrismDark = staticCompositionLocalOf { true }
internal val LocalPrismChinese = compositionLocalOf { true }

@Composable
internal fun tr(zh: String, en: String): String =
    PrismLocalization.translate(zh, en, LocalPrismLanguage.current)

@Composable
internal fun tr(zhHans: String, zhHant: String, en: String): String =
    PrismLocalization.translate(zhHans, zhHant, en, LocalPrismLanguage.current)

@Composable
fun PrismNativeApp(
    state: PrismUiState = PrismUiState(),
    onAction: (PrismAction) -> Unit = {},
    modifier: Modifier = Modifier,
    overlays: @Composable () -> Unit = {},
) {
    val cfg = LocalConfiguration.current
    val dark = when (state.themeMode) {
        PrismThemeMode.Light -> false
        PrismThemeMode.Dark -> true
        PrismThemeMode.System -> (cfg.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
    }
    val systemLocale = cfg.locales[0] ?: Locale.getDefault()
    val resolvedLanguage = PrismLocalization.resolveLanguage(state.appLanguage, systemLocale)
    val animateTheme = rememberSystemAnimationsEnabled()
    MaterialTheme(colorScheme = animatedPrismColorScheme(dark, animateTheme)) {
        CompositionLocalProvider(
            LocalPrismDark provides dark,
            LocalArtworkOnline provides state.onlineEnabled,
            LocalPrismLanguage provides resolvedLanguage,
            LocalPrismChinese provides (resolvedLanguage != PrismAppLanguage.En),
            LocalContentColor provides MaterialTheme.colorScheme.onBackground
        ) {
            PrismShell(state, onAction, modifier)
            overlays()
        }
    }
}

private val DockHeight = 64.dp
private val NavigationHeight = 66.dp
private val ChromeGap = 8.dp
private val ChromeBottomMargin = 8.dp
private val ContentBelowChrome = 8.dp

private data class PrismRouteFrame(val page: PrismPage, val detail: String? = null) {
    val key: String get() = if (detail == null) page.name else page.name + ":detail:" + detail
    val isDetail: Boolean get() = detail != null ||
        page in setOf(
            PrismPage.Search,
            PrismPage.Settings,
            PrismPage.OnlineSources,
            PrismPage.Equalizer,
            PrismPage.LyricsSettings,
            PrismPage.Radio,
            PrismPage.Albums,
        )
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalComposeUiApi::class)
@Composable
private fun PrismShell(state: PrismUiState, action: (PrismAction) -> Unit, modifier: Modifier) {
    val nextClock = PrismPlaybackClock.from(state)
    val clockState = remember { mutableStateOf(nextClock) }
    SideEffect {
        if (clockState.value != nextClock) clockState.value = nextClock
    }
    val staticState = stripClockForStaticState(state)
    var pickedPage by rememberSaveable { mutableStateOf<PrismPage?>(null) }
    var fullscreen by rememberSaveable { mutableStateOf(false) }
    var dockCoverBounds by remember { mutableStateOf(Rect.Zero) }
    var playlistId by rememberSaveable { mutableStateOf<String?>(null) }
    var featuredId by rememberSaveable { mutableStateOf<String?>(null) }
    var settingsReturn by rememberSaveable { mutableStateOf(PrismPage.More) }
    var radioReturn by rememberSaveable { mutableStateOf(PrismPage.More) }
    var searchReturn by rememberSaveable { mutableStateOf(PrismPage.Home) }
    var pendingSearchQuery by rememberSaveable { mutableStateOf("") }
    var eqReturn by rememberSaveable { mutableStateOf(PrismPage.Settings) }
    var eqReturnFullPlay by rememberSaveable { mutableStateOf(false) }
    var trackMenu by remember { mutableStateOf<PrismTrackMenuRequest?>(null) }
    val routeStateHolder = rememberSaveableStateHolder()
    LaunchedEffect(staticState.initialPage, pickedPage) {
        when (pickedPage ?: staticState.initialPage) {
            PrismPage.Favorites -> { pickedPage = PrismPage.Playlists; playlistId = FavoritePlaylistId }
            else -> if (pickedPage == null) pickedPage = staticState.initialPage
        }
    }
    val page = pickedPage
    LaunchedEffect(staticState.current == null) {
        if (staticState.current == null && fullscreen) fullscreen = false
    }
    val fullOpen = fullscreen && staticState.current != null
    val favorite = builtInFavorites(staticState)
    val dark = LocalPrismDark.current
    val hostView = LocalView.current
    DisposableEffect(hostView, dark, fullOpen) {
        val window = hostView.context.findHostActivity()?.window
        if (window != null) {
            WindowCompat.getInsetsController(window, hostView).isAppearanceLightStatusBars = !dark && !fullOpen
        }
        onDispose {
            if (window != null && fullOpen) {
                WindowCompat.getInsetsController(window, hostView).isAppearanceLightStatusBars = !dark
            }
        }
    }
    val glassScene = rememberPrismGlassScene(staticState.liquidGlass)
    val glass = glassScene.backdrop
    val density = LocalDensity.current
    val imeInsets = WindowInsets.ime
    val keyboard by remember(imeInsets, density) { derivedStateOf { imeInsets.getBottom(density) > 0 } }
    val animateMotion = rememberSystemAnimationsEnabled()
    LaunchedEffect(keyboard, staticState.current?.id) {
        if (keyboard || staticState.current == null) dockCoverBounds = Rect.Zero
    }
    val navInsets = WindowInsets.navigationBars
    val systemBottom = with(density) { navInsets.getBottom(this).toDp() }
    val navigate: (PrismPage) -> Unit = { target ->
        if (target == PrismPage.Settings &&
            page != PrismPage.Settings &&
            page != PrismPage.OnlineSources &&
            page != PrismPage.Equalizer &&
            page != PrismPage.LyricsSettings
        ) settingsReturn = when (page) {
            PrismPage.Home -> PrismPage.Home
            PrismPage.Library -> PrismPage.Library
            else -> PrismPage.More
        }
        if (target == PrismPage.Radio && page != PrismPage.Radio)
            radioReturn = if (page == PrismPage.Home) PrismPage.Home else PrismPage.More
        if (target == PrismPage.Search && page != PrismPage.Search)
            searchReturn = if (page == PrismPage.Library) PrismPage.Library else PrismPage.Home
        pickedPage = if (target==PrismPage.Favorites) PrismPage.Playlists else target
        featuredId = null
        playlistId = FavoritePlaylistId.takeIf { target==PrismPage.Favorites }
    }
    val goBack = {
        when {
            playlistId != null -> playlistId = null
            featuredId != null -> featuredId = null
            page == PrismPage.Equalizer -> {
                if (eqReturnFullPlay && staticState.current != null) {
                    eqReturnFullPlay = false
                    pickedPage = eqReturn
                    fullscreen = true
                } else {
                    eqReturnFullPlay = false
                    navigate(eqReturn)
                }
            }
            page == PrismPage.OnlineSources -> navigate(PrismPage.Settings)
            page == PrismPage.LyricsSettings -> navigate(PrismPage.Settings)
            page == PrismPage.Search -> navigate(searchReturn)
            page == PrismPage.Albums -> navigate(PrismPage.More)
            page == PrismPage.Settings -> navigate(settingsReturn)
            page == PrismPage.Radio -> navigate(radioReturn)
            else -> navigate(if (staticState.onlineEnabled) PrismPage.Home else PrismPage.Library)
        }
    }
    BackHandler(enabled = !fullOpen && page != null &&
        (playlistId != null || featuredId != null || page != (if (staticState.onlineEnabled) PrismPage.Home else PrismPage.Library)), onBack = goBack)
    Box(modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).semantics { testTagsAsResourceId = true }) {
        // Full Play animates its own single artwork layer back to this real, measured Dock
        // while the exact origin route (including scroll and navigation) stays composed.
        if (page == null) {
            Box(Modifier.fillMaxSize(), contentAlignment=Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
                    PrismGlyph(Glyph.Music, Modifier.size(32.dp), MaterialTheme.colorScheme.primary)
                    CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                }
            }
        } else {
            // AnimatedContent has its own layout, not a Box. If scenes and chrome are
            // emitted as siblings directly there, Modifier.align(BoxScope) is ignored.
            // Keep the backdrop and its consumers as siblings within this viewport Box.
            Box(Modifier.fillMaxSize()) {
                val bottom = if (keyboard) 12.dp else
                    DockHeight + NavigationHeight + ChromeGap + ChromeBottomMargin + ContentBelowChrome + systemBottom
                val onMenu: (PrismTrackMenuRequest) -> Unit = { trackMenu = it }
                val allFeatures = remember(staticState.features, staticState.home) {
                    staticState.features + listOfNotNull(staticState.home.today, staticState.home.dailyAlbum) +
                        staticState.home.channels + staticState.home.explore
                }
                Box(Modifier.fillMaxSize().capturePrismGlassBackdrop(glass)
                    .background(MaterialTheme.colorScheme.background)) {
                    val detail = when (page) {
                        PrismPage.Home -> featuredId
                        PrismPage.Playlists -> playlistId
                        else -> null
                    }
                    val currentDestination = PrismRouteFrame(page, detail)
                    AnimatedContent(
                        targetState = currentDestination, label = "PrismFlow destination",
                        modifier = Modifier.fillMaxSize().then(if (fullOpen) Modifier.clearAndSetSemantics {} else Modifier),
                        contentKey = { it.key },
                        transitionSpec = {
                            if (!animateMotion) {
                                fadeIn(tween(0)) togetherWith fadeOut(tween(0))
                            } else {
                                val direction = if (targetState.isDetail) 1 else -1
                                if (targetState.isDetail || initialState.isDetail) {
                                    (fadeIn(tween(190)) + slideInHorizontally(tween(245, easing = FastOutSlowInEasing)) {
                                        direction * it / 7
                                    }) togetherWith (fadeOut(tween(155)) + slideOutHorizontally(tween(210)) {
                                        -direction * it / 10
                                    })
                                } else fadeIn(tween(140)) togetherWith fadeOut(tween(95))
                            }
                        },
                    ) { destination ->
                        val route = destination.page
                        val ownsViewport = destination == currentDestination && !fullOpen
                        routeStateHolder.SaveableStateProvider(destination.key) {
                            Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)).imePadding()) {
                                val feature = allFeatures.firstOrNull { it.id == destination.detail }
                                val playlist = if (destination.detail == FavoritePlaylistId) favorite else staticState.playlists.firstOrNull { it.id == destination.detail }
                                if (route == PrismPage.Home && feature != null) {
                                    val featureTitle = if (feature.id in setOf("daily-top-100", "trending", "top-playlist", "global-top100")) {
                                        tr("Top 100 趋势", "Top 100 Trending")
                                    } else {
                                        PrismLocalization.localizeZh(feature.title, LocalPrismLanguage.current)
                                    }
                                    PrismTrackPage(featureTitle, feature.tracks, bottom, action, onMenu, goBack, showInformationBadge = false, currentTrackId = staticState.current?.id, resolvingTrackId = staticState.resolvingTrackId, enrichThisViewport = ownsViewport)
                                } else when (route) {
                                    PrismPage.Home -> PrismHome(staticState, bottom, action, navigate, onMenu) { featuredId = it }
                                    PrismPage.Search -> PrismSearch(
                                        state = staticState,
                                        bottom = bottom,
                                        action = action,
                                        menu = onMenu,
                                        back = goBack,
                                        initialQuery = pendingSearchQuery,
                                        onInitialQueryConsumed = { pendingSearchQuery = "" },
                                    )
                                    PrismPage.Library -> PrismLibrary(
                                        state = staticState,
                                        bottom = bottom,
                                        action = action,
                                        menu = onMenu,
                                        onManage = { navigate(PrismPage.Settings) },
                                        enrichThisViewport = ownsViewport,
                                        onSearchOnline = { queryText ->
                                            pendingSearchQuery = queryText
                                            navigate(PrismPage.Search)
                                        },
                                    )
                                    PrismPage.Playlists -> if (playlist == null) {
                                        PrismPlaylists(staticState, favorite, bottom, action) { playlistId = it }
                                    } else PrismTrackPage(playlist.title, playlist.tracks, bottom, action, onMenu, goBack, playlist, currentTrackId = staticState.current?.id, resolvingTrackId = staticState.resolvingTrackId, enrichThisViewport = ownsViewport)
                                    PrismPage.More -> PrismMore(bottom, navigate)
                                    PrismPage.Settings -> PrismSettings(
                                        state = staticState,
                                        bottom = bottom,
                                        action = action,
                                        back = goBack,
                                        onOpenSources = { navigate(PrismPage.OnlineSources) },
                                        onOpenEqualizer = {
                                            eqReturn = PrismPage.Settings
                                            eqReturnFullPlay = false
                                            navigate(PrismPage.Equalizer)
                                        },
                                        onOpenLyricsSettings = { navigate(PrismPage.LyricsSettings) },
                                        glassRenderer = glassScene.renderer,
                                    )
                                    PrismPage.OnlineSources -> PrismOnlineSources(staticState, bottom, action, goBack)
                                    PrismPage.Equalizer -> PrismEqualizerScreen(staticState, bottom, action, goBack)
                                    PrismPage.LyricsSettings -> PrismLyricsSettingsScreen(staticState, bottom, action, goBack)
                                    PrismPage.Favorites -> PrismTrackPage(favorite.title,favorite.tracks,bottom, action, onMenu, goBack, favorite, currentTrackId = staticState.current?.id, resolvingTrackId = staticState.resolvingTrackId, enrichThisViewport = ownsViewport)
                                    PrismPage.Albums -> PrismAlbums(staticState, bottom, action, onMenu, goBack, enrichThisViewport = ownsViewport)
                                    PrismPage.Artists -> PrismArtists(staticState, bottom, action, onMenu)
                                    PrismPage.Radio -> PrismRadioPage(staticState.radio, bottom, action, goBack, clockState = clockState)
                                }
                            }
                        }
                    }
                }
                if (!keyboard) Column(
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                        .then(if (fullOpen) Modifier.clearAndSetSemantics {} else Modifier)
                        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal))
                        .padding(horizontal = 16.dp).padding(bottom = ChromeBottomMargin),
                    verticalArrangement = Arrangement.spacedBy(ChromeGap)
                ) {
                    PrismGlassSurface(glass, dark, Modifier.fillMaxWidth().height(DockHeight).testTag("prism_playback_dock"), RoundedCornerShape(22.dp), PrismGlassKind.Player,
                        preferenceEnabled = staticState.liquidGlass) {
                        PrismDock(
                            state = staticState,
                            action = action,
                            onArtworkPosition = { next -> if (dockCoverBounds != next) dockCoverBounds = next },
                        ) {
                            if (staticState.current != null) {
                                trackMenu = null
                                fullscreen = true
                            } else navigate(PrismPage.Library)
                        }
                    }
                    PrismGlassSurface(glass, dark, Modifier.fillMaxWidth().height(NavigationHeight).testTag("prism_bottom_navigation"), RoundedCornerShape(24.dp), PrismGlassKind.Navigation,
                        preferenceEnabled = staticState.liquidGlass) {
                        PrismNavigation(page, navigate)
                    }
                }
            }
        }
        if (fullOpen) PrismFullPlay(
            state = staticState,
            action = action,
            dockCoverBounds = dockCoverBounds,
            onOpenEqualizer = {
                eqReturn = page ?: PrismPage.Home
                eqReturnFullPlay = true
                fullscreen = false
                navigate(PrismPage.Equalizer)
            },
            clockState = clockState,
        ) { fullscreen = false }
        val latestAction by rememberUpdatedState(action)
        val activeNotice = staticState.notice?.takeIf { it.isNotBlank() }
        var renderedNotice by remember { mutableStateOf("") }
        if (activeNotice != null && renderedNotice != activeNotice) {
            renderedNotice = activeNotice
        }
        LaunchedEffect(staticState.noticeId, staticState.notice) {
            if (!staticState.notice.isNullOrBlank()) {
                delay(PRISM_NOTICE_AUTO_DISMISS_MS)
                latestAction(PrismAction.DismissNotice)
            }
        }
        val noticeFadeMs = if (animateMotion) 180 else 0
        val noticeSlideInMs = if (animateMotion) 200 else 0
        val noticeExitMs = if (animateMotion) 180 else 0
        AnimatedVisibility(
            visible = activeNotice != null,
            modifier = Modifier
                .align(Alignment.TopCenter)
                .statusBarsPadding()
                .padding(top = if (fullOpen) 62.dp else 12.dp, start = 18.dp, end = 18.dp),
            enter = fadeIn(tween(noticeFadeMs)) + slideInVertically(tween(noticeSlideInMs)) { -it / 2 },
            exit = fadeOut(tween(noticeExitMs)) + slideOutVertically(tween(noticeExitMs)) { -it / 2 },
            label = "prism_top_notice",
        ) {
            Surface(
                shape = RoundedCornerShape(20.dp),
                color = MaterialTheme.colorScheme.surfaceVariant,
                shadowElevation = 4.dp,
            ) {
                Row(Modifier.padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        PrismLocalization.localizeZh(renderedNotice, LocalPrismLanguage.current),
                        Modifier.weight(1f),
                        style = MaterialTheme.typography.bodySmall,
                    )
                    IconTap(Glyph.Close, tr("关闭提示", "Dismiss")) { latestAction(PrismAction.DismissNotice) }
                }
            }
        }
    }
    trackMenu?.let {
        PrismTrackMenu(
            request = it,
            playlists = staticState.playlists,
            action = action,
            savedOnlineIds = staticState.savedOnlineIds,
        ) { trackMenu = null }
    }
}

private class DockSwitchTracker {
    var lastTrackId: String? = null
    var pendingHint: Int = 0
    var direction: Int = 0
}

@Composable
private fun PrismDock(state: PrismUiState, action: (PrismAction) -> Unit, onArtworkPosition: (Rect) -> Unit, onOpen: () -> Unit) {
    val track = state.current
    val chrome = MaterialTheme.colorScheme.onSurface
    val animationsEnabled = rememberSystemAnimationsEnabled()
    val density = LocalDensity.current
    val coverSlidePx = with(density) { 14.dp.roundToPx() }
    val textSlidePx = with(density) { 20.dp.roundToPx() }
    val queueIds = remember(state.queue) { state.queue.map(PrismTrack::id) }
    val switchTracker = remember { DockSwitchTracker() }
    val currentTrackId = track?.id
    if (switchTracker.lastTrackId != currentTrackId) {
        switchTracker.direction = if (currentTrackId == null || switchTracker.lastTrackId == null) {
            0
        } else {
            prismTrackSwitchDirection(
                previousTrackId = switchTracker.lastTrackId,
                currentTrackId = currentTrackId,
                queueIds = queueIds,
                explicitHint = switchTracker.pendingHint,
            )
        }
        switchTracker.lastTrackId = currentTrackId
        switchTracker.pendingHint = 0
    }
    val switchDirection = switchTracker.direction
    Row(Modifier.fillMaxSize().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(
            Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(16.dp))
                .clickable(role = Role.Button, onClickLabel = tr("打开播放页", "Open now playing"), onClick = onOpen),
            verticalAlignment = Alignment.CenterVertically
        ) {
            // Stationary outer frame preserves 0.00px Dock <-> FullPlay hero morph bounds during track switches.
            Box(
                Modifier.size(43.dp).clip(RoundedCornerShape(10.dp)).onGloballyPositioned { coordinates ->
                    if (track != null) {
                        val origin = coordinates.positionInRoot()
                        onArtworkPosition(Rect(origin.x, origin.y, origin.x + coordinates.size.width, origin.y + coordinates.size.height))
                    }
                },
                contentAlignment = Alignment.Center,
            ) {
                AnimatedContent(
                    targetState = track,
                    contentKey = { it?.id ?: "__empty__" },
                    transitionSpec = {
                        if (!animationsEnabled) {
                            (fadeIn(tween(0)) togetherWith fadeOut(tween(0)))
                                .using(SizeTransform(clip = false))
                        } else if (switchDirection == 0) {
                            (fadeIn(tween(180, easing = FastOutSlowInEasing)) togetherWith
                                fadeOut(tween(140, easing = FastOutSlowInEasing)))
                                .using(SizeTransform(clip = false))
                        } else {
                            val dir = switchDirection
                            val enter = slideInHorizontally(tween(220, easing = FastOutSlowInEasing)) { dir * coverSlidePx } +
                                fadeIn(tween(200, easing = FastOutSlowInEasing))
                            val exit = slideOutHorizontally(tween(170, easing = FastOutSlowInEasing)) { -dir * coverSlidePx } +
                                fadeOut(tween(140, easing = FastOutSlowInEasing))
                            (enter togetherWith exit).using(SizeTransform(clip = false))
                        }
                    },
                    label = "prism_dock_cover_switch",
                ) { slotTrack ->
                    val onlineSlot = slotTrack?.takeUnless { it.isLocal }
                    PrismArtwork(
                        uri = slotTrack?.artworkUri,
                        modifier = Modifier.fillMaxSize(),
                        radius = 10.dp,
                        variant = slotTrack?.title?.hashCode() ?: 0,
                        rescueTitle = onlineSlot?.title,
                        rescueArtist = onlineSlot?.artist,
                        rescueAlbum = onlineSlot?.album,
                        rescueDurationMs = onlineSlot?.durationMs ?: 0L,
                    )
                }
            }
            Spacer(Modifier.width(10.dp))
            Box(Modifier.weight(1f).clip(RoundedCornerShape(8.dp))) {
                AnimatedContent(
                    targetState = track,
                    contentKey = { it?.id ?: "__empty__" },
                    transitionSpec = {
                        if (!animationsEnabled) {
                            (fadeIn(tween(0)) togetherWith fadeOut(tween(0)))
                                .using(SizeTransform(clip = false))
                        } else if (switchDirection == 0) {
                            (fadeIn(tween(180, easing = FastOutSlowInEasing)) togetherWith
                                fadeOut(tween(140, easing = FastOutSlowInEasing)))
                                .using(SizeTransform(clip = false))
                        } else {
                            val dir = switchDirection
                            val enter = slideInHorizontally(tween(240, delayMillis = 25, easing = FastOutSlowInEasing)) { dir * textSlidePx } +
                                fadeIn(tween(210, delayMillis = 25, easing = FastOutSlowInEasing))
                            val exit = slideOutHorizontally(tween(160, easing = FastOutSlowInEasing)) { -dir * (textSlidePx * 3 / 4) } +
                                fadeOut(tween(130, easing = FastOutSlowInEasing))
                            (enter togetherWith exit).using(SizeTransform(clip = false))
                        }
                    },
                    label = "prism_dock_text_switch",
                ) { slotTrack ->
                    Column(Modifier.fillMaxWidth()) {
                        Text(
                            slotTrack?.title?.takeIf { it.isNotBlank() } ?: tr("未在播放", "Not Playing"),
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = chrome,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            slotTrack?.artist?.takeIf { it.isNotBlank() } ?: tr("PrismFlow 音乐", "PrismFlow Music"),
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        }
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            Box(Modifier.size(36.dp).background(chrome.copy(alpha = .14f), CircleShape))
            IconTap(if (state.playing) Glyph.Pause else Glyph.Play,
                if (state.playing) tr("暂停", "Pause") else tr("播放", "Play"),
                enabled = track != null, size = 48.dp) { action(PrismAction.TogglePlay) }
        }
        IconTap(Glyph.Next, tr("下一首", "Next"), enabled = state.canSkipNext, size = 48.dp) {
            switchTracker.pendingHint = 1
            action(PrismAction.Next)
        }
    }
}

@Composable
private fun PrismNavigation(page: PrismPage, onSelect: (PrismPage) -> Unit) {
    val items = listOf(
        Triple(PrismPage.Home, tr("首页","Home"), Glyph.Home),
        Triple(PrismPage.Artists, tr("艺人","Artists"), Glyph.Artist),
        Triple(PrismPage.Library, tr("曲库","Library"), Glyph.Music),
        Triple(PrismPage.Playlists, tr("歌单","Playlists"), Glyph.List),
        Triple(PrismPage.More, tr("更多","More"), Glyph.More),
    )
    val picked = when(page) {
        PrismPage.Search -> PrismPage.Home
        PrismPage.Albums -> PrismPage.More
        PrismPage.Favorites -> PrismPage.Playlists
        else -> if (items.any { it.first == page }) page else PrismPage.More
    }
    Row(Modifier.fillMaxSize().padding(horizontal = 3.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        items.forEach { (item, label, glyph) ->
            val active = item == picked
            val tint = if (active) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurface
            Column(
                Modifier.weight(1f).fillMaxHeight().clip(RoundedCornerShape(18.dp))
                    .background(if (active) MaterialTheme.colorScheme.primaryContainer else Color.Transparent)
                    .clickable(role = Role.Tab) { onSelect(item) }
                    .semantics { selected = active; contentDescription = label },
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center
            ) {
                PrismGlyph(glyph, Modifier.size(21.dp), tint)
                Spacer(Modifier.height(3.dp))
                Text(label, color = tint, fontSize = 11.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1)
            }
        }
    }
}

private tailrec fun Context.findHostActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findHostActivity()
    else -> null
}

@Composable
internal fun PrismArtwork(
    uri: String?,
    modifier: Modifier = Modifier,
    radius: Dp = 14.dp,
    variant: Int = 0,
    rescueTitle: String? = null,
    rescueArtist: String? = null,
    rescueAlbum: String? = null,
    rescueDurationMs: Long = 0L,
) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val cacheRevision by ArtworkCache.revision.collectAsState()
    val cleanUri = uri?.takeIf(String::isNotBlank)
    val remoteUrl = remember(cleanUri) {
        cleanUri?.takeIf(::isRemoteArtworkUri)?.let(::normalizeRemoteCoverUrl)
    }
    val canRescue = !rescueTitle.isNullOrBlank()
    val isRemote = remoteUrl != null || (cleanUri == null && canRescue)
    val localRequest = remember(context, cleanUri, isRemote, cacheRevision) {
        if (cleanUri == null || isRemote) null
        else {
            val isFile = cleanUri.startsWith("file:", ignoreCase = true)
            coil.request.ImageRequest.Builder(context)
                .data(cleanUri)
                .memoryCacheKey("prism-art:$cleanUri:$cacheRevision")
                .diskCachePolicy(if (isFile) coil.request.CachePolicy.DISABLED else coil.request.CachePolicy.ENABLED)
                .build()
        }
    }
    var loaded by remember(cleanUri, localRequest) {
        val memoryHit = cleanUri != null && !isRemote &&
            context.imageLoader.memoryCache?.get(MemoryCache.Key("prism-art:$cleanUri:$cacheRevision")) != null
        mutableStateOf(memoryHit)
    }
    Box(modifier.clip(RoundedCornerShape(radius))) {
        when {
            isRemote -> RemoteArtwork(
                urls = listOfNotNull(remoteUrl),
                modifier = Modifier.matchParentSize(),
                rescueTitle = rescueTitle,
                rescueArtist = rescueArtist,
                rescueAlbum = rescueAlbum,
                rescueDurationMs = rescueDurationMs,
            ) {
                AbstractCover(Modifier.matchParentSize(), variant)
            }
            cleanUri == null -> AbstractCover(Modifier.matchParentSize(), variant)
            else -> {
                if (!loaded) AbstractCover(Modifier.matchParentSize(), variant)
                AsyncImage(
                    model = localRequest,
                    contentDescription = null,
                    modifier = Modifier.matchParentSize(),
                    contentScale = ContentScale.Crop,
                    onSuccess = { loaded = true },
                    onError = { loaded = false },
                )
            }
        }
    }
}

@Composable
internal fun AbstractCover(modifier: Modifier, variant: Int = 0) {
    val colors = when ((variant % 3 + 3) % 3) {
        1 -> listOf(Color(0xFF2B3D66), Color(0xFF111D31), Color(0xFF8BBCD0))
        2 -> listOf(Color(0xFF51384F), Color(0xFF26203B), Color(0xFFE09BAA))
        else -> listOf(Color(0xFF3D3B69), Color(0xFF14192C), Color(0xFFA7A5EB))
    }
    Canvas(modifier) {
        drawRect(Brush.linearGradient(listOf(colors[0], colors[1])))
        val center = Offset(size.width * .74f, size.height * .30f)
        val radius = size.minDimension * .67f
        drawCircle(Brush.radialGradient(listOf(colors[2].copy(alpha = .41f), Color.Transparent),center,radius),radius,center)
        for (i in 1..11) drawCircle(colors[2].copy(alpha = .22f - i * .013f),radius * (.16f+i*.083f),
            center,style = Stroke(.8.dp.toPx()))
        drawCircle(colors[2].copy(alpha = .68f), size.minDimension*.032f,center)
    }
}

internal enum class Glyph {
    Home, Search, Music, List, More, Play, Pause, Next, Prev, Back, Close, Heart, HeartFill,
    Sequential, Shuffle, Repeat, RepeatOne, Folder, Download, Settings, Arrow, Radio, Refresh, Add, Check,
    Album, Artist, Lyrics, Expand, Trash, Device, Offline, RadioRefresh, Equalizer, QrCode, Cloud, Language
}

@Composable
internal fun IconTap(glyph: Glyph, label: String, modifier: Modifier = Modifier,
    tint: Color = MaterialTheme.colorScheme.onSurface, enabled: Boolean = true, size: Dp = 48.dp, onClick: () -> Unit) {
    IconButton(onClick = onClick, modifier = modifier.size(size).semantics { contentDescription = label }, enabled = enabled) {
        PrismGlyph(glyph, Modifier.size(21.dp), if (enabled) tint else tint.copy(alpha = .34f))
    }
}

@Composable
internal fun PrismGlyph(glyph: Glyph, modifier: Modifier, color: Color) {
    Canvas(modifier) {
        val u = size.width / 24
        val v = size.height / 24
        val stroke = Stroke(u * 1.75f, cap = StrokeCap.Round, join = StrokeJoin.Round)
        fun p(x: Number, y: Number) = Offset(x.toFloat()*u, y.toFloat()*v)
        fun lines(vararg pts: Pair<Number,Number>, closed:Boolean = false, fill:Boolean=false) {
            val path = Path()
            pts.forEachIndexed { i,(x,y) -> if(i==0) path.moveTo(p(x,y).x,p(x,y).y) else path.lineTo(p(x,y).x,p(x,y).y) }
            if(closed) path.close()
            if(fill) drawPath(path,color) else drawPath(path,color,style=stroke)
        }
        fun arc(x:Number,y:Number,n:Number,start:Float,sweep:Float) = drawArc(color,start,sweep,false,p(x,y),Size(n.toFloat()*u,n.toFloat()*v),style=stroke)
        fun dot(x:Number,y:Number,r:Number,fill:Boolean=false) {
            if(fill) drawCircle(color,r.toFloat()*u,p(x,y)) else drawCircle(color,r.toFloat()*u,p(x,y),style=stroke)
        }
        fun box(x:Number,y:Number,w:Number,h:Number,fill:Boolean=false) {
            val s=Size(w.toFloat()*u,h.toFloat()*v)
            if(fill) drawRoundRect(color,p(x,y),s,CornerRadius(u)) else drawRoundRect(color,p(x,y),s,CornerRadius(2*u),style=stroke)
        }
        when(glyph) {
            Glyph.Home -> lines(4 to 10,12 to 3,20 to 10,20 to 21,4 to 21,closed=true)
            Glyph.Search -> {dot(10,10,6); lines(15 to 15,21 to 21)}
            Glyph.Music -> {lines(10 to 17,10 to 6,20 to 3,20 to 14);dot(7,17,3,true);dot(17,14,3,true)}
            Glyph.List -> {lines(3 to 6,20 to 6);lines(3 to 11,17 to 11);lines(3 to 16,13 to 16);lines(17 to 14,21 to 17,17 to 20,closed=true,fill=true)}
            Glyph.More -> {dot(5,12,1.35,true);dot(12,12,1.35,true);dot(19,12,1.35,true)}
            Glyph.Play -> lines(7 to 4,20 to 12,7 to 20,closed=true,fill=true)
            Glyph.Pause -> {box(7,5,3.7,14,true);box(14,5,3.7,14,true)}
            Glyph.Next -> {lines(6 to 5,17 to 12,6 to 19,closed=true,fill=true);lines(19 to 5,19 to 19)}
            Glyph.Prev -> {lines(18 to 5,7 to 12,18 to 19,closed=true,fill=true);lines(5 to 5,5 to 19)}
            Glyph.Back -> {lines(20 to 12,5 to 12);lines(11 to 6,5 to 12,11 to 18)}
            Glyph.Close -> {lines(6 to 6,18 to 18);lines(6 to 18,18 to 6)}
            Glyph.Heart, Glyph.HeartFill -> {
                val path=Path().apply {
                    moveTo(12*u,20*v);cubicTo(9*u,17*v,3*u,13*v,3*u,8*v)
                    cubicTo(3*u,4*v,8*u,2*v,12*u,7*v);cubicTo(16*u,2*v,21*u,4*v,21*u,8*v)
                    cubicTo(21*u,13*v,15*u,17*v,12*u,20*v);close()
                }
                if(glyph==Glyph.HeartFill) drawPath(path,color) else drawPath(path,color,style=stroke)
            }
            Glyph.Sequential -> {lines(4 to 7,16 to 7);lines(4 to 12,16 to 12);lines(4 to 17,16 to 17);lines(18 to 4,21 to 7,18 to 10)}
            Glyph.Shuffle -> {
                val upper=Path().apply { moveTo(3.5f*u,7*v); lineTo(6*u,7*v); cubicTo(9.9f*u,7*v,11.7f*u,17*v,16*u,17*v); lineTo(20.5f*u,17*v) }
                val lower=Path().apply { moveTo(3.5f*u,17*v); lineTo(6*u,17*v); cubicTo(9.9f*u,17*v,11.7f*u,7*v,16*u,7*v); lineTo(20.5f*u,7*v) }
                drawPath(upper,color,style=stroke); drawPath(lower,color,style=stroke)
                lines(17.8f to 4,20.8f to 7,17.8f to 10); lines(17.8f to 14,20.8f to 17,17.8f to 20)
            }
            Glyph.Repeat, Glyph.RepeatOne -> {lines(4 to 10,4 to 6,20 to 6);lines(17 to 3,20 to 6,17 to 9);lines(20 to 14,20 to 18,4 to 18);lines(7 to 15,4 to 18,7 to 21);if(glyph==Glyph.RepeatOne)lines(12 to 10,12 to 14)}
            Glyph.Folder -> lines(3 to 7,3 to 19,20 to 19,21 to 8,12 to 8,10 to 5,3 to 5,closed=true)
            Glyph.Download -> {lines(12 to 4,12 to 15);lines(7 to 10,12 to 15,17 to 10);lines(4 to 16,4 to 20,20 to 20,20 to 16)}
            Glyph.Settings -> {dot(12,12,3);dot(12,12,7);lines(12 to 2,12 to 5);lines(12 to 19,12 to 22);lines(2 to 12,5 to 12);lines(19 to 12,22 to 12);lines(5 to 5,7 to 7);lines(17 to 17,19 to 19);lines(19 to 5,17 to 7);lines(7 to 17,5 to 19)}
            Glyph.Arrow -> lines(9 to 6,15 to 12,9 to 18)
            Glyph.Radio -> {dot(12,12,2,true);arc(5,5,14,-44f,88f);arc(5,5,14,136f,88f);arc(1,1,22,-44f,88f);arc(1,1,22,136f,88f)}
            Glyph.Refresh, Glyph.RadioRefresh -> {
                // iOS SF Symbols arrow.clockwise geometry: centered open clockwise ring (15° -> 310°/-50°)
                // with symmetric chevron flush at the 1:30 endpoint (16.63, 6.68).
                arc(4.8, 5.0, 14.4, 15f, 295f)
                lines(15.76 to 3.19, 16.63 to 6.68, 13.11 to 7.43)
            }
            Glyph.Add -> {lines(12 to 5,12 to 19);lines(5 to 12,19 to 12)}
            Glyph.Check -> lines(5 to 12,10 to 17,20 to 7)
            Glyph.Album -> {box(3,3,18,18);dot(12,12,4);dot(12,12,1,true)}
            Glyph.Artist -> {dot(12,8,3.5);arc(4,14,16,180f,180f)}
            Glyph.Lyrics -> {box(4,4,16,16);lines(8 to 8,16 to 8);lines(8 to 12,16 to 12);lines(8 to 16,13 to 16)}
            Glyph.Expand -> {lines(4 to 9,4 to 4,9 to 4);lines(15 to 4,20 to 4,20 to 9);lines(20 to 15,20 to 20,15 to 20);lines(9 to 20,4 to 20,4 to 15)}
            Glyph.Trash -> {lines(7 to 7,8 to 20,16 to 20,17 to 7);lines(5 to 7,19 to 7);lines(10 to 7,10 to 4,14 to 4,14 to 7);lines(11 to 10,11 to 17);lines(14 to 10,14 to 17)}
            Glyph.Device -> {box(6,3,12,18);dot(12,17,1,true)}
            Glyph.Offline -> {lines(5 to 5,19 to 19);lines(5 to 12,9 to 9,15 to 9,19 to 12);lines(8 to 15,12 to 13,16 to 15);dot(12,18,1,true)}
            Glyph.Equalizer -> {
                lines(6 to 4, 6 to 20); dot(6, 15, 2.2, true)
                lines(12 to 4, 12 to 20); dot(12, 8, 2.2, true)
                lines(18 to 4, 18 to 20); dot(18, 13, 2.2, true)
            }
            Glyph.QrCode -> {
                box(3, 3, 7, 7); dot(6.5, 6.5, 1.3, true)
                box(14, 3, 7, 7); dot(17.5, 6.5, 1.3, true)
                box(3, 14, 7, 7); dot(6.5, 17.5, 1.3, true)
                dot(15, 15, 1.1, true); dot(19.5, 15, 1.1, true)
                dot(15, 19.5, 1.1, true); dot(19.5, 19.5, 1.1, true)
            }
            Glyph.Cloud -> {
                val cloud = Path().apply {
                    moveTo(6.5f * u, 18.5f * v)
                    lineTo(17.2f * u, 18.5f * v)
                    cubicTo(19.9f * u, 18.5f * v, 21.5f * u, 16.6f * v, 21.5f * u, 14.3f * v)
                    cubicTo(21.5f * u, 12.1f * v, 19.9f * u, 10.4f * v, 17.6f * u, 10.2f * v)
                    cubicTo(17.0f * u, 6.9f * v, 14.2f * u, 5.0f * v, 11.1f * u, 5.3f * v)
                    cubicTo(8.3f * u, 5.6f * v, 6.3f * u, 7.8f * v, 6.1f * u, 10.5f * v)
                    cubicTo(3.9f * u, 10.9f * v, 2.5f * u, 12.6f * v, 2.5f * u, 14.6f * v)
                    cubicTo(2.5f * u, 16.9f * v, 4.3f * u, 18.5f * v, 6.5f * u, 18.5f * v)
                    close()
                }
                drawPath(cloud, color, style = stroke)
            }
            Glyph.Language -> {
                dot(12, 12, 9)
                lines(3 to 12, 21 to 12)
                val leftArc = Path().apply {
                    moveTo(12f * u, 3f * v)
                    cubicTo(8.2f * u, 6.4f * v, 8.2f * u, 17.6f * v, 12f * u, 21f * v)
                }
                val rightArc = Path().apply {
                    moveTo(12f * u, 3f * v)
                    cubicTo(15.8f * u, 6.4f * v, 15.8f * u, 17.6f * v, 12f * u, 21f * v)
                }
                drawPath(leftArc, color, style = stroke)
                drawPath(rightArc, color, style = stroke)
            }
        }
    }
}
internal fun duration(ms: Long): String {
    val sec = ms.coerceAtLeast(0L) / 1000L
    val seconds = (sec % 60).toString().padStart(2, '0')
    val minutes = (sec / 60 % 60).toString()
    return if (sec >= 3600) (sec / 3600).toString() + ":" + minutes.padStart(2, '0') + ":" + seconds else minutes + ":" + seconds
}

