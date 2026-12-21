import Combine
import CryptoKit
import Foundation
import QuartzCore
#if os(iOS)
import MediaPlayer
import UIKit
#endif

// MARK: - Unavailable Transport (Simulator / Non-iOS)

public final class UnavailableAppleMusicTransport: AppleMusicTransportProtocol, @unchecked Sendable {
    public init() {}

    public func authorizationStatus() -> AppleMusicAuthorizationStatus { .unavailable }
    public func requestAuthorization() async -> AppleMusicAuthorizationStatus { .unavailable }
    public func enqueueAndPrepare(
        storeId: String?,
        persistentId: String?,
        title: String,
        artist: String
    ) async -> AppleMusicPrepareOutcome {
        .prepareFailed("当前设备不支持系统 Apple Music")
    }
    public func play() {}
    public func pause() {}
    public func pauseIfPlaying() {}
    public func seek(toSeconds seconds: Double) {}
    public func skipNext() {}
    public func skipPrevious() {}
    public func readSnapshot(fetchArtwork: Bool) async -> SystemAppleMusicSnapshot? { nil }
    public func beginNotifications(onChange: @escaping @Sendable () -> Void) {}
    public func endNotifications() {}
}

// MARK: - Live System Apple Music Transport (Real iPhone · Pure MediaPlayer · Zero Main-Thread XPC)

#if os(iOS) && !targetEnvironment(simulator)
public final class LiveAppleMusicTransport: AppleMusicTransportProtocol, @unchecked Sendable {
    private final class NotificationState: @unchecked Sendable {
        let lock = NSLock()
        var isObserving: Bool = false
        var didBeginGenerating: Bool = false
        var generation: UInt64 = 0
        var nowPlayingObserver: NSObjectProtocol?
        var playbackStateObserver: NSObjectProtocol?
    }

    private final class CancelablePrepareBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        private var timeoutItem: DispatchWorkItem?
        private var cancelledEarly: Bool = false

        func attach(continuation: CheckedContinuation<String?, Never>, timeoutItem: DispatchWorkItem) -> Bool {
            lock.lock()
            if cancelledEarly {
                lock.unlock()
                timeoutItem.cancel()
                continuation.resume(returning: "cancelled")
                return false
            }
            self.continuation = continuation
            self.timeoutItem = timeoutItem
            lock.unlock()
            return true
        }

        func finish(error: String?) {
            lock.lock()
            let cont = continuation
            let timer = timeoutItem
            continuation = nil
            timeoutItem = nil
            lock.unlock()
            timer?.cancel()
            cont?.resume(returning: error)
        }

        func cancel() {
            lock.lock()
            cancelledEarly = true
            let cont = continuation
            let timer = timeoutItem
            continuation = nil
            timeoutItem = nil
            lock.unlock()
            timer?.cancel()
            cont?.resume(returning: "cancelled")
        }
    }

    private let xpcQueue = DispatchQueue(label: "io.prismflow.applemusic.xpc", qos: .userInitiated)
    private let notificationState = NotificationState()
    private let prepareTimeoutSec: TimeInterval = 6.0

    public init() {}

    deinit {
        endNotifications()
    }

    public func authorizationStatus() -> AppleMusicAuthorizationStatus {
        Self.mapAuthStatus(MPMediaLibrary.authorizationStatus())
    }

    public func requestAuthorization() async -> AppleMusicAuthorizationStatus {
        let current = MPMediaLibrary.authorizationStatus()
        if current != .notDetermined {
            return Self.mapAuthStatus(current)
        }
        let granted = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        return Self.mapAuthStatus(granted)
    }

    public func enqueueAndPrepare(
        storeId: String?,
        persistentId: String?,
        title: String,
        artist: String
    ) async -> AppleMusicPrepareOutcome {
        // Step 1: Enqueue on dedicated serial XPC queue (never blocks @MainActor; clears Music.app repeat/shuffle)
        let enqueued: Bool = await withCheckedContinuation { continuation in
            xpcQueue.async {
                let mp = MPMusicPlayerController.systemMusicPlayer
                mp.repeatMode = .none
                mp.shuffleMode = .off

                if let localItem = Self.findLocalMediaItem(persistentId: persistentId, title: title, artist: artist) {
                    mp.setQueue(with: MPMediaItemCollection(items: [localItem]))
                    continuation.resume(returning: true)
                    return
                }
                let cleanStoreId = (storeId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanStoreId.isEmpty, cleanStoreId.allSatisfy(\.isNumber) {
                    mp.setQueue(with: [cleanStoreId])
                    continuation.resume(returning: true)
                    return
                }
                continuation.resume(returning: false)
            }
        }
        guard enqueued else { return .missingIdentifier }

        // Step 2: Async prepareToPlay with 6s timeout & immediate Task cancellation — NEVER holds xpcQueue!
        let prepareBox = CancelablePrepareBox()
        let prepareError: String? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timeoutItem = DispatchWorkItem {
                    prepareBox.finish(error: "Apple Music 准备超时")
                }
                guard prepareBox.attach(continuation: continuation, timeoutItem: timeoutItem) else {
                    return
                }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(
                    deadline: .now() + prepareTimeoutSec,
                    execute: timeoutItem
                )
                MPMusicPlayerController.systemMusicPlayer.prepareToPlay { error in
                    prepareBox.finish(error: error?.localizedDescription)
                }
            }
        } onCancel: {
            prepareBox.cancel()
        }

        if Task.isCancelled {
            return .prepareFailed("cancelled")
        }
        if let prepareError {
            return .prepareFailed(prepareError)
        }

        // Step 3: Read prepared duration off-main
        let durationMs: Int64 = await withCheckedContinuation { continuation in
            xpcQueue.async {
                let raw = MPMusicPlayerController.systemMusicPlayer.nowPlayingItem?.playbackDuration ?? 0
                let ms = (raw.isFinite && raw > 0) ? Int64(raw * 1000.0) : 0
                continuation.resume(returning: ms)
            }
        }
        return .ready(durationMs: durationMs)
    }

    public func play() {
        xpcQueue.async {
            MPMusicPlayerController.systemMusicPlayer.play()
        }
    }

    public func pause() {
        xpcQueue.async {
            MPMusicPlayerController.systemMusicPlayer.pause()
        }
    }

    public func pauseIfPlaying() {
        xpcQueue.async {
            let mp = MPMusicPlayerController.systemMusicPlayer
            if mp.playbackState == .playing {
                mp.pause()
            }
        }
    }

    public func seek(toSeconds seconds: Double) {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        xpcQueue.async {
            MPMusicPlayerController.systemMusicPlayer.currentPlaybackTime = clamped
        }
    }

    public func skipNext() {
        xpcQueue.async {
            MPMusicPlayerController.systemMusicPlayer.skipToNextItem()
        }
    }

    public func skipPrevious() {
        xpcQueue.async {
            MPMusicPlayerController.systemMusicPlayer.skipToPreviousItem()
        }
    }

    public func readSnapshot(fetchArtwork: Bool) async -> SystemAppleMusicSnapshot? {
        await withCheckedContinuation { continuation in
            xpcQueue.async {
                let mp = MPMusicPlayerController.systemMusicPlayer
                let rawState = mp.playbackState
                let mappedState = Self.mapPlaybackState(rawState)
                guard let item = mp.nowPlayingItem else {
                    continuation.resume(returning: SystemAppleMusicSnapshot(
                        hasSession: false,
                        isPlaying: false,
                        playbackState: mappedState,
                        identity: "",
                        title: ""
                    ))
                    return
                }

                let playing = (rawState == .playing)
                let rawTitle = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawArtist = (item.artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawAlbum = (item.albumTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let title = rawTitle.isEmpty ? "未知歌曲" : rawTitle
                let artist = rawArtist.isEmpty ? "未知艺人" : rawArtist

                let rawDur = item.playbackDuration
                let durSec = (rawDur.isFinite && rawDur > 0) ? rawDur : 0
                let rawPos = mp.currentPlaybackTime
                var posSec = (rawPos.isFinite && rawPos >= 0) ? rawPos : 0
                if playing {
                    // Compensate ~20ms cross-process XPC read latency
                    posSec = durSec > 0 ? min(durSec, posSec + 0.020) : (posSec + 0.020)
                }

                let pidStr = String(item.persistentID)
                let identity = "\(pidStr)|\(title)|\(artist)|\(Int(round(durSec)))"
                let rawStore = item.playbackStoreID.trimmingCharacters(in: .whitespacesAndNewlines)
                let storeID: String? = (!rawStore.isEmpty && rawStore != "0" && rawStore.allSatisfy(\.isNumber)) ? rawStore : nil

                var artData: Data?
                if fetchArtwork, let image = item.artwork?.image(at: CGSize(width: 600, height: 600)) {
                    artData = image.jpegData(compressionQuality: 0.85)
                }

                continuation.resume(returning: SystemAppleMusicSnapshot(
                    hasSession: true,
                    isPlaying: playing,
                    playbackState: mappedState,
                    identity: identity,
                    persistentID: pidStr,
                    storeID: storeID,
                    title: title,
                    artist: artist,
                    album: rawAlbum,
                    positionMs: Int64(posSec * 1000.0),
                    durationMs: Int64(durSec * 1000.0),
                    artworkData: artData
                ))
            }
        }
    }

    public func beginNotifications(onChange: @escaping @Sendable () -> Void) {
        notificationState.lock.lock()
        guard !notificationState.isObserving else {
            notificationState.lock.unlock()
            return
        }
        notificationState.isObserving = true
        notificationState.generation &+= 1
        let gen = notificationState.generation
        notificationState.lock.unlock()

        xpcQueue.async { [weak self] in
            guard let self else { return }
            let mp = MPMusicPlayerController.systemMusicPlayer
            let nc = NotificationCenter.default
            let npObs = nc.addObserver(
                forName: .MPMusicPlayerControllerNowPlayingItemDidChange,
                object: mp,
                queue: nil
            ) { _ in
                onChange()
            }
            let psObs = nc.addObserver(
                forName: .MPMusicPlayerControllerPlaybackStateDidChange,
                object: mp,
                queue: nil
            ) { _ in
                onChange()
            }

            self.notificationState.lock.lock()
            if self.notificationState.isObserving && self.notificationState.generation == gen {
                self.notificationState.nowPlayingObserver = npObs
                self.notificationState.playbackStateObserver = psObs
                self.notificationState.didBeginGenerating = true
                self.notificationState.lock.unlock()
                mp.beginGeneratingPlaybackNotifications()
            } else {
                self.notificationState.lock.unlock()
                nc.removeObserver(npObs)
                nc.removeObserver(psObs)
            }
        }
    }

    public func endNotifications() {
        notificationState.lock.lock()
        let shouldEndGenerating = notificationState.didBeginGenerating
        notificationState.isObserving = false
        notificationState.didBeginGenerating = false
        notificationState.generation &+= 1
        let npObs = notificationState.nowPlayingObserver
        notificationState.nowPlayingObserver = nil
        let psObs = notificationState.playbackStateObserver
        notificationState.playbackStateObserver = nil
        notificationState.lock.unlock()

        if let npObs { NotificationCenter.default.removeObserver(npObs) }
        if let psObs { NotificationCenter.default.removeObserver(psObs) }
        if shouldEndGenerating {
            xpcQueue.async {
                MPMusicPlayerController.systemMusicPlayer.endGeneratingPlaybackNotifications()
            }
        }
    }

    private static func mapAuthStatus(_ status: MPMediaLibraryAuthorizationStatus) -> AppleMusicAuthorizationStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    private static func mapPlaybackState(_ state: MPMusicPlaybackState) -> SystemAppleMusicPlaybackState {
        switch state {
        case .stopped: return .stopped
        case .playing: return .playing
        case .paused: return .paused
        case .interrupted: return .interrupted
        case .seekingForward: return .seekingForward
        case .seekingBackward: return .seekingBackward
        @unknown default: return .stopped
        }
    }

    private static func findLocalMediaItem(persistentId: String?, title: String, artist: String) -> MPMediaItem? {
        if let rawPid = persistentId {
            let pidToken = rawPid.split(separator: "|").first.map(String.init) ?? rawPid
            if let num = UInt64(pidToken), num != 0 {
                let query = MPMediaQuery.songs()
                query.addFilterPredicate(MPMediaPropertyPredicate(
                    value: NSNumber(value: num),
                    forProperty: MPMediaItemPropertyPersistentID
                ))
                if let hit = query.items?.first {
                    return hit
                }
            }
        }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(
            value: cleanTitle,
            forProperty: MPMediaItemPropertyTitle,
            comparisonType: .equalTo
        ))
        guard let items = query.items, !items.isEmpty else { return nil }
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanArtist.isEmpty { return items.first }
        let normTarget = AppleMusicBridge.normalizeMatchText(cleanArtist)
        return items.first { item in
            let normItem = AppleMusicBridge.normalizeMatchText(item.artist ?? "")
            return !normItem.isEmpty && (normItem == normTarget || normItem.contains(normTarget) || normTarget.contains(normItem))
        }
    }
}
#endif

// MARK: - AppleMusicBridge

/// Coordinates iOS system Apple Music playback (Mode 1 catalog fallback & Mode 2 bidirectional companion linkage):
/// - Strictly `import MediaPlayer` (zero deprecated `SKCloudServiceController`, zero MusicKit entitlements).
/// - Zero main-thread XPC calls: all `MPMusicPlayerController` IPC & artwork extraction run off-main.
/// - Smooth 200ms monotonic `CACurrentMediaTime()` interpolation calibrated via adaptive XPC polling.
@MainActor
public final class AppleMusicBridge: AppleMusicBridgeProtocol {
    private final class BridgeTeardownState: @unchecked Sendable {
        let lock = NSLock()
        let transport: AppleMusicTransportProtocol
        var isObservingNotifications: Bool = false
        var progressTimer: DispatchSourceTimer?
        var pollTimer: DispatchSourceTimer?
        var pollInterval: TimeInterval = 0
        var activePollTask: Task<Void, Never>?
        var postStartTasks: [Task<Void, Never>] = []
        var artworkWriteTask: Task<Void, Never>?

        init(transport: AppleMusicTransportProtocol) {
            self.transport = transport
        }

        func cancelProgressTimer() {
            lock.lock()
            let t = progressTimer
            progressTimer = nil
            lock.unlock()
            t?.cancel()
        }

        func setProgressTimer(_ timer: DispatchSourceTimer?) {
            lock.lock()
            let prev = progressTimer
            progressTimer = timer
            lock.unlock()
            prev?.cancel()
        }

        func cancelPollTimer() {
            lock.lock()
            let t = pollTimer
            pollTimer = nil
            pollInterval = 0
            lock.unlock()
            t?.cancel()
        }

        func setPollTimer(_ timer: DispatchSourceTimer?, interval: TimeInterval) {
            lock.lock()
            let prev = pollTimer
            pollTimer = timer
            pollInterval = timer != nil ? interval : 0
            lock.unlock()
            prev?.cancel()
        }

        func currentPollInterval() -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return pollInterval
        }

        func setActivePollTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let prev = activePollTask
            activePollTask = task
            lock.unlock()
            prev?.cancel()
        }

        func replacePostStartTasks(_ tasks: [Task<Void, Never>]) {
            lock.lock()
            let prev = postStartTasks
            postStartTasks = tasks
            lock.unlock()
            for t in prev { t.cancel() }
        }

        func setArtworkWriteTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let prev = artworkWriteTask
            artworkWriteTask = task
            lock.unlock()
            prev?.cancel()
        }

        func beginNotificationsIfNeeded(onChange: @escaping @Sendable () -> Void) {
            lock.lock()
            guard !isObservingNotifications else {
                lock.unlock()
                return
            }
            isObservingNotifications = true
            lock.unlock()
            transport.beginNotifications(onChange: onChange)
        }

        func endNotificationsIfNeeded() {
            lock.lock()
            guard isObservingNotifications else {
                lock.unlock()
                return
            }
            isObservingNotifications = false
            lock.unlock()
            transport.endNotifications()
        }

        func teardownAll() {
            cancelProgressTimer()
            cancelPollTimer()
            setActivePollTask(nil)
            replacePostStartTasks([])
            setArtworkWriteTask(nil)
            endNotificationsIfNeeded()
        }
    }

    nonisolated private static let maxCachedCompanionCovers = 20

    private let transport: AppleMusicTransportProtocol
    private let teardown: BridgeTeardownState
    private let artworkCacheDir: URL
    private let authSubject: CurrentValueSubject<AppleMusicAuthorizationStatus, Never>
    private let prepareFallbackDelayNs: UInt64
    private let playGuardDurationSec: TimeInterval
    private let seekGuardDurationSec: TimeInterval
    private let deactivateSuppressionDurationSec: TimeInterval

    private var _isCompanionSyncEnabled: Bool = false
    private var isActiveBackend: Bool = false
    private var isCompanionMode: Bool = false
    private var isPreparingMode1: Bool = false
    private var isAppForeground: Bool = true
    private var preferHighFrequencyPolling: Bool = false
    private var sessionGeneration: UInt64 = 0
    private var seekGeneration: UInt64 = 0

    private var progressAnchor: AppleMusicProgressAnchor = .zero
    private var lastTrackIdentity: String = ""
    private var lastArtworkFileURI: String?
    private var lastArtworkLoaded: Bool = false
    private var lastArtworkRetryCount: Int = 0
    private var lastKnownPositionMs: Int64 = 0
    private var lastKnownDurationMs: Int64 = 0
    private var hasObservedPlayingForSession: Bool = false
    private var didEmitMode1EndForSession: Bool = false
    private var isUserPlayingIntent: Bool = false

    private var seekGuardUntil: CFTimeInterval = 0
    private var seekGuardStart: CFTimeInterval = 0
    private var seekTargetSec: Double = 0
    private var playGuardUntil: CFTimeInterval = 0
    private var playGuardTitle: String = ""
    private var deactivateSuppressionUntil: CFTimeInterval = 0

    private var isPollInFlight: Bool = false
    private var hasPendingPoll: Bool = false

    /// Delivered on `@MainActor` when a reconciled snapshot arrives (optional cached `file://` artwork URI).
    public var onSnapshot: ((SystemAppleMusicSnapshot, String?) -> Void)?
    /// Delivered on `@MainActor` every 200ms from monotonic `CACurrentMediaTime()` anchor (zero XPC).
    public var onInterpolatedProgress: ((Int64, Int64, Bool) -> Void)?
    /// Delivered on `@MainActor` once when a Mode 1 single-track queue finishes naturally.
    public var onMode1TrackEnded: (() -> Void)?

    public var authorizationStatus: AppleMusicAuthorizationStatus {
        authSubject.value
    }

    public var authorizationStatusPublisher: AnyPublisher<AppleMusicAuthorizationStatus, Never> {
        authSubject.eraseToAnyPublisher()
    }

    public var isCompanionSyncEnabled: Bool {
        _isCompanionSyncEnabled
    }

    public var currentPositionMs: Int64 {
        progressAnchor.interpolatedPositionMs(at: CACurrentMediaTime())
    }

    public init(
        transport: AppleMusicTransportProtocol? = nil,
        artworkCacheDirectory: URL? = nil,
        prepareFallbackDelayNs: UInt64 = 450_000_000,
        playGuardDurationSec: TimeInterval = 3.2,
        seekGuardDurationSec: TimeInterval = 1.35,
        deactivateSuppressionDurationSec: TimeInterval = 1.5
    ) {
        let resolvedTransport: AppleMusicTransportProtocol
        if let transport {
            resolvedTransport = transport
        } else {
            #if os(iOS) && !targetEnvironment(simulator)
            resolvedTransport = LiveAppleMusicTransport()
            #else
            resolvedTransport = UnavailableAppleMusicTransport()
            #endif
        }
        self.transport = resolvedTransport
        self.teardown = BridgeTeardownState(transport: resolvedTransport)
        if let artworkCacheDirectory {
            self.artworkCacheDir = artworkCacheDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.artworkCacheDir = caches.appendingPathComponent("AppleMusicCovers", isDirectory: true)
        }
        self.prepareFallbackDelayNs = prepareFallbackDelayNs
        self.playGuardDurationSec = playGuardDurationSec
        self.seekGuardDurationSec = seekGuardDurationSec
        self.deactivateSuppressionDurationSec = deactivateSuppressionDurationSec
        self.authSubject = CurrentValueSubject(resolvedTransport.authorizationStatus())
    }

    deinit {
        teardown.teardownAll()
    }

    // MARK: - Authorization & Lifecycle

    @discardableResult
    public func refreshAuthorizationStatus() -> AppleMusicAuthorizationStatus {
        let latest = transport.authorizationStatus()
        if authSubject.value != latest {
            authSubject.send(latest)
        }
        return latest
    }

    public func requestAuthorization() async -> AppleMusicAuthorizationStatus {
        let status = await transport.requestAuthorization()
        if authSubject.value != status {
            authSubject.send(status)
        }
        if status.isAuthorized && (_isCompanionSyncEnabled || isActiveBackend) && isAppForeground {
            syncMonitoringState(triggerImmediatePoll: true)
        }
        return status
    }

    public func setCompanionSyncEnabled(_ enabled: Bool) {
        let changed = (_isCompanionSyncEnabled != enabled)
        _isCompanionSyncEnabled = enabled
        _ = refreshAuthorizationStatus()
        if !enabled && isCompanionMode {
            isCompanionMode = false
            isActiveBackend = false
            teardown.cancelProgressTimer()
        }
        syncMonitoringState(triggerImmediatePoll: enabled && changed)
    }

    public func setAppForeground(_ isForeground: Bool, highFrequency: Bool) {
        let wasForeground = isAppForeground
        isAppForeground = isForeground
        preferHighFrequencyPolling = highFrequency
        if isForeground {
            _ = refreshAuthorizationStatus()
        }
        syncMonitoringState(triggerImmediatePoll: isForeground && !wasForeground)
    }

    public func probeExternalPlaybackIfNeeded() {
        guard _isCompanionSyncEnabled, isAppForeground else { return }
        guard refreshAuthorizationStatus().isAuthorized else { return }
        syncMonitoringState(triggerImmediatePoll: true)
    }

    // MARK: - Mode 1: Playable Apple Music Catalog / Library Source

    public func playTrack(
        storeId: String?,
        persistentId: String?,
        title: String,
        artist: String,
        fallbackDurationMs: Int64,
        seekToMs: Int64 = 0,
        autoPlay: Bool = true
    ) async -> AppleMusicPlaybackResult {
        sessionGeneration &+= 1
        let gen = sessionGeneration
        seekGeneration &+= 1

        let auth = refreshAuthorizationStatus()
        guard auth.isAuthorized else {
            return .unauthorized
        }

        // Guard against stale snapshots from previous system track while Music daemon switches
        isPreparingMode1 = true
        deactivateSuppressionUntil = 0
        seekGuardUntil = 0
        playGuardTitle = title
        playGuardUntil = playGuardDurationSec > 0 ? (CACurrentMediaTime() + playGuardDurationSec) : 0
        hasObservedPlayingForSession = false
        didEmitMode1EndForSession = false
        isUserPlayingIntent = autoPlay
        lastKnownPositionMs = max(0, seekToMs)
        lastKnownDurationMs = max(0, fallbackDurationMs)

        defer {
            if gen == sessionGeneration {
                isPreparingMode1 = false
            }
        }

        let outcome = await transport.enqueueAndPrepare(
            storeId: storeId,
            persistentId: persistentId,
            title: title,
            artist: artist
        )
        guard gen == sessionGeneration, !Task.isCancelled else {
            if gen == sessionGeneration || (!isPreparingMode1 && !isActiveBackend) {
                transport.pauseIfPlaying()
            }
            return .cancelled
        }

        var resolvedDurationMs = max(0, fallbackDurationMs)
        var verifiedPlaying = false
        switch outcome {
        case .missingIdentifier:
            playGuardUntil = 0
            return .unavailable("缺少 Apple Music 曲目标识")
        case let .ready(durMs):
            if durMs > 0 { resolvedDurationMs = durMs }
            if isUserPlayingIntent {
                transport.play()
            }
        case let .prepareFailed(reason):
            // Known iOS quirk: online catalog storeIDs occasionally throw from prepareToPlay()
            // yet start cleanly when play() is issued directly; verify after short compensation delay.
            guard isUserPlayingIntent else {
                playGuardUntil = 0
                return .unavailable(reason)
            }
            transport.play()
            if prepareFallbackDelayNs > 0 {
                try? await Task.sleep(nanoseconds: prepareFallbackDelayNs)
            }
            guard gen == sessionGeneration, !Task.isCancelled else {
                if gen == sessionGeneration || (!isPreparingMode1 && !isActiveBackend) {
                    transport.pauseIfPlaying()
                }
                return .cancelled
            }
            let verifySnap = await transport.readSnapshot(fetchArtwork: false)
            guard gen == sessionGeneration, !Task.isCancelled else {
                if gen == sessionGeneration || (!isPreparingMode1 && !isActiveBackend) {
                    transport.pauseIfPlaying()
                }
                return .cancelled
            }
            if !isUserPlayingIntent {
                transport.pauseIfPlaying()
            }
            let matched = verifySnap.map { snap in
                snap.isPlaying || Self.titlesRoughlyMatch(snap.title, title)
            } ?? false
            guard matched else {
                playGuardUntil = 0
                return .unavailable(reason.isEmpty ? "Apple Music 无法播放该曲目（请确认有效订阅）" : reason)
            }
            verifiedPlaying = (verifySnap?.isPlaying == true) && isUserPlayingIntent
            if let snapDur = verifySnap?.durationMs, snapDur > 0 {
                resolvedDurationMs = snapDur
            }
        }

        guard gen == sessionGeneration, !Task.isCancelled else {
            if gen == sessionGeneration || (!isPreparingMode1 && !isActiveBackend) {
                transport.pauseIfPlaying()
            }
            return .cancelled
        }

        if seekToMs > 0 {
            let clampedSec = resolvedDurationMs > 0
                ? min(Double(seekToMs) / 1000.0, Double(resolvedDurationMs) / 1000.0)
                : Double(seekToMs) / 1000.0
            let now = CACurrentMediaTime()
            seekTargetSec = clampedSec
            seekGuardStart = now
            seekGuardUntil = now + seekGuardDurationSec
            transport.seek(toSeconds: clampedSec)
        }

        let shouldAdvance = isUserPlayingIntent
        isActiveBackend = true
        isCompanionMode = false
        isPreparingMode1 = false
        // Wait for Music.app snapshot confirmation (or verified fallback play) before arming end detection
        hasObservedPlayingForSession = verifiedPlaying
        lastKnownDurationMs = resolvedDurationMs
        lastKnownPositionMs = max(0, seekToMs)

        let now = CACurrentMediaTime()
        progressAnchor = AppleMusicProgressAnchor(
            positionSec: Double(max(0, seekToMs)) / 1000.0,
            hostTimeSec: now,
            durationSec: Double(resolvedDurationMs) / 1000.0,
            isAdvancing: shouldAdvance,
            generation: progressAnchor.generation &+ 1
        )
        startProgressTimer()
        syncMonitoringState(triggerImmediatePoll: false)
        if shouldAdvance {
            schedulePostStartReconcile(forSession: gen)
        }
        return .started(durationMs: resolvedDurationMs)
    }

    // MARK: - Mode 2 Adoption & Mutual Exclusion

    public func adoptCompanionSession(snapshot: SystemAppleMusicSnapshot) {
        isActiveBackend = true
        isCompanionMode = true
        isUserPlayingIntent = snapshot.isPlaying
        didEmitMode1EndForSession = false
        playGuardUntil = 0
        lastKnownPositionMs = snapshot.positionMs
        lastKnownDurationMs = snapshot.durationMs

        let now = CACurrentMediaTime()
        progressAnchor = progressAnchor.reconciled(
            reportedPosSec: Double(snapshot.positionMs) / 1000.0,
            durationSec: Double(snapshot.durationMs) / 1000.0,
            isAdvancing: snapshot.isPlaying,
            hostNow: now,
            discontinuity: true
        )
        startProgressTimer()
        syncMonitoringState(triggerImmediatePoll: false)
    }

    /// Invoked whenever PrismFlow switches back to local/China/Radio `AVPlayer` or `stop()`.
    /// Only pauses `systemMusicPlayer` when Apple Music was active or companion sync was enabled
    /// (zero unnecessary Music daemon wakeups when Apple Music features are disabled).
    public func deactivateForLocalPlayback(pauseSystemMusic: Bool) {
        sessionGeneration &+= 1
        seekGeneration &+= 1
        let shouldPause = pauseSystemMusic && (isActiveBackend || isPreparingMode1 || _isCompanionSyncEnabled)
        isActiveBackend = false
        isCompanionMode = false
        isPreparingMode1 = false
        isUserPlayingIntent = false
        hasObservedPlayingForSession = false
        didEmitMode1EndForSession = false
        playGuardUntil = 0
        seekGuardUntil = 0
        lastTrackIdentity = ""
        lastArtworkFileURI = nil
        lastArtworkLoaded = false
        lastArtworkRetryCount = 0
        progressAnchor = .zero
        teardown.cancelProgressTimer()
        teardown.replacePostStartTasks([])
        teardown.setArtworkWriteTask(nil)
        if shouldPause {
            deactivateSuppressionUntil = deactivateSuppressionDurationSec > 0
                ? (CACurrentMediaTime() + deactivateSuppressionDurationSec)
                : 0
            transport.pauseIfPlaying()
        } else {
            deactivateSuppressionUntil = 0
        }
        syncMonitoringState(triggerImmediatePoll: false)
    }

    // MARK: - Bidirectional Transport Controls (Off-Main XPC)

    public func play() {
        isUserPlayingIntent = true
        didEmitMode1EndForSession = false
        transport.play()
        let now = CACurrentMediaTime()
        let posSec = progressAnchor.interpolatedSeconds(at: now)
        progressAnchor = progressAnchor.reconciled(
            reportedPosSec: posSec,
            durationSec: progressAnchor.durationSec,
            isAdvancing: true,
            hostNow: now,
            discontinuity: true
        )
        startProgressTimer()
        onInterpolatedProgress?(
            Int64(posSec * 1000.0),
            Int64(progressAnchor.durationSec * 1000.0),
            true
        )
        schedulePostStartReconcile(forSession: sessionGeneration)
    }

    public func pause() {
        isUserPlayingIntent = false
        transport.pause()
        let now = CACurrentMediaTime()
        let posSec = progressAnchor.interpolatedSeconds(at: now)
        progressAnchor = progressAnchor.reconciled(
            reportedPosSec: posSec,
            durationSec: progressAnchor.durationSec,
            isAdvancing: false,
            hostNow: now,
            discontinuity: true
        )
        onInterpolatedProgress?(
            Int64(posSec * 1000.0),
            Int64(progressAnchor.durationSec * 1000.0),
            false
        )
    }

    public func seek(toMs positionMs: Int64) {
        seekGeneration &+= 1
        didEmitMode1EndForSession = false
        let clampedMs = max(0, positionMs)
        if clampedMs <= 2_000 {
            hasObservedPlayingForSession = false
        }
        let durSec = progressAnchor.durationSec
        let targetSec = durSec > 0 ? min(Double(clampedMs) / 1000.0, durSec) : Double(clampedMs) / 1000.0
        let now = CACurrentMediaTime()
        seekTargetSec = targetSec
        seekGuardStart = now
        seekGuardUntil = now + seekGuardDurationSec
        lastKnownPositionMs = Int64(targetSec * 1000.0)

        transport.seek(toSeconds: targetSec)
        progressAnchor = progressAnchor.reconciled(
            reportedPosSec: targetSec,
            durationSec: durSec,
            isAdvancing: progressAnchor.isAdvancing,
            hostNow: now,
            discontinuity: true
        )
        onInterpolatedProgress?(
            Int64(targetSec * 1000.0),
            Int64(durSec * 1000.0),
            progressAnchor.isAdvancing
        )
    }

    public func skipNext() {
        seekGuardUntil = 0
        transport.skipNext()
        schedulePostStartReconcile(forSession: sessionGeneration)
    }

    public func skipPrevious() {
        seekGuardUntil = 0
        transport.skipPrevious()
        schedulePostStartReconcile(forSession: sessionGeneration)
    }

    // MARK: - Polling, Notifications & Monotonic Progress Timer

    private func syncMonitoringState(triggerImmediatePoll: Bool) {
        let shouldObserve = isAppForeground && authorizationStatus.isAuthorized && (isActiveBackend || _isCompanionSyncEnabled)
        guard shouldObserve else {
            teardown.cancelPollTimer()
            teardown.endNotificationsIfNeeded()
            if !isAppForeground {
                teardown.cancelProgressTimer()
            }
            return
        }

        if isActiveBackend {
            startProgressTimer()
        }

        teardown.beginNotificationsIfNeeded { [weak self] in
            Task { @MainActor [weak self] in
                self?.requestCoalescedPoll()
            }
        }

        let targetInterval = recommendedPollInterval()
        if abs(teardown.currentPollInterval() - targetInterval) > 0.05 {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            let intervalMs = Int(targetInterval * 1000.0)
            timer.schedule(
                deadline: .now() + .milliseconds(intervalMs),
                repeating: .milliseconds(intervalMs),
                leeway: .milliseconds(max(20, intervalMs / 10))
            )
            timer.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.requestCoalescedPoll()
                }
            }
            timer.resume()
            teardown.setPollTimer(timer, interval: targetInterval)
        }

        if triggerImmediatePoll {
            requestCoalescedPoll()
        }
    }

    private func recommendedPollInterval() -> TimeInterval {
        if isActiveBackend && progressAnchor.isAdvancing {
            return preferHighFrequencyPolling ? 0.75 : 1.00
        }
        return 3.00
    }

    private func startProgressTimer() {
        teardown.lock.lock()
        let alreadyRunning = (teardown.progressTimer != nil)
        teardown.lock.unlock()
        guard !alreadyRunning, isAppForeground else { return }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isActiveBackend else { return }
                let now = CACurrentMediaTime()
                let posMs = self.progressAnchor.interpolatedPositionMs(at: now)
                let durMs = Int64(self.progressAnchor.durationSec * 1000.0)
                if posMs > self.lastKnownPositionMs {
                    self.lastKnownPositionMs = posMs
                }
                self.onInterpolatedProgress?(posMs, durMs, self.progressAnchor.isAdvancing)
            }
        }
        timer.resume()
        teardown.setProgressTimer(timer)
    }

    private func schedulePostStartReconcile(forSession gen: UInt64) {
        guard isAppForeground else { return }
        let sGen = seekGeneration
        let delays = [350, 950]
        let tasks = delays.map { delayMs in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.isAppForeground,
                      self.sessionGeneration == gen,
                      self.seekGeneration == sGen else {
                    return
                }
                self.requestCoalescedPoll()
            }
        }
        teardown.replacePostStartTasks(tasks)
    }

    /// Coalesces notification bursts to at most 1 in-flight off-main XPC snapshot read at a time.
    public func requestCoalescedPoll() {
        guard isAppForeground, authorizationStatus.isAuthorized, (isActiveBackend || _isCompanionSyncEnabled) else {
            return
        }
        if isPollInFlight {
            hasPendingPoll = true
            return
        }
        isPollInFlight = true
        let sessionGen = sessionGeneration
        let needArtwork = !lastArtworkLoaded && lastArtworkRetryCount < 6
        let transportRef = transport

        let task = Task { [weak self] in
            let snap = await transportRef.readSnapshot(fetchArtwork: needArtwork)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isPollInFlight = false
                if sessionGen == self.sessionGeneration, let snap {
                    self.handlePolledSnapshot(snap)
                }
                if self.hasPendingPoll {
                    self.hasPendingPoll = false
                    self.requestCoalescedPoll()
                }
            }
        }
        teardown.setActivePollTask(task)
    }

    private func handlePolledSnapshot(_ rawSnapshot: SystemAppleMusicSnapshot) {
        // Suppress system notifications fired mid-setQueue / mid-prepareToPlay for Mode 1
        guard !isPreparingMode1 else { return }

        let now = CACurrentMediaTime()

        // Suppress stale .playing reads while async XPC mp.pause() transitions mediaplaybackd after local takeover
        if !isActiveBackend && deactivateSuppressionUntil > 0 {
            if !rawSnapshot.isPlaying || rawSnapshot.playbackState == .paused || rawSnapshot.playbackState == .stopped {
                deactivateSuppressionUntil = 0
            } else if now < deactivateSuppressionUntil {
                return
            } else {
                deactivateSuppressionUntil = 0
            }
        }

        // 1. Mode 1 natural end detection when nowPlayingItem clears (stopped with nil item)
        if !rawSnapshot.hasSession {
            if isActiveBackend && !isCompanionMode && isUserPlayingIntent &&
                hasObservedPlayingForSession && !didEmitMode1EndForSession &&
                now >= playGuardUntil && rawSnapshot.playbackState == .stopped {
                didEmitMode1EndForSession = true
                isUserPlayingIntent = false
                onMode1TrackEnded?()
            }
            return
        }

        // 2. Mode 1 3.2s post-enqueue play guard (ignores stale previous track while Music daemon switches)
        if isActiveBackend && !isCompanionMode && now < playGuardUntil && !playGuardTitle.isEmpty {
            if Self.titlesRoughlyMatch(rawSnapshot.title, playGuardTitle) {
                playGuardUntil = 0
            } else {
                return
            }
        }

        // 3. Apply 1.35s seek guard so stale XPC reads right after scrub don't snap slider backward
        var effectivePosMs = rawSnapshot.positionMs
        let effectiveDurMs = rawSnapshot.durationMs > 0 ? rawSnapshot.durationMs : lastKnownDurationMs
        let identityChanged = (rawSnapshot.identity != lastTrackIdentity)

        if identityChanged {
            seekGuardUntil = 0
            lastTrackIdentity = rawSnapshot.identity
            lastArtworkFileURI = nil
            lastArtworkLoaded = false
            lastArtworkRetryCount = 0
            if rawSnapshot.artworkData == nil && !rawSnapshot.identity.isEmpty {
                // Trigger one artwork-enabled fetch for the newly observed track
                hasPendingPoll = true
            }
        } else if now < seekGuardUntil {
            let elapsed = rawSnapshot.isPlaying ? max(0, now - seekGuardStart) : 0
            let maxSec = effectiveDurMs > 0 ? Double(effectiveDurMs) / 1000.0 : Double.greatestFiniteMagnitude
            let expectedSec = min(maxSec, seekTargetSec + elapsed)
            let reportedSec = Double(effectivePosMs) / 1000.0
            if abs(reportedSec - expectedSec) <= 1.2 {
                seekGuardUntil = 0
            } else {
                effectivePosMs = Int64(expectedSec * 1000.0)
            }
        }

        if rawSnapshot.artworkData != nil {
            lastArtworkLoaded = true
        } else if !identityChanged && !lastArtworkLoaded && lastArtworkRetryCount < 6 {
            lastArtworkRetryCount += 1
        }

        // 4. Mode 1 single-track natural completion detection (handles .stopped resetting pos to 0 AND .paused near end)
        if isActiveBackend && !isCompanionMode && !didEmitMode1EndForSession {
            if rawSnapshot.isPlaying {
                hasObservedPlayingForSession = true
                lastKnownPositionMs = max(lastKnownPositionMs, effectivePosMs)
                if effectiveDurMs > 0 { lastKnownDurationMs = effectiveDurMs }
            } else if isUserPlayingIntent && hasObservedPlayingForSession && now >= playGuardUntil {
                let dur = max(effectiveDurMs, lastKnownDurationMs)
                let nearEndStopThreshold = dur > 0 ? max(dur - 4_000, Int64(Double(dur) * 0.85)) : 0
                let estimatedPosMs = max(lastKnownPositionMs, progressAnchor.interpolatedPositionMs(at: now))
                let reachedEndByDuration = dur > 0 && (estimatedPosMs >= nearEndStopThreshold || effectivePosMs >= nearEndStopThreshold)
                let reachedEndWithoutDuration = dur == 0 && lastKnownPositionMs >= 2_000
                let endedViaStop = (rawSnapshot.playbackState == .stopped) &&
                    (reachedEndByDuration || reachedEndWithoutDuration)
                let endedViaPause = (rawSnapshot.playbackState == .paused) &&
                    dur > 0 && effectivePosMs >= max(0, dur - 1_500)
                if endedViaStop || endedViaPause {
                    didEmitMode1EndForSession = true
                    isUserPlayingIntent = false
                    progressAnchor = progressAnchor.reconciled(
                        reportedPosSec: Double(dur) / 1000.0,
                        durationSec: Double(dur) / 1000.0,
                        isAdvancing: false,
                        hostNow: now,
                        discontinuity: true
                    )
                    onMode1TrackEnded?()
                    return
                }
            }
        }

        // 5. Reconcile monotonic progress anchor when active
        let reconciledSnapshot = SystemAppleMusicSnapshot(
            hasSession: rawSnapshot.hasSession,
            isPlaying: rawSnapshot.isPlaying,
            playbackState: rawSnapshot.playbackState,
            identity: rawSnapshot.identity,
            persistentID: rawSnapshot.persistentID,
            storeID: rawSnapshot.storeID,
            title: rawSnapshot.title,
            artist: rawSnapshot.artist,
            album: rawSnapshot.album,
            positionMs: effectivePosMs,
            durationMs: effectiveDurMs,
            artworkData: rawSnapshot.artworkData
        )

        if isActiveBackend {
            let prevAdvancing = progressAnchor.isAdvancing
            progressAnchor = progressAnchor.reconciled(
                reportedPosSec: Double(effectivePosMs) / 1000.0,
                durationSec: Double(effectiveDurMs) / 1000.0,
                isAdvancing: reconciledSnapshot.isPlaying,
                hostNow: now,
                discontinuity: identityChanged
            )
            if reconciledSnapshot.isPlaying {
                lastKnownPositionMs = max(lastKnownPositionMs, effectivePosMs)
            }
            if prevAdvancing != progressAnchor.isAdvancing {
                syncMonitoringState(triggerImmediatePoll: false)
            }
        }

        // 6. Persist companion artwork JPEG off-main once per identity (bounded <= 20-file LRU)
        if let artData = reconciledSnapshot.artworkData, lastArtworkFileURI == nil {
            onSnapshot?(reconciledSnapshot, nil)
            let expectedIdentity = reconciledSnapshot.identity
            let expectedGen = sessionGeneration
            let cacheDir = artworkCacheDir
            let snapCopy = reconciledSnapshot
            let artTask = Task.detached(priority: .utility) { [weak self] in
                let savedURI = Self.writeCompanionArtworkOffMain(artData, identity: expectedIdentity, directory: cacheDir)
                await MainActor.run { [weak self] in
                    guard let self,
                          self.sessionGeneration == expectedGen,
                          self.lastTrackIdentity == expectedIdentity else {
                        return
                    }
                    self.lastArtworkFileURI = savedURI
                    if savedURI != nil {
                        self.onSnapshot?(snapCopy, savedURI)
                    }
                }
            }
            teardown.setArtworkWriteTask(artTask)
        } else {
            onSnapshot?(reconciledSnapshot, lastArtworkFileURI)
        }
    }

    // MARK: - Helpers

    nonisolated internal static func normalizeMatchText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: " ", with: "")
    }

    nonisolated internal static func titlesRoughlyMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizeMatchText(lhs)
        let b = normalizeMatchText(rhs)
        guard !a.isEmpty && !b.isEmpty else { return false }
        return a == b || a.contains(b) || b.contains(a)
    }

    nonisolated private static func writeCompanionArtworkOffMain(
        _ data: Data,
        identity: String,
        directory: URL
    ) -> String? {
        guard !data.isEmpty else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data(identity.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let fileURL = directory.appendingPathComponent("\(hash).jpg")
        do {
            try data.write(to: fileURL, options: .atomic)
            pruneCompanionArtworkDirectory(directory, maxFiles: maxCachedCompanionCovers)
            return fileURL.absoluteString
        } catch {
            return nil
        }
    }

    nonisolated private static func pruneCompanionArtworkDirectory(_ directory: URL, maxFiles: Int) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let files: [(url: URL, modified: Date)] = urls.compactMap { url in
            guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else {
                return nil
            }
            return (url, vals.contentModificationDate ?? .distantPast)
        }
        guard files.count > maxFiles else { return }
        let sorted = files.sorted { $0.modified < $1.modified }
        for entry in sorted.prefix(files.count - maxFiles) {
            try? fm.removeItem(at: entry.url)
        }
    }
}
