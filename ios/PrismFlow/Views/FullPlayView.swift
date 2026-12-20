import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Full Play View (1:1 Parity with PrismFullPlay.kt + Liquid Glass Media Controls)

public struct FullPlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @EnvironmentObject private var appState: PrismAppState

    public let onDismiss: () -> Void

    /// 0 = Queue, 1 = Cover, 2 = Lyrics
    @State private var currentPage: Int = 1
    @State private var requestedPageJump: Int?
    @State private var continuousPagePosition: CGFloat = 1.0
    @State private var pullOffset: CGFloat = 0
    @State private var isPulling: Bool = false
    @State private var wideSplitOptIn: Bool = false
    @State private var showMoreMenu: Bool = false
    @State private var queueActionIndex: Int?

    public init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private func backdropScrimAlpha(isSplit: Bool) -> Double {
        if isSplit {
            return PrismFullPlayContrast.lyricsScrimAlpha * 0.72
        }
        let clamped = min(max(Double(continuousPagePosition), 0.0), 2.0)
        let lyricsProgress = min(max(clamped - 1.0, 0.0), 1.0)
        let queueProgress = min(max(1.0 - clamped, 0.0), 1.0)
        return max(
            lyricsProgress * PrismFullPlayContrast.lyricsScrimAlpha,
            queueProgress * PrismFullPlayContrast.queueScrimAlpha
        )
    }

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let isWide = size.width >= 560 && size.width > size.height
            let isSplit = isWide && wideSplitOptIn
            let dismissThreshold = min(116, size.height * 0.32)

            ZStack {
                AmbientFluidBackdrop(
                    mesh: appState.fullPlayMesh,
                    movingAllowed: !isPulling,
                    scrimAlpha: backdropScrimAlpha(isSplit: isSplit),
                    landscape: isWide
                )

                VStack(spacing: 0) {
                    // Header bar (supports interactive pull-down dismiss)
                    topHeader(isSplit: isSplit, isWide: isWide, dismissThreshold: dismissThreshold, containerHeight: size.height)

                    if isSplit {
                        HStack(spacing: 0) {
                            coverPage(compact: true, containerSize: CGSize(width: size.width * 0.49, height: size.height - 64), dismissThreshold: dismissThreshold)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            WordLyricView {
                                openLyricTools()
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        horizontalPager(size: size, dismissThreshold: dismissThreshold)
                    }
                }
                .padding(.top, proxy.safeAreaInsets.top)
                .padding(.bottom, proxy.safeAreaInsets.bottom)
            }
            .ignoresSafeArea()
            .offset(y: pullOffset)
            .clipShape(RoundedRectangle(cornerRadius: pullOffset > 2 ? 28 : 0, style: .continuous))
            .onChange(of: isWide) { _, wide in
                if !wide { wideSplitOptIn = false }
            }
        }
        .preferredColorScheme(.dark)
        .confirmationDialog(
            PrismL10n.tr("播放选项", "Playback options"),
            isPresented: $showMoreMenu,
            titleVisibility: .visible
        ) {
            if let track = currentCatalogTrack {
                if track.isLocal {
                    Button(PrismL10n.tr("更换封面", "Change cover")) {
                        appState.activeSheet = .pickOnlineCover(track: track)
                    }
                    Button(PrismL10n.tr("编辑艺人和专辑", "Edit artist and album")) {
                        appState.activeSheet = .editTrackMetadata(track: track)
                    }
                }
                Button(PrismL10n.tr("调整歌词 · 重新查找", "Adjust lyrics · Search again")) {
                    openLyricTools()
                }
                Button(PrismL10n.tr("手动挑选歌词", "Pick online lyrics")) {
                    appState.activeSheet = .pickLyrics(track: track)
                }
                Button(PrismL10n.tr("添加到歌单", "Add to playlist")) {
                    appState.activeSheet = .addToPlaylist(track: track)
                }
                Button(appState.isFavorite(track.id) ? PrismL10n.tr("取消收藏", "Remove favorite") : PrismL10n.tr("收藏", "Favorite")) {
                    appState.toggleFavorite(track)
                }
            }
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            queueActionTrackTitle,
            isPresented: Binding(
                get: { queueActionIndex != nil },
                set: { if !$0 { queueActionIndex = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let idx = queueActionIndex, appState.playbackState.queue.indices.contains(idx) {
                Button(PrismL10n.tr("播放", "Play")) {
                    appState.playbackEngine.playQueueIndex(idx)
                }
                if idx > 0 {
                    Button(PrismL10n.tr("上移", "Move up")) {
                        appState.playbackEngine.moveQueueItem(from: idx, to: idx - 1)
                    }
                }
                if idx + 1 < appState.playbackState.queue.count {
                    Button(PrismL10n.tr("下移", "Move down")) {
                        appState.playbackEngine.moveQueueItem(from: idx, to: idx + 1)
                    }
                }
                Button(PrismL10n.tr("从队列移除", "Remove from queue"), role: .destructive) {
                    appState.playbackEngine.removeFromQueue(at: idx)
                }
            }
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
        }
    }

    private var currentCatalogTrack: CatalogTrack? {
        guard let cur = appState.playbackState.currentTrack else { return nil }
        return appState.snapshot.tracks.first(where: { $0.id == cur.id }) ?? cur.toCatalogTrack()
    }

    private var queueActionTrackTitle: String {
        guard let idx = queueActionIndex, appState.playbackState.queue.indices.contains(idx) else {
            return PrismL10n.tr("队列选项", "Queue options")
        }
        return appState.playbackState.queue[idx].title
    }

    private func openLyricTools() {
        guard let track = currentCatalogTrack else { return }
        appState.activeSheet = .lyricTools(track: track)
    }

    // MARK: - Top Header with Dynamic 3-Dot Indicator & Pull-Down Gesture

    private func topHeader(
        isSplit: Bool,
        isWide: Bool,
        dismissThreshold: CGFloat,
        containerHeight: CGFloat
    ) -> some View {
        ZStack {
            HStack {
                PrismGlassIconButton(
                    systemName: currentPage == 1 || isSplit ? "chevron.down" : "chevron.left",
                    accessibilityLabel: PrismL10n.tr("返回", "Back"),
                    tint: .white,
                    useGlass: true,
                    glassKind: .mediaOverlay
                ) {
                    if !isSplit && currentPage != 1 {
                        requestedPageJump = 1
                    } else {
                        dismissAnimated(height: containerHeight)
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    if isWide {
                        PrismGlassIconButton(
                            systemName: isSplit ? "rectangle" : "rectangle.split.2x1",
                            accessibilityLabel: isSplit
                                ? PrismL10n.tr("恢复单页", "Single page")
                                : PrismL10n.tr("并排显示封面与歌词", "Split cover & lyrics"),
                            tint: .white,
                            useGlass: true,
                            glassKind: .mediaOverlay
                        ) {
                            wideSplitOptIn.toggle()
                        }
                    }
                    PrismGlassIconButton(
                        systemName: "ellipsis",
                        accessibilityLabel: PrismL10n.tr("播放选项", "Playback options"),
                        tint: .white,
                        useGlass: true,
                        glassKind: .mediaOverlay
                    ) {
                        showMoreMenu = true
                    }
                }
            }

            if !isSplit {
                if continuousPagePosition < 0.5 {
                    Text(PrismL10n.tr("播放队列", "Up Next"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .opacity(Double(max(0, min(1, 1 - continuousPagePosition * 2))))
                } else {
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { dot in
                            let closeness = max(0, min(1, 1 - abs(continuousPagePosition - CGFloat(dot))))
                            Capsule()
                                .fill(Color.white.opacity(0.28 + 0.64 * Double(closeness)))
                                .frame(width: 5 + 13 * closeness, height: 4)
                        }
                    }
                    .opacity(Double(max(0, min(1, (continuousPagePosition - 0.5) * 2))))
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
        .contentShape(Rectangle())
        .gesture(pullDownGesture(dismissThreshold: dismissThreshold, containerHeight: containerHeight))
    }

    // MARK: - 3-Page Horizontal Pager (Queue <-> Cover <-> Lyrics) with Continuous Offset Tracking

    private func horizontalPager(size: CGSize, dismissThreshold: CGFloat) -> some View {
        let pageWidth = max(size.width, 1)
        return ScrollViewReader { scrollProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    queuePage
                        .frame(width: pageWidth)
                        .id(0)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: FullPlayPagerOffsetKey.self,
                                    value: -geo.frame(in: .named("FullPlayPager")).minX / pageWidth
                                )
                            }
                        )

                    coverPage(
                        compact: false,
                        containerSize: CGSize(width: pageWidth, height: max(size.height - 64, 300)),
                        dismissThreshold: dismissThreshold
                    )
                    .frame(width: pageWidth)
                    .id(1)

                    WordLyricView {
                        openLyricTools()
                    }
                    .frame(width: pageWidth)
                    .id(2)
                }
                .scrollTargetLayout()
            }
            .coordinateSpace(name: "FullPlayPager")
            .scrollTargetBehavior(.paging)
            .onPreferenceChange(FullPlayPagerOffsetKey.self) { offset in
                let clamped = min(max(offset, 0), 2)
                continuousPagePosition = clamped
                let nearest = Int(clamped.rounded())
                if nearest != currentPage {
                    currentPage = nearest
                }
            }
            .onAppear {
                scrollProxy.scrollTo(1, anchor: .center)
            }
            .onChange(of: requestedPageJump) { _, target in
                guard let target else { return }
                requestedPageJump = nil
                if animate {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        scrollProxy.scrollTo(target, anchor: .center)
                    }
                } else {
                    scrollProxy.scrollTo(target, anchor: .center)
                }
            }
        }
    }

    // MARK: - Cover Page

    private func coverPage(compact: Bool, containerSize: CGSize, dismissThreshold: CGFloat) -> some View {
        let track = appState.playbackState.currentTrack
        let reserved: CGFloat = compact ? 185 : 280
        let artSize = min(
            max(min(containerSize.height - reserved, containerSize.width - 48), 140),
            380
        )

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: compact ? 10 : 18) {
                VStack(spacing: compact ? 10 : 20) {
                    FullPlayArtworkView(
                        image: appState.fullPlayArtworkImage,
                        seed: track?.id ?? "PrismFlow",
                        cornerRadius: 18
                    )
                    .frame(width: artSize, height: artSize)

                    VStack(spacing: 4) {
                        Text(
                            track?.title.isEmpty == false
                                ? (track?.title ?? "")
                                : PrismL10n.tr("未知曲目", "Unknown track")
                        )
                        .font(.system(size: compact ? 21 : 27, weight: .bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                        if let artist = track?.artist, !artist.isEmpty {
                            Text(artist)
                                .font(.system(size: compact ? 13 : 16, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.84))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .contentShape(Rectangle())
                .gesture(pullDownGesture(dismissThreshold: dismissThreshold, containerHeight: containerSize.height))

                FullPlaySeekBarView(
                    positionMs: appState.playbackState.positionMs,
                    durationMs: appState.playbackState.durationMs > 0
                        ? appState.playbackState.durationMs
                        : (track?.durationMs ?? 0),
                    canSeek: appState.playbackState.canSeek && !appState.radioState.active,
                    isLive: appState.radioState.active,
                    surfaceLuminance: appState.fullPlayMesh.surfaceLuminance
                ) { targetMs in
                    appState.seek(to: targetMs)
                }

                transportRow(compact: compact)

                // Subtle bottom utility bar: Queue shortcut, AirPlay, Lyrics shortcut
                HStack(spacing: 28) {
                    Button {
                        requestedPageJump = 0
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.80))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(PrismPressScaleButtonStyle())
                    .accessibilityLabel(PrismL10n.tr("播放队列", "Up Next"))

                    AirPlayRoutePickerView(tintColor: .white)
                        .frame(width: 44, height: 44)

                    Button {
                        requestedPageJump = 2
                    } label: {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.80))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(PrismPressScaleButtonStyle())
                    .accessibilityLabel(PrismL10n.tr("歌词", "Lyrics"))
                }

                if appState.playbackState.isBuffering {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.85)
                }

                if let error = appState.playbackState.error, !error.isEmpty {
                    VStack(spacing: 6) {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(prismHex: 0xFFDFD9))
                            .multilineTextAlignment(.center)
                        Button(PrismL10n.tr("重试", "Retry")) {
                            appState.retryCurrentPlayback()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, compact ? 4 : 14)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Transport Row (Liquid Glass Media Controls)

    private func transportRow(compact: Bool) -> some View {
        let mode = appState.playbackState.mode
        let modeSymbol: String = {
            switch mode {
            case .sequential: return "text.line.first.and.arrowtriangle.forward"
            case .shuffle: return "shuffle"
            case .repeatAll: return "repeat"
            case .repeatOne: return "repeat.1"
            }
        }()
        let modeLabel: String = {
            switch mode {
            case .sequential: return PrismL10n.tr("顺序播放", "Sequential")
            case .shuffle: return PrismL10n.tr("随机播放", "Shuffle")
            case .repeatAll: return PrismL10n.tr("列表循环", "Repeat all")
            case .repeatOne: return PrismL10n.tr("单曲循环", "Repeat one")
            }
        }()
        let isFav = currentCatalogTrack.map { appState.isFavorite($0.id) } ?? false
        let playSize: CGFloat = compact ? 54 : 66

        return PrismGlassContainer(spacing: 14) {
            HStack {
                PrismGlassIconButton(
                    systemName: modeSymbol,
                    accessibilityLabel: modeLabel,
                    tint: .white,
                    size: 46,
                    iconSize: 19
                ) {
                    appState.cyclePlaybackMode()
                }
                Spacer()
                PrismGlassIconButton(
                    systemName: "backward.end.fill",
                    accessibilityLabel: PrismL10n.tr("上一首", "Previous"),
                    tint: .white,
                    useGlass: true,
                    glassKind: .mediaOverlay,
                    isEnabled: appState.playbackState.canSkipPrevious,
                    size: 48,
                    iconSize: 20
                ) {
                    appState.previousTrack()
                }
                Spacer()
                Button {
                    appState.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.white)
                            .frame(width: playSize, height: playSize)
                            .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 6)
                        Image(systemName: appState.playbackState.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: compact ? 22 : 26, weight: .bold))
                            .foregroundStyle(Color(prismHex: 0x181922))
                            .offset(x: appState.playbackState.isPlaying ? 0 : 1.5)
                    }
                }
                .buttonStyle(PrismPressScaleButtonStyle())
                .accessibilityLabel(appState.playbackState.isPlaying ? PrismL10n.tr("暂停", "Pause") : PrismL10n.tr("播放", "Play"))
                Spacer()
                PrismGlassIconButton(
                    systemName: "forward.end.fill",
                    accessibilityLabel: PrismL10n.tr("下一首", "Next"),
                    tint: .white,
                    useGlass: true,
                    glassKind: .mediaOverlay,
                    isEnabled: appState.playbackState.canSkipNext,
                    size: 48,
                    iconSize: 20
                ) {
                    appState.nextTrack()
                }
                Spacer()
                PrismGlassIconButton(
                    systemName: isFav ? "heart.fill" : "heart",
                    accessibilityLabel: isFav ? PrismL10n.tr("取消收藏", "Remove favorite") : PrismL10n.tr("收藏", "Favorite"),
                    tint: isFav ? Color(prismHex: 0xFF7B93) : .white,
                    isEnabled: currentCatalogTrack != nil,
                    size: 46,
                    iconSize: 20
                ) {
                    if let track = currentCatalogTrack {
                        appState.toggleFavorite(track)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Queue Page

    private var queuePage: some View {
        VStack(spacing: 0) {
            if appState.playbackState.queue.isEmpty {
                Spacer()
                PrismEmptyStateView(
                    title: PrismL10n.tr("队列是空的", "Queue is empty"),
                    detail: PrismL10n.tr("播放一首歌或把歌曲添加到队列。", "Play a song or add tracks to the queue."),
                    systemName: "list.bullet",
                    foregroundOverride: .white
                )
                Spacer()
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(appState.playbackState.queue.enumerated()), id: \.offset) { index, track in
                            let isCurrent = index == appState.playbackState.currentIndex
                            HStack(spacing: 12) {
                                Button {
                                    appState.playbackEngine.playQueueIndex(index)
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkImageView(
                                            uri: track.artworkUri,
                                            cornerRadius: 8,
                                            variantSeed: track.title,
                                            revision: appState.artworkRevision,
                                            targetPixelSize: 140,
                                            onlineAllowed: appState.settings.onlineMaterialsEnabled
                                        )
                                        .frame(width: 44, height: 44)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(isCurrent ? Color(prismHex: 0xDAD8FF) : .white)
                                                .lineLimit(2)
                                            if !track.artist.isEmpty {
                                                Text(track.artist)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(Color.white.opacity(0.75))
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 4)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                PrismGlassIconButton(
                                    systemName: "ellipsis",
                                    accessibilityLabel: PrismL10n.tr("队列选项", "Queue options"),
                                    tint: Color.white.opacity(0.82),
                                    size: 44,
                                    iconSize: 16
                                ) {
                                    queueActionIndex = index
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isCurrent ? Color.white.opacity(0.14) : Color.clear)
                            )
                            .padding(.horizontal, 8)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }

            // Mini player footer inside Queue page (1:1 parity with Android MiniPlayerFooter)
            if let current = appState.playbackState.currentTrack {
                HStack(spacing: 10) {
                    ArtworkImageView(
                        uri: current.artworkUri,
                        cornerRadius: 8,
                        variantSeed: current.title,
                        revision: appState.artworkRevision,
                        targetPixelSize: 128,
                        onlineAllowed: appState.settings.onlineMaterialsEnabled
                    )
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(current.artist)
                            .font(.system(size: 11))
                            .foregroundStyle(Color.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    Spacer()
                    PrismGlassIconButton(
                        systemName: appState.playbackState.isPlaying ? "pause.fill" : "play.fill",
                        accessibilityLabel: appState.playbackState.isPlaying ? PrismL10n.tr("暂停", "Pause") : PrismL10n.tr("播放", "Play"),
                        tint: .white,
                        size: 44,
                        iconSize: 18
                    ) {
                        appState.togglePlayPause()
                    }
                    PrismGlassIconButton(
                        systemName: "forward.end.fill",
                        accessibilityLabel: PrismL10n.tr("下一首", "Next"),
                        tint: .white,
                        isEnabled: appState.playbackState.canSkipNext,
                        size: 44,
                        iconSize: 17
                    ) {
                        appState.nextTrack()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.24))
            }
        }
    }

    // MARK: - Interactive Pull-Down Dismiss Gesture (1:1 Parity with PrismPlayerMotion.kt)

    private func pullDownGesture(dismissThreshold: CGFloat, containerHeight: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard value.translation.height > 0,
                      abs(value.translation.height) > abs(value.translation.width) * 1.15 else { return }
                isPulling = true
                pullOffset = min(max(value.translation.height, 0), containerHeight)
            }
            .onEnded { value in
                guard isPulling else { return }
                isPulling = false
                let distance = max(0, value.translation.height)
                let predictedExtra = max(0, value.predictedEndTranslation.height - value.translation.height)
                let shouldDismiss = distance >= dismissThreshold
                    || (distance >= dismissThreshold * 0.32 && predictedExtra >= 120)
                if shouldDismiss {
                    dismissAnimated(height: containerHeight)
                } else {
                    withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.86) : nil) {
                        pullOffset = 0
                    }
                }
            }
    }

    private func dismissAnimated(height: CGFloat) {
        if animate {
            withAnimation(.easeInOut(duration: 0.24)) {
                pullOffset = height
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                onDismiss()
                pullOffset = 0
            }
        } else {
            onDismiss()
        }
    }
}

private struct FullPlayPagerOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 1.0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

// MARK: - Expandable Tactile Playback Seek Bar (6pt -> 13pt while scrubbing)

private struct FullPlaySeekBarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let positionMs: Int64
    let durationMs: Int64
    let canSeek: Bool
    let isLive: Bool
    let surfaceLuminance: Double
    let onSeek: (Int64) -> Void

    @State private var isDragging = false
    @State private var dragFraction: Double?

    private var showsProgress: Bool {
        durationMs > 0 && !isLive
    }

    private var activeFraction: Double {
        if let dragFraction { return dragFraction }
        guard showsProgress else { return 0 }
        return min(max(Double(positionMs) / Double(durationMs), 0), 1)
    }

    var body: some View {
        let trackHeight: CGFloat = (canSeek && isDragging) ? 13 : 6
        let trackBg = surfaceLuminance >= 0.39
            ? Color(prismHex: 0x9293A2, alpha: 0.42)
            : Color.white.opacity(canSeek ? 0.30 : 0.20)

        VStack(spacing: 6) {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(trackBg)
                        .frame(height: trackHeight)
                    if showsProgress {
                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(0, width * CGFloat(activeFraction)), height: trackHeight)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard canSeek, showsProgress else { return }
                            isDragging = true
                            dragFraction = min(max(Double(value.location.x / width), 0), 1)
                        }
                        .onEnded { value in
                            guard canSeek, showsProgress else {
                                isDragging = false
                                dragFraction = nil
                                return
                            }
                            let finalFraction = min(max(Double(value.location.x / width), 0), 1)
                            isDragging = false
                            dragFraction = nil
                            onSeek(Int64((finalFraction * Double(durationMs)).rounded()))
                        }
                )
            }
            .frame(height: 36)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78), value: isDragging)
            .accessibilityLabel(PrismL10n.tr("播放进度", "Playback position"))

            HStack {
                Text(showsProgress ? prismFormatDuration(Int64((activeFraction * Double(durationMs)).rounded())) : "—:—")
                Spacer()
                Text(isLive ? PrismL10n.tr("直播", "Live") : (showsProgress ? prismFormatDuration(durationMs) : "—:—"))
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.84))
        }
    }
}
