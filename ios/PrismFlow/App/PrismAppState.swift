import Combine
import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Per-Property @Observable UI State (120Hz Surgical Tab Isolation)

/// Mirrors high-impact UI slices using iOS 17+ `@Observable` so Home, Artists, Library,
/// Playlists, More, RootShell, and FullPlay ONLY re-render when the exact properties
/// they read actually change (zero cross-tab invalidations on lyrics, mesh, enrichment, or tab switches!).
@MainActor
@Observable
public final class PrismUIState {
    public var selectedPage: PrismPage = .home
    public var activeSheet: PrismActiveSheet?
    public var notice: String?
    public var settings: AppSettings = AppSettings()

    public var artistGroups: [ArtistGroup] = []
    public var albumGroups: [AlbumGroup] = []
    public var portraitRevision: Int = 0
    public var isRefreshingPortraits: Bool = false

    public var catalogVersion: Int = 0
    public var libraryTrackCount: Int = 0
    public var isImporting: Bool = false
    public var enrichmentStatus: EnrichmentStatus = .idle
    public var artworkRevision: Int = 0

    public var playlists: [SavedPlaylist] = []
    public var favoriteTracks: [CatalogTrack] = []
    public var favoriteIdsVersion: Int = 0
    public var playlistFallbacks: [String: String] = [:]

    public var homeFeed: PublicHomeFeed?
    public var homeChannels: [PublicHomeSection] = []
    public var homeExplore: [PublicHomeSection] = []
    public var homeSectionCandidates: [String: [String]] = [:]
    public var dailyAlbum: DailyAlbumEdition?
    public var recommendations: [CatalogTrack] = []
    public var recommendationsFromLibrary: Bool = false
    public var homeLoading: Bool = false
    public var homeMessage: String?
    public var resolvedOnlineCovers: [String: String] = [:]

    public var playbackState: PlaybackState = PlaybackState()
    public var currentTrackId: String?
    public var resolvingTrackId: String?
    public var isAppleMusicActive: Bool = false
    public var appleMusicAuthStatus: AppleMusicAuthorizationStatus = .notDetermined
    public var fullPlayArtworkImage: UIImage?
    public var fullPlayArtworkTrackId: String?
    public var fullPlaySilkImage: UIImage?
    public var fullPlayMesh: PrismFlowMesh = PrismFlowMesh.fallback(seed: "PrismFlow")
    public var savedOnlineTrackCount: Int = 0
    public var savedOnlineIdsVersion: Int = 0
    public var lastTrackTransitionDirection: TrackTransitionDirection = .neutral
    public var radioState: RadioState = RadioState()

    public init() {}
}

private struct PrismAppActionsEnvironmentKey: EnvironmentKey {
    static let defaultValue: PrismAppState? = nil
}

public extension EnvironmentValues {
    /// Non-observing action handle for `PrismAppState` so views observing `@Environment(PrismUIState.self)`
    /// can dispatch playback/library actions without subscribing to all 43 `@Published` properties.
    var prismApp: PrismAppState? {
        get { self[PrismAppActionsEnvironmentKey.self] }
        set { self[PrismAppActionsEnvironmentKey.self] = newValue }
    }
}

// MARK: - Sheet Routing State

public enum PrismActiveSheet: Identifiable {
    case trackOptions(track: CatalogTrack, contextTracks: [CatalogTrack])
    case editTrackMetadata(track: CatalogTrack)
    case pickOnlineCover(track: CatalogTrack)
    case pickArtistPortrait(artistName: String)
    case pickLyrics(track: CatalogTrack)
    case lyricTools(track: CatalogTrack)
    case addToPlaylist(track: CatalogTrack)
    case trackInfo(track: CatalogTrack)
    case manageSources
    case playlistCollage(playlist: SavedPlaylist)

    public var id: String {
        switch self {
        case .trackOptions(let t, _): return "options:\(t.id)"
        case .editTrackMetadata(let t): return "edit:\(t.id)"
        case .pickOnlineCover(let t): return "cover:\(t.id)"
        case .pickArtistPortrait(let name): return "portrait:\(name)"
        case .pickLyrics(let t): return "pickLyrics:\(t.id)"
        case .lyricTools(let t): return "lyricTools:\(t.id)"
        case .addToPlaylist(let t): return "addToPlaylist:\(t.id)"
        case .trackInfo(let t): return "info:\(t.id)"
        case .manageSources: return "manageSources"
        case .playlistCollage(let p): return "collage:\(p.id)"
        }
    }
}

public enum PrismMoreDestination: Hashable {
    case albums
    case radio
    case search
    case onlineSources
    case settings
}

public enum TrackTransitionDirection: Equatable, Sendable {
    case forward
    case backward
    case neutral
}

// MARK: - Decoupled 200ms Playback Progress Container (120Hz ProMotion Safe)

/// Receives 200ms elapsed-time ticks exclusively so Home, Library, Artists, Search,
/// and the draggable Tab Bar experience ZERO SwiftUI invalidations while music plays.
@MainActor
public final class PlaybackProgressState: ObservableObject {
    @Published public var positionMs: Int64 = 0
    @Published public var durationMs: Int64 = 0
    @Published public var isPlaying: Bool = false

    private var cancellable: AnyCancellable?

    public init(engine: PlaybackEngineProtocol) {
        let initial = engine.progress
        self.positionMs = initial.positionMs
        self.durationMs = initial.durationMs
        self.isPlaying = initial.isPlaying

        self.cancellable = engine.progressPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] snap in
                guard let self else { return }
                if self.positionMs != snap.positionMs { self.positionMs = snap.positionMs }
                if self.durationMs != snap.durationMs { self.durationMs = snap.durationMs }
                if self.isPlaying != snap.isPlaying { self.isPlaying = snap.isPlaying }
            }
    }
}

// MARK: - Decoupled 1s Radio Progress Container (Zero Global Invalidations Across 5 Tabs)

@MainActor
public final class RadioProgressState: ObservableObject {
    @Published public var elapsedMs: Int64 = 0
    @Published public var durationMs: Int64 = 0

    public var progress: Double? {
        guard durationMs > 0 else { return nil }
        return min(max(Double(elapsedMs) / Double(durationMs), 0), 1)
    }

    public init() {}
}

// MARK: - Reactive MainActor App State Container

@MainActor
public final class PrismAppState: ObservableObject {

    public let uiState = PrismUIState()
    public let progressState: PlaybackProgressState
    public let radioProgressState = RadioProgressState()

    // MARK: Dependencies

    public let catalogRepository: LocalCatalogRepositoryProtocol
    public let overridesStore: MetadataOverridesStoreProtocol
    public let playbackEngine: PlaybackEngineProtocol
    public let audioCache: AudioCacheManagerProtocol
    public let collectionsStore: CollectionsStoreProtocol
    public let settingsStore: AppSettingsStoreProtocol
    public let equalizerStore: EqualizerStoreProtocol
    public let diagnosticsStore: DiagnosticsStoreProtocol
    public let musicSourcesStore: MusicSourcesStoreProtocol

    public let homeService: PublicHomeServiceProtocol
    public let searchService: OnlineSearchServiceProtocol
    public let metadataService: MetadataEnrichmentServiceProtocol
    public let portraitService: ArtistPortraitServiceProtocol
    public let lyricsService: OnlineLyricsServiceProtocol
    public let radioService: HitsRadioServiceProtocol
    public let playbackResolver: OnlinePlaybackResolverProtocol
    public let netEaseAccountService: NetEaseAccountServiceProtocol

    // MARK: Navigation & UI Presentation

    @Published public var selectedPage: PrismPage = .home {
        didSet { if uiState.selectedPage != selectedPage { uiState.selectedPage = selectedPage } }
    }
    public var isFullPlayPresented: Bool = false
    @Published public var activeSheet: PrismActiveSheet? {
        didSet { if uiState.activeSheet?.id != activeSheet?.id { uiState.activeSheet = activeSheet } }
    }
    @Published public var notice: String? {
        didSet { if uiState.notice != notice { uiState.notice = notice } }
    }
    @Published public var netEaseAccount: NetEaseAccountSnapshot = .disconnected
    @Published public private(set) var appleMusicAuthStatus: AppleMusicAuthorizationStatus = .notDetermined {
        didSet { if uiState.appleMusicAuthStatus != appleMusicAuthStatus { uiState.appleMusicAuthStatus = appleMusicAuthStatus } }
    }
    @Published public var equalizerState: EqualizerState = .default
    @Published public private(set) var lastTrackTransitionDirection: TrackTransitionDirection = .neutral {
        didSet { if uiState.lastTrackTransitionDirection != lastTrackTransitionDirection { uiState.lastTrackTransitionDirection = lastTrackTransitionDirection } }
    }
    @Published public private(set) var trackTransitionSerial: Int = 0

    // MARK: Settings & Sources

    @Published public var settings: AppSettings {
        didSet { if uiState.settings != settings { uiState.settings = settings } }
    }
    @Published public var sourceGroups: [SourceGroup] = []
    @Published public var sourceCheckResults: [String: SourceCheckResult] = [:]
    @Published public var testingSourceGroupIds: Set<String> = []
    @Published public var isTestingAllSources: Bool = false
    @Published public var resolvedOnlineCovers: [String: String] = [:] {
        didSet {
            if uiState.resolvedOnlineCovers != resolvedOnlineCovers {
                uiState.resolvedOnlineCovers = resolvedOnlineCovers
            }
            rebuildHomeSectionCandidates()
        }
    }
    @Published public var cacheUsageText: String = ""

    // MARK: Local Library & Collections

    @Published public var snapshot: CatalogSnapshot = CatalogSnapshot() {
        didSet {
            catalogVersion &+= 1
            if uiState.libraryTrackCount != snapshot.tracks.count {
                uiState.libraryTrackCount = snapshot.tracks.count
            }
            if !suppressDerivedRebuildOnNextSnapshot {
                rebuildDerivedGroups()
            }
            rebuildCachedCollections()
        }
    }
    @Published public private(set) var catalogVersion: Int = 0 {
        didSet { if uiState.catalogVersion != catalogVersion { uiState.catalogVersion = catalogVersion } }
    }
    @Published public private(set) var artistGroups: [ArtistGroup] = [] {
        didSet { if uiState.artistGroups != artistGroups { uiState.artistGroups = artistGroups } }
    }
    @Published public private(set) var albumGroups: [AlbumGroup] = [] {
        didSet { if uiState.albumGroups != albumGroups { uiState.albumGroups = albumGroups } }
    }
    @Published public private(set) var favoriteTracks: [CatalogTrack] = [] {
        didSet { if uiState.favoriteTracks != favoriteTracks { uiState.favoriteTracks = favoriteTracks } }
    }
    @Published public var sources: [CatalogSource] = []
    @Published public var playlists: [SavedPlaylist] = [] {
        didSet { if uiState.playlists != playlists { uiState.playlists = playlists } }
    }
    @Published public var favoriteIdsVersion: Int = 0 {
        didSet { if uiState.favoriteIdsVersion != favoriteIdsVersion { uiState.favoriteIdsVersion = favoriteIdsVersion } }
    }
    @Published public var savedOnlineIdsVersion: Int = 0 {
        didSet { if uiState.savedOnlineIdsVersion != savedOnlineIdsVersion { uiState.savedOnlineIdsVersion = savedOnlineIdsVersion } }
    }
    @Published public var recentTracks: [CatalogTrack] = []
    @Published public var isImporting: Bool = false {
        didSet { if uiState.isImporting != isImporting { uiState.isImporting = isImporting } }
    }
    @Published public var enrichmentStatus: EnrichmentStatus = .idle {
        didSet { if uiState.enrichmentStatus != enrichmentStatus { uiState.enrichmentStatus = enrichmentStatus } }
    }
    @Published public var artworkRevision: Int = 0 {
        didSet { if uiState.artworkRevision != artworkRevision { uiState.artworkRevision = artworkRevision } }
    }

    // MARK: Artists & Portraits

    public var artistPortraits: [String: String] = [:]
    @Published public var portraitRevision: Int = 0 {
        didSet { if uiState.portraitRevision != portraitRevision { uiState.portraitRevision = portraitRevision } }
    }
    @Published public var isRefreshingPortraits: Bool = false {
        didSet { if uiState.isRefreshingPortraits != isRefreshingPortraits { uiState.isRefreshingPortraits = isRefreshingPortraits } }
    }

    // MARK: Home Discovery & Online Search

    @Published public var homeFeed: PublicHomeFeed? {
        didSet {
            if uiState.homeFeed != homeFeed { uiState.homeFeed = homeFeed }
            rebuildCachedCollections()
            rebuildHomeSectionCandidates()
        }
    }
    @Published public private(set) var homeChannels: [PublicHomeSection] = [] {
        didSet {
            if uiState.homeChannels != homeChannels { uiState.homeChannels = homeChannels }
            rebuildHomeSectionCandidates()
        }
    }
    @Published public private(set) var homeExplore: [PublicHomeSection] = [] {
        didSet {
            if uiState.homeExplore != homeExplore { uiState.homeExplore = homeExplore }
            rebuildHomeSectionCandidates()
        }
    }
    @Published public var dailyAlbum: DailyAlbumEdition? {
        didSet {
            if uiState.dailyAlbum != dailyAlbum { uiState.dailyAlbum = dailyAlbum }
            rebuildCachedCollections()
            rebuildHomeSectionCandidates()
        }
    }
    @Published public var recommendations: [CatalogTrack] = [] {
        didSet { if uiState.recommendations != recommendations { uiState.recommendations = recommendations } }
    }
    @Published public var recommendationsFromLibrary: Bool = false {
        didSet { if uiState.recommendationsFromLibrary != recommendationsFromLibrary { uiState.recommendationsFromLibrary = recommendationsFromLibrary } }
    }
    @Published public var homeLoading: Bool = false {
        didSet { if uiState.homeLoading != homeLoading { uiState.homeLoading = homeLoading } }
    }
    @Published public var homeMessage: String? {
        didSet { if uiState.homeMessage != homeMessage { uiState.homeMessage = homeMessage } }
    }

    @Published public var onlineSearchResults: [CatalogTrack] = [] {
        didSet { rebuildCachedCollections() }
    }
    @Published public var isSearchingOnline: Bool = false
    @Published public var resolvingTrackId: String? {
        didSet { if uiState.resolvingTrackId != resolvingTrackId { uiState.resolvingTrackId = resolvingTrackId } }
    }

    // MARK: Playback & Lyrics

    @Published public var playbackState: PlaybackState = PlaybackState() {
        didSet {
            if uiState.playbackState != playbackState { uiState.playbackState = playbackState }
            let nextId = playbackState.currentTrack?.id
            if uiState.currentTrackId != nextId { uiState.currentTrackId = nextId }
        }
    }
    @Published public var availableOutputs: [AudioOutputRoute] = []
    @Published public var fullPlayArtworkImage: UIImage? {
        didSet { if uiState.fullPlayArtworkImage !== fullPlayArtworkImage { uiState.fullPlayArtworkImage = fullPlayArtworkImage } }
    }
    @Published public private(set) var fullPlayArtworkTrackId: String? {
        didSet { if uiState.fullPlayArtworkTrackId != fullPlayArtworkTrackId { uiState.fullPlayArtworkTrackId = fullPlayArtworkTrackId } }
    }
    @Published public private(set) var fullPlaySilkImage: UIImage? {
        didSet { if uiState.fullPlaySilkImage !== fullPlaySilkImage { uiState.fullPlaySilkImage = fullPlaySilkImage } }
    }
    @Published public var fullPlayMesh: PrismFlowMesh = PrismFlowMesh.fallback(seed: "PrismFlow") {
        didSet { if uiState.fullPlayMesh != fullPlayMesh { uiState.fullPlayMesh = fullPlayMesh } }
    }

    @Published public var lyrics: [TimedLyric] = []
    @Published public var plainLyrics: [String] = []
    @Published public var lyricCredit: OnlineLyricCredit?
    @Published public var lyricAvailability: LyricAvailability = .idle
    @Published public var onlineLyricsLoading: Bool = false

    // MARK: HITS Live Radio

    @Published public var radioState: RadioState = RadioState() {
        didSet { if uiState.radioState != radioState { uiState.radioState = radioState } }
    }

    // MARK: Internal Tasks & Subscriptions

    private struct RadioPriorQueue {
        let tracks: [PlaybackTrack]
        let index: Int
        let positionMs: Int64
        let wasPlaying: Bool
        let mode: PlaybackMode
    }

    public static let maxConsecutiveRadioSkips: Int = PrismRadioSkipPolicy.maxConsecutiveSkips

    private var cancellables = Set<AnyCancellable>()
    private let runtimePrefsBox: LockedRuntimePreferencesBox
    private let enrichmentQueue: MetadataEnrichmentQueue
    private var radioSchedule: HitsSchedule?
    private var radioActiveChannelId: String = PrismRadioCatalog.defaultChannelId
    private var isRadioActive: Bool = false
    private var isRadioViewVisible: Bool = false
    private var radioPriorQueue: RadioPriorQueue?
    private var radioQueuedAfterStation: [PlaybackTrack] = []
    private var radioActiveProgram: HitsProgram?
    private var radioPlayingSlotKey: String?
    private var radioOverrideProgram: HitsProgram?
    private var radioOverrideStartedAt: Date?
    private var radioFailedProgramIds: Set<String> = []
    private var radioRetriedProgramIds: Set<String> = []
    private var radioConsecutiveSkips: Int = 0
    private var radioIsResolving: Bool = false
    private var radioPrewarmedKeys: Set<String> = []
    private var radioCoverAttemptedIds: Set<String> = []
    private var radioResolveTask: Task<Void, Never>?
    private var radioPrewarmTask: Task<Void, Never>?
    private var radioTickTask: Task<Void, Never>?
    private var radioSkipTask: Task<Void, Never>?
    private var radioSessionToken: Int = 0
    private var visibleLibraryIds: [String] = []
    private var lyricsTask: Task<Void, Never>?
    private var onlineSearchTask: Task<Void, Never>?
    private var fullPlayArtTask: Task<Void, Never>?
    private var homeCoverWarmTask: Task<Void, Never>?
    private var dailyAlbumWarmTask: Task<Void, Never>?
    private var portraitTasks: [String: Task<Void, Never>] = [:]
    private var pendingPortraitBatch: [String: String] = [:]
    private var portraitBatchFlushTask: Task<Void, Never>?
    private var coverFallbackInFlight = Set<String>()
    private var pendingEnrichmentPatches: [String: TrackMetadataPatch] = [:]
    private var enrichmentFlushTask: Task<Void, Never>?
    private var suppressDerivedRebuildOnNextSnapshot = false
    private var pendingCoverBatch: [String: String] = [:]
    private var coverBatchFlushTask: Task<Void, Never>?
    private var lastLyricsTrackId: String?
    private var lastArtworkKey: String?
    private var lastPrefetchKey: String = ""
    private var cachedOnlineTracksPool: [CatalogTrack] = []
    private var cachedPlaylistEntries: [String: [ResolvedPlaylistEntry]] = [:]
    private var cachedPlaylistCollages: [String: [String?]] = [:]
    private var cachedPlaylistFallbacks: [String: String] = [:]
    private var recommendationBatch: Int = 0
    private var recentRecommendationBatches: [[String]] = []
    private var latestLocalSnapshot: CatalogSnapshot = CatalogSnapshot()
    private var hdCoverRescueAttempted = Set<String>()
    private var pendingTransitionDirection: TrackTransitionDirection?
    private var eqPersistTask: Task<Void, Never>?
    private var noticeDismissTask: Task<Void, Never>?
    private var isAppForeground: Bool = true
    private var isLyricsPageActive: Bool = false
    private var didBootstrap = false

    public func bindLocalLibraryMirror(_ mirror: @escaping @Sendable ([CatalogTrack]) -> Void) {
        $snapshot
            .map(\.tracks)
            .sink { tracks in
                mirror(tracks)
            }
            .store(in: &cancellables)
    }

    public init(
        catalogRepository: LocalCatalogRepositoryProtocol,
        overridesStore: MetadataOverridesStoreProtocol,
        playbackEngine: PlaybackEngineProtocol,
        audioCache: AudioCacheManagerProtocol,
        collectionsStore: CollectionsStoreProtocol,
        settingsStore: AppSettingsStoreProtocol,
        equalizerStore: EqualizerStoreProtocol = EqualizerStore(),
        diagnosticsStore: DiagnosticsStoreProtocol,
        musicSourcesStore: MusicSourcesStoreProtocol,
        homeService: PublicHomeServiceProtocol,
        searchService: OnlineSearchServiceProtocol,
        metadataService: MetadataEnrichmentServiceProtocol,
        portraitService: ArtistPortraitServiceProtocol,
        lyricsService: OnlineLyricsServiceProtocol,
        radioService: HitsRadioServiceProtocol,
        playbackResolver: OnlinePlaybackResolverProtocol,
        netEaseAccountService: NetEaseAccountServiceProtocol = NetEaseAccountService.shared
    ) {
        self.catalogRepository = catalogRepository
        self.overridesStore = overridesStore
        self.playbackEngine = playbackEngine
        self.audioCache = audioCache
        self.collectionsStore = collectionsStore
        self.settingsStore = settingsStore
        self.equalizerStore = equalizerStore
        self.diagnosticsStore = diagnosticsStore
        self.musicSourcesStore = musicSourcesStore
        self.homeService = homeService
        self.searchService = searchService
        self.metadataService = metadataService
        self.portraitService = portraitService
        self.lyricsService = lyricsService
        self.radioService = radioService
        self.playbackResolver = playbackResolver
        self.netEaseAccountService = netEaseAccountService

        PrismL10n.setLanguage(PrismAppLanguage.parse(settingsStore.settings.preferredLanguage))
        self.settings = settingsStore.settings
        self.uiState.settings = settingsStore.settings
        self.equalizerState = equalizerStore.state
        self.netEaseAccount = netEaseAccountService.snapshot
        let initialAppleMusicAuth = playbackEngine.appleMusicBridge?.authorizationStatus ?? .unavailable
        self.appleMusicAuthStatus = initialAppleMusicAuth
        self.uiState.appleMusicAuthStatus = initialAppleMusicAuth
        let initialFallbackAllowed = settingsStore.settings.onlineMaterialsEnabled
            && settingsStore.settings.appleMusicSourceEnabled
            && initialAppleMusicAuth.isAuthorized
        let prefsBox = LockedRuntimePreferencesBox(
            quality: settingsStore.settings.onlineQuality,
            lyricPrefs: LyricSourcePreferences(settings: settingsStore.settings),
            appleMusicFallbackEnabled: initialFallbackAllowed
        )
        self.runtimePrefsBox = prefsBox
        if let concreteLyrics = lyricsService as? LyricCoordinator {
            concreteLyrics.setSourcePreferencesProvider { prefsBox.lyricPrefs }
        }
        if let concreteResolver = playbackResolver as? OnlinePlaybackResolver {
            concreteResolver.setAppleMusicFallbackEnabledProvider { prefsBox.appleMusicFallbackEnabled }
        }
        let engine = (radioService as? HitsScheduleRepository)?.catalogEngine ?? PrismRadioCatalogEngine.shared
        self.radioActiveChannelId = engine.canonicalChannelId(settingsStore.settings.radioChannelId)
        OnlineMaterialsPolicy.setEnabled(settingsStore.settings.onlineMaterialsEnabled)
        audioCache.isOnlineAllowed = { OnlineMaterialsPolicy.isEnabled() }
        playbackEngine.applyEqualizer(enabled: equalizerStore.state.enabled, gains: equalizerStore.state.gains)
        playbackEngine.setAppleMusicCompanionEnabled(
            settingsStore.settings.appleMusicCompanionSyncEnabled && initialAppleMusicAuth.isAuthorized
        )
        self.progressState = PlaybackProgressState(engine: playbackEngine)
        self.enrichmentQueue = MetadataEnrichmentQueue(
            repository: (metadataService as? TitleMetadataRepository) ?? TitleMetadataRepository.shared
        )
        self.sourceGroups = musicSourcesStore.groups
        self.playlists = collectionsStore.playlists
        self.uiState.playlists = collectionsStore.playlists
        self.recentTracks = collectionsStore.recentTracks
        self.playbackState = playbackEngine.state
        self.uiState.playbackState = playbackEngine.state
        self.uiState.currentTrackId = playbackEngine.state.currentTrack?.id
        self.uiState.isAppleMusicActive = (playbackEngine.state.playbackBackend == .appleMusic)
        self.availableOutputs = playbackEngine.availableOutputs
        self.cacheUsageText = ""

        playbackEngine.onExternalAppleMusicActivated = { [weak self] in
            self?.stopRadioIfActive()
        }
        syncCacheQualityTag()
        rebuildCachedCollections()
        bindOnlineStreamResolver()
        bindPublishers()
        bindEnrichmentQueue()
    }

    private func syncCacheQualityTag() {
        let base = settings.onlineQuality.rawValue
        let tag = netEaseAccount.isVipAuthenticated ? "\(base)-vip" : base
        if playbackEngine.cacheQualityTag != tag {
            playbackEngine.cacheQualityTag = tag
        }
    }

    /// Wires on-demand virtual `online://` stream resolution directly into `PlaybackEngine` so
    /// every track in "为你推荐", Trends, Daily Album, Channels, Genres, Playlists, and Search
    /// stays in the full Up Next queue and resolves cleanly on tap, Next, Previous, Shuffle, or auto-advance.
    private func bindOnlineStreamResolver() {
        self.playbackEngine.onlineStreamResolver = { [weak self] playbackTrack in
            let snapshotContext: (
                enabled: Bool,
                quality: OnlineQualityPreference,
                resolver: OnlinePlaybackResolverProtocol,
                localMatch: CatalogTrack?
            )? = await MainActor.run { [weak self] in
                guard let self else { return nil }
                return (
                    self.settings.onlineMaterialsEnabled,
                    self.settings.onlineQuality,
                    self.playbackResolver,
                    self.findMatchingLocalTrack(for: playbackTrack.toCatalogTrack())
                )
            }
            guard let snapshotContext else { return nil }

            if !snapshotContext.enabled {
                if let local = snapshotContext.localMatch,
                   let localUri = local.playbackUri,
                   Self.isDirectlyPlayableURI(localUri) {
                    return OnlinePlaybackResolution(
                        playbackUrl: localUri,
                        provider: "local",
                        headers: [:],
                        coverUrl: local.artworkUri,
                        durationMs: local.durationMs > 0 ? local.durationMs : nil
                    )
                }
                return nil
            }

            let catalogTrack = playbackTrack.toCatalogTrack()
            if let resolution = await snapshotContext.resolver.resolve(track: catalogTrack, quality: snapshotContext.quality) {
                return resolution
            }

            if let local = snapshotContext.localMatch,
               let localUri = local.playbackUri,
               Self.isDirectlyPlayableURI(localUri) {
                return OnlinePlaybackResolution(
                    playbackUrl: localUri,
                    provider: "local",
                    headers: [:],
                    coverUrl: local.artworkUri,
                    durationMs: local.durationMs > 0 ? local.durationMs : nil
                )
            }
            return nil
        }
    }

    private func bindEnrichmentQueue() {
        enrichmentQueue.statusPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                self?.enrichmentStatus = status
            }
            .store(in: &cancellables)

        enrichmentQueue.onPatchApplied = { [weak self] trackId, patch in
            Task { @MainActor [weak self] in
                guard let self, !patch.isEmpty else { return }
                self.overridesStore.setAutoEnrichedMetadata(trackId: trackId, patch: patch)
                // Coalesce rapid 5-worker enrichment UI updates into a 350ms batch so scrolling LibraryView
                // never triggers 5 separate catalog re-sorts per second!
                self.enqueueEnrichmentPatch(trackId: trackId, patch: patch)
            }
        }

        enrichmentQueue.onMetadataDiscovered = { [weak self] trackId, _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackState.currentTrack?.id == trackId else { return }
                await LyricCoordinator.shared.invalidateNegativeCaches()
                self.loadLyricsForCurrentTrack(forceOnline: true)
            }
        }
    }

    private func bindPublishers() {
        settingsStore.settingsPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                guard let self else { return }
                let previousLanguage = PrismAppLanguage.parse(self.settings.preferredLanguage)
                let updatedLanguage = PrismAppLanguage.parse(updated.preferredLanguage)
                let languageChanged = previousLanguage != updatedLanguage || PrismL10n.language != updatedLanguage
                let onlineChanged = self.settings.onlineMaterialsEnabled != updated.onlineMaterialsEnabled
                let cacheLimitChanged = self.settings.audioCacheLimitGB != updated.audioCacheLimitGB
                let qualityChanged = self.settings.onlineQuality != updated.onlineQuality
                let appleMusicSourceChanged = self.settings.appleMusicSourceEnabled != updated.appleMusicSourceEnabled
                let appleMusicCompanionChanged = self.settings.appleMusicCompanionSyncEnabled != updated.appleMusicCompanionSyncEnabled
                let radioChannelChanged = self.settings.radioChannelId != updated.radioChannelId
                let previousLyricPrefs = LyricSourcePreferences(settings: self.settings)
                let updatedLyricPrefs = LyricSourcePreferences(settings: updated)
                let lyricSourcesChanged = previousLyricPrefs != updatedLyricPrefs
                let nextFallbackAllowed = updated.onlineMaterialsEnabled
                    && updated.appleMusicSourceEnabled
                    && self.appleMusicAuthStatus.isAuthorized
                self.runtimePrefsBox.update(
                    quality: updated.onlineQuality,
                    lyricPrefs: updatedLyricPrefs,
                    appleMusicFallbackEnabled: nextFallbackAllowed
                )
                if languageChanged {
                    PrismL10n.setLanguage(updatedLanguage)
                }
                if self.settings != updated {
                    self.settings = updated
                }
                if languageChanged {
                    self.refreshLocalizedDerivedState()
                }
                if radioChannelChanged {
                    let canonical = self.radioCatalogEngine.canonicalChannelId(updated.radioChannelId)
                    if self.radioActiveChannelId != canonical {
                        self.radioActiveChannelId = canonical
                        self.regenerateRadioSchedule(now: Date(), switchLiveIfActive: self.isRadioActive)
                    }
                }
                if onlineChanged {
                    OnlineMaterialsPolicy.setEnabled(updated.onlineMaterialsEnabled)
                }
                if appleMusicSourceChanged || onlineChanged {
                    (self.playbackResolver as? OnlinePlaybackResolver)?.invalidateCache()
                }
                if appleMusicCompanionChanged {
                    self.playbackEngine.setAppleMusicCompanionEnabled(
                        updated.appleMusicCompanionSyncEnabled && self.appleMusicAuthStatus.isAuthorized
                    )
                }
                if qualityChanged {
                    self.syncCacheQualityTag()
                }
                if lyricSourcesChanged, self.playbackState.currentTrack != nil {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let concreteLyrics = self.lyricsService as? LyricCoordinator {
                            await concreteLyrics.invalidateNegativeCaches()
                        }
                        self.loadLyricsForCurrentTrack(forceOnline: true)
                    }
                }
                if cacheLimitChanged {
                    let bytes = Int64(updated.audioCacheLimitGB * 1024 * 1024 * 1024)
                    let cache = self.audioCache
                    Task.detached(priority: .utility) { [weak self] in
                        cache.limitBytes = bytes
                        let usage = Self.formatCacheUsage(bytes: cache.currentUsageBytes())
                        await MainActor.run { [weak self] in
                            if let self, self.cacheUsageText != usage {
                                self.cacheUsageText = usage
                            }
                        }
                    }
                }
                if onlineChanged && updated.onlineMaterialsEnabled {
                    self.refreshFullPlayArtwork(for: self.playbackState.currentTrack)
                    Task { await self.refreshHome(explicitRetry: false) }
                    if updated.autoEnrichmentEnabled {
                        self.syncEnrichmentQueueCatalog(autoStart: true)
                    }
                } else if onlineChanged && !updated.onlineMaterialsEnabled {
                    self.enrichmentQueue.stop()
                    self.stopRadio()
                }
            }
            .store(in: &cancellables)

        musicSourcesStore.groupsPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                self?.sourceGroups = updated
            }
            .store(in: &cancellables)

        netEaseAccountService.snapshotPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                guard let self else { return }
                let vipChanged = self.netEaseAccount.isVipAuthenticated != updated.isVipAuthenticated
                self.netEaseAccount = updated
                if vipChanged {
                    self.syncCacheQualityTag()
                }
            }
            .store(in: &cancellables)

        audioCache.usageBytesPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] bytes in
                guard let self else { return }
                let next = Self.formatCacheUsage(bytes: bytes)
                if self.cacheUsageText != next {
                    self.cacheUsageText = next
                }
            }
            .store(in: &cancellables)

        equalizerStore.statePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                guard let self, self.equalizerState != updated else { return }
                self.equalizerState = updated
                self.playbackEngine.applyEqualizer(enabled: updated.enabled, gains: updated.gains)
            }
            .store(in: &cancellables)

        if let bridge = playbackEngine.appleMusicBridge {
            bridge.authorizationStatusPublisher
                .receive(on: RunLoop.main)
                .sink { [weak self] status in
                    guard let self else { return }
                    self.applyAppleMusicAuthorizationStatus(status)
                }
                .store(in: &cancellables)
        }

        playbackEngine.statePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                guard let self else { return }
                let previousTrackId = self.playbackState.currentTrack?.id
                let previousArtUri = self.playbackState.currentTrack?.artworkUri
                let previousIndex = self.playbackState.currentIndex
                let previousError = self.playbackState.error
                self.playbackState = updated

                let isAmActive = (updated.playbackBackend == .appleMusic)
                if self.uiState.isAppleMusicActive != isAmActive {
                    self.uiState.isAppleMusicActive = isAmActive
                }

                if let error = updated.error, !error.isEmpty, error != previousError,
                   let failedTrack = updated.currentTrack, failedTrack.id.hasPrefix("hits:") {
                    self.handleRadioPlaybackFailure(forTrackId: failedTrack.id)
                } else if self.isRadioActive,
                          let activeTrack = updated.currentTrack,
                          activeTrack.id.hasPrefix("hits:"),
                          updated.isPlaying,
                          !updated.isBuffering,
                          updated.error == nil {
                    self.radioConsecutiveSkips = 0
                    if self.radioState.buffering {
                        var next = self.radioState
                        next.buffering = false
                        self.radioState = next
                    }
                }

                let current = updated.currentTrack
                let nextResolvingId: String? = (updated.isBuffering && current?.isVirtualOnlineURI == true) ? current?.id : nil
                if self.resolvingTrackId != nextResolvingId {
                    self.resolvingTrackId = nextResolvingId
                }

                if current?.id != previousTrackId || self.availableOutputs.isEmpty {
                    let outputs = self.playbackEngine.availableOutputs
                    if self.availableOutputs != outputs {
                        self.availableOutputs = outputs
                    }
                }

                if current?.id != previousTrackId {
                    if let explicit = self.pendingTransitionDirection {
                        self.lastTrackTransitionDirection = explicit
                        self.pendingTransitionDirection = nil
                    } else if previousTrackId != nil && previousIndex >= 0 && updated.currentIndex >= 0 && updated.currentIndex != previousIndex {
                        self.lastTrackTransitionDirection = updated.currentIndex > previousIndex ? .forward : .backward
                    } else {
                        self.lastTrackTransitionDirection = .neutral
                    }
                    self.trackTransitionSerial &+= 1
                } else if self.pendingTransitionDirection != nil {
                    self.pendingTransitionDirection = nil
                }

                if current?.id != previousTrackId || current?.artworkUri != previousArtUri {
                    self.refreshFullPlayArtwork(for: current)
                }

                if current?.id != previousTrackId {
                    if let current, !updated.isAppleMusicCompanion {
                        self.collectionsStore.recordRecent(current.toCatalogTrack())
                        self.recentTracks = self.collectionsStore.recentTracks
                        self.enrichmentQueue.prioritize(currentId: current.id, visibleIds: self.visibleLibraryIds)
                    }
                    self.loadLyricsForCurrentTrack(forceOnline: false)
                }

                if !updated.isAppleMusicCompanion {
                    let nextUpcomingId = self.playbackEngine.upcomingTracks(limit: 1).first?.id ?? ""
                    let prefetchKey = "\(updated.currentIndex)|\(updated.queue.count)|\(updated.queue.first?.id ?? "")|\(nextUpcomingId)|\(updated.repeatMode.rawValue)|\(updated.shuffleEnabled)"
                    if current?.id != previousTrackId || prefetchKey != self.lastPrefetchKey {
                        self.lastPrefetchKey = prefetchKey
                        self.prefetchUpcomingOnlineTracks(in: updated)
                    }
                    if let current, updated.durationMs > 0 {
                        self.enrichmentQueue.notifyDurationDiscovered(trackId: current.id, durationMs: updated.durationMs)
                    }
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Bootstrap

    public func bootstrapIfNeeded() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        diagnosticsStore.record(.started)
        let initialLimitBytes = Int64(settings.audioCacheLimitGB * 1024 * 1024 * 1024)
        let cache = audioCache
        Task.detached(priority: .utility) { [weak self] in
            cache.limitBytes = initialLimitBytes
            let usage = Self.formatCacheUsage(bytes: cache.currentUsageBytes())
            await MainActor.run { [weak self] in
                if let self, self.cacheUsageText != usage {
                    self.cacheUsageText = usage
                }
            }
        }

        let loaded = await catalogRepository.loadSnapshot()
        snapshot = applyOverrides(to: loaded)
        preloadCachedArtistPortraitsSync()
        sources = await catalogRepository.listSources()
        syncCollectionsState()
        syncEnrichmentQueueCatalog(autoStart: settings.onlineMaterialsEnabled && settings.autoEnrichmentEnabled)

        if !playbackEngine.restoreSnapshot() {
            diagnosticsStore.record(.localRoute)
        } else {
            refreshFullPlayArtwork(for: playbackEngine.state.currentTrack)
            loadLyricsForCurrentTrack(forceOnline: false)
        }

        if settings.onlineMaterialsEnabled {
            selectedPage = .home
            ensureRadioScheduleLoaded(now: Date())
            let lang = PrismL10n.resolvedLanguage.feedLanguageTag
            let cachedFeed = await Task.detached(priority: .userInitiated) {
                PublicHomeRepository.shared.cachedHomeFeedSync(language: lang)
            }.value
            if let cachedFeed {
                applyHomeFeed(cachedFeed)
            }
            // Silent off-main TTML hub index prewarm AFTER cachedFeed & restoreSnapshot so
            // cold-start Time-to-First-Frame stays 0ms blocked while eliminating 1.5s first-song TTML delay!
            Task.detached(priority: .utility) {
                await CommunityTtmlHubLyrics.shared.prewarmIndexes()
            }
            if netEaseAccount.isAuthenticated {
                Task { [weak self] in
                    await self?.refreshNetEaseProfile(silent: true)
                }
            }
            await refreshHome(explicitRetry: false)
        } else {
            selectedPage = .library
        }
    }

    // MARK: - Computed Collections (1:1 Parity with Android)

    public func isFavorite(_ trackId: String) -> Bool {
        _ = favoriteIdsVersion
        _ = uiState.favoriteIdsVersion
        return collectionsStore.isFavorite(trackId)
    }

    public func isSavedInLibrary(_ track: CatalogTrack) -> Bool {
        _ = savedOnlineIdsVersion
        _ = uiState.savedOnlineIdsVersion
        return track.isLocal || collectionsStore.isSavedOnlineTrack(track: track)
    }

    public func toggleSaveOnlineTrackToLibrary(_ track: CatalogTrack) {
        guard !track.isLocal else { return }
        if collectionsStore.isSavedOnlineTrack(track: track) {
            if collectionsStore.removeOnlineTrackFromLibrary(track: track) {
                savedOnlineIdsVersion += 1
                snapshot = applyOverrides(to: latestLocalSnapshot)
                showNotice(PrismL10n.tr("已从曲库移除", "Removed from library"))
            }
        } else {
            var enriched = track
            if let cover = resolvedOnlineCover(for: track), !cover.isEmpty {
                enriched.artworkUri = cover
            }
            if collectionsStore.addOnlineTrackToLibrary(enriched) {
                savedOnlineIdsVersion += 1
                snapshot = applyOverrides(to: latestLocalSnapshot)
                showNotice(PrismL10n.tr("已添加到曲库", "Added to library"))
            }
        }
    }

    private func rebuildCachedCollections() {
        var pool = onlineSearchResults
        if let trending = homeFeed?.trending?.tracks { pool.append(contentsOf: trending) }
        if let channels = homeFeed?.channels {
            for s in channels { pool.append(contentsOf: s.tracks) }
        }
        if let explore = homeFeed?.explore {
            for s in explore { pool.append(contentsOf: s.tracks) }
        }
        if let daily = dailyAlbum?.tracks { pool.append(contentsOf: daily) }
        cachedOnlineTracksPool = pool

        let localTracks = snapshot.tracks
        let nextFavorites = collectionsStore.resolvedFavoriteTracks(library: localTracks, online: pool)
        if favoriteTracks != nextFavorites {
            favoriteTracks = nextFavorites
        }

        var entriesMap: [String: [ResolvedPlaylistEntry]] = [:]
        var collagesMap: [String: [String?]] = [:]
        var fallbacksMap: [String: String] = [:]
        entriesMap.reserveCapacity(playlists.count)
        collagesMap.reserveCapacity(playlists.count)
        fallbacksMap.reserveCapacity(playlists.count)
        for playlist in playlists {
            let entries = collectionsStore.resolveEntries(for: playlist, local: localTracks, online: pool)
            entriesMap[playlist.id] = entries
            collagesMap[playlist.id] = collectionsStore.resolveCollageArtwork(for: playlist, local: localTracks, online: pool)
            if let fallback = entries.first(where: { $0.track.artworkUri?.isEmpty == false })?.track.artworkUri {
                fallbacksMap[playlist.id] = fallback
            }
        }
        cachedPlaylistEntries = entriesMap
        cachedPlaylistCollages = collagesMap
        cachedPlaylistFallbacks = fallbacksMap
        if uiState.playlistFallbacks != fallbacksMap {
            uiState.playlistFallbacks = fallbacksMap
        }
    }

    private func rebuildHomeSectionCandidates() {
        var map: [String: [String]] = [:]
        if let trending = homeFeed?.trending {
            let arts = trending.tracks.compactMap { resolvedOnlineCover(for: $0) }
            map[trending.id] = prismVariedArtworkCandidates(primary: arts.first, candidates: arts)
        }
        if let daily = dailyAlbum {
            let arts = ([daily.album.coverUri].compactMap { $0 }) + daily.tracks.compactMap { resolvedOnlineCover(for: $0) }
            map["daily:\(daily.album.id)"] = prismVariedArtworkCandidates(primary: arts.first, candidates: arts)
        }
        for section in homeChannels + homeExplore {
            let arts = section.tracks.compactMap { resolvedOnlineCover(for: $0) }
            map[section.id] = prismVariedArtworkCandidates(primary: arts.first, candidates: arts)
        }
        if uiState.homeSectionCandidates != map {
            uiState.homeSectionCandidates = map
        }
    }

    private func rebuildDerivedGroups() {
        let tracks = snapshot.tracks
        let portraits = artistPortraits
        let separators = CharacterSet(charactersIn: ",，、/;；&＆")
        let ignoredArtists: Set<String> = ["", "unknown", "unknown artist", "未知", "未知艺人", "未知艺术家"]

        var artistBucket: [String: (name: String, tracks: [CatalogTrack], seenIds: Set<String>)] = [:]
        for track in tracks {
            let names = track.artist
                .components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !ignoredArtists.contains($0.lowercased()) }
            for name in names {
                let key = Self.artistKey(name)
                if var existing = artistBucket[key] {
                    if existing.seenIds.insert(track.id).inserted {
                        existing.tracks.append(track)
                        artistBucket[key] = existing
                    }
                } else {
                    artistBucket[key] = (name: name, tracks: [track], seenIds: [track.id])
                }
            }
        }

        artistGroups = artistBucket.map { key, entry in
            ArtistGroup(
                id: key,
                name: entry.name,
                tracks: entry.tracks,
                portraitUri: portraits[key],
                fallbackArtworkUri: entry.tracks.first(where: { $0.artworkUri?.isEmpty == false })?.artworkUri
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let ignoredAlbums: Set<String> = ["", "unknown", "unknown album", "未知专辑", "未知專輯"]
        var albumBucket: [String: [CatalogTrack]] = [:]
        for track in tracks {
            let trimmedAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ignoredAlbums.contains(trimmedAlbum.lowercased()) else { continue }
            let key = "\(trimmedAlbum.lowercased())\u{001F}\(track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            albumBucket[key, default: []].append(track)
        }

        albumGroups = albumBucket.compactMap { key, list -> AlbumGroup? in
            guard let first = list.first else { return nil }
            let cover = list.first(where: { $0.artworkUri?.isEmpty == false })?.artworkUri
            return AlbumGroup(
                id: key,
                title: first.album.trimmingCharacters(in: .whitespacesAndNewlines),
                artist: first.artist.trimmingCharacters(in: .whitespacesAndNewlines),
                tracks: list,
                artworkUri: cover
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public static func artistKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Notices

    public func showNotice(_ text: String) {
        notice = text
        noticeDismissTask?.cancel()
        noticeDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    public func dismissNotice() {
        noticeDismissTask?.cancel()
        notice = nil
    }

    // MARK: - Settings Mutations

    public func updateSettings(_ transform: (inout AppSettings) -> Void) {
        let previousLanguage = PrismAppLanguage.parse(settingsStore.settings.preferredLanguage)
        settingsStore.update(transform)
        let next = settingsStore.settings
        let nextLanguage = PrismAppLanguage.parse(next.preferredLanguage)
        if nextLanguage != previousLanguage || PrismL10n.language != nextLanguage {
            PrismL10n.setLanguage(nextLanguage)
        }
        if settings.preferredLanguage != next.preferredLanguage {
            settings.preferredLanguage = next.preferredLanguage
            refreshLocalizedDerivedState()
        }
    }

    private func refreshLocalizedDerivedState() {
        let targetResolved = PrismL10n.resolvedLanguage
        let feedLang = targetResolved.feedLanguageTag

        if let currentFeed = homeFeed {
            let rails = currentFeed.distinctRails(language: feedLang)
            homeChannels = rails.channels
            homeExplore = rails.explore
            if let concreteRepo = homeService as? PublicHomeRepository {
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let reparsed = concreteRepo.cachedHomeFeedSync(language: feedLang) else { return }
                    await MainActor.run { [weak self] in
                        guard let self, PrismL10n.resolvedLanguage == targetResolved else { return }
                        self.applyHomeFeed(reparsed)
                    }
                }
            }
        }
        if !settings.onlineMaterialsEnabled && homeMessage != nil {
            homeMessage = PrismL10n.tr("在线资料已关闭，可前往设置开启。", "Online materials are turned off in Settings.")
        }
        refreshRadioLocalizedLabels()
        if !cacheUsageText.isEmpty {
            let cache = audioCache
            Task.detached(priority: .utility) { [weak self] in
                let usage = Self.formatCacheUsage(bytes: cache.currentUsageBytes())
                await MainActor.run { [weak self] in
                    guard let self, PrismL10n.resolvedLanguage == targetResolved else { return }
                    if self.cacheUsageText != usage {
                        self.cacheUsageText = usage
                    }
                }
            }
        }
    }

    public func setLyricFontSize(_ pt: Int) {
        let clamped = LyricSizeConstraints.clamp(pt)
        settingsStore.update { $0.lyricFontSizePt = clamped }
    }

    public func adjustLyricOffset(by deltaMs: Int64) {
        let next = min(max(settings.lyricOffsetMs + deltaMs, -15_000), 15_000)
        settingsStore.update { $0.lyricOffsetMs = next }
    }

    public func resetLyricOffset() {
        settingsStore.update { $0.lyricOffsetMs = 0 }
    }

    private nonisolated static func formatCacheUsage(bytes: Int64) -> String {
        let formatted = ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
        return PrismL10n.tr("已使用 \(formatted)", "Using \(formatted)")
    }

    public func setCacheLimit(gb: Double) {
        let clamped = min(max(gb, 0.25), 16.0)
        settingsStore.update { $0.audioCacheLimitGB = clamped }
        let bytes = Int64(clamped * 1024 * 1024 * 1024)
        let cache = audioCache
        Task.detached(priority: .utility) { [weak self] in
            cache.limitBytes = bytes
            cache.pruneToBudget()
            let usage = Self.formatCacheUsage(bytes: cache.currentUsageBytes())
            await MainActor.run { [weak self] in
                if let self, self.cacheUsageText != usage {
                    self.cacheUsageText = usage
                }
            }
        }
        showNotice(PrismL10n.tr("缓存上限已更新", "Cache limit updated"))
    }

    public func clearAudioCache() {
        let cache = audioCache
        Task.detached(priority: .utility) { [weak self] in
            cache.clearAll()
            let usage = Self.formatCacheUsage(bytes: cache.currentUsageBytes())
            await MainActor.run { [weak self] in
                if let self, self.cacheUsageText != usage {
                    self.cacheUsageText = usage
                }
            }
        }
        diagnosticsStore.record(.cacheCleared)
        showNotice(PrismL10n.tr("已清除在线歌曲缓存", "Online song cache cleared"))
    }

    public func clearAutoArtworkCacheKeepingManual() async {
        enrichmentQueue.stop()
        await catalogRepository.clearAutoCachedArtworkKeepingManual()
        overridesStore.clearAutoEnrichedKeepingManual()
        await metadataService.clearAutoCache()
        await portraitService.clearAutoCache()
        PrismArtworkLoader.shared.clearMemoryCache()
        artistPortraits.removeAll()
        hdCoverRescueAttempted.removeAll()
        artworkRevision += 1
        portraitRevision += 1
        let reloaded = await catalogRepository.loadSnapshot()
        snapshot = applyOverrides(to: reloaded)
        syncEnrichmentQueueCatalog(autoStart: false)
        showNotice(PrismL10n.tr("已清除自动封面与头像缓存（保留手动选择）", "Cleared auto artwork cache (manual picks kept)"))
    }

    public func exportDiagnosticsFile() -> URL? {
        do {
            let url = try diagnosticsStore.exportLogToTempFile()
            diagnosticsStore.record(.logExported)
            return url
        } catch {
            showNotice(PrismL10n.tr("日志导出失败", "Failed to export diagnostics"))
            return nil
        }
    }

    // MARK: - Local Library Import & Management

    public func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty, !isImporting else { return }
        isImporting = true
        defer { isImporting = false }

        let result = await catalogRepository.importURLs(urls)
        snapshot = applyOverrides(to: result.snapshot)
        sources = await catalogRepository.listSources()
        diagnosticsStore.record(.catalogImported)
        diagnosticsStore.recordCatalogMetadata(result.metadata)

        if result.imported > 0 {
            showNotice(
                PrismL10n.tr(
                    "已导入 \(result.imported) 首歌曲",
                    "Imported \(result.imported) tracks"
                )
            )
            syncEnrichmentQueueCatalog(autoStart: settings.autoEnrichmentEnabled && settings.onlineMaterialsEnabled)
        } else if let warning = result.warning, !warning.isEmpty {
            showNotice(warning)
        } else {
            showNotice(PrismL10n.tr("未找到新的音频文件", "No new audio files found"))
        }
    }

    public func rescanLibrary() async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }

        let result = await catalogRepository.rescanAll()
        snapshot = applyOverrides(to: result.snapshot)
        sources = await catalogRepository.listSources()
        artworkRevision += 1
        syncEnrichmentQueueCatalog(autoStart: settings.autoEnrichmentEnabled && settings.onlineMaterialsEnabled)
        showNotice(PrismL10n.tr("曲库已重新扫描", "Library rescanned"))
    }

    public func removeSource(id: String) async {
        let updated = await catalogRepository.removeSource(id: id)
        snapshot = applyOverrides(to: updated)
        sources = await catalogRepository.listSources()
    }

    public func removeTrackFromLibrary(_ track: CatalogTrack) async {
        if !track.isLocal {
            if collectionsStore.removeOnlineTrackFromLibrary(track: track) {
                savedOnlineIdsVersion += 1
                snapshot = applyOverrides(to: latestLocalSnapshot)
                showNotice(PrismL10n.tr("已从曲库移除", "Removed from library"))
            }
            return
        }
        let updated = await catalogRepository.removeTrack(id: track.id)
        snapshot = applyOverrides(to: updated)
        showNotice(PrismL10n.tr("已从曲库移除", "Removed from library"))
    }

    // MARK: - Playback & Online Stream Resolution (Full Virtual online:// Up Next Queues!)

    private nonisolated static func isDirectlyPlayableURI(_ uri: String?) -> Bool {
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("online://") { return false }
        return lower.hasPrefix("file://") || lower.hasPrefix("https://") || lower.hasPrefix("http://") || raw.hasPrefix("/")
    }

    /// Converts a `CatalogTrack` into a queue-ready `PlaybackTrack`, applying any warmed online cover
    /// and synthesizing a virtual `online://` URI for unresolved online tracks so sibling queues stay 100% intact.
    private func makeQueuePlaybackTrack(
        for track: CatalogTrack,
        allowOnlineVirtual: Bool = true
    ) -> PlaybackTrack? {
        var enriched = track
        if let resolvedCover = resolvedOnlineCover(for: track), !resolvedCover.isEmpty {
            enriched.artworkUri = resolvedCover
        }
        if !allowOnlineVirtual && !Self.isDirectlyPlayableURI(enriched.playbackUri) {
            if let localMatch = findMatchingLocalTrack(for: enriched) {
                return PlaybackTrack(catalogTrack: localMatch, allowVirtualOnline: false)
            }
            return nil
        }
        return PlaybackTrack(catalogTrack: enriched, allowVirtualOnline: allowOnlineVirtual)
    }

    /// Prefetches the next 2 upcoming online tracks (honoring `shuffleOrder` & `.repeatAll` via
    /// `playbackEngine.upcomingTracks(limit: 2)`) and preloads adjacent 1024px artwork so
    /// Next/Previous/Shuffle/auto-advance start near-instantaneously.
    private func prefetchUpcomingOnlineTracks(in state: PlaybackState) {
        let count = state.queue.count
        guard count > 0, state.currentIndex >= 0, state.currentIndex < count else { return }

        var upcomingItems = playbackEngine.upcomingTracks(limit: 2)
        if upcomingItems.isEmpty && count > 1 {
            for offset in 1...min(2, count - 1) {
                let candidate = state.currentIndex + offset
                if candidate < count {
                    upcomingItems.append(state.queue[candidate])
                } else if state.repeatMode == .all {
                    let wrapped = candidate % count
                    if wrapped != state.currentIndex {
                        upcomingItems.append(state.queue[wrapped])
                    }
                }
            }
        }

        var onlineToPrefetch: [CatalogTrack] = []
        var adjacentArtworkUris: [String] = []
        var seenArtworkUris = Set<String>()
        func appendAdjacentArt(for item: PlaybackTrack) {
            if let art = resolvedArtworkURI(for: item)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !art.isEmpty,
               seenArtworkUris.insert(art).inserted {
                adjacentArtworkUris.append(art)
            }
        }

        for item in upcomingItems {
            appendAdjacentArt(for: item)
            if !item.isLocal {
                onlineToPrefetch.append(item.toCatalogTrack())
            }
        }

        let prevIndex: Int = {
            if state.currentIndex > 0 { return state.currentIndex - 1 }
            if state.repeatMode == .all && count > 1 { return count - 1 }
            return -1
        }()
        if prevIndex >= 0 && prevIndex < count {
            appendAdjacentArt(for: state.queue[prevIndex])
        }

        if !onlineToPrefetch.isEmpty {
            prefetchOnlineTracks(onlineToPrefetch)
        }
        if !adjacentArtworkUris.isEmpty {
            let urisToPreload = adjacentArtworkUris
            let rev = artworkRevision
            let onlineAllowed = settings.onlineMaterialsEnabled
            Task.detached(priority: .utility) {
                for uri in urisToPreload {
                    _ = await PrismArtworkLoader.shared.loadImage(
                        uri: uri,
                        targetPixelSize: 1024,
                        revision: rev,
                        onlineAllowed: onlineAllowed,
                        timeoutSeconds: 3.0
                    )
                }
            }
        }
    }

    public func playTrack(_ track: CatalogTrack, inContext context: [CatalogTrack] = []) {
        let onlineAllowed = settings.onlineMaterialsEnabled
        let targetIsDirect = Self.isDirectlyPlayableURI(track.playbackUri)

        // When online materials are off and the tapped track isn't directly playable,
        // try substituting a matching local track while preserving all playable siblings in `context`.
        if !onlineAllowed && !targetIsDirect {
            guard let localMatch = findMatchingLocalTrack(for: track) else {
                showNotice(PrismL10n.tr("请先在设置中开启在线资料", "Enable online materials in Settings first"))
                return
            }
            let rawList = context.isEmpty ? [localMatch] : context.map { $0.id == track.id ? localMatch : $0 }
            let playableQueue = rawList.compactMap { makeQueuePlaybackTrack(for: $0, allowOnlineVirtual: false) }
            let startIdx = playableQueue.firstIndex(where: { $0.id == localMatch.id }) ?? 0
            guard !playableQueue.isEmpty else { return }
            stopRadioIfActive()
            playbackEngine.playQueue(playableQueue, startIndex: startIdx, autoPlay: true)
            return
        }

        // Preserve EVERY track in `context` (local, pre-resolved online, AND unresolved online as virtual `online://`)
        // and hand the full queue synchronously to `PlaybackEngine` so rapid taps never race and Up Next is populated immediately!
        let allowVirtual = onlineAllowed
        let sourceList = context.isEmpty ? [track] : context
        var fullQueue: [PlaybackTrack] = []
        fullQueue.reserveCapacity(sourceList.count)
        var startIdx: Int?

        for item in sourceList {
            let candidate = (item.id == track.id) ? track : item
            if let playable = makeQueuePlaybackTrack(for: candidate, allowOnlineVirtual: allowVirtual) {
                if candidate.id == track.id && startIdx == nil {
                    startIdx = fullQueue.count
                }
                fullQueue.append(playable)
            }
        }

        if startIdx == nil {
            if let single = makeQueuePlaybackTrack(for: track, allowOnlineVirtual: allowVirtual) {
                fullQueue.insert(single, at: 0)
                startIdx = 0
            }
        }

        guard !fullQueue.isEmpty, let resolvedStart = startIdx else {
            diagnosticsStore.record(.mediaUnavailable)
            showNotice(PrismL10n.tr("暂时未能播放此曲目", "Couldn't play this track"))
            return
        }

        stopRadioIfActive()
        playbackEngine.playQueue(fullQueue, startIndex: resolvedStart, autoPlay: true)
    }

    public func playAll(_ tracks: [CatalogTrack]) {
        guard let first = tracks.first else { return }
        playTrack(first, inContext: tracks)
    }

    private func findMatchingLocalTrack(for remote: CatalogTrack) -> CatalogTrack? {
        let titleKey = remote.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artistKey = remote.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot.tracks.first { local in
            local.isLocal
                && Self.isDirectlyPlayableURI(local.playbackUri)
                && local.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == titleKey
                && (artistKey.isEmpty || local.artist.lowercased().contains(artistKey))
        }
    }

    public func togglePlayPause() {
        playbackEngine.togglePlayPause()
    }

    public func nextTrack() {
        guard !radioState.active else { return }
        pendingTransitionDirection = .forward
        playbackEngine.next()
    }

    public func previousTrack() {
        guard !radioState.active else { return }
        if playbackEngine.progress.positionMs <= 3_000 && playbackState.canSkipPrevious {
            pendingTransitionDirection = .backward
        } else {
            pendingTransitionDirection = nil
        }
        playbackEngine.previous()
    }

    public func playQueueIndex(_ index: Int) {
        guard !playbackState.isAppleMusicCompanion else { return }
        if index > playbackState.currentIndex {
            pendingTransitionDirection = .forward
        } else if index < playbackState.currentIndex {
            pendingTransitionDirection = .backward
        } else {
            pendingTransitionDirection = .neutral
        }
        playbackEngine.playQueueIndex(index)
    }

    public func seek(to ms: Int64) {
        guard !radioState.active else { return }
        playbackEngine.seek(to: ms)
    }

    public func cyclePlaybackMode() {
        guard !radioState.active, !playbackState.isAppleMusicCompanion else { return }
        playbackEngine.cyclePlaybackMode()
    }

    public func playNext(_ track: CatalogTrack) {
        guard let playable = makeQueuePlaybackTrack(for: track, allowOnlineVirtual: settings.onlineMaterialsEnabled) else {
            showNotice(PrismL10n.tr("请先在设置中开启在线资料", "Enable online materials in Settings first"))
            return
        }
        if radioState.active {
            appendAfterRadioStation([playable])
        } else {
            playbackEngine.playNext(playable)
        }
        if !track.isLocal {
            prefetchOnlineTracks([track])
        }
        showNotice(
            radioState.active
                ? PrismL10n.tr("已排入电台结束后播放", "Queued after radio ends")
                : PrismL10n.tr("已设为下一首播放", "Set to play next")
        )
    }

    public func addToQueue(_ track: CatalogTrack) {
        guard let playable = makeQueuePlaybackTrack(for: track, allowOnlineVirtual: settings.onlineMaterialsEnabled) else {
            showNotice(PrismL10n.tr("请先在设置中开启在线资料", "Enable online materials in Settings first"))
            return
        }
        if radioState.active {
            appendAfterRadioStation([playable])
        } else {
            playbackEngine.addToQueue(playable)
        }
        if !track.isLocal {
            prefetchOnlineTracks([track])
        }
        showNotice(
            radioState.active
                ? PrismL10n.tr("已排入电台结束后播放", "Queued after radio ends")
                : PrismL10n.tr("已添加到播放队列", "Added to queue")
        )
    }

    public func retryCurrentPlayback() {
        guard let current = playbackState.currentTrack else { return }
        if !current.isLocal {
            (playbackResolver as? OnlinePlaybackResolver)?.invalidateCache(for: current.uri)
        }
        playbackEngine.retryCurrentTrack()
    }

    // MARK: - Favorites & Playlists

    public func toggleFavorite(_ track: CatalogTrack) {
        let nowFav = collectionsStore.toggleFavorite(track: track)
        favoriteIdsVersion += 1
        if track.isLocal {
            Task {
                let updated = await catalogRepository.toggleFavorite(trackId: track.id)
                snapshot = applyOverrides(to: updated)
            }
        }
        syncCollectionsState()
        showNotice(nowFav ? PrismL10n.tr("已添加到我最爱的", "Added to Favorites") : PrismL10n.tr("已取消收藏", "Removed from Favorites"))
    }

    public func createPlaylist(name: String) {
        guard collectionsStore.createPlaylist(name: name) != nil else { return }
        syncCollectionsState()
        showNotice(PrismL10n.tr("已创建歌单", "Playlist created"))
    }

    public func renamePlaylist(id: String, name: String) {
        guard collectionsStore.renamePlaylist(id: id, name: name) else { return }
        syncCollectionsState()
    }

    public func deletePlaylist(id: String) {
        guard collectionsStore.deletePlaylist(id: id) else { return }
        syncCollectionsState()
        showNotice(PrismL10n.tr("已删除歌单", "Playlist deleted"))
    }

    public func addTrack(_ track: CatalogTrack, toPlaylist playlistId: String) {
        guard collectionsStore.append(track: track, to: playlistId) else { return }
        syncCollectionsState()
        showNotice(PrismL10n.tr("已添加到歌单", "Added to playlist"))
    }

    public func removeTrack(entryId: String, fromPlaylist playlistId: String) {
        guard collectionsStore.removeEntry(entryId: entryId, from: playlistId) else { return }
        syncCollectionsState()
    }

    public func movePlaylistTrack(in playlistId: String, from: Int, to: Int) {
        guard collectionsStore.moveEntry(in: playlistId, from: from, to: to) else { return }
        syncCollectionsState()
    }

    public func setPlaylistCollage(playlistId: String, entryIds: [String]?) {
        guard collectionsStore.setCollage(for: playlistId, entryIds: entryIds) else { return }
        syncCollectionsState()
    }

    public func setPlaylistCustomCover(playlistId: String, coverUri: String?) {
        guard collectionsStore.setCustomCover(for: playlistId, coverUri: coverUri) else { return }
        artworkRevision += 1
        syncCollectionsState()
    }

    public func resolvedEntries(for playlist: SavedPlaylist) -> [ResolvedPlaylistEntry] {
        if let cached = cachedPlaylistEntries[playlist.id] {
            return cached
        }
        return collectionsStore.resolveEntries(for: playlist, local: snapshot.tracks, online: cachedOnlineTracksPool)
    }

    public func collageArtwork(for playlist: SavedPlaylist) -> [String?] {
        if let cached = cachedPlaylistCollages[playlist.id] {
            return cached
        }
        return collectionsStore.resolveCollageArtwork(for: playlist, local: snapshot.tracks, online: cachedOnlineTracksPool)
    }

    private func syncCollectionsState() {
        playlists = collectionsStore.playlists
        recentTracks = collectionsStore.recentTracks
        rebuildCachedCollections()
    }

    // MARK: - Home Discovery & Online Search

    public func refreshHome(explicitRetry: Bool) async {
        guard settings.onlineMaterialsEnabled else {
            homeLoading = false
            homeMessage = PrismL10n.tr("在线资料已关闭，可前往设置开启。", "Online materials are turned off in Settings.")
            return
        }
        homeLoading = true
        homeMessage = nil
        let lang = PrismL10n.resolvedLanguage.feedLanguageTag
        let result = await homeService.loadHomeFeed(language: lang, explicitlyRetried: explicitRetry)
        homeLoading = false

        switch result {
        case .loaded(let feed, let fromCache, let issue):
            applyHomeFeed(feed)
            if fromCache && issue != nil {
                homeMessage = PrismL10n.tr("网络较慢，正在显示缓存内容", "Weak network — showing cached discovery")
            }
            diagnosticsStore.record(fromCache ? .homeCached : .homeLoaded)
            if !feed.albums.isEmpty {
                let edition = await homeService.loadDailyAlbum(candidates: feed.albums, online: true)
                dailyAlbum = edition
                if let edition {
                    warmDailyAlbumCover(edition)
                }
            }
        case .offline:
            diagnosticsStore.record(.homeOffline)
            homeMessage = PrismL10n.tr("网络未连接，仍可播放本地曲库。", "Offline — your local library is still available.")
        case .unavailable(let issue):
            switch issue {
            case .timeout: diagnosticsStore.record(.homeTimeout)
            case .http: diagnosticsStore.record(.homeHttp)
            case .tls: diagnosticsStore.record(.homeTls)
            case .network: diagnosticsStore.record(.homeNetwork)
            case .format: diagnosticsStore.record(.homeFormat)
            case .schema: diagnosticsStore.record(.homeSchema)
            case .size: diagnosticsStore.record(.homeSize)
            }
            homeMessage = PrismL10n.tr("暂时未能加载在线发现，请稍后重试。", "Couldn't load online feed. Please retry.")
        }
    }

    public func refreshRecommendations() {
        guard let feed = homeFeed else {
            Task { await refreshHome(explicitRetry: true) }
            return
        }
        rebuildRecommendations(from: feed, shuffle: true, warmCovers: true)
    }

    private func rebuildRecommendations(from feed: PublicHomeFeed, shuffle: Bool = false, warmCovers: Bool = false) {
        var rollingPrevious = Set<String>()
        if shuffle {
            recommendationBatch &+= 1
            let currentIds = recommendations.map(\.id)
            if !currentIds.isEmpty {
                recentRecommendationBatches.append(currentIds)
                if recentRecommendationBatches.count > 3 {
                    recentRecommendationBatches.removeFirst(recentRecommendationBatches.count - 3)
                }
            }
            rollingPrevious = Set(recentRecommendationBatches.flatMap { $0 })
        }
        let mixed = mixHomeRecommendations(
            feed: feed,
            library: snapshot,
            history: recentTracks,
            online: settings.onlineMaterialsEnabled,
            batch: recommendationBatch,
            previous: shuffle ? rollingPrevious : [],
            limit: 7
        )
        if !mixed.tracks.isEmpty {
            // If the candidate pool is small enough that every returned track was in the 3-batch window,
            // clear the window so the next tap remembers only the newly displayed batch and rotates cleanly.
            if shuffle && !rollingPrevious.isEmpty && mixed.tracks.allSatisfy({ rollingPrevious.contains($0.id) }) {
                recentRecommendationBatches = []
            }
            recommendations = mixed.tracks
            recommendationsFromLibrary = mixed.fromLibrary
        } else {
            recommendationsFromLibrary = false
            var seen = Set<String>()
            var fallback: [CatalogTrack] = []
            for track in (feed.trending?.tracks ?? []) + (feed.channels + feed.explore).flatMap({ $0.tracks.prefix(4) }) {
                if seen.insert(track.id).inserted {
                    fallback.append(track)
                }
            }
            if shuffle { fallback.shuffle() }
            recommendations = Array(fallback.prefix(7))
        }
        if warmCovers {
            warmRecommendationCovers()
        }
    }

    private func applyHomeFeed(_ feed: PublicHomeFeed) {
        homeFeed = feed
        let lang = PrismL10n.resolvedLanguage.feedLanguageTag
        let rails = feed.distinctRails(language: lang)
        homeChannels = rails.channels
        homeExplore = rails.explore
        rebuildRecommendations(from: feed, shuffle: false, warmCovers: false)
        // Pre-warm exact China-fast / local lead URIs from `uiState.homeSectionCandidates` (plus Trends & Daily Album)
        // off Main Thread so Home cards & LazyHStack swipes hit O(1) NSCache with zero purple flash!
        var cachedCoverUris: [String] = []
        if let lead = feed.trending?.tracks.prefix(4) {
            cachedCoverUris.append(contentsOf: lead.compactMap { resolvedOnlineCover(for: $0) })
        }
        if let daily = dailyAlbum {
            if let explicit = daily.album.coverUri, !explicit.isEmpty {
                cachedCoverUris.append(explicit)
            }
            cachedCoverUris.append(contentsOf: daily.tracks.prefix(2).compactMap { resolvedOnlineCover(for: $0) })
        }
        for candidates in uiState.homeSectionCandidates.values {
            if let first = candidates.first, !first.isEmpty {
                cachedCoverUris.append(first)
            }
        }
        if !cachedCoverUris.isEmpty {
            let urisToPreload = cachedCoverUris
            Task.detached(priority: .userInitiated) {
                PrismArtworkLoader.shared.preloadLocalFilesIntoMemory(uris: urisToPreload, targetPixelSize: 640, revision: 0)
            }
        }
        if let trendingTracks = feed.trending?.tracks {
            prefetchOnlineTracks(Array(trendingTracks.prefix(4)))
        }
        if !recommendations.isEmpty {
            prefetchOnlineTracks(Array(recommendations.prefix(3)))
        }
        warmHomeCovers(for: feed, channels: rails.channels, explore: rails.explore, dailyAlbum: dailyAlbum)
    }

    private func warmRecommendationCovers() {
        guard settings.onlineMaterialsEnabled else { return }
        for track in recommendations.prefix(7) {
            if !prismIsChinaFastArtworkURL(resolvedOnlineCover(for: track)) {
                requestOnlineCoverFallback(for: track)
            }
        }
    }

    /// Warms Daily Album cover independently WITHOUT cancelling `homeCoverWarmTask` for Channels/Genres.
    private func warmDailyAlbumCover(_ edition: DailyAlbumEdition) {
        guard settings.onlineMaterialsEnabled else { return }
        let candidates = ([edition.album.coverUri].compactMap { $0 })
            + edition.tracks.prefix(6).compactMap { resolvedOnlineCover(for: $0) }
        if let fastUrl = candidates.first(where: { prismIsChinaFastArtworkURL($0) }) {
            dailyAlbumWarmTask?.cancel()
            dailyAlbumWarmTask = Task {
                _ = await PrismArtworkLoader.shared.loadImage(
                    uri: fastUrl,
                    targetPixelSize: 640,
                    revision: 0,
                    onlineAllowed: true,
                    timeoutSeconds: 2.2
                )
            }
            return
        }
        requestSectionCoverFallback(for: edition.tracks)
    }

    /// Proactively warms China-fast covers for Trends, Daily Album, ALL Channels, ALL Explore Genres,
    /// and Recommendations in bounded background concurrency so Home cards populate with zero swiping.
    private func warmHomeCovers(
        for feed: PublicHomeFeed,
        channels: [PublicHomeSection],
        explore: [PublicHomeSection],
        dailyAlbum: DailyAlbumEdition?
    ) {
        guard settings.onlineMaterialsEnabled else { return }

        var needsFallback: [(key: String, tracks: [CatalogTrack])] = []
        var seenFallbackKeys = Set<String>()
        var fastRemoteToPreload: [String] = []
        var seenPreloadUrls = Set<String>()

        func inspectSection(_ tracks: [CatalogTrack], explicitCover: String? = nil) {
            let candidates = ([explicitCover].compactMap { $0 }) + tracks.prefix(6).compactMap { resolvedOnlineCover(for: $0) }
            if let fastUrl = candidates.first(where: { prismIsChinaFastArtworkURL($0) }) {
                if seenPreloadUrls.insert(fastUrl).inserted {
                    fastRemoteToPreload.append(fastUrl)
                }
                return
            }
            let group = Array(tracks.filter { !$0.isLocal }.prefix(3))
            guard !group.isEmpty else { return }
            if group.contains(where: { resolvedOnlineCovers[$0.id] != nil }) { return }
            let key = "section:\(group.map(\.id).joined(separator: "|"))"
            guard !coverFallbackInFlight.contains(key), seenFallbackKeys.insert(key).inserted else { return }
            needsFallback.append((key: key, tracks: group))
        }

        if let trending = feed.trending {
            inspectSection(trending.tracks)
        }
        if let dailyAlbum {
            inspectSection(dailyAlbum.tracks, explicitCover: dailyAlbum.album.coverUri)
        }
        for section in channels {
            inspectSection(section.tracks)
        }
        for section in explore {
            inspectSection(section.tracks)
        }
        for track in recommendations.prefix(7) where !track.isLocal {
            let current = resolvedOnlineCover(for: track)
            if prismIsChinaFastArtworkURL(current), let url = current {
                if seenPreloadUrls.insert(url).inserted {
                    fastRemoteToPreload.append(url)
                }
            } else if resolvedOnlineCovers[track.id] == nil,
                      !coverFallbackInFlight.contains(track.id),
                      seenFallbackKeys.insert(track.id).inserted {
                needsFallback.append((key: track.id, tracks: [track]))
            }
        }

        guard !needsFallback.isEmpty || !fastRemoteToPreload.isEmpty else { return }

        for item in needsFallback {
            coverFallbackInFlight.insert(item.key)
        }
        let reservedKeys = needsFallback.map(\.key)

        homeCoverWarmTask?.cancel()
        homeCoverWarmTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for key in reservedKeys {
                        self.coverFallbackInFlight.remove(key)
                    }
                }
            }

            // 1. Pre-decode already-China-fast remote/local covers into NSCache (max 4 concurrent).
            if !fastRemoteToPreload.isEmpty {
                await withTaskGroup(of: Void.self) { group in
                    var idx = 0
                    let limit = min(4, fastRemoteToPreload.count)
                    for _ in 0..<limit {
                        let uri = fastRemoteToPreload[idx]
                        idx += 1
                        group.addTask {
                            _ = await PrismArtworkLoader.shared.loadImage(
                                uri: uri,
                                targetPixelSize: 640,
                                revision: 0,
                                onlineAllowed: true,
                                timeoutSeconds: 2.2
                            )
                        }
                    }
                    while await group.next() != nil {
                        if Task.isCancelled { group.cancelAll(); return }
                        if idx < fastRemoteToPreload.count {
                            let uri = fastRemoteToPreload[idx]
                            idx += 1
                            group.addTask {
                                _ = await PrismArtworkLoader.shared.loadImage(
                                    uri: uri,
                                    targetPixelSize: 640,
                                    revision: 0,
                                    onlineAllowed: true,
                                    timeoutSeconds: 2.2
                                )
                            }
                        }
                    }
                }
            }

            guard !Task.isCancelled, !needsFallback.isEmpty else { return }

            await withTaskGroup(of: (String, String)?.self) { group in
                var idx = 0
                let concurrency = min(4, needsFallback.count)
                for _ in 0..<concurrency {
                    let candidates = needsFallback[idx].tracks
                    idx += 1
                    group.addTask {
                        await Self.resolveFirstMatchingCover(candidates)
                    }
                }

                for await match in group {
                    if Task.isCancelled { group.cancelAll(); return }
                    if let (trackId, resolved) = match {
                        self?.enqueueResolvedOnlineCoverBatch(resolved, for: trackId)
                    }
                    if idx < needsFallback.count {
                        let candidates = needsFallback[idx].tracks
                        idx += 1
                        group.addTask {
                            await Self.resolveFirstMatchingCover(candidates)
                        }
                    }
                }
            }
            self?.flushPendingOnlineCoverBatch()
        }
    }

    private func enqueueResolvedOnlineCoverBatch(_ resolved: String, for trackId: String) {
        guard !resolved.isEmpty else { return }
        if playbackState.currentTrack?.id == trackId {
            recordResolvedOnlineCover(resolved, for: trackId)
            return
        }
        pendingCoverBatch[trackId] = resolved
        if coverBatchFlushTask == nil {
            coverBatchFlushTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self else { return }
                self.flushPendingOnlineCoverBatch()
            }
        }
    }

    private func flushPendingOnlineCoverBatch() {
        coverBatchFlushTask?.cancel()
        coverBatchFlushTask = nil
        guard !pendingCoverBatch.isEmpty else { return }
        let batch = pendingCoverBatch
        pendingCoverBatch.removeAll(keepingCapacity: true)
        var next = resolvedOnlineCovers
        var changed = false
        var currentTrackUpdated = false
        let currentId = playbackState.currentTrack?.id
        for (trackId, uri) in batch {
            if next[trackId] != uri {
                next[trackId] = uri
                changed = true
                if trackId == currentId { currentTrackUpdated = true }
            }
        }
        if changed {
            resolvedOnlineCovers = next
        }
        if currentTrackUpdated {
            refreshFullPlayArtwork(for: playbackState.currentTrack)
        }
    }

    private nonisolated static func resolveFirstMatchingCover(_ candidates: [CatalogTrack]) async -> (String, String)? {
        for track in candidates {
            if Task.isCancelled { return nil }
            if let resolved = await TitleMetadataRepository.shared.resolveOnlineCoverFallback(for: track),
               !resolved.isEmpty {
                _ = await PrismArtworkLoader.shared.loadImage(
                    uri: resolved,
                    targetPixelSize: 640,
                    revision: 0,
                    onlineAllowed: true,
                    timeoutSeconds: 2.2
                )
                return (track.id, resolved)
            }
        }
        return nil
    }

    public func searchOnline(query: String) async {
        onlineSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, settings.onlineMaterialsEnabled else {
            onlineSearchResults = []
            isSearchingOnline = false
            return
        }
        isSearchingOnline = true
        onlineSearchResults = []

        if let repo = searchService as? PublicSearchRepository {
            let task = Task { [weak self] in
                guard let self else { return }
                var didPrefetch = false
                for await batch in repo.searchStreaming(query: trimmed, debounceMs: 0) {
                    if Task.isCancelled { break }
                    self.onlineSearchResults = batch
                    if !batch.isEmpty {
                        self.isSearchingOnline = false
                        if !didPrefetch {
                            didPrefetch = true
                            self.prefetchOnlineTracks(Array(batch.prefix(4)))
                        }
                    }
                }
                if !Task.isCancelled {
                    self.isSearchingOnline = false
                }
            }
            onlineSearchTask = task
            await task.value
        } else {
            defer { isSearchingOnline = false }
            let results = await searchService.searchTracks(query: trimmed)
            onlineSearchResults = results
            if !results.isEmpty {
                prefetchOnlineTracks(Array(results.prefix(4)))
            }
        }
    }

    // MARK: - Online Cover Fallback & Silent Prefetch

    public func resolvedOnlineCover(for track: CatalogTrack) -> String? {
        if let fallback = resolvedOnlineCovers[track.id], !fallback.isEmpty {
            return fallback
        }
        return track.artworkUri
    }

    public func resolvedArtworkURI(for track: PlaybackTrack?) -> String? {
        guard let track else { return nil }
        if let fallback = resolvedOnlineCovers[track.id], !fallback.isEmpty {
            return fallback
        }
        return track.artworkUri
    }

    private func recordResolvedOnlineCover(_ resolved: String, for trackId: String) {
        guard !resolved.isEmpty else { return }
        if resolvedOnlineCovers[trackId] != resolved {
            resolvedOnlineCovers[trackId] = resolved
        }
        if playbackState.currentTrack?.id == trackId {
            refreshFullPlayArtwork(for: playbackState.currentTrack)
        }
        if let activeProgram = radioActiveProgram,
           "hits:\(activeProgram.id)" == trackId,
           radioState.artworkUri != resolved {
            var next = radioState
            next.artworkUri = resolved
            radioState = next
        }
    }

    public func requestOnlineCoverFallback(for track: CatalogTrack) {
        guard settings.onlineMaterialsEnabled, !track.isLocal else { return }
        guard resolvedOnlineCovers[track.id] == nil else { return }
        guard coverFallbackInFlight.insert(track.id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { self.coverFallbackInFlight.remove(track.id) }
            if let resolved = await TitleMetadataRepository.shared.resolveOnlineCoverFallback(for: track),
               !resolved.isEmpty {
                _ = await PrismArtworkLoader.shared.loadImage(
                    uri: resolved,
                    targetPixelSize: 640,
                    revision: 0,
                    onlineAllowed: true,
                    timeoutSeconds: 2.2
                )
                self.recordResolvedOnlineCover(resolved, for: track.id)
            }
        }
    }

    public func requestSectionCoverFallback(for tracks: [CatalogTrack]) {
        guard settings.onlineMaterialsEnabled else { return }
        let candidates = Array(tracks.filter { !$0.isLocal }.prefix(3))
        guard !candidates.isEmpty else { return }
        // If any of the first 3 tracks already resolved to a usable cover, nothing left to do.
        if candidates.contains(where: { resolvedOnlineCovers[$0.id] != nil }) { return }
        let sectionKey = "section:\(candidates.map(\.id).joined(separator: "|"))"
        guard coverFallbackInFlight.insert(sectionKey).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { self.coverFallbackInFlight.remove(sectionKey) }
            for track in candidates {
                if Task.isCancelled { return }
                if self.resolvedOnlineCovers[track.id] != nil { return }
                if let resolved = await TitleMetadataRepository.shared.resolveOnlineCoverFallback(for: track),
                   !resolved.isEmpty {
                    _ = await PrismArtworkLoader.shared.loadImage(
                        uri: resolved,
                        targetPixelSize: 640,
                        revision: 0,
                        onlineAllowed: true,
                        timeoutSeconds: 2.2
                    )
                    self.recordResolvedOnlineCover(resolved, for: track.id)
                    return
                }
            }
        }
    }

    public func prefetchOnlineTracks(_ tracks: [CatalogTrack]) {
        guard settings.onlineMaterialsEnabled else { return }
        let onlineOnly = tracks.filter { !$0.isLocal }
        guard !onlineOnly.isEmpty else { return }
        let quality = settings.onlineQuality
        Task { [playbackResolver] in
            await playbackResolver.prefetch(tracks: Array(onlineOnly.prefix(4)), quality: quality)
        }
    }

    public func preloadCachedArtistPortraitsSync() {
        let names = artistGroups.map(\.name)
        let rev = portraitRevision
        guard !names.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            let preloaded = ArtistPortraitRepository.shared.preloadCachedPortraits(for: names)
            guard !preloaded.isEmpty else { return }
            var mapped: [String: String] = [:]
            var uris: [String] = []
            uris.reserveCapacity(preloaded.count)
            for (artistName, url) in preloaded {
                let uriString = url.absoluteString
                let key = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                mapped[key] = uriString
                uris.append(uriString)
            }
            PrismArtworkLoader.shared.preloadLocalFilesIntoMemory(
                uris: uris,
                targetPixelSize: 280,
                revision: rev
            )
            let resolvedMapped = mapped
            await MainActor.run { [weak self] in
                self?.applyArtistPortraitsBatch(resolvedMapped)
            }
        }
    }

    private func applyArtistPortraitPatch(key: String, uri: String?) {
        guard artistPortraits[key] != uri else { return }
        if let uri {
            artistPortraits[key] = uri
        } else {
            artistPortraits.removeValue(forKey: key)
        }
        if let idx = artistGroups.firstIndex(where: { $0.id == key }),
           artistGroups[idx].portraitUri != uri {
            var updated = artistGroups
            updated[idx].portraitUri = uri
            artistGroups = updated
        }
    }

    private func applyArtistPortraitsBatch(_ batch: [String: String]) {
        guard !batch.isEmpty else { return }
        var nextMap = artistPortraits
        var changedKeys = Set<String>()
        for (key, uri) in batch {
            if nextMap[key] != uri {
                nextMap[key] = uri
                changedKeys.insert(key)
            }
        }
        guard !changedKeys.isEmpty else { return }
        artistPortraits = nextMap
        var updatedGroups = artistGroups
        var groupsChanged = false
        for idx in updatedGroups.indices {
            let key = updatedGroups[idx].id
            if changedKeys.contains(key), let uri = nextMap[key], updatedGroups[idx].portraitUri != uri {
                updatedGroups[idx].portraitUri = uri
                groupsChanged = true
            }
        }
        if groupsChanged {
            artistGroups = updatedGroups
        }
    }

    // MARK: - Persistent 5-Worker Priority Metadata Enrichment Queue (Never Cancels on Scroll!)

    private func syncEnrichmentQueueCatalog(autoStart: Bool) {
        enrichmentQueue.updateCatalog(
            tracks: snapshot.tracks.filter(\.isLocal),
            currentId: playbackState.currentTrack?.id,
            visibleIds: visibleLibraryIds,
            autoStart: autoStart
        )
    }

    public func enrichVisibleTracks(ids: [String]) {
        guard settings.onlineMaterialsEnabled, settings.autoEnrichmentEnabled, !ids.isEmpty else { return }
        // Prioritize newly visible tracks WITHOUT cancelling in-flight enrichment workers!
        var merged = ids
        for existing in visibleLibraryIds where !merged.contains(existing) {
            merged.append(existing)
            if merged.count >= 40 { break }
        }
        visibleLibraryIds = merged
        enrichmentQueue.prioritize(currentId: playbackState.currentTrack?.id, visibleIds: visibleLibraryIds)
        enrichmentQueue.start()
    }

    public func retryAllMissingArtwork() {
        guard settings.onlineMaterialsEnabled else {
            showNotice(PrismL10n.tr("请先在设置中开启“在线资料”开关", "Enable Online Materials in Settings first"))
            return
        }
        let missing = snapshot.tracks.filter {
            $0.isLocal && (
                !TitleMetadataRepository.hasUsableCover($0.artworkUri)
                    || $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || $0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        }
        if missing.isEmpty {
            showNotice(PrismL10n.tr("所有本地曲目均已有完整封面与资料", "All local tracks already have complete artwork & tags"))
        } else {
            syncEnrichmentQueueCatalog(autoStart: false)
            enrichmentQueue.retryMissingTracks(
                missing,
                currentId: playbackState.currentTrack?.id,
                visibleIds: visibleLibraryIds
            )
            showNotice(PrismL10n.tr("正在并行匹配 \(missing.count) 首歌曲封面与资料", "Enriching \(missing.count) tracks in parallel"))
        }
    }

    public func saveManualMetadata(trackId: String, title: String?, artist: String?, album: String?) {
        overridesStore.setManualMetadata(trackId: trackId, title: title, artist: artist, album: album)
        applyOverrideToState(trackId: trackId, retriggerLyricsIfCurrent: true)
        showNotice(PrismL10n.tr("已保存曲目信息", "Track metadata saved"))
    }

    public func saveManualCover(
        trackId: String,
        coverUri: String?,
        backfillArtist: String? = nil,
        backfillAlbum: String? = nil
    ) {
        overridesStore.setManualCover(trackId: trackId, coverUri: coverUri)
        if let existing = snapshot.tracks.first(where: { $0.id == trackId }) {
            let needsArtist = existing.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let needsAlbum = existing.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let newArtist = needsArtist ? backfillArtist?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            let newAlbum = needsAlbum ? backfillAlbum?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            if (newArtist?.isEmpty == false) || (newAlbum?.isEmpty == false) {
                overridesStore.setManualMetadata(
                    trackId: trackId,
                    title: nil,
                    artist: newArtist?.isEmpty == false ? newArtist : nil,
                    album: newAlbum?.isEmpty == false ? newAlbum : nil
                )
            }
        }
        PrismArtworkLoader.shared.clearMemoryCache()
        artworkRevision += 1
        applyOverrideToState(trackId: trackId, retriggerLyricsIfCurrent: true)
        showNotice(PrismL10n.tr("已更换封面", "Cover artwork updated"))
    }

    private func applyOverrides(to raw: CatalogSnapshot) -> CatalogSnapshot {
        latestLocalSnapshot = raw
        var updated = raw
        var merged: [CatalogTrack] = raw.tracks.map { overridesStore.apply(to: $0) }
        var seenIds = Set(merged.map(\.id))
        let savedOnline = collectionsStore.savedOnlineTracks
        if uiState.savedOnlineTrackCount != savedOnline.count {
            uiState.savedOnlineTrackCount = savedOnline.count
        }
        for onlineTrack in savedOnline where seenIds.insert(onlineTrack.id).inserted {
            var applied = overridesStore.apply(to: onlineTrack)
            applied.isLocal = false
            if let rescued = resolvedOnlineCovers[applied.id], !rescued.isEmpty {
                applied.artworkUri = rescued
            }
            merged.append(applied)
        }
        updated.tracks = merged
        return updated
    }

    private func enqueueEnrichmentPatch(trackId: String, patch: TrackMetadataPatch) {
        if let existing = pendingEnrichmentPatches[trackId] {
            pendingEnrichmentPatches[trackId] = TrackMetadataPatch(
                title: patch.title ?? existing.title,
                artist: patch.artist ?? existing.artist,
                album: patch.album ?? existing.album,
                coverUri: patch.coverUri ?? existing.coverUri
            )
        } else {
            pendingEnrichmentPatches[trackId] = patch
        }
        // Apply immediately if this is the actively playing track so FullPlay responds without delay.
        if playbackState.currentTrack?.id == trackId {
            flushPendingEnrichmentPatches()
            return
        }
        if enrichmentFlushTask == nil {
            enrichmentFlushTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self else { return }
                self.flushPendingEnrichmentPatches()
            }
        }
    }

    private func flushPendingEnrichmentPatches() {
        enrichmentFlushTask?.cancel()
        enrichmentFlushTask = nil
        guard !pendingEnrichmentPatches.isEmpty else { return }
        let batch = pendingEnrichmentPatches
        pendingEnrichmentPatches.removeAll(keepingCapacity: true)

        var updatedTracks = snapshot.tracks
        var anyTrackChanged = false
        var needsDerivedGroupRebuild = false
        let currentTrackId = playbackState.currentTrack?.id
        var updatedCurrentTrack: CatalogTrack?

        var indexById: [String: Int] = [:]
        indexById.reserveCapacity(updatedTracks.count)
        for (i, t) in updatedTracks.enumerated() {
            indexById[t.id] = i
        }

        for (trackId, _) in batch {
            guard let idx = indexById[trackId] else { continue }
            let old = updatedTracks[idx]
            let applied = overridesStore.apply(to: old)
            if applied != old {
                if applied.artist != old.artist || applied.album != old.album {
                    needsDerivedGroupRebuild = true
                }
                updatedTracks[idx] = applied
                anyTrackChanged = true
                if trackId == currentTrackId {
                    updatedCurrentTrack = applied
                }
            }
        }

        if anyTrackChanged {
            suppressDerivedRebuildOnNextSnapshot = !needsDerivedGroupRebuild
            var nextSnapshot = snapshot
            nextSnapshot.tracks = updatedTracks
            snapshot = nextSnapshot
            suppressDerivedRebuildOnNextSnapshot = false
        }

        if let current = updatedCurrentTrack,
           let updatedPlayback = PlaybackTrack(catalogTrack: current) {
            playbackEngine.updateTrackMetadata(updatedPlayback)
            refreshFullPlayArtwork(for: updatedPlayback)
            Task { [weak self] in
                await LyricCoordinator.shared.invalidateNegativeCaches()
                self?.loadLyricsForCurrentTrack(forceOnline: true)
            }
        }
    }

    private func applyOverrideToState(trackId: String, retriggerLyricsIfCurrent: Bool) {
        if let idx = snapshot.tracks.firstIndex(where: { $0.id == trackId }) {
            let old = snapshot.tracks[idx]
            let updated = overridesStore.apply(to: old)
            let groupKeysChanged = (updated.artist != old.artist || updated.album != old.album)
            suppressDerivedRebuildOnNextSnapshot = !groupKeysChanged
            snapshot.tracks[idx] = updated
            suppressDerivedRebuildOnNextSnapshot = false
            if playbackState.currentTrack?.id == trackId,
               let updatedPlayback = PlaybackTrack(catalogTrack: updated) {
                playbackEngine.updateTrackMetadata(updatedPlayback)
                refreshFullPlayArtwork(for: updatedPlayback)
                if retriggerLyricsIfCurrent {
                    Task { [weak self] in
                        await LyricCoordinator.shared.invalidateNegativeCaches()
                        self?.loadLyricsForCurrentTrack(forceOnline: true)
                    }
                }
            }
        }
    }

    // MARK: - Artist Portraits

    private func enqueueArtistPortraitPatch(key: String, uri: String) {
        guard !uri.isEmpty, artistPortraits[key] != uri else { return }
        pendingPortraitBatch[key] = uri
        guard portraitBatchFlushTask == nil else { return }
        portraitBatchFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            self.portraitBatchFlushTask = nil
            let batch = self.pendingPortraitBatch
            self.pendingPortraitBatch.removeAll(keepingCapacity: true)
            if !batch.isEmpty {
                self.applyArtistPortraitsBatch(batch)
            }
        }
    }

    public func ensureArtistPortrait(artistName: String) {
        let key = Self.artistKey(artistName)
        guard artistPortraits[key] == nil, portraitTasks[key] == nil else { return }
        portraitTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { self.portraitTasks[key] = nil }
            if let cached = await self.portraitService.cachedPortraitURL(for: artistName) {
                self.enqueueArtistPortraitPatch(key: key, uri: cached)
                return
            }
            guard self.settings.onlineMaterialsEnabled else { return }
            if let fetched = await self.portraitService.fetchPortrait(for: artistName, forceRefresh: false) {
                self.enqueueArtistPortraitPatch(key: key, uri: fetched)
            }
        }
    }

    public func refreshVisibleArtistPortraits(_ artistNames: [String]) async {
        guard !artistNames.isEmpty else { return }
        isRefreshingPortraits = true
        defer { isRefreshingPortraits = false }

        let refreshed = await portraitService.resetBackoffAndRefresh(artists: artistNames)
        var mapped: [String: String] = [:]
        mapped.reserveCapacity(refreshed.count)
        for (artist, uri) in refreshed {
            mapped[Self.artistKey(artist)] = uri
        }
        applyArtistPortraitsBatch(mapped)
        PrismArtworkLoader.shared.clearMemoryCache()
        portraitRevision += 1
        showNotice(PrismL10n.tr("已刷新艺人头像", "Refreshed artist portraits"))
    }

    public func saveManualArtistPortrait(candidate: ArtistPortraitCandidate, for artistName: String) async {
        let key = Self.artistKey(artistName)
        do {
            let storedURI = try await ArtistPortraitRepository.shared.replaceFromCandidate(candidate, for: artistName)
            applyArtistPortraitPatch(key: key, uri: storedURI)
            PrismArtworkLoader.shared.clearMemoryCache()
            portraitRevision += 1
            showNotice(PrismL10n.tr("已保存艺人头像", "Artist portrait saved"))
        } catch {
            showNotice(PrismL10n.tr("保存头像失败，请重试", "Couldn't save portrait. Please try again."))
        }
    }

    public func saveManualArtistPortrait(photoData: Data, for artistName: String) {
        let key = Self.artistKey(artistName)
        Task.detached(priority: .userInitiated) { [weak self] in
            let savedURI: String?
            do {
                savedURI = try ArtistPortraitRepository.shared.replaceFromPhotoData(photoData, for: artistName)
            } catch {
                savedURI = nil
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let storedURI = savedURI {
                    self.applyArtistPortraitPatch(key: key, uri: storedURI)
                    PrismArtworkLoader.shared.clearMemoryCache()
                    self.portraitRevision += 1
                    self.showNotice(PrismL10n.tr("已保存艺人头像", "Artist portrait saved"))
                } else {
                    self.showNotice(PrismL10n.tr("保存头像失败，请重试", "Couldn't save portrait. Please try again."))
                }
            }
        }
    }

    public func restoreAutomaticArtistPortrait(for artistName: String) {
        let key = Self.artistKey(artistName)
        ArtistPortraitRepository.shared.discardManual(for: artistName)
        applyArtistPortraitPatch(key: key, uri: nil)
        PrismArtworkLoader.shared.clearMemoryCache()
        portraitRevision += 1
        ensureArtistPortrait(artistName: artistName)
        showNotice(PrismL10n.tr("已恢复自动头像", "Restored automatic portrait"))
    }

    // MARK: - Full Play Artwork & Flow Mesh

    private func refreshFullPlayArtwork(for track: PlaybackTrack?) {
        guard let track else {
            fullPlayArtTask?.cancel()
            fullPlayArtworkImage = nil
            fullPlayArtworkTrackId = nil
            fullPlaySilkImage = nil
            fullPlayMesh = PrismFlowMesh.fallback(seed: "PrismFlow")
            lastArtworkKey = nil
            return
        }
        let effectiveArtUri = resolvedArtworkURI(for: track)
        let hasArtworkURI = !(effectiveArtUri?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let key = "\(track.id)|\(effectiveArtUri ?? "")|\(artworkRevision)|\(settings.onlineMaterialsEnabled)"
        guard key != lastArtworkKey else { return }
        lastArtworkKey = key

        let isSameTrack = (fullPlayArtworkTrackId == track.id)
        let initialCacheId = "\(track.id)|\(effectiveArtUri ?? "")|\(artworkRevision)"

        // Synchronously seed from O(1) NSCache on track switch (or when blank) so FullPlay open
        // and track skips NEVER flash a placeholder while 1024px high-res loads asynchronously,
        // without ever downgrading an already-loaded HD image on same-track refresh!
        let memHit = PrismArtworkLoader.shared.cachedImageInMemory(
            uri: effectiveArtUri,
            targetPixelSize: 1024,
            revision: artworkRevision,
            allowSmallerFallback: !isSameTrack || fullPlayArtworkImage == nil
        )
        if let memHit {
            if fullPlayArtworkImage !== memHit || fullPlayArtworkTrackId != track.id {
                fullPlayArtworkImage = memHit
                fullPlayArtworkTrackId = track.id
            }
        } else if isSameTrack && fullPlayArtworkImage != nil && hasArtworkURI {
            // Same track refreshing artwork URI/revision: preserve currently visible cover until
            // the new decode finishes so the cover never flashes blank mid-playback!
        } else {
            if fullPlayArtworkImage != nil { fullPlayArtworkImage = nil }
            if fullPlayArtworkTrackId != nil { fullPlayArtworkTrackId = nil }
        }

        if let cachedSilk = PrismArtworkLoader.shared.cachedSilkBackdropImage(cacheIdentity: initialCacheId) {
            if fullPlaySilkImage !== cachedSilk {
                fullPlaySilkImage = cachedSilk
            }
        } else if !isSameTrack && !hasArtworkURI {
            if fullPlaySilkImage != nil { fullPlaySilkImage = nil }
        }

        fullPlayArtTask?.cancel()
        let fallbackSeed = track.id
        fullPlayArtTask = Task { [weak self] in
            guard let self else { return }
            var finalArtUri = effectiveArtUri
            let catalogTrack = track.toCatalogTrack()
            let currentRev = self.artworkRevision
            let onlineAllowed = self.settings.onlineMaterialsEnabled
            let isOverseasRemote: Bool = {
                guard let raw = effectiveArtUri?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { return false }
                let lower = raw.lowercased()
                guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
                let normalizedHttps = lower.hasPrefix("http://")
                    ? "https://" + raw.dropFirst(7)
                    : raw
                return !isChinaFastArtworkHost(normalizedHttps)
            }()
            let isCompanionTrack = self.playbackState.isAppleMusicCompanion
                || track.id.hasPrefix("apple_music:")
                || track.uri.lowercased().hasPrefix("applemusic://companion/")
            let shouldPreemptRescue = !track.isLocal
                && !isCompanionTrack
                && onlineAllowed
                && !self.hdCoverRescueAttempted.contains(track.id)
                && (isOverseasRemote || !hasArtworkURI)

            var loadedImage: UIImage?
            var preemptedRescueURL: String?
            var didRunRescue = false
            if shouldPreemptRescue {
                // Race initial load (capped at 1.4s on overseas CDNs like api.deezer.com) concurrently
                // with China-fast HD rescue so Trends FullPlay covers land in ~350-600ms instead of 4-8s!
                async let initialLoad = PrismArtworkLoader.shared.loadImage(
                    uri: effectiveArtUri,
                    targetPixelSize: 1024,
                    revision: currentRev,
                    onlineAllowed: onlineAllowed,
                    timeoutSeconds: 1.4
                )
                async let concurrentRescue = TitleMetadataRepository.shared.resolveHighResCover(for: catalogTrack)
                loadedImage = await initialLoad
                let initialEdge: Int = loadedImage?.cgImage.map { max($0.width, $0.height) } ?? 0
                if initialEdge < 600 {
                    preemptedRescueURL = await concurrentRescue
                    didRunRescue = true
                }
            } else {
                loadedImage = await PrismArtworkLoader.shared.loadImage(
                    uri: effectiveArtUri,
                    targetPixelSize: 1024,
                    revision: currentRev,
                    onlineAllowed: onlineAllowed
                )
            }
            if loadedImage == nil && track.isLocal,
               let data = await self.catalogRepository.extractEmbeddedArtwork(for: catalogTrack) {
                loadedImage = UIImage(data: data)
            }
            guard !Task.isCancelled else { return }

            // China-fast HD Cover Rescue for online tracks (nil or < 600px on longest edge):
            // Never downgrades an existing larger image and only records hdCoverRescueAttempted
            // once a >= 600px HD cover actually lands (so offline/transient failures retry on reconnect).
            let decodedMaxEdge: Int = loadedImage?.cgImage.map { max($0.width, $0.height) } ?? 0
            if !track.isLocal,
               !isCompanionTrack,
               self.settings.onlineMaterialsEnabled,
               (loadedImage == nil || decodedMaxEdge < 600),
               !self.hdCoverRescueAttempted.contains(track.id) {
                let rescuedURL: String?
                if didRunRescue {
                    rescuedURL = preemptedRescueURL
                } else {
                    rescuedURL = await TitleMetadataRepository.shared.resolveHighResCover(for: catalogTrack)
                }
                guard !Task.isCancelled else { return }
                if let rescuedURL,
                   !rescuedURL.isEmpty,
                   let hdImage = await PrismArtworkLoader.shared.loadImage(
                    uri: rescuedURL,
                    targetPixelSize: 1024,
                    revision: self.artworkRevision,
                    onlineAllowed: true,
                    timeoutSeconds: 3.0
                   ),
                   !Task.isCancelled {
                    let rescuedEdge: Int = hdImage.cgImage.map { max($0.width, $0.height) } ?? 0
                    if rescuedEdge > decodedMaxEdge {
                        loadedImage = hdImage
                        finalArtUri = rescuedURL
                        // Update resolvedOnlineCovers & lastArtworkKey in-place WITHOUT cancelling this task.
                        self.lastArtworkKey = "\(track.id)|\(rescuedURL)|\(self.artworkRevision)|\(self.settings.onlineMaterialsEnabled)"
                        if self.resolvedOnlineCovers[track.id] != rescuedURL {
                            self.resolvedOnlineCovers[track.id] = rescuedURL
                        }
                        if self.collectionsStore.isSavedOnlineTrack(track: catalogTrack) {
                            self.collectionsStore.updateSavedOnlineTrackArtwork(id: track.id, artworkUri: rescuedURL)
                            if let idx = self.snapshot.tracks.firstIndex(where: { $0.id == track.id }),
                               self.snapshot.tracks[idx].artworkUri != rescuedURL {
                                self.snapshot.tracks[idx].artworkUri = rescuedURL
                            }
                        }
                    }
                    if rescuedEdge >= 600 {
                        self.hdCoverRescueAttempted.insert(track.id)
                        if self.hdCoverRescueAttempted.count > 256 {
                            self.hdCoverRescueAttempted.removeAll(keepingCapacity: true)
                            self.hdCoverRescueAttempted.insert(track.id)
                        }
                    }
                }
            }

            guard !Task.isCancelled else { return }
            if loadedImage == nil && self.fullPlayArtworkTrackId == track.id && self.fullPlayArtworkImage != nil && hasArtworkURI {
                // Keep existing artwork on transient decode/network miss rather than wiping to placeholder.
            } else {
                let nextTrackId = loadedImage != nil ? track.id : nil
                if self.fullPlayArtworkImage !== loadedImage || self.fullPlayArtworkTrackId != nextTrackId {
                    self.fullPlayArtworkImage = loadedImage
                    self.fullPlayArtworkTrackId = nextTrackId
                }
            }
            let meshSourceImage = loadedImage ?? (self.fullPlayArtworkTrackId == track.id ? self.fullPlayArtworkImage : nil)
            let finalCacheId = "\(fallbackSeed)|\(finalArtUri ?? "")|\(self.artworkRevision)"
            async let meshTask = PrismArtworkLoader.shared.extractMesh(
                for: meshSourceImage,
                cacheIdentity: finalCacheId
            )
            async let silkTask = PrismArtworkLoader.shared.prepareSilkBackdropImage(
                for: meshSourceImage,
                cacheIdentity: finalCacheId
            )
            let (mesh, silk) = await (meshTask, silkTask)
            guard !Task.isCancelled else { return }
            if self.fullPlayMesh != mesh {
                self.fullPlayMesh = mesh
            }
            if self.fullPlaySilkImage !== silk {
                self.fullPlaySilkImage = silk
            }
        }
    }

    // MARK: - Apple Music System Playback & Bidirectional Companion Linkage

    private func applyAppleMusicAuthorizationStatus(_ status: AppleMusicAuthorizationStatus) {
        let changed = (appleMusicAuthStatus != status)
        if changed {
            appleMusicAuthStatus = status
        }
        let nextFallbackAllowed = settings.onlineMaterialsEnabled
            && settings.appleMusicSourceEnabled
            && status.isAuthorized
        let prevFallbackAllowed = runtimePrefsBox.appleMusicFallbackEnabled
        if nextFallbackAllowed != prevFallbackAllowed {
            runtimePrefsBox.update(
                quality: settings.onlineQuality,
                lyricPrefs: LyricSourcePreferences(settings: settings),
                appleMusicFallbackEnabled: nextFallbackAllowed
            )
            (playbackResolver as? OnlinePlaybackResolver)?.invalidateCache()
        }
        if changed {
            playbackEngine.setAppleMusicCompanionEnabled(
                settings.appleMusicCompanionSyncEnabled && status.isAuthorized
            )
        }
    }

    /// Zero-churn foreground lifecycle passthrough for `AppleMusicBridge` (writes 0 `@Published`/`@Observable` state).
    public func setAppForeground(_ isForeground: Bool) {
        isAppForeground = isForeground
        playbackEngine.setAppForeground(isForeground, highFrequencyLyrics: isLyricsPageActive)
        if isForeground, let refreshed = playbackEngine.appleMusicBridge?.refreshAuthorizationStatus() {
            applyAppleMusicAuthorizationStatus(refreshed)
        }
    }

    /// Zero-churn Lyrics-page active passthrough (switches Apple Music XPC sync between 0.75s lyrics vs 1.0s normal).
    public func setLyricsPageActive(_ active: Bool) {
        guard isLyricsPageActive != active else { return }
        isLyricsPageActive = active
        playbackEngine.setAppForeground(isAppForeground, highFrequencyLyrics: active)
    }

    @discardableResult
    public func requestAppleMusicAuthorization() async -> AppleMusicAuthorizationStatus {
        guard let bridge = playbackEngine.appleMusicBridge else {
            applyAppleMusicAuthorizationStatus(.unavailable)
            return .unavailable
        }
        let status = await bridge.requestAuthorization()
        applyAppleMusicAuthorizationStatus(status)
        if status == .authorized {
            showNotice(PrismL10n.tr("已授权 Apple Music 权限", "Apple Music authorized"))
        } else if status == .denied {
            showNotice(PrismL10n.tr("请在系统「设置 → PrismFlow」开启媒体与 Apple Music 权限", "Enable Media & Apple Music in iOS Settings"))
        } else if status == .restricted || status == .unavailable {
            showNotice(PrismL10n.tr("当前设备不支持或已限制 Apple Music 权限", "Apple Music access is restricted or unavailable"))
        }
        return status
    }

    public func setAppleMusicSourceEnabled(_ enabled: Bool) {
        if !enabled {
            settingsStore.update { $0.appleMusicSourceEnabled = false }
            return
        }
        let currentStatus = playbackEngine.appleMusicBridge?.refreshAuthorizationStatus() ?? appleMusicAuthStatus
        applyAppleMusicAuthorizationStatus(currentStatus)
        if currentStatus.isAuthorized {
            settingsStore.update { $0.appleMusicSourceEnabled = true }
            return
        }
        if currentStatus == .notDetermined {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.requestAppleMusicAuthorization()
                self.settingsStore.update { $0.appleMusicSourceEnabled = granted.isAuthorized }
            }
            return
        }
        settingsStore.update { $0.appleMusicSourceEnabled = false }
        showNotice(PrismL10n.tr("请先在系统设置授权 Apple Music 权限", "Authorize Apple Music in iOS Settings first"))
    }

    public func setAppleMusicCompanionSyncEnabled(_ enabled: Bool) {
        if !enabled {
            settingsStore.update { $0.appleMusicCompanionSyncEnabled = false }
            playbackEngine.setAppleMusicCompanionEnabled(false)
            return
        }
        let currentStatus = playbackEngine.appleMusicBridge?.refreshAuthorizationStatus() ?? appleMusicAuthStatus
        applyAppleMusicAuthorizationStatus(currentStatus)
        if currentStatus.isAuthorized {
            settingsStore.update { $0.appleMusicCompanionSyncEnabled = true }
            playbackEngine.setAppleMusicCompanionEnabled(true)
            return
        }
        if currentStatus == .notDetermined {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.requestAppleMusicAuthorization()
                self.settingsStore.update { $0.appleMusicCompanionSyncEnabled = granted.isAuthorized }
                self.playbackEngine.setAppleMusicCompanionEnabled(granted.isAuthorized)
            }
            return
        }
        settingsStore.update { $0.appleMusicCompanionSyncEnabled = false }
        playbackEngine.setAppleMusicCompanionEnabled(false)
        showNotice(PrismL10n.tr("请先在系统设置授权 Apple Music 权限", "Authorize Apple Music in iOS Settings first"))
    }

    // MARK: - NetEase Cloud Music Account (QR Code + Cookie + VIP Priority)

    public func createNetEaseQrChallenge() async throws -> NetEaseQrChallenge {
        try await netEaseAccountService.createQrChallenge()
    }

    public func pollNetEaseQrChallenge(key: String) async -> NetEaseAccountSnapshot {
        let snap = await netEaseAccountService.pollQrChallenge(key: key)
        netEaseAccount = snap
        if snap.isAuthenticated {
            let name = snap.profile?.nickname ?? ""
            let msg = snap.isVipAuthenticated
                ? PrismL10n.tr("已登录黑胶 VIP：\(name)（优先官方直连）", "Signed in VIP: \(name)")
                : PrismL10n.tr("已登录网易云账号：\(name)", "Signed in: \(name)")
            showNotice(msg)
        }
        return snap
    }

    public func loginNetEaseWithCookie(_ rawCookie: String) async -> NetEaseAccountSnapshot {
        let snap = await netEaseAccountService.loginWithCookie(rawCookie)
        netEaseAccount = snap
        if snap.isAuthenticated {
            let name = snap.profile?.nickname ?? ""
            let msg = snap.isVipAuthenticated
                ? PrismL10n.tr("已绑定黑胶 VIP：\(name)（优先官方直连）", "Connected VIP: \(name)")
                : PrismL10n.tr("已绑定网易云账号：\(name)", "Connected: \(name)")
            showNotice(msg)
        }
        return snap
    }

    public func refreshNetEaseProfile(silent: Bool = false) async {
        let snap = await netEaseAccountService.refreshProfile()
        netEaseAccount = snap
        if !silent {
            if snap.isAuthenticated {
                showNotice(PrismL10n.tr("网易云账号状态已刷新", "NetEase account refreshed"))
            } else {
                showNotice(PrismL10n.tr("网易云登录已过期，请重新登录", "NetEase session expired — please sign in again"))
            }
        }
    }

    public func signOutNetEaseAccount() async {
        await netEaseAccountService.signOut()
        netEaseAccount = .disconnected
        showNotice(PrismL10n.tr("已退出网易云音乐账号", "Signed out of NetEase Cloud Music"))
    }

    // MARK: - 10-Band Equalizer (100% Windows PrismWave Equalizer.cs Parity)

    private func persistEqualizerOffMain(enabled: Bool, gains: [Int]) {
        if let sendableStore = equalizerStore as? EqualizerStore {
            Task.detached(priority: .utility) {
                sendableStore.apply(enabled: enabled, gains: gains)
            }
        } else {
            equalizerStore.apply(enabled: enabled, gains: gains)
        }
    }

    public func setEqualizerEnabled(_ enabled: Bool) {
        eqPersistTask?.cancel()
        eqPersistTask = nil
        var next = equalizerState
        next.enabled = enabled
        equalizerState = next
        playbackEngine.applyEqualizer(enabled: next.enabled, gains: next.gains)
        persistEqualizerOffMain(enabled: enabled, gains: next.gains)
    }

    public func setEqualizerBand(index: Int, gain: Int) {
        guard (0..<EqualizerPreset.bandCount).contains(index) else { return }
        let clamped = min(max(gain, -EqualizerPreset.gainLimit), EqualizerPreset.gainLimit)
        var next = equalizerState
        if next.gains.count != EqualizerPreset.bandCount {
            next.gains = EqualizerPreset.clampedGains(next.gains)
        }
        next.gains[index] = clamped
        // Auto-enable EQ when the user drags a slider to a non-zero gain so curve & audio respond immediately!
        if clamped != 0 && !next.enabled {
            next.enabled = true
        }
        equalizerState = next
        playbackEngine.applyEqualizer(enabled: next.enabled, gains: next.gains)

        // Debounce disk atomic persistence (120ms, off-MainActor) so 120Hz dragging triggers zero main-thread fsyncs!
        eqPersistTask?.cancel()
        let enabledToSave = next.enabled
        let gainsToSave = next.gains
        eqPersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self else { return }
            self.persistEqualizerOffMain(enabled: enabledToSave, gains: gainsToSave)
        }
    }

    public func applyEqualizerPreset(_ preset: EqualizerPreset) {
        eqPersistTask?.cancel()
        eqPersistTask = nil
        let clamped = EqualizerPreset.clampedGains(preset.gains)
        var next = equalizerState
        next.enabled = true
        next.gains = clamped
        equalizerState = next
        playbackEngine.applyEqualizer(enabled: true, gains: clamped)
        persistEqualizerOffMain(enabled: true, gains: clamped)
    }

    public func resetEqualizerToFlat() {
        eqPersistTask?.cancel()
        eqPersistTask = nil
        var next = equalizerState
        next.gains = EqualizerPreset.flatGains
        equalizerState = next
        playbackEngine.applyEqualizer(enabled: next.enabled, gains: EqualizerPreset.flatGains)
        persistEqualizerOffMain(enabled: next.enabled, gains: EqualizerPreset.flatGains)
        showNotice(PrismL10n.tr("均衡器已重置为平直", "Equalizer reset to flat"))
    }

    public func saveEqualizerPreset(name: String, gains: [Int]) throws {
        eqPersistTask?.cancel()
        eqPersistTask = nil
        let preset = EqualizerPreset(name: name, gains: EqualizerPreset.clampedGains(gains))
        try equalizerStore.savePreset(preset)
        equalizerState = equalizerStore.state
        showNotice(PrismL10n.tr("已保存预设「\(preset.name)」", "Saved preset \"\(preset.name)\""))
    }

    public func deleteEqualizerPreset(named name: String) {
        eqPersistTask?.cancel()
        eqPersistTask = nil
        if equalizerStore.deletePreset(named: name) {
            equalizerState = equalizerStore.state
            showNotice(PrismL10n.tr("已删除预设「\(name)」", "Deleted preset \"\(name)\""))
        }
    }

    public func importEqualizerShareCode(_ code: String) throws -> EqualizerPreset {
        eqPersistTask?.cancel()
        eqPersistTask = nil
        let preset = try equalizerStore.importShareCode(code)
        equalizerStore.apply(enabled: true, gains: preset.gains)
        equalizerState = equalizerStore.state
        playbackEngine.applyEqualizer(enabled: equalizerState.enabled, gains: equalizerState.gains)
        showNotice(PrismL10n.tr("已导入并应用「\(preset.name)」", "Imported & applied \"\(preset.name)\""))
        return preset
    }

    public func currentEqualizerShareCode(named name: String) -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = clean.isEmpty ? "PrismFlow EQ" : String(clean.prefix(EqualizerPreset.maxNameLength))
        return EqualizerPreset(name: finalName, gains: equalizerState.gains).share()
    }

    // MARK: - Lyrics Loading & Manual Picking

    public func loadLyricsForCurrentTrack(forceOnline: Bool) {
        lyricsTask?.cancel()
        guard let playbackTrack = playbackState.currentTrack else {
            lyrics = []
            plainLyrics = []
            lyricCredit = nil
            lyricAvailability = .idle
            onlineLyricsLoading = false
            lastLyricsTrackId = nil
            return
        }

        let track = snapshot.tracks.first(where: { $0.id == playbackTrack.id }) ?? playbackTrack.toCatalogTrack()
        lastLyricsTrackId = track.id
        lyrics = []
        plainLyrics = []
        lyricCredit = nil
        lyricAvailability = .checkingLocal

        lyricsTask = Task { [weak self] in
            guard let self else { return }

            // 1. Check manual lyric override first.
            if !forceOnline,
               let override = self.overridesStore.override(for: track.id),
               let manual = override.manualLyricContent,
               !manual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let parsed = parseLocalLyricText(manual)
                if !parsed.isEmpty {
                    self.lyrics = parsed.lines
                    self.plainLyrics = parsed.plainLines
                    self.lyricAvailability = .idle
                    self.onlineLyricsLoading = false
                    return
                }
            }

            // 2. Check embedded & local sidecar lyrics.
            let local = await self.catalogRepository.readLocalLyrics(for: track)
            guard !Task.isCancelled, self.lastLyricsTrackId == track.id else { return }
            if !local.isEmpty {
                self.lyrics = local.lines
                self.plainLyrics = local.plainLines
            }
            // If local already has word-by-word timing and user didn't force online refresh, stop here.
            if local.quality >= 3 && !forceOnline {
                self.lyricAvailability = .idle
                self.onlineLyricsLoading = false
                return
            }

            guard self.settings.onlineMaterialsEnabled else {
                self.lyricAvailability = local.isEmpty ? .offline : .idle
                self.onlineLyricsLoading = false
                return
            }

            guard let key = OnlineLyricKey.from(
                title: track.title,
                artist: track.artist,
                album: track.album,
                durationMs: track.durationMs
            ) else {
                self.lyricAvailability = local.isEmpty ? .ambiguous : .idle
                self.onlineLyricsLoading = false
                return
            }

            self.onlineLyricsLoading = true
            self.lyricAvailability = .searching
            let result: OnlineLyricResult
            if let coordinator = self.lyricsService as? LyricCoordinator {
                let targetTrackId = track.id
                let resolved = await coordinator.resolveLyrics(
                    for: track,
                    key: key,
                    manualLyricContent: nil,
                    localFallback: local.isEmpty ? nil : local,
                    automatic: !forceOnline,
                    isCurrent: { true },
                    onProvisionalLines: { [weak self] provisionalLines, provisionalPlain, provisionalCredit in
                        Task { @MainActor [weak self] in
                            guard let self, self.lastLyricsTrackId == targetTrackId else { return }
                            if !provisionalLines.isEmpty || !provisionalPlain.isEmpty {
                                self.lyrics = provisionalLines
                                self.plainLyrics = provisionalPlain
                                self.lyricCredit = provisionalCredit
                            }
                        }
                    }
                )
                result = resolved ?? .unavailable(.network)
            } else {
                result = await self.lyricsService.fetchLyrics(for: track, key: key, localFallback: local.isEmpty ? nil : local)
            }
            guard !Task.isCancelled, self.lastLyricsTrackId == track.id else { return }
            self.onlineLyricsLoading = false

            switch result {
            case .found(let foundLines, let foundPlain, let credit):
                if !foundLines.isEmpty || !foundPlain.isEmpty {
                    self.lyrics = foundLines
                    self.plainLyrics = foundPlain
                    self.lyricCredit = credit
                    self.lyricAvailability = .idle
                } else if local.isEmpty {
                    self.lyricAvailability = .notFound
                } else {
                    self.lyricAvailability = .idle
                }
            case .unavailable(let issue):
                if local.isEmpty {
                    self.lyricAvailability = Self.mapLyricIssue(issue)
                } else {
                    self.lyricAvailability = .idle
                }
            }
        }
    }

    public func applyLyricCandidate(_ candidate: OnlineLyricCandidate, for track: CatalogTrack) {
        lyrics = candidate.lines
        plainLyrics = candidate.plainLines
        lyricCredit = candidate.credit
        lyricAvailability = .idle
        let serialized = Self.serializeTimedLyrics(lines: candidate.lines, plain: candidate.plainLines)
        overridesStore.setManualLyrics(trackId: track.id, content: serialized, sourceName: candidate.sourceName)
        showNotice(PrismL10n.tr("已应用歌词（\(candidate.sourceName)）", "Applied lyrics (\(candidate.sourceName))"))
    }

    public func importLocalLyricFile(url: URL, for track: CatalogTrack) {
        Task { [weak self] in
            let readResult: (Data, String)? = await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { return nil }
                return (data, url.lastPathComponent)
            }.value

            guard let self else { return }
            guard let (data, fileName) = readResult else {
                self.showNotice(PrismL10n.tr("无法读取歌词文件", "Couldn't read lyrics file"))
                return
            }
            let parsed = decodeLocalLyricText(data)
            let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? Self.serializeTimedLyrics(lines: parsed.lines, plain: parsed.plainLines)
            self.overridesStore.setManualLyrics(trackId: track.id, content: content, sourceName: fileName)
            self.lyrics = parsed.lines
            self.plainLyrics = parsed.plainLines
            self.lyricCredit = nil
            self.lyricAvailability = .idle
            self.showNotice(PrismL10n.tr("已导入本地歌词", "Imported local lyrics"))
        }
    }

    public func clearManualLyrics(for track: CatalogTrack) {
        overridesStore.clearManualLyrics(trackId: track.id)
        loadLyricsForCurrentTrack(forceOnline: true)
    }

    private static func mapLyricIssue(_ issue: OnlineLyricIssue) -> LyricAvailability {
        switch issue {
        case .notFound, .instrumental, .notSynchronized, .mismatch: return .notFound
        case .ambiguous: return .ambiguous
        case .throttled: return .rateLimited
        case .accessDenied: return .permissionDenied
        case .timeout, .network, .provider: return .retryable
        case .invalidResponse: return .parseFailure
        }
    }

    private static func serializeTimedLyrics(lines: [TimedLyric], plain: [String]) -> String {
        if !lines.isEmpty {
            return lines.map { line -> String in
                let totalSec = Double(line.startMs) / 1000.0
                let mins = Int(totalSec) / 60
                let secs = totalSec - Double(mins * 60)
                let stamp = String(format: "[%02d:%05.2f]", mins, secs)
                if let tr = line.translation, !tr.isEmpty {
                    return "\(stamp)\(line.text)\n\(stamp)\(tr)"
                }
                return "\(stamp)\(line.text)"
            }.joined(separator: "\n")
        }
        return plain.joined(separator: "\n")
    }

    // MARK: - Curated 4-Channel FM Radio (`PRISM-RADIO-V1`, Auto-Skip & Pre-Resolve)

    private var radioCatalogEngine: PrismRadioCatalogEngine {
        (radioService as? HitsScheduleRepository)?.catalogEngine ?? PrismRadioCatalogEngine.shared
    }

    public var radioChannels: [PrismRadioChannel] {
        radioCatalogEngine.channels
    }

    public var activeRadioChannel: PrismRadioChannel {
        radioCatalogEngine.channel(for: radioActiveChannelId)
    }

    public func setRadioViewVisible(_ visible: Bool) {
        isRadioViewVisible = visible
        if visible {
            ensureRadioScheduleLoaded(now: Date())
            publishRadioSnapshot(now: Date())
        }
        syncRadioTicker()
    }

    public func selectRadioChannel(_ channelId: String) {
        let canonical = radioCatalogEngine.canonicalChannelId(channelId)
        if canonical == radioActiveChannelId && radioSchedule != nil {
            if settings.radioChannelId != canonical {
                settingsStore.update { $0.radioChannelId = canonical }
                if settings.radioChannelId != canonical {
                    settings.radioChannelId = canonical
                }
            }
            return
        }
        radioActiveChannelId = canonical
        if settings.radioChannelId != canonical {
            settingsStore.update { $0.radioChannelId = canonical }
            if settings.radioChannelId != canonical {
                settings.radioChannelId = canonical
            }
        }
        regenerateRadioSchedule(now: Date(), switchLiveIfActive: isRadioActive)
    }

    public func refreshRadioSchedule(forceRefresh: Bool) async {
        guard settings.onlineMaterialsEnabled else {
            if radioState.phase != .offline || radioState.canStart {
                var next = radioState
                next.phase = .offline
                next.canStart = false
                next.channelId = radioActiveChannelId
                next.channelName = activeRadioChannel.localizedName()
                next.daypartLabel = radioCatalogEngine.daypartLabel(for: radioActiveChannelId, at: Date())
                radioState = next
            }
            return
        }
        if forceRefresh {
            radioCoverAttemptedIds.removeAll()
        }
        if forceRefresh && radioState.phase == .playbackFailed && isRadioActive {
            radioConsecutiveSkips = 0
            radioFailedProgramIds.removeAll()
            radioRetriedProgramIds.removeAll()
            radioOverrideProgram = nil
            radioOverrideStartedAt = nil
            radioPlayingSlotKey = nil
        }
        if let repo = radioService as? HitsScheduleRepository {
            let loaded = await repo.fetchSchedule(
                channelId: radioActiveChannelId,
                date: Date(),
                forceRefresh: forceRefresh
            )
            if let loaded {
                radioSchedule = loaded
            }
        } else if forceRefresh || radioSchedule == nil {
            if let loaded = await radioService.fetchSchedule(forceRefresh: forceRefresh) {
                radioSchedule = loaded
            } else {
                radioSchedule = radioCatalogEngine.generateSchedule(channelId: radioActiveChannelId, date: Date())
            }
        }
        if radioSchedule == nil {
            radioSchedule = radioCatalogEngine.generateSchedule(channelId: radioActiveChannelId, date: Date())
        }
        let now = Date()
        syncRadioTicker()
        publishRadioSnapshot(now: now)
        if isRadioActive, let current = currentEffectiveRadioProgram(at: now).program {
            let slotKey = "\(radioActiveChannelId):\(current.id)"
            if radioPlayingSlotKey != slotKey {
                radioPlayingSlotKey = slotKey
                let offsetMs = Self.clampedRadioLiveOffsetMs(for: current, now: now)
                beginPlayingRadioProgram(current, startOffsetMs: offsetMs, bypassCache: false)
            }
        }
    }

    public func startRadio() {
        guard settings.onlineMaterialsEnabled else {
            showNotice(PrismL10n.tr("请先开启在线素材以收听电台", "Enable online materials to listen to radio"))
            return
        }
        let now = Date()
        ensureRadioScheduleLoaded(now: now)
        guard !isRadioActive else { return }
        let initialEffective = currentEffectiveRadioProgram(at: now)
        guard let initialProgram = initialEffective.program else { return }

        let priorState = playbackEngine.state
        radioPriorQueue = RadioPriorQueue(
            tracks: priorState.queue,
            index: priorState.currentIndex,
            positionMs: playbackEngine.progress.positionMs,
            wasPlaying: priorState.isPlaying,
            mode: priorState.mode
        )
        radioQueuedAfterStation.removeAll()
        playbackEngine.setPlaybackMode(.sequential)

        radioSessionToken &+= 1
        isRadioActive = true
        radioConsecutiveSkips = 0
        radioFailedProgramIds.removeAll()
        radioRetriedProgramIds.removeAll()
        radioOverrideProgram = nil
        radioOverrideStartedAt = nil
        radioPlayingSlotKey = "\(radioActiveChannelId):\(initialProgram.id)"
        radioPrewarmedKeys.removeAll()

        syncRadioTicker()
        publishRadioSnapshot(now: now)
        let startOffsetMs = Self.clampedRadioLiveOffsetMs(for: initialProgram, now: now)
        beginPlayingRadioProgram(initialProgram, startOffsetMs: startOffsetMs, bypassCache: false)
        diagnosticsStore.record(.radioStarted)
    }

    public func stopRadio() {
        guard isRadioActive || radioState.active else { return }
        stopRadioInternal(restorePriorQueue: true)
        diagnosticsStore.record(.radioStopped)
    }

    private func stopRadioIfActive() {
        guard isRadioActive || radioState.active else { return }
        stopRadioInternal(restorePriorQueue: false)
    }

    private func appendAfterRadioStation(_ tracks: [PlaybackTrack]) {
        guard isRadioActive, !tracks.isEmpty else { return }
        radioQueuedAfterStation.append(contentsOf: tracks)
    }

    private func stopRadioInternal(restorePriorQueue: Bool) {
        radioSessionToken &+= 1
        radioResolveTask?.cancel()
        radioResolveTask = nil
        radioPrewarmTask?.cancel()
        radioPrewarmTask = nil
        radioSkipTask?.cancel()
        radioSkipTask = nil

        isRadioActive = false
        radioIsResolving = false
        radioOverrideProgram = nil
        radioOverrideStartedAt = nil
        radioPlayingSlotKey = nil
        radioConsecutiveSkips = 0
        radioFailedProgramIds.removeAll()
        radioRetriedProgramIds.removeAll()
        radioPrewarmedKeys.removeAll()
        radioCoverAttemptedIds.removeAll()

        if restorePriorQueue, let saved = radioPriorQueue {
            playbackEngine.pause()
            playbackEngine.setPlaybackMode(saved.mode)
            let merged = saved.tracks + radioQueuedAfterStation
            if merged.isEmpty {
                playbackEngine.stop()
            } else {
                let safeIndex = min(max(0, saved.index), merged.count - 1)
                playbackEngine.playQueue(merged, startIndex: safeIndex, autoPlay: saved.wasPlaying)
                if !saved.tracks.isEmpty && saved.positionMs > 0 {
                    playbackEngine.seek(to: saved.positionMs)
                }
            }
        } else if restorePriorQueue && playbackEngine.state.currentTrack?.id.hasPrefix("hits:") == true {
            playbackEngine.pause()
        }
        radioQueuedAfterStation.removeAll()
        radioPriorQueue = nil

        syncRadioTicker()
        publishRadioSnapshot(now: Date())
    }

    private func ensureRadioScheduleLoaded(now: Date) {
        let todayBeijing = beijingDateString(for: now)
        if let existing = radioSchedule,
           existing.dateString == todayBeijing,
           existing.programs.first?.audioUrl?.hasPrefix("online://radio/\(radioActiveChannelId)/") == true {
            return
        }
        radioSchedule = radioCatalogEngine.generateSchedule(channelId: radioActiveChannelId, date: now)
    }

    private func regenerateRadioSchedule(now: Date, switchLiveIfActive: Bool) {
        radioSessionToken &+= 1
        radioResolveTask?.cancel()
        radioResolveTask = nil
        radioPrewarmTask?.cancel()
        radioPrewarmTask = nil
        radioSkipTask?.cancel()
        radioSkipTask = nil

        radioIsResolving = false
        radioOverrideProgram = nil
        radioOverrideStartedAt = nil
        radioPlayingSlotKey = nil
        radioConsecutiveSkips = 0
        radioFailedProgramIds.removeAll()
        radioRetriedProgramIds.removeAll()
        radioPrewarmedKeys.removeAll()
        radioCoverAttemptedIds.removeAll()

        radioSchedule = radioCatalogEngine.generateSchedule(channelId: radioActiveChannelId, date: now)
        syncRadioTicker()
        publishRadioSnapshot(now: now)

        if switchLiveIfActive && isRadioActive && settings.onlineMaterialsEnabled {
            let effective = currentEffectiveRadioProgram(at: now)
            if let program = effective.program {
                radioPlayingSlotKey = "\(radioActiveChannelId):\(program.id)"
                let startOffsetMs = Self.clampedRadioLiveOffsetMs(for: program, now: now)
                beginPlayingRadioProgram(program, startOffsetMs: startOffsetMs, bypassCache: false)
            }
        }
    }

    private func refreshRadioLocalizedLabels() {
        let channel = activeRadioChannel
        let newName = channel.localizedName()
        let newDaypart = radioCatalogEngine.daypartLabel(for: channel.id, at: Date())
        if radioState.channelName != newName || radioState.daypartLabel != newDaypart {
            var next = radioState
            next.channelId = channel.id
            next.channelName = newName
            next.daypartLabel = newDaypart
            radioState = next
        }
    }

    private func syncRadioTicker() {
        if (isRadioViewVisible || isRadioActive) && radioSchedule != nil {
            if radioTickTask == nil {
                radioTickTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        guard let self, !Task.isCancelled else { break }
                        guard self.isRadioViewVisible || self.isRadioActive else {
                            self.radioTickTask = nil
                            break
                        }
                        self.tickRadio(now: Date())
                    }
                }
            }
        } else {
            radioTickTask?.cancel()
            radioTickTask = nil
        }
    }

    private func tickRadio(now: Date) {
        if radioSchedule == nil || radioSchedule?.position(at: now).status == .scheduleExpired {
            radioSchedule = radioCatalogEngine.generateSchedule(channelId: radioActiveChannelId, date: now)
            radioOverrideProgram = nil
            radioOverrideStartedAt = nil
            radioFailedProgramIds.removeAll()
        }
        guard let schedule = radioSchedule else { return }

        // If playing an auto-skipped program, advance seamlessly once it finishes.
        if let override = radioOverrideProgram {
            let overrideDuration = max(override.durationMs, PrismRadioCatalogEngine.minProgramDurationMs)
            let overrideElapsed = max(0, Int64(now.timeIntervalSince(radioOverrideStartedAt ?? now) * 1000.0))
            let engineFinished: Bool = {
                guard isRadioActive,
                      !radioIsResolving,
                      playbackEngine.state.currentTrack?.id == "hits:\(override.id)",
                      !playbackEngine.state.isPlaying,
                      !playbackEngine.state.isBuffering,
                      playbackEngine.state.error == nil else {
                    return false
                }
                let dur = playbackEngine.progress.durationMs > 0 ? playbackEngine.progress.durationMs : overrideDuration
                return playbackEngine.progress.positionMs >= max(1_000, dur - 1_500)
            }()
            if overrideElapsed >= overrideDuration || engineFinished {
                radioOverrideProgram = nil
                radioOverrideStartedAt = nil
                if isRadioActive {
                    let livePos = schedule.position(at: now)
                    if let liveProg = livePos.current, !radioFailedProgramIds.contains(liveProg.id) {
                        radioPlayingSlotKey = "\(radioActiveChannelId):\(liveProg.id)"
                        let offsetMs = Self.clampedRadioLiveOffsetMs(for: liveProg, now: now)
                        beginPlayingRadioProgram(liveProg, startOffsetMs: offsetMs, bypassCache: false)
                    } else if let nextProg = PrismRadioSkipPolicy.nextPlayableProgram(
                        after: override,
                        in: schedule.programs,
                        failedIds: radioFailedProgramIds,
                        consecutiveSkips: 0
                    ) {
                        radioOverrideProgram = nextProg
                        radioOverrideStartedAt = now
                        radioPlayingSlotKey = "\(radioActiveChannelId):\(nextProg.id)"
                        beginPlayingRadioProgram(nextProg, startOffsetMs: 0, bypassCache: false)
                    }
                }
            }
        } else if isRadioActive && radioState.phase != .playbackFailed {
            let livePos = schedule.position(at: now)
            if livePos.status == .live, let current = livePos.current {
                let slotKey = "\(radioActiveChannelId):\(current.id)"
                if radioPlayingSlotKey != slotKey {
                    radioPlayingSlotKey = slotKey
                    let offsetMs = Self.clampedRadioLiveOffsetMs(for: current, now: now)
                    beginPlayingRadioProgram(current, startOffsetMs: offsetMs, bypassCache: false)
                }
            }
        }

        publishRadioSnapshot(now: now)
    }

    private func currentEffectiveRadioProgram(
        at now: Date
    ) -> (program: HitsProgram?, next: HitsProgram?, elapsedMs: Int64, status: HitsStatus) {
        guard let schedule = radioSchedule else {
            return (nil, nil, 0, .standby)
        }
        if let override = radioOverrideProgram {
            let idx = schedule.programs.firstIndex(where: { $0.id == override.id })
            let nextProg: HitsProgram? = idx.flatMap { i in
                schedule.programs.isEmpty ? nil : schedule.programs[(i + 1) % schedule.programs.count]
            }
            let elapsed = max(0, Int64(now.timeIntervalSince(radioOverrideStartedAt ?? now) * 1000.0))
            let status: HitsStatus = radioConsecutiveSkips > Self.maxConsecutiveRadioSkips ? .playbackFailed : .live
            return (override, nextProg, min(elapsed, override.durationMs), status)
        }
        let pos = schedule.position(at: now)
        if radioConsecutiveSkips > Self.maxConsecutiveRadioSkips {
            return (pos.current, pos.next, pos.elapsedMs, .playbackFailed)
        }
        return (pos.current, pos.next, pos.elapsedMs, pos.status)
    }

    private func publishRadioSnapshot(now: Date) {
        let channel = activeRadioChannel
        let channelName = channel.localizedName()
        let daypartLabel = radioCatalogEngine.daypartLabel(for: channel.id, at: now)

        guard settings.onlineMaterialsEnabled else {
            let offlineState = RadioState(
                phase: .offline,
                active: false,
                canStart: false,
                schedule: radioSchedule,
                channelId: channel.id,
                channelName: channelName,
                daypartLabel: daypartLabel
            )
            if radioState != offlineState {
                radioState = offlineState
            }
            return
        }

        let effective = currentEffectiveRadioProgram(at: now)
        let current = effective.program
        radioActiveProgram = current

        let phase: RadioPhase
        switch effective.status {
        case .live: phase = .live
        case .sourceUnavailable: phase = .unavailable
        case .standby: phase = .standby
        case .offAir: phase = .offAir
        case .scheduleExpired: phase = .expired
        case .playbackFailed: phase = .playbackFailed
        }

        let subtitle: String? = current.map { prog in
            prog.album.isEmpty ? prog.artist : "\(prog.artist) · \(prog.album)"
        }
        let nextTitle: String? = effective.next.map { "\($0.title) · \($0.artist)" }
        let durationMs = current?.durationMs ?? 0
        let artworkUri: String? = current.flatMap { prog in
            resolvedOnlineCovers["hits:\(prog.id)"] ?? prog.coverUrl
        }
        let buffering = isRadioActive && (radioIsResolving || playbackEngine.state.isBuffering)
        let canStart = effective.status == .live && !isRadioActive
        let errorMsg: String? = phase == .playbackFailed
            ? PrismL10n.tr("连续多首电台曲目暂时无法播放，请检查网络后重试", "Several radio tracks couldn't play. Check your connection and retry.")
            : nil

        // Emit 1s elapsed/duration tick strictly via decoupled RadioProgressState (zero cross-tab invalidations!).
        if radioProgressState.elapsedMs != effective.elapsedMs {
            radioProgressState.elapsedMs = effective.elapsedMs
        }
        if radioProgressState.durationMs != durationMs {
            radioProgressState.durationMs = durationMs
        }

        if let schedule = radioSchedule {
            prewarmUpcomingRadioPrograms(after: current, in: schedule)
        }

        if radioState.phase != phase
            || radioState.title != current?.title
            || radioState.subtitle != subtitle
            || radioState.nextTitle != nextTitle
            || radioState.active != isRadioActive
            || radioState.canStart != canStart
            || radioState.artworkUri != artworkUri
            || radioState.durationMs != durationMs
            || radioState.buffering != buffering
            || radioState.schedule != radioSchedule
            || radioState.errorMessage != errorMsg
            || radioState.channelId != channel.id
            || radioState.channelName != channelName
            || radioState.daypartLabel != daypartLabel {
            radioState = RadioState(
                phase: phase,
                title: current?.title,
                subtitle: subtitle,
                nextTitle: nextTitle,
                active: isRadioActive,
                canStart: canStart,
                artworkUri: artworkUri,
                elapsedMs: 0,
                durationMs: durationMs,
                buffering: buffering,
                schedule: radioSchedule,
                errorMessage: errorMsg,
                channelId: channel.id,
                channelName: channelName,
                daypartLabel: daypartLabel
            )
        }
    }

    private static func clampedRadioLiveOffsetMs(for program: HitsProgram, now: Date) -> Int64 {
        guard now < program.window.end else { return 0 }
        let rawOffset = max(0, Int64(now.timeIntervalSince(program.window.start) * 1000.0))
        if program.durationMs > 2_000 {
            return min(rawOffset, program.durationMs - 2_000)
        }
        return rawOffset
    }

    private nonisolated static func radioResolutionTrack(for program: HitsProgram, ignoreDirectURL: Bool) -> CatalogTrack {
        let rawAudio = program.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isCuratedRadioVirtual = rawAudio.lowercased().hasPrefix("online://radio/")
            || program.provider.caseInsensitiveCompare("PRISM-FM") == .orderedSame
        if isCuratedRadioVirtual || ignoreDirectURL {
            return CatalogTrack(
                id: "hits:\(program.id)",
                title: program.title,
                artist: program.artist,
                album: program.album.isEmpty ? "Prism FM" : program.album,
                durationMs: program.durationMs,
                artworkUri: program.coverUrl,
                playbackUri: nil,
                provider: nil,
                providerTrackId: nil,
                isLocal: false
            )
        }
        return OnlinePlaybackResolver.radioCatalogTrack(for: program, ignoreDirectURL: false)
    }

    private func beginPlayingRadioProgram(
        _ program: HitsProgram,
        startOffsetMs: Int64,
        bypassCache: Bool
    ) {
        radioResolveTask?.cancel()
        radioResolveTask = nil
        radioSkipTask?.cancel()
        radioSkipTask = nil

        radioActiveProgram = program
        let token = radioSessionToken
        let trackId = "hits:\(program.id)"
        let quality = settings.onlineQuality
        let qualityTag = playbackEngine.cacheQualityTag
        let trackKey = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: qualityTag)

        // 1. 0ms cache-first hit when prewarmed onto local disk!
        if !bypassCache, audioCache.cachedEntry(forKey: trackKey) != nil {
            radioIsResolving = false
            let cover = resolvedOnlineCovers[trackId] ?? program.coverUrl
            let clampedOffsetMs: Int64 = program.durationMs > 2_000
                ? min(max(0, startOffsetMs), program.durationMs - 2_000)
                : max(0, startOffsetMs)
            let cachedTrack = PlaybackTrack(
                id: trackId,
                title: program.title,
                artist: program.artist,
                album: program.album.isEmpty ? activeRadioChannel.localizedName() : program.album,
                uri: "online://hits/\(urlEncodeQueryComponent(program.id))",
                artworkUri: cover,
                durationMs: program.durationMs,
                isLocal: false,
                provider: program.provider
            )
            playbackEngine.playStream(track: cachedTrack, offsetMs: clampedOffsetMs, headers: [:])
            publishRadioSnapshot(now: Date())
            return
        }

        radioIsResolving = true
        if !radioState.buffering {
            var next = radioState
            next.buffering = true
            radioState = next
        }

        let resolverRef = playbackResolver
        let albumFallback = activeRadioChannel.localizedName()
        let isOverride = (radioOverrideProgram?.id == program.id)

        radioResolveTask = Task { [weak self] in
            guard let self else { return }
            let resolvedURL: String
            var headers: [String: String] = [:]
            var resolvedCover = self.resolvedOnlineCovers[trackId] ?? program.coverUrl
            var resolvedDuration = program.durationMs
            var resolvedProvider = program.provider

            if !bypassCache,
               let direct = program.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               isPublicMediaStreamURL(direct),
               !OnlinePlaybackResolver.isSlowOverseasMediaURL(direct) {
                resolvedURL = direct
            } else {
                let lookupTrack = Self.radioResolutionTrack(for: program, ignoreDirectURL: bypassCache)
                let res = await resolverRef.resolve(track: lookupTrack, quality: quality)
                guard !Task.isCancelled, self.isRadioActive, self.radioSessionToken == token else { return }
                guard let res, !res.playbackUrl.lowercased().hasPrefix("applemusic://") else {
                    self.radioIsResolving = false
                    self.autoSkipFailedRadioProgram(program, token: token)
                    return
                }
                resolvedURL = res.playbackUrl
                headers = res.headers
                if let cov = res.coverUrl, !cov.isEmpty {
                    resolvedCover = cov
                    self.recordResolvedOnlineCover(cov, for: trackId)
                }
                if resolvedDuration <= 0, let dur = res.durationMs {
                    resolvedDuration = dur
                }
                resolvedProvider = res.provider
            }

            guard !Task.isCancelled, self.isRadioActive, self.radioSessionToken == token else { return }
            self.radioIsResolving = false

            let effectiveOffsetMs: Int64 = isOverride
                ? 0
                : Self.clampedRadioLiveOffsetMs(for: program, now: Date())
            let track = PlaybackTrack(
                id: trackId,
                title: program.title,
                artist: program.artist,
                album: program.album.isEmpty ? albumFallback : program.album,
                uri: resolvedURL,
                artworkUri: resolvedCover,
                durationMs: resolvedDuration,
                isLocal: false,
                provider: resolvedProvider,
                headers: headers
            )
            self.playbackEngine.playStream(track: track, offsetMs: effectiveOffsetMs, headers: headers)
            self.publishRadioSnapshot(now: Date())
        }
    }

    private func handleRadioPlaybackFailure(forTrackId trackId: String) {
        guard isRadioActive, trackId.hasPrefix("hits:") else { return }
        guard let program = radioActiveProgram, "hits:\(program.id)" == trackId else { return }

        let token = radioSessionToken
        let qualityTag = playbackEngine.cacheQualityTag
        let trackKey = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: qualityTag)
        let hadCachedEntry = audioCache.cachedEntry(forKey: trackKey) != nil

        // Evict any corrupt cached file and retry ONCE cleanly before skipping forward.
        if hadCachedEntry && radioRetriedProgramIds.insert(program.id).inserted {
            audioCache.evict(key: trackKey)
            if let concrete = playbackResolver as? OnlinePlaybackResolver,
               let failedUri = playbackEngine.state.currentTrack?.uri {
                concrete.invalidateCache(for: failedUri)
            }
            beginPlayingRadioProgram(program, startOffsetMs: 0, bypassCache: true)
            return
        }

        if let concrete = playbackResolver as? OnlinePlaybackResolver,
           let failedUri = playbackEngine.state.currentTrack?.uri {
            concrete.invalidateCache(for: failedUri)
        }
        autoSkipFailedRadioProgram(program, token: token)
    }

    private func autoSkipFailedRadioProgram(_ failedProgram: HitsProgram, token: Int) {
        guard isRadioActive, token == radioSessionToken else { return }
        radioFailedProgramIds.insert(failedProgram.id)

        guard let schedule = radioSchedule,
              let nextProgram = PrismRadioSkipPolicy.nextPlayableProgram(
                after: failedProgram,
                in: schedule.programs,
                failedIds: radioFailedProgramIds,
                consecutiveSkips: radioConsecutiveSkips,
                maxSkips: Self.maxConsecutiveRadioSkips
              ) else {
            radioConsecutiveSkips = Self.maxConsecutiveRadioSkips + 1
            radioIsResolving = false
            if playbackEngine.state.currentTrack?.id.hasPrefix("hits:") == true {
                playbackEngine.pause()
            }
            publishRadioSnapshot(now: Date())
            return
        }

        radioConsecutiveSkips += 1
        radioIsResolving = true
        radioSkipTask?.cancel()
        radioSkipTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard let self, !Task.isCancelled, self.isRadioActive, self.radioSessionToken == token else { return }
            self.radioOverrideProgram = nextProgram
            self.radioOverrideStartedAt = Date()
            self.radioPlayingSlotKey = "\(self.radioActiveChannelId):\(nextProgram.id)"
            self.publishRadioSnapshot(now: Date())
            self.beginPlayingRadioProgram(nextProgram, startOffsetMs: 0, bypassCache: false)
        }
    }

    private func prewarmUpcomingRadioPrograms(after currentProgram: HitsProgram?, in schedule: HitsSchedule) {
        guard settings.onlineMaterialsEnabled, !schedule.programs.isEmpty else { return }

        var targets: [HitsProgram] = []
        if let currentProgram {
            targets.append(currentProgram)
            if let idx = schedule.programs.firstIndex(where: { $0.id == currentProgram.id }) {
                for offset in 1...2 where schedule.programs.count > offset {
                    targets.append(schedule.programs[(idx + offset) % schedule.programs.count])
                }
            }
        } else {
            targets.append(contentsOf: schedule.programs.prefix(2))
        }

        // 1. Warm HD covers via requestOnlineCoverFallback at most once per program (zero 1s retry loop when offline/missed).
        for prog in targets {
            let trackId = "hits:\(prog.id)"
            if resolvedOnlineCovers[trackId] == nil && prog.coverUrl == nil && radioCoverAttemptedIds.insert(trackId).inserted {
                requestOnlineCoverFallback(for: Self.radioResolutionTrack(for: prog, ignoreDirectURL: true))
            }
        }
        if radioCoverAttemptedIds.count > 64 {
            radioCoverAttemptedIds = Set(targets.map { "hits:\($0.id)" })
        }

        // 2. When actively playing Radio, silently pre-resolve & pre-cache audio for the next 1–2 upcoming programs.
        guard isRadioActive else { return }
        let upcomingOnly = currentProgram != nil ? Array(targets.dropFirst()) : targets
        guard !upcomingOnly.isEmpty else { return }

        let quality = settings.onlineQuality
        let qualityTag = playbackEngine.cacheQualityTag
        var toPrewarm: [HitsProgram] = []
        for prog in upcomingOnly {
            let key = "\(prog.id)|\(qualityTag)"
            if radioPrewarmedKeys.insert(key).inserted {
                toPrewarm.append(prog)
            }
        }
        if radioPrewarmedKeys.count > 32 {
            radioPrewarmedKeys = Set(upcomingOnly.map { "\($0.id)|\(qualityTag)" })
        }
        guard !toPrewarm.isEmpty else { return }

        let programsToPrewarm = toPrewarm
        let resolverRef = playbackResolver
        let cacheRef = audioCache
        radioPrewarmTask?.cancel()
        radioPrewarmTask = Task.detached(priority: .utility) { [weak self] in
            for prog in programsToPrewarm {
                if Task.isCancelled { return }
                let trackId = "hits:\(prog.id)"
                let trackKey = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: qualityTag)
                if cacheRef.cachedEntry(forKey: trackKey) != nil { continue }
                let lookupTrack = Self.radioResolutionTrack(for: prog, ignoreDirectURL: false)
                guard let res = await resolverRef.resolve(track: lookupTrack, quality: quality),
                      !Task.isCancelled,
                      !res.playbackUrl.lowercased().hasPrefix("applemusic://") else {
                    continue
                }
                if let cov = res.coverUrl, !cov.isEmpty {
                    await MainActor.run { [weak self] in
                        self?.recordResolvedOnlineCover(cov, for: trackId)
                    }
                }
                if let streamURL = URL(string: res.playbackUrl) {
                    _ = await cacheRef.precache(
                        url: streamURL,
                        headers: res.headers,
                        trackKey: trackKey,
                        expectedDurationMs: prog.durationMs > 0 ? prog.durationMs : (res.durationMs ?? 0),
                        fileExtension: nil
                    )
                }
            }
        }
    }

    // MARK: - Online Music Sources Manager (GDStudio / MusicSources / LX JS)

    public func toggleSourceGroup(id: String) {
        musicSourcesStore.toggleGroup(id: id)
        sourceGroups = musicSourcesStore.groups
    }

    public func removeSourceGroup(id: String) {
        guard musicSourcesStore.removeGroup(id: id) else { return }
        sourceGroups = musicSourcesStore.groups
        sourceCheckResults.removeValue(forKey: id)
        showNotice(PrismL10n.tr("已删除音源", "Source removed"))
    }

    public func importSourceFile(url: URL) async {
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }.value
            let group = try await playbackResolver.importSource(data: data, subscriptionUrl: nil)
            sourceGroups = musicSourcesStore.groups
            showNotice(PrismL10n.tr("已导入音源「\(group.name)」", "Imported source \"\(group.name)\""))
        } catch {
            showNotice(PrismL10n.tr("音源导入失败：\(error.localizedDescription)", "Source import failed: \(error.localizedDescription)"))
        }
    }

    public func subscribeSource(urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https" else {
            showNotice(PrismL10n.tr("请输入有效的 HTTPS 音源订阅链接", "Enter a valid HTTPS source subscription URL"))
            return
        }
        do {
            let group = try await playbackResolver.subscribeSource(url: url)
            sourceGroups = musicSourcesStore.groups
            showNotice(PrismL10n.tr("已订阅音源「\(group.name)」", "Subscribed to \"\(group.name)\""))
        } catch {
            showNotice(PrismL10n.tr("音源订阅失败：\(error.localizedDescription)", "Subscription failed: \(error.localizedDescription)"))
        }
    }

    public func testSourceGroup(_ group: SourceGroup) async {
        testingSourceGroupIds.insert(group.id)
        defer { testingSourceGroupIds.remove(group.id) }
        let currentOnline = playbackState.currentTrack.flatMap { $0.isLocal ? nil : $0.toCatalogTrack() }
        let result = await playbackResolver.checkSourceGroup(group, sampleTrack: currentOnline)
        sourceCheckResults[group.id] = result
    }

    public func testAllSourceGroups() async {
        guard !isTestingAllSources, !sourceGroups.isEmpty else { return }
        isTestingAllSources = true
        let allIds = Set(sourceGroups.map(\.id))
        testingSourceGroupIds.formUnion(allIds)
        defer {
            testingSourceGroupIds.subtract(allIds)
            isTestingAllSources = false
        }
        let currentOnline = playbackState.currentTrack.flatMap { $0.isLocal ? nil : $0.toCatalogTrack() }
        let results = await playbackResolver.checkAllSources(sampleTrack: currentOnline)
        for (id, result) in results {
            sourceCheckResults[id] = result
        }
        let okCount = results.values.filter(\.isSuccess).count
        showNotice(
            PrismL10n.tr(
                "测速完成：\(okCount)/\(results.count) 个音源可用",
                "Speed test complete: \(okCount)/\(results.count) sources ready"
            )
        )
    }
}

private final class LockedRuntimePreferencesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _quality: OnlineQualityPreference
    private var _lyricPrefs: LyricSourcePreferences
    private var _appleMusicFallbackEnabled: Bool

    init(
        quality: OnlineQualityPreference,
        lyricPrefs: LyricSourcePreferences,
        appleMusicFallbackEnabled: Bool = false
    ) {
        self._quality = quality
        self._lyricPrefs = lyricPrefs
        self._appleMusicFallbackEnabled = appleMusicFallbackEnabled
    }

    var quality: OnlineQualityPreference {
        lock.withLock { _quality }
    }

    var lyricPrefs: LyricSourcePreferences {
        lock.withLock { _lyricPrefs }
    }

    var appleMusicFallbackEnabled: Bool {
        lock.withLock { _appleMusicFallbackEnabled }
    }

    func update(
        quality: OnlineQualityPreference,
        lyricPrefs: LyricSourcePreferences,
        appleMusicFallbackEnabled: Bool
    ) {
        lock.withLock {
            _quality = quality
            _lyricPrefs = lyricPrefs
            _appleMusicFallbackEnabled = appleMusicFallbackEnabled
        }
    }
}
