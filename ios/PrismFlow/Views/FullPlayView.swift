import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Deterministic Shared FullPlay Cover Layout Metrics

public enum FullPlayLayoutMetrics {
    public static let headerHeight: CGFloat = 54
    public static let topBreathingPadding: CGFloat = 6

    public static func coverSize(containerSize: CGSize, compact: Bool) -> CGFloat {
        let reserved: CGFloat = compact ? 185 : 270
        return min(
            max(min(containerSize.height - reserved, containerSize.width - 48), 160),
            368
        )
    }

    /// Deterministic fallback resting cover rect in `PrismRootSpace` (same safe-area origin as `FullPlayView`).
    public static func estimatedCoverRect(in rootSize: CGSize) -> CGRect {
        let headerTotal = topBreathingPadding + headerHeight
        let pageHeight = max(rootSize.height - headerTotal, 300)
        let artSize = coverSize(containerSize: CGSize(width: rootSize.width, height: pageHeight), compact: false)
        // Matches coverPage VStack: top Spacer + cover + title block + scrubber + transport + bottom actions + bottom Spacer.
        let nonCoverStackHeight: CGFloat = 20 + 56 + 18 + 52 + 18 + 66 + 18 + 44 + 12
        let topSpacer = max(4, (pageHeight - artSize - nonCoverStackHeight) * 0.5)
        let x = (rootSize.width - artSize) * 0.5
        let y = headerTotal + topSpacer
        return CGRect(x: x, y: y, width: artSize, height: artSize)
    }
}

// MARK: - Full Play View (Unobstructed TabView Pager + Strictly Vertical UIPanGestureRecognizer + Safe-Area Header + Deterministic Cover Flight)

public struct FullPlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @EnvironmentObject private var appState: PrismAppState

    public let hideArtwork: Bool
    public let chromeOpacity: Double
    public let controlsOpacity: Double
    /// Defers mounting heavy secondary pages (`TabView(.page)` / `QueuePage` / `WordLyricView`)
    /// during the 360ms `.opening` zoom flight so entering FullPlay stays locked at 120Hz with zero hitch!
    public let deferSecondaryPages: Bool
    public let onDismiss: (_ pullOffsetY: CGFloat, _ activePage: Int) -> Void

    /// 0 = Queue, 1 = Cover, 2 = Lyrics
    @State private var currentPage: Int = 1
    @State private var pullOffset: CGFloat = 0
    @State private var isPulling: Bool = false
    @State private var wideSplitOptIn: Bool = false
    @State private var showMoreMenu: Bool = false
    @State private var showEqualizerSheet: Bool = false
    @State private var queueActionIndex: Int?
    @State private var hasTriggeredDismiss: Bool = false

    // Decoupled foreground presentation + explicit outgoing snapshot stage so SwiftUI's
    // body-before-onChange frame NEVER flashes Cover B at center or snaps Cover A back on Next/Prev!
    @State private var presentedTrackId: String?
    @State private var presentedImage: UIImage?
    @State private var presentedTitle: String = ""
    @State private var presentedArtist: String = ""
    @State private var outgoingImage: UIImage?
    @State private var outgoingSeed: String?
    @State private var outgoingTitle: String = ""
    @State private var outgoingArtist: String = ""
    @State private var activeSlideSign: CGFloat = 0
    @State private var coverProgress: CGFloat = 1.0
    @State private var titleProgress: CGFloat = 1.0
    @State private var trackAnimToken: Int = 0

    public init(
        hideArtwork: Bool = false,
        chromeOpacity: Double = 1.0,
        controlsOpacity: Double = 1.0,
        deferSecondaryPages: Bool = false,
        onDismiss: @escaping (_ pullOffsetY: CGFloat, _ activePage: Int) -> Void
    ) {
        self.hideArtwork = hideArtwork
        self.chromeOpacity = chromeOpacity
        self.controlsOpacity = controlsOpacity
        self.deferSecondaryPages = deferSecondaryPages
        self.onDismiss = onDismiss
    }

    #if canImport(UIKit)
    @MainActor
    private static func keyWindowSafeAreaInsets() -> UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let window = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first
        return window?.safeAreaInsets ?? .zero
    }

    @MainActor
    private static func keyWindowBounds() -> CGRect {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let window = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first
        return window?.bounds ?? .zero
    }
    #endif

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private func backdropScrimAlpha(isSplit: Bool) -> Double {
        if isSplit {
            return PrismFullPlayContrast.lyricsScrimAlpha * 0.72
        }
        switch currentPage {
        case 0: return PrismFullPlayContrast.queueScrimAlpha
        case 2: return PrismFullPlayContrast.lyricsScrimAlpha
        default: return 0.0
        }
    }

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let globalFrame = proxy.frame(in: .global)
            #if canImport(UIKit)
            let winInsets = Self.keyWindowSafeAreaInsets()
            let winBounds = Self.keyWindowBounds()
            let winHeight = winBounds.height
            #else
            let winInsets = (top: CGFloat(0), bottom: CGFloat(0), left: CGFloat(0), right: CGFloat(0))
            let winBounds = CGRect.zero
            let winHeight: CGFloat = 0
            #endif
            let neededTopInset = max(0, max(proxy.safeAreaInsets.top, winInsets.top) - globalFrame.minY)
            let topInset = neededTopInset + FullPlayLayoutMetrics.topBreathingPadding
            let neededBottomInset: CGFloat = winHeight > 0
                ? max(0, max(proxy.safeAreaInsets.bottom, winInsets.bottom) - max(0, winHeight - globalFrame.maxY))
                : 0
            let bottomInset = neededBottomInset
            let neededLeadingInset = max(0, max(proxy.safeAreaInsets.leading, winInsets.left) - globalFrame.minX)
            let neededTrailingInset: CGFloat = winBounds.width > 0
                ? max(0, max(proxy.safeAreaInsets.trailing, winInsets.right) - max(0, winBounds.width - globalFrame.maxX))
                : 0
            let isWide = size.width >= 560 && size.width > size.height
            let horizontalInset: CGFloat = isWide ? max(neededLeadingInset, neededTrailingInset) : 0
            let isSplit = isWide && wideSplitOptIn
            let dismissThreshold = min(116, size.height * 0.28)
            let pullProgress = min(max(pullOffset / max(size.height, 1), 0), 1)
            let pageHeight = max(size.height - topInset - bottomInset - FullPlayLayoutMetrics.headerHeight, 300)

            VStack(spacing: 0) {
                topHeader(isSplit: isSplit, isWide: isWide, dismissThreshold: dismissThreshold)
                    .padding(.top, topInset)

                if isSplit {
                    HStack(spacing: 0) {
                        coverPage(
                            compact: true,
                            containerSize: CGSize(width: max(size.width - horizontalInset * 2, 240) * 0.49, height: max(pageHeight, 260)),
                            bottomInset: bottomInset,
                            dismissThreshold: dismissThreshold
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if !deferSecondaryPages {
                            WordLyricView(isActivePage: true) {
                                openLyricTools()
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.bottom, bottomInset)
                        }
                    }
                } else if deferSecondaryPages {
                    // Ultra-lightweight Frame-0 Cover layout during `.opening` zoom flight:
                    // exact same frame & geometry as TabView page 1, ZERO UIPageViewController / Queue / Lyrics hitch!
                    coverPage(
                        compact: false,
                        containerSize: CGSize(width: max(size.width - horizontalInset * 2, 240), height: pageHeight),
                        bottomInset: bottomInset,
                        dismissThreshold: dismissThreshold
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TabView(selection: $currentPage) {
                        queuePage(bottomInset: bottomInset)
                            .tag(0)

                        coverPage(
                            compact: false,
                            containerSize: CGSize(width: max(size.width - horizontalInset * 2, 240), height: pageHeight),
                            bottomInset: bottomInset,
                            dismissThreshold: dismissThreshold
                        )
                        .tag(1)

                        WordLyricView(isActivePage: currentPage == 2) {
                            openLyricTools()
                        }
                        .padding(.bottom, bottomInset)
                        .tag(2)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .padding(.horizontal, horizontalInset)
            .frame(width: size.width, height: size.height)
            .background {
                // Full edge-to-edge Metal-accelerated fluid backdrop ONLY ignores safe area
                // so the Dynamic Island & home indicator are bathed in fluid color while topHeader stays below status bar!
                AmbientFluidBackdrop(
                    mesh: appState.fullPlayMesh,
                    movingAllowed: !isPulling && !deferSecondaryPages && chromeOpacity > 0.9,
                    scrimAlpha: backdropScrimAlpha(isSplit: isSplit),
                    landscape: isWide
                )
                .ignoresSafeArea()
                .modifier(PullDownCornerClipModifier(isPullingDown: pullOffset > 2))
                .animation(animate ? .easeInOut(duration: 0.28) : nil, value: currentPage)
            }
            .offset(y: pullOffset)
            .opacity(chromeOpacity * (1.0 - Double(pullProgress) * 0.16))
            .onChange(of: isWide) { _, wide in
                if !wide { wideSplitOptIn = false }
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            seedPresentedTrackIfNeeded()
        }
        .onChange(of: appState.playbackState.currentTrack?.id) { _, newId in
            handleTrackChange(to: newId)
        }
        .onChange(of: appState.fullPlayArtworkImage) { _, newImg in
            syncPresentedArtworkIfMatching(newImg)
        }
        .onChange(of: appState.fullPlayArtworkTrackId) { _, _ in
            syncPresentedArtworkIfMatching(appState.fullPlayArtworkImage)
        }
        .onChange(of: appState.playbackState.currentTrack?.title) { _, _ in
            syncPresentedMetadataForCurrentTrack()
        }
        .onChange(of: appState.playbackState.currentTrack?.artist) { _, _ in
            syncPresentedMetadataForCurrentTrack()
        }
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
                Button(PrismL10n.tr("10 段均衡器", "10-Band Equalizer")) {
                    showEqualizerSheet = true
                }
                Button(PrismL10n.tr("添加到歌单", "Add to playlist")) {
                    appState.activeSheet = .addToPlaylist(track: track)
                }
                Button(appState.isFavorite(track.id) ? PrismL10n.tr("取消收藏", "Remove favorite") : PrismL10n.tr("收藏", "Favorite")) {
                    appState.toggleFavorite(track)
                }
            } else {
                Button(PrismL10n.tr("10 段均衡器", "10-Band Equalizer")) {
                    showEqualizerSheet = true
                }
            }
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $showEqualizerSheet) {
            EqualizerView(isSheet: true)
                .environmentObject(appState)
                .environment(\.prismColors, PrismPaletteColors.dark)
                .environment(\.colorScheme, .dark)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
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
                    appState.playQueueIndex(idx)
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

    private static func displayTitle(for track: PlaybackTrack?) -> String {
        if let title = track?.title, !title.isEmpty { return title }
        return PrismL10n.tr("未知曲目", "Unknown track")
    }

    private func resolveImmediateImage(for track: PlaybackTrack?) -> UIImage? {
        guard let track else { return nil }
        if appState.fullPlayArtworkTrackId == track.id, let loaded = appState.fullPlayArtworkImage {
            return loaded
        }
        return PrismArtworkLoader.shared.cachedImageInMemory(
            uri: appState.resolvedArtworkURI(for: track),
            targetPixelSize: 512,
            revision: appState.artworkRevision,
            allowSmallerFallback: true
        )
    }

    private func seedPresentedTrackIfNeeded() {
        guard presentedTrackId == nil else { return }
        let track = appState.playbackState.currentTrack
        presentedTrackId = track?.id
        presentedImage = resolveImmediateImage(for: track)
        presentedTitle = Self.displayTitle(for: track)
        presentedArtist = track?.artist ?? ""
    }

    private func syncPresentedArtworkIfMatching(_ newImg: UIImage?) {
        guard let activeId = presentedTrackId else { return }
        if appState.fullPlayArtworkTrackId == activeId, let newImg {
            if presentedImage !== newImg {
                presentedImage = newImg
            }
        } else if appState.playbackState.currentTrack?.id == activeId,
                  appState.fullPlayArtworkImage == nil,
                  appState.fullPlayArtworkTrackId == nil {
            let currentUri = appState.resolvedArtworkURI(for: appState.playbackState.currentTrack) ?? ""
            if currentUri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && presentedImage != nil {
                presentedImage = nil
            }
        }
    }

    private func syncPresentedMetadataForCurrentTrack() {
        guard let track = appState.playbackState.currentTrack, track.id == presentedTrackId else { return }
        let updatedTitle = Self.displayTitle(for: track)
        let updatedArtist = track.artist
        if presentedTitle != updatedTitle { presentedTitle = updatedTitle }
        if presentedArtist != updatedArtist { presentedArtist = updatedArtist }
    }

    private func handleTrackChange(to newId: String?) {
        let newTrack = appState.playbackState.currentTrack
        let nextImage = resolveImmediateImage(for: newTrack)
        let nextTitle = Self.displayTitle(for: newTrack)
        let nextArtist = newTrack?.artist ?? ""

        guard let newId else {
            trackAnimToken &+= 1
            presentedTrackId = nil
            presentedImage = nil
            presentedTitle = nextTitle
            presentedArtist = nextArtist
            outgoingSeed = nil
            outgoingImage = nil
            coverProgress = 1.0
            titleProgress = 1.0
            return
        }

        guard let prevId = presentedTrackId, prevId != newId else {
            presentedTrackId = newId
            presentedImage = nextImage
            presentedTitle = nextTitle
            presentedArtist = nextArtist
            return
        }

        let sign: CGFloat = {
            switch appState.lastTrackTransitionDirection {
            case .forward: return 1.0
            case .backward: return -1.0
            case .neutral: return 0.0
            }
        }()
        trackAnimToken &+= 1
        let token = trackAnimToken

        // Atomically move presented* -> outgoing* and stage incoming Track B at progress = 0.0
        // so Frame 2 stays pixel-identical to Frame 0/1 (Cover A at offset 0, opacity 1; Cover B at opacity 0)
        // before a single smooth spring glides A out and B in!
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            outgoingSeed = prevId
            outgoingImage = presentedImage
            outgoingTitle = presentedTitle
            outgoingArtist = presentedArtist
            presentedTrackId = newId
            presentedImage = nextImage
            presentedTitle = nextTitle
            presentedArtist = nextArtist
            activeSlideSign = sign
            coverProgress = 0.0
            titleProgress = 0.0
        }

        DispatchQueue.main.async {
            guard trackAnimToken == token else { return }
            if animate {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    coverProgress = 1.0
                }
                withAnimation(.spring(response: 0.40, dampingFraction: 0.86).delay(0.035)) {
                    titleProgress = 1.0
                } completion: {
                    guard trackAnimToken == token else { return }
                    var endTx = Transaction()
                    endTx.disablesAnimations = true
                    withTransaction(endTx) {
                        outgoingSeed = nil
                        outgoingImage = nil
                    }
                }
            } else {
                withAnimation(.easeInOut(duration: 0.18)) {
                    coverProgress = 1.0
                    titleProgress = 1.0
                } completion: {
                    guard trackAnimToken == token else { return }
                    var endTx = Transaction()
                    endTx.disablesAnimations = true
                    withTransaction(endTx) {
                        outgoingSeed = nil
                        outgoingImage = nil
                    }
                }
            }
        }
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

    private func triggerAtomicDismiss() {
        guard !hasTriggeredDismiss else { return }
        hasTriggeredDismiss = true
        onDismiss(pullOffset, currentPage)
    }

    // MARK: - Top Header Bar

    private func topHeader(isSplit: Bool, isWide: Bool, dismissThreshold: CGFloat) -> some View {
        ZStack {
            VerticalPullDownGestureView(
                onChanged: { translationY in
                    isPulling = true
                    pullOffset = max(0, translationY)
                },
                onEnded: { translationY, velocityY in
                    isPulling = false
                    let shouldDismiss = translationY >= dismissThreshold
                        || (translationY >= dismissThreshold * 0.35 && velocityY >= 820)
                    if shouldDismiss {
                        triggerAtomicDismiss()
                    } else {
                        withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.84) : nil) {
                            pullOffset = 0
                        }
                    }
                },
                onCancelled: {
                    isPulling = false
                    withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.84) : nil) {
                        pullOffset = 0
                    }
                }
            )

            HStack {
                PrismGlassIconButton(
                    systemName: currentPage == 1 || isSplit ? "chevron.down" : "chevron.left",
                    accessibilityLabel: PrismL10n.tr("返回", "Back"),
                    tint: .white,
                    useGlass: true,
                    glassKind: .mediaOverlay
                ) {
                    if !isSplit && currentPage != 1 {
                        withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.86) : nil) {
                            currentPage = 1
                        }
                    } else {
                        triggerAtomicDismiss()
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
                if currentPage == 0 {
                    Text(PrismL10n.tr("播放队列", "Up Next"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                } else {
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { dot in
                            let active = dot == currentPage
                            Capsule()
                                .fill(Color.white.opacity(active ? 0.92 : 0.30))
                                .frame(width: active ? 18 : 5, height: 4)
                        }
                    }
                    .animation(animate ? .spring(response: 0.28, dampingFraction: 0.82) : nil, value: currentPage)
                    .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    // MARK: - Cover Page

    private func coverPage(
        compact: Bool,
        containerSize: CGSize,
        bottomInset: CGFloat,
        dismissThreshold: CGFloat
    ) -> some View {
        let track = appState.playbackState.currentTrack
        let artSize = FullPlayLayoutMetrics.coverSize(containerSize: containerSize, compact: compact)

        return VStack(spacing: compact ? 10 : 18) {
            Spacer(minLength: 4)

            ZStack {
                VerticalPullDownGestureView(
                    onChanged: { translationY in
                        isPulling = true
                        pullOffset = max(0, translationY)
                    },
                    onEnded: { translationY, velocityY in
                        isPulling = false
                        let shouldDismiss = translationY >= dismissThreshold
                            || (translationY >= dismissThreshold * 0.35 && velocityY >= 820)
                        if shouldDismiss {
                            triggerAtomicDismiss()
                        } else {
                            withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.84) : nil) {
                                pullOffset = 0
                            }
                        }
                    },
                    onCancelled: {
                        isPulling = false
                        withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.84) : nil) {
                            pullOffset = 0
                        }
                    }
                )

                let hasPresented = (presentedTrackId != nil)
                let trackIdentity = presentedTrackId ?? track?.id ?? "PrismFlow"
                let currentImage: UIImage? = hasPresented ? presentedImage : resolveImmediateImage(for: track)
                let currentTitle = hasPresented ? presentedTitle : Self.displayTitle(for: track)
                let currentArtist = hasPresented ? presentedArtist : (track?.artist ?? "")
                let isSwitching = (outgoingSeed != nil)
                let coverOffsetIn: CGFloat = isSwitching ? (activeSlideSign * 44.0 * (1.0 - coverProgress)) : 0
                let coverOffsetOut: CGFloat = -activeSlideSign * 44.0 * coverProgress
                let coverScaleIn: CGFloat = isSwitching ? (0.90 + 0.10 * coverProgress) : 1.0
                let coverScaleOut: CGFloat = 1.0 - 0.10 * coverProgress
                let titleOffsetIn: CGFloat = isSwitching ? (activeSlideSign * 18.0 * (1.0 - titleProgress)) : 0
                let titleOffsetOut: CGFloat = -activeSlideSign * 18.0 * titleProgress

                VStack(spacing: compact ? 10 : 20) {
                    // Stationary outer frame emits PrismFullPlayCoverFrameKey cleanly while outgoing & incoming
                    // layers glide strictly in opposite directions even on rapid Next -> Prev reversals!
                    ZStack {
                        if let outSeed = outgoingSeed {
                            FullPlayArtworkView(
                                image: outgoingImage,
                                seed: outSeed,
                                cornerRadius: 18
                            )
                            .offset(x: animate ? coverOffsetOut : 0)
                            .scaleEffect(animate ? coverScaleOut : 1.0)
                            .opacity(Double(max(0, 1.0 - coverProgress)))
                        }

                        FullPlayArtworkView(
                            image: currentImage,
                            seed: trackIdentity,
                            cornerRadius: 18
                        )
                        .offset(x: animate ? coverOffsetIn : 0)
                        .scaleEffect(animate ? coverScaleIn : 1.0)
                        .opacity(isSwitching ? Double(min(max(coverProgress, 0), 1)) : 1.0)
                    }
                    .frame(width: artSize, height: artSize)
                    .opacity(hideArtwork ? 0 : 1)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: PrismFullPlayCoverFrameKey.self,
                                value: (!isPulling && abs(pullOffset) < 0.5)
                                    ? geo.frame(in: .global)
                                    : .zero
                            )
                        }
                    )
                    .allowsHitTesting(false)

                    ZStack {
                        if outgoingSeed != nil {
                            VStack(spacing: 4) {
                                Text(outgoingTitle)
                                    .font(.system(size: compact ? 21 : 26, weight: .bold))
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)

                                if !outgoingArtist.isEmpty {
                                    Text(outgoingArtist)
                                        .font(.system(size: compact ? 13 : 16, weight: .medium))
                                        .foregroundStyle(Color.white.opacity(0.84))
                                        .lineLimit(1)
                                }
                            }
                            .offset(x: animate ? titleOffsetOut : 0)
                            .opacity(Double(max(0, 1.0 - titleProgress)))
                        }

                        VStack(spacing: 4) {
                            Text(currentTitle)
                                .font(.system(size: compact ? 21 : 26, weight: .bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)

                            if !currentArtist.isEmpty {
                                Text(currentArtist)
                                    .font(.system(size: compact ? 13 : 16, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.84))
                                    .lineLimit(1)
                            }
                        }
                        .offset(x: animate ? titleOffsetIn : 0)
                        .opacity(isSwitching ? Double(min(max(titleProgress, 0), 1)) : 1.0)
                    }
                    .padding(.horizontal, 12)
                    .opacity(controlsOpacity)
                    .allowsHitTesting(false)
                }
            }

            Group {
                FullPlayProgressScrubberContainer(
                    trackId: track?.id ?? "",
                    fallbackDurationMs: track?.durationMs ?? 0,
                    canSeek: appState.playbackState.canSeek && !appState.radioState.active,
                    isLive: appState.radioState.active,
                    surfaceLuminance: appState.fullPlayMesh.surfaceLuminance
                ) { targetMs in
                    appState.seek(to: targetMs)
                }

                transportRow(compact: compact)

                HStack(spacing: 32) {
                    Button {
                        withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.86) : nil) {
                            currentPage = 0
                        }
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(PrismPressScaleButtonStyle())
                    .accessibilityLabel(PrismL10n.tr("播放队列", "Up Next"))

                    if deferSecondaryPages {
                        // Avoid synchronous AVRoutePickerView CoreMedia query (~10ms) on Frame 0 of .opening!
                        Image(systemName: "airplayaudio")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .frame(width: 44, height: 44)
                    } else {
                        AirPlayRoutePickerView(tintColor: .white)
                            .frame(width: 44, height: 44)
                    }

                    Button {
                        withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.86) : nil) {
                            currentPage = 2
                        }
                    } label: {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(PrismPressScaleButtonStyle())
                    .accessibilityLabel(PrismL10n.tr("歌词", "Lyrics"))
                }

                if let error = appState.playbackState.error, !error.isEmpty {
                    VStack(spacing: 4) {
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
            .opacity(controlsOpacity)

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, max(bottomInset, 12))
    }

    // MARK: - Transport Row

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

    private func queuePage(bottomInset: CGFloat) -> some View {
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
                        let queueItems = appState.playbackState.queue.enumerated().map {
                            QueueRowItem(offset: $0.offset, track: $0.element)
                        }
                        ForEach(queueItems) { row in
                            let index = row.offset
                            let track = row.track
                            let isCurrent = index == appState.playbackState.currentIndex
                            HStack(spacing: 12) {
                                Button {
                                    appState.playQueueIndex(index)
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkImageView(
                                            uri: appState.resolvedOnlineCovers[track.id] ?? track.artworkUri,
                                            cornerRadius: 8,
                                            variantSeed: track.id,
                                            revision: appState.artworkRevision,
                                            targetPixelSize: 256,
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

            if let current = appState.playbackState.currentTrack {
                HStack(spacing: 10) {
                    ArtworkImageView(
                        uri: appState.resolvedOnlineCovers[current.id] ?? current.artworkUri,
                        cornerRadius: 8,
                        variantSeed: current.id,
                        revision: appState.artworkRevision,
                        targetPixelSize: 256,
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
                .padding(.top, 8)
                .padding(.bottom, max(bottomInset, 10))
                .background(Color.black.opacity(0.24))
            }
        }
    }
}

// MARK: - Queue Row Identity (Prevents Stale Artwork Cell Reuse on Reorder)

private struct QueueRowItem: Identifiable {
    let offset: Int
    let track: PlaybackTrack
    var id: String { "\(offset)|\(track.id)" }
}

// MARK: - Conditional Pull-Down Rounded Top Corners (Zero Safe-Area Clipping at Rest)

private struct PullDownCornerClipModifier: ViewModifier {
    let isPullingDown: Bool

    func body(content: Content) -> some View {
        if isPullingDown {
            content.clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        } else {
            content
        }
    }
}

// MARK: - Strictly Vertical-Only UIPanGestureRecognizer (Window Reference Frame — Zero Offset Oscillation!)

private struct VerticalPullDownGestureView: UIViewRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void
    let onCancelled: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChanged: onChanged, onEnded: onEnded, onCancelled: onCancelled)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.onCancelled = onCancelled
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onChanged: (CGFloat) -> Void
        var onEnded: (CGFloat, CGFloat) -> Void
        var onCancelled: () -> Void

        init(
            onChanged: @escaping (CGFloat) -> Void,
            onEnded: @escaping (CGFloat, CGFloat) -> Void,
            onCancelled: @escaping () -> Void
        ) {
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onCancelled = onCancelled
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else {
                return false
            }
            let ref = view.window ?? view.superview ?? view
            let velocity = pan.velocity(in: ref)
            let translation = pan.translation(in: ref)
            return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.5 && translation.y >= 0
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            // Always measure in the stationary window reference frame so `.offset(y: pullOffset)`
            // never feeds back into `pan.translation(in:)` and causes 120Hz oscillation!
            let ref = view.window ?? view.superview ?? view
            let translation = pan.translation(in: ref)
            let velocity = pan.velocity(in: ref)
            switch pan.state {
            case .began, .changed:
                onChanged(max(0, translation.y))
            case .ended:
                onEnded(max(0, translation.y), velocity.y)
            case .cancelled, .failed:
                onCancelled()
            default:
                break
            }
        }
    }
}

// MARK: - Isolated 200ms Progress Scrubber Container

private struct FullPlayProgressScrubberContainer: View {
    @EnvironmentObject private var progressState: PlaybackProgressState

    let trackId: String
    let fallbackDurationMs: Int64
    let canSeek: Bool
    let isLive: Bool
    let surfaceLuminance: Double
    let onSeek: (Int64) -> Void

    var body: some View {
        FullPlaySeekBarView(
            trackId: trackId,
            positionMs: progressState.positionMs,
            durationMs: progressState.durationMs > 0 ? progressState.durationMs : fallbackDurationMs,
            canSeek: canSeek,
            isLive: isLive,
            surfaceLuminance: surfaceLuminance,
            onSeek: onSeek
        )
    }
}

// MARK: - Expandable Tactile Playback Seek Bar

private struct FullPlaySeekBarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let trackId: String
    let positionMs: Int64
    let durationMs: Int64
    let canSeek: Bool
    let isLive: Bool
    let surfaceLuminance: Double
    let onSeek: (Int64) -> Void

    @GestureState private var isGestureActive = false
    @State private var dragFraction: Double?

    private var isDragging: Bool {
        isGestureActive && dragFraction != nil
    }

    private var showsProgress: Bool {
        durationMs > 0 && !isLive
    }

    private var activeFraction: Double {
        if let dragFraction, isGestureActive { return dragFraction }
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
                        .updating($isGestureActive) { _, state, _ in
                            state = true
                        }
                        .onChanged { value in
                            guard canSeek, showsProgress else { return }
                            dragFraction = min(max(Double(value.location.x / width), 0), 1)
                        }
                        .onEnded { value in
                            defer { dragFraction = nil }
                            guard canSeek, showsProgress else { return }
                            let finalFraction = min(max(Double(value.location.x / width), 0), 1)
                            onSeek(Int64((finalFraction * Double(durationMs)).rounded()))
                        }
                )
            }
            .frame(height: 36)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78), value: isDragging)
            .accessibilityLabel(PrismL10n.tr("播放进度", "Playback position"))
            .onChange(of: trackId) { _, _ in
                dragFraction = nil
            }
            .onChange(of: isGestureActive) { _, active in
                if !active {
                    dragFraction = nil
                }
            }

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
