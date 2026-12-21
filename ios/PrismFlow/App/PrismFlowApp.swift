import SwiftUI

// MARK: - PrismFlow iOS App Entry Point

@main
@MainActor
public struct PrismFlowApp: App {
    @StateObject private var appState = PrismAppState.makeLive()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            PrismThemeHostView()
                .environment(appState.uiState)
                .environment(\.prismApp, appState)
                .environmentObject(appState)
                .environmentObject(appState.progressState)
                .environmentObject(appState.radioProgressState)
                .task {
                    await appState.bootstrapIfNeeded()
                }
        }
    }
}

public extension PrismAppState {
    @MainActor
    static func makeLive() -> PrismAppState {
        let diagnostics = DiagnosticsStore()
        OnlineLookupDiagnostics.shared.sink = { diagnostic in
            diagnostics.recordOnlineLookup(diagnostic)
        }

        let settingsStore = AppSettingsStore()
        let equalizerStore = EqualizerStore()
        let overridesStore = MetadataOverridesStore()
        let catalogRepo = LocalCatalogRepository(
            overridesStore: overridesStore,
            diagnostics: diagnostics
        )
        PrismArtworkLoader.shared.setLocalURLResolver { url in
            catalogRepo.resolveAccessibleURL(for: url)
        }

        let audioCache = AudioCacheManager(
            limitBytes: Int64(settingsStore.settings.audioCacheLimitGB * 1024 * 1024 * 1024)
        )
        let collectionsStore = CollectionsStore()
        let musicSourcesStore = MusicSourcesStore()

        let playbackEngine = PlaybackEngine(
            audioCache: audioCache,
            diagnostics: diagnostics,
            resolvedAccessProvider: { url in
                catalogRepo.resolveAccessibleURL(for: url)
            }
        )

        let localTracksBox = LockedCatalogTracksBox()
        let playbackResolver = OnlinePlaybackResolver(
            sourcesStore: musicSourcesStore,
            localLibraryProvider: { localTracksBox.tracks }
        )
        let searchService = PublicSearchRepository(
            playbackResolver: playbackResolver,
            qualityProvider: { settingsStore.settings.onlineQuality }
        )

        let state = PrismAppState(
            catalogRepository: catalogRepo,
            overridesStore: overridesStore,
            playbackEngine: playbackEngine,
            audioCache: audioCache,
            collectionsStore: collectionsStore,
            settingsStore: settingsStore,
            equalizerStore: equalizerStore,
            diagnosticsStore: diagnostics,
            musicSourcesStore: musicSourcesStore,
            homeService: PublicHomeRepository.shared,
            searchService: searchService,
            metadataService: TitleMetadataRepository.shared,
            portraitService: ArtistPortraitRepository.shared,
            lyricsService: LyricCoordinator.shared,
            radioService: HitsScheduleRepository.shared,
            playbackResolver: playbackResolver,
            netEaseAccountService: NetEaseAccountService.shared
        )
        state.bindLocalLibraryMirror { tracks in
            localTracksBox.update(tracks)
        }
        return state
    }
}

private final class LockedCatalogTracksBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _tracks: [CatalogTrack] = []

    var tracks: [CatalogTrack] {
        lock.lock()
        defer { lock.unlock() }
        return _tracks
    }

    func update(_ next: [CatalogTrack]) {
        lock.lock()
        _tracks = next
        lock.unlock()
    }
}

// MARK: - Per-Tab NavigationStack Route Enums (120Hz Native Push/Pop + Swipe-Back)

private enum PrismHomeRoute: Hashable {
    case section(PublicHomeSection)
    case search
    case radio
    case settings
    case onlineSources
    case equalizer
    case lyricsSettings

    static func == (lhs: PrismHomeRoute, rhs: PrismHomeRoute) -> Bool {
        switch (lhs, rhs) {
        case (.section(let a), .section(let b)): return a.id == b.id
        case (.search, .search), (.radio, .radio), (.settings, .settings),
             (.onlineSources, .onlineSources), (.equalizer, .equalizer),
             (.lyricsSettings, .lyricsSettings):
            return true
        default: return false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .section(let s):
            hasher.combine(0)
            hasher.combine(s.id)
        case .search: hasher.combine(1)
        case .radio: hasher.combine(2)
        case .settings: hasher.combine(3)
        case .onlineSources: hasher.combine(4)
        case .equalizer: hasher.combine(5)
        case .lyricsSettings: hasher.combine(6)
        }
    }
}

private enum PrismLibraryRoute: Hashable {
    case settings
    case onlineSources
    case equalizer
    case lyricsSettings
}

private enum PrismPlaylistRoute: Hashable {
    case favorites
    case playlist(String)
}

private enum PrismMoreRoute: Hashable {
    case albums
    case album(String)
    case radio
    case search
    case settings
    case onlineSources
    case equalizer
    case lyricsSettings
}

private enum FullPlayFlightPhase: Equatable {
    case closed
    case opening
    case open
    case closing
}

// MARK: - Theme Host & Root Shell

private struct PrismThemeHostView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    /// Captures the true system color scheme when FullPlay is NOT overriding `.preferredColorScheme(.dark)`
    /// so the 5 background tabs & Dock stay in Light Mode even while pulling down FullPlay!
    @State private var baseSystemScheme: ColorScheme = .dark
    @State private var didCaptureBaseScheme = false

    /// Option A (120Hz Zero-Hitch Status Bar): flips `.preferredColorScheme(.dark)` ONLY when
    /// `effectiveAppScheme == .light` AND FullPlay has finished settling `.open` (never mid-flight,
    /// and ZERO traitCollectionDidChange cascade ever in Dark Mode!).
    @State private var fullPlaySettledOpen = false

    private var preferredScheme: ColorScheme? {
        switch uiState.settings.themeMode {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    private var effectiveAppScheme: ColorScheme {
        if let preferredScheme { return preferredScheme }
        return didCaptureBaseScheme ? baseSystemScheme : systemColorScheme
    }

    private var animateThemeSwitch: Bool {
        !reduceMotion && !uiState.settings.reduceAnimations
    }

    var body: some View {
        let palette = PrismPaletteColors.forScheme(effectiveAppScheme)
        let statusBarScheme: ColorScheme? = (effectiveAppScheme == .light && fullPlaySettledOpen)
            ? .dark
            : preferredScheme

        PrismRootShellView(fullPlaySettledOpen: $fullPlaySettledOpen)
            .environment(\.colorScheme, effectiveAppScheme)
            .preferredColorScheme(statusBarScheme)
            .tint(palette.primary)
            .environment(\.prismColors, palette)
            .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
            .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
            .onAppear {
                if !fullPlaySettledOpen {
                    baseSystemScheme = systemColorScheme
                    didCaptureBaseScheme = true
                }
                appActions?.setAppForeground(scenePhase == .active)
            }
            .onChange(of: scenePhase) { _, nextPhase in
                appActions?.setAppForeground(nextPhase == .active)
            }
            .onChange(of: systemColorScheme) { _, newScheme in
                if !fullPlaySettledOpen {
                    baseSystemScheme = newScheme
                    didCaptureBaseScheme = true
                }
            }
            .onChange(of: effectiveAppScheme) { oldScheme, newScheme in
                guard oldScheme != newScheme, animateThemeSwitch, !fullPlaySettledOpen else { return }
                #if canImport(UIKit)
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
                if let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first {
                    UIView.transition(
                        with: keyWindow,
                        duration: 0.38,
                        options: [.transitionCrossDissolve, .allowAnimatedContent, .allowUserInteraction],
                        animations: nil,
                        completion: nil
                    )
                }
                #endif
            }
    }
}

public struct PrismRootShellView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    @Binding private var fullPlaySettledOpen: Bool

    // Independent NavigationStack paths for all 5 tabs (lazy-mounted on first visit, then kept alive!)
    @State private var mountedTabs: Set<Int> = [0]
    @State private var homePath: [PrismHomeRoute] = []
    @State private var artistsPath: [String] = []
    @State private var libraryPath: [PrismLibraryRoute] = []
    @State private var playlistsPath: [PrismPlaylistRoute] = []
    @State private var morePath: [PrismMoreRoute] = []

    // Deterministic pure-GPU Hero Cover Flight state (fixed target layout size + GPU .scaleEffect/.position)
    @State private var dockCoverFrame: CGRect = .zero
    @State private var fullPlayCoverFrame: CGRect = .zero
    @State private var flightPhase: FullPlayFlightPhase = .closed
    @State private var heroTargetSize: CGFloat = 320
    @State private var heroScale: CGFloat = 1.0
    @State private var heroCenter: CGPoint = .zero
    @State private var heroClipRadius: CGFloat = 18
    @State private var heroShadowOpacity: Double = 0.34
    @State private var fullPlayChromeOpacity: Double = 0
    @State private var hasStartedHeroFlight: Bool = false
    @State private var flightToken: Int = 0

    public init(fullPlaySettledOpen: Binding<Bool> = .constant(false)) {
        self._fullPlaySettledOpen = fullPlaySettledOpen
    }

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private var activeTab: PrismPage {
        switch uiState.selectedPage {
        case .home, .search: return .home
        case .artists: return .artists
        case .library: return .library
        case .playlists, .favorites: return .playlists
        case .more, .albums, .radio, .settings: return .more
        }
    }

    private var activeTabIndex: Int {
        switch activeTab {
        case .home: return 0
        case .artists: return 1
        case .library: return 2
        case .playlists: return 3
        default: return 4
        }
    }

    private var isFullPlayMounted: Bool {
        flightPhase != .closed && uiState.playbackState.currentTrack != nil
    }

    private var isHeroCoverFlying: Bool {
        (flightPhase == .opening || flightPhase == .closing) && heroTargetSize > 10 && heroCenter.x > 0 && heroCenter.y > 0
    }

    private var activeSheetBinding: Binding<PrismActiveSheet?> {
        Binding(
            get: { uiState.activeSheet },
            set: { appActions?.activeSheet = $0 }
        )
    }

    private func resolvedDockArtworkURI(for track: PlaybackTrack?) -> String? {
        guard let track else { return nil }
        if let fallback = uiState.resolvedOnlineCovers[track.id], !fallback.isEmpty {
            return fallback
        }
        return track.artworkUri
    }

    public var body: some View {
        GeometryReader { rootProxy in
            let currentTrack = uiState.playbackState.currentTrack
            let resolvedDockArt = resolvedDockArtworkURI(for: currentTrack)

            ZStack(alignment: .bottom) {
                colors.background.ignoresSafeArea()

                // Tab 0 (Home) mounts immediately; Tabs 1-4 mount lazily on first visit and stay alive
                // afterward so scroll positions & NavigationStacks are 100% preserved with minimal cold-start cost!
                ZStack {
                    homeTabStack
                        .tabVisibility(isSelected: activeTabIndex == 0, index: 0, activeIndex: activeTabIndex, animate: animate)

                    if mountedTabs.contains(1) {
                        artistsTabStack
                            .tabVisibility(isSelected: activeTabIndex == 1, index: 1, activeIndex: activeTabIndex, animate: animate)
                    }

                    if mountedTabs.contains(2) {
                        libraryTabStack
                            .tabVisibility(isSelected: activeTabIndex == 2, index: 2, activeIndex: activeTabIndex, animate: animate)
                    }

                    if mountedTabs.contains(3) {
                        playlistsTabStack
                            .tabVisibility(isSelected: activeTabIndex == 3, index: 3, activeIndex: activeTabIndex, animate: animate)
                    }

                    if mountedTabs.contains(4) {
                        moreTabStack
                            .tabVisibility(isSelected: activeTabIndex == 4, index: 4, activeIndex: activeTabIndex, animate: animate)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Always-mounted status-bar safe-area protection gradient (never unmounted so background
                // ScrollViews never shift by 2pt on FullPlay open/close; holds opaque coverage through
                // the full status bar height and fades cleanly over 10pt below!).
                .safeAreaInset(edge: .top, spacing: 0) {
                    Color.clear
                        .frame(height: 2)
                        .background(
                            VStack(spacing: 0) {
                                colors.background
                                    .frame(maxWidth: .infinity)
                                LinearGradient(
                                    colors: [colors.background, colors.background.opacity(0.0)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: 10)
                            }
                            .ignoresSafeArea(edges: .top)
                        )
                        .opacity(max(0.0, min(1.0, 1.0 - fullPlayChromeOpacity)))
                        .allowsHitTesting(false)
                }

                // Floating Functional Layer: 1-Pass Shared GPU Glass (Layer 0 inside PrismGlassContainer)
                // STRICTLY BEHIND crisp foreground Dock & 5-Tab Bar buttons (Layer 1 OUTSIDE GlassEffectContainer)!
                // Stays stationary at opacity 1.0 behind FullPlay (.zIndex 10) -> ZERO iOS 26 glass opacity flash!
                let chromeBottomPadding: CGFloat = rootProxy.safeAreaInsets.bottom >= 20
                    ? PrismMetrics.chromeBottomMarginFaceID
                    : PrismMetrics.chromeBottomMarginCompact

                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    PrismFloatingChromeBar(
                        track: currentTrack,
                        resolvedArtworkUri: resolvedDockArt,
                        isPlaying: uiState.playbackState.isPlaying,
                        isLiveRadio: uiState.radioState.active,
                        isAppleMusicActive: uiState.isAppleMusicActive,
                        canSkipNext: !uiState.radioState.active && uiState.playbackState.canSkipNext,
                        artworkRevision: uiState.artworkRevision,
                        onlineAllowed: uiState.settings.onlineMaterialsEnabled,
                        hideDockArtwork: isHeroCoverFlying,
                        transitionDirection: uiState.lastTrackTransitionDirection,
                        activeTab: activeTab,
                        onOpenFullPlay: { openFullPlay(in: rootProxy) },
                        onTogglePlay: { appActions?.togglePlayPause() },
                        onNext: { appActions?.nextTrack() },
                        onSelectTab: { page in selectTopTab(page) }
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, chromeBottomPadding)
                    .background(alignment: .bottom) {
                        LinearGradient(
                            stops: [
                                .init(color: colors.background.opacity(0.0), location: 0.0),
                                .init(color: colors.background.opacity(0.82), location: 0.58),
                                .init(color: colors.background, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: chromeBottomPadding + 36)
                        .allowsHitTesting(false)
                    }
                    .allowsHitTesting(flightPhase == .closed)
                }
                .ignoresSafeArea(.container, edges: .bottom)

                // Full Play Overlay: FullPlayPullContainer applies .clipShape -> .offset -> .ignoresSafeArea()
                // so the fluid backdrop bleeds cleanly edge-to-edge at rest while 120Hz pull-down drags incur
                // ZERO FullPlayView.body re-evaluations and ZERO safe-area inset jumps!
                if isFullPlayMounted {
                    FullPlayPullContainer(
                        hideArtwork: isHeroCoverFlying,
                        chromeOpacity: fullPlayChromeOpacity,
                        hasSettledOpen: flightPhase == .open,
                        externalSafeAreaInsets: rootProxy.safeAreaInsets
                    ) { pullOffsetY, activePage in
                        dismissFullPlay(pullOffsetY: pullOffsetY, activePage: activePage, in: rootProxy)
                    }
                    .zIndex(10)
                }

                // Pure-GPU Hero Cover Flight (1:1 pixel parity with FullPlayArtworkView: identical UIImage,
                // cornerRadius 18pt, opaque backing + analytic shadow radius 16, y 8 -> 0-frame handoff flash!)
                if isHeroCoverFlying, let track = currentTrack {
                    let heroShape = RoundedRectangle(cornerRadius: heroClipRadius, style: .continuous)
                    let heroImage: UIImage? = (uiState.fullPlayArtworkTrackId == track.id ? uiState.fullPlayArtworkImage : nil)
                        ?? PrismArtworkLoader.shared.cachedImageInMemory(
                            uri: resolvedDockArt,
                            targetPixelSize: 1024,
                            revision: uiState.artworkRevision,
                            allowSmallerFallback: true
                        )
                    ZStack {
                        heroShape
                            .fill(Color(prismHex: 0x10131C))
                            .shadow(
                                color: Color.black.opacity(heroShadowOpacity),
                                radius: 16,
                                x: 0,
                                y: 8
                            )

                        Group {
                            if let heroImage {
                                Color.clear
                                    .overlay {
                                        Image(uiImage: heroImage)
                                            .resizable()
                                            .interpolation(.high)
                                            .scaledToFill()
                                    }
                                    .clipped()
                            } else {
                                ArtworkImageView(
                                    uri: resolvedDockArt,
                                    cornerRadius: 0,
                                    variantSeed: track.id,
                                    revision: uiState.artworkRevision,
                                    targetPixelSize: 1024,
                                    onlineAllowed: uiState.settings.onlineMaterialsEnabled
                                )
                            }
                        }
                        .clipShape(heroShape)
                    }
                    .frame(width: heroTargetSize, height: heroTargetSize)
                    .scaleEffect(heroScale)
                    .position(x: heroCenter.x, y: heroCenter.y)
                    .allowsHitTesting(false)
                    .zIndex(15)
                }
            }
            .coordinateSpace(name: "PrismRootSpace")
            .onPreferenceChange(PrismDockCoverFrameKey.self) { globalFrame in
                if globalFrame.width > 10 && globalFrame.height > 10 {
                    let rootOrigin = rootProxy.frame(in: .global).origin
                    let localFrame = globalFrame.offsetBy(dx: -rootOrigin.x, dy: -rootOrigin.y)
                    let changed = abs(localFrame.minX - dockCoverFrame.minX) > 0.5
                        || abs(localFrame.minY - dockCoverFrame.minY) > 0.5
                        || abs(localFrame.width - dockCoverFrame.width) > 0.5
                        || abs(localFrame.height - dockCoverFrame.height) > 0.5
                    if changed {
                        dockCoverFrame = localFrame
                    }
                }
            }
            .onPreferenceChange(PrismFullPlayCoverFrameKey.self) { globalFrame in
                // Silent, non-animating resting frame measurement ONLY while .open so dismissFullPlay
                // always starts from the exact measured cover frame (even after rotation/compact layout).
                guard flightPhase == .open, globalFrame.width > 80 && globalFrame.height > 80 else { return }
                let rootOrigin = rootProxy.frame(in: .global).origin
                let localFrame = globalFrame.offsetBy(dx: -rootOrigin.x, dy: -rootOrigin.y)
                let changed = abs(localFrame.origin.x - fullPlayCoverFrame.origin.x) > 0.5
                    || abs(localFrame.origin.y - fullPlayCoverFrame.origin.y) > 0.5
                    || abs(localFrame.width - fullPlayCoverFrame.width) > 0.5
                    || abs(localFrame.height - fullPlayCoverFrame.height) > 0.5
                if changed {
                    fullPlayCoverFrame = localFrame
                }
            }
            .overlay(alignment: .top) {
                if let notice = uiState.notice, !notice.isEmpty {
                    HStack(spacing: 10) {
                        Text(notice)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.onSurface)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button {
                            appActions?.dismissNotice()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(PrismL10n.tr("关闭提示", "Dismiss"))
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 8)
                    .padding(.vertical, 8)
                    .prismLiquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), kind: .control)
                    .padding(.horizontal, 18)
                    .padding(.top, isFullPlayMounted ? 62 : 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(20)
                }
            }
            .animation(animate ? .easeInOut(duration: 0.22) : nil, value: uiState.notice)
        }
        .onAppear {
            mountedTabs.insert(activeTabIndex)
        }
        .onChange(of: activeTabIndex) { _, nextIdx in
            mountedTabs.insert(nextIdx)
        }
        .sheet(item: activeSheetBinding) { sheet in
            let sheetColors = colors
            let sheetScheme: ColorScheme = sheetColors.isDark ? .dark : .light
            if let app = appActions {
                PrismSheetRouterView(sheet: sheet)
                    .environment(uiState)
                    .environment(\.prismApp, app)
                    .environmentObject(app)
                    .environmentObject(app.progressState)
                    .environment(\.prismColors, sheetColors)
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
                    .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
            } else {
                PrismSheetRouterView(sheet: sheet)
                    .environment(uiState)
                    .environment(\.prismColors, sheetColors)
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
                    .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
            }
        }
        .onChange(of: uiState.currentTrackId == nil) { _, isNil in
            if isNil && flightPhase != .closed {
                flightToken &+= 1
                hasStartedHeroFlight = false
                flightPhase = .closed
                fullPlaySettledOpen = false
                fullPlayChromeOpacity = 0
                appActions?.isFullPlayPresented = false
                appActions?.setLyricsPageActive(false)
            }
        }
    }

    // MARK: - 5 Permanently-Mounted Native NavigationStack Tabs

    private var homeTabStack: some View {
        NavigationStack(path: $homePath) {
            HomeView(
                onOpenSearch: { homePath.append(.search) },
                onOpenSettings: { homePath.append(.settings) },
                onOpenRadio: { homePath.append(.radio) },
                onOpenLibrary: { selectTopTab(.library) },
                onOpenSection: { section in homePath.append(.section(section)) }
            )
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: PrismHomeRoute.self) { route in
                switch route {
                case .section(let section):
                    FeatureDetailView(section: section) {
                        if !homePath.isEmpty { homePath.removeLast() }
                    }
                    .prismPushedScreen()
                case .search:
                    SearchView {
                        if !homePath.isEmpty { homePath.removeLast() }
                    }
                    .prismPushedScreen()
                case .radio:
                    RadioView {
                        if !homePath.isEmpty { homePath.removeLast() }
                    }
                    .prismPushedScreen()
                case .settings:
                    SettingsView(
                        onBack: { if !homePath.isEmpty { homePath.removeLast() } },
                        onOpenOnlineSources: { homePath.append(.onlineSources) },
                        onOpenEqualizer: { homePath.append(.equalizer) },
                        onOpenLyricsSettings: { homePath.append(.lyricsSettings) }
                    )
                    .prismPushedScreen()
                case .onlineSources:
                    OnlineSourcesView {
                        if !homePath.isEmpty { homePath.removeLast() }
                    }
                    .prismPushedScreen()
                case .equalizer:
                    EqualizerView(onBack: { if !homePath.isEmpty { homePath.removeLast() } })
                        .prismPushedScreen()
                case .lyricsSettings:
                    LyricsSettingsView(onBack: { if !homePath.isEmpty { homePath.removeLast() } })
                        .prismPushedScreen()
                }
            }
        }
    }

    private var artistsTabStack: some View {
        NavigationStack(path: $artistsPath) {
            ArtistsView { artistId in
                artistsPath.append(artistId)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { artistId in
                if let artist = uiState.artistGroups.first(where: { $0.id == artistId }) {
                    ArtistDetailView(artist: artist) {
                        if !artistsPath.isEmpty { artistsPath.removeLast() }
                    }
                    .prismPushedScreen()
                } else {
                    PrismMissingDestinationView {
                        if !artistsPath.isEmpty { artistsPath.removeLast() }
                    }
                    .prismPushedScreen()
                }
            }
        }
    }

    private var libraryTabStack: some View {
        NavigationStack(path: $libraryPath) {
            LibraryView {
                libraryPath.append(.settings)
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: PrismLibraryRoute.self) { route in
                switch route {
                case .settings:
                    SettingsView(
                        onBack: { if !libraryPath.isEmpty { libraryPath.removeLast() } },
                        onOpenOnlineSources: { libraryPath.append(.onlineSources) },
                        onOpenEqualizer: { libraryPath.append(.equalizer) },
                        onOpenLyricsSettings: { libraryPath.append(.lyricsSettings) }
                    )
                    .prismPushedScreen()
                case .onlineSources:
                    OnlineSourcesView {
                        if !libraryPath.isEmpty { libraryPath.removeLast() }
                    }
                    .prismPushedScreen()
                case .equalizer:
                    EqualizerView(onBack: { if !libraryPath.isEmpty { libraryPath.removeLast() } })
                        .prismPushedScreen()
                case .lyricsSettings:
                    LyricsSettingsView(onBack: { if !libraryPath.isEmpty { libraryPath.removeLast() } })
                        .prismPushedScreen()
                }
            }
        }
    }

    private var playlistsTabStack: some View {
        NavigationStack(path: $playlistsPath) {
            PlaylistsView(
                onOpenFavorites: { playlistsPath.append(.favorites) },
                onOpenPlaylist: { playlistId in playlistsPath.append(.playlist(playlistId)) }
            )
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: PrismPlaylistRoute.self) { route in
                switch route {
                case .favorites:
                    FavoritesDetailView {
                        if !playlistsPath.isEmpty { playlistsPath.removeLast() }
                    }
                    .prismPushedScreen()
                case .playlist(let id):
                    if let playlist = uiState.playlists.first(where: { $0.id == id }) {
                        PlaylistDetailView(playlist: playlist) {
                            if !playlistsPath.isEmpty { playlistsPath.removeLast() }
                        }
                        .prismPushedScreen()
                    } else {
                        PrismMissingDestinationView {
                            if !playlistsPath.isEmpty { playlistsPath.removeLast() }
                        }
                        .prismPushedScreen()
                    }
                }
            }
        }
    }

    private var moreTabStack: some View {
        NavigationStack(path: $morePath) {
            MoreView { destination in
                switch destination {
                case .albums: morePath.append(.albums)
                case .radio: morePath.append(.radio)
                case .search: morePath.append(.search)
                case .settings: morePath.append(.settings)
                case .onlineSources: morePath.append(.onlineSources)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: PrismMoreRoute.self) { route in
                switch route {
                case .albums:
                    AlbumsView(
                        onBack: { if !morePath.isEmpty { morePath.removeLast() } },
                        onOpenAlbum: { albumId in morePath.append(.album(albumId)) }
                    )
                    .prismPushedScreen()
                case .album(let albumId):
                    if let album = uiState.albumGroups.first(where: { $0.id == albumId }) {
                        AlbumDetailView(album: album) {
                            if !morePath.isEmpty { morePath.removeLast() }
                        }
                        .prismPushedScreen()
                    } else {
                        PrismMissingDestinationView {
                            if !morePath.isEmpty { morePath.removeLast() }
                        }
                        .prismPushedScreen()
                    }
                case .radio:
                    RadioView {
                        if !morePath.isEmpty { morePath.removeLast() }
                    }
                    .prismPushedScreen()
                case .search:
                    SearchView {
                        if !morePath.isEmpty { morePath.removeLast() }
                    }
                    .prismPushedScreen()
                case .settings:
                    SettingsView(
                        onBack: { if !morePath.isEmpty { morePath.removeLast() } },
                        onOpenOnlineSources: { morePath.append(.onlineSources) },
                        onOpenEqualizer: { morePath.append(.equalizer) },
                        onOpenLyricsSettings: { morePath.append(.lyricsSettings) }
                    )
                    .prismPushedScreen()
                case .onlineSources:
                    OnlineSourcesView {
                        if !morePath.isEmpty { morePath.removeLast() }
                    }
                    .prismPushedScreen()
                case .equalizer:
                    EqualizerView(onBack: { if !morePath.isEmpty { morePath.removeLast() } })
                        .prismPushedScreen()
                case .lyricsSettings:
                    LyricsSettingsView(onBack: { if !morePath.isEmpty { morePath.removeLast() } })
                        .prismPushedScreen()
                }
            }
        }
    }

    // MARK: - Tab Selection (Tap Active Tab Pops to Root)

    private func selectTopTab(_ page: PrismPage) {
        if page == activeTab {
            switch page {
            case .home: if !homePath.isEmpty { homePath.removeAll() }
            case .artists: if !artistsPath.isEmpty { artistsPath.removeAll() }
            case .library: if !libraryPath.isEmpty { libraryPath.removeAll() }
            case .playlists: if !playlistsPath.isEmpty { playlistsPath.removeAll() }
            case .more: if !morePath.isEmpty { morePath.removeAll() }
            default: break
            }
            return
        }
        appActions?.selectedPage = page
    }

    // MARK: - Frame-0 Immediate Pure-GPU Cover Zoom Flight (Open & Dismiss)

    private func restingFullPlayCoverRect(in rootProxy: GeometryProxy) -> CGRect {
        if fullPlayCoverFrame.width > 80 && fullPlayCoverFrame.height > 80 {
            return fullPlayCoverFrame
        }
        return FullPlayLayoutMetrics.coverLayout(in: rootProxy.size, compact: false).coverRect
    }

    private func openFullPlay(in rootProxy: GeometryProxy) {
        guard flightPhase == .closed else { return }
        guard uiState.playbackState.currentTrack != nil else {
            selectTopTab(.library)
            return
        }

        flightToken &+= 1
        let token = flightToken
        appActions?.activeSheet = nil

        if !animate || dockCoverFrame.width <= 10 {
            hasStartedHeroFlight = false
            fullPlayChromeOpacity = 1.0
            flightPhase = .open
            fullPlaySettledOpen = true
            appActions?.isFullPlayPresented = true
            return
        }

        // Frame-0 deterministic target rect — matches FullPlayView.coverPage to 0.00pt on portrait phones!
        let dest = FullPlayLayoutMetrics.coverLayout(in: rootProxy.size, compact: false).coverRect
        let targetSize = max(dest.width, 160)
        let startScale = max(0.05, dockCoverFrame.width / targetSize)
        let startCenter = CGPoint(x: dockCoverFrame.midX, y: dockCoverFrame.midY)
        let endCenter = CGPoint(x: dest.midX, y: dest.midY)
        let startClipRadius = min(targetSize * 0.34, 10 / startScale)

        var initTx = Transaction()
        initTx.disablesAnimations = true
        withTransaction(initTx) {
            hasStartedHeroFlight = false
            heroTargetSize = targetSize
            heroScale = startScale
            heroCenter = startCenter
            heroClipRadius = startClipRadius
            heroShadowOpacity = 0.24
            fullPlayChromeOpacity = 0.0
            flightPhase = .opening
            appActions?.isFullPlayPresented = true
        }

        // Commit Frame 0 at dockCoverFrame, then launch ONE single unified GPU spring immediately
        // (zero delayed 85ms controls kick, zero mid-flight re-layout, zero glass flash!)
        DispatchQueue.main.async {
            guard flightToken == token, flightPhase == .opening, !hasStartedHeroFlight else { return }
            hasStartedHeroFlight = true

            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                heroScale = 1.0
                heroCenter = endCenter
                heroClipRadius = 18
                heroShadowOpacity = 0.36
                fullPlayChromeOpacity = 1.0
            } completion: {
                guard flightToken == token, flightPhase == .opening else { return }
                // Atomic zero-animation handoff: Hero Cover unmounts and FullPlayView.hideArtwork flips false
                // on the exact same frame so there is ZERO crossfade/opacity dip on settle!
                var settleTx = Transaction()
                settleTx.disablesAnimations = true
                withTransaction(settleTx) {
                    hasStartedHeroFlight = false
                    flightPhase = .open
                    fullPlaySettledOpen = true
                }
            }
        }
    }

    private func dismissFullPlay(pullOffsetY: CGFloat, activePage: Int, in rootProxy: GeometryProxy) {
        guard flightPhase == .open || flightPhase == .opening else { return }
        let wasOpeningInFlight = (flightPhase == .opening && hasStartedHeroFlight && heroTargetSize > 10)
        flightToken &+= 1
        let token = flightToken

        if !animate {
            hasStartedHeroFlight = false
            flightPhase = .closed
            fullPlaySettledOpen = false
            fullPlayChromeOpacity = 0.0
            appActions?.isFullPlayPresented = false
            appActions?.setLyricsPageActive(false)
            return
        }

        let canFlyCover = activePage == 1 && dockCoverFrame.width > 10
        if canFlyCover {
            let baseFullRect = restingFullPlayCoverRect(in: rootProxy)
            let targetSize = wasOpeningInFlight ? heroTargetSize : max(baseFullRect.width, 160)
            let startScale: CGFloat = wasOpeningInFlight ? heroScale : 1.0
            let startCenter: CGPoint = wasOpeningInFlight
                ? heroCenter
                : CGPoint(x: baseFullRect.midX, y: baseFullRect.midY + max(0, pullOffsetY))
            let startClipRadius: CGFloat = wasOpeningInFlight ? heroClipRadius : 18

            let endScale = max(0.05, dockCoverFrame.width / targetSize)
            let endCenter = CGPoint(x: dockCoverFrame.midX, y: dockCoverFrame.midY)
            let endClipRadius = min(targetSize * 0.34, 10 / endScale)

            var initTx = Transaction()
            initTx.disablesAnimations = true
            withTransaction(initTx) {
                hasStartedHeroFlight = false
                heroTargetSize = targetSize
                heroScale = startScale
                heroCenter = startCenter
                heroClipRadius = startClipRadius
                heroShadowOpacity = 0.36
                flightPhase = .closing
            }

            DispatchQueue.main.async {
                guard flightToken == token, flightPhase == .closing else { return }
                hasStartedHeroFlight = true
                withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                    heroScale = endScale
                    heroCenter = endCenter
                    heroClipRadius = endClipRadius
                    heroShadowOpacity = 0.22
                    fullPlayChromeOpacity = 0.0
                } completion: {
                    guard flightToken == token, flightPhase == .closing else { return }
                    var settleTx = Transaction()
                    settleTx.disablesAnimations = true
                    withTransaction(settleTx) {
                        hasStartedHeroFlight = false
                        flightPhase = .closed
                        fullPlaySettledOpen = false
                        appActions?.isFullPlayPresented = false
                        appActions?.setLyricsPageActive(false)
                    }
                }
            }
        } else {
            var initTx = Transaction()
            initTx.disablesAnimations = true
            withTransaction(initTx) {
                hasStartedHeroFlight = false
                flightPhase = .closing
                heroTargetSize = 0
                heroCenter = .zero
            }

            DispatchQueue.main.async {
                guard flightToken == token, flightPhase == .closing else { return }
                withAnimation(.easeInOut(duration: 0.22)) {
                    fullPlayChromeOpacity = 0.0
                } completion: {
                    guard flightToken == token, flightPhase == .closing else { return }
                    flightPhase = .closed
                    fullPlaySettledOpen = false
                    appActions?.isFullPlayPresented = false
                    appActions?.setLyricsPageActive(false)
                }
            }
        }
    }
}

/// 1-Pass Shared GPU Liquid Glass Chrome Bar:
/// - Layer 0 (`.background`): ONE `PrismGlassContainer(spacing: 0)` containing ONLY two `Color.clear`
///   shapes (`Dock` height `PrismMetrics.dockHeight` + `TabBar` height `PrismMetrics.navigationHeight`).
/// - Layer 1 (Foreground): 100% OUTSIDE & ABOVE `PrismGlassContainer` so iOS 26 glass compositing
///   NEVER blurs or fogs the 5 tab button icons/labels or Dock artwork/text/buttons!
private struct PrismFloatingChromeBar: View {
    let track: PlaybackTrack?
    let resolvedArtworkUri: String?
    let isPlaying: Bool
    let isLiveRadio: Bool
    let isAppleMusicActive: Bool
    let canSkipNext: Bool
    let artworkRevision: Int
    let onlineAllowed: Bool
    let hideDockArtwork: Bool
    let transitionDirection: TrackTransitionDirection
    let activeTab: PrismPage
    let onOpenFullPlay: () -> Void
    let onTogglePlay: () -> Void
    let onNext: () -> Void
    let onSelectTab: (PrismPage) -> Void

    @State private var dockSwipeUpOffset: CGFloat = 0

    var body: some View {
        let dockShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let tabBarShape = Capsule(style: .continuous)

        VStack(spacing: PrismMetrics.chromeGap) {
            LiquidGlassDock(
                track: track,
                resolvedArtworkUri: resolvedArtworkUri,
                isPlaying: isPlaying,
                isLiveRadio: isLiveRadio,
                isAppleMusicActive: isAppleMusicActive,
                canSkipNext: canSkipNext,
                artworkRevision: artworkRevision,
                onlineAllowed: onlineAllowed,
                hideArtwork: hideDockArtwork,
                transitionDirection: transitionDirection,
                includeGlassBackground: false,
                externalSwipeUpOffset: $dockSwipeUpOffset,
                onOpenFullPlay: onOpenFullPlay,
                onTogglePlay: onTogglePlay,
                onNext: onNext
            )

            PrismFloatingTabBar(
                selectedPage: activeTab,
                includeGlassBackground: false,
                onSelect: onSelectTab
            )
        }
        .background {
            PrismGlassContainer(spacing: 0) {
                VStack(spacing: PrismMetrics.chromeGap) {
                    Color.clear
                        .frame(height: PrismMetrics.dockHeight)
                        .prismLiquidGlass(in: dockShape, kind: .player, interactive: false)
                        .offset(y: dockSwipeUpOffset)

                    Color.clear
                        .frame(height: PrismMetrics.navigationHeight)
                        .prismLiquidGlass(in: tabBarShape, kind: .navigation, interactive: false)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

private struct PrismMissingDestinationView: View {
    @Environment(\.prismColors) private var colors
    let onAutoPop: () -> Void

    var body: some View {
        PrismEmptyStateView(
            title: PrismL10n.tr("内容已不存在", "Item unavailable"),
            detail: PrismL10n.tr("正在返回上一页。", "Returning to the previous page."),
            systemName: "arrow.uturn.backward"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background)
        .onAppear {
            DispatchQueue.main.async {
                onAutoPop()
            }
        }
    }
}

private extension View {
    func tabVisibility(isSelected: Bool, index: Int, activeIndex: Int, animate: Bool) -> some View {
        self
            .opacity(isSelected ? 1 : 0)
            .offset(x: isSelected ? 0 : (index < activeIndex ? -12 : 12))
            .allowsHitTesting(isSelected)
            .accessibilityHidden(!isSelected)
            .zIndex(isSelected ? 1 : 0)
            .animation(animate ? .snappy(duration: 0.24) : nil, value: isSelected)
    }
}
