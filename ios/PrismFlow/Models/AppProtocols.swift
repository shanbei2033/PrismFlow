import Foundation
import Combine

// MARK: - Catalog & Metadata Core Protocols

public protocol CatalogProviderProtocol: Sendable {
    var id: String { get }
    func search(query: String) async -> [CatalogTrack]
    func playback(track: CatalogTrack) async -> ProviderPlaybackResult
}

public protocol MetadataOverridesStoreProtocol: AnyObject {
    func override(for trackId: String) -> TrackMetadataOverride?
    func allOverrides() -> [String: TrackMetadataOverride]
    func setManualMetadata(trackId: String, title: String?, artist: String?, album: String?)
    func setManualCover(trackId: String, coverUri: String?)
    func setAutoEnrichedMetadata(trackId: String, patch: TrackMetadataPatch)
    func setManualLyrics(trackId: String, content: String, sourceName: String)
    func clearManualLyrics(trackId: String)
    func clearAutoEnrichedKeepingManual()
    func removeOverride(for trackId: String)
    func apply(to track: CatalogTrack) -> CatalogTrack
}

public protocol LocalCatalogRepositoryProtocol: AnyObject {
    func loadSnapshot() async -> CatalogSnapshot
    func listSources() async -> [CatalogSource]
    func importURLs(_ urls: [URL]) async -> CatalogImportResult
    func rescanAll() async -> CatalogImportResult
    func removeSource(id: String) async -> CatalogSnapshot
    func removeTrack(id: String) async -> CatalogSnapshot
    func toggleFavorite(trackId: String) async -> CatalogSnapshot
    func readLocalLyrics(for track: CatalogTrack) async -> LocalLyricText
    func extractEmbeddedArtwork(for track: CatalogTrack) async -> Data?
    func clearAutoCachedArtworkKeepingManual() async
    func acquireScopedAccess(for url: URL) -> [URL]
    func resolveAccessibleURL(for url: URL) -> (url: URL, scopedRoots: [URL])
}

public extension LocalCatalogRepositoryProtocol {
    func acquireScopedAccess(for url: URL) -> [URL] {
        url.startAccessingSecurityScopedResource() ? [url] : []
    }

    func resolveAccessibleURL(for url: URL) -> (url: URL, scopedRoots: [URL]) {
        let roots = acquireScopedAccess(for: url)
        return (url, roots)
    }
}

// MARK: - Audio Playback & Cache Protocols

@MainActor
public protocol AppleMusicBridgeProtocol: AnyObject {
    var authorizationStatus: AppleMusicAuthorizationStatus { get }
    var authorizationStatusPublisher: AnyPublisher<AppleMusicAuthorizationStatus, Never> { get }
    var isCompanionSyncEnabled: Bool { get }
    func refreshAuthorizationStatus() -> AppleMusicAuthorizationStatus
    func requestAuthorization() async -> AppleMusicAuthorizationStatus
    func setCompanionSyncEnabled(_ enabled: Bool)
    func setAppForeground(_ isForeground: Bool, highFrequency: Bool)
    func probeExternalPlaybackIfNeeded()
}

@MainActor
public protocol PlaybackEngineProtocol: AnyObject {
    var state: PlaybackState { get }
    var statePublisher: AnyPublisher<PlaybackState, Never> { get }
    var progress: PlaybackProgressSnapshot { get }
    var progressPublisher: AnyPublisher<PlaybackProgressSnapshot, Never> { get }
    var availableOutputs: [AudioOutputRoute] { get }
    var onlineStreamResolver: (@Sendable (PlaybackTrack) async -> OnlinePlaybackResolution?)? { get set }
    var cacheQualityTag: String { get set }
    var appleMusicBridge: AppleMusicBridgeProtocol? { get }
    var onExternalAppleMusicActivated: (() -> Void)? { get set }

    func play(track: PlaybackTrack)
    func playQueue(_ tracks: [PlaybackTrack], startIndex: Int, autoPlay: Bool)
    func playStream(track: PlaybackTrack, offsetMs: Int64)
    func playStream(track: PlaybackTrack, offsetMs: Int64, headers: [String: String])
    func togglePlayPause()
    func play()
    func pause()
    func stop()
    func seek(to positionMs: Int64)
    func next()
    func previous()
    func playQueueIndex(_ index: Int)
    func playNext(_ track: PlaybackTrack)
    func addToQueue(_ track: PlaybackTrack)
    func removeFromQueue(at index: Int)
    func moveQueueItem(from source: Int, to destination: Int)
    func setPlaybackMode(_ mode: PlaybackMode)
    func cyclePlaybackMode()
    func toggleShuffle()
    func cycleRepeatMode()
    func updateTrackMetadata(_ track: PlaybackTrack)
    func applyEqualizer(enabled: Bool, gains: [Int])
    func upcomingTracks(limit: Int) -> [PlaybackTrack]
    func retryCurrentTrack()
    func setAppleMusicCompanionEnabled(_ enabled: Bool)
    func setAppForeground(_ isForeground: Bool, highFrequencyLyrics: Bool)
    func saveSnapshot()
    func restoreSnapshot() -> Bool
}

public extension PlaybackEngineProtocol {
    var progress: PlaybackProgressSnapshot {
        PlaybackProgressSnapshot(
            positionMs: state.positionMs,
            durationMs: state.durationMs,
            isPlaying: state.isPlaying
        )
    }

    var progressPublisher: AnyPublisher<PlaybackProgressSnapshot, Never> {
        statePublisher
            .map { PlaybackProgressSnapshot(positionMs: $0.positionMs, durationMs: $0.durationMs, isPlaying: $0.isPlaying) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    func playStream(track: PlaybackTrack, offsetMs: Int64, headers: [String: String]) {
        var enriched = track
        if !headers.isEmpty {
            enriched.headers = track.headers.merging(headers) { _, new in new }
        }
        playStream(track: enriched, offsetMs: offsetMs)
    }

    func applyEqualizer(enabled: Bool, gains: [Int]) {}

    func upcomingTracks(limit: Int) -> [PlaybackTrack] { [] }

    func retryCurrentTrack() { play() }

    var onlineStreamResolver: (@Sendable (PlaybackTrack) async -> OnlinePlaybackResolution?)? {
        get { nil }
        set {}
    }

    var cacheQualityTag: String {
        get { "320k" }
        set {}
    }

    var appleMusicBridge: AppleMusicBridgeProtocol? { nil }

    var onExternalAppleMusicActivated: (() -> Void)? {
        get { nil }
        set {}
    }

    func setAppleMusicCompanionEnabled(_ enabled: Bool) {}

    func setAppForeground(_ isForeground: Bool, highFrequencyLyrics: Bool) {}
}

public protocol AudioCacheManagerProtocol: AnyObject, Sendable {
    var limitBytes: Int64 { get set }
    var usageBytesPublisher: AnyPublisher<Int64, Never> { get }
    var isOnlineAllowed: (@Sendable () -> Bool)? { get set }
    func cachedURL(for remoteURL: URL) -> URL?
    func cachedEntry(forKey key: String) -> (url: URL, key: String)?
    func cachedEntry(for remoteURL: URL, trackKey: String?) -> (url: URL, key: String)?
    func store(data: Data, for remoteURL: URL, fileExtension: String?) throws -> URL
    @discardableResult func precache(
        url: URL,
        headers: [String: String],
        trackKey: String?,
        expectedDurationMs: Int64,
        fileExtension: String?
    ) async -> URL?
    func acquireLease(forKey key: String)
    func releaseLease(forKey key: String)
    func evict(key: String)
    func currentUsageBytes() -> Int64
    func formattedUsageText() -> String
    func pruneToBudget()
    func clearAll()
}

public extension AudioCacheManagerProtocol {
    var usageBytesPublisher: AnyPublisher<Int64, Never> {
        Empty().eraseToAnyPublisher()
    }

    var isOnlineAllowed: (@Sendable () -> Bool)? {
        get { nil }
        set {}
    }

    func cachedEntry(forKey key: String) -> (url: URL, key: String)? { nil }

    func cachedEntry(for remoteURL: URL, trackKey: String?) -> (url: URL, key: String)? {
        if let trackKey, let hit = cachedEntry(forKey: trackKey) {
            return hit
        }
        guard let url = cachedURL(for: remoteURL) else { return nil }
        return (url, AudioCacheManager.cacheKey(for: remoteURL))
    }

    @discardableResult
    func precache(
        url: URL,
        headers: [String: String] = [:],
        trackKey: String? = nil,
        expectedDurationMs: Int64 = 0,
        fileExtension: String? = nil
    ) async -> URL? {
        nil
    }

    func acquireLease(forKey key: String) {}
    func releaseLease(forKey key: String) {}
    func evict(key: String) {}
}

// MARK: - Storage & Settings Protocols

public protocol CollectionsStoreProtocol: AnyObject {
    var favoriteIds: Set<String> { get }
    var playlists: [SavedPlaylist] { get }
    var recentTracks: [CatalogTrack] { get }
    var savedOnlineTracks: [CatalogTrack] { get }

    func isFavorite(_ trackId: String) -> Bool
    @discardableResult func toggleFavorite(_ trackId: String) -> Bool
    @discardableResult func toggleFavorite(track: CatalogTrack) -> Bool
    func resolvedFavoriteTracks(library: [CatalogTrack], online: [CatalogTrack]) -> [CatalogTrack]
    @discardableResult func createPlaylist(name: String) -> SavedPlaylist?
    @discardableResult func renamePlaylist(id: String, name: String) -> Bool
    @discardableResult func deletePlaylist(id: String) -> Bool
    @discardableResult func append(track: CatalogTrack, to playlistId: String) -> Bool
    @discardableResult func remove(trackId: String, from playlistId: String) -> Bool
    @discardableResult func removeEntry(entryId: String, from playlistId: String) -> Bool
    @discardableResult func moveEntry(in playlistId: String, from: Int, to: Int) -> Bool
    @discardableResult func setCollage(for playlistId: String, entryIds: [String]?) -> Bool
    @discardableResult func setCustomCover(for playlistId: String, coverUri: String?) -> Bool
    func resolveEntries(for playlist: SavedPlaylist, local: [CatalogTrack], online: [CatalogTrack]) -> [ResolvedPlaylistEntry]
    func resolveCollageArtwork(for playlist: SavedPlaylist, local: [CatalogTrack], online: [CatalogTrack]) -> [String?]
    func recordRecent(_ track: CatalogTrack)
    @discardableResult func addOnlineTrackToLibrary(_ track: CatalogTrack) -> Bool
    @discardableResult func removeOnlineTrackFromLibrary(id: String) -> Bool
    @discardableResult func removeOnlineTrackFromLibrary(track: CatalogTrack) -> Bool
    func isSavedOnlineTrack(_ id: String) -> Bool
    func isSavedOnlineTrack(track: CatalogTrack) -> Bool
    func updateSavedOnlineTrackArtwork(id: String, artworkUri: String)
}

public extension CollectionsStoreProtocol {
    var savedOnlineTracks: [CatalogTrack] { [] }

    @discardableResult
    func addOnlineTrackToLibrary(_ track: CatalogTrack) -> Bool { false }

    @discardableResult
    func removeOnlineTrackFromLibrary(id: String) -> Bool { false }

    @discardableResult
    func removeOnlineTrackFromLibrary(track: CatalogTrack) -> Bool {
        removeOnlineTrackFromLibrary(id: track.id)
    }

    func isSavedOnlineTrack(_ id: String) -> Bool { false }

    func isSavedOnlineTrack(track: CatalogTrack) -> Bool { isSavedOnlineTrack(track.id) }

    func updateSavedOnlineTrackArtwork(id: String, artworkUri: String) {}

    @discardableResult
    func toggleFavorite(track: CatalogTrack) -> Bool {
        toggleFavorite(track.id)
    }

    func resolvedFavoriteTracks(library: [CatalogTrack], online: [CatalogTrack]) -> [CatalogTrack] {
        let ids = favoriteIds
        var seen = Set<String>()
        var results: [CatalogTrack] = []
        for track in library + online where ids.contains(track.id) && seen.insert(track.id).inserted {
            results.append(track)
        }
        return results
    }

    func resolvedFavoriteTracks(library: [CatalogTrack]) -> [CatalogTrack] {
        resolvedFavoriteTracks(library: library, online: [])
    }
}

public protocol AppSettingsStoreProtocol: AnyObject {
    var settings: AppSettings { get }
    var settingsPublisher: AnyPublisher<AppSettings, Never> { get }
    func update(_ transform: (inout AppSettings) -> Void)
    func resetToDefaults()
}

public protocol EqualizerStoreProtocol: AnyObject {
    var state: EqualizerState { get }
    var statePublisher: AnyPublisher<EqualizerState, Never> { get }
    func apply(enabled: Bool, gains: [Int])
    func setEnabled(_ enabled: Bool)
    func setBand(index: Int, gain: Int)
    func resetToFlat()
    func savePreset(_ preset: EqualizerPreset) throws
    @discardableResult func deletePreset(named name: String) -> Bool
    func importShareCode(_ code: String) throws -> EqualizerPreset
}

public protocol DiagnosticsStoreProtocol: AnyObject, Sendable {
    func record(_ event: DiagnosticEvent)
    func recordCatalogMetadata(_ stats: CatalogMetadataStats)
    func recordOnlineLookup(_ diagnostic: OnlineLookupDiagnostic)
    func recordMessage(category: String, message: String)
    func recentEntries(limit: Int) -> [DiagnosticEntry]
    func exportLogText() -> String
    func exportLogToTempFile() throws -> URL
}

// MARK: - Network & Online Service Protocols (Implemented by @ios-network)

public protocol PublicHomeServiceProtocol: Sendable {
    func loadHomeFeed(language: String, explicitlyRetried: Bool) async -> PublicHomeResult
    func loadDailyAlbum(candidates: [PublicHomeAlbum], online: Bool) async -> DailyAlbumEdition?
}

public protocol OnlineSearchServiceProtocol: Sendable {
    func searchTracks(query: String) async -> [CatalogTrack]
    func resolvePlayback(for track: CatalogTrack) async -> ProviderPlaybackResult
}

public protocol MetadataEnrichmentServiceProtocol: Sendable {
    func searchMetadata(title: String, artist: String?, album: String?, durationMs: Int64) async -> [TrackMetadataCandidate]
    func enrichTrack(_ track: CatalogTrack) async -> TrackMetadataPatch?
    func searchCovers(title: String, artist: String?, album: String?) async -> [TrackMetadataCandidate]
    func clearAutoCache() async
}

public protocol ArtistPortraitServiceProtocol: Sendable {
    func cachedPortraitURL(for artist: String) async -> String?
    func fetchPortrait(for artist: String, forceRefresh: Bool) async -> String?
    func searchPortraits(for artist: String) async -> [ArtistPortraitCandidate]
    func resetBackoffAndRefresh(artists: [String]) async -> [String: String]
    func clearAutoCache() async
}

public protocol OnlineLyricsServiceProtocol: Sendable {
    func fetchLyrics(for track: CatalogTrack, key: OnlineLyricKey, localFallback: LocalLyricText?) async -> OnlineLyricResult
    func searchCandidates(for track: CatalogTrack, key: OnlineLyricKey) async -> [OnlineLyricCandidate]
}

public protocol HitsRadioServiceProtocol: Sendable {
    func fetchSchedule(forceRefresh: Bool) async -> HitsSchedule?
}

public protocol MusicSourcesStoreProtocol: AnyObject {
    var groups: [SourceGroup] { get }
    var groupsPublisher: AnyPublisher<[SourceGroup], Never> { get }
    func toggleGroup(id: String)
    func setGroupEnabled(id: String, enabled: Bool)
    @discardableResult func upsertCustomGroup(_ group: SourceGroup) -> Bool
    @discardableResult func removeGroup(id: String) -> Bool
    func enabledGroups(for provider: String) -> [SourceGroup]
}

public protocol OnlinePlaybackResolverProtocol: Sendable {
    func resolve(track: CatalogTrack, quality: OnlineQualityPreference) async -> OnlinePlaybackResolution?
    func checkSourceGroup(_ group: SourceGroup, sampleTrack: CatalogTrack?) async -> SourceCheckResult
    func checkAllSources(sampleTrack: CatalogTrack?) async -> [String: SourceCheckResult]
    func prefetch(tracks: [CatalogTrack], quality: OnlineQualityPreference) async
    func importSource(data: Data, subscriptionUrl: String?) async throws -> SourceGroup
    func subscribeSource(url: URL) async throws -> SourceGroup
}

public extension OnlinePlaybackResolverProtocol {
    func checkAllSources(sampleTrack: CatalogTrack?) async -> [String: SourceCheckResult] { [:] }
    func prefetch(tracks: [CatalogTrack], quality: OnlineQualityPreference) async {}
}

public protocol NetEaseAccountServiceProtocol: AnyObject, Sendable {
    var snapshot: NetEaseAccountSnapshot { get }
    var snapshotPublisher: AnyPublisher<NetEaseAccountSnapshot, Never> { get }
    var isVipAuthenticated: Bool { get }
    func currentCookieHeader() -> String?
    func createQrChallenge() async throws -> NetEaseQrChallenge
    func pollQrChallenge(key: String) async -> NetEaseAccountSnapshot
    func loginWithCookie(_ rawCookie: String) async -> NetEaseAccountSnapshot
    func refreshProfile() async -> NetEaseAccountSnapshot
    func signOut() async
}
