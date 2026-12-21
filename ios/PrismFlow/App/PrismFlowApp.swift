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

// MARK: - Theme Host & Root Shell

private struct PrismThemeHostView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    /// Captures the true system color scheme when FullPlay is NOT presenting dark status-bar style
    /// so all 5 background tabs & Dock stay pinned in Light Mode even while pulling down FullPlay!
    @State private var baseSystemScheme: ColorScheme = .dark
    @State private var didCaptureBaseScheme = false

    /// Tracks whether FullPlay is currently open and whether it physically covers the iOS status bar
    /// so Light Mode status bar icons stay crisp BLACK whenever the white top edge is exposed during
    /// open/pull-down and flip to crisp WHITE only while FullPlay covers the status bar.
    @State private var isFullPlayOpen = false
    @State private var fullPlayCoversStatusBar = false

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

    private var appLanguage: PrismAppLanguage {
        PrismAppLanguage.parse(uiState.settings.preferredLanguage)
    }

    private var animateThemeSwitch: Bool {
        !reduceMotion && !uiState.settings.reduceAnimations
    }

    var body: some View {
        let palette = PrismPaletteColors.forScheme(effectiveAppScheme)
        let activeLanguage = appLanguage
        let statusBarScheme: ColorScheme? = (effectiveAppScheme == .light && fullPlayCoversStatusBar)
            ? .dark
            : preferredScheme

        PrismRootShellView(
            effectiveAppScheme: effectiveAppScheme,
            isFullPlayOpen: $isFullPlayOpen,
            fullPlayCoversStatusBar: $fullPlayCoversStatusBar
        )
        .environment(\.colorScheme, effectiveAppScheme)
        .preferredColorScheme(statusBarScheme)
        .tint(palette.primary)
        .environment(\.prismColors, palette)
        .environment(\.prismLanguage, activeLanguage)
        .environment(\.locale, Locale(identifier: activeLanguage.resolved.rawValue))
        .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
        .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
        .onAppear {
            if !isFullPlayOpen && !fullPlayCoversStatusBar {
                baseSystemScheme = systemColorScheme
                didCaptureBaseScheme = true
            }
            appActions?.setAppForeground(scenePhase == .active)
        }
        .onChange(of: scenePhase) { _, nextPhase in
            appActions?.setAppForeground(nextPhase == .active)
        }
        .onChange(of: systemColorScheme) { _, newScheme in
            if !isFullPlayOpen && !fullPlayCoversStatusBar {
                baseSystemScheme = newScheme
                didCaptureBaseScheme = true
            }
        }
        .onChange(of: effectiveAppScheme) { oldScheme, newScheme in
            guard oldScheme != newScheme, animateThemeSwitch, !isFullPlayOpen, !fullPlayCoversStatusBar else { return }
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
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    private let effectiveAppScheme: ColorScheme
    @Binding private var isFullPlayOpen: Bool
    @Binding private var fullPlayCoversStatusBar: Bool

    // Independent NavigationStack paths for all 5 tabs (lazy-mounted on first visit, then kept alive!)
    @State private var mountedTabs: Set<Int> = [0]
    @State private var homePath: [PrismHomeRoute] = []
    @State private var artistsPath: [String] = []
    @State private var libraryPath: [PrismLibraryRoute] = []
    @State private var playlistsPath: [PrismPlaylistRoute] = []
    @State private var morePath: [PrismMoreRoute] = []

    // Single atomic GPU FullPlay container presentation model (ZERO detached hero cover, ZERO opacity over glass!)
    @State private var isFullPlayMounted: Bool = false
    @State private var fullPlayPresentation = FullPlayPresentationModel()
    @State private var presentationToken: Int = 0
    @State private var statusBarSyncTask: Task<Void, Never>?

    public init(
        effectiveAppScheme: ColorScheme = .dark,
        isFullPlayOpen: Binding<Bool> = .constant(false),
        fullPlayCoversStatusBar: Binding<Bool> = .constant(false)
    ) {
        self.effectiveAppScheme = effectiveAppScheme
        self._isFullPlayOpen = isFullPlayOpen
        self._fullPlayCoversStatusBar = fullPlayCoversStatusBar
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

    private func fullScreenHeight(in rootProxy: GeometryProxy) -> CGFloat {
        rootProxy.size.height + rootProxy.safeAreaInsets.top + rootProxy.safeAreaInsets.bottom
    }

    public var body: some View {
        let _ = appLanguage

        GeometryReader { rootProxy in
            let currentTrack = uiState.playbackState.currentTrack
            let resolvedDockArt = resolvedDockArtworkURI(for: currentTrack)
            let chromeBottomPadding: CGFloat = rootProxy.safeAreaInsets.bottom >= 20
                ? PrismMetrics.chromeBottomMarginFaceID
                : PrismMetrics.chromeBottomMarginCompact

            ZStack(alignment: .bottom) {
                colors.background.ignoresSafeArea()

                // Background Tabs + Floating Chrome Layer: explicitly pinned to `effectiveAppScheme`
                // and kept strictly at scale = 1.0 (zero Dock/TabBar vertical jump on open/dismiss!).
                ZStack(alignment: .bottom) {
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

                    // Floating Functional Layer: 1-Pass Shared GPU Glass behind crisp Dock & 5-Tab Bar.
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
                        .allowsHitTesting(!isFullPlayOpen)
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                }
                .environment(\.colorScheme, effectiveAppScheme)
                .allowsHitTesting(!isFullPlayOpen)
                .accessibilityHidden(isFullPlayOpen)
                .modifier(PrismBackgroundRecedeModifier(model: fullPlayPresentation))
                .zIndex(0)

                // Top status-bar protection backdrop pinned strictly to physical `0..<topInset` + 6pt soft fade
                // (zIndex 5: above tabs zIndex 0, below FullPlay zIndex 10), mirroring `PrismBackgroundRecedeModifier`'s
                // exact lightweight veil opacity so pulling down FullPlay shows zero horizontal color seam.
                if rootProxy.safeAreaInsets.top > 0 {
                    PrismStatusBarBackdrop(
                        color: colors.background,
                        topInset: rootProxy.safeAreaInsets.top,
                        presentationModel: fullPlayPresentation
                    )
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .zIndex(5)
                }

                // Single Atomic GPU FullPlay Overlay:
                // Mounted at opacity 1.0 from Frame 0 with real artwork, real AmbientFluidBackdrop,
                // and Frame-0 native `.glassEffect(.clear.interactive())` buttons (ZERO tree swap, ZERO flash!).
                if isFullPlayMounted && currentTrack != nil {
                    FullPlayPullContainer(
                        presentationModel: fullPlayPresentation,
                        externalSafeAreaInsets: rootProxy.safeAreaInsets
                    ) { pullOffsetY, activePage in
                        dismissFullPlay(pullOffsetY: pullOffsetY, activePage: activePage, in: rootProxy)
                    }
                    .allowsHitTesting(isFullPlayOpen)
                    .zIndex(10)
                }
            }
            .coordinateSpace(name: "PrismRootSpace")
            .background {
                FullPlayStatusBarSyncView(
                    model: fullPlayPresentation,
                    coversStatusBar: $fullPlayCoversStatusBar
                )
            }
            .onAppear {
                fullPlayPresentation.activeTopInset = rootProxy.safeAreaInsets.top
                fullPlayPresentation.syncStatusBarCoverage()
            }
            .onChange(of: rootProxy.safeAreaInsets.top) { _, nextTop in
                fullPlayPresentation.activeTopInset = nextTop
                fullPlayPresentation.syncStatusBarCoverage()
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
                    .environment(\.prismLanguage, appLanguage)
                    .environment(\.locale, Locale(identifier: appLanguage.resolved.rawValue))
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
                    .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
            } else {
                PrismSheetRouterView(sheet: sheet)
                    .environment(uiState)
                    .environment(\.prismColors, sheetColors)
                    .environment(\.prismLanguage, appLanguage)
                    .environment(\.locale, Locale(identifier: appLanguage.resolved.rawValue))
                    .environment(\.colorScheme, sheetScheme)
                    .preferredColorScheme(sheetScheme)
                    .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
                    .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
            }
        }
        .onChange(of: uiState.currentTrackId == nil) { _, isNil in
            if isNil && (isFullPlayMounted || isFullPlayOpen) {
                presentationToken &+= 1
                statusBarSyncTask?.cancel()
                statusBarSyncTask = nil
                isFullPlayOpen = false
                isFullPlayMounted = false
                fullPlayPresentation.isOpen = false
                fullPlayPresentation.containerOffsetY = 0
                fullPlayPresentation.pullOffsetY = 0
                fullPlayPresentation.cornerRadius = 0
                fullPlayPresentation.coverScale = 1.0
                fullPlayPresentation.coverOffsetY = 0
                fullPlayPresentation.recedeProgress = 0.0
                fullPlayPresentation.isPulling = false
                fullPlayPresentation.isSettledOpen = false
                fullPlayPresentation.hasTriggeredDismiss = false
                fullPlayPresentation.syncStatusBarCoverage()
                appActions?.isFullPlayPresented = false
                appActions?.setLyricsPageActive(false)
            }
        }
    }

    // MARK: - 5 Permanently-Mounted Native NavigationStack Tabs

    private var homeTabStack: some View {
        NavigationStack(path: $homePath) {
            HomeView(
                onOpenSearch: {
                    if homePath.last != .search {
                        homePath.append(.search)
                    }
                },
                onOpenRadio: {
                    if homePath.last != .radio {
                        homePath.append(.radio)
                    }
                },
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

    // MARK: - Single Atomic GPU FullPlay Presentation (Open & Dismiss)

    private func openFullPlay(in rootProxy: GeometryProxy) {
        guard !isFullPlayOpen else { return }
        guard uiState.playbackState.currentTrack != nil else {
            selectTopTab(.library)
            return
        }

        presentationToken &+= 1
        let token = presentationToken
        statusBarSyncTask?.cancel()
        statusBarSyncTask = nil
        appActions?.activeSheet = nil

        let screenH = fullScreenHeight(in: rootProxy)
        let topInset = rootProxy.safeAreaInsets.top
        fullPlayPresentation.activeScreenHeight = screenH
        fullPlayPresentation.activeTopInset = topInset

        if !animate {
            fullPlayPresentation.containerOffsetY = 0
            fullPlayPresentation.pullOffsetY = 0
            fullPlayPresentation.cornerRadius = 0
            fullPlayPresentation.coverScale = 1.0
            fullPlayPresentation.coverOffsetY = 0
            fullPlayPresentation.recedeProgress = 1.0
            fullPlayPresentation.isPulling = false
            fullPlayPresentation.isSettledOpen = true
            fullPlayPresentation.hasTriggeredDismiss = false
            fullPlayPresentation.isOpen = true
            fullPlayPresentation.syncStatusBarCoverage()
            isFullPlayMounted = true
            isFullPlayOpen = true
            appActions?.isFullPlayPresented = true
            return
        }

        if isFullPlayMounted {
            // Re-open smoothly from an interrupted dismiss mid-flight without resetting position or skipping a frame.
            let wasBelowStatusBar = !FullPlayPagerMetrics.coversStatusBar(
                isOpen: true,
                hasTriggeredDismiss: false,
                containerOffsetY: fullPlayPresentation.containerOffsetY,
                pullOffsetY: fullPlayPresentation.pullOffsetY,
                topInset: topInset
            )
            fullPlayPresentation.hasTriggeredDismiss = false
            fullPlayPresentation.isPulling = false
            fullPlayPresentation.isSettledOpen = false
            fullPlayPresentation.isOpen = true
            isFullPlayOpen = true
            appActions?.isFullPlayPresented = true
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                fullPlayPresentation.containerOffsetY = 0
                fullPlayPresentation.pullOffsetY = 0
                fullPlayPresentation.cornerRadius = 0
                fullPlayPresentation.coverScale = 1.0
                fullPlayPresentation.coverOffsetY = 0
                fullPlayPresentation.recedeProgress = 1.0
            } completion: {
                guard presentationToken == token,
                      isFullPlayOpen,
                      !fullPlayPresentation.isPulling,
                      !fullPlayPresentation.hasTriggeredDismiss else { return }
                fullPlayPresentation.isSettledOpen = true
                fullPlayPresentation.syncStatusBarCoverage()
            }
            if !wasBelowStatusBar {
                fullPlayPresentation.syncStatusBarCoverage()
            } else {
                statusBarSyncTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 140_000_000)
                    guard !Task.isCancelled,
                          presentationToken == token,
                          isFullPlayOpen,
                          !fullPlayPresentation.hasTriggeredDismiss else { return }
                    fullPlayPresentation.syncStatusBarCoverage()
                }
            }
            return
        }

        // Stage Frame 0 cleanly at the bottom Mini-Player Dock (opacity 1.0, native glass mounted stably!)
        let startY = FullPlayPagerMetrics.collapsedContainerOffsetY(screenHeight: screenH)
        var initTx = Transaction()
        initTx.disablesAnimations = true
        withTransaction(initTx) {
            fullPlayPresentation.containerOffsetY = startY
            fullPlayPresentation.pullOffsetY = 0
            fullPlayPresentation.cornerRadius = 36
            fullPlayPresentation.coverScale = FullPlayPagerMetrics.openStartCoverScale
            fullPlayPresentation.coverOffsetY = 24
            fullPlayPresentation.recedeProgress = 0.0
            fullPlayPresentation.isPulling = false
            fullPlayPresentation.isSettledOpen = false
            fullPlayPresentation.hasTriggeredDismiss = false
            fullPlayPresentation.isOpen = true
            fullPlayPresentation.syncStatusBarCoverage()
            isFullPlayMounted = true
            isFullPlayOpen = true
            appActions?.isFullPlayPresented = true
        }

        // Launch ONE unified GPU expansion spring (0.36s, damping 0.88) expanding cover 0.56 -> 1.0 in lockstep.
        DispatchQueue.main.async {
            guard presentationToken == token,
                  isFullPlayOpen,
                  !fullPlayPresentation.isPulling,
                  !fullPlayPresentation.hasTriggeredDismiss else { return }
            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                fullPlayPresentation.containerOffsetY = 0
                fullPlayPresentation.pullOffsetY = 0
                fullPlayPresentation.cornerRadius = 0
                fullPlayPresentation.coverScale = 1.0
                fullPlayPresentation.coverOffsetY = 0
                fullPlayPresentation.recedeProgress = 1.0
            } completion: {
                guard presentationToken == token,
                      isFullPlayOpen,
                      !fullPlayPresentation.isPulling,
                      !fullPlayPresentation.hasTriggeredDismiss else { return }
                fullPlayPresentation.isSettledOpen = true
                fullPlayPresentation.syncStatusBarCoverage()
            }
            // Flip Light Mode status bar to white right as the rising FullPlay sheet reaches the top edge.
            statusBarSyncTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled,
                      presentationToken == token,
                      isFullPlayOpen,
                      !fullPlayPresentation.hasTriggeredDismiss else { return }
                fullPlayPresentation.syncStatusBarCoverage()
            }
        }
    }

    private func dismissFullPlay(pullOffsetY: CGFloat, activePage: Int, in rootProxy: GeometryProxy) {
        _ = pullOffsetY
        _ = activePage
        guard isFullPlayMounted else { return }

        presentationToken &+= 1
        let token = presentationToken
        statusBarSyncTask?.cancel()
        statusBarSyncTask = nil
        isFullPlayOpen = false
        fullPlayPresentation.activeTopInset = rootProxy.safeAreaInsets.top
        fullPlayPresentation.isOpen = false
        fullPlayPresentation.isSettledOpen = false
        fullPlayPresentation.isPulling = false
        fullPlayPresentation.hasTriggeredDismiss = true
        fullPlayPresentation.syncStatusBarCoverage()

        if !animate {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                isFullPlayMounted = false
                fullPlayPresentation.isOpen = false
                fullPlayPresentation.containerOffsetY = 0
                fullPlayPresentation.pullOffsetY = 0
                fullPlayPresentation.cornerRadius = 0
                fullPlayPresentation.coverScale = 1.0
                fullPlayPresentation.coverOffsetY = 0
                fullPlayPresentation.recedeProgress = 0.0
                fullPlayPresentation.hasTriggeredDismiss = false
                fullPlayPresentation.syncStatusBarCoverage()
                appActions?.isFullPlayPresented = false
                appActions?.setLyricsPageActive(false)
            }
            return
        }

        let screenH = fullScreenHeight(in: rootProxy)
        fullPlayPresentation.activeScreenHeight = screenH

        // Fold live pullOffsetY into containerOffsetY and lock recedeProgress / cornerRadius / coverScale /
        // coverOffsetY to their exact current visual values in a disabled transaction so releasing a pull-down
        // NEVER snaps artwork or background dim before gliding smoothly into the Mini-Player Dock!
        let currentTotalY = max(0, fullPlayPresentation.containerOffsetY + fullPlayPresentation.pullOffsetY)
        let currentRecede = FullPlayPagerMetrics.effectiveRecede(
            recedeProgress: fullPlayPresentation.recedeProgress,
            pullOffsetY: fullPlayPresentation.pullOffsetY,
            screenHeight: screenH
        )
        let currentRadius = FullPlayPagerMetrics.containerCornerRadius(
            baseRadius: fullPlayPresentation.cornerRadius,
            totalOffsetY: currentTotalY
        )
        let currentCoverScale = FullPlayPagerMetrics.interactiveCoverScale(
            baseCoverScale: fullPlayPresentation.coverScale,
            pullOffsetY: fullPlayPresentation.pullOffsetY,
            screenHeight: screenH
        )
        let currentCoverOffsetY = FullPlayPagerMetrics.interactiveCoverOffsetY(
            baseCoverOffsetY: fullPlayPresentation.coverOffsetY,
            pullOffsetY: fullPlayPresentation.pullOffsetY,
            screenHeight: screenH
        )
        var foldTx = Transaction()
        foldTx.disablesAnimations = true
        withTransaction(foldTx) {
            fullPlayPresentation.containerOffsetY = currentTotalY
            fullPlayPresentation.pullOffsetY = 0
            fullPlayPresentation.cornerRadius = currentRadius
            fullPlayPresentation.coverScale = currentCoverScale
            fullPlayPresentation.coverOffsetY = currentCoverOffsetY
            fullPlayPresentation.recedeProgress = currentRecede
        }

        // Single continuous GPU spring smoothly shrinks cover -> 0.42 & glides past bottom bezel before unmount!
        withAnimation(.spring(response: 0.34, dampingFraction: 0.90)) {
            fullPlayPresentation.containerOffsetY = screenH + 24
            fullPlayPresentation.cornerRadius = 36
            fullPlayPresentation.coverScale = FullPlayPagerMetrics.dismissTargetCoverScale
            fullPlayPresentation.coverOffsetY = FullPlayPagerMetrics.maxInteractiveCoverOffsetY
            fullPlayPresentation.recedeProgress = 0.0
        } completion: {
            guard presentationToken == token, !isFullPlayOpen else { return }
            var settleTx = Transaction()
            settleTx.disablesAnimations = true
            withTransaction(settleTx) {
                isFullPlayMounted = false
                fullPlayPresentation.isOpen = false
                fullPlayPresentation.containerOffsetY = 0
                fullPlayPresentation.pullOffsetY = 0
                fullPlayPresentation.cornerRadius = 0
                fullPlayPresentation.coverScale = 1.0
                fullPlayPresentation.coverOffsetY = 0
                fullPlayPresentation.recedeProgress = 0.0
                fullPlayPresentation.hasTriggeredDismiss = false
                fullPlayPresentation.syncStatusBarCoverage()
                appActions?.isFullPlayPresented = false
                appActions?.setLyricsPageActive(false)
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
                hideArtwork: false,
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

/// Top status-bar protection backdrop pinned strictly to physical `0..<topInset` plus a 6pt soft fade
/// (inside `PrismPageHeader`'s 10pt top padding). Mirrors `PrismBackgroundRecedeModifier`'s exact lightweight
/// veil opacity (`0.22 * effectiveRecede`) so pulling down FullPlay shows zero horizontal color seam.
private struct PrismStatusBarBackdrop: View {
    let color: Color
    let topInset: CGFloat
    let presentationModel: FullPlayPresentationModel

    var body: some View {
        let veilOpacity = FullPlayPagerMetrics.backgroundVeilOpacity(
            recedeProgress: presentationModel.recedeProgress,
            pullOffsetY: presentationModel.pullOffsetY,
            screenHeight: presentationModel.activeScreenHeight
        )
        VStack(spacing: 0) {
            ZStack {
                color
                Color.black.opacity(veilOpacity)
            }
            .frame(height: topInset)

            ZStack {
                color
                Color.black.opacity(veilOpacity)
            }
            .frame(height: 6)
            .mask(
                LinearGradient(
                    colors: [.black, .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Isolated boolean observer syncing `FullPlayPresentationModel.coversStatusBar` into `PrismThemeHostView`
/// ONLY when crossing the status-bar threshold (zero 120Hz body re-evaluations during pull-down drags).
private struct FullPlayStatusBarSyncView: View {
    let model: FullPlayPresentationModel
    @Binding var coversStatusBar: Bool

    var body: some View {
        let covers = model.coversStatusBar
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                if coversStatusBar != covers {
                    coversStatusBar = covers
                }
            }
            .onChange(of: covers) { _, next in
                if coversStatusBar != next {
                    coversStatusBar = next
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
            .animation(animate ? .snappy(duration: 0.24) : nil, value: isSelected)
    }
}
