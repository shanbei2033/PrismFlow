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

// MARK: - Per-Tab NavigationStack Route Enums (120Hz Native Push/Pop + Swipe-Back)

private enum PrismHomeRoute: Hashable {
    case section(PublicHomeSection)
    case search
    case radio
    case settings
    case onlineSources

    static func == (lhs: PrismHomeRoute, rhs: PrismHomeRoute) -> Bool {
        switch (lhs, rhs) {
        case (.section(let a), .section(let b)): return a.id == b.id
        case (.search, .search), (.radio, .radio), (.settings, .settings), (.onlineSources, .onlineSources): return true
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
        }
    }
}

private enum PrismLibraryRoute: Hashable {
    case settings
    case onlineSources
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
    @State private var hasStartedHeroFlight: Bool = false
    @State private var flightToken: Int = 0
    @State private var flightCompletionTask: Task<Void, Never>?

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
                // Clean status-bar safe-area protection gradient (never lets scrolled text collide with Dynamic Island/clock)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !isFullPlayMounted {
                        Color.clear
                            .frame(height: 2)
                            .background(
                                LinearGradient(
                                    stops: [
                                        .init(color: colors.background.opacity(0.98), location: 0.0),
                                        .init(color: colors.background.opacity(0.88), location: 0.80),
                                        .init(color: colors.background.opacity(0.0), location: 1.0),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .ignoresSafeArea(edges: .top)
                            )
                            .allowsHitTesting(false)
                    }
                }

                // Floating Functional Layer: Liquid Glass Dock + Draggable Sliding 5-Tab Bar
                PrismGlassContainer(spacing: PrismMetrics.chromeGap) {
                    VStack(spacing: PrismMetrics.chromeGap) {
                        LiquidGlassDock(
                            track: appState.playbackState.currentTrack,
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
                }
                .padding(.horizontal, 16)
                .padding(.bottom, PrismMetrics.chromeBottomMargin)
                .opacity(max(0.0, min(1.0, 1.0 - fullPlayChromeOpacity)))
                .allowsHitTesting(flightPhase == .closed)

                // Full Play Overlay: 100% edge-to-edge (.ignoresSafeArea())
                if isFullPlayMounted {
                    FullPlayView(
                        hideArtwork: isHeroCoverFlying,
                        chromeOpacity: fullPlayChromeOpacity
                    ) { pullOffsetY, activePage in
                        dismissFullPlay(pullOffsetY: pullOffsetY, activePage: activePage, in: rootProxy)
                    }
                    .ignoresSafeArea()
                    .zIndex(10)
                }

                // Deterministic Root-Level Floating Hero Cover Flight (Dock 44x44 <-> FullPlay ~340x340)
                if isHeroCoverFlying, let track = appState.playbackState.currentTrack {
                    Group {
                        if let fullImage = appState.fullPlayArtworkImage {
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
                                uri: track.artworkUri,
                                cornerRadius: heroCornerRadius,
                                variantSeed: track.title,
                                revision: appState.artworkRevision,
                                targetPixelSize: 512,
                                onlineAllowed: appState.settings.onlineMaterialsEnabled
                            )
                        }
                    }
                    .frame(width: heroCoverRect.width, height: heroCoverRect.height)
                    .clipShape(RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous))
                    .shadow(color: Color.black.opacity(0.38), radius: heroCornerRadius > 14 ? 24 : 8, x: 0, y: heroCornerRadius > 14 ? 12 : 4)
                    .position(x: heroCoverRect.midX, y: heroCoverRect.midY)
                    .allowsHitTesting(false)
                    .zIndex(15)
                }
            }
            .coordinateSpace(name: "PrismRootSpace")
            .onPreferenceChange(PrismDockCoverFrameKey.self) { frame in
                if frame.width > 10 && frame.height > 10 {
                    dockCoverFrame = frame
                }
            }
            .onPreferenceChange(PrismFullPlayCoverFrameKey.self) { frame in
                guard frame.width > 80 && frame.height > 80 else { return }
                let changed = abs(frame.origin.x - fullPlayCoverFrame.origin.x) > 0.5
                    || abs(frame.origin.y - fullPlayCoverFrame.origin.y) > 0.5
                    || abs(frame.width - fullPlayCoverFrame.width) > 0.5
                    || abs(frame.height - fullPlayCoverFrame.height) > 0.5
                if changed {
                    fullPlayCoverFrame = frame
                }
                if flightPhase == .opening && hasStartedHeroFlight {
                    let differsFromHero = abs(frame.origin.x - heroCoverRect.origin.x) > 1.0
                        || abs(frame.origin.y - heroCoverRect.origin.y) > 1.0
                        || abs(frame.width - heroCoverRect.width) > 1.0
                        || abs(frame.height - heroCoverRect.height) > 1.0
                    if differsFromHero {
                        if animate {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                heroCoverRect = frame
                            }
                        } else {
                            heroCoverRect = frame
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
            PrismSheetRouterView(sheet: sheet)
                .environmentObject(appState)
                .environmentObject(appState.progressState)
                .environment(\.prismColors, colors)
                .environment(\.prismLiquidGlassEnabled, appState.settings.liquidGlassEnabled)
                .environment(\.prismAnimationsEnabled, !appState.settings.reduceAnimations)
        }
        .onChange(of: appState.playbackState.currentTrack == nil) { _, isNil in
            if isNil && flightPhase != .closed {
                flightToken &+= 1
                flightCompletionTask?.cancel()
                hasStartedHeroFlight = false
                flightPhase = .closed
                fullPlayChromeOpacity = 0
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
                        onOpenOnlineSources: { homePath.append(.onlineSources) }
                    )
                    .prismPushedScreen()
                case .onlineSources:
                    OnlineSourcesView {
                        if !homePath.isEmpty { homePath.removeLast() }
                    }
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
                        onOpenOnlineSources: { libraryPath.append(.onlineSources) }
                    )
                    .prismPushedScreen()
                case .onlineSources:
                    OnlineSourcesView {
                        if !libraryPath.isEmpty { libraryPath.removeLast() }
                    }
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
                        onOpenOnlineSources: { morePath.append(.onlineSources) }
                    )
                    .prismPushedScreen()
                case .onlineSources:
                    OnlineSourcesView {
                        if !morePath.isEmpty { morePath.removeLast() }
                    }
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
        let size = rootProxy.size
        // In PrismRootSpace (safe-area GeometryReader), y = 0 is already below the top safe area.
        let availableHeight = max(size.height - 54, 300)
        let artSize = min(max(min(availableHeight - 270, size.width - 48), 160), 368)
        let x = (size.width - artSize) * 0.5
        let y = 54 + max(18, (availableHeight - artSize - 240) * 0.35)
        return CGRect(x: x, y: y, width: artSize, height: artSize)
    }

    private func openFullPlay(in rootProxy: GeometryProxy) {
        guard flightPhase == .closed else { return }
        guard appState.playbackState.currentTrack != nil else {
            selectTopTab(.library)
            return
        }

        flightCompletionTask?.cancel()
        flightToken &+= 1
        let token = flightToken
        appState.activeSheet = nil

        if !animate || dockCoverFrame.width <= 10 {
            hasStartedHeroFlight = false
            fullPlayChromeOpacity = 1.0
            flightPhase = .open
            appState.isFullPlayPresented = true
            return
        }

        let startRect = dockCoverFrame
        let fallbackTargetRect = estimatedFullPlayCoverRect(in: rootProxy)

        // Commit Frame 0 strictly without animation so the floating hero mounts at dockCoverFrame first
        // instead of SwiftUI coalescing startRect -> targetRect in the same transaction.
        var initTx = Transaction()
        initTx.disablesAnimations = true
        withTransaction(initTx) {
            hasStartedHeroFlight = false
            heroCoverRect = startRect
            heroCornerRadius = 10
            fullPlayChromeOpacity = 0.0
            flightPhase = .opening
            appState.isFullPlayPresented = true
        }

        DispatchQueue.main.async {
            guard flightToken == token, flightPhase == .opening else { return }
            let destination = (fullPlayCoverFrame.width > 80 && fullPlayCoverFrame.height > 80)
                ? fullPlayCoverFrame
                : fallbackTargetRect
            hasStartedHeroFlight = true
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                heroCoverRect = destination
                heroCornerRadius = 18
                fullPlayChromeOpacity = 1.0
            }
        }

        flightCompletionTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, flightToken == token, flightPhase == .opening else { return }
            hasStartedHeroFlight = false
            flightPhase = .open
        }
    }

    private func dismissFullPlay(pullOffsetY: CGFloat, activePage: Int, in rootProxy: GeometryProxy) {
        guard flightPhase == .open || flightPhase == .opening else { return }
        flightCompletionTask?.cancel()
        flightToken &+= 1
        let token = flightToken

        if !animate {
            hasStartedHeroFlight = false
            flightPhase = .closed
            fullPlayChromeOpacity = 0.0
            appState.isFullPlayPresented = false
            return
        }

        let canFlyCover = activePage == 1 && dockCoverFrame.width > 10
        if canFlyCover {
            // fullPlayCoverFrame is strictly resting (zero-pull) because FullPlayView suppresses
            // PrismFullPlayCoverFrameKey while pulling, so pullOffsetY is applied exactly once.
            let baseFullRect = estimatedFullPlayCoverRect(in: rootProxy)
            let startRect = baseFullRect.offsetBy(dx: 0, dy: max(0, pullOffsetY))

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
                withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                    heroCoverRect = dockCoverFrame
                    heroCornerRadius = 10
                    fullPlayChromeOpacity = 0.0
                }
            }

            flightCompletionTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 390_000_000)
                guard !Task.isCancelled, flightToken == token, flightPhase == .closing else { return }
                hasStartedHeroFlight = false
                flightPhase = .closed
                appState.isFullPlayPresented = false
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
                    fullPlayChromeOpacity = 0.0
                }
            }

            flightCompletionTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 270_000_000)
                guard !Task.isCancelled, flightToken == token, flightPhase == .closing else { return }
                flightPhase = .closed
                appState.isFullPlayPresented = false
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
