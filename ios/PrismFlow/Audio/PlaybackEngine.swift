import AVFoundation
import Combine
import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

/// AVPlayer-backed audio playback engine with background audio session, interruption/route handling,
/// Lock Screen Now Playing metadata + artwork, Remote Command Center controls, and queue/snapshot wiring.
@MainActor
public final class PlaybackEngine: NSObject, PlaybackEngineProtocol {
    /// Holds non-MainActor teardown state so `deinit` is 100% safe under Swift 5.9 and Swift 6.2 / Xcode 26.
    private final class TeardownState: @unchecked Sendable {
        let lock = NSLock()
        weak var player: AVPlayer?
        var timeObserverToken: Any?
        var itemStatusObservation: NSKeyValueObservation?
        var itemBufferEmptyObservation: NSKeyValueObservation?
        var itemLikelyToKeepUpObservation: NSKeyValueObservation?
        var itemEndObserver: NSObjectProtocol?
        var itemFailObserver: NSObjectProtocol?
        var interruptionObserver: NSObjectProtocol?
        var routeChangeObserver: NSObjectProtocol?
        var artworkLoadTask: Task<Void, Never>?
        var activeScopedURLs: [URL] = []

        func cleanupItemObservers() {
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

        func setArtworkTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = artworkLoadTask
            artworkLoadTask = task
            lock.unlock()
            previous?.cancel()
        }

        func teardownAll() {
            cleanupItemObservers()
            setArtworkTask(nil)
            replaceScopedURLs([])

            lock.lock()
            let currentPlayer = player
            let token = timeObserverToken; timeObserverToken = nil
            let intObs = interruptionObserver; interruptionObserver = nil
            let routeObs = routeChangeObserver; routeChangeObserver = nil
            lock.unlock()

            if let token, let currentPlayer {
                currentPlayer.removeTimeObserver(token)
            }
            if let intObs { NotificationCenter.default.removeObserver(intObs) }
            if let routeObs { NotificationCenter.default.removeObserver(routeObs) }
        }
    }

    private let player = AVPlayer()
    private let queueManager: PlaybackQueueManager
    private let audioCache: AudioCacheManagerProtocol?
    private let diagnostics: DiagnosticsStoreProtocol?
    private let scopedAccessResolver: ((URL) -> [URL])?
    private let stateSubject: CurrentValueSubject<PlaybackState, Never>
    private let teardown = TeardownState()

    private var activeCachedRemoteURL: URL?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingArtworkKey: String?
    private var shouldResumeAfterInterruption = false

    public var state: PlaybackState {
        stateSubject.value
    }

    public var statePublisher: AnyPublisher<PlaybackState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    public var availableOutputs: [AudioOutputRoute] {
        #if os(iOS)
        let route = AVAudioSession.sharedInstance().currentRoute
        return route.outputs.map { output in
            AudioOutputRoute(
                id: output.uid,
                name: output.portName,
                portType: output.portType.rawValue,
                isSelected: true
            )
        }
        #else
        return []
        #endif
    }

    public init(
        queueManager: PlaybackQueueManager = PlaybackQueueManager(),
        audioCache: AudioCacheManagerProtocol? = nil,
        diagnostics: DiagnosticsStoreProtocol? = nil,
        scopedAccessResolver: ((URL) -> [URL])? = nil
    ) {
        self.queueManager = queueManager
        self.audioCache = audioCache
        self.diagnostics = diagnostics
        self.scopedAccessResolver = scopedAccessResolver
        self.stateSubject = CurrentValueSubject(PlaybackState())
        super.init()

        teardown.player = player
        player.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        configureNotifications()
        installTimeObserver()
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
        if player.currentItem == nil, queueManager.currentTrack != nil {
            loadCurrentItem(autoPlay: true, seekToMs: state.positionMs, customHeaders: [:])
            return
        }
        activateAudioSession()
        player.play()
        publishState { s in
            s.isPlaying = true
            s.error = nil
        }
        updateNowPlayingInfo()
    }

    public func pause() {
        player.pause()
        publishState { s in
            s.isPlaying = false
        }
        saveSnapshot()
        updateNowPlayingInfo()
    }

    public func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        teardown.cleanupItemObservers()
        teardown.setArtworkTask(nil)
        releaseActiveResources()
        queueManager.clear()
        publishState { s in
            s.queue = []
            s.currentIndex = -1
            s.positionMs = 0
            s.durationMs = 0
            s.isPlaying = false
            s.isBuffering = false
            s.error = nil
            s.canSeek = false
            s.canSkipPrevious = false
            s.canSkipNext = false
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    public func seek(to positionMs: Int64) {
        let clamped = max(0, positionMs)
        let target = CMTime(value: clamped, timescale: 1000)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        publishState { s in
            s.positionMs = clamped
        }
        updateNowPlayingInfo()
    }

    public func next() {
        guard queueManager.advanceNext(manual: true) != nil else {
            pause()
            return
        }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
    }

    public func previous() {
        // Restart current track if past 3 seconds
        if state.positionMs > 3_000 {
            seek(to: 0)
            return
        }
        guard queueManager.advancePrevious() != nil else {
            seek(to: 0)
            return
        }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
    }

    public func playQueueIndex(_ index: Int) {
        guard queueManager.selectIndex(index) != nil else { return }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
    }

    public func playNext(_ track: PlaybackTrack) {
        let wasEmpty = queueManager.queue.isEmpty
        queueManager.playNext(track)
        if wasEmpty {
            loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
        } else {
            syncQueueFlags()
        }
    }

    public func addToQueue(_ track: PlaybackTrack) {
        let wasEmpty = queueManager.queue.isEmpty
        queueManager.addToQueue(track)
        if wasEmpty {
            loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
        } else {
            syncQueueFlags()
        }
    }

    public func removeFromQueue(at index: Int) {
        let removedCurrent = queueManager.remove(at: index)
        if queueManager.queue.isEmpty {
            stop()
            return
        }
        if removedCurrent {
            loadCurrentItem(autoPlay: state.isPlaying, seekToMs: 0, customHeaders: [:])
        } else {
            syncQueueFlags()
        }
    }

    public func moveQueueItem(from source: Int, to destination: Int) {
        queueManager.move(from: source, to: destination)
        syncQueueFlags()
    }

    public func setPlaybackMode(_ mode: PlaybackMode) {
        queueManager.setMode(mode)
        syncQueueFlags()
        saveSnapshot()
    }

    public func cyclePlaybackMode() {
        _ = queueManager.cycleMode()
        syncQueueFlags()
        saveSnapshot()
    }

    public func toggleShuffle() {
        queueManager.setShuffle(!queueManager.shuffleEnabled)
        syncQueueFlags()
        saveSnapshot()
    }

    public func cycleRepeatMode() {
        queueManager.setRepeatMode(queueManager.repeatMode.next())
        syncQueueFlags()
        saveSnapshot()
    }

    public func updateTrackMetadata(_ track: PlaybackTrack) {
        queueManager.updateTrackMetadata(track)
        syncQueueFlags()
        if queueManager.currentTrack?.id == track.id {
            updateNowPlayingInfo()
            loadNowPlayingArtwork(for: track)
        }
    }

    public func saveSnapshot() {
        queueManager.saveSnapshot(positionMs: state.positionMs)
    }

    @discardableResult
    public func restoreSnapshot() -> Bool {
        guard let snap = queueManager.loadSnapshot() else { return false }
        queueManager.restore(from: snap)
        loadCurrentItem(autoPlay: false, seekToMs: snap.positionMs, customHeaders: [:])
        return true
    }

    // MARK: - Item Loading & Observers

    private func loadCurrentItem(autoPlay: Bool, seekToMs: Int64, customHeaders: [String: String]) {
        teardown.cleanupItemObservers()
        releaseActiveResources()

        guard let track = queueManager.currentTrack,
              let sourceURL = URL(string: track.uri) else {
            publishState { s in
                s.isPlaying = false
                s.isBuffering = false
                s.error = "无法解析音频地址"
            }
            diagnostics?.record(.mediaUnavailable)
            return
        }

        let mergedHeaders = track.headers.merging(customHeaders) { _, override in override }

        var playbackURL = sourceURL
        if sourceURL.isFileURL {
            let acquired: [URL]
            if let resolver = scopedAccessResolver {
                acquired = resolver(sourceURL)
            } else {
                acquired = sourceURL.startAccessingSecurityScopedResource() ? [sourceURL] : []
            }
            teardown.replaceScopedURLs(acquired)
        } else if let cache = audioCache, AudioCacheManager.canCache(url: sourceURL, headers: mergedHeaders) {
            if let cached = cache.cachedURL(for: sourceURL) {
                playbackURL = cached
                if let concreteCache = cache as? AudioCacheManager {
                    concreteCache.acquireLease(for: sourceURL)
                    activeCachedRemoteURL = sourceURL
                }
            }
        }

        let asset: AVURLAsset
        if !playbackURL.isFileURL && !mergedHeaders.isEmpty {
            asset = AVURLAsset(url: playbackURL, options: ["AVURLAssetHTTPHeaderFieldsKey": mergedHeaders])
        } else {
            asset = AVURLAsset(url: playbackURL)
        }

        let item = AVPlayerItem(asset: asset)
        observePlayerItem(item)
        player.replaceCurrentItem(with: item)

        if seekToMs > 0 {
            let target = CMTime(value: seekToMs, timescale: 1000)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        publishState { s in
            s.queue = queueManager.queue
            s.currentIndex = queueManager.currentIndex
            s.positionMs = seekToMs
            s.durationMs = track.durationMs
            s.isPlaying = autoPlay
            s.isBuffering = true
            s.shuffleEnabled = queueManager.shuffleEnabled
            s.repeatMode = queueManager.repeatMode
            s.error = nil
            s.canSeek = true
            s.canSkipPrevious = queueManager.canSkipPrevious
            s.canSkipNext = queueManager.canSkipNext
        }

        if autoPlay {
            activateAudioSession()
            player.play()
            diagnostics?.record(.playbackStarted)
        }

        updateNowPlayingInfo()
        loadNowPlayingArtwork(for: track)
        saveSnapshot()
    }

    private func observePlayerItem(_ item: AVPlayerItem) {
        let statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch item.status {
                case .readyToPlay:
                    let seconds = CMTimeGetSeconds(item.duration)
                    let resolvedDuration: Int64 = (seconds.isFinite && seconds > 0)
                        ? Int64(seconds * 1000.0)
                        : self.state.durationMs
                    self.publishState { s in
                        s.durationMs = resolvedDuration
                        s.isBuffering = false
                        s.canSeek = resolvedDuration > 0
                        s.error = nil
                    }
                    self.updateNowPlayingInfo()
                case .failed:
                    let message = item.error?.localizedDescription ?? "音频加载失败"
                    self.publishState { s in
                        s.isPlaying = false
                        s.isBuffering = false
                        s.error = message
                    }
                    self.diagnostics?.record(.playbackError)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        let bufferEmptyObs = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                self?.publishState { s in
                    s.isBuffering = item.isPlaybackBufferEmpty
                }
            }
        }

        let keepUpObs = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                if item.isPlaybackLikelyToKeepUp {
                    self?.publishState { s in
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
            Task { @MainActor [weak self] in
                self?.handleTrackEnded()
            }
        }

        let failObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
                self?.publishState { s in
                    s.isPlaying = false
                    s.isBuffering = false
                    s.error = err ?? "播放中断"
                }
                self?.diagnostics?.record(.playbackError)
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

    private func handleTrackEnded() {
        if queueManager.repeatMode == .one {
            seek(to: 0)
            play()
            return
        }
        guard queueManager.advanceNext(manual: false) != nil else {
            publishState { s in
                s.isPlaying = false
                s.positionMs = s.durationMs
            }
            updateNowPlayingInfo()
            return
        }
        loadCurrentItem(autoPlay: true, seekToMs: 0, customHeaders: [:])
    }

    private func releaseActiveResources() {
        teardown.replaceScopedURLs([])
        if let remote = activeCachedRemoteURL, let concreteCache = audioCache as? AudioCacheManager {
            concreteCache.releaseLease(for: remote)
            activeCachedRemoteURL = nil
        }
    }

    private func installTimeObserver() {
        let interval = CMTime(value: 200, timescale: 1000) // 200ms cadence for word-by-word lyrics
        let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                guard seconds.isFinite && seconds >= 0 else { return }
                let posMs = Int64(seconds * 1000.0)
                let ratePlaying = self.player.timeControlStatus == .playing
                let buffering = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.publishState { s in
                    s.positionMs = posMs
                    s.isPlaying = ratePlaying || (self.player.rate > 0)
                    s.isBuffering = buffering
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
        do {
            try AVAudioSession.sharedInstance().setActive(true)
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
            Task { @MainActor [weak self] in
                self?.handleInterruption(notification)
            }
        }

        let routeObs = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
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
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }
        switch type {
        case .began:
            shouldResumeAfterInterruption = state.isPlaying
            pause()
        case .ended:
            let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if shouldResumeAfterInterruption && options.contains(.shouldResume) {
                play()
            }
            shouldResumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ notification: Notification) {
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

    // MARK: - Lock Screen Now Playing & Remote Commands

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetMs = Int64(positionEvent.positionTime * 1000.0)
            Task { @MainActor in self?.seek(to: targetMs) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = queueManager.currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(state.positionMs) / 1000.0,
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

    private func loadNowPlayingArtwork(for track: PlaybackTrack) {
        #if canImport(UIKit)
        let key = track.artworkUri ?? track.id
        if nowPlayingArtworkKey == key && nowPlayingArtwork != nil { return }
        nowPlayingArtworkKey = key
        nowPlayingArtwork = nil
        teardown.setArtworkTask(nil)

        guard let artString = track.artworkUri, let url = URL(string: artString) else { return }
        let task = Task { [weak self] in
            let data: Data?
            if url.isFileURL {
                data = try? Data(contentsOf: url)
            } else {
                data = try? await URLSession.shared.data(from: url).0
            }
            guard !Task.isCancelled, let data, let image = UIImage(data: data) else { return }
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            await MainActor.run {
                guard let self, self.nowPlayingArtworkKey == key else { return }
                self.nowPlayingArtwork = artwork
                self.updateNowPlayingInfo()
            }
        }
        teardown.setArtworkTask(task)
        #endif
    }

    // MARK: - State Sync Helpers

    private func syncQueueFlags() {
        publishState { s in
            s.queue = queueManager.queue
            s.currentIndex = queueManager.currentIndex
            s.shuffleEnabled = queueManager.shuffleEnabled
            s.repeatMode = queueManager.repeatMode
            s.canSkipPrevious = queueManager.canSkipPrevious
            s.canSkipNext = queueManager.canSkipNext
        }
    }

    private func publishState(_ mutate: (inout PlaybackState) -> Void) {
        var next = stateSubject.value
        mutate(&next)
        stateSubject.send(next)
    }
}
