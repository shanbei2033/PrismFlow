import Combine
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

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

    @Published public var selectedPage: PrismPage = .home
    @Published public var isFullPlayPresented: Bool = false
    @Published public var activeSheet: PrismActiveSheet?
    @Published public var notice: String?
    @Published public var netEaseAccount: NetEaseAccountSnapshot = .disconnected
    @Published public var equalizerState: EqualizerState = .default
    @Published public private(set) var lastTrackTransitionDirection: TrackTransitionDirection = .neutral
    @Published public private(set) var trackTransitionSerial: Int = 0

    // MARK: Settings & Sources

    @Published public var settings: AppSettings
    @Published public var sourceGroups: [SourceGroup] = []
    @Published public var sourceCheckResults: [String: SourceCheckResult] = [:]
    @Published public var testingSourceGroupIds: Set<String> = []
    @Published public var isTestingAllSources: Bool = false
    @Published public var resolvedOnlineCovers: [String: String] = [:]
    @Published public var cacheUsageText: String = ""

    // MARK: Local Library & Collections

    @Published public var snapshot: CatalogSnapshot = CatalogSnapshot() {
        didSet { rebuildDerivedGroups() }
    }
    @Published public private(set) var artistGroups: [ArtistGroup] = []
    @Published public private(set) var albumGroups: [AlbumGroup] = []
    @Published public var sources: [CatalogSource] = []
    @Published public var playlists: [SavedPlaylist] = []
    @Published public var favoriteIdsVersion: Int = 0
    @Published public var recentTracks: [CatalogTrack] = []
    @Published public var isImporting: Bool = false
    @Published public var enrichmentStatus: EnrichmentStatus = .idle
    @Published public var artworkRevision: Int = 0

    // MARK: Artists & Portraits

    @Published public var artistPortraits: [String: String] = [:] {
        didSet { rebuildDerivedGroups() }
    }
    @Published public var portraitRevision: Int = 0
    @Published public var isRefreshingPortraits: Bool = false

    // MARK: Home Discovery & Online Search

    @Published public var homeFeed: PublicHomeFeed?
    @Published public var dailyAlbum: DailyAlbumEdition?
    @Published public var recommendations: [CatalogTrack] = []
    @Published public var recommendationsFromLibrary: Bool = false
    @Published public var homeLoading: Bool = false
    @Published public var homeMessage: String?

    @Published public var onlineSearchResults: [CatalogTrack] = []
    @Published public var isSearchingOnline: Bool = false
    @Published public var resolvingTrackId: String?

    // MARK: Playback & Lyrics

    @Published public var playbackState: PlaybackState = PlaybackState()
    @Published public var availableOutputs: [AudioOutputRoute] = []
    @Published public var fullPlayArtworkImage: UIImage?
    @Published public private(set) var fullPlayArtworkTrackId: String?
    @Published public var fullPlayMesh: PrismFlowMesh = PrismFlowMesh.fallback(seed: "PrismFlow")

    @Published public var lyrics: [TimedLyric] = []
    @Published public var plainLyrics: [String] = []
    @Published public var lyricCredit: OnlineLyricCredit?
    @Published public var lyricAvailability: LyricAvailability = .idle
    @Published public var onlineLyricsLoading: Bool = false

    // MARK: HITS Live Radio

    @Published public var radioState: RadioState = RadioState()

    // MARK: Internal Tasks & Subscriptions

    private var cancellables = Set<AnyCancellable>()
    private let enrichmentQueue: MetadataEnrichmentQueue
    private var visibleLibraryIds: [String] = []
    private var lyricsTask: Task<Void, Never>?
    private var onlineSearchTask: Task<Void, Never>?
    private var fullPlayArtTask: Task<Void, Never>?
    private var radioTickerTask: Task<Void, Never>?
    private var isRadioViewVisible: Bool = false
    private var homeCoverWarmTask: Task<Void, Never>?
    private var dailyAlbumWarmTask: Task<Void, Never>?
    private var portraitTasks: [String: Task<Void, Never>] = [:]
    private var coverFallbackInFlight = Set<String>()
    private var lastLyricsTrackId: String?
    private var lastArtworkKey: String?
    private var pendingTransitionDirection: TrackTransitionDirection?
    private var eqPersistTask: Task<Void, Never>?
    private var noticeDismissTask: Task<Void, Never>?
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

        self.settings = settingsStore.settings
        self.equalizerState = equalizerStore.state
        self.netEaseAccount = netEaseAccountService.snapshot
        OnlineMaterialsPolicy.setEnabled(settingsStore.settings.onlineMaterialsEnabled)
        playbackEngine.applyEqualizer(enabled: equalizerStore.state.enabled, gains: equalizerStore.state.gains)
        self.progressState = PlaybackProgressState(engine: playbackEngine)
        self.enrichmentQueue = MetadataEnrichmentQueue(
            repository: (metadataService as? TitleMetadataRepository) ?? TitleMetadataRepository.shared
        )
        self.sourceGroups = musicSourcesStore.groups
        self.playlists = collectionsStore.playlists
        self.recentTracks = collectionsStore.recentTracks
        self.playbackState = playbackEngine.state
        self.availableOutputs = playbackEngine.availableOutputs
        self.cacheUsageText = ""

        bindPublishers()
        bindEnrichmentQueue()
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
                // Enriched tracks get a unique file:// artworkUri; do NOT bump artworkRevision globally
                // or every visible ArtworkImageView across all tabs would bust NSCache and restart tasks!
                self.applyOverrideToState(trackId: trackId, retriggerLyricsIfCurrent: true)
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
                let onlineChanged = self.settings.onlineMaterialsEnabled != updated.onlineMaterialsEnabled
                let cacheLimitChanged = self.settings.audioCacheLimitGB != updated.audioCacheLimitGB
                self.settings = updated
                if onlineChanged {
                    OnlineMaterialsPolicy.setEnabled(updated.onlineMaterialsEnabled)
                }
                if cacheLimitChanged {
                    let bytes = Int64(updated.audioCacheLimitGB * 1024 * 1024 * 1024)
                    let cache = self.audioCache
                    Task.detached(priority: .utility) { [weak self] in
                        cache.limitBytes = bytes
                        let usage = cache.formattedUsageText()
                        await MainActor.run { [weak self] in
                            self?.cacheUsageText = usage
                        }
                    }
                }
                if onlineChanged && updated.onlineMaterialsEnabled {
                    Task { await self.refreshHome(explicitRetry: false) }
                    if updated.autoEnrichmentEnabled {
                        self.syncEnrichmentQueueCatalog(autoStart: true)
                    }
                } else if onlineChanged && !updated.onlineMaterialsEnabled {
                    self.enrichmentQueue.stop()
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
                self?.netEaseAccount = updated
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

        playbackEngine.statePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                guard let self else { return }
                let previousTrackId = self.playbackState.currentTrack?.id
                let previousArtUri = self.playbackState.currentTrack?.artworkUri
                let previousIndex = self.playbackState.currentIndex
                self.playbackState = updated
                self.availableOutputs = self.playbackEngine.availableOutputs

                let current = updated.currentTrack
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
                }
                if current?.id != previousTrackId || current?.artworkUri != previousArtUri {
                    self.refreshFullPlayArtwork(for: current)
                }
                if current?.id != previousTrackId {
                    if let current {
                        self.collectionsStore.recordRecent(current.toCatalogTrack())
                        self.recentTracks = self.collectionsStore.recentTracks
                        self.enrichmentQueue.prioritize(currentId: current.id, visibleIds: self.visibleLibraryIds)
                    }
                    self.loadLyricsForCurrentTrack(forceOnline: false)
                    let nextIndex = updated.currentIndex + 1
                    let prevIndex = updated.currentIndex - 1
                    var adjacentArtworkUris: [String] = []
                    if nextIndex >= 0 && nextIndex < updated.queue.count {
                        let nextItem = updated.queue[nextIndex]
                        if let art = nextItem.artworkUri, !art.isEmpty {
                            adjacentArtworkUris.append(art)
                        }
                        let nextTrack = nextItem.toCatalogTrack()
                        if !nextTrack.isLocal {
                            self.prefetchOnlineTracks([nextTrack])
                        }
                    }
                    if prevIndex >= 0 && prevIndex < updated.queue.count {
                        if let art = updated.queue[prevIndex].artworkUri, !art.isEmpty {
                            adjacentArtworkUris.append(art)
                        }
                    }
                    if !adjacentArtworkUris.isEmpty {
                        let urisToPreload = adjacentArtworkUris
                        let rev = self.artworkRevision
                        let onlineAllowed = self.settings.onlineMaterialsEnabled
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
                if let current, updated.durationMs > 0 {
                    self.enrichmentQueue.notifyDurationDiscovered(trackId: current.id, durationMs: updated.durationMs)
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
            let usage = cache.formattedUsageText()
            await MainActor.run { [weak self] in
                self?.cacheUsageText = usage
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
            let lang = PrismL10n.isChinese ? "zh-Hans" : "en-US"
            let cachedFeed = await Task.detached(priority: .userInitiated) {
                PublicHomeRepository.shared.cachedHomeFeedSync(language: lang)
            }.value
            if let cachedFeed {
                applyHomeFeed(cachedFeed)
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

    public var favoriteTracks: [CatalogTrack] {
        _ = favoriteIdsVersion
        return collectionsStore.resolvedFavoriteTracks(library: snapshot.tracks, online: onlineTracksPool)
    }

    public func isFavorite(_ trackId: String) -> Bool {
        _ = favoriteIdsVersion
        return collectionsStore.isFavorite(trackId)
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
                portraitUri: portraits[key] ?? ArtistPortraitRepository.shared.cachedPortraitURIStringSync(for: entry.name),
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
        settingsStore.update(transform)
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

    public func setCacheLimit(gb: Double) {
        let clamped = min(max(gb, 0.25), 16.0)
        settingsStore.update { $0.audioCacheLimitGB = clamped }
        let bytes = Int64(clamped * 1024 * 1024 * 1024)
        let cache = audioCache
        Task.detached(priority: .utility) { [weak self] in
            cache.limitBytes = bytes
            cache.pruneToBudget()
            let usage = cache.formattedUsageText()
            await MainActor.run { [weak self] in
                self?.cacheUsageText = usage
            }
        }
        showNotice(PrismL10n.tr("缓存上限已更新", "Cache limit updated"))
    }

    public func clearAudioCache() {
        let cache = audioCache
        Task.detached(priority: .utility) { [weak self] in
            cache.clearAll()
            let usage = cache.formattedUsageText()
            await MainActor.run { [weak self] in
                self?.cacheUsageText = usage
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
        let updated = await catalogRepository.removeTrack(id: track.id)
        snapshot = applyOverrides(to: updated)
        showNotice(PrismL10n.tr("已从曲库移除", "Removed from library"))
    }

    // MARK: - Playback & Online Stream Resolution (NO "仅曲目信息" Dead Ends!)

    private static func isDirectlyPlayableURI(_ uri: String?) -> Bool {
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("online://") { return false }
        return lower.hasPrefix("file://") || lower.hasPrefix("https://") || lower.hasPrefix("http://") || raw.hasPrefix("/")
    }

    public func playTrack(_ track: CatalogTrack, inContext context: [CatalogTrack] = []) {
        if Self.isDirectlyPlayableURI(track.playbackUri), let playable = PlaybackTrack(catalogTrack: track) {
            let queueTracks: [PlaybackTrack]
            let startIdx: Int
            if !context.isEmpty {
                let playableContext = context
                    .filter { Self.isDirectlyPlayableURI($0.playbackUri) }
                    .compactMap { PlaybackTrack(catalogTrack: $0) }
                if let idx = playableContext.firstIndex(where: { $0.id == playable.id }) {
                    queueTracks = playableContext
                    startIdx = idx
                } else {
                    queueTracks = [playable]
                    startIdx = 0
                }
            } else {
                queueTracks = [playable]
                startIdx = 0
            }
            stopRadioIfActive()
            playbackEngine.playQueue(queueTracks, startIndex: startIdx, autoPlay: true)
            return
        }

        // Resolve online track on-demand via OnlinePlaybackResolver (GDStudio / MusicSources / LX JS / Audius).
        Task { await resolveAndPlayOnlineTrack(track, context: context) }
    }

    public func playAll(_ tracks: [CatalogTrack]) {
        guard let first = tracks.first else { return }
        let directPlayable = tracks
            .filter { Self.isDirectlyPlayableURI($0.playbackUri) }
            .compactMap { PlaybackTrack(catalogTrack: $0) }
        if !directPlayable.isEmpty && Self.isDirectlyPlayableURI(first.playbackUri) {
            stopRadioIfActive()
            playbackEngine.playQueue(directPlayable, startIndex: 0, autoPlay: true)
        } else {
            playTrack(first, inContext: tracks)
        }
    }

    private func resolveAndPlayOnlineTrack(_ track: CatalogTrack, context: [CatalogTrack]) async {
        guard settings.onlineMaterialsEnabled else {
            if let localMatch = findMatchingLocalTrack(for: track) {
                playTrack(localMatch)
            } else {
                showNotice(PrismL10n.tr("请先在设置中开启在线资料", "Enable online materials in Settings first"))
            }
            return
        }

        resolvingTrackId = track.id
        defer { if resolvingTrackId == track.id { resolvingTrackId = nil } }

        // 1. Primary resolver: races GDStudio, built-in MusicSources, enabled LX scripts, Audius.
        if let resolution = await playbackResolver.resolve(track: track, quality: settings.onlineQuality) {
            var enriched = track
            enriched.playbackUri = resolution.playbackUrl
            if (enriched.artworkUri?.isEmpty ?? true), let cover = resolution.coverUrl {
                enriched.artworkUri = cover
            }
            if enriched.durationMs <= 0, let dur = resolution.durationMs {
                enriched.durationMs = dur
            }
            if var playable = PlaybackTrack(catalogTrack: enriched) {
                playable.headers = resolution.headers
                stopRadioIfActive()
                let otherPlayable = context.compactMap { item -> PlaybackTrack? in
                    if item.id == enriched.id { return playable }
                    guard Self.isDirectlyPlayableURI(item.playbackUri) else { return nil }
                    return PlaybackTrack(catalogTrack: item)
                }
                if let idx = otherPlayable.firstIndex(where: { $0.id == playable.id }) {
                    playbackEngine.playQueue(otherPlayable, startIndex: idx, autoPlay: true)
                } else {
                    playbackEngine.play(track: playable)
                }
                return
            }
        }

        // 2. Local library fallback if track already exists locally (avoid re-invoking OnlinePlaybackResolver twice).
        if let localMatch = findMatchingLocalTrack(for: track) {
            playTrack(localMatch)
            return
        }

        diagnosticsStore.record(.mediaUnavailable)
        showNotice(PrismL10n.tr("暂时未能解析音源，可在「音源管理」切换或导入音源", "Could not resolve audio stream. Try switching sources in Online Sources."))
    }

    private func findMatchingLocalTrack(for remote: CatalogTrack) -> CatalogTrack? {
        let titleKey = remote.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artistKey = remote.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot.tracks.first { local in
            Self.isDirectlyPlayableURI(local.playbackUri)
                && local.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == titleKey
                && (artistKey.isEmpty || local.artist.lowercased().contains(artistKey))
        }
    }

    public func togglePlayPause() {
        playbackEngine.togglePlayPause()
    }

    public func nextTrack() {
        pendingTransitionDirection = .forward
        playbackEngine.next()
    }

    public func previousTrack() {
        pendingTransitionDirection = .backward
        playbackEngine.previous()
    }

    public func playQueueIndex(_ index: Int) {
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
        playbackEngine.seek(to: ms)
    }

    public func cyclePlaybackMode() {
        playbackEngine.cyclePlaybackMode()
    }

    public func playNext(_ track: CatalogTrack) {
        if Self.isDirectlyPlayableURI(track.playbackUri), let playable = PlaybackTrack(catalogTrack: track) {
            playbackEngine.playNext(playable)
            showNotice(PrismL10n.tr("已设为下一首播放", "Set to play next"))
        } else {
            Task {
                if let res = await playbackResolver.resolve(track: track, quality: settings.onlineQuality) {
                    var resolved = track
                    resolved.playbackUri = res.playbackUrl
                    if var p = PlaybackTrack(catalogTrack: resolved) {
                        p.headers = res.headers
                        playbackEngine.playNext(p)
                        showNotice(PrismL10n.tr("已设为下一首播放", "Set to play next"))
                    }
                }
            }
        }
    }

    public func addToQueue(_ track: CatalogTrack) {
        if Self.isDirectlyPlayableURI(track.playbackUri), let playable = PlaybackTrack(catalogTrack: track) {
            playbackEngine.addToQueue(playable)
            showNotice(PrismL10n.tr("已添加到播放队列", "Added to queue"))
        } else {
            Task {
                if let res = await playbackResolver.resolve(track: track, quality: settings.onlineQuality) {
                    var resolved = track
                    resolved.playbackUri = res.playbackUrl
                    if var p = PlaybackTrack(catalogTrack: resolved) {
                        p.headers = res.headers
                        playbackEngine.addToQueue(p)
                        showNotice(PrismL10n.tr("已添加到播放队列", "Added to queue"))
                    }
                }
            }
        }
    }

    public func retryCurrentPlayback() {
        guard let current = playbackState.currentTrack else { return }
        playbackEngine.play(track: current)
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
        collectionsStore.resolveEntries(for: playlist, local: snapshot.tracks, online: onlineTracksPool)
    }

    public func collageArtwork(for playlist: SavedPlaylist) -> [String?] {
        collectionsStore.resolveCollageArtwork(for: playlist, local: snapshot.tracks, online: onlineTracksPool)
    }

    private var onlineTracksPool: [CatalogTrack] {
        var pool = onlineSearchResults
        if let trending = homeFeed?.trending?.tracks { pool.append(contentsOf: trending) }
        if let channels = homeFeed?.channels {
            for s in channels { pool.append(contentsOf: s.tracks) }
        }
        if let explore = homeFeed?.explore {
            for s in explore { pool.append(contentsOf: s.tracks) }
        }
        if let daily = dailyAlbum?.tracks { pool.append(contentsOf: daily) }
        return pool
    }

    private func syncCollectionsState() {
        playlists = collectionsStore.playlists
        recentTracks = collectionsStore.recentTracks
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
        let lang = PrismL10n.isChinese ? "zh-Hans" : "en-US"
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
        let seeds = recentTracks + favoriteTracks + Array(snapshot.tracks.prefix(40))
        var picks = feed.recommendFrom(seeds: seeds, limit: 20)
        if !picks.isEmpty {
            recommendationsFromLibrary = true
        } else {
            recommendationsFromLibrary = false
            var fallback: [CatalogTrack] = []
            if let trending = feed.trending?.tracks { fallback.append(contentsOf: trending) }
            for section in feed.channels + feed.explore {
                fallback.append(contentsOf: section.tracks.prefix(4))
            }
            picks = fallback
        }
        if shuffle { picks.shuffle() }
        recommendations = Array(picks.prefix(10))
        if warmCovers {
            warmRecommendationCovers()
        }
    }

    private func applyHomeFeed(_ feed: PublicHomeFeed) {
        homeFeed = feed
        rebuildRecommendations(from: feed, shuffle: false, warmCovers: false)
        // Pre-warm persisted RemoteCovers for Trends & Rails immediately so Home renders with zero flash
        var cachedCoverUris: [String] = []
        if let lead = feed.trending?.tracks.prefix(4) {
            cachedCoverUris.append(contentsOf: lead.compactMap { resolvedOnlineCover(for: $0) })
        }
        let lang = PrismL10n.isChinese ? "zh-Hans" : "en-US"
        let rails = feed.distinctRails(language: lang)
        for s in rails.channels + rails.explore {
            if let art = s.tracks.first.flatMap({ resolvedOnlineCover(for: $0) }) {
                cachedCoverUris.append(art)
            }
        }
        if !cachedCoverUris.isEmpty {
            PrismArtworkLoader.shared.preloadLocalFilesIntoMemory(uris: cachedCoverUris, targetPixelSize: 640, revision: 0)
        }
        if let trendingTracks = feed.trending?.tracks {
            prefetchOnlineTracks(Array(trendingTracks.prefix(4)))
        }
        if !recommendations.isEmpty {
            prefetchOnlineTracks(Array(recommendations.prefix(3)))
        }
        warmHomeCovers(for: feed, dailyAlbum: dailyAlbum)
    }

    private func warmRecommendationCovers() {
        guard settings.onlineMaterialsEnabled else { return }
        for track in recommendations.prefix(10) {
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
    private func warmHomeCovers(for feed: PublicHomeFeed, dailyAlbum: DailyAlbumEdition?) {
        guard settings.onlineMaterialsEnabled else { return }
        let lang = PrismL10n.isChinese ? "zh-Hans" : "en-US"
        let rails = feed.distinctRails(language: lang)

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
        for section in rails.channels {
            inspectSection(section.tracks)
        }
        for section in rails.explore {
            inspectSection(section.tracks)
        }
        for track in recommendations.prefix(10) where !track.isLocal {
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
                        self?.resolvedOnlineCovers[trackId] = resolved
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
                self.resolvedOnlineCovers[track.id] = resolved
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
                    self.resolvedOnlineCovers[track.id] = resolved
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
                guard let self else { return }
                var next = self.artistPortraits
                for (key, uri) in resolvedMapped {
                    next[key] = uri
                }
                self.artistPortraits = next
            }
        }
    }

    // MARK: - Persistent 5-Worker Priority Metadata Enrichment Queue (Never Cancels on Scroll!)

    private func syncEnrichmentQueueCatalog(autoStart: Bool) {
        enrichmentQueue.updateCatalog(
            tracks: snapshot.tracks,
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
        var updated = raw
        updated.tracks = raw.tracks.map { overridesStore.apply(to: $0) }
        return updated
    }

    private func applyOverrideToState(trackId: String, retriggerLyricsIfCurrent: Bool) {
        if let idx = snapshot.tracks.firstIndex(where: { $0.id == trackId }) {
            let updated = overridesStore.apply(to: snapshot.tracks[idx])
            snapshot.tracks[idx] = updated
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

    public func ensureArtistPortrait(artistName: String) {
        let key = Self.artistKey(artistName)
        guard portraitTasks[key] == nil else { return }
        portraitTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { self.portraitTasks[key] = nil }
            if let cached = await self.portraitService.cachedPortraitURL(for: artistName) {
                self.artistPortraits[key] = cached
                return
            }
            guard self.settings.onlineMaterialsEnabled else { return }
            if let fetched = await self.portraitService.fetchPortrait(for: artistName, forceRefresh: false) {
                self.artistPortraits[key] = fetched
            }
        }
    }

    public func refreshVisibleArtistPortraits(_ artistNames: [String]) async {
        guard !artistNames.isEmpty else { return }
        isRefreshingPortraits = true
        defer { isRefreshingPortraits = false }

        let refreshed = await portraitService.resetBackoffAndRefresh(artists: artistNames)
        for (artist, uri) in refreshed {
            artistPortraits[Self.artistKey(artist)] = uri
        }
        PrismArtworkLoader.shared.clearMemoryCache()
        portraitRevision += 1
        showNotice(PrismL10n.tr("已刷新艺人头像", "Refreshed artist portraits"))
    }

    public func saveManualArtistPortrait(candidate: ArtistPortraitCandidate, for artistName: String) async {
        let key = Self.artistKey(artistName)
        do {
            let storedURI = try await ArtistPortraitRepository.shared.replaceFromCandidate(candidate, for: artistName)
            artistPortraits[key] = storedURI
            PrismArtworkLoader.shared.clearMemoryCache()
            portraitRevision += 1
            showNotice(PrismL10n.tr("已保存艺人头像", "Artist portrait saved"))
        } catch {
            showNotice(PrismL10n.tr("保存头像失败，请重试", "Couldn't save portrait. Please try again."))
        }
    }

    public func saveManualArtistPortrait(photoData: Data, for artistName: String) {
        let key = Self.artistKey(artistName)
        do {
            let storedURI = try ArtistPortraitRepository.shared.replaceFromPhotoData(photoData, for: artistName)
            artistPortraits[key] = storedURI
            PrismArtworkLoader.shared.clearMemoryCache()
            portraitRevision += 1
            showNotice(PrismL10n.tr("已保存艺人头像", "Artist portrait saved"))
        } catch {
            showNotice(PrismL10n.tr("保存头像失败，请重试", "Couldn't save portrait. Please try again."))
        }
    }

    public func restoreAutomaticArtistPortrait(for artistName: String) {
        let key = Self.artistKey(artistName)
        ArtistPortraitRepository.shared.discardManual(for: artistName)
        artistPortraits.removeValue(forKey: key)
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
            fullPlayMesh = PrismFlowMesh.fallback(seed: "PrismFlow")
            lastArtworkKey = nil
            return
        }
        let key = "\(track.id)|\(track.artworkUri ?? "")|\(artworkRevision)"
        guard key != lastArtworkKey else { return }
        lastArtworkKey = key

        // Synchronously seed from O(1) NSCache (or clear stale previous-track image immediately!)
        // so track skips NEVER stamp Song A's cover onto Song B's Live Activity or In-App Island Pill!
        let memHit = PrismArtworkLoader.shared.cachedImageInMemory(
            uri: track.artworkUri,
            targetPixelSize: 512,
            revision: artworkRevision
        )
        fullPlayArtworkImage = memHit
        fullPlayArtworkTrackId = memHit != nil ? track.id : nil

        fullPlayArtTask?.cancel()
        let fallbackSeed = track.id
        fullPlayArtTask = Task { [weak self] in
            guard let self else { return }
            var loadedImage = await PrismArtworkLoader.shared.loadImage(
                uri: track.artworkUri,
                targetPixelSize: 1024,
                revision: self.artworkRevision,
                onlineAllowed: self.settings.onlineMaterialsEnabled
            )
            if loadedImage == nil && track.isLocal,
               let data = await self.catalogRepository.extractEmbeddedArtwork(for: track.toCatalogTrack()) {
                loadedImage = UIImage(data: data)
            }
            guard !Task.isCancelled else { return }
            self.fullPlayArtworkImage = loadedImage
            self.fullPlayArtworkTrackId = loadedImage != nil ? track.id : nil
            let mesh = await PrismArtworkLoader.shared.extractMesh(
                for: loadedImage,
                cacheIdentity: "\(fallbackSeed)|\(track.artworkUri ?? "")|\(self.artworkRevision)"
            )
            guard !Task.isCancelled else { return }
            self.fullPlayMesh = mesh
        }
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

    // MARK: - HITS Radio

    public func setRadioViewVisible(_ visible: Bool) {
        isRadioViewVisible = visible
        syncRadioTickerState()
    }

    public func refreshRadioSchedule(forceRefresh: Bool) async {
        guard settings.onlineMaterialsEnabled else {
            radioState.phase = .offline
            radioState.canStart = false
            return
        }
        radioState.phase = .loading
        if let schedule = await radioService.fetchSchedule(forceRefresh: forceRefresh) {
            radioState.schedule = schedule
            updateRadioPosition(now: Date())
            syncRadioTickerState()
        } else {
            radioState.phase = .error
            radioState.canStart = false
        }
    }

    public func startRadio() {
        guard let schedule = radioState.schedule else {
            Task {
                await refreshRadioSchedule(forceRefresh: true)
                if radioState.canStart { startRadio() }
            }
            return
        }
        let pos = schedule.position(at: Date())
        guard let program = pos.current, let audioUrl = program.audioUrl, !audioUrl.isEmpty else {
            radioState.phase = .unavailable
            return
        }
        radioState.active = true
        radioState.buffering = true
        updateRadioPosition(now: Date())
        startRadioTicker()

        if Self.isDirectlyPlayableURI(audioUrl) {
            let track = PlaybackTrack(
                id: "hits:\(program.id)",
                title: program.title,
                artist: program.artist,
                album: "HITS Radio",
                uri: audioUrl,
                artworkUri: program.coverUrl,
                durationMs: program.durationMs,
                isLocal: false,
                provider: program.provider
            )
            playbackEngine.playStream(track: track, offsetMs: pos.elapsedMs, headers: [:])
            diagnosticsStore.record(.radioStarted)
            return
        }

        // Resolve virtual online:// HITS program URI on-demand via OnlinePlaybackResolver
        let quality = settings.onlineQuality
        let programCatalogTrack = CatalogTrack(
            id: "hits:\(program.id)",
            title: program.title,
            artist: program.artist,
            album: program.album.isEmpty ? "HITS Radio" : program.album,
            durationMs: program.durationMs,
            artworkUri: program.coverUrl,
            playbackUri: audioUrl,
            provider: program.provider,
            providerTrackId: program.id,
            isLocal: false
        )
        Task { [weak self] in
            guard let self else { return }
            guard let resolution = await self.playbackResolver.resolve(track: programCatalogTrack, quality: quality) else {
                guard self.radioState.active else { return }
                self.radioState.active = false
                self.radioState.buffering = false
                self.radioState.phase = .unavailable
                self.showNotice(PrismL10n.tr("当前电台节目暂时没有可用音源", "No playable audio source for this broadcast"))
                return
            }
            guard self.radioState.active else { return }
            let freshPos = schedule.position(at: Date())
            let elapsedMs = freshPos.current?.id == program.id ? freshPos.elapsedMs : pos.elapsedMs
            let resolvedTrack = PlaybackTrack(
                id: "hits:\(program.id)",
                title: program.title,
                artist: program.artist,
                album: "HITS Radio",
                uri: resolution.playbackUrl,
                artworkUri: program.coverUrl ?? resolution.coverUrl,
                durationMs: program.durationMs > 0 ? program.durationMs : (resolution.durationMs ?? 0),
                isLocal: false,
                provider: resolution.provider,
                headers: resolution.headers
            )
            self.playbackEngine.playStream(track: resolvedTrack, offsetMs: elapsedMs, headers: resolution.headers)
            self.diagnosticsStore.record(.radioStarted)
        }
    }

    public func stopRadio() {
        guard radioState.active else { return }
        radioState.active = false
        radioState.buffering = false
        syncRadioTickerState()
        playbackEngine.stop()
        diagnosticsStore.record(.radioStopped)
    }

    private func stopRadioIfActive() {
        if radioState.active {
            radioState.active = false
            radioState.buffering = false
            syncRadioTickerState()
        }
    }

    private func syncRadioTickerState() {
        if (isRadioViewVisible || radioState.active) && radioState.schedule != nil {
            if radioTickerTask == nil {
                startRadioTicker()
            }
        } else {
            radioTickerTask?.cancel()
            radioTickerTask = nil
        }
    }

    private func startRadioTicker() {
        radioTickerTask?.cancel()
        radioTickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                guard self.isRadioViewVisible || self.radioState.active else {
                    self.radioTickerTask = nil
                    break
                }
                self.updateRadioPosition(now: Date())
            }
        }
    }

    private func updateRadioPosition(now: Date) {
        guard let schedule = radioState.schedule else { return }
        let pos = schedule.position(at: now)
        let newPhase: RadioPhase
        switch pos.status {
        case .live: newPhase = .live
        case .sourceUnavailable: newPhase = .unavailable
        case .standby: newPhase = .standby
        case .offAir: newPhase = .offAir
        case .scheduleExpired: newPhase = .expired
        case .playbackFailed: newPhase = .playbackFailed
        }
        let newTitle = pos.current?.title
        let newSubtitle = pos.current?.artist
        let newNextTitle = pos.next.map { "\($0.title) · \($0.artist)" }
        let newArtwork = pos.current?.coverUrl
        let newDuration = pos.current?.durationMs ?? 0
        let newCanStart = (pos.status == .live && pos.current?.audioUrl != nil)
        let newBuffering = radioState.active ? playbackState.isBuffering : false

        // Tick elapsedMs exclusively on RadioProgressState so the 5 mounted tabs NEVER re-render every 1s!
        if radioProgressState.elapsedMs != pos.elapsedMs { radioProgressState.elapsedMs = pos.elapsedMs }
        if radioProgressState.durationMs != newDuration { radioProgressState.durationMs = newDuration }

        // Only mutate PrismAppState.radioState when program metadata/phase actually changes!
        if radioState.phase != newPhase
            || radioState.title != newTitle
            || radioState.subtitle != newSubtitle
            || radioState.nextTitle != newNextTitle
            || radioState.artworkUri != newArtwork
            || radioState.durationMs != newDuration
            || radioState.canStart != newCanStart
            || radioState.buffering != newBuffering {
            var next = radioState
            next.phase = newPhase
            next.title = newTitle
            next.subtitle = newSubtitle
            next.nextTitle = newNextTitle
            next.artworkUri = newArtwork
            next.durationMs = newDuration
            next.canStart = newCanStart
            next.buffering = newBuffering
            radioState = next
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
