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
            scopedAccessResolver: { url in
                catalogRepo.acquireScopedAccess(for: url)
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

    @State private var activeSubPage: PrismMoreDestination?
    @State private var subPageOrigin: PrismPage = .more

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

    public var body: some View {
        ZStack(alignment: .bottom) {
            // Content Layer (No Liquid Glass per Apple HIG)
            activePageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(colors.background.ignoresSafeArea())

            // Floating Functional Layer: Liquid Glass Dock + Floating 5-Tab Bar grouped in GlassEffectContainer
            if !appState.isFullPlayPresented {
                PrismGlassContainer(spacing: PrismMetrics.chromeGap) {
                    VStack(spacing: PrismMetrics.chromeGap) {
                        LiquidGlassDock(
                            track: appState.playbackState.currentTrack,
                            isPlaying: appState.playbackState.isPlaying,
                            positionMs: appState.playbackState.positionMs,
                            durationMs: appState.playbackState.durationMs,
                            isLiveRadio: appState.radioState.active,
                            canSkipNext: appState.playbackState.canSkipNext,
                            artworkRevision: appState.artworkRevision,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            onOpenFullPlay: {
                                if appState.playbackState.currentTrack != nil {
                                    appState.activeSheet = nil
                                    withAnimation(animate ? .spring(response: 0.36, dampingFraction: 0.86) : nil) {
                                        appState.isFullPlayPresented = true
                                    }
                                } else {
                                    activeSubPage = nil
                                    appState.selectedPage = .library
                                }
                            },
                            onTogglePlay: { appState.togglePlayPause() },
                            onNext: { appState.nextTrack() }
                        )

                        PrismFloatingTabBar(selectedPage: effectiveSelectedTab) { page in
                            activeSubPage = nil
                            appState.selectedPage = page
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, PrismMetrics.chromeBottomMargin)
            }

            // Full Play Overlay with interactive pull-down dismiss
            if appState.isFullPlayPresented && appState.playbackState.currentTrack != nil {
                FullPlayView {
                    withAnimation(animate ? .easeInOut(duration: 0.24) : nil) {
                        appState.isFullPlayPresented = false
                    }
                }
                .transition(.move(edge: .bottom))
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
                .environment(\.prismColors, colors)
                .environment(\.prismLiquidGlassEnabled, appState.settings.liquidGlassEnabled)
                .environment(\.prismAnimationsEnabled, !appState.settings.reduceAnimations)
        }
        .onChange(of: appState.playbackState.currentTrack == nil) { _, isNil in
            if isNil && appState.isFullPlayPresented {
                appState.isFullPlayPresented = false
            }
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
                        activeSubPage = .settings
                    } else {
                        closeSubPage()
                    }
                }
            case .settings:
                SettingsView(
                    onBack: { closeSubPage() },
                    onOpenOnlineSources: {
                        subPageOrigin = .settings
                        activeSubPage = .onlineSources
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
                    onOpenLibrary: { appState.selectedPage = .library }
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
                SearchView { appState.selectedPage = .home }
            case .albums:
                AlbumsView { appState.selectedPage = .more }
            case .radio:
                RadioView { appState.selectedPage = .more }
            case .settings:
                SettingsView(
                    onBack: { appState.selectedPage = .more },
                    onOpenOnlineSources: {
                        subPageOrigin = .settings
                        activeSubPage = .onlineSources
                    }
                )
            }
        }
    }

    private func openSubPage(_ destination: PrismMoreDestination, from origin: PrismPage) {
        subPageOrigin = origin
        withAnimation(animate ? .easeInOut(duration: 0.2) : nil) {
            activeSubPage = destination
        }
    }

    private func closeSubPage() {
        withAnimation(animate ? .easeInOut(duration: 0.2) : nil) {
            activeSubPage = nil
        }
    }
}
