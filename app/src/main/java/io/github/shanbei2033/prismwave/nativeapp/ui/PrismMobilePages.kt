package io.github.shanbei2033.prismwave.nativeapp.ui

import android.os.Build
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.material3.ripple
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.BlurredEdgeTreatment
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.PointerType
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextAlign
import java.util.Locale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
internal fun PageTitle(title: String, subtitle: String? = null, back: (() -> Unit)? = null, end: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(start = if (back == null) 22.dp else 10.dp, end = 17.dp, top = 14.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        if (back != null) IconTap(Glyph.Back, tr("返回", "Back"), onClick = back)
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 31.sp, lineHeight = 35.sp, fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (!subtitle.isNullOrBlank()) Text(subtitle, fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 3.dp))
        }
        end()
    }
}
@Composable
internal fun SectionTitle(
    title: String,
    actionText: String? = null,
    action: (() -> Unit)? = null,
) {
    SectionTitleRow(
        title = title,
        end = if (actionText != null && action != null) {
            { TextButton(onClick = action) { Text(actionText, maxLines = 1) } }
        } else {
            null
        },
    )
}

@Composable
internal fun SectionTitle(
    title: String,
    trailing: @Composable RowScope.() -> Unit,
) {
    SectionTitleRow(title = title, end = trailing)
}

@Composable
private fun SectionTitleRow(
    title: String,
    end: (@Composable RowScope.() -> Unit)? = null,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .padding(start = 22.dp, end = 17.dp, top = 9.dp, bottom = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title,
            Modifier.weight(1f),
            fontSize = 20.sp,
            lineHeight = 24.sp,
            fontWeight = FontWeight.SemiBold,
        )
        if (end != null) end()
    }
}

@Composable
private fun ForYouRefreshButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val dark = LocalPrismDark.current
    val animationsEnabled = rememberSystemAnimationsEnabled()
    var spinTurns by remember { mutableIntStateOf(0) }
    val rotationDeg by animateFloatAsState(
        targetValue = spinTurns * 360f,
        animationSpec = if (animationsEnabled) {
            tween(durationMillis = 520, easing = FastOutSlowInEasing)
        } else {
            tween(durationMillis = 0)
        },
        label = "for_you_refresh_spin",
    )
    val tint = if (dark) Color.White else MaterialTheme.colorScheme.onBackground
    val label = tr("换一批", "Refresh")
    IconButton(
        onClick = {
            spinTurns += 1
            onClick()
        },
        modifier = modifier
            .size(48.dp)
            .testTag("prism_home_for_you_refresh_button")
            .semantics { contentDescription = label },
    ) {
        PrismGlyph(
            glyph = Glyph.Refresh,
            modifier = Modifier
                .size(20.dp)
                .graphicsLayer { rotationZ = rotationDeg },
            color = tint,
        )
    }
}

@Composable
internal fun PrismHome(state: PrismUiState, bottom: Dp, action: (PrismAction) -> Unit,
    navigate: (PrismPage) -> Unit, menu: (PrismTrackMenuRequest) -> Unit, onFeature: (String) -> Unit) {
    val trend = tr("Top 100 趋势", "Top 100 Trending")
    val today = (state.home.today ?: state.features.firstOrNull {
        it.id in setOf("daily-top-100", "trending", "top-playlist", "global-top100")
    })?.let { if (it.title == trend) it else it.copy(title = trend) }
    val recommended = state.home.recommended
    val daily = state.home.dailyAlbum
    val channels = state.home.channels
    val explore = state.home.explore
    val title = tr("首页", "Home")
    val forYou = tr("为你推荐", "For you")
    val album = tr("每日专辑", "Album of the day")
    val channelTitle = tr("频道", "Channels")
    val exploreTitle = tr("流派探索", "Explore genres")
    val recommendedOrder = remember(recommended) { recommended.take(7).playContextIds() }
    val listState = rememberLazyListState()
    val animationsEnabled = rememberSystemAnimationsEnabled()
    val showTopFade by remember(listState) {
        derivedStateOf {
            listState.firstVisibleItemIndex > 0 || listState.firstVisibleItemScrollOffset > 6
        }
    }
    val topFadeAlpha by animateFloatAsState(
        targetValue = if (showTopFade) 1f else 0f,
        animationSpec = tween(durationMillis = if (animationsEnabled) 180 else 0, easing = FastOutSlowInEasing),
        label = "home_top_feather_fade",
    )
    val bgColor = MaterialTheme.colorScheme.background
    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxSize(),
            state = listState,
            contentPadding = PaddingValues(top = 1.dp, bottom = bottom),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
        item("home-title") {
            PageTitle(title) {
                IconTap(
                    glyph = Glyph.Search,
                    label = tr("搜索", "Search"),
                    modifier = Modifier.testTag("prism_home_search_button"),
                ) { navigate(PrismPage.Search) }
            }
        }
        if (!state.onlineEnabled && today == null && channels.isEmpty() && explore.isEmpty() && daily == null) {
            item("offline-message") {
                val unavailable = state.home.message ?: tr("仍然可以播放曲库里的音乐。", "Your library is still available.")
                if(state.home.loading) {
                    Column(Modifier.fillMaxWidth().padding(24.dp),horizontalAlignment=Alignment.CenterHorizontally) {
                        CircularProgressIndicator(Modifier.size(24.dp),strokeWidth=2.dp)
                        Text(tr("正在检查网络…","Checking connection…"),Modifier.padding(top=10.dp),color=MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                } else {
                    InlineState(tr("网络不可用", "You’re offline"), unavailable,Glyph.Offline,tr("重试","Retry")) { action(PrismAction.RefreshHome) }
                    Row(Modifier.fillMaxWidth(),horizontalArrangement=Arrangement.Center) {
                        TextButton(onClick={navigate(PrismPage.Library)}) { Text(tr("打开曲库","Open library")) }
                    }
                }
            }
        } else {
            when {
                today != null -> item("today") {
                    Box(Modifier.padding(start = 20.dp, end = 20.dp, top = 4.dp, bottom = 2.dp)) {
                        TrendsHeroCard(
                            feature = today,
                            modifier = Modifier.fillMaxWidth().testTag("prism_trends_hero_card"),
                            onOpen = { onFeature(today.id) },
                            onPlay = if (today.tracks.any { it.isPlayable }) ({ action(PrismAction.PlayAll(today.tracks.filter { it.isPlayable })) }) else null,
                        )
                    }
                }
                state.home.loading -> item("hero-loading") {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .padding(start = 20.dp, end = 20.dp, top = 4.dp, bottom = 2.dp)
                            .height(PrismTrendsHeroMetrics.CardHeight)
                            .clip(RoundedCornerShape(PrismTrendsHeroMetrics.CardCornerRadius))
                            .background(MaterialTheme.colorScheme.surfaceVariant),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(Modifier.size(23.dp), strokeWidth = 2.dp)
                    }
                }
                else -> item("hero-retry") {
                    InlineState(tr("暂时未能加载", "Couldn’t load the feed"), state.home.message ?: tr("稍后再试试。", "Give it another try in a moment."),
                        Glyph.Refresh, tr("重试", "Retry")) { action(PrismAction.RefreshHome) }
                }
            }
            if (today!=null && !state.home.message.isNullOrBlank()) item("today-status") {
                Row(Modifier.fillMaxWidth().padding(start=22.dp,end=17.dp),verticalAlignment=Alignment.CenterVertically) {
                    Text(
                        PrismLocalization.localizeZh(state.home.message, LocalPrismLanguage.current),
                        Modifier.weight(1f),
                        color=MaterialTheme.colorScheme.onSurfaceVariant,
                        style=MaterialTheme.typography.labelMedium,
                    )
                    TextButton(onClick={action(PrismAction.RefreshHome)},enabled=!state.home.loading) { Text(tr("刷新","Refresh")) }
                }
            }
            if (state.onlineEnabled || recommended.isNotEmpty()) {
                item("recommended-label") {
                    SectionTitle(
                        title = forYou,
                        trailing = {
                            ForYouRefreshButton(
                                onClick = { action(PrismAction.RefreshRecommendations) },
                            )
                        },
                    )
                }
                if (recommended.isEmpty()) item("recommendation-empty") {
                    Text(if (state.home.loading) tr("正在寻找好歌…", "Finding music…")
                        else tr("暂未找到可播放的推荐，稍后可换一批。", "No playable picks yet. Try refreshing later."),
                        Modifier.padding(horizontal = 22.dp, vertical = 10.dp),
                        color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                } else items(recommended.take(7), key = { "recommended:" + it.id }, contentType = { "recommended_track" }) {
                    PrismTrackRow(it, state.current?.id == it.id, action, menu, order = recommendedOrder, resolving = state.resolvingTrackId == it.id)
                }
            }
            if (daily != null) {
                item("daily-label") { SectionTitle(album) }
                item("daily-card") {
                    Box(Modifier.padding(horizontal = 20.dp)) {
                        EditorialCard(daily, Modifier.fillMaxWidth().height(172.dp), variant = 2, label = album,
                            allowSyncDiskLookup = true,
                            onOpen = { onFeature(daily.id) },
                            onPlay = if (daily.tracks.any { it.isPlayable }) ({ action(PrismAction.PlayAll(daily.tracks.filter { it.isPlayable })) }) else null)
                    }
                }
            }
            if (channels.isNotEmpty()) {
                item("channel-label") { SectionTitle(channelTitle) }
                item("channel-rail") { FeatureRail(channels, onFeature) }
            }
            if (explore.isNotEmpty()) {
                item("explore-label") { SectionTitle(exploreTitle) }
                item("explore-rail") { FeatureRail(explore, onFeature) }
            }
        }
        item("radio-label") { SectionTitle(tr("电台", "Radio")) }
        item("hits-radio-card") {
            val dispatch by rememberUpdatedState(action)
            LaunchedEffect(state.onlineEnabled) { if (state.onlineEnabled) dispatch(PrismAction.RadioPreview) }
            HomeRadioCard(state.radio, action) { navigate(PrismPage.Radio) }
        }
        }
        if (topFadeAlpha > 0.01f) {
            Box(
                Modifier
                    .align(Alignment.TopCenter)
                    .fillMaxWidth()
                    .height(24.dp)
                    .graphicsLayer { alpha = topFadeAlpha }
                    .background(
                        Brush.verticalGradient(
                            0.0f to bgColor,
                            0.38f to bgColor.copy(alpha = 0.78f),
                            1.0f to Color.Transparent,
                        ),
                    ),
            )
        }
    }
}

@Composable
private fun FeatureRail(features: List<PrismFeature>, onFeature: (String) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val itemWidth = (maxWidth - 74.dp).coerceIn(200.dp, 310.dp)
        LazyRow(contentPadding = PaddingValues(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(features, key = { it.id }, contentType = { "feature_card" }) {
                EditorialCard(it, Modifier.width(itemWidth).height(146.dp), variant = it.id.hashCode(),
                    onOpen = { onFeature(it.id) })
            }
        }
    }
}

internal fun prismTrendsHeroFanUrls(feature: PrismFeature, maxCount: Int = 3): List<String> {
    val cap = maxCount.coerceIn(0, 4)
    if (cap == 0) return emptyList()
    fun cleanUrl(raw: String?): String? {
        val trimmed = raw?.trim()?.takeIf(String::isNotEmpty) ?: return null
        return if (isRemoteArtworkUri(trimmed)) normalizeRemoteCoverUrl(trimmed) else trimmed
    }
    val fromTracks = feature.tracks.asSequence()
        .mapNotNull { cleanUrl(it.artworkUri) }
        .distinct()
        .take(cap)
        .toList()
    if (fromTracks.size >= cap) return fromTracks
    val fallback = variedArtworkCandidates(
        primary = cleanUrl(feature.artworkUri),
        candidates = feature.tracks.mapNotNull { cleanUrl(it.artworkUri) },
        limit = cap,
    )
    return (fromTracks + fallback).distinct().take(cap)
}

internal fun prismTrendsHeroPreviewLines(feature: PrismFeature, maxCount: Int = 3): List<Pair<Int, String>> {
    val cap = maxCount.coerceIn(0, 5)
    if (cap == 0) return emptyList()
    return feature.tracks
        .asSequence()
        .filter { it.title.isNotBlank() }
        .take(cap)
        .mapIndexed { idx, track ->
            val cleanTitle = track.title.trim()
            val cleanArtist = track.artist.trim().takeIf { it.isNotEmpty() && !it.equals("unknown", ignoreCase = true) }
            val line = if (cleanArtist != null) "$cleanTitle - $cleanArtist" else cleanTitle
            (idx + 1) to line
        }
        .toList()
}

internal data class PrismTrendsCoverSpec(
    val trackIndex: Int,
    val size: Dp,
    val cornerRadius: Dp,
    val rotationDeg: Float,
    val offsetX: Dp,
    val offsetY: Dp,
    val alpha: Float,
    val shadowElevation: Dp,
    val borderWidth: Dp,
    val borderAlpha: Float,
)

internal object PrismTrendsHeroMetrics {
    val CardHeight: Dp = 204.dp
    val CardCornerRadius: Dp = 22.dp
    val CardBorderWidth: Dp = 0.75.dp
    const val CardBorderAlpha: Float = 0.18f
    val ShowcaseTopPadding: Dp = 18.dp
    val TitleStartPadding: Dp = 18.dp
    val TitleBottomPadding: Dp = 16.dp
    val PlayButtonSize: Dp = 46.dp
    val PlayButtonEndPadding: Dp = 14.dp
    val PlayButtonBottomPadding: Dp = 12.dp
    val VignetteColor: Color = Color(0xFF0D101B)
    val VignetteStops: List<Pair<Float, Float>> = listOf(
        0.00f to 0.10f,
        0.46f to 0.14f,
        0.72f to 0.44f,
        1.00f to 0.78f,
    )

    val LeftWing = PrismTrendsCoverSpec(
        trackIndex = 1,
        size = 84.dp,
        cornerRadius = 12.dp,
        rotationDeg = -8f,
        offsetX = (-66).dp,
        offsetY = 5.dp,
        alpha = 0.95f,
        shadowElevation = 7.dp,
        borderWidth = 0.75.dp,
        borderAlpha = 0.22f,
    )

    val RightWing = PrismTrendsCoverSpec(
        trackIndex = 2,
        size = 84.dp,
        cornerRadius = 12.dp,
        rotationDeg = 8f,
        offsetX = 66.dp,
        offsetY = 5.dp,
        alpha = 0.95f,
        shadowElevation = 7.dp,
        borderWidth = 0.75.dp,
        borderAlpha = 0.22f,
    )

    val CenterHero = PrismTrendsCoverSpec(
        trackIndex = 0,
        size = 104.dp,
        cornerRadius = 14.dp,
        rotationDeg = 0f,
        offsetX = 0.dp,
        offsetY = 0.dp,
        alpha = 1.0f,
        shadowElevation = 14.dp,
        borderWidth = 1.1.dp,
        borderAlpha = 0.45f,
    )
}

/**
 * Resolves the 3 symmetrical Plan A gallery cover slots `[centerHero (#1), leftWing (#2), rightWing (#3)]`.
 * Preserves 3 distinct track covers when available and degrades symmetrically when fewer covers exist.
 */
internal fun prismTrendsHeroGalleryUrls(feature: PrismFeature): List<String?> {
    val distinct = prismTrendsHeroFanUrls(feature, maxCount = 3)
    return listOf(
        distinct.getOrNull(0),
        distinct.getOrNull(1) ?: distinct.firstOrNull(),
        distinct.getOrNull(2) ?: distinct.getOrNull(1) ?: distinct.firstOrNull(),
    )
}

/**
 * Plan A Trends Hero Card (Symmetrical Centered 3-Cover Gallery):
 * Strictly clipped blurred ambient cover backdrop with top-to-bottom editorial vignette,
 * upper centered symmetrical 3D overlapping 3-album showcase, and clear lower editorial
 * footer with bottom-left "Top 100 趋势" title and bottom-right frosted translucent Play orb.
 */
@Composable
private fun TrendsHeroCard(
    feature: PrismFeature,
    modifier: Modifier,
    onOpen: () -> Unit,
    onPlay: (() -> Unit)? = null,
) {
    val shape = RoundedCornerShape(PrismTrendsHeroMetrics.CardCornerRadius)
    val fanUrls = remember(feature.artworkUri, feature.tracks) { prismTrendsHeroFanUrls(feature, maxCount = 3) }
    val galleryUrls = remember(feature.artworkUri, feature.tracks) { prismTrendsHeroGalleryUrls(feature) }
    val galleryTracks = remember(feature.tracks, galleryUrls) {
        val onlineTracks = feature.tracks.filterNot { it.isLocal }
        galleryUrls.mapIndexed { idx, slotUrl ->
            if (!slotUrl.isNullOrBlank()) {
                onlineTracks.firstOrNull { track ->
                    val raw = track.artworkUri?.trim()
                    !raw.isNullOrEmpty() && (raw == slotUrl || (isRemoteArtworkUri(raw) && normalizeRemoteCoverUrl(raw) == slotUrl))
                } ?: onlineTracks.getOrNull(idx) ?: onlineTracks.firstOrNull()
            } else {
                onlineTracks.getOrNull(idx) ?: onlineTracks.firstOrNull()
            }
        }
    }
    val leadCover = fanUrls.firstOrNull() ?: feature.artworkUri
    val palette by rememberPrismPalette(leadCover, feature.id)
    val glowColors = remember(palette) {
        val base = Color(0xFF1A1826)
        listOf(
            lerp(base, palette.left.color(), 0.64f),
            lerp(Color(0xFF151624), palette.right.color(), 0.58f),
            lerp(Color(0xFF121422), palette.lower.color(), 0.48f),
        )
    }
    val density = LocalDensity.current
    val titleShadow = remember(density) {
        Shadow(Color.Black.copy(alpha = 0.44f), Offset(0f, 2f), with(density) { 4.dp.toPx() })
    }
    val vignetteBrush = remember {
        Brush.verticalGradient(
            colorStops = PrismTrendsHeroMetrics.VignetteStops
                .map { (pos, alpha) -> pos to PrismTrendsHeroMetrics.VignetteColor.copy(alpha = alpha) }
                .toTypedArray(),
        )
    }
    val canBlurBackdrop = Build.VERSION.SDK_INT >= 31
    Box(
        modifier
            .height(PrismTrendsHeroMetrics.CardHeight)
            .clip(shape)
            .background(Brush.linearGradient(glowColors))
            .clickable(role = Role.Button, onClick = onOpen),
    ) {
        // Fallback luminous palette bloom (visible immediately while remote artwork decodes or on API < 31).
        val accentGlow = palette.right.color()
        val secondaryGlow = palette.left.color()
        Canvas(Modifier.matchParentSize()) {
            if (size.width <= 0f || size.height <= 0f) return@Canvas
            drawRect(
                Brush.radialGradient(
                    colors = listOf(accentGlow.copy(alpha = 0.46f), Color.Transparent),
                    center = Offset(size.width * 0.50f, size.height * 0.34f),
                    radius = size.maxDimension * 0.72f,
                ),
            )
            drawRect(
                Brush.radialGradient(
                    colors = listOf(secondaryGlow.copy(alpha = 0.30f), Color.Transparent),
                    center = Offset(size.width * 0.18f, size.height * 0.24f),
                    radius = size.maxDimension * 0.56f,
                ),
            )
        }
        // Blurred ambient cover glow strictly clipped inside the 22.dp rounded card bounds.
        val glowRemoteUrls = remember(fanUrls, leadCover) {
            (fanUrls.ifEmpty { listOfNotNull(leadCover) }).filter(::isRemoteArtworkUri)
        }
        val leadTrack = galleryTracks.firstOrNull()
        if (glowRemoteUrls.isNotEmpty() || leadTrack != null) {
            Box(
                Modifier
                    .matchParentSize()
                    .clip(shape)
                    .graphicsLayer {
                        alpha = if (canBlurBackdrop) 0.90f else 0.22f
                        scaleX = 1.38f
                        scaleY = 1.38f
                    }
                    .then(
                        if (canBlurBackdrop) {
                            Modifier.blur(22.dp, BlurredEdgeTreatment.Rectangle)
                        } else {
                            Modifier
                        },
                    ),
            ) {
                RemoteArtwork(
                    urls = glowRemoteUrls,
                    modifier = Modifier.matchParentSize(),
                    section = null,
                    allowSyncDiskLookup = false,
                    rescueTitle = leadTrack?.title,
                    rescueArtist = leadTrack?.artist,
                    rescueAlbum = leadTrack?.album,
                    rescueDurationMs = leadTrack?.durationMs ?: 0L,
                )
            }
        }
        // Smooth vertical top-to-bottom editorial vignette (0.10 -> 0.14 -> 0.44 -> 0.78 deep #0D101B).
        Box(Modifier.matchParentSize().background(vignetteBrush))

        // Upper ~65%: Centered symmetrical 3D overlapping 3-album showcase (generous top breathing space).
        Box(
            Modifier
                .align(Alignment.TopCenter)
                .fillMaxWidth()
                .padding(top = PrismTrendsHeroMetrics.ShowcaseTopPadding)
                .height(PrismTrendsHeroMetrics.CenterHero.size),
            contentAlignment = Alignment.Center,
        ) {
            TrendsShowcaseCoverTile(
                url = galleryUrls[PrismTrendsHeroMetrics.LeftWing.trackIndex],
                rescueTrack = galleryTracks.getOrNull(PrismTrendsHeroMetrics.LeftWing.trackIndex),
                variant = 1,
                spec = PrismTrendsHeroMetrics.LeftWing,
                allowSyncDiskLookup = false,
            )
            TrendsShowcaseCoverTile(
                url = galleryUrls[PrismTrendsHeroMetrics.RightWing.trackIndex],
                rescueTrack = galleryTracks.getOrNull(PrismTrendsHeroMetrics.RightWing.trackIndex),
                variant = 2,
                spec = PrismTrendsHeroMetrics.RightWing,
                allowSyncDiskLookup = false,
            )
            TrendsShowcaseCoverTile(
                url = galleryUrls[PrismTrendsHeroMetrics.CenterHero.trackIndex],
                rescueTrack = galleryTracks.getOrNull(PrismTrendsHeroMetrics.CenterHero.trackIndex),
                variant = 0,
                spec = PrismTrendsHeroMetrics.CenterHero,
                allowSyncDiskLookup = true,
            )
        }

        // Lower ~35%: Clear bottom-left editorial title (zero overlap with upper 3-cover gallery).
        Text(
            text = tr("Top 100 趋势", "Top 100 Trending"),
            color = Color.White,
            fontSize = 24.sp,
            lineHeight = 28.sp,
            fontWeight = FontWeight.Bold,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            style = TextStyle(shadow = titleShadow),
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(
                    start = PrismTrendsHeroMetrics.TitleStartPadding,
                    bottom = PrismTrendsHeroMetrics.TitleBottomPadding,
                    end = if (onPlay != null) 74.dp else PrismTrendsHeroMetrics.TitleStartPadding,
                ),
        )

        // Subtle outer perimeter specular rim drawn over backdrop so all four 22.dp corners gleam crisply.
        Box(
            Modifier
                .matchParentSize()
                .border(
                    width = PrismTrendsHeroMetrics.CardBorderWidth,
                    color = Color.White.copy(alpha = PrismTrendsHeroMetrics.CardBorderAlpha),
                    shape = shape,
                ),
        )

        // Lower ~35%: Frosted circular translucent Play button anchored cleanly at bottom-right.
        if (onPlay != null) {
            val playLabel = tr("播放全部", "Play all")
            Box(
                Modifier
                    .align(Alignment.BottomEnd)
                    .padding(
                        end = PrismTrendsHeroMetrics.PlayButtonEndPadding,
                        bottom = PrismTrendsHeroMetrics.PlayButtonBottomPadding,
                    )
                    .size(PrismTrendsHeroMetrics.PlayButtonSize)
                    .clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.18f))
                    .background(
                        Brush.verticalGradient(
                            listOf(
                                Color.White.copy(alpha = 0.24f),
                                Color.White.copy(alpha = 0.10f),
                            ),
                        ),
                    )
                    .border(
                        width = 0.9.dp,
                        brush = Brush.verticalGradient(
                            listOf(
                                Color.White.copy(alpha = 0.56f),
                                Color.White.copy(alpha = 0.22f),
                            ),
                        ),
                        shape = CircleShape,
                    )
                    .clickable(
                        role = Role.Button,
                        onClickLabel = playLabel,
                        onClick = onPlay,
                    )
                    .semantics { contentDescription = playLabel },
                contentAlignment = Alignment.Center,
            ) {
                PrismGlyph(
                    glyph = Glyph.Play,
                    modifier = Modifier.size(20.dp),
                    color = Color.White,
                )
            }
        }
    }
}

@Composable
private fun TrendsShowcaseCoverTile(
    url: String?,
    rescueTrack: PrismTrack?,
    variant: Int,
    spec: PrismTrendsCoverSpec,
    allowSyncDiskLookup: Boolean,
) {
    val tileShape = RoundedCornerShape(spec.cornerRadius)
    val density = LocalDensity.current
    val elevationPx = with(density) { spec.shadowElevation.toPx() }
    val onlineRescue = rescueTrack?.takeUnless { it.isLocal }
    Box(
        Modifier
            .offset(x = spec.offsetX, y = spec.offsetY)
            .size(spec.size)
            .graphicsLayer {
                rotationZ = spec.rotationDeg
                alpha = spec.alpha
                shadowElevation = elevationPx
                ambientShadowColor = Color.Black.copy(alpha = 0.72f)
                spotShadowColor = Color.Black.copy(alpha = 0.88f)
                shape = tileShape
                clip = true
            }
            .background(Color(0xFF161824)),
    ) {
        when {
            url == null && onlineRescue == null -> AbstractCover(Modifier.matchParentSize(), variant)
            url == null || isRemoteArtworkUri(url) -> RemoteArtwork(
                urls = listOfNotNull(url),
                modifier = Modifier.matchParentSize(),
                section = null,
                allowSyncDiskLookup = allowSyncDiskLookup,
                rescueTitle = onlineRescue?.title,
                rescueArtist = onlineRescue?.artist,
                rescueAlbum = onlineRescue?.album,
                rescueDurationMs = onlineRescue?.durationMs ?: 0L,
            ) {
                AbstractCover(Modifier.matchParentSize(), variant)
            }
            else -> PrismArtwork(url, Modifier.matchParentSize(), radius = spec.cornerRadius, variant = variant)
        }
        Box(
            Modifier
                .matchParentSize()
                .border(
                    width = spec.borderWidth,
                    color = Color.White.copy(alpha = spec.borderAlpha),
                    shape = tileShape,
                ),
        )
    }
}

@Composable
private fun EditorialCard(feature: PrismFeature, modifier: Modifier, variant: Int, label: String? = null,
    allowSyncDiskLookup: Boolean = false,
    onOpen: () -> Unit, onPlay: (() -> Unit)? = null) {
    val shape = RoundedCornerShape(18.dp)
    val candidates = remember(feature.artworkUri, feature.tracks) {
        variedArtworkCandidates(feature.artworkUri, feature.tracks.mapNotNull { it.artworkUri })
    }
    val leadOnline = remember(feature.tracks) { feature.tracks.firstOrNull { !it.isLocal } }
    Box(modifier.clip(shape).clickable(role = Role.Button, onClick = onOpen)) {
        PrismEditorialArtwork(
            id = feature.id,
            choices = candidates,
            modifier = Modifier.matchParentSize(),
            variant = variant,
            allowSyncDiskLookup = allowSyncDiskLookup,
            rescueTitle = leadOnline?.title,
            rescueArtist = leadOnline?.artist,
            rescueAlbum = leadOnline?.album,
            rescueDurationMs = leadOnline?.durationMs ?: 0L,
        )
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(listOf(
            Color.Transparent, Color.Transparent, Color(0xBB080B13), Color(0xF8060810)
        ))))
        Row(Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(start = 16.dp, end = 12.dp, top = 10.dp, bottom = 13.dp),
            verticalAlignment = Alignment.Bottom) {
            val currentLanguage = LocalPrismLanguage.current
            val displayTitle = remember(feature.title, currentLanguage) {
                PrismLocalization.localizeZh(feature.title, currentLanguage)
            }.ifBlank { tr("精选", "Featured") }
            val displaySubtitle = remember(feature.subtitle, currentLanguage) {
                PrismLocalization.localizeZh(feature.subtitle, currentLanguage)
            }
            Column(Modifier.weight(1f)) {
                if (!label.isNullOrBlank() && label != displayTitle) Text(label,
                    color = Color(0xFFE8E1F4), fontSize = 11.sp, fontWeight = FontWeight.Medium, maxLines = 1)
                Text(displayTitle, fontSize = 22.sp, lineHeight = 24.sp, color = Color.White,
                    fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (displaySubtitle.isNotBlank()) Text(displaySubtitle, fontSize = 12.sp, color = Color(0xFFDBD8E8), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (onPlay != null) {
                Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
                    Box(Modifier.size(41.dp).background(Color(0xDDF6F0FA), RoundedCornerShape(23.dp)))
                    IconTap(Glyph.Play, tr("播放全部", "Play all"), tint = Color(0xFF1C1626), onClick = onPlay)
                }
            }
        }
    }
}

internal data class PrismTrackMenuRequest(val track: PrismTrack,val orderedTrackIds: List<String> = emptyList())
internal fun List<PrismTrack>.playContextIds(): List<String> = filter { it.isPlayable }.map { it.id }
private fun PrismTrackMenuRequest.playAction(): PrismAction =
    if (track.id in orderedTrackIds) PrismAction.PlayFromContext(track.id,orderedTrackIds) else PrismAction.Play(track)

private val TrackRowShape = RoundedCornerShape(14.dp)

@Composable
internal fun PrismTrackRow(track: PrismTrack, selected: Boolean, action: (PrismAction) -> Unit, menu: (PrismTrackMenuRequest) -> Unit,
    order: List<String> = emptyList(), relatedCover: String? = null, showInformationBadge: Boolean = true, resolving: Boolean = false,
    showCloudBadge: Boolean = false) {
    val accent = MaterialTheme.colorScheme.primary
    val safeTitle=track.title.ifBlank { tr("未知曲目","Unknown track") }
    val menuLabel=tr("曲目操作","Track actions")
    val playLabel=if(track.isPlayable)tr("播放","Play") else tr("曲目信息","Track information")
    val request=PrismTrackMenuRequest(track,order)
    val openMenu={menu(request)}
    val detail = remember(track.title, track.artist, track.album) {
        val cleanArtist = track.artist.trim().takeIf { it.isNotEmpty() && !it.equals("unknown", true) }
        val cleanAlbum = track.album.trim().takeIf {
            it.isNotEmpty() && it != track.title && !it.equals("unknown", true) && it != cleanArtist
        }
        when {
            cleanArtist != null && cleanAlbum != null -> "$cleanArtist • $cleanAlbum"
            cleanArtist != null -> cleanArtist
            cleanAlbum != null -> cleanAlbum
            else -> ""
        }
    }
    Row(
        Modifier.fillMaxWidth().padding(horizontal=18.dp).heightIn(min=64.dp).clip(TrackRowShape)
            .background(if(selected)accent.copy(alpha=.11f)else Color.Transparent)
            .onPreviewKeyEvent { event ->
                val open=event.type==KeyEventType.KeyUp && (event.key==Key.Menu || (event.key==Key.F10 && event.isShiftPressed))
                if(open)openMenu()
                open
            }
            .combinedClickable(
                role=Role.Button,onClickLabel=playLabel,onLongClickLabel=menuLabel,
                onLongClick=openMenu,onClick={if(track.isPlayable)action(request.playAction())else openMenu()}
            ).semantics {
                contentDescription=safeTitle
                customActions=listOf(CustomAccessibilityAction(menuLabel){openMenu();true})
            }.padding(start=4.dp,end=8.dp,top=5.dp,bottom=5.dp),
        verticalAlignment=Alignment.CenterVertically
    ) {
        if (track.isLocal && track.artworkUri.isNullOrBlank() && !relatedCover.isNullOrBlank()) {
            PrismGeneratedCover(Modifier.size(48.dp).clip(RoundedCornerShape(10.dp)), track.id, relatedCover, subdued = true)
        } else {
            val onlineTrack = track.takeUnless { it.isLocal }
            PrismArtwork(
                uri = track.artworkUri,
                modifier = Modifier.size(48.dp),
                radius = 10.dp,
                variant = track.title.hashCode(),
                rescueTitle = onlineTrack?.title,
                rescueArtist = onlineTrack?.artist,
                rescueAlbum = onlineTrack?.album,
                rescueDurationMs = onlineTrack?.durationMs ?: 0L,
            )
        }
        Spacer(Modifier.width(13.dp))
        Column(Modifier.weight(1f),verticalArrangement=Arrangement.spacedBy(2.dp)) {
            Text(safeTitle,fontSize=15.sp,lineHeight=18.sp,fontWeight=FontWeight.SemiBold,maxLines=2,overflow=TextOverflow.Ellipsis,
                color=if(selected)accent else MaterialTheme.colorScheme.onSurface)
            if(detail.isNotBlank()) Text(detail,fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1,overflow=TextOverflow.Ellipsis)
            if(showInformationBadge && !track.isPlayable)Text(tr("仅曲目信息","Track information only"),style=MaterialTheme.typography.labelSmall,
                color=MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (showCloudBadge) {
            Spacer(Modifier.width(8.dp))
            PrismGlyph(
                glyph = Glyph.Cloud,
                modifier = Modifier.size(16.dp),
                color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.72f),
            )
        }
        if (resolving) {
            Spacer(Modifier.width(8.dp))
            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = accent)
        }
    }
}

@Composable
private fun PrismSearchField(query: String, onChange: (String) -> Unit, hint: String, onSearch: (() -> Unit)? = null) {
    val shape = RoundedCornerShape(10.dp)
    val focus = LocalFocusManager.current
    val fill = MaterialTheme.colorScheme.surfaceVariant
    val edge = MaterialTheme.colorScheme.outlineVariant
    val latestOnSearch by rememberUpdatedState(onSearch)
    OutlinedTextField(
        value = query, onValueChange = onChange, singleLine = true, placeholder = { Text(hint, maxLines = 1) },
        leadingIcon = {
            if (onSearch == null) PrismGlyph(Glyph.Search, Modifier.size(19.dp), MaterialTheme.colorScheme.onSurfaceVariant)
            else IconTap(Glyph.Search, tr("开始搜索", "Search")) {
                latestOnSearch?.invoke()
                focus.clearFocus()
            }
        },
        trailingIcon = if (query.isNotBlank()) ({ IconTap(Glyph.Close, tr("清空", "Clear")) { onChange("") } }) else null,
        shape = shape, modifier = Modifier.fillMaxWidth().padding(horizontal = 21.dp, vertical = 4.dp),
        colors = OutlinedTextFieldDefaults.colors(
            focusedContainerColor = fill, unfocusedContainerColor = fill, focusedBorderColor = MaterialTheme.colorScheme.primary,
            unfocusedBorderColor = edge),
        keyboardOptions = KeyboardOptions(imeAction = if (onSearch != null) ImeAction.Search else ImeAction.Done),
        keyboardActions = KeyboardActions(
            onSearch = {
                latestOnSearch?.invoke()
                focus.clearFocus()
            },
            onDone = { focus.clearFocus() },
        ),
    )
}

private fun PrismTrack.matches(query: String) = query.isBlank() ||
    title.contains(query, ignoreCase = true) || artist.contains(query, ignoreCase = true) || album.contains(query, ignoreCase = true)

internal enum class PrismLibraryFilter { All, Local, Online }

internal fun prismIsTrackSavedOnline(track: PrismTrack, savedOnlineIds: Set<String>): Boolean =
    !track.isLocal && (track.isSavedOnline || track.id in savedOnlineIds)

internal fun prismCanToggleSaveToLibrary(track: PrismTrack, radioActive: Boolean = false): Boolean =
    !track.isLocal && !radioActive && track.id.isNotBlank() && !track.id.startsWith("hits:", ignoreCase = true)

internal fun prismHasSavedOnlineTracks(library: List<PrismTrack>, savedOnlineIds: Set<String>): Boolean =
    library.any { prismIsTrackSavedOnline(it, savedOnlineIds) }

internal fun prismFilterLibraryTracks(
    library: List<PrismTrack>,
    filter: PrismLibraryFilter,
    query: String,
    savedOnlineIds: Set<String>,
): List<PrismTrack> {
    val trimmed = query.trim()
    return library.filter { track ->
        val matchesSource = when (filter) {
            PrismLibraryFilter.All -> true
            PrismLibraryFilter.Local -> track.isLocal
            PrismLibraryFilter.Online -> prismIsTrackSavedOnline(track, savedOnlineIds)
        }
        matchesSource && track.matches(trimmed)
    }
}

@Composable
private fun LibraryPlayAllButton(onPlay: () -> Unit) {
    Box(
        Modifier.size(48.dp).testTag("prism_library_play_all_button"),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(38.dp)
                .clip(CircleShape)
                .background(MaterialTheme.colorScheme.secondaryContainer),
        )
        IconTap(
            glyph = Glyph.Play,
            label = tr("全部播放", "Play all"),
            tint = MaterialTheme.colorScheme.onSecondaryContainer,
            size = 48.dp,
            onClick = onPlay,
        )
    }
}

@Composable
internal fun PrismLibrary(
    state: PrismUiState,
    bottom: Dp,
    action: (PrismAction) -> Unit,
    menu: (PrismTrackMenuRequest) -> Unit,
    onManage: () -> Unit,
    enrichThisViewport: Boolean = true,
    onSearchOnline: ((String) -> Unit)? = null,
) {
    var query by rememberSaveable { mutableStateOf("") }
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    var filter by rememberSaveable { mutableStateOf(PrismLibraryFilter.All) }
    val listState = rememberLazyListState()
    val hasSavedOnline = remember(state.library, state.savedOnlineIds) {
        prismHasSavedOnlineTracks(state.library, state.savedOnlineIds)
    }
    LaunchedEffect(hasSavedOnline) {
        if (!hasSavedOnline && filter != PrismLibraryFilter.All) filter = PrismLibraryFilter.All
    }
    val trimmed = query.trim()
    val matches = remember(state.library, filter, trimmed, state.savedOnlineIds) {
        prismFilterLibraryTracks(state.library, filter, trimmed, state.savedOnlineIds)
    }
    val playable = remember(matches) { matches.filter { it.isPlayable } }
    val order = remember(matches) { matches.playContextIds() }
    val localById = remember(matches) { matches.filter { it.isLocal }.map(PrismTrack::id).toHashSet() }
    val visibleIds by remember(listState, localById) {
        derivedStateOf {
            listState.layoutInfo.visibleItemsInfo.mapNotNull { info ->
                val rawKey = info.key as? String ?: return@mapNotNull null
                val trackId = rawKey.takeIf { it.startsWith("music:") }?.removePrefix("music:") ?: return@mapNotNull null
                trackId.takeIf { it in localById }
            }
        }
    }
    androidx.activity.compose.BackHandler(enabled = searchOpen) {
        searchOpen = false
        query = ""
    }
    val subtitleText = if (filter == PrismLibraryFilter.All && trimmed.isEmpty()) {
        tr("${state.library.size} 首歌曲", "${state.library.size} tracks")
    } else {
        tr("${matches.size} / ${state.library.size} 首歌曲", "${matches.size} of ${state.library.size} tracks")
    }
    LazyColumn(Modifier.fillMaxSize(), state = listState, contentPadding = PaddingValues(bottom = bottom), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        item("library-title") {
            PageTitle(tr("曲库", "Library"), subtitleText) {
                IconTap(
                    if (searchOpen) Glyph.Close else Glyph.Search,
                    if (searchOpen) tr("关闭曲库搜索", "Close library search") else tr("搜索曲库", "Search library"),
                    modifier = Modifier.testTag("prism_library_search_button"),
                ) {
                    if (searchOpen) query = ""
                    searchOpen = !searchOpen
                }
                if (playable.isNotEmpty()) LibraryPlayAllButton { action(PrismAction.PlayAll(playable)) }
            }
        }
        if (hasSavedOnline) item("library-filter") {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 2.dp)
                    .testTag("prism_library_filter_row"),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                listOf(
                    PrismLibraryFilter.All to tr("全部", "All"),
                    PrismLibraryFilter.Local to tr("本地", "Local"),
                    PrismLibraryFilter.Online to tr("在线", "Online"),
                ).forEach { (option, label) ->
                    FilterChip(
                        selected = filter == option,
                        onClick = { filter = option },
                        label = { Text(label, maxLines = 1) },
                    )
                }
            }
        }
        if (searchOpen) item("library-search") { PrismSearchField(query, { query = it }, tr("搜索曲库", "Search library")) }
        if (searchOpen && trimmed.isNotEmpty() && state.onlineEnabled && onSearchOnline != null) {
            item("library-search-online") {
                Row(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp, vertical = 4.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.72f))
                        .clickable(role = Role.Button) { onSearchOnline(trimmed) }
                        .testTag("prism_library_search_online_row")
                        .padding(horizontal = 14.dp, vertical = 11.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    PrismGlyph(Glyph.Search, Modifier.size(18.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                    Text(
                        tr("在全网在线搜索「$trimmed」", "Search online for \"$trimmed\""),
                        Modifier.weight(1f),
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.onSecondaryContainer,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    PrismGlyph(Glyph.Arrow, Modifier.size(16.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                }
            }
        }
        if (matches.isEmpty()) item("library-empty") {
            if (state.library.isEmpty()) InlineState(tr("曲库还是空的", "Your library is empty"),
                tr("你可以在设置的「本地曲库」导入音乐。", "Import music under Local Library in Settings."), Glyph.Music,
                tr("打开设置", "Open Settings"), onManage)
            else InlineState(tr("没有找到匹配歌曲", "No matching songs"), tr("换个歌名、艺人或专辑试试。", "Try a different title, artist or album."), Glyph.Search)
        }
        items(matches, key = { "music:" + it.id }, contentType = { "library_track" }) {
            PrismTrackRow(
                track = it,
                selected = state.current?.id == it.id,
                action = action,
                menu = menu,
                order = order,
                resolving = state.resolvingTrackId == it.id,
                showCloudBadge = prismIsTrackSavedOnline(it, state.savedOnlineIds),
            )
        }
    }
    if (enrichThisViewport) PrismVisibleEnrichment(visibleIds, action)
}

internal enum class PrismSearchScope { All, Local, Online }

internal fun prismSearchShouldClearSubmitted(newQuery: String, submitted: String): Boolean =
    newQuery.trim() != submitted

internal fun prismSearchShowsLocal(scope: PrismSearchScope): Boolean =
    scope != PrismSearchScope.Online

internal fun prismSearchShowsOnline(scope: PrismSearchScope): Boolean =
    scope != PrismSearchScope.Local

internal const val PRISM_SEARCH_AUTO_COLLAPSE_THRESHOLD = 3

internal fun prismSearchShouldAutoCollapseLocal(
    localCount: Int,
    showingOnline: Boolean,
    onlineCount: Int,
    isSearching: Boolean,
    scope: PrismSearchScope = PrismSearchScope.All,
): Boolean = scope == PrismSearchScope.All &&
    localCount >= PRISM_SEARCH_AUTO_COLLAPSE_THRESHOLD &&
    showingOnline &&
    (onlineCount > 0 || isSearching)

internal fun prismSearchIsLocalCollapsed(
    userLocalExpanded: Boolean?,
    localCount: Int,
    showingOnline: Boolean,
    onlineCount: Int,
    isSearching: Boolean,
    scope: PrismSearchScope = PrismSearchScope.All,
): Boolean {
    if (scope == PrismSearchScope.Local) return false
    val autoCollapse = prismSearchShouldAutoCollapseLocal(
        localCount = localCount,
        showingOnline = showingOnline,
        onlineCount = onlineCount,
        isSearching = isSearching,
        scope = scope,
    )
    return userLocalExpanded?.let { !it } ?: autoCollapse
}

internal fun prismSearchToggleUserLocalExpanded(currentlyCollapsed: Boolean): Boolean = currentlyCollapsed

internal fun prismSearchDeduplicateTracks(tracks: List<PrismTrack>): List<PrismTrack> =
    tracks.distinctBy(PrismTrack::id)

@Composable
internal fun PrismSearch(
    state: PrismUiState,
    bottom: Dp,
    action: (PrismAction) -> Unit,
    menu: (PrismTrackMenuRequest) -> Unit,
    back: () -> Unit,
    initialQuery: String = "",
    onInitialQueryConsumed: () -> Unit = {},
) {
    var query by rememberSaveable { mutableStateOf(initialQuery) }
    var submitted by rememberSaveable { mutableStateOf("") }
    var scope by rememberSaveable { mutableStateOf(PrismSearchScope.All) }
    val trimmedQuery = query.trim()
    var userLocalExpanded by rememberSaveable(trimmedQuery) { mutableStateOf<Boolean?>(null) }
    val listState = rememberLazyListState()
    val latestAction by rememberUpdatedState(action)
    val latestOnInitialQueryConsumed by rememberUpdatedState(onInitialQueryConsumed)

    val triggerOnlineSearch: () -> Unit = {
        val target = query.trim()
        if (target.isNotBlank() && state.onlineEnabled) {
            if (scope == PrismSearchScope.Local) scope = PrismSearchScope.All
            submitted = target
            latestAction(PrismAction.Search(target))
        }
    }

    LaunchedEffect(initialQuery) {
        val clean = initialQuery.trim()
        if (clean.isNotEmpty()) {
            query = clean
            if (state.onlineEnabled) {
                if (scope == PrismSearchScope.Local) scope = PrismSearchScope.All
                submitted = clean
                latestAction(PrismAction.Search(clean))
            } else {
                submitted = ""
            }
            latestOnInitialQueryConsumed()
        }
    }

    LaunchedEffect(trimmedQuery, state.onlineEnabled, scope) {
        if (trimmedQuery.isBlank() || !state.onlineEnabled || scope == PrismSearchScope.Local || submitted == trimmedQuery) {
            return@LaunchedEffect
        }
        kotlinx.coroutines.delay(450L)
        if (submitted != trimmedQuery) {
            submitted = trimmedQuery
            latestAction(PrismAction.Search(trimmedQuery))
        }
    }

    val local = remember(state.library, trimmedQuery) {
        if (trimmedQuery.isEmpty()) emptyList()
        else prismSearchDeduplicateTracks(state.library.filter { it.matches(trimmedQuery) })
    }
    val showingOnline = state.onlineEnabled &&
        prismSearchShowsOnline(scope) &&
        submitted.isNotBlank() &&
        submitted == trimmedQuery
    val online = remember(showingOnline, state.onlineSearch) {
        if (showingOnline) prismSearchDeduplicateTracks(state.onlineSearch) else emptyList()
    }
    val localOrder = remember(local) { local.playContextIds() }
    val onlineOrder = remember(online) { online.playContextIds() }
    val localCollapsed = prismSearchIsLocalCollapsed(
        userLocalExpanded = userLocalExpanded,
        localCount = local.size,
        showingOnline = showingOnline,
        onlineCount = online.size,
        isSearching = state.isSearching,
        scope = scope,
    )
    val hasOnlineInLibraryMatches = remember(local) { local.any { !it.isLocal } }
    PrismVisibleEnrichment(remember(local, localCollapsed, scope) {
        if (!prismSearchShowsLocal(scope) || localCollapsed) emptyList()
        else local.asSequence().filter { it.isLocal }.take(12).map(PrismTrack::id).toList()
    }, action)
    LazyColumn(
        Modifier.fillMaxSize(),
        state = listState,
        contentPadding = PaddingValues(bottom = bottom),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        item("search-title") { PageTitle(tr("搜索", "Search"), back = back) }
        item("search-field") {
            PrismSearchField(
                query = query,
                onChange = { next ->
                    query = next
                    if (prismSearchShouldClearSubmitted(next, submitted)) submitted = ""
                },
                hint = tr("歌曲、艺人或专辑", "Songs, artists, or albums"),
                onSearch = triggerOnlineSearch,
            )
        }
        item("search-scope") {
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 2.dp)
                    .testTag("prism_search_scope_row"),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(
                    Modifier
                        .weight(1f)
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    listOf(
                        PrismSearchScope.All to tr("全部", "All"),
                        PrismSearchScope.Local to tr("本地曲库", "Local"),
                        PrismSearchScope.Online to tr("在线歌曲", "Online"),
                    ).forEach { (option, label) ->
                        FilterChip(
                            selected = scope == option,
                            onClick = {
                                scope = option
                                if (option == PrismSearchScope.Local) {
                                    userLocalExpanded = null
                                } else if (option == PrismSearchScope.Online &&
                                    state.onlineEnabled &&
                                    trimmedQuery.isNotBlank() &&
                                    submitted != trimmedQuery
                                ) {
                                    triggerOnlineSearch()
                                }
                            },
                            label = { Text(label, maxLines = 1) },
                        )
                    }
                }
                if (state.onlineEnabled && trimmedQuery.isNotEmpty()) {
                    TextButton(
                        onClick = triggerOnlineSearch,
                        contentPadding = PaddingValues(horizontal = 8.dp, vertical = 4.dp),
                        modifier = Modifier.testTag("prism_search_online_button"),
                    ) {
                        Text(
                            tr("搜在线", "Search online"),
                            maxLines = 1,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }
        if (trimmedQuery.isEmpty()) {
            item("search-guide") {
                if (!state.onlineEnabled && scope == PrismSearchScope.Online) {
                    InlineState(
                        tr("当前离线", "Offline"),
                        tr("当前离线，仅显示本地歌曲", "Offline — showing local library only"),
                        Glyph.Offline,
                    )
                } else {
                    InlineState(
                        tr("从一首歌开始", "Find a song"),
                        tr("即时筛选本地曲库，输入或点击搜在线查找全网歌曲。", "Filter your library instantly or search online tracks."),
                        Glyph.Search,
                    )
                }
            }
        } else {
            if (prismSearchShowsLocal(scope) && local.isNotEmpty()) {
                item("search-local-label") {
                    val localTitle = if (hasOnlineInLibraryMatches) {
                        tr("曲库歌曲 (${local.size})", "In your library (${local.size})")
                    } else {
                        tr("本地歌曲 (${local.size})", "On this device (${local.size})")
                    }
                    if (scope == PrismSearchScope.All) {
                        SectionTitle(
                            title = localTitle,
                            actionText = if (localCollapsed) tr("展开 ▾", "Expand ▾") else tr("收起 ▴", "Collapse ▴"),
                            action = { userLocalExpanded = prismSearchToggleUserLocalExpanded(localCollapsed) },
                        )
                    } else {
                        SectionTitle(title = localTitle)
                    }
                }
                if (localCollapsed) {
                    item("search-local-collapsed") {
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 2.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.6f))
                                .clickable(role = Role.Button) { userLocalExpanded = true }
                                .padding(horizontal = 14.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                if (hasOnlineInLibraryMatches) tr("已收起 ${local.size} 首曲库匹配歌曲，轻触展开", "${local.size} library matches collapsed — tap to expand")
                                else tr("已收起 ${local.size} 首本地匹配歌曲，轻触展开", "${local.size} local matches collapsed — tap to expand"),
                                Modifier.weight(1f),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Text(
                                tr("展开 ▾", "Expand ▾"),
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.primary,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                } else {
                    items(local, key = { "local:" + it.id }, contentType = { "local_track" }) {
                        PrismTrackRow(
                            track = it,
                            selected = state.current?.id == it.id,
                            action = action,
                            menu = menu,
                            order = localOrder,
                            resolving = state.resolvingTrackId == it.id,
                            showCloudBadge = prismIsTrackSavedOnline(it, state.savedOnlineIds),
                        )
                    }
                }
            } else if (scope == PrismSearchScope.Local && local.isEmpty()) {
                item("search-empty-local-only") {
                    Column(
                        Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 14.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            tr("没有匹配的本地歌曲", "No local tracks found"),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        if (state.onlineEnabled) {
                            FilledTonalButton(onClick = triggerOnlineSearch) {
                                Text(tr("搜索「$trimmedQuery」", "Search \"$trimmedQuery\""), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }

            if (prismSearchShowsOnline(scope)) {
                if (!state.onlineEnabled) {
                    item("search-offline-hint") {
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 20.dp, vertical = 8.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.65f))
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            PrismGlyph(Glyph.Offline, Modifier.size(18.dp), MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(
                                tr("当前离线，仅显示本地歌曲", "Offline — showing local library only"),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                } else if (showingOnline) {
                    item("search-online-label") {
                        val onlineTitle = if (online.isNotEmpty()) {
                            tr("在线歌曲 (${online.size})", "Online music (${online.size})")
                        } else {
                            tr("在线歌曲", "Online music")
                        }
                        if (state.isSearching && online.isNotEmpty()) {
                            SectionTitle(
                                title = onlineTitle,
                                trailing = {
                                    CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                                },
                            )
                        } else {
                            SectionTitle(title = onlineTitle)
                        }
                    }
                    if (state.isSearching && online.isEmpty()) {
                        item("search-loading") {
                            Row(
                                Modifier.fillMaxWidth().padding(vertical = 22.dp, horizontal = 20.dp),
                                horizontalArrangement = Arrangement.Center,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                                Spacer(Modifier.width(10.dp))
                                Text(
                                    tr("正在搜索在线曲库…", "Searching online…"),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    } else if (online.isEmpty()) {
                        item("search-empty-online") {
                            Row(
                                Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    tr("没有找到在线歌曲", "No online tracks found"),
                                    Modifier.weight(1f),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                TextButton(onClick = triggerOnlineSearch) {
                                    Text(tr("重试", "Retry"), maxLines = 1)
                                }
                            }
                        }
                    } else {
                        items(online, key = { "online:" + it.id }, contentType = { "online_track" }) {
                            PrismTrackRow(
                                track = it,
                                selected = state.current?.id == it.id,
                                action = action,
                                menu = menu,
                                order = onlineOrder,
                                resolving = state.resolvingTrackId == it.id,
                            )
                        }
                    }
                } else {
                    item("search-online-cta") {
                        if (local.isEmpty() || scope == PrismSearchScope.Online) {
                            InlineState(
                                title = tr("搜索在线音乐", "Search online music"),
                                detail = tr("轻触下方按钮立即搜索在线可播曲目。", "Tap below to search and stream online tracks."),
                                glyph = Glyph.Search,
                                button = tr("搜索「$trimmedQuery」", "Search \"$trimmedQuery\""),
                                action = triggerOnlineSearch,
                            )
                        } else {
                            Row(
                                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp),
                                horizontalArrangement = Arrangement.Center,
                            ) {
                                FilledTonalButton(onClick = triggerOnlineSearch) {
                                    PrismGlyph(Glyph.Search, Modifier.size(16.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                                    Spacer(Modifier.width(6.dp))
                                    Text(
                                        tr("搜索「$trimmedQuery」", "Search \"$trimmedQuery\""),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PlayPill(onPlay: () -> Unit) {
    FilledTonalButton(onClick = onPlay, contentPadding = PaddingValues(horizontal = 13.dp, vertical = 4.dp)) {
        PrismGlyph(Glyph.Play, Modifier.size(15.dp), MaterialTheme.colorScheme.onSecondaryContainer)
        Spacer(Modifier.width(5.dp)); Text(tr("全部播放", "Play all"), fontSize = 12.sp, maxLines = 1)
    }
}

@Composable
internal fun InlineState(title: String, detail: String, glyph: Glyph, button: String? = null, action: (() -> Unit)? = null) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 38.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.size(59.dp).clip(RoundedCornerShape(19.dp)).background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
            PrismGlyph(glyph, Modifier.size(24.dp), MaterialTheme.colorScheme.primary)
        }
        Spacer(Modifier.height(14.dp))
        Text(title, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onBackground)
        if (detail.isNotBlank()) Text(detail, Modifier.padding(top = 6.dp), fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (button != null && action != null) {
            Spacer(Modifier.height(12.dp)); FilledTonalButton(onClick = action) { Text(button) }
        }
    }
}

@Composable
internal fun PrismTrackPage(title: String, tracks: List<PrismTrack>, bottom: Dp, action: (PrismAction) -> Unit,
    menu: (PrismTrackMenuRequest) -> Unit, back: () -> Unit, playlist: PrismPlaylist? = null, showInformationBadge: Boolean = true,
    currentTrackId: String? = null, resolvingTrackId: String? = null, enrichThisViewport: Boolean = true) {
    var options by remember { mutableStateOf(false) }
    var rename by remember { mutableStateOf(false) }
    var delete by remember { mutableStateOf(false) }
    var editCollage by rememberSaveable { mutableStateOf(false) }
    var trackOptionsTarget by remember { mutableStateOf<Pair<Int, PrismTrack>?>(null) }
    val playable = remember(tracks) { tracks.filter { it.isPlayable } }
    val order = remember(tracks) { tracks.playContextIds() }
    val relatedCover = remember(tracks) { tracks.firstNotNullOfOrNull { it.artworkUri?.takeIf(String::isNotBlank) } }
    val listState = rememberLazyListState()
    val byId = remember(tracks) { tracks.associateBy(PrismTrack::id) }
    val visibleLocalIds by remember(listState, byId) {
        derivedStateOf {
            listState.layoutInfo.visibleItemsInfo.mapNotNull { info ->
                val rawKey = info.key as? String ?: return@mapNotNull null
                val trackId = rawKey.substringAfter("track:", "")
                trackId.takeIf { it.isNotEmpty() && byId[it]?.isLocal == true }
            }
        }
    }
    if (enrichThisViewport) PrismVisibleEnrichment(visibleLocalIds, action)
    LazyColumn(Modifier.fillMaxSize(), state = listState, contentPadding = PaddingValues(bottom = bottom), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        item("track-page-title") {
            PageTitle(title, tr(tracks.size.toString()+" 首歌曲", tracks.size.toString()+" tracks"), back) {
                if (playlist != null && !playlist.isSystem) IconTap(Glyph.More, tr("歌单选项", "Playlist options")) { options = true }
            }
        }
        if (playable.isNotEmpty()) item("track-page-play-all") {
            Row(Modifier.padding(start = 22.dp, bottom = 10.dp)) { PlayPill { action(PrismAction.PlayAll(playable)) } }
        }
        if (tracks.isEmpty()) item("track-page-empty") {
            InlineState(tr("暂无曲目", "No tracks yet"), tr("这里还没有可显示的歌曲。", "There are no songs here yet."), Glyph.Music)
        }
        itemsIndexed(tracks, key = { _, track -> "track:" + track.id }, contentType = { _, _ -> "track_row" }) { index, track ->
            val selected = currentTrackId != null && track.id == currentTrackId
            val isResolving = resolvingTrackId != null && track.id == resolvingTrackId
            if (playlist == null || playlist.isSystem) PrismTrackRow(track, selected, action, menu, order, relatedCover, showInformationBadge, resolving = isResolving)
            else PrismTrackRow(track, selected, action, { trackOptionsTarget = index to track }, order, relatedCover, showInformationBadge, resolving = isResolving)
        }
    }
    trackOptionsTarget?.let { (index, track) ->
        if (playlist != null && !playlist.isSystem) {
            PrismSimpleSheet(tr("曲目选项","Track options"), { trackOptionsTarget = null }) {
                if (index > 0) OptionRow(Glyph.Prev,tr("上移一位","Move up")) { trackOptionsTarget = null; action(PrismAction.MovePlaylistTrack(playlist.id,index,index-1)) }
                if (index + 1 < tracks.size) OptionRow(Glyph.Next,tr("下移一位","Move down")) { trackOptionsTarget = null; action(PrismAction.MovePlaylistTrack(playlist.id,index,index+1)) }
                OptionRow(Glyph.Trash,tr("从歌单移除","Remove from playlist")) { trackOptionsTarget = null; action(PrismAction.RemoveFromPlaylist(playlist.id,track.id)) }
                OptionRow(Glyph.More,tr("更多选项","More options")) { trackOptionsTarget = null; menu(PrismTrackMenuRequest(track,order)) }
            }
        }
    }
    if (playlist != null && options) PrismSimpleSheet(tr("歌单选项","Playlist options"), { options=false }) {
        OptionRow(Glyph.Play,tr("播放全部","Play all"), enabled = playable.isNotEmpty()) { options=false; action(PrismAction.PlayAll(playable)) }
        OptionRow(Glyph.Album,tr("设置四宫格封面","Set four-cover collage"),enabled=canEditCollage(playlist)) { options=false; editCollage=true }
        OptionRow(Glyph.Lyrics,tr("重命名歌单","Rename playlist")) { options=false; rename=true }
        OptionRow(Glyph.Trash,tr("删除歌单","Delete playlist")) { options=false; delete=true }
    }
    if (playlist != null && editCollage) PlaylistCollageDialog(playlist,{editCollage=false}) { ids ->
        editCollage=false; action(PrismAction.SetPlaylistCollage(playlist.id,ids))
    }
    if (playlist != null && rename) NameDialog(tr("重命名歌单","Rename playlist"), playlist.title, { rename=false }) {
        rename=false; action(PrismAction.RenamePlaylist(playlist.id,it))
    }
    if (playlist != null && delete) ConfirmDialog(tr("删除此歌单？","Delete this playlist?"),
        tr("音乐文件不会被删除。","Your music files are not deleted."), {delete=false}) {
        delete=false;action(PrismAction.DeletePlaylist(playlist.id));back()
    }
}

internal const val FavoritePlaylistId="prismwave-builtin:favorites"

@Composable
internal fun builtInFavorites(state: PrismUiState): PrismPlaylist {
    val favTitle = tr("我最爱的", "My Favorites")
    return remember(state.library, favTitle) {
        val tracks = state.library.filter { it.isFavorite }.distinctBy { it.id }
        val cover = tracks.firstNotNullOfOrNull { it.artworkUri?.takeIf(String::isNotBlank) }
        PrismPlaylist(FavoritePlaylistId, favTitle, tracks.size, cover, tracks, isSystem = true)
    }
}

@Composable
internal fun PrismPlaylists(state: PrismUiState, favorite: PrismPlaylist, bottom: Dp, action: (PrismAction) -> Unit, onSelect: (String) -> Unit) {
    var create by remember { mutableStateOf(false) }
    var contextId by rememberSaveable { mutableStateOf<String?>(null) }
    var renameId by rememberSaveable { mutableStateOf<String?>(null) }
    var deleteId by rememberSaveable { mutableStateOf<String?>(null) }
    var collageTarget by rememberSaveable { mutableStateOf<String?>(null) }
    val collections=remember(state.playlists,favorite) {
        listOf(favorite)+state.playlists.filterNot{it.id==FavoritePlaylistId || it.isSystem}
    }
    LazyVerticalGrid(
        columns=GridCells.Adaptive(148.dp),modifier=Modifier.fillMaxSize(),
        contentPadding=PaddingValues(start=19.dp,end=19.dp,bottom=bottom),verticalArrangement=Arrangement.spacedBy(16.dp),
        horizontalArrangement=Arrangement.spacedBy(13.dp)
    ) {
        item(key="playlist-title",span={GridItemSpan(maxLineSpan)}) {
            Row(Modifier.fillMaxWidth().padding(top=16.dp),verticalAlignment=Alignment.CenterVertically) {
                Text(tr("歌单","Playlists"),Modifier.weight(1f),fontSize=31.sp,fontWeight=FontWeight.Bold)
                IconTap(Glyph.Add,tr("新建歌单","New playlist")){create=true}
            }
        }
        gridItems(collections, key = { it.id }, contentType = { "playlist_card" }) { playlist ->
            PlaylistCard(playlist,onOpen={onSelect(playlist.id)},onLongClick={contextId=playlist.id})
        }
    }
    collections.firstOrNull { it.id == contextId }?.let { item -> PrismSimpleSheet(tr("歌单选项","Playlist options"),{contextId=null}) {
        OptionRow(Glyph.Play,tr("播放全部","Play all"),enabled=item.tracks.any{it.isPlayable}) {contextId=null;action(PrismAction.PlayAll(item.tracks.filter{it.isPlayable}))}
        if(!item.isSystem) {
            OptionRow(Glyph.Album,tr("设置四宫格封面","Set four-cover collage"),enabled=canEditCollage(item)) {contextId=null;collageTarget=item.id}
            OptionRow(Glyph.Lyrics,tr("重命名歌单","Rename playlist")) {contextId=null;renameId=item.id}
            OptionRow(Glyph.Trash,tr("删除歌单","Delete playlist")) {contextId=null;deleteId=item.id}
        }
    } }
    collections.firstOrNull{it.id==collageTarget && !it.isSystem}?.let { item ->
        PlaylistCollageDialog(item,{collageTarget=null}) { ids ->
            collageTarget=null; action(PrismAction.SetPlaylistCollage(item.id,ids))
        }
    }
    collections.firstOrNull { it.id == renameId && !it.isSystem }?.let { item -> NameDialog(tr("重命名歌单","Rename playlist"),item.title,{renameId=null}) {renameId=null;action(PrismAction.RenamePlaylist(item.id,it))} }
    collections.firstOrNull { it.id == deleteId && !it.isSystem }?.let { item -> ConfirmDialog(tr("删除此歌单？","Delete this playlist?"),tr("音乐文件不会被删除。","Your music files are not deleted."),{deleteId=null}) {deleteId=null;action(PrismAction.DeletePlaylist(item.id))} }
    if (create) NameDialog(tr("新建歌单","New playlist"),"",{create=false}) {create=false;action(PrismAction.CreatePlaylist(it))}
}

private fun canEditCollage(playlist: PrismPlaylist): Boolean = !playlist.isSystem &&
    (playlist.collageTrackIds.isNotEmpty() ||
        playlist.tracks.mapNotNull { it.artworkUri?.takeIf(String::isNotBlank) }.distinct().size >= 4)

@Composable
private fun PlaylistCollageDialog(playlist: PrismPlaylist,dismiss:()->Unit,save:(List<String>)->Unit) {
    val candidates = remember(playlist.tracks) {
        playlist.tracks.filter { !it.artworkUri.isNullOrBlank() }.distinctBy { it.id }
    }
    var picks by rememberSaveable(playlist.id,playlist.collageTrackIds) {
        mutableStateOf(playlist.collageTrackIds.filter { id -> candidates.any { it.id==id } }.distinct().take(4))
    }
    val ready = picks.size==4 && picks.mapNotNull { id -> candidates.find { it.id==id }?.artworkUri }.distinct().size==4

    PrismSimpleSheet(tr("四宫格封面","Four-cover collage"), dismiss) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp)) {
            Text(tr("依次选择 4 张不同的专辑封面。","Choose four distinct album covers in the order you want them."),
                style=MaterialTheme.typography.bodySmall)
            Text(tr("已选 "+picks.size+"/4",picks.size.toString()+" of 4 selected"),
                modifier=Modifier.padding(top=6.dp,bottom=6.dp),style=MaterialTheme.typography.labelLarge)
            LazyColumn(Modifier.fillMaxWidth().heightIn(max=292.dp)) {
                items(candidates,key={ it.id }) { track ->
                    val number=picks.indexOf(track.id)
                    val available = number>=0 || (picks.size<4 && picks.none { id ->
                        candidates.find { it.id==id }?.artworkUri==track.artworkUri
                    })
                    Row(Modifier.fillMaxWidth().heightIn(min=52.dp)
                        .clip(RoundedCornerShape(8.dp)).toggleable(value=number>=0,enabled=available,role=Role.Checkbox,
                            onValueChange={ included -> picks=if(included)picks+track.id else picks.filterNot{it==track.id} }),
                        verticalAlignment=Alignment.CenterVertically) {
                        PrismArtwork(track.artworkUri,Modifier.size(35.dp),radius=5.dp)
                        Column(Modifier.weight(1f).padding(horizontal=9.dp)) {
                            Text(track.title,maxLines=1,overflow=TextOverflow.Ellipsis)
                            if(track.artist.isNotBlank()) Text(track.artist,maxLines=1,overflow=TextOverflow.Ellipsis,
                                style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if(number>=0)Text((number+1).toString(),Modifier.padding(horizontal=5.dp),color=MaterialTheme.colorScheme.primary)
                        Checkbox(checked=number>=0,onCheckedChange=null,enabled=available)
                    }
                }
            }
            if(playlist.collageTrackIds.isNotEmpty()) {
                TextButton(onClick={ save(emptyList()) }) { Text(tr("恢复默认封面","Use default cover")) }
            }
        }
        PanelActions(tr("保存", "Save"), dismiss, ready) { save(picks) }
    }
}

@Composable
private fun PlaylistCard(playlist: PrismPlaylist,onOpen: ()->Unit,onLongClick: ()->Unit) {
    val haptics=LocalHapticFeedback.current
    val animationsEnabled = rememberSystemAnimationsEnabled()
    val interactions=remember { MutableInteractionSource() }
    val pressed by interactions.collectIsPressedAsState()
    val scale by animateFloatAsState(if(pressed && animationsEnabled)1.035f else 1f,spring(),label="playlist cover spring")
    var finger by remember { mutableStateOf(Offset.Zero) }
    val tiltX by animateFloatAsState(if(pressed && animationsEnabled)-finger.y*5f else 0f,spring(),label="playlist cover tilt x")
    val tiltY by animateFloatAsState(if(pressed && animationsEnabled)finger.x*5f else 0f,spring(),label="playlist cover tilt y")
    val holdLabel=tr("歌单选项","Playlist options")
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
        .combinedClickable(interactionSource=interactions,indication=ripple(),role=Role.Button,
            onLongClickLabel=holdLabel,hapticFeedbackEnabled=false,
            onLongClick={haptics.performHapticFeedback(HapticFeedbackType.LongPress);onLongClick()},onClick=onOpen)
        .padding(bottom=5.dp)) {
        PlaylistArt(playlist,Modifier.fillMaxWidth().aspectRatio(1f).pointerInput(playlist.id, animationsEnabled) {
            if (!animationsEnabled) return@pointerInput
            val slop = viewConfiguration.touchSlop
            awaitEachGesture {
                val contact=awaitFirstDown(requireUnconsumed=false,pass=PointerEventPass.Initial)
                if(contact.type==PointerType.Touch) {
                    val startPos = contact.position
                    try {
                        do {
                            val change=awaitPointerEvent(pass=PointerEventPass.Final).changes.firstOrNull{it.id==contact.id}?:break
                            if(change.isConsumed||!change.pressed||(change.position - startPos).getDistance() > slop) break
                            if(size.width>0 && size.height>0) {
                                val nextFinger = Offset(
                                    (change.position.x/size.width*2f-1).coerceIn(-1f,1f),
                                    (change.position.y/size.height*2f-1).coerceIn(-1f,1f),
                                )
                                if (finger != nextFinger) finger = nextFinger
                            }
                        }while(true)
                    }finally{ if (finger != Offset.Zero) finger = Offset.Zero }
                }
            }
        }.graphicsLayer { scaleX=scale;scaleY=scale;rotationX=tiltX;rotationY=tiltY;cameraDistance=13f*density },18.dp)
        Text(playlist.title,Modifier.padding(start=2.dp,top=8.dp),fontSize=16.sp,fontWeight=FontWeight.SemiBold,maxLines=2,overflow=TextOverflow.Ellipsis)
        val count=tr(playlist.trackCount.toString()+" 首歌曲",playlist.trackCount.toString()+" tracks")
        Text(if(playlist.isSystem)tr("内置收藏 · ","Built-in favorites · ")+count else count,
            Modifier.padding(start=2.dp,top=3.dp),fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1,overflow=TextOverflow.Ellipsis)
    }
}

@Composable
private fun PlaylistArt(playlist: PrismPlaylist,modifier: Modifier,radius: Dp) {
    val source = remember(playlist.tracks) {
        playlist.tracks.firstNotNullOfOrNull { it.artworkUri?.takeIf(String::isNotBlank) }
    }
    val choices = remember(playlist.tracks, playlist.collageTrackIds) {
        playlist.collageTrackIds.takeIf { it.size == 4 && it.distinct().size == 4 }
            ?.map { id -> playlist.tracks.firstOrNull { it.id == id } }
            ?.takeIf { it.all { row -> row != null } }
    }
    if(choices==null) {
        Box(modifier.clip(RoundedCornerShape(radius)),contentAlignment=Alignment.Center) {
            PrismGeneratedCover(Modifier.matchParentSize(), playlist.id, source, subdued=playlist.isSystem && source==null)
            if(playlist.isSystem) PrismGlyph(Glyph.HeartFill,Modifier.size(46.dp),Color(0xFFF1F1FA))
        }
    } else Column(modifier.clip(RoundedCornerShape(radius)).background(MaterialTheme.colorScheme.surface),verticalArrangement=Arrangement.spacedBy(2.dp)) {
        repeat(2){ row ->
            Row(Modifier.fillMaxWidth().weight(1f),horizontalArrangement=Arrangement.spacedBy(2.dp)) {
                repeat(2){ col ->
                    val n=row*2+col
                    val cell=Modifier.fillMaxHeight().weight(1f)
                    val uri=choices[n]?.artworkUri
                    if(uri.isNullOrBlank())PrismGeneratedCover(cell,playlist.id+":"+n,source,subdued=true)
                    else PrismArtwork(uri,cell, radius=2.dp)
                }
            }
        }
    }
}

@Composable
internal fun PrismAlbums(state: PrismUiState, bottom: Dp, action: (PrismAction) -> Unit,
    menu: (PrismTrackMenuRequest) -> Unit, back: () -> Unit, enrichThisViewport: Boolean = true) {
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    val albums = remember(state.library) { albumsForLibrary(state.library) }
    val grid = rememberLazyGridState()
    val visibleKeys by remember(grid) {
        derivedStateOf { grid.layoutInfo.visibleItemsInfo.mapNotNull { (it.key as? String)?.takeIf { key -> key.startsWith("album:") }?.removePrefix("album:") } }
    }
    val active = albums.firstOrNull { it.key == selected }
    val animationsEnabled = rememberSystemAnimationsEnabled()
    val visibleTracks = remember(albums, visibleKeys, active) {
        if (active != null) emptyList() else {
            val wanted = visibleKeys.toSet()
            albums.asSequence().filter { it.key in wanted && it.artwork == null }.flatMap { it.tracks.take(2).asSequence() }.take(12).map { it.id }.toList()
        }
    }
    if (enrichThisViewport && active == null) PrismVisibleEnrichment(visibleTracks, action)
    androidx.activity.compose.BackHandler(enabled=active!=null) { selected=null }
    androidx.compose.animation.AnimatedContent(
        active?.key, modifier = Modifier.fillMaxSize(),
        transitionSpec = {
            val duration = if (animationsEnabled) 175 else 0
            androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(duration)) togetherWith
                androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(duration / 2))
        }, label = "album detail",
    ) { route ->
        val album = albums.firstOrNull { it.key == route }
        if (album != null) {
            PrismTrackPage(album.title,album.tracks,bottom,action,menu,{selected=null},showInformationBadge=false,
                currentTrackId=state.current?.id,enrichThisViewport=enrichThisViewport)
        } else LazyVerticalGrid(
            columns = GridCells.Adaptive(142.dp), state = grid, modifier = Modifier.fillMaxSize().testTag("prism_album_grid"),
            contentPadding = PaddingValues(start=20.dp,end=20.dp,bottom=bottom),
            horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            item("albums-title",span={GridItemSpan(maxLineSpan)}) { PageTitle(tr("专辑","Albums"),back=back) }
            if (albums.isEmpty()) item("albums-empty",span={GridItemSpan(maxLineSpan)}) {
                InlineState(tr("还没有专辑","No albums yet"),tr("导入带专辑信息的歌曲后会显示在这里。","Albums appear after importing songs with album information."),Glyph.Album)
            }
            gridItems(albums, key = { "album:" + it.key }, contentType = { "album_card" }) { entry ->
                Column(Modifier.clip(RoundedCornerShape(16.dp)).clickable(role=Role.Button){selected=entry.key}) {
                    PrismArtwork(entry.artwork,Modifier.fillMaxWidth().aspectRatio(1f),radius=16.dp,variant=entry.key.hashCode())
                    Text(entry.title,Modifier.padding(start=3.dp,top=8.dp),fontWeight=FontWeight.SemiBold,maxLines=2,overflow=TextOverflow.Ellipsis)
                    if(entry.artist.isNotBlank()) Text(entry.artist,Modifier.padding(start=3.dp, top=2.dp),
                        style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant,maxLines=1,overflow=TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@Composable
internal fun PrismMore(bottom: Dp, nav: (PrismPage) -> Unit) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottom), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        item("more-title") { PageTitle(tr("更多","More")) }
        item("more-settings") { OptionRow(Glyph.Settings,tr("设置","Settings"),subtitle=tr("外观、本地曲库、音频与诊断","Appearance, local library, audio, and diagnostics")) {nav(PrismPage.Settings)} }
        item("more-albums") { OptionRow(Glyph.Album,tr("专辑","Albums")) {nav(PrismPage.Albums)} }
        item("more-radio") { OptionRow(Glyph.Radio,tr("电台","Radio")) {nav(PrismPage.Radio)} }
    }
}

@Composable
internal fun PrismSettings(
    state: PrismUiState,
    bottom: Dp,
    action: (PrismAction) -> Unit,
    back: () -> Unit,
    onOpenSources: () -> Unit,
    onOpenEqualizer: () -> Unit = {},
    onOpenLyricsSettings: () -> Unit = {},
    glassRenderer: PrismGlassRenderer,
) {
    val formattedLimit = remember(state.cacheLimitGb) {
        val rounded = kotlin.math.round(state.cacheLimitGb * 10.0) / 10.0
        if (rounded % 1.0 == 0.0) rounded.toLong().toString()
        else java.lang.String.format(java.util.Locale.US, "%.1f", rounded)
    }
    var entry by rememberSaveable(formattedLimit) { mutableStateOf(formattedLimit) }
    var clear by remember { mutableStateOf(false) }
    var showNetEaseLogin by rememberSaveable { mutableStateOf(false) }
    var showLanguageSheet by rememberSaveable { mutableStateOf(false) }
    val currentLanguage = LocalPrismLanguage.current
    val isChinese = LocalPrismChinese.current
    val number = entry.trim().map { ch -> when(ch){in '０'..'９'->'0'+(ch-'０');'．',',','，'->'.';else->ch} }.joinToString("").toDoubleOrNull()
    val valid = number != null && number.isFinite() && number in 0.5..1024.0
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottom), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        item("settings-title") { PageTitle(tr("设置","Settings"), back=back) }
        item("settings-theme-title") { SectionTitle(tr("外观","Appearance")) }
        item("settings-theme") {
            Row(Modifier.padding(horizontal=20.dp), horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                PrismThemeMode.entries.forEach { mode ->
                    val label = when(mode) { PrismThemeMode.Dark->tr("深色","Dark");PrismThemeMode.Light->tr("浅色","Light");PrismThemeMode.System->tr("跟随系统","System") }
                    FilterChip(selected=state.themeMode==mode,onClick={action(PrismAction.SetTheme(mode))},label={Text(label)})
                }
            }
        }
        item("settings-language") {
            OptionRow(
                icon = Glyph.Language,
                title = tr("语言", "語言", "Language"),
                subtitle = prismLanguageOptionLabel(state.appLanguage, currentLanguage),
                modifier = Modifier.testTag("prism_language_selector"),
            ) {
                showLanguageSheet = true
            }
        }
        item("settings-liquid-glass") {
            val toggleLabel = tr("液态玻璃", "Liquid glass")
            val description = when (glassRenderer) {
                PrismGlassRenderer.Off -> tr("已关闭 · 使用普通底栏", "Off · Plain bars")
                PrismGlassRenderer.CompatibilityVersion -> tr("兼容样式 · 当前系统不支持实时折射", "Compatibility · This Android version does not support refraction")
                PrismGlassRenderer.CompatibilitySoftware -> tr("兼容样式 · 当前窗口未启用硬件绘图", "Compatibility · Hardware drawing is unavailable")
                PrismGlassRenderer.CompatibilityReducedMotion -> tr("兼容样式 · 系统已减少动态效果", "Compatibility · System animations are reduced")
                PrismGlassRenderer.Refracting -> tr("已启用 · 硬件背景模糊与折射", "Enabled · Hardware backdrop blur and refraction")
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 22.dp, vertical = 3.dp)
                .testTag("prism_liquid_glass_setting")
                .toggleable(value = state.liquidGlass, role = Role.Switch,
                    onValueChange = { action(PrismAction.SetLiquidGlass(it)) })
                .padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(toggleLabel, fontWeight = FontWeight.SemiBold)
                    Text(description, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        style = MaterialTheme.typography.bodySmall)
                }
                Switch(checked = state.liquidGlass, onCheckedChange = null)
            }
        }
        item("settings-netease-title") { SectionTitle(tr("网易云音乐账号", "NetEase Cloud Music")) }
        item("settings-netease-card") {
            NetEaseAccountSettingsCard(
                account = state.netEaseAccount,
                action = action,
                onOpenLogin = { showNetEaseLogin = true },
            )
        }
        item("settings-library-title") { SectionTitle(tr("本地曲库","Local library")) }
        item("settings-manage") { OptionRow(Glyph.Folder,tr("管理音乐来源","Manage music sources")) { action(PrismAction.ManageSources) } }
        item("settings-add-folder") { OptionRow(Glyph.Add,tr("添加文件夹","Add folder"),enabled=!state.isImporting) { action(PrismAction.ImportFolder) } }
        item("settings-import") { OptionRow(Glyph.Download,tr("导入音乐文件","Import music files"),enabled=!state.isImporting) { action(PrismAction.ImportFiles) } }
        item("settings-rescan") { OptionRow(Glyph.Refresh,tr("重新扫描","Rescan"),enabled=!state.isImporting) { action(PrismAction.Rescan) } }
        if (state.isImporting) item("settings-import-progress"){LinearProgressIndicator(Modifier.fillMaxWidth().padding(horizontal=22.dp))}
        item("settings-eq-title") { SectionTitle(tr("EQ", "EQ")) }
        item("settings-equalizer-entry") {
            OptionRow(
                Glyph.Equalizer,
                tr("10段EQ", "10-Band EQ"),
                subtitle = PrismLocalization.localizeZh(
                    prismEqualizerSummarySubtitle(state.equalizer, isChinese),
                    currentLanguage,
                ),
            ) { onOpenEqualizer() }
        }
        item("settings-audio-output-title") { SectionTitle(tr("音频输出", "Audio output")) }
        if (state.outputs.isEmpty()) item("settings-output-default") {OptionRow(Glyph.Device,tr("系统默认","System default"),enabled=false){}}
        else items(state.outputs,key={it.id}){ output ->
            val outputLabel = when {
                output.id == "system" || output.label == "系统声音设置" || output.label == "系統聲音設定" || output.label == "System sound settings" ->
                    tr("系统声音设置", "System sound settings")
                output.label == "手机扬声器" || output.label == "手機揚聲器" || output.label == "Phone speaker" ->
                    tr("手机扬声器", "Phone speaker")
                output.label == "有线耳机" || output.label == "有線耳機" || output.label == "Wired headphones" ->
                    tr("有线耳机", "Wired headphones")
                output.label == "USB 音频" || output.label == "USB 音訊" || output.label == "USB audio" ->
                    tr("USB 音频", "USB audio")
                output.label == "蓝牙音频" || output.label == "藍牙音訊" || output.label == "Bluetooth audio" ->
                    tr("蓝牙音频", "Bluetooth audio")
                else -> PrismLocalization.localizeZh(output.label, currentLanguage)
            }
            OptionRow(Glyph.Device, outputLabel,
                subtitle = if (output.id == "system") tr("由 Android 管理媒体输出", "Android manages media output")
                    else tr("已连接", "Connected"), enabled = output.id == "system") {
                action(PrismAction.SetOutput(output.id))
            }
        }
        item("settings-lyrics-title") { SectionTitle(tr("歌词", "Lyrics")) }
        item("settings-lyrics-entry") {
            val lyricSizeSp = rememberLyricSizeSp()
            OptionRow(
                Glyph.Lyrics,
                tr("歌词来源与显示", "Lyrics Sources & Display"),
                subtitle = PrismLocalization.localizeZh(
                    prismLyricsSettingsSummarySubtitle(state, lyricSizeSp, isChinese),
                    currentLanguage,
                ),
            ) { onOpenLyricsSettings() }
        }
        item("settings-online-sources-title") { SectionTitle(tr("在线播放与音源", "Online playback")) }
        item("settings-online-sources-entry") {
            val enabledCount = state.musicSources.count { it.enabled }
            val totalCount = state.musicSources.size
            val qualityLabel = when (state.onlineQuality.lowercase(Locale.ROOT)) {
                "flac" -> "FLAC"
                "128k" -> "128k"
                else -> "320k"
            }
            OptionRow(
                Glyph.Radio,
                tr("在线音源管理", "Online music sources"),
                subtitle = tr(
                    "已启用 $enabledCount/$totalCount 个音源 · $qualityLabel 音质",
                    "$enabledCount/$totalCount sources active · $qualityLabel",
                ),
            ) { onOpenSources() }
        }
        item("settings-cache-title") { SectionTitle(tr("在线歌曲缓存", "Online music cache")) }
        item("settings-cache-path") {
            Text(tr("保存在应用的固定缓存目录", "Stored in the app’s fixed cache directory"),
                Modifier.padding(horizontal=22.dp),style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
            if (!state.cacheUsageText.isNullOrBlank()) {
                val usageText = if (currentLanguage == PrismAppLanguage.En && state.cacheUsageText.startsWith("已使用 ")) {
                    "Used " + state.cacheUsageText.removePrefix("已使用 ")
                } else {
                    PrismLocalization.localizeZh(state.cacheUsageText, currentLanguage)
                }
                Text(usageText, Modifier.padding(start = 22.dp, top = 3.dp), style = MaterialTheme.typography.labelMedium)
            }
        }
        item("settings-cache-value") {
            Row(Modifier.fillMaxWidth().padding(horizontal=22.dp,vertical=4.dp),verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(9.dp)){
                OutlinedTextField(entry,{entry=it},singleLine=true,isError=entry.isNotBlank()&&!valid,label={Text(tr("缓存上限","Cache limit"))},
                    suffix={Text("GB")},keyboardOptions=KeyboardOptions(keyboardType=KeyboardType.Decimal),modifier=Modifier.weight(1f),shape=RoundedCornerShape(12.dp))
                FilledTonalButton(onClick={number?.let{action(PrismAction.SetCacheLimit(it))}},enabled=valid){Text(tr("保存","Save"))}
            }
            if(entry.isNotBlank()&&!valid) Text(tr("请输入 0.5 到 1024 GB","Enter 0.5 to 1024 GB"),
                Modifier.padding(horizontal=22.dp),color=MaterialTheme.colorScheme.error,style=MaterialTheme.typography.bodySmall)
        }
        item("settings-clear") { OptionRow(Glyph.Trash,tr("清除缓存歌曲","Clear cached songs")){clear=true} }
        item("settings-artwork") { ArtworkSettings(action) }
        item("settings-logs-title") { SectionTitle(tr("诊断","Diagnostics")) }
        item("settings-logs") { OptionRow(Glyph.Download,tr("保存日志到下载","Save log to Downloads"),
            subtitle=tr("文件 → 下载 → PrismWave","Files → Downloads → PrismWave")) {action(PrismAction.ExportLog)} }
    }
    if (clear) ConfirmDialog(tr("清除在线歌曲缓存？","Clear online music cache?"),
        tr("不会删除曲库和歌单。","Your library and playlists won’t be affected."),{clear=false}) {clear=false;action(PrismAction.ClearCache)}
    if (showNetEaseLogin) PrismNetEaseLoginSheet(state.netEaseAccount, action) { showNetEaseLogin = false }
    if (showLanguageSheet) {
        PrismLanguagePickerSheet(
            selected = state.appLanguage,
            resolvedLanguage = currentLanguage,
            onSelect = { chosen ->
                showLanguageSheet = false
                action(PrismAction.SetLanguage(chosen))
            },
            dismiss = { showLanguageSheet = false },
        )
    }
}

internal fun prismLanguageOptionLabel(
    language: PrismAppLanguage,
    resolvedUiLanguage: PrismAppLanguage,
): String = when (language) {
    PrismAppLanguage.System -> PrismLocalization.translate("跟随系统", "跟隨系統", "System", resolvedUiLanguage)
    PrismAppLanguage.ZhHans -> "简体中文"
    PrismAppLanguage.ZhHant -> "繁體中文"
    PrismAppLanguage.En -> "English"
}

@Composable
private fun PrismLanguagePickerSheet(
    selected: PrismAppLanguage,
    resolvedLanguage: PrismAppLanguage,
    onSelect: (PrismAppLanguage) -> Unit,
    dismiss: () -> Unit,
) {
    PrismSimpleSheet(tr("语言", "語言", "Language"), dismiss) {
        Column(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp)
                .testTag("prism_language_sheet_list"),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            PrismAppLanguage.entries.forEach { language ->
                val isSelected = language == selected
                val label = prismLanguageOptionLabel(language, resolvedLanguage)
                val rowBg = if (isSelected) {
                    MaterialTheme.colorScheme.primary.copy(alpha = 0.12f)
                } else {
                    Color.Transparent
                }
                Row(
                    Modifier
                        .fillMaxWidth()
                        .heightIn(min = 54.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .background(rowBg)
                        .clickable(role = Role.RadioButton) { onSelect(language) }
                        .testTag("prism_language_option_${language.tag}")
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = label,
                        modifier = Modifier.weight(1f),
                        fontSize = 15.sp,
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                        color = if (isSelected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (isSelected) {
                        PrismGlyph(
                            glyph = Glyph.Check,
                            modifier = Modifier.size(19.dp),
                            color = MaterialTheme.colorScheme.primary,
                        )
                    }
                }
            }
        }
    }
}

@Composable
internal fun PrismOnlineSources(state: PrismUiState, bottom: Dp, action: (PrismAction) -> Unit, back: () -> Unit) {
    var subscribeDialog by remember { mutableStateOf(false) }
    var removeSourceTarget by remember { mutableStateOf<String?>(null) }
    var showNetEaseLogin by rememberSaveable { mutableStateOf(false) }
    val enabledCount = state.musicSources.count { it.enabled }
    val totalCount = state.musicSources.size
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottom), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        item("sources-title") {
            PageTitle(
                tr("在线音源管理", "Online music sources"),
                subtitle = tr(
                    "已启用 $enabledCount/$totalCount 个 · 支持内置音源、落雪 .js 与 JSON",
                    "$enabledCount/$totalCount active · Built-in, LX Music .js & JSON",
                ),
                back = back,
            )
        }
        item("sources-netease-card") {
            NetEaseAccountSettingsCard(
                account = state.netEaseAccount,
                action = action,
                onOpenLogin = { showNetEaseLogin = true },
            )
        }
        item("sources-quality-title") { SectionTitle(tr("在线音质", "Streaming quality")) }
        item("sources-quality") {
            Row(Modifier.padding(horizontal = 20.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(
                    "128k" to tr("128k 标准", "128k"),
                    "320k" to tr("320k 高品质", "320k"),
                    "flac" to tr("FLAC 无损", "FLAC"),
                ).forEach { (code, label) ->
                    FilterChip(
                        selected = state.onlineQuality.equals(code, ignoreCase = true),
                        onClick = { action(PrismAction.SetOnlineQuality(code)) },
                        label = { Text(label) },
                    )
                }
            }
        }
        item("sources-batch-test") {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                FilledTonalButton(
                    onClick = { action(PrismAction.TestAllMusicSources) },
                    enabled = state.onlineEnabled && !state.testingAllSources && state.musicSources.isNotEmpty(),
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(14.dp),
                ) {
                    if (state.testingAllSources) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(8.dp))
                        Text(tr("正在测速全部音源…", "Testing all sources…"))
                    } else {
                        PrismGlyph(Glyph.Refresh, Modifier.size(16.dp), MaterialTheme.colorScheme.onSecondaryContainer)
                        Spacer(Modifier.width(8.dp))
                        Text(tr("一键测速全部音源", "Test all sources"))
                    }
                }
            }
        }
        item("sources-list-title") { SectionTitle(tr("音源列表", "Sources")) }
        items(state.musicSources, key = { "source:" + it.name }) { source ->
            val kind = when {
                source.isLxScript -> "LX JS"
                source.builtIn -> tr("内置", "Built-in")
                else -> "JSON"
            }
            val meta = "$kind · ${source.providers.joinToString(" / ")}"
            val status = source.testStatus
            val isReady = status != null && status.startsWith("可用")
            val isFailed = status != null && (status.startsWith("不可用") || status.startsWith("测试失败"))
            Column(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 2.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.58f))
                    .padding(horizontal = 14.dp, vertical = 11.dp),
            ) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(source.name, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(meta, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Switch(
                        checked = source.enabled,
                        onCheckedChange = { action(PrismAction.ToggleMusicSource(source.name)) },
                    )
                }
                if (!status.isNullOrBlank()) {
                    val badgeColor = when {
                        isReady -> MaterialTheme.colorScheme.primary.copy(alpha = 0.14f)
                        isFailed -> MaterialTheme.colorScheme.error.copy(alpha = 0.14f)
                        else -> MaterialTheme.colorScheme.surfaceVariant
                    }
                    val badgeInk = when {
                        isReady -> MaterialTheme.colorScheme.primary
                        isFailed -> MaterialTheme.colorScheme.error
                        else -> MaterialTheme.colorScheme.onSurfaceVariant
                    }
                    Box(
                        Modifier.padding(top = 6.dp).clip(RoundedCornerShape(8.dp))
                            .background(badgeColor).padding(horizontal = 9.dp, vertical = 4.dp),
                    ) {
                        Text(
                            PrismLocalization.localizeZh(status, LocalPrismLanguage.current),
                            style = MaterialTheme.typography.labelSmall,
                            color = badgeInk,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                Row(
                    Modifier.fillMaxWidth().padding(top = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    TextButton(
                        onClick = { action(PrismAction.TestMusicSource(source.name)) },
                        enabled = !source.testing && !state.testingAllSources && state.onlineEnabled,
                    ) {
                        if (source.testing) {
                            CircularProgressIndicator(Modifier.size(13.dp), strokeWidth = 1.8.dp)
                            Spacer(Modifier.width(6.dp))
                            Text(tr("测试中…", "Testing…"))
                        } else {
                            Text(tr("测速", "Test"))
                        }
                    }
                    if (!source.subscription.isNullOrBlank()) {
                        TextButton(onClick = { action(PrismAction.SubscribeMusicSource(source.subscription)) }) {
                            Text(tr("刷新订阅", "Refresh"))
                        }
                    }
                    if (!source.builtIn) {
                        TextButton(onClick = { removeSourceTarget = source.name }) {
                            Text(tr("删除", "Remove"), color = MaterialTheme.colorScheme.error)
                        }
                    }
                }
            }
        }
        item("sources-custom-title") { SectionTitle(tr("导入自定义音源", "Add custom sources")) }
        item("sources-import-file") {
            OptionRow(
                Glyph.Folder,
                tr("导入本地音源 (.js / .json)", "Import local source (.js / .json)"),
                subtitle = tr("支持落雪 (LX Music) 脚本与 JSON 音源", "Supports LX Music scripts and JSON sources"),
            ) { action(PrismAction.ImportMusicSource) }
        }
        item("sources-subscribe-url") {
            OptionRow(
                Glyph.Add,
                tr("通过 HTTPS 链接订阅音源", "Subscribe via HTTPS URL"),
                subtitle = tr("导入公开 HTTPS 地址的 .js 或 .json 音源", "Import a .js or .json source from a public HTTPS URL"),
            ) { subscribeDialog = true }
        }
    }
    if (subscribeDialog) PrismTextEditor(
        tr("订阅在线音源", "Subscribe to source"),
        tr("HTTPS 链接 (.js / .json)", "HTTPS URL (.js / .json)"),
        "",
        512,
        { subscribeDialog = false },
    ) { url ->
        subscribeDialog = false
        action(PrismAction.SubscribeMusicSource(url))
    }
    removeSourceTarget?.let { target ->
        ConfirmDialog(
            tr("删除此音源？", "Remove this source?"),
            target,
            { removeSourceTarget = null },
        ) {
            removeSourceTarget = null
            action(PrismAction.RemoveMusicSource(target))
        }
    }
    if (showNetEaseLogin) PrismNetEaseLoginSheet(state.netEaseAccount, action) { showNetEaseLogin = false }
}

@Composable
internal fun OptionRow(
    icon: Glyph,
    title: String,
    subtitle: String? = null,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    click: () -> Unit,
) {
    val ink=if(enabled)MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant
    Row(modifier.fillMaxWidth().padding(horizontal=17.dp).heightIn(min=52.dp).clip(RoundedCornerShape(13.dp))
        .clickable(enabled=enabled,role=Role.Button,onClick=click).padding(horizontal=5.dp,vertical=7.dp),verticalAlignment=Alignment.CenterVertically) {
        PrismGlyph(icon,Modifier.size(21.dp),if(enabled)MaterialTheme.colorScheme.primary else ink)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(title,fontSize=14.sp,color=ink,fontWeight=FontWeight.Medium)
            if(!subtitle.isNullOrBlank())Text(subtitle,fontSize=12.sp,color=MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if(enabled)PrismGlyph(Glyph.Arrow,Modifier.size(17.dp),MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PrismSimpleSheet(title:String, dismiss:()->Unit, body:@Composable ColumnScope.()->Unit) {
    ModalBottomSheet(
        onDismissRequest = dismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        shape = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp),
        containerColor = MaterialTheme.colorScheme.surface,
        contentColor = MaterialTheme.colorScheme.onSurface,
        tonalElevation = 0.dp,
    ) {
        Column(
            Modifier.fillMaxWidth().imePadding().verticalScroll(rememberScrollState()).padding(bottom = 20.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Row(Modifier.fillMaxWidth().padding(start = 22.dp, end = 10.dp, bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(title, Modifier.weight(1f), fontSize = 20.sp, lineHeight = 26.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                IconTap(Glyph.Close, tr("关闭", "Close"), onClick = dismiss)
            }
            body()
        }
    }
}

@Composable
internal fun PrismTrackMenu(
    request: PrismTrackMenuRequest,
    playlists: List<PrismPlaylist>,
    action: (PrismAction) -> Unit,
    savedOnlineIds: Set<String> = emptySet(),
    dismiss: () -> Unit,
) {
    val track=request.track
    var selectList by remember { mutableStateOf(false) }
    var confirmRemove by remember { mutableStateOf(false) }
    if (!confirmRemove) PrismSimpleSheet(if(selectList)tr("添加到歌单","Add to playlist") else track.title,dismiss) {
        if(selectList) playlists.forEach { playlist ->
            OptionRow(Glyph.List,playlist.title) {action(PrismAction.AddToPlaylist(playlist.id,track));dismiss()}
        } else {
            OptionRow(Glyph.Play,tr("播放","Play"),enabled=track.isPlayable){action(request.playAction());dismiss()}
            OptionRow(if(track.isFavorite)Glyph.HeartFill else Glyph.Heart,
                if(track.isFavorite)tr("取消收藏","Remove favorite") else tr("收藏","Favorite")){action(PrismAction.Favorite(track));dismiss()}
            OptionRow(Glyph.Add,tr("添加到队列","Add to queue"),enabled=track.isPlayable){action(PrismAction.AddToQueue(track));dismiss()}
            if(playlists.isNotEmpty())OptionRow(Glyph.List,tr("添加到歌单","Add to playlist")){selectList=true}
            if (prismCanToggleSaveToLibrary(track)) {
                val savedOnline = prismIsTrackSavedOnline(track, savedOnlineIds)
                OptionRow(
                    icon = if (savedOnline) Glyph.Trash else Glyph.Cloud,
                    title = if (savedOnline) tr("从曲库移除", "Remove from library") else tr("添加到曲库", "Add to library"),
                ) {
                    action(PrismAction.ToggleSaveToLibrary(track))
                    dismiss()
                }
            }
            OptionRow(Glyph.Lyrics,tr("曲目信息", "Track information")){action(PrismAction.ShowTrackInfo(track));dismiss()}
            if (track.isLocal) OptionRow(Glyph.Trash,tr("从曲库移除", "Remove from library")){confirmRemove=true}
        }
    }
    if (confirmRemove) ConfirmDialog(tr("从曲库移除此歌曲？", "Remove this song from the library?"),
        tr("不会删除你的原始音乐文件。", "Your original music file is not deleted."), {confirmRemove=false}) {
        action(PrismAction.RemoveFromLibrary(track));dismiss()
    }
}

@Composable
private fun NameDialog(title:String, initial:String, dismiss:()->Unit, submit:(String)->Unit) {
    PrismTextEditor(title, tr("歌单名称", "Playlist name"), initial, 80, dismiss, submit)
}

@Composable
internal fun ConfirmDialog(title:String, detail:String, dismiss:()->Unit, confirm:()->Unit) {
    PrismConfirmSheet(title, detail, tr("确认", "Confirm"), dismiss, confirm)
}
