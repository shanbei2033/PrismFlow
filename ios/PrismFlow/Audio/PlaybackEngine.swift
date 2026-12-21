import AVFoundation
import Combine
import CryptoKit
import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

public struct LocalAudioContainerInfo: Equatable, Sendable {
    public let detectedExtension: String?
    public let ftypBrand: String?
    public let magicHex: String
    public let fileSizeBytes: Int64

    public init(detectedExtension: String?, ftypBrand: String?, magicHex: String, fileSizeBytes: Int64) {
        self.detectedExtension = detectedExtension
        self.ftypBrand = ftypBrand
        self.magicHex = magicHex
        self.fileSizeBytes = fileSizeBytes
    }
}

/// AVPlayer-backed audio playback engine with background audio session, interruption/route handling,
/// Lock Screen Now Playing metadata + artwork, Remote Command Center controls, resolved sandbox URL access,
/// magic-byte container sniffing, CoreAudio AVAudioPlayer fallback, and 120Hz-friendly decoupled progress publishing.
@MainActor
public final class PlaybackEngine: NSObject, PlaybackEngineProtocol, AVAudioPlayerDelegate {
    /// Holds non-MainActor teardown state so `deinit` is 100% safe under Swift 5.9 and Swift 6.3 / Xcode 26.
    private final class TeardownState: @unchecked Sendable {
        let lock = NSLock()
        weak var player: AVPlayer?
        weak var audioCache: AudioCacheManagerProtocol?
        var activeCachedKey: String?
        var timeObserverToken: Any?
        var itemStatusObservation: NSKeyValueObservation?
        var itemBufferEmptyObservation: NSKeyValueObservation?
        var itemLikelyToKeepUpObservation: NSKeyValueObservation?
        var itemEndObserver: NSObjectProtocol?
        var itemFailObserver: NSObjectProtocol?
        var interruptionObserver: NSObjectProtocol?
        var routeChangeObserver: NSObjectProtocol?
        var remoteCommandTargets: [(command: MPRemoteCommand, target: Any)] = []
        var artworkLoadTask: Task<Void, Never>?
        var equalizerTapTask: Task<Void, Never>?
        var virtualResolveTask: Task<Void, Never>?
        var precachePipelineTask: Task<Void, Never>?
        var localFailureRecoveryTask: Task<Void, Never>?
        var localFailureRecoveryToken: UUID?
        var appleMusicPlayTask: Task<Void, Never>?
        var audioSessionDeactivateTask: Task<Void, Never>?
        var wantsAudioSessionActive: Bool = false
        var activeScopedURLs: [URL] = []
        var fallbackAudioPlayer: AVAudioPlayer?
        var fallbackTimer: DispatchSourceTimer?

        func stopFallbackPlayer() {
            lock.lock()
            let timer = fallbackTimer; fallbackTimer = nil
            let fbPlayer = fallbackAudioPlayer; fallbackAudioPlayer = nil
            lock.unlock()

            timer?.cancel()
            fbPlayer?.delegate = nil
            fbPlayer?.stop()
        }

        func cleanupItemObservers(stopFallback: Bool = true) {
            if stopFallback {
                stopFallbackPlayer()
            }
            setEqualizerTapTask(nil)
            setVirtualResolveTask(nil)
            setPrecachePipelineTask(nil)
            setLocalFailureRecoveryTask(nil)
            setAppleMusicPlayTask(nil)
            lock.lock()
            let sObs = itemStatusObservation; itemStatusObservation = nil
            let bObs = itemBufferEmptyObservation; itemBufferEmptyObservation = nil
            let kObs = itemLikelyToKeepUpObservation; itemLikelyToKeepUpObservation = nil
            let endObs = itemEndObserver; itemEndObserver = nil
            let failObs = itemFailObserver; itemFailObserver = nil
            lock.unlock()

            sObs?.invalidate()
            bObs?.invalidate()
            kObs?.invalidate()
            if let endObs { NotificationCenter.default.removeObserver(endObs) }
            if let failObs { NotificationCenter.default.removeObserver(failObs) }
        }

        func replaceScopedURLs(_ urls: [URL]) {
            lock.lock()
            let previous = activeScopedURLs
            activeScopedURLs = urls
            lock.unlock()
            for u in previous { u.stopAccessingSecurityScopedResource() }
        }

        func replaceCachedKey(_ key: String?) {
            lock.lock()
            let previous = activeCachedKey
            let cache = audioCache
            activeCachedKey = key
            lock.unlock()
            if let previous, let cache {
                cache.releaseLease(forKey: previous)
            }
        }

        func setArtworkTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = artworkLoadTask
            artworkLoadTask = task
            lock.unlock()
            previous?.cancel()
        }

        func setEqualizerTapTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = equalizerTapTask
            equalizerTapTask = task
            lock.unlock()
            previous?.cancel()
        }

        func setVirtualResolveTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = virtualResolveTask
            virtualResolveTask = task
            lock.unlock()
            previous?.cancel()
        }

        func setPrecachePipelineTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = precachePipelineTask
            precachePipelineTask = task
            lock.unlock()
            previous?.cancel()
        }

        func setLocalFailureRecoveryTask(_ task: Task<Void, Never>?, loadToken: UUID? = nil) {
            lock.lock()
            let previous = localFailureRecoveryTask
            localFailureRecoveryTask = task
            localFailureRecoveryToken = (task != nil) ? loadToken : nil
            lock.unlock()
            previous?.cancel()
        }

        func clearLocalFailureRecovery(for loadToken: UUID) {
            lock.lock()
            if localFailureRecoveryToken == loadToken {
                localFailureRecoveryTask = nil
                localFailureRecoveryToken = nil
            }
            lock.unlock()
        }

        func isRecoveringLocalFailure(for loadToken: UUID) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return localFailureRecoveryTask != nil && localFailureRecoveryToken == loadToken
        }

        func setAppleMusicPlayTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = appleMusicPlayTask
            appleMusicPlayTask = task
            lock.unlock()
            previous?.cancel()
        }

        func markAudioSessionWanted(_ wanted: Bool, deactivateTask: Task<Void, Never>? = nil) {
            lock.lock()
            wantsAudioSessionActive = wanted
            let previous = audioSessionDeactivateTask
            audioSessionDeactivateTask = wanted ? nil : deactivateTask
            lock.unlock()
            previous?.cancel()
        }

        func attachAudioSessionDeactivateTask(_ task: Task<Void, Never>) {
            lock.lock()
            let shouldKeep = !wantsAudioSessionActive
            let previous = audioSessionDeactivateTask
            if shouldKeep {
                audioSessionDeactivateTask = task
            }
            lock.unlock()
            previous?.cancel()
            if !shouldKeep {
                task.cancel()
            }
        }

        func shouldDeactivateAudioSession() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return !wantsAudioSessionActive
        }

        func teardownAll() {
            cleanupItemObservers(stopFallback: true)
            setArtworkTask(nil)
            markAudioSessionWanted(true)
            replaceScopedURLs([])
            replaceCachedKey(nil)

            lock.lock()
            let currentPlayer = player
            let token = timeObserverToken; timeObserverToken = nil
            let intObs = interruptionObserver; interruptionObserver = nil
            let routeObs = routeChangeObserver; routeChangeObserver = nil
            let remoteTargets = remoteCommandTargets; remoteCommandTargets = []
            lock.unlock()

            if let token, let currentPlayer {
                currentPlayer.removeTimeObserver(token)
            }
            if let intObs { NotificationCenter.default.removeObserver(intObs) }
            if let routeObs { NotificationCenter.default.removeObserver(routeObs) }
            for entry in remoteTargets {
                entry.command.removeTarget(entry.target)
            }
        }
    }

    nonisolated public static let remotePreferredForwardBufferDuration: TimeInterval = 1.5

    private let player = AVPlayer()
    private let queueManager: PlaybackQueueManager
    private let audioCache: AudioCacheManagerProtocol?
    private let diagnostics: DiagnosticsStoreProtocol?
    private let resolvedAccessProvider: ((URL) -> (url: URL, scopedRoots: [URL]))?
    private let stateSubject: CurrentValueSubject<PlaybackState, Never>
    private let progressSubject: CurrentValueSubject<PlaybackProgressSnapshot, Never>
    private let equalizerProcessor = EqualizerAudioProcessor()
    private let _appleMusicBridge: AppleMusicBridge
    private let teardown = TeardownState()

    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingArtworkKey: String?
    private var isUserPlayingIntent = false
    private var shouldResumeAfterInterruption = false
    private var pendingSeekMs: Int64?
    private var lastStartedEventTrackId: String?
    private var lastStartedEventUptime: TimeInterval = 0
    private var currentLoadToken = UUID()
    private var pendingEqualizerTapLoadToken: UUID?
    private var consecutiveAutoAdvanceFailures = 0
    private var retriedExpiredTrackId: String?
    private var retriedFormatCorrectionTrackId: String?
    private var activeCacheHitKey: String?
    private var currentRemoteSourceForCache: (url: URL, headers: [String: String], trackKey: String, expectedDurationMs: Int64)?
    private var cachedAvailableOutputs: [AudioOutputRoute] = []
    private var activeBackend: PlaybackBackendKind = .avPlayer
    private var isCompanionSession: Bool = false
    private var companionTrack: PlaybackTrack?

    public var onlineStreamResolver: (@Sendable (PlaybackTrack) async -> OnlinePlaybackResolution?)?
    public var cacheQualityTag: String = "320k"
    public var onExternalAppleMusicActivated: (() -> Void)?

    public var appleMusicBridge: AppleMusicBridgeProtocol? {
        _appleMusicBridge
    }

    public var state: PlaybackState {
        stateSubject.value
    }

    public var statePublisher: AnyPublisher<PlaybackState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    public var progress: PlaybackProgressSnapshot {
        progressSubject.value
    }

    public var progressPublisher: AnyPublisher<PlaybackProgressSnapshot, Never> {
        progressSubject.eraseToAnyPublisher()
    }

    public var availableOutputs: [AudioOutputRoute] {
        cachedAvailableOutputs
    }

    public init(
        queueManager: PlaybackQueueManager = PlaybackQueueManager(),
        audioCache: AudioCacheManagerProtocol? = nil,
        diagnostics: DiagnosticsStoreProtocol? = nil,
        scopedAccessResolver: ((URL) -> [URL])? = nil,
        resolvedAccessProvider: ((URL) -> (url: URL, scopedRoots: [URL]))? = nil,
        onlineStreamResolver: (@Sendable (PlaybackTrack) async -> OnlinePlaybackResolution?)? = nil,
        appleMusicBridge: AppleMusicBridge? = nil
    ) {
        self.queueManager = queueManager
        self.audioCache = audioCache
        self.diagnostics = diagnostics
        self.onlineStreamResolver = onlineStreamResolver
        self._appleMusicBridge = appleMusicBridge ?? AppleMusicBridge()
        if let resolvedAccessProvider {
            self.resolvedAccessProvider = resolvedAccessProvider
        } else if let scopedAccessResolver {
            self.resolvedAccessProvider = { url in (url, scopedAccessResolver(url)) }
        } else {
            self.resolvedAccessProvider = nil
        }
        self.stateSubject = CurrentValueSubject(PlaybackState())
        self.progressSubject = CurrentValueSubject(PlaybackProgressSnapshot())
        super.init()

        teardown.player = player
        teardown.audioCache = audioCache
        player.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        refreshAvailableOutputsAsync()
        configureRemoteCommands()
        configureNotifications()
        installTimeObserver()
        bindAppleMusicBridge()
    }

    deinit {
        teardown.teardownAll()
    }

    // MARK: - PlaybackEngineProtocol

    public func play(track: PlaybackTrack) {
        playQueue([track], startIndex: 0, autoPlay: true)
    }

    public func playQueue(_ tracks: [PlaybackTrack], startIndex: Int, autoPlay: Bool = true) {
        guard !tracks.isEmpty else {
            stop()
            return
        }
        queueManager.setQueue(tracks, startIndex: startIndex)
        loadCurrentItem(autoPlay: autoPlay, seekToMs: 0, customHeaders: [:])
    }

    public func playStream(track: PlaybackTrack, offsetMs: Int64) {
        playStream(track: track, offsetMs: offsetMs, headers: track.headers)
    }

    public func playStream(track: PlaybackTrack, offsetMs: Int64, headers: [String: String]) {
        var enriched = track
        if !headers.isEmpty {
            enriched.headers = track.headers.merging(headers) { _, new in new }
        }
        queueManager.setQueue([enriched], startIndex: 0)
        loadCurrentItem(autoPlay: true, seekToMs: max(0, offsetMs), customHeaders: headers)
    }

    public func togglePlayPause() {
        if state.isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func play() {
        isUserPlayingIntent = true
        if activeBackend == .appleMusic {
            // Never activate AVAudioSession or overwrite MPNowPlayingInfoCenter while Apple Music owns playback
            _appleMusicBridge.play()
            let posMs = _appleMusicBridge.currentPositionMs
            publishState { s in
                s.isPlaying = true
                s.positionMs = posMs
                s.error = nil
            }
            publishProgress(positionMs: posMs, durationMs: state.durationMs, isPlaying: true)
            if !isCompanionSession {
                scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
            }
            return
        }
        _appleMusicBridge.deactivateForLocalPlayback(pauseSystemMusic: true)
        if let fbPlayer = activeFallbackPlayer() {
            activateAudioSession()
            let started = fbPlayer.play()
            let posMs = Int64(max(0, fbPlayer.currentTime) * 1000.0)
            if !started {
                isUserPlayingIntent = false
                publishState { s in
                    s.isPlaying = false
                    s.positionMs = posMs
                    s.error = "无法启动本地音频播放"
                }
                publishProgress(positionMs: posMs, durationMs: state.durationMs, isPlaying: false)
                diagnostics?.record(.playbackError)
                return
            }
            publishState { s in
                s.isPlaying = true
                s.positionMs = posMs
                s.error = nil
            }
            publishProgress(positionMs: posMs, durationMs: state.durationMs, isPlaying: true)
            updateNowPlayingInfo()
            scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
            return
        }
        if (player.currentItem == nil || player.currentItem?.status == .failed), queueManager.currentTrack != nil {
            if state.isBuffering && queueManager.currentTrack?.isVirtualOnlineURI == true {
                return
            }
            if teardown.isRecoveringLocalFailure(for: currentLoadToken) {
                return
            }
            loadCurrentItem(autoPlay: true, seekToMs: progress.positionMs, customHeaders: [:])
            return
        }
        activateAudioSession()
        player.play()
        publishState { s in
            s.isPlaying = true
            s.positionMs = progress.positionMs
            s.error = nil
        }
        publishProgress(positionMs: progress.positionMs, durationMs: state.durationMs, isPlaying: true)
        updateNowPlayingInfo()
        if player.currentItem?.status == .readyToPlay {
            schedulePostReadyCachingPipeline(loadToken: currentLoadToken, resolvedDurationMs: state.durationMs)
        }
    }

    public func pause() {
        isUserPlayingIntent = false
        teardown.setPrecachePipelineTask(nil)
        if activeBackend == .appleMusic {
            _appleMusicBridge.pause()
            let posMs = _appleMusicBridge.currentPositionMs
            publishState { s in
                s.isPlaying = false
                s.positionMs = posMs
            }
            publishProgress(positionMs: posMs, durationMs: state.durationMs, isPlaying: false)
            if !isCompanionSession {
                queueManager.saveSnapshotAsync(positionMs: posMs)
            }
            return
        }
        if let fbPlayer = activeFallbackPlayer() {
            fbPlayer.pause()
            let posMs = Int64(max(0, fbPlayer.currentTime) * 1000.0)
            publishState { s in
                s.isPlaying = false
                s.positionMs = posMs
            }
            publishProgress(positionMs: posMs, durationMs: state.durationMs, isPlaying: false)
            queueManager.saveSnapshotAsync(positionMs: posMs)
            updateNowPlayingInfo()
            return
        }
        player.pause()
        let latestPos = progress.positionMs
        publishState { s in
            s.isPlaying = false
            s.positionMs = latestPos
        }
        publishProgress(positionMs: latestPos, durationMs: state.durationMs, isPlaying: false)
        queueManager.saveSnapshotAsync(positionMs: latestPos)
        updateNowPlayingInfo()
    }

    public func stop() {
        let wasCompanion = isCompanionSession
        isUserPlayingIntent = false
        shouldResumeAfterInterruption = false
        pendingSeekMs = nil
        pendingEqualizerTapLoadToken = nil
        activeCacheHitKey = nil
        currentRemoteSourceForCache = nil
        currentLoadToken = UUID()
        activeBackend = .avPlayer
        isCompanionSession = false
        companionTrack = nil
        _appleMusicBridge.deactivateForLocalPlayback(pauseSystemMusic: true)
        player.pause()
        player.replaceCurrentItem(with: nil)
        teardown.cleanupItemObservers(stopFallback: true)
        teardown.setArtworkTask(nil)
        releaseActiveResources()
        nowPlayingArtwork = nil
        nowPlayingArtworkKey = nil
        if !wasCompanion {
            queueManager.clear()
        }
        lastStartedEventTrackId = nil
        lastStartedEventUptime = 0
        publishState { s in
            s.queue = wasCompanion ? queueManager.queue : []
            s.currentIndex = wasCompanion ? queueManager.currentIndex : -1
            s.positionMs = 0
            s.durationMs = 0
            s.isPlaying = false
            s.isBuffering = false
            s.error = nil
            s.canSeek = false
            s.canSkipPrevious = wasCompanion ? queueManager.canSkipPrevious : false
            s.canSkipNext = wasCompanion ? queueManager.canSkipNext : false
            s.playbackBackend = .avPlayer
            s.isAppleMusicCompanion = false
        }
        publishProgress(positionMs: 0, durationMs: 0, isPlaying: false)
        updateRemoteCommandAvailability()
        if !wasCompanion {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    public func seek(to positionMs: Int64) {
        let clamped = max(0, positionMs)
        pendingSeekMs = nil
        if activeBackend == .appleMusic {
            _appleMusicBridge.seek(toMs: clamped)
            publishProgress(positionMs: clamped, durationMs: state.durationMs, isPlaying: state.isPlaying)
            publishState { s in
                s.positionMs = clamped
            }
            return
        }
        if let fbPlayer = activeFallbackPlayer() {
            let maxSec = max(0, fbPlayer.duration)
            let targetSec = maxSec > 0 ? min(Double(clamped) / 1000.0, maxSec) : Double(clamped) / 1000.0
            fbPlayer.currentTime = targetSec
            publishProgress(positionMs: clamped, durationMs: state.durationMs, isPlaying: fbPlayer.isPlaying)
            publishState { s in
                s.positionMs = clamped
            }
            updateNowPlayingInfo()
            return
        }
        if player.currentItem?.status != .readyToPlay {
            pendingSeekMs = clamped
        }
        let target = CMTime(value: clamped, timescale: 1000)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        publishProgress(positionMs: clamped, durationMs: state.durationMs, isPlaying: state.isPlaying)
        publishState { s in
            s.positionMs = clamped
        }
        updateNowPlayingInfo()
    }

    public func next() {
        if activeBackend == .appleMusic && isCompanionSession {
            _appleMusicBridge.skipNext()
            return
        }
        guard queueManager.advanceNext(manual: true) != nil else {
            pause()
            return
        }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
    }

    public func previous() {
        // Restart current track if past 3 seconds
        if progress.positionMs > 3_000 {
            seek(to: 0)
            return
        }
        if activeBackend == .appleMusic && isCompanionSession {
            _appleMusicBridge.skipPrevious()
            return
        }
        guard queueManager.advancePrevious() != nil else {
            seek(to: 0)
            return
        }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
    }

    public func playQueueIndex(_ index: Int) {
        guard !isCompanionSession else { return }
        guard queueManager.selectIndex(index) != nil else { return }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
    }

    public func playNext(_ track: PlaybackTrack) {
        let wasEmpty = queueManager.queue.isEmpty
        queueManager.playNext(track)
        if isCompanionSession {
            return
        }
        if wasEmpty {
            loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
        } else {
            syncQueueFlags()
            scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
        }
    }

    public func addToQueue(_ track: PlaybackTrack) {
        let wasEmpty = queueManager.queue.isEmpty
        queueManager.addToQueue(track)
        if isCompanionSession {
            return
        }
        if wasEmpty {
            loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
        } else {
            syncQueueFlags()
        }
    }

    public func removeFromQueue(at index: Int) {
        guard !isCompanionSession else { return }
        let removedCurrent = queueManager.remove(at: index)
        if queueManager.queue.isEmpty {
            stop()
            return
        }
        if removedCurrent {
            loadCurrentItem(autoPlay: isUserPlayingIntent, seekToMs: 0, customHeaders: [:])
        } else {
            syncQueueFlags()
        }
    }

    public func moveQueueItem(from source: Int, to destination: Int) {
        guard !isCompanionSession else { return }
        queueManager.move(from: source, to: destination)
        syncQueueFlags()
        scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
    }

    public func setPlaybackMode(_ mode: PlaybackMode) {
        guard !isCompanionSession else { return }
        queueManager.setMode(mode)
        syncQueueFlags()
        queueManager.saveSnapshotAsync(positionMs: progress.positionMs)
        scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
    }

    public func cyclePlaybackMode() {
        guard !isCompanionSession else { return }
        _ = queueManager.cycleMode()
        syncQueueFlags()
        queueManager.saveSnapshotAsync(positionMs: progress.positionMs)
        scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
    }

    public func toggleShuffle() {
        guard !isCompanionSession else { return }
        queueManager.setShuffle(!queueManager.shuffleEnabled)
        syncQueueFlags()
        queueManager.saveSnapshotAsync(positionMs: progress.positionMs)
        scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
    }

    public func cycleRepeatMode() {
        guard !isCompanionSession else { return }
        queueManager.setRepeatMode(queueManager.repeatMode.next())
        syncQueueFlags()
        queueManager.saveSnapshotAsync(positionMs: progress.positionMs)
        scheduleNextTrackPrecacheOnly(loadToken: currentLoadToken)
    }

    public func upcomingTracks(limit: Int = 2) -> [PlaybackTrack] {
        queueManager.upcomingTracks(limit: limit)
    }

    public func retryCurrentTrack() {
        if isCompanionSession {
            _appleMusicBridge.probeExternalPlaybackIfNeeded()
            return
        }
        guard let current = queueManager.currentTrack else { return }
        retriedExpiredTrackId = nil
        retriedFormatCorrectionTrackId = nil
        if let activeKey = activeCacheHitKey {
            activeCacheHitKey = nil
            teardown.replaceCachedKey(nil)
            audioCache?.evict(key: activeKey)
        }
        if !current.isLocal {
            let logicalKey = AudioCacheManager.trackCacheKey(trackId: current.id, qualityTag: cacheQualityTag)
            audioCache?.evict(key: logicalKey)
            if onlineStreamResolver != nil {
                queueManager.resetToVirtualOnlineURI(at: queueManager.currentIndex)
            }
        }
        loadCurrentItem(autoPlay: true, seekToMs: progress.positionMs, customHeaders: [:], allowCacheHit: false)
    }

    public func setAppleMusicCompanionEnabled(_ enabled: Bool) {
        _appleMusicBridge.setCompanionSyncEnabled(enabled)
        if !enabled && isCompanionSession {
            exitCompanionModeToQueue()
        }
    }

    public func setAppForeground(_ isForeground: Bool, highFrequencyLyrics: Bool) {
        _appleMusicBridge.setAppForeground(isForeground, highFrequency: highFrequencyLyrics)
    }

    public func updateTrackMetadata(_ track: PlaybackTrack) {
        if isCompanionSession {
            if var comp = companionTrack, comp.id == track.id {
                comp.artworkUri = track.artworkUri ?? comp.artworkUri
                companionTrack = comp
                publishState { s in
                    s.queue = [comp]
                    s.currentIndex = 0
                }
            }
            return
        }
        queueManager.updateTrackMetadata(track)
        syncQueueFlags()
        if queueManager.currentTrack?.id == track.id {
            updateNowPlayingInfo()
            loadNowPlayingArtwork(for: track, forceReload: true)
        }
    }

    public func applyEqualizer(enabled: Bool, gains: [Int]) {
        equalizerProcessor.update(enabled: enabled, gains: gains)
        if activeBackend == .avPlayer, enabled, let currentItem = player.currentItem, currentItem.audioMix == nil {
            attachEqualizerTap(to: currentItem, loadToken: currentLoadToken)
        }
    }

    public func saveSnapshot() {
        guard !isCompanionSession else { return }
        queueManager.saveSnapshot(positionMs: progress.positionMs)
    }

    @discardableResult
    public func restoreSnapshot() -> Bool {
        guard let snap = queueManager.loadSnapshot() else { return false }
        queueManager.restore(from: snap)
        loadCurrentItem(autoPlay: false, seekToMs: snap.positionMs, customHeaders: [:])
        return true
    }

    // MARK: - Item Loading & Observers

    private func loadCurrentItem(
        autoPlay: Bool,
        seekToMs: Int64,
        customHeaders: [String: String],
        isAutoAdvance: Bool = false,
        allowRemoteReResolve: Bool = true,
        allowCacheHit: Bool = true
    ) {
        let hadActiveLocalAudio = (player.currentItem != nil || activeFallbackPlayer() != nil || (activeBackend == .avPlayer && state.isPlaying))

        // Immediately stop any previous audio source so old audio can NEVER keep playing on early failure
        player.pause()
        player.replaceCurrentItem(with: nil)
        teardown.cleanupItemObservers(stopFallback: true)
        releaseActiveResources()
        activeCacheHitKey = nil
        currentRemoteSourceForCache = nil

        let loadToken = UUID()
        currentLoadToken = loadToken
        pendingEqualizerTapLoadToken = nil
        isCompanionSession = false
        companionTrack = nil
        if !isAutoAdvance {
            consecutiveAutoAdvanceFailures = 0
        }
        isUserPlayingIntent = autoPlay
        pendingSeekMs = seekToMs > 0 ? seekToMs : nil

        guard let track = queueManager.currentTrack else {
            activeBackend = .avPlayer
            _appleMusicBridge.deactivateForLocalPlayback(pauseSystemMusic: autoPlay)
            isUserPlayingIntent = false
            pendingSeekMs = nil
            publishState { s in
                s.queue = queueManager.queue
                s.currentIndex = queueManager.currentIndex
                s.positionMs = 0
                s.durationMs = 0
                s.isPlaying = false
                s.isBuffering = false
                s.canSeek = false
                s.canSkipPrevious = queueManager.canSkipPrevious
                s.canSkipNext = queueManager.canSkipNext
                s.playbackBackend = .avPlayer
                s.isAppleMusicCompanion = false
                s.error = "无法解析音频地址"
            }
            publishProgress(positionMs: 0, durationMs: 0, isPlaying: false)
            updateNowPlayingInfo()
            diagnostics?.record(.mediaUnavailable)
            return
        }

        if track.id != retriedExpiredTrackId {
            retriedExpiredTrackId = nil
        }
        if track.id != retriedFormatCorrectionTrackId {
            retriedFormatCorrectionTrackId = nil
        }

        // Mode 1 Apple Music Catalog / Library Playback: bypass AVPlayer, AudioCacheManager & EQ completely.
        // On cold-start restore (autoPlay == false), NEVER call setQueue/prepareToPlay so an active Music.app queue isn't wiped!
        if track.isAppleMusicURI {
            if !autoPlay {
                activeBackend = .avPlayer
                publishProgress(positionMs: seekToMs, durationMs: track.durationMs, isPlaying: false)
                publishState { s in
                    s.queue = queueManager.queue
                    s.currentIndex = queueManager.currentIndex
                    s.positionMs = seekToMs
                    s.durationMs = track.durationMs
                    s.isPlaying = false
                    s.isBuffering = false
                    s.shuffleEnabled = queueManager.shuffleEnabled
                    s.repeatMode = queueManager.repeatMode
                    s.error = nil
                    s.canSeek = false
                    s.canSkipPrevious = queueManager.canSkipPrevious
                    s.canSkipNext = queueManager.canSkipNext
                    s.playbackBackend = .avPlayer
                    s.isAppleMusicCompanion = false
                }
                return
            }
            loadAppleMusicTrack(
                track,
                loadToken: loadToken,
                autoPlay: true,
                seekToMs: seekToMs,
                isAutoAdvance: isAutoAdvance,
                hadActiveLocalAudio: hadActiveLocalAudio
            )
            return
        }

        // Strict mutual exclusion: only pause system Apple Music when actively starting local/online playback (not cold-start restore!)
        activeBackend = .avPlayer
        _appleMusicBridge.deactivateForLocalPlayback(pauseSystemMusic: autoPlay)

        let logicalCacheKey: String? = (track.isLocal || track.isAppleMusicURI)
            ? nil
            : AudioCacheManager.trackCacheKey(trackId: track.id, qualityTag: cacheQualityTag)

        // Cache-first BEFORE virtual online:// resolution so previously cached or pre-cached tracks
        // replay in 0ms from local disk even when offline or after signed CDN tokens rotate!
        var cachedPlaybackHit: (url: URL, key: String)?
        if allowCacheHit, let cache = audioCache, let logicalCacheKey {
            cachedPlaybackHit = cache.cachedEntry(forKey: logicalCacheKey)
        }

        if cachedPlaybackHit == nil && track.isVirtualOnlineURI {
            resolveVirtualOnlineTrack(
                track,
                loadToken: loadToken,
                seekToMs: seekToMs,
                isAutoAdvance: isAutoAdvance
            )
            return
        }

        let mergedHeaders = track.headers.merging(customHeaders) { _, override in override }
        var playbackURL: URL
        var playedFromCacheKey: String?

        if let hit = cachedPlaybackHit, let cache = audioCache {
            playbackURL = hit.url
            playedFromCacheKey = hit.key
            activeCacheHitKey = hit.key
            cache.acquireLease(forKey: hit.key)
            teardown.replaceCachedKey(hit.key)
        } else {
            guard let sourceURL = Self.parseTrackURL(track.uri) else {
                isUserPlayingIntent = false
                pendingSeekMs = nil
                publishState { s in
                    s.queue = queueManager.queue
                    s.currentIndex = queueManager.currentIndex
                    s.positionMs = 0
                    s.durationMs = 0
                    s.isPlaying = false
                    s.isBuffering = false
                    s.canSeek = false
                    s.canSkipPrevious = queueManager.canSkipPrevious
                    s.canSkipNext = queueManager.canSkipNext
                    s.error = "无法解析音频地址"
                }
                publishProgress(positionMs: 0, durationMs: 0, isPlaying: false)
                updateNowPlayingInfo()
                diagnostics?.record(.mediaUnavailable)
                return
            }

            playbackURL = sourceURL
            if sourceURL.isFileURL {
                if let provider = resolvedAccessProvider {
                    let resolved = provider(sourceURL)
                    playbackURL = resolved.url
                    teardown.replaceScopedURLs(resolved.scopedRoots)
                } else {
                    let acquired = sourceURL.startAccessingSecurityScopedResource() ? [sourceURL] : []
                    teardown.replaceScopedURLs(acquired)
                }

                if !FileManager.default.fileExists(atPath: playbackURL.path) {
                    let ext = playbackURL.pathExtension.lowercased()
                    releaseActiveResources()
                    isUserPlayingIntent = false
                    pendingSeekMs = nil
                    diagnostics?.recordMessage(category: "Playback", message: "Local file missing before AVPlayer load (ext=\(ext))")
                    diagnostics?.record(.mediaUnavailable)
                    publishState { s in
                        s.queue = queueManager.queue
                        s.currentIndex = queueManager.currentIndex
                        s.positionMs = 0
                        s.durationMs = track.durationMs
                        s.isPlaying = false
                        s.isBuffering = false
                        s.canSeek = false
                        s.canSkipPrevious = queueManager.canSkipPrevious
                        s.canSkipNext = queueManager.canSkipNext
                        s.error = "本地音频文件不可访问，请重新导入该文件或文件夹"
                    }
                    publishProgress(positionMs: 0, durationMs: track.durationMs, isPlaying: false)
                    updateNowPlayingInfo()
                    return
                }
            } else if allowCacheHit, let cache = audioCache,
                      let urlHit = cache.cachedEntry(for: sourceURL, trackKey: logicalCacheKey) {
                playbackURL = urlHit.url
                playedFromCacheKey = urlHit.key
                activeCacheHitKey = urlHit.key
                cache.acquireLease(forKey: urlHit.key)
                teardown.replaceCachedKey(urlHit.key)
            } else if !sourceURL.isFileURL,
                      let logicalCacheKey,
                      AudioCacheManager.canCache(url: sourceURL, headers: mergedHeaders) {
                currentRemoteSourceForCache = (
                    url: sourceURL,
                    headers: mergedHeaders,
                    trackKey: logicalCacheKey,
                    expectedDurationMs: track.durationMs
                )
            }
        }

        // Activate audio session cleanly BEFORE replacing item / calling play()
        if autoPlay {
            activateAudioSession()
        }

        let asset = Self.makeAVURLAsset(url: playbackURL, headers: mergedHeaders)
        let item = AVPlayerItem(asset: asset)
        let isRemote = !playbackURL.isFileURL
        if isRemote {
            item.preferredForwardBufferDuration = Self.remotePreferredForwardBufferDuration
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        }
        observePlayerItem(
            item,
            loadToken: loadToken,
            fileExt: playbackURL.isFileURL ? playbackURL.pathExtension.lowercased() : "remote",
            localPlaybackURL: (playbackURL.isFileURL && playedFromCacheKey == nil) ? playbackURL : nil,
            playedFromCacheKey: playedFromCacheKey,
            allowRemoteReResolve: allowRemoteReResolve
        )
        player.replaceCurrentItem(with: item)
        if !isRemote && equalizerProcessor.isEnabled {
            attachEqualizerTap(to: item, loadToken: loadToken)
        }

        if seekToMs > 0 {
            let target = CMTime(value: seekToMs, timescale: 1000)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        if autoPlay {
            player.play()
        }

        publishProgress(positionMs: seekToMs, durationMs: track.durationMs, isPlaying: autoPlay)
        publishState { s in
            s.queue = queueManager.queue
            s.currentIndex = queueManager.currentIndex
            s.positionMs = seekToMs
            s.durationMs = track.durationMs
            s.isPlaying = autoPlay
            s.isBuffering = isRemote
            s.shuffleEnabled = queueManager.shuffleEnabled
            s.repeatMode = queueManager.repeatMode
            s.error = nil
            s.canSeek = true
            s.canSkipPrevious = queueManager.canSkipPrevious
            s.canSkipNext = queueManager.canSkipNext
            s.playbackBackend = .avPlayer
            s.isAppleMusicCompanion = false
        }

        if autoPlay {
            let now = ProcessInfo.processInfo.systemUptime
            if lastStartedEventTrackId != track.id || (now - lastStartedEventUptime) >= 0.5 {
                lastStartedEventTrackId = track.id
                lastStartedEventUptime = now
                diagnostics?.record(.playbackStarted)
            }
        }

        updateNowPlayingInfo()
        loadNowPlayingArtwork(for: track, forceReload: false)
        queueManager.saveSnapshotAsync(positionMs: seekToMs)
    }

    private func observePlayerItem(
        _ item: AVPlayerItem,
        loadToken: UUID,
        fileExt: String,
        localPlaybackURL: URL?,
        playedFromCacheKey: String? = nil,
        allowRemoteReResolve: Bool = true
    ) {
        let statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentLoadToken == loadToken else { return }
                switch item.status {
                case .readyToPlay:
                    self.retriedExpiredTrackId = nil
                    self.retriedFormatCorrectionTrackId = nil
                    if item.audioMix == nil && self.equalizerProcessor.isEnabled {
                        self.attachEqualizerTap(to: item, loadToken: loadToken)
                    }
                    let seconds = CMTimeGetSeconds(item.duration)
                    let resolvedDuration: Int64 = (seconds.isFinite && seconds > 0)
                        ? Int64(seconds * 1000.0)
                        : self.state.durationMs
                    if let deferredSeek = self.pendingSeekMs, deferredSeek > 0 {
                        self.pendingSeekMs = nil
                        let target = CMTime(value: deferredSeek, timescale: 1000)
                        self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                    if self.isUserPlayingIntent && item.isPlaybackLikelyToKeepUp &&
                        self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                        self.player.playImmediately(atRate: 1.0)
                    }
                    self.publishProgress(
                        positionMs: self.progress.positionMs,
                        durationMs: resolvedDuration,
                        isPlaying: self.isUserPlayingIntent
                    )
                    self.publishState { s in
                        s.durationMs = resolvedDuration
                        s.isBuffering = false
                        s.canSeek = resolvedDuration > 0
                        s.error = nil
                    }
                    self.updateNowPlayingInfo()
                    self.schedulePostReadyCachingPipeline(loadToken: loadToken, resolvedDurationMs: resolvedDuration)
                case .failed:
                    // 1. Corrupt cached remote file: evict cache key & fall back cleanly to remote stream/re-resolution
                    if let badCacheKey = playedFromCacheKey {
                        self.activeCacheHitKey = nil
                        self.teardown.replaceCachedKey(nil)
                        self.audioCache?.evict(key: badCacheKey)
                        if let current = self.queueManager.currentTrack, !current.isLocal {
                            let canRetryRemoteResolve = allowRemoteReResolve || (self.retriedExpiredTrackId != current.id)
                            self.loadCurrentItem(
                                autoPlay: self.isUserPlayingIntent,
                                seekToMs: self.pendingSeekMs ?? self.progress.positionMs,
                                customHeaders: [:],
                                isAutoAdvance: false,
                                allowRemoteReResolve: canRetryRemoteResolve,
                                allowCacheHit: false
                            )
                            return
                        }
                    }

                    // 2. True local user file: off-main single-budget rescue (FormatFix OR external sandbox stage)
                    //    followed by off-main AVAudioPlayer fallback (0ms MainActor hitch!).
                    if let localURL = localPlaybackURL {
                        self.handleLocalPlaybackFailure(
                            localURL: localURL,
                            avPlayerError: item.error,
                            fileExt: fileExt,
                            loadToken: loadToken
                        )
                        return
                    }

                    // 3. Expired signed CDN URL: auto-refresh once in-place without dropping the queue
                    if allowRemoteReResolve,
                       let current = self.queueManager.currentTrack,
                       !current.isLocal,
                       !current.isVirtualOnlineURI,
                       self.onlineStreamResolver != nil,
                       self.retriedExpiredTrackId != current.id {
                        self.retriedExpiredTrackId = current.id
                        self.queueManager.resetToVirtualOnlineURI(at: self.queueManager.currentIndex)
                        self.loadCurrentItem(
                            autoPlay: self.isUserPlayingIntent,
                            seekToMs: self.progress.positionMs,
                            customHeaders: [:],
                            isAutoAdvance: false,
                            allowRemoteReResolve: false,
                            allowCacheHit: false
                        )
                        return
                    }
                    self.publishPlaybackFailure(
                        error: item.error,
                        fileExt: fileExt,
                        localPlaybackURL: localPlaybackURL
                    )
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        let bufferEmptyObs = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentLoadToken == loadToken, self.activeFallbackPlayer() == nil else { return }
                let empty = item.isPlaybackBufferEmpty
                if self.state.isBuffering != empty {
                    self.publishState { s in
                        s.isBuffering = empty
                    }
                }
            }
        }

        let keepUpObs = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentLoadToken == loadToken, self.activeFallbackPlayer() == nil else { return }
                if item.isPlaybackLikelyToKeepUp && self.state.isBuffering {
                    self.publishState { s in
                        s.isBuffering = false
                    }
                }
            }
        }

        let endObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.currentLoadToken == loadToken, self.activeFallbackPlayer() == nil else { return }
                self.handleTrackEnded()
            }
        }

        let failObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated {
                guard let self, self.currentLoadToken == loadToken, self.activeFallbackPlayer() == nil else { return }
                self.isUserPlayingIntent = false
                let detail = Self.describePlayerError(err, fileExt: fileExt, localURL: localPlaybackURL)
                self.publishProgress(
                    positionMs: self.progress.positionMs,
                    durationMs: self.state.durationMs,
                    isPlaying: false
                )
                self.publishState { s in
                    s.isPlaying = false
                    s.isBuffering = false
                    s.error = err?.localizedDescription ?? "播放中断"
                }
                self.updateNowPlayingInfo()
                self.diagnostics?.recordMessage(category: "PlaybackError", message: detail)
                self.diagnostics?.record(.playbackError)
            }
        }

        teardown.lock.lock()
        teardown.itemStatusObservation = statusObs
        teardown.itemBufferEmptyObservation = bufferEmptyObs
        teardown.itemLikelyToKeepUpObservation = keepUpObs
        teardown.itemEndObserver = endObs
        teardown.itemFailObserver = failObs
        teardown.lock.unlock()
    }

    private func attachEqualizerTap(to item: AVPlayerItem, loadToken: UUID) {
        guard item.audioMix == nil else { return }
        if let urlAsset = item.asset as? AVURLAsset {
            let ext = urlAsset.url.pathExtension.lowercased()
            let lowerURL = urlAsset.url.absoluteString.lowercased()
            if ext == "m3u8" || ext == "m3u" || lowerURL.contains(".m3u8") {
                return
            }
        }

        // Synchronous fast-path: reuse already-loaded AVPlayerItemTrack without an extra async probe.
        if let readyAudioTrack = item.tracks.compactMap(\.assetTrack).first(where: { $0.mediaType == .audio }),
           let mix = equalizerProcessor.makeAudioMix(for: readyAudioTrack) {
            pendingEqualizerTapLoadToken = nil
            item.audioMix = mix
            return
        }

        // Deduplicate in-flight async track loading for the same loadToken (prevents cancellation thrash).
        guard pendingEqualizerTapLoadToken != loadToken else { return }
        pendingEqualizerTapLoadToken = loadToken

        let processor = equalizerProcessor
        let task = Task { [weak self, weak item] in
            defer {
                if let self, self.pendingEqualizerTapLoadToken == loadToken {
                    self.pendingEqualizerTapLoadToken = nil
                }
            }
            guard let item else { return }
            guard let tracks = try? await item.asset.loadTracks(withMediaType: .audio),
                  let audioTrack = tracks.first else {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.currentLoadToken == loadToken,
                  self.player.currentItem === item,
                  item.audioMix == nil,
                  let mix = processor.makeAudioMix(for: audioTrack) else {
                return
            }
            item.audioMix = mix
        }
        teardown.setEqualizerTapTask(task)
    }

    private func handleTrackEnded() {
        if queueManager.repeatMode == .one {
            seek(to: 0)
            play()
            return
        }
        guard queueManager.advanceNext(manual: false) != nil else {
            isUserPlayingIntent = false
            publishProgress(positionMs: state.durationMs, durationMs: state.durationMs, isPlaying: false)
            publishState { s in
                s.isPlaying = false
                s.positionMs = s.durationMs
            }
            updateNowPlayingInfo()
            return
        }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:], isAutoAdvance: true)
    }

    private func resolveVirtualOnlineTrack(
        _ track: PlaybackTrack,
        loadToken: UUID,
        seekToMs: Int64,
        isAutoAdvance: Bool
    ) {
        publishProgress(positionMs: seekToMs, durationMs: track.durationMs, isPlaying: false)
        publishState { s in
            s.queue = queueManager.queue
            s.currentIndex = queueManager.currentIndex
            s.positionMs = seekToMs
            s.durationMs = track.durationMs
            s.isPlaying = false
            s.isBuffering = true
            s.shuffleEnabled = queueManager.shuffleEnabled
            s.repeatMode = queueManager.repeatMode
            s.error = nil
            s.canSeek = false
            s.canSkipPrevious = queueManager.canSkipPrevious
            s.canSkipNext = queueManager.canSkipNext
            s.playbackBackend = .avPlayer
            s.isAppleMusicCompanion = false
        }
        updateNowPlayingInfo()
        loadNowPlayingArtwork(for: track, forceReload: false)

        guard let resolver = onlineStreamResolver else {
            isUserPlayingIntent = false
            publishState { s in
                s.isBuffering = false
                s.error = "暂时未能解析音源"
            }
            diagnostics?.record(.mediaUnavailable)
            return
        }

        let task = Task { [weak self] in
            let resolution = await resolver(track)
            guard !Task.isCancelled,
                  let self,
                  self.currentLoadToken == loadToken,
                  self.queueManager.currentTrack?.id == track.id else {
                return
            }

            let resolvedURL = resolution?.playbackUrl.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let resolution,
               !resolvedURL.isEmpty,
               !resolvedURL.lowercased().hasPrefix("online://"),
               Self.parseTrackURL(resolvedURL) != nil {
                self.consecutiveAutoAdvanceFailures = 0
                let mergedHeaders = track.headers.merging(resolution.headers) { _, new in new }
                let updated = self.queueManager.updateResolvedStream(
                    at: self.queueManager.currentIndex,
                    trackId: track.id,
                    uri: resolvedURL,
                    headers: mergedHeaders,
                    artworkUri: resolution.coverUrl,
                    durationMs: resolution.durationMs
                )
                guard let updated, !updated.isVirtualOnlineURI else { return }
                let targetSeekMs = self.pendingSeekMs ?? seekToMs
                self.loadCurrentItem(
                    autoPlay: self.isUserPlayingIntent,
                    seekToMs: targetSeekMs,
                    customHeaders: mergedHeaders,
                    isAutoAdvance: isAutoAdvance,
                    allowRemoteReResolve: false
                )
                return
            }

            self.diagnostics?.record(.mediaUnavailable)
            let maxAutoSkipRetries = min(3, max(0, self.queueManager.queue.count - 1))
            if isAutoAdvance,
               self.queueManager.repeatMode != .one,
               self.consecutiveAutoAdvanceFailures < maxAutoSkipRetries,
               self.queueManager.advanceNext(manual: false) != nil {
                self.consecutiveAutoAdvanceFailures += 1
                self.loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:], isAutoAdvance: true)
                return
            }

            self.isUserPlayingIntent = false
            self.publishProgress(positionMs: 0, durationMs: track.durationMs, isPlaying: false)
            self.publishState { s in
                s.queue = self.queueManager.queue
                s.currentIndex = self.queueManager.currentIndex
                s.isPlaying = false
                s.isBuffering = false
                s.canSeek = false
                s.canSkipPrevious = self.queueManager.canSkipPrevious
                s.canSkipNext = self.queueManager.canSkipNext
                s.error = "暂时未能解析音源"
            }
            self.updateNowPlayingInfo()
        }
        teardown.setVirtualResolveTask(task)
    }

    private func releaseActiveResources() {
        teardown.replaceScopedURLs([])
        teardown.replaceCachedKey(nil)
    }

    // MARK: - Serialized Post-Ready Current-Track Cache -> Silent Next-Track Precache

    private func schedulePostReadyCachingPipeline(loadToken: UUID, resolvedDurationMs: Int64) {
        guard audioCache != nil else { return }
        let remoteToCache = currentRemoteSourceForCache
        let cache = audioCache
        let task = Task { [weak self] in
            // 1.5s settle guard so rapid track skips never waste bandwidth and initial AVPlayer buffer isn't starved
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.currentLoadToken == loadToken,
                  self.isUserPlayingIntent,
                  let cache else {
                return
            }

            // Step A: Cache currently playing remote stream to disk (populates Settings Online Audio Cache!)
            if let remote = remoteToCache, cache.cachedEntry(forKey: remote.trackKey) == nil {
                let effectiveDur = max(resolvedDurationMs, remote.expectedDurationMs)
                _ = await cache.precache(
                    url: remote.url,
                    headers: remote.headers,
                    trackKey: remote.trackKey,
                    expectedDurationMs: effectiveDur,
                    fileExtension: nil
                )
            }

            // Step B: Sequentially pre-resolve & pre-cache next upcoming track (zero weak-cellular contention)
            guard !Task.isCancelled, self.currentLoadToken == loadToken else { return }
            await self.precacheNextUpcomingTrack(loadToken: loadToken, cache: cache)
        }
        teardown.setPrecachePipelineTask(task)
    }

    private func scheduleNextTrackPrecacheOnly(loadToken: UUID) {
        guard let cache = audioCache, isUserPlayingIntent else { return }
        let mode1AppleMusicReady = (activeBackend == .appleMusic && !isCompanionSession && !state.isBuffering)
        guard player.currentItem?.status == .readyToPlay || activeFallbackPlayer() != nil || mode1AppleMusicReady else { return }
        let remoteToCache = currentRemoteSourceForCache
        let task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, self.currentLoadToken == loadToken, self.isUserPlayingIntent else {
                return
            }
            // Preserve current-track caching if queue/mode changed during the initial 1.5s settle window
            if let remote = remoteToCache, cache.cachedEntry(forKey: remote.trackKey) == nil {
                let effectiveDur = max(self.state.durationMs, remote.expectedDurationMs)
                _ = await cache.precache(
                    url: remote.url,
                    headers: remote.headers,
                    trackKey: remote.trackKey,
                    expectedDurationMs: effectiveDur,
                    fileExtension: nil
                )
            }
            guard !Task.isCancelled, self.currentLoadToken == loadToken else { return }
            await self.precacheNextUpcomingTrack(loadToken: loadToken, cache: cache)
        }
        teardown.setPrecachePipelineTask(task)
    }

    private func precacheNextUpcomingTrack(loadToken: UUID, cache: AudioCacheManagerProtocol) async {
        guard !Task.isCancelled, currentLoadToken == loadToken else { return }
        guard let nextIndex = queueManager.upcomingTrackIndices(limit: 1).first,
              nextIndex >= 0, nextIndex < queueManager.queue.count else {
            return
        }
        let nextTrack = queueManager.queue[nextIndex]
        guard !nextTrack.isLocal, !nextTrack.isAppleMusicURI else { return }

        let qualityTag = cacheQualityTag
        let nextKey = AudioCacheManager.trackCacheKey(trackId: nextTrack.id, qualityTag: qualityTag)
        if cache.cachedEntry(forKey: nextKey) != nil {
            return
        }

        if nextTrack.isVirtualOnlineURI {
            guard let resolver = onlineStreamResolver else { return }
            guard let resolution = await resolver(nextTrack) else { return }
            guard !Task.isCancelled, currentLoadToken == loadToken else { return }
            let resolvedURLStr = resolution.playbackUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !resolvedURLStr.isEmpty,
                  !resolvedURLStr.lowercased().hasPrefix("online://"),
                  !resolvedURLStr.lowercased().hasPrefix("\(AppleMusicConstants.uriScheme)://"),
                  let resolvedURL = Self.parseTrackURL(resolvedURLStr),
                  !resolvedURL.isFileURL else {
                return
            }
            let mergedHeaders = nextTrack.headers.merging(resolution.headers) { _, new in new }
            // Match exact upcoming index (never firstIndex!) so duplicate track IDs in a playlist cannot overwrite currentTrack
            let targetIndex: Int?
            if nextIndex < queueManager.queue.count, queueManager.queue[nextIndex].id == nextTrack.id {
                targetIndex = nextIndex
            } else if let refreshedNext = queueManager.upcomingTrackIndices(limit: 1).first,
                      refreshedNext < queueManager.queue.count,
                      queueManager.queue[refreshedNext].id == nextTrack.id {
                targetIndex = refreshedNext
            } else {
                targetIndex = nil
            }
            if let targetIndex {
                _ = queueManager.updateResolvedStream(
                    at: targetIndex,
                    trackId: nextTrack.id,
                    uri: resolvedURLStr,
                    headers: mergedHeaders,
                    artworkUri: resolution.coverUrl,
                    durationMs: resolution.durationMs
                )
            }
            let expectedDur = max(nextTrack.durationMs, resolution.durationMs ?? 0)
            _ = await cache.precache(
                url: resolvedURL,
                headers: mergedHeaders,
                trackKey: nextKey,
                expectedDurationMs: expectedDur,
                fileExtension: nil
            )
        } else if let directURL = Self.parseTrackURL(nextTrack.uri), !directURL.isFileURL {
            _ = await cache.precache(
                url: directURL,
                headers: nextTrack.headers,
                trackKey: nextKey,
                expectedDurationMs: nextTrack.durationMs,
                fileExtension: nil
            )
        }
    }

    private func installTimeObserver() {
        let interval = CMTime(value: 200, timescale: 1000) // 200ms cadence for word-by-word lyrics
        let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.activeFallbackPlayer() == nil, self.player.currentItem != nil else { return }
                let seconds = CMTimeGetSeconds(time)
                guard seconds.isFinite && seconds >= 0 else { return }
                let posMs = Int64(seconds * 1000.0)
                let ratePlaying = self.player.timeControlStatus == .playing || (self.player.rate > 0)
                let buffering = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate

                // Stream 200ms ticks ONLY through decoupled progressPublisher (zero whole-app SwiftUI invalidations!).
                self.publishProgress(positionMs: posMs, durationMs: self.state.durationMs, isPlaying: ratePlaying)

                // Publish discrete state ONLY if play/buffering flags actually transitioned.
                if self.state.isPlaying != ratePlaying || self.state.isBuffering != buffering {
                    self.publishState { s in
                        s.isPlaying = ratePlaying
                        s.isBuffering = buffering
                        s.positionMs = posMs
                    }
                }
            }
        }
        teardown.lock.lock()
        teardown.timeObserverToken = token
        teardown.lock.unlock()
    }

    // MARK: - AVAudioSession & System Notifications

    private func configureAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
        } catch {
            diagnostics?.recordMessage(category: "AudioSession", message: "Category error: \(error.localizedDescription)")
        }
        #endif
    }

    private func activateAudioSession() {
        #if os(iOS)
        // Cancel any pending off-main deactivation so rapid Local -> AppleMusic -> Local skips can never kill our active session
        teardown.markAudioSessionWanted(true)
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback {
                try session.setCategory(.playback, mode: .default, options: [])
            }
            try session.setActive(true)
        } catch {
            diagnostics?.recordMessage(category: "AudioSession", message: "Activation error: \(error.localizedDescription)")
        }
        #endif
    }

    private func configureNotifications() {
        #if os(iOS)
        let intObs = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleInterruption(notification)
            }
        }

        let routeObs = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleRouteChange(notification)
            }
        }

        teardown.lock.lock()
        teardown.interruptionObserver = intObs
        teardown.routeChangeObserver = routeObs
        teardown.lock.unlock()
        #endif
    }

    #if os(iOS)
    private func handleInterruption(_ notification: Notification) {
        // System Music daemon manages its own audio session; never let an Apple Music
        // interruption later auto-resume a dormant local AVPlayer track.
        guard activeBackend != .appleMusic else {
            shouldResumeAfterInterruption = false
            return
        }
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }
        switch type {
        case .began:
            shouldResumeAfterInterruption = isUserPlayingIntent || state.isPlaying
            pause()
        case .ended:
            let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            let shouldResume = shouldResumeAfterInterruption
            shouldResumeAfterInterruption = false
            if shouldResume && options.contains(.shouldResume) {
                play()
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ notification: Notification) {
        refreshAvailableOutputsAsync()
        guard activeBackend != .appleMusic else { return }
        guard let info = notification.userInfo,
              let reasonRaw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
            return
        }
        if reason == .oldDeviceUnavailable {
            pause()
        }
    }
    #endif

    private func deactivateAudioSessionForAppleMusic() {
        #if os(iOS)
        // Set wantsAudioSessionActive = false BEFORE spawning Task.detached so the detached worker never sees stale `true`
        teardown.markAudioSessionWanted(false)
        let teardownRef = teardown
        let task = Task.detached(priority: .utility) {
            guard !Task.isCancelled, teardownRef.shouldDeactivateAudioSession() else { return }
            // Omit .notifyOthersOnDeactivation so unrelated paused apps (Podcasts/Spotify) are not woken up
            try? AVAudioSession.sharedInstance().setActive(false)
        }
        teardown.attachAudioSessionDeactivateTask(task)
        #endif
    }

    private func refreshAvailableOutputsAsync() {
        #if os(iOS)
        Task.detached(priority: .utility) { [weak self] in
            let route = AVAudioSession.sharedInstance().currentRoute
            let outputs = route.outputs.map { output in
                AudioOutputRoute(
                    id: output.uid,
                    name: output.portName,
                    portType: output.portType.rawValue,
                    isSelected: true
                )
            }
            await MainActor.run { [weak self] in
                guard let self, self.cachedAvailableOutputs != outputs else { return }
                self.cachedAvailableOutputs = outputs
            }
        }
        #endif
    }

    // MARK: - Lock Screen Now Playing & Remote Commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        var targets: [(command: MPRemoteCommand, target: Any)] = []

        center.playCommand.isEnabled = true
        targets.append((center.playCommand, center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }))

        center.pauseCommand.isEnabled = true
        targets.append((center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }))

        center.togglePlayPauseCommand.isEnabled = true
        targets.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }))

        center.nextTrackCommand.isEnabled = false
        targets.append((center.nextTrackCommand, center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }))

        center.previousTrackCommand.isEnabled = false
        targets.append((center.previousTrackCommand, center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }))

        center.changePlaybackPositionCommand.isEnabled = false
        targets.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetMs = Int64(positionEvent.positionTime * 1000.0)
            Task { @MainActor in self?.seek(to: targetMs) }
            return .success
        }))

        teardown.lock.lock()
        teardown.remoteCommandTargets = targets
        teardown.lock.unlock()
    }

    private func updateRemoteCommandAvailability() {
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = state.canSkipNext
        center.previousTrackCommand.isEnabled = state.canSkipPrevious
        center.changePlaybackPositionCommand.isEnabled = state.canSeek && state.durationMs > 0
    }

    private func updateNowPlayingInfo() {
        // System Music daemon owns Lock Screen Now Playing whenever Apple Music backend is active
        guard activeBackend != .appleMusic else { return }
        updateRemoteCommandAvailability()
        guard let track = queueManager.currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(progress.positionMs) / 1000.0,
            MPNowPlayingInfoPropertyPlaybackRate: state.isPlaying ? 1.0 : 0.0
        ]
        if state.durationMs > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(state.durationMs) / 1000.0
        }
        if let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadNowPlayingArtwork(for track: PlaybackTrack, forceReload: Bool) {
        #if canImport(UIKit)
        let key = track.artworkUri ?? track.id
        if !forceReload && nowPlayingArtworkKey == key && nowPlayingArtwork != nil { return }
        nowPlayingArtworkKey = key
        nowPlayingArtwork = nil
        teardown.setArtworkTask(nil)

        guard let artString = track.artworkUri, let url = Self.parseTrackURL(artString) else { return }
        let fileAccess: (url: URL, scopedRoots: [URL])?
        if url.isFileURL {
            fileAccess = resolvedAccessProvider?(url) ?? (url, url.startAccessingSecurityScopedResource() ? [url] : [])
        } else {
            fileAccess = nil
        }
        let task = Task.detached(priority: .utility) { [weak self] in
            let data: Data?
            if let access = fileAccess {
                defer {
                    for root in access.scopedRoots { root.stopAccessingSecurityScopedResource() }
                }
                data = try? Data(contentsOf: access.url)
            } else {
                var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 5.0)
                req.setValue("Mozilla/5.0 PrismFlow/1.0", forHTTPHeaderField: "User-Agent")
                if let referer = Self.artworkReferer(for: url) {
                    req.setValue(referer, forHTTPHeaderField: "Referer")
                }
                data = try? await URLSession.shared.data(for: req).0
            }
            guard !Task.isCancelled, let data, let image = UIImage(data: data) else { return }
            let size = image.size
            await MainActor.run { [weak self] in
                guard let self, self.nowPlayingArtworkKey == key else { return }
                self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: size) { _ in image }
                self.updateNowPlayingInfo()
            }
        }
        teardown.setArtworkTask(task)
        #endif
    }

    // MARK: - Helpers

    private static func makeAVURLAsset(url: URL, headers: [String: String]) -> AVURLAsset {
        let ext = url.pathExtension.lowercased()
        let isFlac = ext == "flac" || (ext.isEmpty && url.lastPathComponent.lowercased().contains(".flac"))
        if url.isFileURL {
            if isFlac {
                return AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            }
            return AVURLAsset(url: url, options: nil)
        }
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        if isFlac {
            // NetEase/China CDNs frequently serve `.flac` with `Content-Type: audio/mpeg`, which breaks AVPlayer seeking
            options[AVURLAssetPreferPreciseDurationAndTimingKey] = true
            options[AVURLAssetOverrideMIMETypeKey] = "audio/flac"
        }
        return AVURLAsset(url: url, options: options.isEmpty ? nil : options)
    }

    private func reloadCorrectedLocalURL(_ correctedURL: URL, autoPlay: Bool, seekToMs: Int64) {
        let loadToken = UUID()
        currentLoadToken = loadToken
        pendingEqualizerTapLoadToken = nil
        pendingSeekMs = seekToMs > 0 ? seekToMs : nil
        teardown.cleanupItemObservers(stopFallback: true)
        if autoPlay {
            activateAudioSession()
        }
        let asset = Self.makeAVURLAsset(url: correctedURL, headers: [:])
        let item = AVPlayerItem(asset: asset)
        observePlayerItem(
            item,
            loadToken: loadToken,
            fileExt: correctedURL.pathExtension.lowercased(),
            localPlaybackURL: correctedURL,
            playedFromCacheKey: nil,
            allowRemoteReResolve: false
        )
        player.replaceCurrentItem(with: item)
        if equalizerProcessor.isEnabled {
            attachEqualizerTap(to: item, loadToken: loadToken)
        }
        if seekToMs > 0 {
            let target = CMTime(value: seekToMs, timescale: 1000)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if autoPlay {
            player.play()
        }
    }

    private func publishPlaybackFailure(error: Error?, fileExt: String, localPlaybackURL: URL?) {
        isUserPlayingIntent = false
        let errorDetail = Self.describePlayerError(error, fileExt: fileExt, localURL: localPlaybackURL)
        let message = error?.localizedDescription ?? "音频加载失败"
        publishProgress(
            positionMs: progress.positionMs,
            durationMs: state.durationMs,
            isPlaying: false
        )
        publishState { s in
            s.isPlaying = false
            s.isBuffering = false
            s.error = message
        }
        updateNowPlayingInfo()
        diagnostics?.recordMessage(category: "PlaybackError", message: errorDetail)
        diagnostics?.record(.playbackError)
    }

    nonisolated private static func artworkReferer(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if host.contains("126.net") || host.contains("163.com") {
            return "https://music.163.com/"
        }
        if host.contains("gtimg.cn") || host.contains("qq.com") {
            return "https://y.qq.com/"
        }
        if host.contains("kuwo.cn") {
            return "https://www.kuwo.cn/"
        }
        if host.contains("migu.cn") {
            return "https://music.migu.cn/"
        }
        if host.contains("kugou.com") {
            return "https://www.kugou.com/"
        }
        return nil
    }

    nonisolated private static func parseTrackURL(_ uriString: String) -> URL? {
        SandboxPathRebaser.parseFileURL(uriString)
    }

    nonisolated private static func describePlayerError(
        _ error: Error?,
        fileExt: String,
        localURL: URL? = nil,
        fallbackError: Error? = nil
    ) -> String {
        var parts: [String] = ["ext=\(fileExt)"]
        if let nsError = error as NSError? {
            parts.append("domain=\(nsError.domain)")
            parts.append("code=\(nsError.code)")
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
                parts.append("underlying=\(underlying.domain):\(underlying.code)")
            }
            let desc = nsError.localizedDescription
                .replacingOccurrences(of: #"(?i)\b(?:https?|file|content)://\S+"#, with: "[redacted]", options: .regularExpression)
                .prefix(120)
            parts.append("msg=\(desc)")
        } else {
            parts.append("unknown-error")
        }
        if let fbErr = fallbackError as NSError? {
            parts.append("avAudio=\(fbErr.domain):\(fbErr.code)")
        }
        if let localURL {
            let info = inspectLocalAudioContainer(at: localURL)
            if !info.magicHex.isEmpty {
                parts.append("magic=\(info.magicHex)")
            }
            if let brand = info.ftypBrand {
                parts.append("ftyp=\(brand)")
            }
            parts.append("bytes=\(info.fileSizeBytes)")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Local Container Sniffing & CoreAudio AVAudioPlayer Fallback

    nonisolated public static func detectContainer(from header: Data) -> (extension: String?, ftypBrand: String?) {
        let bytes = [UInt8](header.prefix(16))
        guard bytes.count >= 4 else { return (nil, nil) }

        if bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 { // "ID3"
            return ("mp3", nil)
        }
        if bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43 { // "fLaC"
            return ("flac", nil)
        }
        if bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53 { // "OggS"
            return ("ogg", nil)
        }
        if bytes[0] == 0x63 && bytes[1] == 0x61 && bytes[2] == 0x66 && bytes[3] == 0x66 { // "caff"
            return ("caf", nil)
        }
        if bytes.count >= 12 &&
            bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
            bytes[8] == 0x57 && bytes[9] == 0x41 && bytes[10] == 0x56 && bytes[11] == 0x45 { // RIFF..WAVE
            return ("wav", nil)
        }
        if bytes.count >= 12 &&
            bytes[0] == 0x46 && bytes[1] == 0x4F && bytes[2] == 0x52 && bytes[3] == 0x4D &&
            bytes[8] == 0x41 && bytes[9] == 0x49 && bytes[10] == 0x46 { // FORM..AIFF/AIFC
            return ("aiff", nil)
        }
        if bytes.count >= 12 &&
            bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 { // ....ftyp
            let brandBytes = bytes[8..<12]
            let brand = String(bytes: brandBytes, encoding: .ascii)?
                .trimmingCharacters(in: .controlCharacters)
            return ("m4a", brand)
        }
        // ADTS AAC sync: FF F1 / FF F9
        if bytes[0] == 0xFF && (bytes[1] == 0xF1 || bytes[1] == 0xF9) {
            return ("aac", nil)
        }
        // Raw MP3 frame sync (MPEG1/2 Layer III): FF FB / FF FA / FF F3 / FF F2 / FF E3 / FF E2
        if bytes[0] == 0xFF && [0xFB, 0xFA, 0xF3, 0xF2, 0xE3, 0xE2].contains(bytes[1]) {
            return ("mp3", nil)
        }
        return (nil, nil)
    }

    nonisolated public static func inspectLocalAudioContainer(at url: URL) -> LocalAudioContainerInfo {
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return LocalAudioContainerInfo(detectedExtension: nil, ftypBrand: nil, magicHex: "", fileSizeBytes: size)
        }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        var detected = detectContainer(from: header)

        // Real-world FLAC / AAC files frequently carry a prepended ID3v2 tag.
        // Skip `10 + syncSafeSize` and sniff the underlying stream before defaulting to `.mp3`.
        if header.count >= 10,
           header[header.startIndex] == 0x49,
           header[header.startIndex + 1] == 0x44,
           header[header.startIndex + 2] == 0x33 {
            let b6 = header[header.startIndex + 6]
            let b7 = header[header.startIndex + 7]
            let b8 = header[header.startIndex + 8]
            let b9 = header[header.startIndex + 9]
            if b6 <= 127 && b7 <= 127 && b8 <= 127 && b9 <= 127 {
                let tagSize = (UInt64(b6) << 21) | (UInt64(b7) << 14) | (UInt64(b8) << 7) | UInt64(b9)
                let flags = header[header.startIndex + 5]
                let footerSize: UInt64 = (flags & 0x10) != 0 ? 10 : 0
                let audioOffset = 10 + tagSize + footerSize
                if audioOffset < UInt64(max(0, size)) {
                    try? handle.seek(toOffset: audioOffset)
                    if let payloadHeader = try? handle.read(upToCount: 16), payloadHeader.count >= 4 {
                        let inner = detectContainer(from: payloadHeader)
                        if inner.extension != nil {
                            detected = inner
                        }
                    }
                }
            }
        }

        let hex = header.prefix(12).map { String(format: "%02x", $0) }.joined()
        return LocalAudioContainerInfo(
            detectedExtension: detected.extension,
            ftypBrand: detected.ftypBrand,
            magicHex: hex,
            fileSizeBytes: size
        )
    }

    nonisolated public static func resolveFormatCorrectedURL(
        for url: URL,
        info providedInfo: LocalAudioContainerInfo? = nil
    ) -> (url: URL, correctedFrom: String?, correctedTo: String?) {
        guard url.isFileURL else { return (url, nil, nil) }
        let info = providedInfo ?? inspectLocalAudioContainer(at: url)
        guard let realExt = info.detectedExtension else { return (url, nil, nil) }
        let declaredExt = url.pathExtension.lowercased()
        let mp4Group: Set<String> = ["m4a", "mp4", "m4b"]
        let aiffGroup: Set<String> = ["aif", "aiff", "aifc"]
        if declaredExt == realExt ||
            (realExt == "m4a" && mp4Group.contains(declaredExt)) ||
            (realExt == "aiff" && aiffGroup.contains(declaredExt)) {
            return (url, nil, nil)
        }

        let fixDir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismFlowFormatFix", isDirectory: true)
        try? FileManager.default.createDirectory(at: fixDir, withIntermediateDirectories: true)
        let modMs = Int64(((try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0) * 1000)
        let key = SHA256.hash(data: Data("\(url.path)|\(info.fileSizeBytes)|\(modMs)".utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        let target = fixDir.appendingPathComponent("\(key).\(realExt)", isDirectory: false)
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            return (target, declaredExt, realExt)
        }
        // Clean up any stale/dangling inode before writing; never use symlinks (mediaserverd rejects external symlink targets)
        try? fm.removeItem(at: target)
        if (try? fm.linkItem(at: url, to: target)) != nil {
            return (target, declaredExt, realExt)
        }
        if (try? fm.copyItem(at: url, to: target)) != nil {
            return (target, declaredExt, realExt)
        }
        return (url, nil, nil)
    }

    private func activeFallbackPlayer() -> AVAudioPlayer? {
        teardown.lock.lock()
        defer { teardown.lock.unlock() }
        return teardown.fallbackAudioPlayer
    }

    private final class PreparedAudioPlayerBox: @unchecked Sendable {
        let player: AVAudioPlayer
        init(_ player: AVAudioPlayer) { self.player = player }
    }

    private enum LocalRecoveryOutcome: Sendable {
        case reloadURL(URL, reason: String)
        case preparedFallback(PreparedAudioPlayerBox, diagnosticReason: String)
        case failed(Error)
    }

    nonisolated private static func isURLInsideAppSandbox(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let normalize: (String) -> String = { raw in
            raw.hasPrefix("/private/var/") ? String(raw.dropFirst("/private".count)) : raw
        }
        let path = normalize(url.standardizedFileURL.path)
        let candidates = [
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.standardizedFileURL.path,
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.standardizedFileURL.path,
            FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.standardizedFileURL.path,
            FileManager.default.temporaryDirectory.standardizedFileURL.path
        ].compactMap { $0 }.map(normalize)
        return candidates.contains { base in
            let prefix = base.hasSuffix("/") ? base : base + "/"
            return path.hasPrefix(prefix)
        }
    }

    /// Stages an external Files/iCloud Drive audio file into `tmp/PrismFlowLocalStage/` so `mediaserverd`
    /// XPC can open it natively in `AVPlayer` with 10-band EQ support. Prefers zero-copy `linkItem`,
    /// falls back to `copyItem` only when `<= 40 MB`, and LRU-prunes the staging directory to `256 MB`
    /// off-main while skipping the active file.
    nonisolated private static func stageExternalLocalFileIntoSandbox(_ sourceURL: URL) -> URL? {
        guard sourceURL.isFileURL, !isURLInsideAppSandbox(sourceURL) else { return nil }
        let maxCopyBytes: Int64 = 40 * 1024 * 1024
        let stageBudgetBytes: Int64 = 256 * 1024 * 1024
        let fm = FileManager.default
        let vals = try? sourceURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(vals?.fileSize ?? 0)
        let modMs = Int64((vals?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)

        let ext = sourceURL.pathExtension.lowercased()
        let safeExt = ext.isEmpty ? "m4a" : ext
        let stageDir = fm.temporaryDirectory.appendingPathComponent("PrismFlowLocalStage", isDirectory: true)
        try? fm.createDirectory(at: stageDir, withIntermediateDirectories: true)

        let key = SHA256.hash(data: Data("\(sourceURL.path)|\(size)|\(modMs)".utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        let target = stageDir.appendingPathComponent("\(key).\(safeExt)", isDirectory: false)

        if fm.fileExists(atPath: target.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return target
        }

        if (try? fm.linkItem(at: sourceURL, to: target)) != nil {
            pruneLocalStageDirectory(stageDir, excluding: target, limitBytes: stageBudgetBytes)
            return target
        }

        guard size > 0 && size <= maxCopyBytes else { return nil }
        if (try? fm.copyItem(at: sourceURL, to: target)) != nil {
            pruneLocalStageDirectory(stageDir, excluding: target, limitBytes: stageBudgetBytes)
            return target
        }
        return nil
    }

    nonisolated private static func pruneLocalStageDirectory(_ dir: URL, excluding activeURL: URL, limitBytes: Int64) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, mod: Date)] = []
        var total: Int64 = 0
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  v.isRegularFile == true else { continue }
            let sz = Int64(v.fileSize ?? 0)
            total += sz
            entries.append((u, sz, v.contentModificationDate ?? .distantPast))
        }
        guard total > limitBytes else { return }
        entries.sort { $0.mod < $1.mod }
        for item in entries {
            if total <= limitBytes { break }
            if item.url.path == activeURL.path { continue }
            if (try? fm.removeItem(at: item.url)) != nil {
                total = max(0, total - item.size)
            }
        }
    }

    nonisolated private static func describeFallbackReason(
        avPlayerError: Error?,
        fileExt: String,
        localURL: URL,
        inSandbox: Bool
    ) -> String {
        var parts: [String] = ["ext=\(fileExt)"]
        if let nsErr = avPlayerError as NSError? {
            parts.append("avDomain=\(nsErr.domain)")
            parts.append("avCode=\(nsErr.code)")
            if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError {
                parts.append("underlying=\(underlying.domain):\(underlying.code)")
            }
        }
        let info = inspectLocalAudioContainer(at: localURL)
        if let ftyp = info.ftypBrand, !ftyp.isEmpty {
            parts.append("ftyp=\(ftyp)")
        }
        parts.append("inSandbox=\(inSandbox)")
        return "Fallback AVAudioPlayer engaged (\(parts.joined(separator: " ")))"
    }

    private func handleLocalPlaybackFailure(
        localURL: URL,
        avPlayerError: Error?,
        fileExt: String,
        loadToken: UUID
    ) {
        let currentId = queueManager.currentTrack?.id
        let allowPreFallbackRescue: Bool
        if let currentId, retriedFormatCorrectionTrackId != currentId {
            retriedFormatCorrectionTrackId = currentId
            allowPreFallbackRescue = true
        } else {
            allowPreFallbackRescue = false
        }

        let failedError = avPlayerError
        let resumePos = progress.positionMs
        // Acquire dedicated security-scoped access for the detached task so MainActor track skips/stops
        // can never revoke the external file's read permission mid-copy or mid-AVAudioPlayer init.
        let dedicatedAccess: (url: URL, scopedRoots: [URL]) = resolvedAccessProvider?(localURL)
            ?? (url: localURL, scopedRoots: localURL.startAccessingSecurityScopedResource() ? [localURL] : [])
        let accessURL = dedicatedAccess.url
        let dedicatedScopedRoots = dedicatedAccess.scopedRoots

        let recoveryTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                for root in dedicatedScopedRoots {
                    root.stopAccessingSecurityScopedResource()
                }
            }
            let inSandbox = Self.isURLInsideAppSandbox(accessURL)
            let outcome: LocalRecoveryOutcome

            if allowPreFallbackRescue {
                let sniffed = Self.resolveFormatCorrectedURL(for: accessURL)
                if let fromExt = sniffed.correctedFrom, let toExt = sniffed.correctedTo, sniffed.url != accessURL {
                    outcome = .reloadURL(sniffed.url, reason: "FormatFix ext=\(fromExt) -> \(toExt)")
                } else if !inSandbox, let stagedURL = Self.stageExternalLocalFileIntoSandbox(accessURL) {
                    outcome = .reloadURL(stagedURL, reason: "SandboxStage ext=\(fileExt)")
                } else {
                    outcome = Self.prepareFallbackPlayerOffMain(
                        url: accessURL,
                        avPlayerError: failedError,
                        fileExt: fileExt,
                        inSandbox: inSandbox
                    )
                }
            } else {
                outcome = Self.prepareFallbackPlayerOffMain(
                    url: accessURL,
                    avPlayerError: failedError,
                    fileExt: fileExt,
                    inSandbox: inSandbox
                )
            }

            await MainActor.run { [weak self] in
                guard let self else {
                    if case let .preparedFallback(box, _) = outcome {
                        box.player.stop()
                    }
                    return
                }
                self.teardown.clearLocalFailureRecovery(for: loadToken)
                guard self.currentLoadToken == loadToken else {
                    if case let .preparedFallback(box, _) = outcome {
                        box.player.stop()
                    }
                    return
                }
                switch outcome {
                case let .reloadURL(newURL, reason):
                    self.diagnostics?.recordMessage(category: "Playback", message: reason)
                    self.reloadCorrectedLocalURL(
                        newURL,
                        autoPlay: self.isUserPlayingIntent,
                        seekToMs: self.pendingSeekMs ?? resumePos
                    )
                case let .preparedFallback(box, diagnosticReason):
                    self.engagePreparedFallbackAudioPlayer(
                        box.player,
                        url: accessURL,
                        avPlayerError: failedError,
                        fileExt: fileExt,
                        diagnosticReason: diagnosticReason
                    )
                case let .failed(fallbackError):
                    self.isUserPlayingIntent = false
                    let detail = Self.describePlayerError(failedError, fileExt: fileExt, localURL: accessURL, fallbackError: fallbackError)
                    let message = failedError?.localizedDescription ?? "音频加载失败"
                    self.publishProgress(positionMs: self.progress.positionMs, durationMs: self.state.durationMs, isPlaying: false)
                    self.publishState { s in
                        s.isPlaying = false
                        s.isBuffering = false
                        s.error = message
                    }
                    self.updateNowPlayingInfo()
                    self.diagnostics?.recordMessage(category: "PlaybackError", message: detail)
                    self.diagnostics?.record(.playbackError)
                }
            }
        }
        teardown.setLocalFailureRecoveryTask(recoveryTask, loadToken: loadToken)
    }

    nonisolated private static func prepareFallbackPlayerOffMain(
        url: URL,
        avPlayerError: Error?,
        fileExt: String,
        inSandbox: Bool
    ) -> LocalRecoveryOutcome {
        do {
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            guard audioPlayer.prepareToPlay() else {
                throw NSError(domain: "PrismFlowAudio", code: -1, userInfo: [NSLocalizedDescriptionKey: "AVAudioPlayer prepareToPlay failed"])
            }
            let reason = describeFallbackReason(
                avPlayerError: avPlayerError,
                fileExt: fileExt,
                localURL: url,
                inSandbox: inSandbox
            )
            return .preparedFallback(PreparedAudioPlayerBox(audioPlayer), diagnosticReason: reason)
        } catch {
            return .failed(error)
        }
    }

    private func engagePreparedFallbackAudioPlayer(
        _ audioPlayer: AVAudioPlayer,
        url: URL,
        avPlayerError: Error?,
        fileExt: String,
        diagnosticReason: String
    ) {
        audioPlayer.delegate = self

        // Rotate load token so stale AVPlayerItem KVO tasks can NEVER mutate state while AVAudioPlayer plays
        let fallbackToken = UUID()
        currentLoadToken = fallbackToken
        teardown.cleanupItemObservers(stopFallback: true)
        player.pause()
        player.replaceCurrentItem(with: nil)

        let durationMs = max(state.durationMs, Int64(max(0, audioPlayer.duration) * 1000.0))
        let targetSeekMs = pendingSeekMs ?? progress.positionMs
        pendingSeekMs = nil
        if targetSeekMs > 0 {
            let maxSec = max(0, audioPlayer.duration)
            audioPlayer.currentTime = maxSec > 0 ? min(Double(targetSeekMs) / 1000.0, maxSec) : Double(targetSeekMs) / 1000.0
        }

        let wantPlay = isUserPlayingIntent
        var actuallyPlaying = false
        if wantPlay {
            activateAudioSession()
            actuallyPlaying = audioPlayer.play()
            if !actuallyPlaying {
                isUserPlayingIntent = false
                let playErr = NSError(domain: "PrismFlowAudio", code: -2, userInfo: [NSLocalizedDescriptionKey: "AVAudioPlayer play returned false"])
                let detail = Self.describePlayerError(avPlayerError, fileExt: fileExt, localURL: url, fallbackError: playErr)
                publishProgress(positionMs: progress.positionMs, durationMs: state.durationMs, isPlaying: false)
                publishState { s in
                    s.isPlaying = false
                    s.isBuffering = false
                    s.error = avPlayerError?.localizedDescription ?? "音频加载失败"
                }
                updateNowPlayingInfo()
                diagnostics?.recordMessage(category: "PlaybackError", message: detail)
                diagnostics?.record(.playbackError)
                return
            }
        }

        // DispatchSourceTimer on .main ticks smoothly during UIScrollView scroll & cancels safely from any thread in deinit
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.currentLoadToken == fallbackToken,
                      let fb = self.activeFallbackPlayer() else { return }
                let posMs = Int64(max(0, fb.currentTime) * 1000.0)
                let durMs = max(self.state.durationMs, Int64(max(0, fb.duration) * 1000.0))
                let fbPlaying = fb.isPlaying
                self.publishProgress(positionMs: posMs, durationMs: durMs, isPlaying: fbPlaying)
                if self.state.isPlaying != fbPlaying {
                    self.publishState { s in
                        s.isPlaying = fbPlaying
                        s.positionMs = posMs
                    }
                }
            }
        }
        timer.resume()

        teardown.lock.lock()
        teardown.fallbackAudioPlayer = audioPlayer
        teardown.fallbackTimer = timer
        teardown.lock.unlock()

        publishProgress(positionMs: targetSeekMs, durationMs: durationMs, isPlaying: actuallyPlaying)
        publishState { s in
            s.durationMs = durationMs
            s.isPlaying = actuallyPlaying
            s.isBuffering = false
            s.canSeek = durationMs > 0
            s.error = nil
        }
        diagnostics?.recordMessage(category: "Playback", message: diagnosticReason)
        updateNowPlayingInfo()
        if actuallyPlaying {
            scheduleNextTrackPrecacheOnly(loadToken: fallbackToken)
        }
    }

    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.activeFallbackPlayer() === player else { return }
            if flag {
                self.handleTrackEnded()
            } else {
                self.isUserPlayingIntent = false
                self.publishProgress(positionMs: self.progress.positionMs, durationMs: self.state.durationMs, isPlaying: false)
                self.publishState { s in
                    s.isPlaying = false
                    s.error = "音频播放未能正常完成"
                }
                self.updateNowPlayingInfo()
                self.diagnostics?.record(.playbackError)
            }
        }
    }

    nonisolated public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let message = error?.localizedDescription ?? "音频解码失败"
        let detail = Self.describePlayerError(error, fileExt: "fallback")
        Task { @MainActor [weak self] in
            guard let self, self.activeFallbackPlayer() === player else { return }
            self.isUserPlayingIntent = false
            self.teardown.stopFallbackPlayer()
            self.publishProgress(positionMs: self.progress.positionMs, durationMs: self.state.durationMs, isPlaying: false)
            self.publishState { s in
                s.isPlaying = false
                s.isBuffering = false
                s.error = message
            }
            self.updateNowPlayingInfo()
            self.diagnostics?.recordMessage(category: "PlaybackError", message: detail)
            self.diagnostics?.record(.playbackError)
        }
    }

    // MARK: - Apple Music Integration (Mode 1 Catalog Fallback & Mode 2 Bidirectional Companion)

    private func bindAppleMusicBridge() {
        _appleMusicBridge.onInterpolatedProgress = { [weak self] posMs, durMs, isAdvancing in
            guard let self, self.activeBackend == .appleMusic else { return }
            let resolvedDur = durMs > 0 ? durMs : self.state.durationMs
            // Isolated 200ms progress stream: NEVER writes stateSubject!
            self.publishProgress(positionMs: posMs, durationMs: resolvedDur, isPlaying: isAdvancing)
        }

        _appleMusicBridge.onMode1TrackEnded = { [weak self] in
            guard let self, self.activeBackend == .appleMusic, !self.isCompanionSession else { return }
            self.handleTrackEnded()
        }

        _appleMusicBridge.onSnapshot = { [weak self] snapshot, artworkURI in
            self?.handleAppleMusicSnapshot(snapshot, artworkURI: artworkURI)
        }
    }

    private func loadAppleMusicTrack(
        _ track: PlaybackTrack,
        loadToken: UUID,
        autoPlay: Bool,
        seekToMs: Int64,
        isAutoAdvance: Bool,
        hadActiveLocalAudio: Bool
    ) {
        shouldResumeAfterInterruption = false
        activeBackend = .appleMusic
        isCompanionSession = false
        companionTrack = nil

        // Clear PrismFlow's Now Playing strictly BEFORE systemMusicPlayer.play() so we never overwrite Music.app's metadata
        if hadActiveLocalAudio {
            nowPlayingArtwork = nil
            nowPlayingArtworkKey = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            deactivateAudioSessionForAppleMusic()
        }

        publishProgress(positionMs: seekToMs, durationMs: track.durationMs, isPlaying: false)
        publishState { s in
            s.queue = queueManager.queue
            s.currentIndex = queueManager.currentIndex
            s.positionMs = seekToMs
            s.durationMs = track.durationMs
            s.isPlaying = false
            s.isBuffering = true
            s.shuffleEnabled = queueManager.shuffleEnabled
            s.repeatMode = queueManager.repeatMode
            s.error = nil
            s.canSeek = false
            s.canSkipPrevious = queueManager.canSkipPrevious
            s.canSkipNext = queueManager.canSkipNext
            s.playbackBackend = .appleMusic
            s.isAppleMusicCompanion = false
        }

        let storeId = track.appleMusicStoreID
        let persistentId = track.appleMusicPersistentID
        let bridge = _appleMusicBridge
        let task = Task { [weak self] in
            let result = await bridge.playTrack(
                storeId: storeId,
                persistentId: persistentId,
                title: track.title,
                artist: track.artist,
                fallbackDurationMs: track.durationMs,
                seekToMs: seekToMs,
                autoPlay: autoPlay
            )
            guard !Task.isCancelled,
                  let self,
                  self.currentLoadToken == loadToken,
                  self.queueManager.currentTrack?.id == track.id else {
                return
            }

            switch result {
            case let .started(resolvedDurationMs):
                self.consecutiveAutoAdvanceFailures = 0
                let effectiveDur = resolvedDurationMs > 0 ? resolvedDurationMs : track.durationMs
                // Honor pause() invoked while enqueueAndPrepare was in flight!
                let wantPlay = self.isUserPlayingIntent
                self.publishProgress(positionMs: seekToMs, durationMs: effectiveDur, isPlaying: wantPlay)
                self.publishState { s in
                    s.queue = self.queueManager.queue
                    s.currentIndex = self.queueManager.currentIndex
                    s.positionMs = seekToMs
                    s.durationMs = effectiveDur
                    s.isPlaying = wantPlay
                    s.isBuffering = false
                    s.error = nil
                    s.canSeek = effectiveDur > 0
                    s.canSkipPrevious = self.queueManager.canSkipPrevious
                    s.canSkipNext = self.queueManager.canSkipNext
                    s.playbackBackend = .appleMusic
                    s.isAppleMusicCompanion = false
                }
                if wantPlay {
                    let now = ProcessInfo.processInfo.systemUptime
                    if self.lastStartedEventTrackId != track.id || (now - self.lastStartedEventUptime) >= 0.5 {
                        self.lastStartedEventTrackId = track.id
                        self.lastStartedEventUptime = now
                        self.diagnostics?.record(.playbackStarted)
                    }
                    self.scheduleNextTrackPrecacheOnly(loadToken: loadToken)
                }
            case .cancelled:
                return
            case .unauthorized, .unavailable:
                let message: String
                if case .unauthorized = result {
                    message = "请先在设置中授权 Apple Music"
                } else if case let .unavailable(reason) = result {
                    message = reason
                } else {
                    message = "Apple Music 无法播放该曲目"
                }
                self.diagnostics?.record(.mediaUnavailable)
                self.diagnostics?.recordMessage(category: "AppleMusic", message: "Mode1 playback failed: \(message)")

                let maxAutoSkipRetries = min(3, max(0, self.queueManager.queue.count - 1))
                if isAutoAdvance,
                   self.queueManager.repeatMode != .one,
                   self.consecutiveAutoAdvanceFailures < maxAutoSkipRetries,
                   self.queueManager.advanceNext(manual: false) != nil {
                    self.consecutiveAutoAdvanceFailures += 1
                    self.loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:], isAutoAdvance: true)
                    return
                }

                self.activeBackend = .avPlayer
                self.isUserPlayingIntent = false
                self.publishProgress(positionMs: 0, durationMs: track.durationMs, isPlaying: false)
                self.publishState { s in
                    s.queue = self.queueManager.queue
                    s.currentIndex = self.queueManager.currentIndex
                    s.isPlaying = false
                    s.isBuffering = false
                    s.canSeek = false
                    s.canSkipPrevious = self.queueManager.canSkipPrevious
                    s.canSkipNext = self.queueManager.canSkipNext
                    s.playbackBackend = .avPlayer
                    s.isAppleMusicCompanion = false
                    s.error = message
                }
            }
        }
        teardown.setAppleMusicPlayTask(task)
    }

    private func handleAppleMusicSnapshot(_ snap: SystemAppleMusicSnapshot, artworkURI: String?) {
        // Mode 1 active: reconcile discrete playing/duration transitions without altering PrismFlow's queue
        if activeBackend == .appleMusic && !isCompanionSession {
            guard !state.isBuffering, snap.hasSession else { return }
            let durChanged = snap.durationMs > 0 && abs(state.durationMs - snap.durationMs) > 500
            if state.isPlaying != snap.isPlaying || durChanged {
                let effectiveDur = snap.durationMs > 0 ? snap.durationMs : state.durationMs
                isUserPlayingIntent = snap.isPlaying
                publishProgress(positionMs: snap.positionMs, durationMs: effectiveDur, isPlaying: snap.isPlaying)
                publishState { s in
                    s.isPlaying = snap.isPlaying
                    s.positionMs = snap.positionMs
                    s.durationMs = effectiveDur
                    s.canSeek = effectiveDur > 0
                }
            }
            return
        }

        // Mode 2 Bidirectional System Apple Music Companion Linkage
        guard _appleMusicBridge.isCompanionSyncEnabled, snap.hasSession else { return }

        var justAdopted = false
        if !isCompanionSession {
            // Non-intrusion rule: paused/stopped external Apple Music NEVER hijacks PrismFlow's AVPlayer or idle state
            guard snap.isPlaying else { return }

            let hadActiveLocalAudio = (player.currentItem != nil || activeFallbackPlayer() != nil || state.isPlaying)
            shouldResumeAfterInterruption = false
            currentLoadToken = UUID()
            pendingEqualizerTapLoadToken = nil
            pendingSeekMs = nil
            activeCacheHitKey = nil
            currentRemoteSourceForCache = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
            teardown.cleanupItemObservers(stopFallback: true)
            teardown.setArtworkTask(nil)
            releaseActiveResources()
            nowPlayingArtwork = nil
            nowPlayingArtworkKey = nil
            if hadActiveLocalAudio {
                // Clear PrismFlow's own Now Playing info strictly once on active local -> Mode 2 handoff
                // before deactivating AVAudioSession so Lock Screen hands back cleanly to Music.app.
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
                deactivateAudioSessionForAppleMusic()
            }

            activeBackend = .appleMusic
            isCompanionSession = true
            isUserPlayingIntent = true
            justAdopted = true
            _appleMusicBridge.adoptCompanionSession(snapshot: snap)
            // Notify PrismAppState so HITS Radio stops cleanly without dual-audio overlap
            onExternalAppleMusicActivated?()
        }

        let companionId = "apple_music:\(snap.identity)"
        let sameCompanionTrack = (companionTrack?.id == companionId)
        let resolvedArtwork = artworkURI ?? (sameCompanionTrack ? companionTrack?.artworkUri : nil)
        let companionURI: String
        if let storeID = snap.storeID, !storeID.isEmpty {
            companionURI = PlaybackTrack.appleMusicURI(storeId: storeID)
        } else {
            companionURI = "\(AppleMusicConstants.uriScheme)://companion/\(snap.persistentID)"
        }
        let cTrack = PlaybackTrack(
            id: companionId,
            title: snap.title,
            artist: snap.artist,
            album: snap.album,
            uri: companionURI,
            artworkUri: resolvedArtwork,
            durationMs: snap.durationMs,
            isLocal: false,
            provider: AppleMusicConstants.providerId,
            providerTrackId: snap.storeID
        )
        let trackChanged = (companionTrack != cTrack)
        companionTrack = cTrack
        isUserPlayingIntent = snap.isPlaying

        // Always stream position ticks through decoupled progressPublisher (zero 120Hz state churn)
        publishProgress(positionMs: snap.positionMs, durationMs: snap.durationMs, isPlaying: snap.isPlaying)

        // Only publish discrete PlaybackState changes (track/artwork/play-state/duration/mode transitions)
        let discreteChanged = justAdopted ||
            trackChanged ||
            state.isPlaying != snap.isPlaying ||
            state.durationMs != snap.durationMs ||
            state.playbackBackend != .appleMusic ||
            !state.isAppleMusicCompanion
        if discreteChanged {
            // Publish companion track in PlaybackState WITHOUT mutating queueManager.queue or playback-snapshot-v1.json!
            publishState { s in
                s.queue = [cTrack]
                s.currentIndex = 0
                s.positionMs = snap.positionMs
                s.durationMs = snap.durationMs
                s.isPlaying = snap.isPlaying
                s.isBuffering = false
                s.error = nil
                s.canSeek = snap.durationMs > 0
                s.canSkipPrevious = true
                s.canSkipNext = true
                s.playbackBackend = .appleMusic
                s.isAppleMusicCompanion = true
            }
        }
    }

    private func exitCompanionModeToQueue() {
        guard isCompanionSession else { return }
        activeBackend = .avPlayer
        isCompanionSession = false
        companionTrack = nil
        isUserPlayingIntent = false
        publishProgress(positionMs: 0, durationMs: queueManager.currentTrack?.durationMs ?? 0, isPlaying: false)
        publishState { s in
            s.queue = queueManager.queue
            s.currentIndex = queueManager.currentIndex
            s.positionMs = 0
            s.durationMs = queueManager.currentTrack?.durationMs ?? 0
            s.isPlaying = false
            s.isBuffering = false
            s.error = nil
            s.canSeek = false
            s.canSkipPrevious = queueManager.canSkipPrevious
            s.canSkipNext = queueManager.canSkipNext
            s.playbackBackend = .avPlayer
            s.isAppleMusicCompanion = false
        }
    }

    private func syncQueueFlags() {
        guard !isCompanionSession else { return }
        publishState { s in
            s.queue = queueManager.queue
            s.currentIndex = queueManager.currentIndex
            s.shuffleEnabled = queueManager.shuffleEnabled
            s.repeatMode = queueManager.repeatMode
            s.canSkipPrevious = queueManager.canSkipPrevious
            s.canSkipNext = queueManager.canSkipNext
        }
        updateRemoteCommandAvailability()
    }

    private func publishProgress(positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        let next = PlaybackProgressSnapshot(positionMs: positionMs, durationMs: durationMs, isPlaying: isPlaying)
        if progressSubject.value != next {
            progressSubject.send(next)
        }
    }

    private func publishState(_ mutate: (inout PlaybackState) -> Void) {
        var next = stateSubject.value
        mutate(&next)
        if stateSubject.value != next {
            stateSubject.send(next)
        }
    }
}
