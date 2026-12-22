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

    /// Hoisted single-scalar FullPlay presentation model passed by reference into `PrismRootShellView`
    /// so opening, 120Hz pull-down drags, and closing trigger ZERO `PrismThemeHostView.body` or
    /// `PrismRootShellView.body` re-evaluations!
    @State private var fullPlayPresentation = FullPlayPresentationModel()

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

        PrismRootShellView(
            effectiveAppScheme: effectiveAppScheme,
            presentationModel: fullPlayPresentation
        )
        .environment(\.colorScheme, effectiveAppScheme)
        .modifier(
            PrismStatusBarSchemeModifier(
                model: fullPlayPresentation,
                effectiveAppScheme: effectiveAppScheme,
                preferredScheme: preferredScheme
            )
        )
        .tint(palette.primary)
        .environment(\.prismColors, palette)
        .environment(\.prismLanguage, activeLanguage)
        .environment(\.locale, Locale(identifier: activeLanguage.resolved.rawValue))
        .environment(\.prismLiquidGlassEnabled, uiState.settings.liquidGlassEnabled)
        .environment(\.prismAnimationsEnabled, !uiState.settings.reduceAnimations)
        .onAppear {
            if !fullPlayPresentation.isOpen && !fullPlayPresentation.coversStatusBar {
                baseSystemScheme = systemColorScheme
                didCaptureBaseScheme = true
            }
            appActions?.setAppForeground(scenePhase == .active)
        }
        .onChange(of: scenePhase) { _, nextPhase in
            appActions?.setAppForeground(nextPhase == .active)
        }
        .onChange(of: systemColorScheme) { _, newScheme in
            if !fullPlayPresentation.isOpen && !fullPlayPresentation.coversStatusBar {
                baseSystemScheme = newScheme
                didCaptureBaseScheme = true
            }
        }
        .onChange(of: effectiveAppScheme) { oldScheme, newScheme in
            guard oldScheme != newScheme,
                  animateThemeSwitch,
                  !fullPlayPresentation.isOpen,
                  !fullPlayPresentation.coversStatusBar else { return }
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
    private let externalPresentationModel: FullPlayPresentationModel?

    // Independent NavigationStack paths for all 5 tabs (lazy-mounted on first visit, then kept alive!)
    @State private var mountedTabs: Set<Int> = [0]
    @State private var homePath: [PrismHomeRoute] = []
    @State private var artistsPath: [String] = []
    @State private var libraryPath: [PrismLibraryRoute] = []
    @State private var playlistsPath: [PrismPlaylistRoute] = []
    @State private var morePath: [PrismMoreRoute] = []

    // Warm-shell FullPlay lifecycle: mounted once on first open, kept warm off-screen while currentTrack != nil
    @State private var isFullPlayMounted: Bool = false
    @State private var fallbackPresentationModel = FullPlayPresentationModel()

    public init(
        effectiveAppScheme: ColorScheme = .dark,
        presentationModel: FullPlayPresentationModel? = nil
    ) {
        self.effectiveAppScheme = effectiveAppScheme
        self.externalPresentationModel = presentationModel
    }

    private var fullPlayPresentation: FullPlayPresentationModel {
        externalPresentationModel ?? fallbackPresentationModel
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

    private static func rectsNearlyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= 0.25
            && abs(lhs.origin.y - rhs.origin.y) <= 0.25
            && abs(lhs.size.width - rhs.size.width) <= 0.25
            && abs(lhs.size.height - rhs.size.height) <= 0.25
    }

    public var body: some View {
        let _ = appLanguage

        GeometryReader { rootProxy in
            let currentTrack = uiState.playbackState.currentTrack
            let resolvedDockArt = resolvedDockArtworkURI(for: currentTrack)
            let chromeBottomPadding: CGFloat = rootProxy.safeAreaInsets.bottom >= 20
                ? PrismMetrics.chromeBottomMarginFaceID
                : PrismMetrics.chromeBottomMarginCompact
            let fallbackDockRect = FullPlayLayoutMetrics.fallbackDockCoverRectInRootSpace(
                rootSize: rootProxy.size,
                safeAreaInsets: rootProxy.safeAreaInsets,
                chromeBottomPadding: chromeBottomPadding
            )
            let fallbackFullRect = FullPlayLayoutMetrics.coverRectInRootSpace(
                rootSize: rootProxy.size,
                safeAreaInsets: rootProxy.safeAreaInsets,
                compact: false
            )

            ZStack(alignment: .bottom) {
                colors.background.ignoresSafeArea()

                // Background Tabs + Floating Chrome Layer: explicitly pinned to `effectiveAppScheme`,
                // kept strictly at scale = 1.0, and 100% free of any 120Hz presentation wrapper!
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
                            presentationModel: fullPlayPresentation,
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
                        .modifier(PrismFullPlayOpenHitTestModifier(model: fullPlayPresentation, enabledWhenOpen: false))
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                }
                .environment(\.colorScheme, effectiveAppScheme)
                .modifier(PrismBackgroundInteractionModifier(model: fullPlayPresentation))
                .zIndex(0)

                // 100% static top status-bar protection backdrop pinned to `0..<topInset` + 6pt soft fade
                // (zIndex 5: above tabs zIndex 0, below sibling veil zIndex 6 & FullPlay zIndex 10).
                if rootProxy.safeAreaInsets.top > 0 {
                    PrismStatusBarBackdrop(
                        color: colors.background,
                        topInset: rootProxy.safeAreaInsets.top
                    )
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .zIndex(5)
                }

                // 1-line sibling dark veil at zIndex 6 (ABOVE static status bar backdrop, BELOW FullPlay)
                // so ZERO modifiers wrapping the 5 tabs or Dock ever invalidate at 120Hz!
                PrismFullPlayVeilOverlay(model: fullPlayPresentation)
                    .zIndex(6)

                // Warm-shell GPU FullPlay Overlay (zIndex 10):
                // Mounted once on first open at opacity 1.0 and kept warm off-screen while currentTrack != nil.
                if isFullPlayMounted && currentTrack != nil {
                    FullPlayPullContainer(
                        presentationModel: fullPlayPresentation,
                        externalSafeAreaInsets: rootProxy.safeAreaInsets
                    ) { velocityY, activePage in
                        dismissFullPlay(velocityY: velocityY, activePage: activePage, in: rootProxy)
                    }
                    .zIndex(10)
                }

                // Shared-Element Hero Cover Overlay (zIndex 15):
                // Flies clock-locked between Dock (44x44 r=10) and FullPlay (artSize x artSize r=18).
                FullPlayHeroCoverOverlay(
                    model: fullPlayPresentation,
                    fallbackDockRect: fallbackDockRect,
                    fallbackFullRect: fallbackFullRect
                )
                .frame(width: rootProxy.size.width, height: rootProxy.size.height)
                .allowsHitTesting(false)
                .zIndex(15)
            }
            .coordinateSpace(name: "PrismRootSpace")
            .onPreferenceChange(PrismDockCoverFrameKey.self) { rect in
                guard rect.width > 1, rect.height > 1 else { return }
                if !Self.rectsNearlyEqual(fullPlayPresentation.dockCoverRect, rect) {
                    fullPlayPresentation.dockCoverRect = rect
                }
            }
            .onPreferenceChange(PrismFullPlayCoverFrameKey.self) { rect in
                guard rect.width > 1,
                      rect.height > 1,
                      rect.minX >= -1,
                      rect.maxX <= rootProxy.size.width + 1,
                      fullPlayPresentation.isSettledOpen,
                      !fullPlayPresentation.isPulling,
                      abs(fullPlayPresentation.progress - 1.0) < 0.001 else {
                    return
                }
                if !Self.rectsNearlyEqual(fullPlayPresentation.fullPlayCoverRect, rect) {
                    fullPlayPresentation.fullPlayCoverRect = rect
                }
            }
            .onAppear {
                fullPlayPresentation.activeScreenHeight = fullScreenHeight(in: rootProxy)
                fullPlayPresentation.activeTopInset = rootProxy.safeAreaInsets.top
                fullPlayPresentation.activeBottomInset = rootProxy.safeAreaInsets.bottom
            }
            .onChange(of: rootProxy.size) { _, _ in
                fullPlayPresentation.activeScreenHeight = fullScreenHeight(in: rootProxy)
                fullPlayPresentation.dockCoverRect = .zero
                fullPlayPresentation.fullPlayCoverRect = .zero
            }
            .onChange(of: rootProxy.safeAreaInsets.top) { _, nextTop in
                fullPlayPresentation.activeTopInset = nextTop
                fullPlayPresentation.activeScreenHeight = fullScreenHeight(in: rootProxy)
            }
            .onChange(of: rootProxy.safeAreaInsets.bottom) { _, nextBottom in
                fullPlayPresentation.activeBottomInset = nextBottom
                fullPlayPresentation.activeScreenHeight = fullScreenHeight(in: rootProxy)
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
                    .modifier(PrismNoticeTopPaddingModifier(model: fullPlayPresentation))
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
            if isNil && (isFullPlayMounted || fullPlayPresentation.isVisible || fullPlayPresentation.isOpen) {
                fullPlayPresentation.bumpTransitionEpoch()
                var resetTx = Transaction()
                resetTx.disablesAnimations = true
                withTransaction(resetTx) {
                    isFullPlayMounted = false
                    fullPlayPresentation.markDismissed()
                    fullPlayPresentation.fullPlayCoverRect = .zero
                    appActions?.isFullPlayPresented = false
                    appActions?.setLyricsPageActive(false)
                }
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

    // MARK: - Single-Scalar 120Hz FullPlay Presentation (Open, Mid-Flight Retarget & Dismiss)

    private func openFullPlay(in rootProxy: GeometryProxy) {
        guard !fullPlayPresentation.isOpen else { return }
        guard uiState.playbackState.currentTrack != nil else {
            selectTopTab(.library)
            return
        }

        let epoch = fullPlayPresentation.bumpTransitionEpoch()
        appActions?.activeSheet = nil

        let screenH = fullScreenHeight(in: rootProxy)
        let topInset = rootProxy.safeAreaInsets.top
        let bottomInset = rootProxy.safeAreaInsets.bottom
        let chromeBottomPadding: CGFloat = bottomInset >= 20
            ? PrismMetrics.chromeBottomMarginFaceID
            : PrismMetrics.chromeBottomMarginCompact
        let fallbackDock = FullPlayLayoutMetrics.fallbackDockCoverRectInRootSpace(
            rootSize: rootProxy.size,
            safeAreaInsets: rootProxy.safeAreaInsets,
            chromeBottomPadding: chromeBottomPadding
        )
        let fallbackFull = FullPlayLayoutMetrics.coverRectInRootSpace(
            rootSize: rootProxy.size,
            safeAreaInsets: rootProxy.safeAreaInsets,
            compact: false
        )

        fullPlayPresentation.activeScreenHeight = screenH
        fullPlayPresentation.activeTopInset = topInset
        fullPlayPresentation.activeBottomInset = bottomInset
        if fullPlayPresentation.dockCoverRect.width <= 1 || fullPlayPresentation.dockCoverRect.height <= 1 {
            fullPlayPresentation.dockCoverRect = fallbackDock
        }
        if fullPlayPresentation.fullPlayCoverRect.width <= 1 || fullPlayPresentation.fullPlayCoverRect.height <= 1 {
            fullPlayPresentation.fullPlayCoverRect = fallbackFull
        }

        if !animate {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                if !isFullPlayMounted { isFullPlayMounted = true }
                fullPlayPresentation.markSettledOpen()
                appActions?.isFullPlayPresented = true
            }
            return
        }

        // Mid-dismiss interruption: smoothly retarget from current live progress -> 1.0 synchronously!
        if isFullPlayMounted && fullPlayPresentation.isVisible {
            var resumeTx = Transaction()
            resumeTx.disablesAnimations = true
            withTransaction(resumeTx) {
                fullPlayPresentation.hasTriggeredDismiss = false
                fullPlayPresentation.isPulling = false
                fullPlayPresentation.isSettledOpen = false
                fullPlayPresentation.hasLatchedDragStatusBarClear = false
                fullPlayPresentation.isOpen = true
                appActions?.isFullPlayPresented = true
            }
            withAnimation(.interpolatingSpring(mass: 1.0, stiffness: 320, damping: 32, initialVelocity: 0)) {
                fullPlayPresentation.progress = 1.0
            } completion: {
                guard fullPlayPresentation.transitionEpoch == epoch,
                      fullPlayPresentation.isOpen,
                      !fullPlayPresentation.isPulling,
                      !fullPlayPresentation.hasTriggeredDismiss else { return }
                var settleTx = Transaction()
                settleTx.disablesAnimations = true
                withTransaction(settleTx) {
                    fullPlayPresentation.markSettledOpen()
                }
            }
            return
        }

        // Cold 1st open OR warm 2nd+ open from closed state:
        // Stage Frame 0 cleanly at Dock (`progress = 0.0`, `isHeroCoverActive = true`, `opacity = 1.0`).
        var initTx = Transaction()
        initTx.disablesAnimations = true
        withTransaction(initTx) {
            fullPlayPresentation.progress = 0.0
            fullPlayPresentation.liveProgress = 0.0
            fullPlayPresentation.isVisible = true
            fullPlayPresentation.isOpen = true
            fullPlayPresentation.isPulling = false
            fullPlayPresentation.isSettledOpen = false
            fullPlayPresentation.hasTriggeredDismiss = false
            fullPlayPresentation.hasLatchedDragStatusBarClear = false
            fullPlayPresentation.isHeroCoverActive = true
            if !isFullPlayMounted { isFullPlayMounted = true }
            appActions?.isFullPlayPresented = true
        }

        // Wait strictly until the next display vsync AFTER CA::Transaction::commit() renders Frame 0
        // so Hero Cover and FullPlay always launch cleanly from `progress = 0.0` (never teleporting!).
        PrismNextFrameScheduler.schedule {
            guard fullPlayPresentation.transitionEpoch == epoch,
                  fullPlayPresentation.isOpen,
                  !fullPlayPresentation.isPulling,
                  !fullPlayPresentation.hasTriggeredDismiss else { return }
            withAnimation(.interpolatingSpring(mass: 1.0, stiffness: 320, damping: 32, initialVelocity: 0)) {
                fullPlayPresentation.progress = 1.0
            } completion: {
                guard fullPlayPresentation.transitionEpoch == epoch,
                      fullPlayPresentation.isOpen,
                      !fullPlayPresentation.isPulling,
                      !fullPlayPresentation.hasTriggeredDismiss else { return }
                var settleTx = Transaction()
                settleTx.disablesAnimations = true
                withTransaction(settleTx) {
                    fullPlayPresentation.markSettledOpen()
                }
            }
        }
    }

    private func dismissFullPlay(velocityY: CGFloat, activePage: Int, in rootProxy: GeometryProxy) {
        guard isFullPlayMounted && fullPlayPresentation.isVisible else { return }

        let epoch = fullPlayPresentation.bumpTransitionEpoch()

        let screenH = fullScreenHeight(in: rootProxy)
        let topInset = rootProxy.safeAreaInsets.top
        let bottomInset = rootProxy.safeAreaInsets.bottom
        let chromeBottomPadding: CGFloat = bottomInset >= 20
            ? PrismMetrics.chromeBottomMarginFaceID
            : PrismMetrics.chromeBottomMarginCompact
        let fallbackDock = FullPlayLayoutMetrics.fallbackDockCoverRectInRootSpace(
            rootSize: rootProxy.size,
            safeAreaInsets: rootProxy.safeAreaInsets,
            chromeBottomPadding: chromeBottomPadding
        )
        let fallbackFull = FullPlayLayoutMetrics.coverRectInRootSpace(
            rootSize: rootProxy.size,
            safeAreaInsets: rootProxy.safeAreaInsets,
            compact: false
        )

        fullPlayPresentation.activeScreenHeight = screenH
        fullPlayPresentation.activeTopInset = topInset
        fullPlayPresentation.activeBottomInset = bottomInset
        if fullPlayPresentation.dockCoverRect.width <= 1 || fullPlayPresentation.dockCoverRect.height <= 1 {
            fullPlayPresentation.dockCoverRect = fallbackDock
        }
        if fullPlayPresentation.fullPlayCoverRect.width <= 1 || fullPlayPresentation.fullPlayCoverRect.height <= 1 {
            fullPlayPresentation.fullPlayCoverRect = fallbackFull
        }

        if !animate {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                fullPlayPresentation.markDismissed()
                appActions?.isFullPlayPresented = false
                appActions?.setLyricsPageActive(false)
            }
            return
        }

        let shouldShowHero = (activePage == FullPlayPagerMetrics.coverPage)
        let needsHeroStageFrame = shouldShowHero && !fullPlayPresentation.isHeroCoverActive
        let springVelocity = Double(
            FullPlayPagerMetrics.normalizedReleaseVelocity(
                velocityY: velocityY,
                dragTravel: max(screenH, 1)
            )
        )

        // Stage discrete flags cleanly without flipping `coversStatusBar` on Frame 0 (zero Back-tap stall!).
        var stageTx = Transaction()
        stageTx.disablesAnimations = true
        withTransaction(stageTx) {
            fullPlayPresentation.isOpen = false
            fullPlayPresentation.isSettledOpen = false
            fullPlayPresentation.isPulling = false
            fullPlayPresentation.hasTriggeredDismiss = true
            fullPlayPresentation.isHeroCoverActive = shouldShowHero
        }

        if needsHeroStageFrame {
            // Back-button tap from settled Cover page: wait strictly for Frame 0 commit at `progress = 1.0`
            // so the Hero Cover renders at full FullPlay position before flying cleanly into the 44x44 Dock!
            PrismNextFrameScheduler.schedule {
                runDismissSpring(epoch: epoch, springVelocity: springVelocity)
            }
        } else {
            // Drag release (hero already mounted) or Queue/Lyrics dismiss: launch synchronously with zero delay!
            runDismissSpring(epoch: epoch, springVelocity: springVelocity)
        }
    }

    private func runDismissSpring(epoch: Int, springVelocity: Double) {
        guard fullPlayPresentation.transitionEpoch == epoch, !fullPlayPresentation.isOpen else { return }
        if fullPlayPresentation.progress <= 0.0001 {
            var settleTx = Transaction()
            settleTx.disablesAnimations = true
            withTransaction(settleTx) {
                fullPlayPresentation.markDismissed()
                appActions?.isFullPlayPresented = false
                appActions?.setLyricsPageActive(false)
            }
            return
        }
        withAnimation(.interpolatingSpring(mass: 1.0, stiffness: 320, damping: 32, initialVelocity: springVelocity)) {
            fullPlayPresentation.progress = 0.0
        } completion: {
            guard fullPlayPresentation.transitionEpoch == epoch, !fullPlayPresentation.isOpen else { return }
            var settleTx = Transaction()
            settleTx.disablesAnimations = true
            withTransaction(settleTx) {
                fullPlayPresentation.markDismissed()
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
    let presentationModel: FullPlayPresentationModel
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
                presentationModel: presentationModel,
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

/// 100% static top status-bar protection backdrop pinned strictly to physical `0..<topInset` plus a
/// 6pt soft fade (zero `presentationModel` dependency; darkened uniformly by `PrismFullPlayVeilOverlay` at zIndex 6).
private struct PrismStatusBarBackdrop: View {
    let color: Color
    let topInset: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            color
                .frame(height: topInset)

            color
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

/// Isolated status-bar scheme modifier reading ONLY `model.coversStatusBar` so `PrismThemeHostView.body`
/// and `PrismRootShellView.body` NEVER re-evaluate on FullPlay open, drag, dismiss, or settle.
private struct PrismStatusBarSchemeModifier: ViewModifier {
    let model: FullPlayPresentationModel
    let effectiveAppScheme: ColorScheme
    let preferredScheme: ColorScheme?

    func body(content: Content) -> some View {
        let statusBarScheme: ColorScheme? = (effectiveAppScheme == .light && model.coversStatusBar)
            ? .dark
            : preferredScheme
        content.preferredColorScheme(statusBarScheme)
    }
}

/// Isolated interaction gate disabling background tab hit-testing & accessibility ONLY when `model.isOpen` flips.
private struct PrismBackgroundInteractionModifier: ViewModifier {
    let model: FullPlayPresentationModel

    func body(content: Content) -> some View {
        let open = model.isOpen
        content
            .allowsHitTesting(!open)
            .accessibilityHidden(open)
    }
}

private struct PrismFullPlayOpenHitTestModifier: ViewModifier {
    let model: FullPlayPresentationModel
    let enabledWhenOpen: Bool

    func body(content: Content) -> some View {
        content.allowsHitTesting(enabledWhenOpen ? model.isOpen : !model.isOpen)
    }
}

private struct PrismNoticeTopPaddingModifier: ViewModifier {
    let model: FullPlayPresentationModel

    func body(content: Content) -> some View {
        content.padding(.top, model.isVisible ? 62 : 10)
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
