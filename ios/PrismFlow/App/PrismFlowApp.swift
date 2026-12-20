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
        let overridesStore = MetadataOverridesStore()
        let catalogRepo = LocalCatalogRepository(
            overridesStore: overridesStore,
            diagnostics: diagnostics
        )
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
            diagnosticsStore: diagnostics,
            musicSourcesStore: musicSourcesStore,
            homeService: PublicHomeRepository.shared,
            searchService: searchService,
            metadataService: TitleMetadataRepository.shared,
            portraitService: ArtistPortraitRepository.shared,
            lyricsService: LyricCoordinator.shared,
            radioService: HitsScheduleRepository.shared,
            playbackResolver: playbackResolver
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

// MARK: - Theme Host & Root Shell

private struct PrismThemeHostView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @EnvironmentObject private var appState: PrismAppState

    private var preferredScheme: ColorScheme? {
        switch appState.settings.themeMode {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    private var effectiveScheme: ColorScheme {
        preferredScheme ?? systemColorScheme
    }

    var body: some View {
        let palette = PrismPaletteColors.forScheme(effectiveScheme)
        PrismRootShellView()
            .preferredColorScheme(preferredScheme)
            .tint(palette.primary)
            .environment(\.prismColors, palette)
            .environment(\.prismLiquidGlassEnabled, appState.settings.liquidGlassEnabled)
            .environment(\.prismAnimationsEnabled, !appState.settings.reduceAnimations)
    }
}

public struct PrismRootShellView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @EnvironmentObject private var appState: PrismAppState

    @Namespace private var coverNamespace
    @State private var activeSubPage: PrismMoreDestination?
    @State private var subPageOrigin: PrismPage = .more
    @State private var previousTabIndex: Int = 0
    @State private var tabSlideDirection: Edge = .trailing
    @State private var isTransitioningFullPlay: Bool = false

    public init() {}

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private var effectiveSelectedTab: PrismPage {
        if let sub = activeSubPage {
            switch sub {
            case .search: return .search
            case .albums: return .albums
            case .radio: return .radio
            case .settings, .onlineSources: return .settings
            }
        }
        return appState.selectedPage
    }

    private func tabIndex(for page: PrismPage) -> Int {
        switch page {
        case .home, .search: return 0
        case .artists: return 1
        case .library: return 2
        case .playlists, .favorites: return 3
        case .more, .albums, .radio, .settings: return 4
        }
    }

    private var currentRouteId: String {
        if let sub = activeSubPage { return "sub:\(sub)" }
        return "tab:\(appState.selectedPage.rawValue)"
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            // Content Layer with smooth directional page switch transitions
            ZStack {
                activePageContent
                    .id(currentRouteId)
                    .transition(
                        animate
                            ? .asymmetric(
                                insertion: .move(edge: tabSlideDirection).combined(with: .opacity),
                                removal: .opacity
                            )
                            : .identity
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())

            // Floating Functional Layer: Liquid Glass Dock + Draggable Sliding 5-Tab Bar
            if !appState.isFullPlayPresented {
                PrismGlassContainer(spacing: PrismMetrics.chromeGap) {
                    VStack(spacing: PrismMetrics.chromeGap) {
                        LiquidGlassDock(
                            track: appState.playbackState.currentTrack,
                            isPlaying: appState.playbackState.isPlaying,
                            isLiveRadio: appState.radioState.active,
                            canSkipNext: appState.playbackState.canSkipNext,
                            artworkRevision: appState.artworkRevision,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            isFullPlayPresented: appState.isFullPlayPresented,
                            coverNamespace: coverNamespace,
                            onOpenFullPlay: { openFullPlay() },
                            onTogglePlay: { appState.togglePlayPause() },
                            onNext: { appState.nextTrack() }
                        )

                        PrismFloatingTabBar(selectedPage: effectiveSelectedTab) { page in
                            selectTopTab(page)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, PrismMetrics.chromeBottomMargin)
                .transition(.opacity)
            }

            // Full Play Overlay: 100% edge-to-edge (.ignoresSafeArea()), matchedGeometryEffect cover zoom,
            // atomic single-fire dismiss with ZERO flicker or double-reappear!
            if appState.isFullPlayPresented && appState.playbackState.currentTrack != nil {
                FullPlayView(coverNamespace: coverNamespace) {
                    dismissFullPlay()
                }
                .ignoresSafeArea()
                .transition(.opacity)
                .zIndex(10)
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
                .padding(.top, appState.isFullPlayPresented ? 62 : 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
            }
        }
        .animation(animate ? .easeInOut(duration: 0.22) : nil, value: appState.notice)
        .sheet(item: $appState.activeSheet) { sheet in
            PrismSheetRouterView(sheet: sheet)
                .environmentObject(appState)
                .environmentObject(appState.progressState)
                .environment(\.prismColors, colors)
                .environment(\.prismLiquidGlassEnabled, appState.settings.liquidGlassEnabled)
                .environment(\.prismAnimationsEnabled, !appState.settings.reduceAnimations)
        }
        .onChange(of: appState.playbackState.currentTrack == nil) { _, isNil in
            if isNil && appState.isFullPlayPresented {
                appState.isFullPlayPresented = false
                isTransitioningFullPlay = false
            }
        }
    }

    // MARK: - Atomic Full Play Open / Dismiss (Zero Flicker, Zero Double-Fire)

    private func openFullPlay() {
        guard !isTransitioningFullPlay, !appState.isFullPlayPresented else { return }
        if appState.playbackState.currentTrack != nil {
            isTransitioningFullPlay = true
            appState.activeSheet = nil
            withAnimation(animate ? .spring(response: 0.42, dampingFraction: 0.86) : nil) {
                appState.isFullPlayPresented = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                isTransitioningFullPlay = false
            }
        } else {
            selectTopTab(.library)
        }
    }

    private func dismissFullPlay() {
        guard !isTransitioningFullPlay, appState.isFullPlayPresented else { return }
        isTransitioningFullPlay = true
        withAnimation(animate ? .spring(response: 0.38, dampingFraction: 0.88) : nil) {
            appState.isFullPlayPresented = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            isTransitioningFullPlay = false
        }
    }

    private func selectTopTab(_ page: PrismPage) {
        let nextIdx = tabIndex(for: page)
        tabSlideDirection = nextIdx >= previousTabIndex ? .trailing : .leading
        previousTabIndex = nextIdx
        withAnimation(animate ? .spring(response: 0.28, dampingFraction: 0.88) : nil) {
            activeSubPage = nil
            appState.selectedPage = page
        }
    }

    @ViewBuilder
    private var activePageContent: some View {
        if let sub = activeSubPage {
            switch sub {
            case .search:
                SearchView { closeSubPage() }
            case .albums:
                AlbumsView { closeSubPage() }
            case .radio:
                RadioView { closeSubPage() }
            case .onlineSources:
                OnlineSourcesView {
                    if subPageOrigin == .settings {
                        tabSlideDirection = .leading
                        withAnimation(animate ? .spring(response: 0.28, dampingFraction: 0.88) : nil) {
                            activeSubPage = .settings
                        }
                    } else {
                        closeSubPage()
                    }
                }
            case .settings:
                SettingsView(
                    onBack: { closeSubPage() },
                    onOpenOnlineSources: {
                        tabSlideDirection = .trailing
                        subPageOrigin = .settings
                        withAnimation(animate ? .spring(response: 0.28, dampingFraction: 0.88) : nil) {
                            activeSubPage = .onlineSources
                        }
                    }
                )
            }
        } else {
            switch appState.selectedPage {
            case .home:
                HomeView(
                    onOpenSearch: { openSubPage(.search, from: .home) },
                    onOpenSettings: { openSubPage(.settings, from: .home) },
                    onOpenRadio: { openSubPage(.radio, from: .home) },
                    onOpenLibrary: { selectTopTab(.library) }
                )
            case .artists:
                ArtistsView()
            case .library:
                LibraryView(onOpenSettings: { openSubPage(.settings, from: .library) })
            case .playlists, .favorites:
                PlaylistsView()
            case .more:
                MoreView { destination in
                    openSubPage(destination, from: .more)
                }
            case .search:
                SearchView { selectTopTab(.home) }
            case .albums:
                AlbumsView { selectTopTab(.more) }
            case .radio:
                RadioView { selectTopTab(.more) }
            case .settings:
                SettingsView(
                    onBack: { selectTopTab(.more) },
                    onOpenOnlineSources: {
                        tabSlideDirection = .trailing
                        subPageOrigin = .settings
                        withAnimation(animate ? .spring(response: 0.28, dampingFraction: 0.88) : nil) {
                            activeSubPage = .onlineSources
                        }
                    }
                )
            }
        }
    }

    private func openSubPage(_ destination: PrismMoreDestination, from origin: PrismPage) {
        tabSlideDirection = .trailing
        subPageOrigin = origin
        withAnimation(animate ? .spring(response: 0.28, dampingFraction: 0.88) : nil) {
            activeSubPage = destination
        }
    }

    private func closeSubPage() {
        tabSlideDirection = .leading
        withAnimation(animate ? .spring(response: 0.28, dampingFraction: 0.88) : nil) {
            activeSubPage = nil
        }
    }
}
