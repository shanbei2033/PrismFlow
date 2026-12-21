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

    static func == (lhs: PrismHomeRoute, rhs: PrismHomeRoute) -> Bool {
        switch (lhs, rhs) {
        case (.section(let a), .section(let b)): return a.id == b.id
        case (.search, .search), (.radio, .radio), (.settings, .settings), (.onlineSources, .onlineSources), (.equalizer, .equalizer): return true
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
        }
    }
}

private enum PrismLibraryRoute: Hashable {
    case settings
    case onlineSources
    case equalizer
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var appState: PrismAppState

    /// Captures the true system color scheme when FullPlay is NOT overriding `.preferredColorScheme(.dark)`
    /// so the 5 background tabs & Dock stay in Light Mode even while pulling down FullPlay!
    @State private var baseSystemScheme: ColorScheme = .dark
    @State private var didCaptureBaseScheme = false

    private var preferredScheme: ColorScheme? {
        switch appState.settings.themeMode {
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
        !reduceMotion && !appState.settings.reduceAnimations
    }

    var body: some View {
        let palette = PrismPaletteColors.forScheme(effectiveAppScheme)
        PrismRootShellView()
            .environment(\.colorScheme, effectiveAppScheme)
            .preferredColorScheme(appState.isFullPlayPresented ? .dark : preferredScheme)
            .tint(palette.primary)
            .environment(\.prismColors, palette)
            .environment(\.prismLiquidGlassEnabled, appState.settings.liquidGlassEnabled)
            .environment(\.prismAnimationsEnabled, !appState.settings.reduceAnimations)
            .onAppear {
                if !appState.isFullPlayPresented {
                    baseSystemScheme = systemColorScheme
                    didCaptureBaseScheme = true
                }
            }
            .onChange(of: systemColorScheme) { _, newScheme in
                if !appState.isFullPlayPresented {
                    baseSystemScheme = newScheme
                    didCaptureBaseScheme = true
                }
            }
            .onChange(of: effectiveAppScheme) { oldScheme, newScheme in
                guard oldScheme != newScheme, animateThemeSwitch, !appState.isFullPlayPresented else { return }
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
    @EnvironmentObject private var appState: PrismAppState

    // Independent NavigationStack paths for all 5 permanently-mounted tabs
    @State private var homePath: [PrismHomeRoute] = []
    @State private var artistsPath: [String] = []
    @State private var libraryPath: [PrismLibraryRoute] = []
    @State private var playlistsPath: [PrismPlaylistRoute] = []
    @State private var morePath: [PrismMoreRoute] = []

    // Deterministic measured-frame Dock Cover <-> FullPlay Cover zoom flight state
    @State private var dockCoverFrame: CGRect = .zero
    @State private var fullPlayCoverFrame: CGRect = .zero
    @State private var flightPhase: FullPlayFlightPhase = .closed
    @State private var heroCoverRect: CGRect = .zero
    @State private var heroCornerRadius: CGFloat = 10
    @State private var fullPlayChromeOpacity: Double = 0
    @State private var fullPlayControlsOpacity: Double = 0
    @State private var hasStartedHeroFlight: Bool = false
    @State private var flightToken: Int = 0

    public init() {}

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private var activeTab: PrismPage {
        switch appState.selectedPage {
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
        flightPhase != .closed && appState.playbackState.currentTrack != nil
    }

    private var isHeroCoverFlying: Bool {
        (flightPhase == .opening || flightPhase == .closing) && heroCoverRect.width > 1 && heroCoverRect.height > 1
    }

    public var body: some View {
        GeometryReader { rootProxy in
            ZStack(alignment: .bottom) {
                colors.background.ignoresSafeArea()

                // ALL 5 top-level tabs stay PERMANENTLY MOUNTED (ZERO .id() view destruction,
                // ZERO Home cover reload on tab switch, 100% preserved scroll position!).
                ZStack {
                    homeTabStack
                        .tabVisibility(isSelected: activeTabIndex == 0, index: 0, activeIndex: activeTabIndex, animate: animate)

                    artistsTabStack
                        .tabVisibility(isSelected: activeTabIndex == 1, index: 1, activeIndex: activeTabIndex, animate: animate)

                    libraryTabStack
                        .tabVisibility(isSelected: activeTabIndex == 2, index: 2, activeIndex: activeTabIndex, animate: animate)

                    playlistsTabStack
                        .tabVisibility(isSelected: activeTabIndex == 3, index: 3, activeIndex: activeTabIndex, animate: animate)

                    moreTabStack
                        .tabVisibility(isSelected: activeTabIndex == 4, index: 4, activeIndex: activeTabIndex, animate: animate)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Always-mounted status-bar safe-area protection gradient (never unmounted so the 5
                // background ScrollViews never shift by 2pt on FullPlay open/close; holds opaque coverage
                // through the full status bar height and fades cleanly over 10pt below!).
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
                        .opacity(isFullPlayMounted ? 0 : 1)
                        .allowsHitTesting(false)
                }

                // Floating Functional Layer: Liquid Glass Dock + Draggable Sliding 5-Tab Bar
                // Sits closely above the Home Indicator (~17pt on Face ID iPhones, 10pt on non-Face ID)
                // with a subtle bottom fade so scrolled content never pokes awkwardly beneath the Tab Bar!
                let chromeBottomPadding: CGFloat = rootProxy.safeAreaInsets.bottom >= 20
                    ? PrismMetrics.chromeBottomMarginFaceID
                    : PrismMetrics.chromeBottomMarginCompact

                // Vertically-greedy wrapper with `.ignoresSafeArea(.container, edges: .bottom)` so the
                // container genuinely expands into the 34pt bottom safe area (anchoring the Tab Bar at
                // 17pt from physical screen bottom — 4pt above the Home Indicator — while Spacer passes
                // all upper touches cleanly through to the 5 tabs!).
                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    VStack(spacing: PrismMetrics.chromeGap) {
                        LiquidGlassDock(
                            track: appState.playbackState.currentTrack,
                            resolvedArtworkUri: appState.resolvedArtworkURI(for: appState.playbackState.currentTrack),
                            isPlaying: appState.playbackState.isPlaying,
                            isLiveRadio: appState.radioState.active,
                            canSkipNext: appState.playbackState.canSkipNext,
                            artworkRevision: appState.artworkRevision,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            hideArtwork: flightPhase != .closed,
                            onOpenFullPlay: { openFullPlay(in: rootProxy) },
                            onTogglePlay: { appState.togglePlayPause() },
                            onNext: { appState.nextTrack() }
                        )

                        PrismFloatingTabBar(selectedPage: activeTab) { page in
                            selectTopTab(page)
                        }
                    }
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
                    .opacity(max(0.0, min(1.0, 1.0 - fullPlayChromeOpacity)))
                    .allowsHitTesting(flightPhase == .closed)
                }
                .ignoresSafeArea(.container, edges: .bottom)

                // Full Play Overlay: shares exact PrismRootSpace safe-area origin (only backdrop ignores safe area)
                // Defers TabView/Queue/Lyrics mounting during `.opening` zoom flight for zero-lag 120Hz entry!
                if isFullPlayMounted {
                    FullPlayView(
                        hideArtwork: isHeroCoverFlying,
                        chromeOpacity: fullPlayChromeOpacity,
                        controlsOpacity: fullPlayControlsOpacity,
                        deferSecondaryPages: flightPhase == .opening
                    ) { pullOffsetY, activePage in
                        dismissFullPlay(pullOffsetY: pullOffsetY, activePage: activePage, in: rootProxy)
                    }
                    .zIndex(10)
                }

                // Deterministic Root-Level Floating Hero Cover Flight (Dock 44x44 <-> FullPlay ~340x340)
                if isHeroCoverFlying, let track = appState.playbackState.currentTrack {
                    Group {
                        if appState.fullPlayArtworkTrackId == track.id, let fullImage = appState.fullPlayArtworkImage {
                            Color.clear
                                .overlay {
                                    Image(uiImage: fullImage)
                                        .resizable()
                                        .interpolation(.high)
                                        .scaledToFill()
                                }
                                .clipped()
                        } else {
                            ArtworkImageView(
                                uri: appState.resolvedArtworkURI(for: track),
                                cornerRadius: heroCornerRadius,
                                variantSeed: track.id,
                                revision: appState.artworkRevision,
                                targetPixelSize: 512,
                                onlineAllowed: appState.settings.onlineMaterialsEnabled
                            )
                        }
                    }
                    .frame(width: heroCoverRect.width, height: heroCoverRect.height)
                    .clipShape(RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous))
                    .shadow(
                        color: Color.black.opacity(heroCornerRadius > 14 ? 0.40 : 0.24),
                        radius: heroCornerRadius > 14 ? 26 : 8,
                        x: 0,
                        y: heroCornerRadius > 14 ? 14 : 4
                    )
                    .position(x: heroCoverRect.midX, y: heroCoverRect.midY)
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
                guard globalFrame.width > 80 && globalFrame.height > 80 else { return }
                let rootOrigin = rootProxy.frame(in: .global).origin
                let localFrame = globalFrame.offsetBy(dx: -rootOrigin.x, dy: -rootOrigin.y)
                let changed = abs(localFrame.origin.x - fullPlayCoverFrame.origin.x) > 0.5
                    || abs(localFrame.origin.y - fullPlayCoverFrame.origin.y) > 0.5
                    || abs(localFrame.width - fullPlayCoverFrame.width) > 0.5
                    || abs(localFrame.height - fullPlayCoverFrame.height) > 0.5
                if changed {
                    fullPlayCoverFrame = localFrame
                }
                if flightPhase == .opening && !hasStartedHeroFlight {
                    // Defer by 1 main-queue tick so Frame 0 (heroCoverRect = dockCoverFrame) commits
                    // before the spring launches to the exact measured resting frame (0.00pt error)!
                    let token = flightToken
                    DispatchQueue.main.async {
                        launchOpenHeroSpring(to: localFrame, token: token)
                    }
                } else if flightPhase == .opening && hasStartedHeroFlight {
                    let differs = abs(localFrame.origin.x - heroCoverRect.origin.x) > 1.0
                        || abs(localFrame.origin.y - heroCoverRect.origin.y) > 1.0
                        || abs(localFrame.width - heroCoverRect.width) > 1.0
                        || abs(localFrame.height - heroCoverRect.height) > 1.0
                    if differs {
                        if animate {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                                heroCoverRect = localFrame
                            }
                        } else {
                            heroCoverRect = localFrame
                        }
                    }
                }
            }
            .overlay(alignment: .top) {
                if let notice = appState.notice, !notice.isEmpty {
                    HStack(spacing: 10) {
                        Text(notice)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.onSurface)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button {
                            appState.dismissNotice()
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
            .animation(animate ? .easeInOut(duration: 0.22) : nil, value: appState.notice)
        }
        .sheet(item: $appState.activeSheet) { sheet in
            let sheetColors: PrismPaletteColors = appState.isFullPlayPresented ? .dark : colors
            let sheetScheme: ColorScheme = sheetColors.isDark ? .dark : .light
            PrismSheetRouterView(sheet: sheet)
                .environmentObject(appState)
                .environmentObject(appState.progressState)
                .environment(\.prismColors, sheetColors)
                .environment(\.colorScheme, sheetScheme)
                .environment(\.prismLiquidGlassEnabled, appState.settings.liquidGlassEnabled)
                .environment(\.prismAnimationsEnabled, !appState.settings.reduceAnimations)
        }
        .onChange(of: appState.playbackState.currentTrack == nil) { _, isNil in
            if isNil && flightPhase != .closed {
                flightToken &+= 1
                hasStartedHeroFlight = false
                flightPhase = .closed
                fullPlayChromeOpacity = 0
                fullPlayControlsOpacity = 0
                appState.isFullPlayPresented = false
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
                        onOpenEqualizer: { homePath.append(.equalizer) }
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
                if let artist = appState.artistGroups.first(where: { $0.id == artistId }) {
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
                        onOpenEqualizer: { libraryPath.append(.equalizer) }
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
                    if let playlist = appState.playlists.first(where: { $0.id == id }) {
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
                    if let album = appState.albumGroups.first(where: { $0.id == albumId }) {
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
                        onOpenEqualizer: { morePath.append(.equalizer) }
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
        appState.selectedPage = page
    }

    // MARK: - Deterministic Measured-Frame Cover Zoom Flight (Open & Dismiss)

    private func estimatedFullPlayCoverRect(in rootProxy: GeometryProxy) -> CGRect {
        if fullPlayCoverFrame.width > 80 && fullPlayCoverFrame.height > 80 {
            return fullPlayCoverFrame
        }
        return FullPlayLayoutMetrics.estimatedCoverRect(in: rootProxy.size)
    }

    private func launchOpenHeroSpring(to destination: CGRect, token: Int) {
        guard flightToken == token, flightPhase == .opening, !hasStartedHeroFlight else { return }
        hasStartedHeroFlight = true

        withAnimation(.spring(response: 0.40, dampingFraction: 0.88)) {
            heroCoverRect = destination
            heroCornerRadius = 18
            fullPlayChromeOpacity = 1.0
        } completion: {
            guard flightToken == token, flightPhase == .opening else { return }
            hasStartedHeroFlight = false
            fullPlayControlsOpacity = 1.0
            flightPhase = .open
        }

        // Fade title & transport controls in AFTER the rising cover clears the lower/middle area
        // so the flying cover never visually overlaps song title text.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.095) {
            guard flightToken == token, flightPhase == .opening || flightPhase == .open else { return }
            withAnimation(.easeOut(duration: 0.24)) {
                fullPlayControlsOpacity = 1.0
            }
        }
    }

    private func openFullPlay(in rootProxy: GeometryProxy) {
        guard flightPhase == .closed else { return }
        guard appState.playbackState.currentTrack != nil else {
            selectTopTab(.library)
            return
        }

        flightToken &+= 1
        let token = flightToken
        appState.activeSheet = nil

        if !animate || dockCoverFrame.width <= 10 {
            hasStartedHeroFlight = false
            fullPlayChromeOpacity = 1.0
            fullPlayControlsOpacity = 1.0
            flightPhase = .open
            appState.isFullPlayPresented = true
            return
        }

        let startRect = dockCoverFrame
        // Always invalidate cached fullPlayCoverFrame before open so Frame 0 measures the exact
        // resting rect for the CURRENT track (handles 1-line vs 2-line title, buffering, rotation).
        let fallbackTargetRect = FullPlayLayoutMetrics.estimatedCoverRect(in: rootProxy.size)

        var initTx = Transaction()
        initTx.disablesAnimations = true
        withTransaction(initTx) {
            fullPlayCoverFrame = .zero
            hasStartedHeroFlight = false
            heroCoverRect = startRect
            heroCornerRadius = 10
            fullPlayChromeOpacity = 0.0
            fullPlayControlsOpacity = 0.0
            flightPhase = .opening
            appState.isFullPlayPresented = true
        }

        // Fallback safety trigger if preference emission is delayed beyond ~2 frames (32ms)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.032) {
            guard flightToken == token, flightPhase == .opening, !hasStartedHeroFlight else { return }
            let dest = (fullPlayCoverFrame.width > 80 && fullPlayCoverFrame.height > 80)
                ? fullPlayCoverFrame
                : fallbackTargetRect
            launchOpenHeroSpring(to: dest, token: token)
        }
    }

    private func dismissFullPlay(pullOffsetY: CGFloat, activePage: Int, in rootProxy: GeometryProxy) {
        guard flightPhase == .open || flightPhase == .opening else { return }
        let wasOpeningInFlight = (flightPhase == .opening && hasStartedHeroFlight && heroCoverRect.width > 10)
        flightToken &+= 1
        let token = flightToken

        if !animate {
            hasStartedHeroFlight = false
            flightPhase = .closed
            fullPlayChromeOpacity = 0.0
            fullPlayControlsOpacity = 0.0
            appState.isFullPlayPresented = false
            return
        }

        let canFlyCover = activePage == 1 && dockCoverFrame.width > 10
        if canFlyCover {
            // If dismissed mid-open, continue from current heroCoverRect instead of teleporting!
            let startRect: CGRect
            if wasOpeningInFlight {
                startRect = heroCoverRect
            } else {
                let baseFullRect = estimatedFullPlayCoverRect(in: rootProxy)
                startRect = baseFullRect.offsetBy(dx: 0, dy: max(0, pullOffsetY))
            }

            var initTx = Transaction()
            initTx.disablesAnimations = true
            withTransaction(initTx) {
                hasStartedHeroFlight = false
                heroCoverRect = startRect
                heroCornerRadius = 18
                flightPhase = .closing
            }

            DispatchQueue.main.async {
                guard flightToken == token, flightPhase == .closing else { return }
                hasStartedHeroFlight = true
                withAnimation(.easeOut(duration: 0.14)) {
                    fullPlayControlsOpacity = 0.0
                }
                withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                    heroCoverRect = dockCoverFrame
                    heroCornerRadius = 10
                    fullPlayChromeOpacity = 0.0
                } completion: {
                    guard flightToken == token, flightPhase == .closing else { return }
                    hasStartedHeroFlight = false
                    fullPlayControlsOpacity = 0.0
                    flightPhase = .closed
                    appState.isFullPlayPresented = false
                }
            }
        } else {
            var initTx = Transaction()
            initTx.disablesAnimations = true
            withTransaction(initTx) {
                hasStartedHeroFlight = false
                flightPhase = .closing
                heroCoverRect = .zero
            }

            DispatchQueue.main.async {
                guard flightToken == token, flightPhase == .closing else { return }
                withAnimation(.easeInOut(duration: 0.24)) {
                    fullPlayControlsOpacity = 0.0
                    fullPlayChromeOpacity = 0.0
                } completion: {
                    guard flightToken == token, flightPhase == .closing else { return }
                    fullPlayControlsOpacity = 0.0
                    flightPhase = .closed
                    appState.isFullPlayPresented = false
                }
            }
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
            .animation(animate ? .easeOut(duration: 0.20) : nil, value: activeIndex)
    }
}
