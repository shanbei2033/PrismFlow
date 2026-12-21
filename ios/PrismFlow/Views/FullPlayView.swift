import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Deterministic Shared FullPlay Cover Layout Metrics

public struct FullPlayCoverLayout: Equatable, Sendable {
    public let coverSize: CGFloat
    public let topPadding: CGFloat
    public let coverRect: CGRect
}

public enum FullPlayLayoutMetrics {
    public static let headerHeight: CGFloat = 54
    public static let topBreathingPadding: CGFloat = 6

    public static func coverSize(containerSize: CGSize, compact: Bool) -> CGFloat {
        let reserved: CGFloat = compact ? 236 : 356
        return min(
            max(min(containerSize.height - reserved, containerSize.width - 48), 160),
            368
        )
    }

    /// Deterministic shared layout used identically by `PrismFlowApp` (Frame-0 Hero Cover Flight)
    /// and `FullPlayView.coverPage` (zero flexible top Spacer -> 0.00pt exact across SE, Pro & Pro Max!).
    public static func coverLayout(in rootSize: CGSize, compact: Bool = false) -> FullPlayCoverLayout {
        let headerTotal = topBreathingPadding + headerHeight
        let pageHeight = max(rootSize.height - headerTotal, 300)
        let artSize = coverSize(containerSize: CGSize(width: rootSize.width, height: pageHeight), compact: compact)
        let fixedBelowCover: CGFloat = compact ? 236 : 348
        let topPadding = max(8, min(36, (pageHeight - artSize - fixedBelowCover) * 0.42))
        let x = (rootSize.width - artSize) * 0.5
        let y = headerTotal + topPadding
        return FullPlayCoverLayout(
            coverSize: artSize,
            topPadding: topPadding,
            coverRect: CGRect(x: x, y: y, width: artSize, height: artSize)
        )
    }

    public static func estimatedCoverRect(in rootSize: CGSize) -> CGRect {
        coverLayout(in: rootSize, compact: false).coverRect
    }
}

// MARK: - Isolated 120Hz Pull-Down Model & Modifier (0 FullPlayView.body Re-Evals While Dragging!)

@MainActor
@Observable
private final class FullPlayPullModel {
    var offset: CGFloat = 0
    var isPulling: Bool = false
    var hasTriggeredDismiss: Bool = false
}

private struct FullPlayPullTransformModifier: ViewModifier {
    let model: FullPlayPullModel

    func body(content: Content) -> some View {
        let y = model.offset
        content
            .clipShape(RoundedRectangle(cornerRadius: y > 2 ? 32 : 0, style: .continuous))
            .offset(y: y)
            .ignoresSafeArea()
    }
}

public struct FullPlayPullContainer: View {
    public let hideArtwork: Bool
    public let chromeOpacity: Double
    public let hasSettledOpen: Bool
    public let externalSafeAreaInsets: EdgeInsets
    public let onDismiss: (_ pullOffsetY: CGFloat, _ activePage: Int) -> Void

    @State private var pullModel = FullPlayPullModel()

    public init(
        hideArtwork: Bool = false,
        chromeOpacity: Double = 1.0,
        hasSettledOpen: Bool = true,
        externalSafeAreaInsets: EdgeInsets = EdgeInsets(),
        onDismiss: @escaping (_ pullOffsetY: CGFloat, _ activePage: Int) -> Void
    ) {
        self.hideArtwork = hideArtwork
        self.chromeOpacity = chromeOpacity
        self.hasSettledOpen = hasSettledOpen
        self.externalSafeAreaInsets = externalSafeAreaInsets
        self.onDismiss = onDismiss
    }

    public var body: some View {
        FullPlayView(
            hideArtwork: hideArtwork,
            chromeOpacity: chromeOpacity,
            hasSettledOpen: hasSettledOpen,
            externalSafeAreaInsets: externalSafeAreaInsets,
            pullModel: pullModel,
            onDismiss: onDismiss
        )
        .modifier(FullPlayPullTransformModifier(model: pullModel))
    }
}

// MARK: - Full Play View (Structurally Stable TabView Pager + Strictly Vertical UIPanGestureRecognizer + Safe-Area Header)

public struct FullPlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @Environment(\.prismColors) private var appColors
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    public let hideArtwork: Bool
    public let chromeOpacity: Double
    public let hasSettledOpen: Bool
    public let externalSafeAreaInsets: EdgeInsets
    private let pullModel: FullPlayPullModel
    public let onDismiss: (_ pullOffsetY: CGFloat, _ activePage: Int) -> Void

    /// 0 = Queue, 1 = Cover, 2 = Lyrics
    @State private var currentPage: Int = 1
    @State private var wideSplitOptIn: Bool = false
    @State private var showMoreMenu: Bool = false
    @State private var pendingMoreAction: (() -> Void)?
    @State private var showEqualizerSheet: Bool = false
    @State private var queueActionIndex: Int?

    // Staggered sibling mounts after .open settles (zero t=400ms hitch, zero TabView recreation!)
    @State private var mountAirPlayPicker: Bool = false
    @State private var mountQueuePage: Bool = false
    @State private var mountLyricsPage: Bool = false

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

    fileprivate init(
        hideArtwork: Bool = false,
        chromeOpacity: Double = 1.0,
        hasSettledOpen: Bool = true,
        externalSafeAreaInsets: EdgeInsets = EdgeInsets(),
        pullModel: FullPlayPullModel,
        onDismiss: @escaping (_ pullOffsetY: CGFloat, _ activePage: Int) -> Void
    ) {
        self.hideArtwork = hideArtwork
        self.chromeOpacity = chromeOpacity
        self.hasSettledOpen = hasSettledOpen
        self.externalSafeAreaInsets = externalSafeAreaInsets
        self.pullModel = pullModel
        self.onDismiss = onDismiss
    }

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private func handlePullChanged(_ translationY: CGFloat) {
        if !pullModel.isPulling {
            pullModel.isPulling = true
        }
        pullModel.offset = max(0, translationY)
    }

    private func handlePullEnded(translationY: CGFloat, velocityY: CGFloat, dismissThreshold: CGFloat) {
        pullModel.isPulling = false
        let shouldDismiss = translationY >= dismissThreshold
            || (translationY >= dismissThreshold * 0.35 && velocityY >= 820)
        if shouldDismiss {
            triggerAtomicDismiss()
        } else {
            withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.84) : nil) {
                pullModel.offset = 0
            }
        }
    }

    private func handlePullCancelled() {
        pullModel.isPulling = false
        withAnimation(animate ? .spring(response: 0.32, dampingFraction: 0.84) : nil) {
            pullModel.offset = 0
        }
    }

    private func scheduleStaggeredSecondaryMounts() {
        guard hasSettledOpen else { return }
        if !mountAirPlayPicker {
            DispatchQueue.main.async {
                mountAirPlayPicker = true
            }
        }
        if !mountQueuePage {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) {
                mountQueuePage = true
            }
        }
        if !mountLyricsPage {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.095) {
                mountLyricsPage = true
            }
        }
    }

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // Use externalSafeAreaInsets directly (zero UIApplication scan, zero globalFrame.minY
            // mid-drag inset shrink, and exact 0.00pt match with PrismRootShellView's rootProxy.size!)
            let neededTopInset = max(proxy.safeAreaInsets.top, externalSafeAreaInsets.top)
            let topInset = neededTopInset + FullPlayLayoutMetrics.topBreathingPadding
            let bottomInset = max(proxy.safeAreaInsets.bottom, externalSafeAreaInsets.bottom)
            let neededLeadingInset = max(proxy.safeAreaInsets.leading, externalSafeAreaInsets.leading)
            let neededTrailingInset = max(proxy.safeAreaInsets.trailing, externalSafeAreaInsets.trailing)
            let isWide = size.width >= 560 && size.width > size.height
            let horizontalInset: CGFloat = isWide ? max(neededLeadingInset, neededTrailingInset) : 0
            let isSplit = isWide && wideSplitOptIn
            let dismissThreshold = min(116, size.height * 0.28)
            let safeContentHeight = max(size.height - neededTopInset - bottomInset, 300)
            let safeContentWidth = max(size.width - horizontalInset * 2, 240)

            VStack(spacing: 0) {
                topHeader(isSplit: isSplit, isWide: isWide, dismissThreshold: dismissThreshold)
                    .padding(.top, topInset)
                    .opacity(chromeOpacity)

                if isSplit {
                    HStack(spacing: 0) {
                        coverPage(
                            compact: true,
                            rootSize: CGSize(width: safeContentWidth * 0.49, height: safeContentHeight),
                            bottomInset: bottomInset,
                            dismissThreshold: dismissThreshold
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if mountLyricsPage || hasSettledOpen {
                            WordLyricView(isActivePage: true) {
                                openLyricTools()
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.bottom, bottomInset)
                            .opacity(chromeOpacity)
                        }
                    }
                } else {
                    // Structurally stable TabView from Frame 0 (zero t=400ms coverPage destruction/recreation!);
                    // secondary pages (.tag(0) Queue & .tag(2) Lyrics) mount lazily across staggered runloop ticks.
                    TabView(selection: $currentPage) {
                        Group {
                            if mountQueuePage || currentPage == 0 {
                                queuePage(bottomInset: bottomInset)
                                    .opacity(chromeOpacity)
                            } else {
                                Color.clear
                            }
                        }
                        .tag(0)

                        coverPage(
                            compact: false,
                            rootSize: CGSize(width: safeContentWidth, height: safeContentHeight),
                            bottomInset: bottomInset,
                            dismissThreshold: dismissThreshold
                        )
                        .tag(1)

                        Group {
                            if mountLyricsPage || currentPage == 2 {
                                WordLyricView(isActivePage: currentPage == 2) {
                                    openLyricTools()
                                }
                                .padding(.bottom, bottomInset)
                                .opacity(chromeOpacity)
                            } else {
                                Color.clear
                            }
                        }
                        .tag(2)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .padding(.horizontal, horizontalInset)
            .frame(width: size.width, height: size.height)
            .background {
                // Full edge-to-edge Apple Music-style organic flowing silk artwork + accent glow backdrop
                AmbientFluidBackdrop(
                    mesh: uiState.fullPlayMesh,
                    silkImage: uiState.fullPlaySilkImage,
                    movingAllowed: hasSettledOpen && !pullModel.isPulling && chromeOpacity > 0.99,
                    scrimAlpha: 0.0,
                    landscape: isWide
                )
                .ignoresSafeArea()
                .opacity(chromeOpacity)
            }
            .onChange(of: isWide) { _, wide in
                if !wide { wideSplitOptIn = false }
            }
            .onChange(of: isSplit) { _, split in
                appActions?.setLyricsPageActive(split || currentPage == 2)
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            seedPresentedTrackIfNeeded()
            appActions?.setLyricsPageActive(currentPage == 2 || wideSplitOptIn)
            if hasSettledOpen {
                scheduleStaggeredSecondaryMounts()
            }
        }
        .onDisappear {
            appActions?.setLyricsPageActive(false)
        }
        .onChange(of: hasSettledOpen) { _, settled in
            if settled {
                scheduleStaggeredSecondaryMounts()
            }
        }
        .onChange(of: currentPage) { _, page in
            if page == 0 && !mountQueuePage { mountQueuePage = true }
            if page == 2 && !mountLyricsPage { mountLyricsPage = true }
            appActions?.setLyricsPageActive(page == 2 || wideSplitOptIn)
        }
        .onChange(of: uiState.currentTrackId) { _, newId in
            handleTrackChange(to: newId)
        }
        .onChange(of: uiState.fullPlayArtworkImage) { _, newImg in
            syncPresentedArtworkIfMatching(newImg)
        }
        .onChange(of: uiState.fullPlayArtworkTrackId) { _, _ in
            syncPresentedArtworkIfMatching(uiState.fullPlayArtworkImage)
        }
        .onChange(of: uiState.playbackState.currentTrack?.title) { _, _ in
            syncPresentedMetadataForCurrentTrack()
        }
        .onChange(of: uiState.playbackState.currentTrack?.artist) { _, _ in
            syncPresentedMetadataForCurrentTrack()
        }
        .sheet(isPresented: $showMoreMenu, onDismiss: {
            let nextAction = pendingMoreAction
            pendingMoreAction = nil
            nextAction?()
        }) {
            let sheetColors = appColors
            let sheetScheme: ColorScheme = sheetColors.isDark ? .dark : .light
            if let app = appActions {
                PlaybackOptionsSheet(
                    track: currentCatalogTrack,
                    isRadioActive: uiState.radioState.active,
                    isAppleMusicCompanion: uiState.playbackState.isAppleMusicCompanion,
                    onDeferredAction: { action in
                        pendingMoreAction = action
                        showMoreMenu = false
                    },
                    onOpenEqualizer: { showEqualizerSheet = true }
                )
                .environment(uiState)
                .environment(\.prismApp, app)
                .environmentObject(app)
                .environment(\.prismColors, sheetColors)
                .environment(\.colorScheme, sheetScheme)
                .preferredColorScheme(sheetScheme)
                .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
                .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
            }
        }
        .sheet(isPresented: $showEqualizerSheet) {
            let sheetColors = appColors
            let sheetScheme: ColorScheme = sheetColors.isDark ? .dark : .light
            if let app = appActions {
                EqualizerView(isSheet: true)
                    .environmentObject(app)
                    .environment(\.prismColors, sheetColors)
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            } else {
                EqualizerView(isSheet: true)
                    .environment(\.prismColors, sheetColors)
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        }
        .confirmationDialog(
            queueActionTrackTitle,
            isPresented: Binding(
                get: { queueActionIndex != nil },
                set: { if !$0 { queueActionIndex = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let idx = queueActionIndex,
               !uiState.playbackState.isAppleMusicCompanion,
               uiState.playbackState.queue.indices.contains(idx) {
                Button(PrismL10n.tr("播放", "Play")) {
                    appActions?.playQueueIndex(idx)
                }
                if idx > 0 {
                    Button(PrismL10n.tr("上移", "Move up")) {
                        appActions?.playbackEngine.moveQueueItem(from: idx, to: idx - 1)
                    }
                }
                if idx + 1 < uiState.playbackState.queue.count {
                    Button(PrismL10n.tr("下移", "Move down")) {
                        appActions?.playbackEngine.moveQueueItem(from: idx, to: idx + 1)
                    }
                }
                Button(PrismL10n.tr("从队列移除", "Remove from queue"), role: .destructive) {
                    appActions?.playbackEngine.removeFromQueue(at: idx)
                }
            }
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
        }
    }

    private var currentCatalogTrack: CatalogTrack? {
        guard let cur = uiState.playbackState.currentTrack else { return nil }
        return appActions?.snapshot.tracks.first(where: { $0.id == cur.id }) ?? cur.toCatalogTrack()
    }

    private static func displayTitle(for track: PlaybackTrack?) -> String {
        if let title = track?.title, !title.isEmpty { return title }
        return PrismL10n.tr("未知曲目", "Unknown track")
    }

    private func resolveImmediateImage(for track: PlaybackTrack?) -> UIImage? {
        guard let track else { return nil }
        if uiState.fullPlayArtworkTrackId == track.id, let loaded = uiState.fullPlayArtworkImage {
            return loaded
        }
        return PrismArtworkLoader.shared.cachedImageInMemory(
            uri: appActions?.resolvedArtworkURI(for: track) ?? track.artworkUri,
            targetPixelSize: 1024,
            revision: uiState.artworkRevision,
            allowSmallerFallback: true
        )
    }

    private func seedPresentedTrackIfNeeded() {
        guard presentedTrackId == nil else { return }
        let track = uiState.playbackState.currentTrack
        presentedTrackId = track?.id
        presentedImage = resolveImmediateImage(for: track)
        presentedTitle = Self.displayTitle(for: track)
        presentedArtist = track?.artist ?? ""
    }

    private func syncPresentedArtworkIfMatching(_ newImg: UIImage?) {
        guard let activeId = presentedTrackId else { return }
        if uiState.fullPlayArtworkTrackId == activeId, let newImg {
            if presentedImage !== newImg {
                presentedImage = newImg
            }
        } else if uiState.playbackState.currentTrack?.id == activeId,
                  uiState.fullPlayArtworkImage == nil,
                  uiState.fullPlayArtworkTrackId == nil {
            let currentUri = appActions?.resolvedArtworkURI(for: uiState.playbackState.currentTrack) ?? ""
            if currentUri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && presentedImage != nil {
                presentedImage = nil
            }
        }
    }

    private func syncPresentedMetadataForCurrentTrack() {
        guard let track = uiState.playbackState.currentTrack, track.id == presentedTrackId else { return }
        let updatedTitle = Self.displayTitle(for: track)
        let updatedArtist = track.artist
        if presentedTitle != updatedTitle { presentedTitle = updatedTitle }
        if presentedArtist != updatedArtist { presentedArtist = updatedArtist }
    }

    private func handleTrackChange(to newId: String?) {
        let newTrack = uiState.playbackState.currentTrack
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
            switch uiState.lastTrackTransitionDirection {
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
        guard let idx = queueActionIndex, uiState.playbackState.queue.indices.contains(idx) else {
            return PrismL10n.tr("队列选项", "Queue options")
        }
        return uiState.playbackState.queue[idx].title
    }

    private func openLyricTools() {
        guard let track = currentCatalogTrack else { return }
        appActions?.activeSheet = .lyricTools(track: track)
    }

    private func triggerAtomicDismiss() {
        guard !pullModel.hasTriggeredDismiss else { return }
        pullModel.hasTriggeredDismiss = true
        onDismiss(pullModel.offset, currentPage)
    }

    // MARK: - Top Header Bar

    private func topHeader(isSplit: Bool, isWide: Bool, dismissThreshold: CGFloat) -> some View {
        ZStack {
            VerticalPullDownGestureView(
                onChanged: { translationY in
                    handlePullChanged(translationY)
                },
                onEnded: { translationY, velocityY in
                    handlePullEnded(translationY: translationY, velocityY: velocityY, dismissThreshold: dismissThreshold)
                },
                onCancelled: {
                    handlePullCancelled()
                }
            )

            HStack {
                PrismGlassIconButton(
                    systemName: currentPage == 1 || isSplit ? "chevron.down" : "chevron.left",
                    accessibilityLabel: PrismL10n.tr("返回", "Back"),
                    tint: .white,
                    useGlass: true,
                    activateNativeGlass: hasSettledOpen,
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
                            activateNativeGlass: hasSettledOpen,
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
                        activateNativeGlass: hasSettledOpen,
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
        rootSize: CGSize,
        bottomInset: CGFloat,
        dismissThreshold: CGFloat
    ) -> some View {
        let track = uiState.playbackState.currentTrack
        let layout = FullPlayLayoutMetrics.coverLayout(in: rootSize, compact: compact)
        let artSize = layout.coverSize

        return VStack(spacing: compact ? 10 : 14) {
            let hasPresented = (presentedTrackId != nil)
            let trackIdentity = presentedTrackId ?? track?.id ?? "PrismFlow"
            let currentImage: UIImage? = hasPresented
                ? (presentedImage ?? resolveImmediateImage(for: track))
                : resolveImmediateImage(for: track)
            let currentTitle = hasPresented ? presentedTitle : Self.displayTitle(for: track)
            let currentArtist = hasPresented ? presentedArtist : (track?.artist ?? "")
            let isSwitching = (outgoingSeed != nil)
            let coverOffsetIn: CGFloat = isSwitching ? (activeSlideSign * 44.0 * (1.0 - coverProgress)) : 0
            let coverOffsetOut: CGFloat = -activeSlideSign * 44.0 * coverProgress
            let coverScaleIn: CGFloat = isSwitching ? (0.90 + 0.10 * coverProgress) : 1.0
            let coverScaleOut: CGFloat = 1.0 - 0.10 * coverProgress
            let titleOffsetIn: CGFloat = isSwitching ? (activeSlideSign * 18.0 * (1.0 - titleProgress)) : 0
            let titleOffsetOut: CGFloat = -activeSlideSign * 18.0 * titleProgress

            VStack(spacing: compact ? 10 : 16) {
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
                            value: (hasSettledOpen && !pullModel.isPulling)
                                ? geo.frame(in: .global)
                                : .zero
                        )
                    }
                )
                .allowsHitTesting(false)

                // Fixed-height Title+Artist slot so 1-line <-> 2-line switches NEVER shift cover/controls vertically!
                ZStack(alignment: .top) {
                    if outgoingSeed != nil {
                        VStack(spacing: 4) {
                            Text(outgoingTitle)
                                .font(.system(size: compact ? 21 : 25, weight: .bold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.88)

                            if !outgoingArtist.isEmpty {
                                Text(outgoingArtist)
                                    .font(.system(size: compact ? 13 : 16, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.84))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .offset(x: animate ? titleOffsetOut : 0)
                        .opacity(Double(max(0, 1.0 - titleProgress)))
                    }

                    VStack(spacing: 4) {
                        Text(currentTitle)
                            .font(.system(size: compact ? 21 : 25, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: Color.black.opacity(0.32), radius: 3, x: 0, y: 1.5)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.88)

                        if !currentArtist.isEmpty || uiState.isAppleMusicActive {
                            HStack(spacing: 5) {
                                if uiState.isAppleMusicActive {
                                    HStack(spacing: 3) {
                                        Image(systemName: "applelogo")
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("Apple Music")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.white.opacity(0.18)))
                                }
                                if !currentArtist.isEmpty {
                                    Text(currentArtist)
                                        .font(.system(size: compact ? 13 : 16, weight: .medium))
                                        .foregroundStyle(Color.white.opacity(0.88))
                                        .shadow(color: Color.black.opacity(0.28), radius: 2, x: 0, y: 1)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .offset(x: animate ? titleOffsetIn : 0)
                    .opacity(isSwitching ? Double(min(max(titleProgress, 0), 1)) : 1.0)
                }
                .frame(height: compact ? 58 : 80, alignment: .top)
                .padding(.horizontal, 12)
                .opacity(chromeOpacity)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, layout.topPadding)
            // Non-greedy .background pull-down zone spans header-to-title without ever altering layout height (0.00pt Hero handoff!)
            .background {
                VerticalPullDownGestureView(
                    onChanged: { translationY in
                        handlePullChanged(translationY)
                    },
                    onEnded: { translationY, velocityY in
                        handlePullEnded(translationY: translationY, velocityY: velocityY, dismissThreshold: dismissThreshold)
                    },
                    onCancelled: {
                        handlePullCancelled()
                    }
                )
            }

            Group {
                FullPlayProgressScrubberContainer(
                    trackId: track?.id ?? "",
                    fallbackDurationMs: track?.durationMs ?? 0,
                    radioDurationMs: uiState.radioState.durationMs,
                    canSeek: uiState.playbackState.canSeek && !uiState.radioState.active,
                    isLive: uiState.radioState.active,
                    surfaceLuminance: uiState.fullPlayMesh.surfaceLuminance
                ) { targetMs in
                    appActions?.seek(to: targetMs)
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

                    // Permanent crisp SF Symbol icon + zero-ghost .opacity(0.02) AVRoutePickerView overlay
                    // mounted after .open settles -> 0ms Frame-0 CoreMedia stall AND 0 visual swap flash!
                    ZStack {
                        Image(systemName: "airplayaudio")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .frame(width: 44, height: 44)
                            .accessibilityHidden(mountAirPlayPicker)

                        if mountAirPlayPicker {
                            AirPlayRoutePickerView(tintColor: .clear, activeTintColor: .clear)
                                .frame(width: 44, height: 44)
                                .opacity(0.02)
                                .accessibilityLabel(PrismL10n.tr("隔空播放与输出设备", "AirPlay and output routes"))
                        }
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

                if let error = uiState.playbackState.error, !error.isEmpty {
                    VStack(spacing: 4) {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(prismHex: 0xFFDFD9))
                            .multilineTextAlignment(.center)
                        Button(PrismL10n.tr("重试", "Retry")) {
                            appActions?.retryCurrentPlayback()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    }
                }
            }
            .offset(y: animate ? (1.0 - chromeOpacity) * 12.0 : 0)
            .opacity(chromeOpacity)

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, max(bottomInset, 12))
    }

    // MARK: - Transport Row

    private func transportRow(compact: Bool) -> some View {
        let isRadioActive = uiState.radioState.active
        let isAppleMusicCompanion = uiState.playbackState.isAppleMusicCompanion
        let hideModeControl = isRadioActive || isAppleMusicCompanion
        let mode = uiState.playbackState.mode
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
        let _ = uiState.favoriteIdsVersion
        let isFav = currentCatalogTrack.map { appActions?.isFavorite($0.id) ?? false } ?? false
        let playSize: CGFloat = compact ? 54 : 66

        return HStack {
            if hideModeControl {
                // Hide playback mode control during live Radio & Apple Music companion mode while preserving centered Prev / Play / Next!
                Color.clear
                    .frame(width: 46, height: 46)
                    .accessibilityHidden(true)
            } else {
                PrismGlassIconButton(
                    systemName: modeSymbol,
                    accessibilityLabel: modeLabel,
                    tint: .white,
                    size: 46,
                    iconSize: 19
                ) {
                    appActions?.cyclePlaybackMode()
                }
            }
            Spacer()
            PrismGlassIconButton(
                systemName: "backward.end.fill",
                accessibilityLabel: PrismL10n.tr("上一首", "Previous"),
                tint: .white,
                useGlass: true,
                activateNativeGlass: hasSettledOpen,
                glassKind: .mediaOverlay,
                isEnabled: !isRadioActive && uiState.playbackState.canSkipPrevious,
                size: 48,
                iconSize: 20
            ) {
                appActions?.previousTrack()
            }
            Spacer()
            Button {
                appActions?.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: playSize, height: playSize)
                        .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 6)
                    Image(systemName: uiState.playbackState.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: compact ? 22 : 26, weight: .bold))
                        .foregroundStyle(Color(prismHex: 0x181922))
                        .offset(x: uiState.playbackState.isPlaying ? 0 : 1.5)
                }
            }
            .buttonStyle(PrismPressScaleButtonStyle())
            .accessibilityLabel(uiState.playbackState.isPlaying ? PrismL10n.tr("暂停", "Pause") : PrismL10n.tr("播放", "Play"))
            Spacer()
            PrismGlassIconButton(
                systemName: "forward.end.fill",
                accessibilityLabel: PrismL10n.tr("下一首", "Next"),
                tint: .white,
                useGlass: true,
                activateNativeGlass: hasSettledOpen,
                glassKind: .mediaOverlay,
                isEnabled: !isRadioActive && uiState.playbackState.canSkipNext,
                size: 48,
                iconSize: 20
            ) {
                appActions?.nextTrack()
            }
            Spacer()
            PrismGlassIconButton(
                systemName: isFav ? "heart.fill" : "heart",
                accessibilityLabel: isFav ? PrismL10n.tr("取消收藏", "Remove favorite") : PrismL10n.tr("收藏", "Favorite"),
                tint: isFav ? Color(prismHex: 0xFF7B93) : .white,
                isEnabled: currentCatalogTrack != nil && !isAppleMusicCompanion,
                size: 46,
                iconSize: 20
            ) {
                if let track = currentCatalogTrack, !isAppleMusicCompanion {
                    appActions?.toggleFavorite(track)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Queue Page

    private static let radioTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func queuePage(bottomInset: CGFloat) -> some View {
        let queue = uiState.playbackState.queue
        let currentIndex = uiState.playbackState.currentIndex
        let isRadioActive = uiState.radioState.active
        let isAppleMusicCompanion = uiState.playbackState.isAppleMusicCompanion
        let resolvedCovers = uiState.resolvedOnlineCovers
        let artRev = uiState.artworkRevision
        let onlineEnabled = uiState.settings.onlineMaterialsEnabled

        let now = Date()
        let upcomingRadioPrograms: [HitsProgram] = {
            guard isRadioActive, let schedule = uiState.radioState.schedule else { return [] }
            let activeTrackId = uiState.playbackState.currentTrack?.id
            let currentProgram = schedule.programs.first { $0.window.contains(now) }
                ?? schedule.programs.first { program in
                    guard let activeTrackId else { return false }
                    return activeTrackId == program.id || activeTrackId == "hits:\(program.id)"
                }
            let cutoff = currentProgram?.window.end ?? now
            return Array(
                schedule.programs
                    .filter { program in
                        program.id != currentProgram?.id
                            && !program.window.contains(now)
                            && program.window.start >= cutoff.addingTimeInterval(-1.0)
                            && program.window.end > now
                    }
                    .sorted { $0.window.start < $1.window.start }
                    .prefix(24)
            )
        }()

        return VStack(spacing: 0) {
            if isRadioActive {
                HStack(spacing: 6) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .semibold))
                    Text(PrismL10n.tr("HITS 直播电台 · 即将播出", "HITS Live Radio · Coming Up"))
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.16)))
                .padding(.top, 6)
                .padding(.bottom, 4)

                if upcomingRadioPrograms.isEmpty {
                    Spacer()
                    PrismEmptyStateView(
                        title: PrismL10n.tr("暂无后续节目", "No upcoming programs"),
                        detail: PrismL10n.tr("当前节目表播完后将自动刷新。", "The schedule refreshes automatically when new programs arrive."),
                        systemName: "dot.radiowaves.left.and.right",
                        foregroundOverride: .white
                    )
                    .shadow(color: Color.black.opacity(0.36), radius: 3, x: 0, y: 1.5)
                    Spacer()
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            ForEach(upcomingRadioPrograms) { program in
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        uri: program.coverUrl,
                                        cornerRadius: 8,
                                        variantSeed: program.id,
                                        revision: artRev,
                                        targetPixelSize: 160,
                                        onlineAllowed: onlineEnabled
                                    )
                                    .frame(width: 44, height: 44)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(program.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .shadow(color: Color.black.opacity(0.38), radius: 2.5, x: 0, y: 1)
                                            .lineLimit(1)
                                        if !program.artist.isEmpty {
                                            Text(program.artist)
                                                .font(.system(size: 12))
                                                .foregroundStyle(Color.white.opacity(0.84))
                                                .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 6)
                                    Text(Self.radioTimeFormatter.string(from: program.window.start))
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color.white.opacity(0.82))
                                        .shadow(color: Color.black.opacity(0.30), radius: 2, x: 0, y: 1)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 8)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            } else {
                if isAppleMusicCompanion {
                    HStack(spacing: 6) {
                        Image(systemName: "applelogo")
                            .font(.system(size: 12, weight: .semibold))
                        Text(PrismL10n.tr("Apple Music 联动中 · 队列由系统音乐控制", "Apple Music linked · Queue managed by Music.app"))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white)
                    .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.16)))
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                }

                if queue.isEmpty {
                    Spacer()
                    PrismEmptyStateView(
                        title: PrismL10n.tr("队列是空的", "Queue is empty"),
                        detail: PrismL10n.tr("播放一首歌或把歌曲添加到队列。", "Play a song or add tracks to the queue."),
                        systemName: "list.bullet",
                        foregroundOverride: .white
                    )
                    .shadow(color: Color.black.opacity(0.36), radius: 3, x: 0, y: 1.5)
                    Spacer()
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            let queueItems = queue.enumerated().map {
                                QueueRowItem(offset: $0.offset, track: $0.element)
                            }
                            ForEach(queueItems) { row in
                                let index = row.offset
                                let track = row.track
                                let isCurrent = index == currentIndex
                                HStack(spacing: 12) {
                                    Button {
                                        guard !isAppleMusicCompanion else { return }
                                        appActions?.playQueueIndex(index)
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtworkImageView(
                                                uri: resolvedCovers[track.id] ?? track.artworkUri,
                                                cornerRadius: 8,
                                                variantSeed: track.id,
                                                revision: artRev,
                                                targetPixelSize: 256,
                                                onlineAllowed: onlineEnabled
                                            )
                                            .frame(width: 44, height: 44)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(track.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(isCurrent ? Color(prismHex: 0xDAD8FF) : .white)
                                                    .shadow(color: Color.black.opacity(0.38), radius: 2.5, x: 0, y: 1)
                                                    .lineLimit(2)
                                                if !track.artist.isEmpty {
                                                    Text(track.artist)
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(Color.white.opacity(0.84))
                                                        .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isAppleMusicCompanion)

                                    if !isAppleMusicCompanion {
                                        PrismGlassIconButton(
                                            systemName: "ellipsis",
                                            accessibilityLabel: PrismL10n.tr("队列选项", "Queue options"),
                                            tint: Color.white.opacity(0.86),
                                            size: 44,
                                            iconSize: 16
                                        ) {
                                            queueActionIndex = index
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isCurrent ? Color.white.opacity(0.16) : Color.clear)
                                )
                                .padding(.horizontal, 8)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }

            if let current = uiState.playbackState.currentTrack {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.white.opacity(0.16))
                        .frame(height: 0.5)

                    HStack(spacing: 10) {
                        ArtworkImageView(
                            uri: resolvedCovers[current.id] ?? current.artworkUri,
                            cornerRadius: 8,
                            variantSeed: current.id,
                            revision: artRev,
                            targetPixelSize: 256,
                            onlineAllowed: onlineEnabled
                        )
                        .frame(width: 40, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(current.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .shadow(color: Color.black.opacity(0.36), radius: 2, x: 0, y: 1)
                                .lineLimit(1)
                            Text(current.artist)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.white.opacity(0.84))
                                .shadow(color: Color.black.opacity(0.30), radius: 2, x: 0, y: 1)
                                .lineLimit(1)
                        }
                        Spacer()
                        PrismGlassIconButton(
                            systemName: uiState.playbackState.isPlaying ? "pause.fill" : "play.fill",
                            accessibilityLabel: uiState.playbackState.isPlaying ? PrismL10n.tr("暂停", "Pause") : PrismL10n.tr("播放", "Play"),
                            tint: .white,
                            size: 44,
                            iconSize: 18
                        ) {
                            appActions?.togglePlayPause()
                        }
                        PrismGlassIconButton(
                            systemName: "forward.end.fill",
                            accessibilityLabel: PrismL10n.tr("下一首", "Next"),
                            tint: .white,
                            isEnabled: !uiState.radioState.active && uiState.playbackState.canSkipNext,
                            size: 44,
                            iconSize: 17
                        ) {
                            appActions?.nextTrack()
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, max(bottomInset, 10))
                }
                .background(Color.white.opacity(0.06))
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

// MARK: - Isolated 200ms Progress Scrubber Container (With Isolated Live Radio Bridge)

private struct FullPlayProgressScrubberContainer: View {
    @EnvironmentObject private var progressState: PlaybackProgressState

    let trackId: String
    let fallbackDurationMs: Int64
    let radioDurationMs: Int64
    let canSeek: Bool
    let isLive: Bool
    let surfaceLuminance: Double
    let onSeek: (Int64) -> Void

    var body: some View {
        if isLive {
            RadioLiveProgressBridge(
                trackId: trackId,
                playerPositionMs: progressState.positionMs,
                playerDurationMs: progressState.durationMs,
                fallbackDurationMs: fallbackDurationMs,
                radioDurationMs: radioDurationMs,
                surfaceLuminance: surfaceLuminance
            )
        } else {
            FullPlaySeekBarView(
                trackId: trackId,
                positionMs: progressState.positionMs,
                durationMs: progressState.durationMs > 0 ? progressState.durationMs : fallbackDurationMs,
                canSeek: canSeek,
                surfaceLuminance: surfaceLuminance,
                onSeek: onSeek
            )
        }
    }
}

/// Subscribes to `RadioProgressState` ONLY while live Radio is active so normal playback never observes 1s radio ticks.
private struct RadioLiveProgressBridge: View {
    @EnvironmentObject private var radioProgress: RadioProgressState

    let trackId: String
    let playerPositionMs: Int64
    let playerDurationMs: Int64
    let fallbackDurationMs: Int64
    let radioDurationMs: Int64
    let surfaceLuminance: Double

    var body: some View {
        let effectiveRadioDur = radioProgress.durationMs > 0 ? radioProgress.durationMs : radioDurationMs
        let effectiveDuration: Int64
        let effectivePosition: Int64
        if playerDurationMs > 0 {
            effectiveDuration = playerDurationMs
            effectivePosition = (playerPositionMs <= 0 && radioProgress.elapsedMs > 0)
                ? radioProgress.elapsedMs
                : playerPositionMs
        } else if effectiveRadioDur > 0 {
            effectiveDuration = effectiveRadioDur
            effectivePosition = radioProgress.elapsedMs > 0 ? radioProgress.elapsedMs : playerPositionMs
        } else {
            effectiveDuration = fallbackDurationMs
            effectivePosition = playerPositionMs > 0 ? playerPositionMs : radioProgress.elapsedMs
        }

        let clampedPos = effectiveDuration > 0
            ? min(max(effectivePosition, 0), effectiveDuration)
            : max(effectivePosition, 0)

        return FullPlaySeekBarView(
            trackId: trackId,
            positionMs: clampedPos,
            durationMs: effectiveDuration,
            canSeek: false,
            surfaceLuminance: surfaceLuminance,
            onSeek: { _ in }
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
    let surfaceLuminance: Double
    let onSeek: (Int64) -> Void

    @GestureState private var isGestureActive = false
    @State private var dragFraction: Double?

    private var isDragging: Bool {
        canSeek && isGestureActive && dragFraction != nil
    }

    private var showsProgress: Bool {
        durationMs > 0
    }

    private var activeFraction: Double {
        if canSeek, let dragFraction, isGestureActive { return dragFraction }
        guard showsProgress else { return 0 }
        return min(max(Double(positionMs) / Double(durationMs), 0), 1)
    }

    var body: some View {
        let trackHeight: CGFloat = (canSeek && isDragging) ? 13 : 6
        let trackBg = surfaceLuminance >= 0.39
            ? Color(prismHex: 0x9293A2, alpha: 0.42)
            : Color.white.opacity(canSeek ? 0.30 : 0.24)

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
            // Disable hit-testing when non-seekable (e.g. live Radio) so horizontal TabView swipes pass straight through!
            .allowsHitTesting(canSeek)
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
                Text(prismFormatDuration(showsProgress ? Int64((activeFraction * Double(durationMs)).rounded()) : max(0, positionMs)))
                Spacer()
                Text(prismFormatDuration(max(0, durationMs)))
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.84))
        }
    }
}
