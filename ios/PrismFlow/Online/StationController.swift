import Foundation
import Combine

// MARK: - HITS Radio Live Station Controller (@MainActor)

private final class StationTasksBox: @unchecked Sendable {
    private let lock = NSLock()
    var loadTask: Task<Void, Never>?
    var tickTask: Task<Void, Never>?
    var playResolveTask: Task<Void, Never>?
    var prewarmTask: Task<Void, Never>?
    var cloudSyncTask: Task<Void, Never>?

    func setLoad(_ task: Task<Void, Never>?) {
        lock.withLock { loadTask = task }
    }
    func hasLoad() -> Bool {
        lock.withLock { loadTask != nil }
    }
    func setTick(_ task: Task<Void, Never>?) {
        let prev = lock.withLock { () -> Task<Void, Never>? in
            let old = tickTask
            tickTask = task
            return old
        }
        prev?.cancel()
    }
    func hasTick() -> Bool {
        lock.withLock { tickTask != nil }
    }
    func setPlayResolve(_ task: Task<Void, Never>?) {
        let prev = lock.withLock { () -> Task<Void, Never>? in
            let old = playResolveTask
            playResolveTask = task
            return old
        }
        prev?.cancel()
    }
    func setPrewarm(_ task: Task<Void, Never>?) {
        let prev = lock.withLock { () -> Task<Void, Never>? in
            let old = prewarmTask
            prewarmTask = task
            return old
        }
        prev?.cancel()
    }
    func setCloudSync(_ task: Task<Void, Never>?) {
        let prev = lock.withLock { () -> Task<Void, Never>? in
            let old = cloudSyncTask
            cloudSyncTask = task
            return old
        }
        prev?.cancel()
    }
    func cancelAll() {
        let (l, t, p, w, c) = lock.withLock { () -> (Task<Void, Never>?, Task<Void, Never>?, Task<Void, Never>?, Task<Void, Never>?, Task<Void, Never>?) in
            let snapshot = (loadTask, tickTask, playResolveTask, prewarmTask, cloudSyncTask)
            loadTask = nil; tickTask = nil; playResolveTask = nil; prewarmTask = nil; cloudSyncTask = nil
            return snapshot
        }
        l?.cancel(); t?.cancel(); p?.cancel(); w?.cancel(); c?.cancel()
    }
}

@MainActor
public final class StationController: ObservableObject {
    @Published public private(set) var state: RadioState = RadioState()

    /// Decoupled 1s elapsed/duration tick callback (feeds `RadioProgressState` so 5 mounted tabs never re-render every 1s).
    public var onProgressTick: ((Int64, Int64) -> Void)?

    private struct PriorQueue {
        let tracks: [PlaybackTrack]
        let index: Int
        let positionMs: Int64
        let wasPlaying: Bool
        let mode: PlaybackMode
    }

    private let repository: HitsRadioServiceProtocol
    private let resolver: OnlinePlaybackResolverProtocol
    private let playbackEngine: PlaybackEngineProtocol?
    private let audioCache: AudioCacheManagerProtocol?
    private let connectivity: ConnectivityMonitor
    private let qualityProvider: @Sendable () -> OnlineQualityPreference
    private let nowProvider: @Sendable () -> Date
    private let tasksBox = StationTasksBox()

    private var schedule: HitsSchedule?
    private var pendingCloudSchedule: HitsSchedule?
    private var lastFetchAtMs: Int64 = 0
    private var pendingStart = false
    private var isViewVisible = false
    private var prior: PriorQueue?
    private var queuedAfterStation: [PlaybackTrack] = []
    private var currentActiveProgram: HitsProgram?
    private var lastPrewarmedKey: String?
    private var isResolvingProgram = false
    private var resolveToken: Int = 0
    private var bypassCacheOnNextPlay = false
    private var retriedFailureProgramIds: Set<String> = []
    private lazy var session: HitsSession<PriorQueue?> = makeSession()

    public var isActive: Bool { session.isActive }

    public init(
        repository: HitsRadioServiceProtocol = HitsScheduleRepository.shared,
        resolver: OnlinePlaybackResolverProtocol = OnlinePlaybackResolver.shared,
        playbackEngine: PlaybackEngineProtocol? = nil,
        audioCache: AudioCacheManagerProtocol? = nil,
        connectivity: ConnectivityMonitor = .shared,
        qualityProvider: @escaping @Sendable () -> OnlineQualityPreference = { .high320 },
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.repository = repository
        self.resolver = resolver
        self.playbackEngine = playbackEngine
        self.audioCache = audioCache
        self.connectivity = connectivity
        self.qualityProvider = qualityProvider
        self.nowProvider = nowProvider
    }

    deinit {
        tasksBox.cancelAll()
    }

    public func setViewVisible(_ visible: Bool) {
        isViewVisible = visible
        syncTicker()
        if visible, let schedule {
            publish(position: session.tick(schedule: schedule, now: nowProvider()))
        }
    }

    private func makeSession() -> HitsSession<PriorQueue?> {
        HitsSession(
            snapshot: { [weak self] in
                guard let self, let engine = self.playbackEngine else { return nil }
                let st = engine.state
                let snap = PriorQueue(
                    tracks: st.queue,
                    index: st.currentIndex,
                    positionMs: engine.progress.positionMs,
                    wasPlaying: st.isPlaying,
                    mode: st.mode
                )
                self.prior = snap
                self.queuedAfterStation.removeAll()
                engine.setPlaybackMode(.sequential)
                return snap
            },
            playAtOffset: { [weak self] program, _ in
                guard let self else { return }
                let bypass = self.bypassCacheOnNextPlay
                self.bypassCacheOnNextPlay = false
                self.beginPlayingProgram(program, bypassCache: bypass)
            },
            pauseStation: { [weak self] in
                guard let self else { return }
                self.resolveToken &+= 1
                self.tasksBox.setPlayResolve(nil)
                self.tasksBox.setPrewarm(nil)
                self.isResolvingProgram = false
                if !self.session.isActive {
                    self.currentActiveProgram = nil
                }
                guard let engine = self.playbackEngine else { return }
                if engine.state.currentTrack?.id.hasPrefix("hits:") == true || engine.state.isPlaying {
                    engine.pause()
                }
            },
            restorePrior: { [weak self] saved in
                guard let self, let engine = self.playbackEngine else { return }
                if let saved, self.prior != nil {
                    engine.pause()
                    engine.setPlaybackMode(saved.mode)
                    let merged = saved.tracks + self.queuedAfterStation
                    if merged.isEmpty {
                        engine.stop()
                    } else {
                        let safeIndex = min(max(0, saved.index), merged.count - 1)
                        engine.playQueue(merged, startIndex: safeIndex, autoPlay: saved.wasPlaying)
                        if !saved.tracks.isEmpty && saved.positionMs > 0 {
                            engine.seek(to: saved.positionMs)
                        }
                    }
                } else if let saved {
                    engine.setPlaybackMode(saved.mode)
                }
                self.queuedAfterStation.removeAll()
                self.prior = nil
            }
        )
    }

    private static func clampedLiveOffsetMs(for program: HitsProgram, now: Date) -> Int64? {
        guard now < program.window.end else { return nil }
        let rawOffset = max(0, Int64(now.timeIntervalSince(program.window.start) * 1000.0))
        if program.durationMs > 2_000 {
            return min(rawOffset, program.durationMs - 2_000)
        }
        return rawOffset
    }

    private func invalidateCachedAudioAndResolution(for program: HitsProgram?) {
        if let program {
            let trackId = "hits:\(program.id)"
            let qualityTag = playbackEngine?.cacheQualityTag ?? qualityProvider().rawValue
            let trackKey = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: qualityTag)
            audioCache?.evict(key: trackKey)
        }
        if let concrete = resolver as? OnlinePlaybackResolver {
            if let failedUri = playbackEngine?.state.currentTrack?.uri,
               !failedUri.isEmpty,
               isPublicMediaStreamURL(failedUri) {
                concrete.invalidateCache(for: failedUri)
            } else {
                concrete.invalidateCache()
            }
        }
    }

    private func beginPlayingProgram(_ program: HitsProgram, bypassCache: Bool) {
        resolveToken &+= 1
        let activeResolveToken = resolveToken
        tasksBox.setPlayResolve(nil)
        currentActiveProgram = program
        guard let engine = playbackEngine else { return }

        let trackId = "hits:\(program.id)"
        let qualityTag = engine.cacheQualityTag
        let trackKey = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: qualityTag)

        // 1. Cache-first 0ms transition: if position.next was pre-cached onto disk, start immediately with zero network RTT!
        if !bypassCache, audioCache?.cachedEntry(forKey: trackKey) != nil {
            isResolvingProgram = false
            guard let liveOffsetMs = Self.clampedLiveOffsetMs(for: program, now: nowProvider()) else { return }
            let cachedTrack = PlaybackTrack(
                id: trackId,
                title: program.title,
                artist: program.artist,
                album: program.album.isEmpty ? "HITS Radio" : program.album,
                uri: "online://hits/\(urlEncodeQueryComponent(program.id))",
                artworkUri: program.coverUrl,
                durationMs: program.durationMs,
                isLocal: false,
                provider: program.provider
            )
            engine.playStream(track: cachedTrack, offsetMs: liveOffsetMs, headers: [:])
            return
        }

        let quality = qualityProvider()
        isResolvingProgram = true
        if !state.buffering {
            state.buffering = true
        }
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.resolveToken == activeResolveToken {
                    self.isResolvingProgram = false
                }
            }
            let resolvedURL: String
            var headers: [String: String] = [:]
            var resolvedCover = program.coverUrl
            var resolvedDuration = program.durationMs
            var resolvedProvider = program.provider

            // Only bypass resolver when audioUrl is already a validated public China-fast non-overseas direct stream.
            if !bypassCache,
               let direct = program.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               isPublicMediaStreamURL(direct),
               !OnlinePlaybackResolver.isSlowOverseasMediaURL(direct) {
                resolvedURL = direct
            } else {
                let res: OnlinePlaybackResolution?
                if let concrete = self.resolver as? OnlinePlaybackResolver {
                    res = await concrete.resolveRadioProgram(program, quality: quality, ignoreDirectURL: bypassCache)
                } else {
                    let catalogTrack = OnlinePlaybackResolver.radioCatalogTrack(for: program, ignoreDirectURL: bypassCache)
                    res = await self.resolver.resolve(track: catalogTrack, quality: quality)
                }
                guard let res, !res.playbackUrl.lowercased().hasPrefix("applemusic://") else {
                    guard !Task.isCancelled,
                          self.session.isActive,
                          self.resolveToken == activeResolveToken,
                          self.currentActiveProgram?.id == program.id else { return }
                    self.isResolvingProgram = false
                    // Policy: stay cleanly on the failed live slot (ZERO failure auto-skip).
                    self.session.playbackFailed()
                    if let schedule = self.schedule {
                        self.publish(position: self.session.tick(schedule: schedule, now: self.nowProvider()))
                    } else {
                        self.state.phase = .playbackFailed
                        self.state.buffering = false
                        self.state.errorMessage = PrismRadioSkipPolicy.trackUnavailableErrorMessage
                    }
                    return
                }
                resolvedURL = res.playbackUrl
                headers = res.headers
                resolvedCover = res.coverUrl ?? program.coverUrl
                if resolvedDuration <= 0, let dur = res.durationMs {
                    resolvedDuration = dur
                }
                resolvedProvider = res.provider
            }

            if Task.isCancelled
                || !self.session.isActive
                || self.resolveToken != activeResolveToken
                || self.currentActiveProgram?.id != program.id {
                return
            }
            self.isResolvingProgram = false
            let now = self.nowProvider()
            guard let liveOffsetMs = Self.clampedLiveOffsetMs(for: program, now: now) else { return }
            let track = PlaybackTrack(
                id: trackId,
                title: program.title,
                artist: program.artist,
                album: program.album.isEmpty ? "HITS Radio" : program.album,
                uri: resolvedURL,
                artworkUri: resolvedCover,
                durationMs: resolvedDuration,
                isLocal: false,
                provider: resolvedProvider,
                headers: headers
            )
            engine.playStream(track: track, offsetMs: liveOffsetMs, headers: headers)
            if let schedule = self.schedule {
                self.publish(position: self.session.tick(schedule: schedule, now: now))
            }
        }
        tasksBox.setPlayResolve(task)
    }

    private func prewarmNextProgramIfNeeded(_ nextProgram: HitsProgram?) {
        guard session.isActive,
              OnlineMaterialsPolicy.isEnabled(),
              let nextProgram else {
            return
        }
        let quality = qualityProvider()
        let qualityTag = playbackEngine?.cacheQualityTag ?? quality.rawValue
        let prewarmKey = "\(nextProgram.id)|\(qualityTag)"
        guard prewarmKey != lastPrewarmedKey else { return }
        lastPrewarmedKey = prewarmKey
        let cache = audioCache
        let resolverRef = resolver
        let task = Task.detached(priority: .utility) {
            if Task.isCancelled { return }
            if let concrete = resolverRef as? OnlinePlaybackResolver {
                await concrete.prefetchRadioProgram(
                    nextProgram,
                    quality: quality,
                    audioCache: cache,
                    cacheQualityTag: qualityTag
                )
            } else {
                let track = OnlinePlaybackResolver.radioCatalogTrack(for: nextProgram)
                _ = await resolverRef.resolve(track: track, quality: quality)
            }
        }
        tasksBox.setPrewarm(task)
    }

    /// Hooked from `PlaybackEngine` errors for `hits:` tracks: if playback failed on a cached file or stale
    /// direct stream URL, evicts cache and retries THAT SAME live slot ONCE (`bypassCache: true`). Otherwise
    /// stays strictly on the failed live slot (ZERO failure auto-skip) and surfaces the error cleanly.
    public func handlePlaybackFailure(forTrackId trackId: String) {
        guard session.isActive, trackId.hasPrefix("hits:") else { return }
        let matchedProgram: HitsProgram? = {
            if let active = currentActiveProgram, "hits:\(active.id)" == trackId {
                return active
            }
            return nil
        }()
        let qualityTag = playbackEngine?.cacheQualityTag ?? qualityProvider().rawValue
        let trackKey = AudioCacheManager.trackCacheKey(trackId: trackId, qualityTag: qualityTag)
        let hadCachedEntry = audioCache?.cachedEntry(forKey: trackKey) != nil

        // Always evict corrupt disk cache and invalidate broken resolved URL before retrying or failing
        // so manual Retry never replays the exact same broken URL from the 5-min resolution cache.
        audioCache?.evict(key: trackKey)
        if let concrete = resolver as? OnlinePlaybackResolver {
            if let failedUri = playbackEngine?.state.currentTrack?.uri,
               !failedUri.isEmpty,
               isPublicMediaStreamURL(failedUri) {
                concrete.invalidateCache(for: failedUri)
            } else {
                concrete.invalidateCache()
            }
        }

        if let program = matchedProgram,
           retriedFailureProgramIds.insert(program.id).inserted {
            let usedDirectStream: Bool = {
                guard let direct = program.audioUrl?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    return false
                }
                return isPublicMediaStreamURL(direct) && !OnlinePlaybackResolver.isSlowOverseasMediaURL(direct)
            }()
            if hadCachedEntry || usedDirectStream {
                beginPlayingProgram(program, bypassCache: true)
                return
            }
        }
        notifyPlaybackFailed()
    }

    // MARK: - Public Controls

    public func ensureSchedule() {
        let today = utcDateString(for: nowProvider())
        if schedule == nil || schedule?.dateString != today {
            let now = monotonicMillis()
            if lastFetchAtMs == 0 || now - lastFetchAtMs >= 15_000 {
                refresh()
            }
        }
    }

    public func refresh(force: Bool = false) {
        if tasksBox.hasLoad() { return }
        lastFetchAtMs = monotonicMillis()
        state.phase = .loading
        state.errorMessage = nil

        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.tasksBox.setLoad(nil) }
            let concreteRepo = (self.repository as? HitsScheduleRepository).flatMap {
                $0.usesCuratedRadioCatalog ? $0 : nil
            }
            let engineBefore = concreteRepo?.catalogEngine
            if concreteRepo == nil && !self.connectivity.isOnline && self.schedule == nil {
                self.pendingStart = false
                self.state.phase = .offline
                return
            }
            if let loaded = await self.repository.fetchSchedule(forceRefresh: force) {
                self.pendingCloudSchedule = nil
                self.schedule = loaded
                let now = self.nowProvider()
                if self.pendingStart && !self.session.isActive {
                    self.pendingStart = false
                    if loaded.position(at: now).status == .live {
                        let pos = self.session.start(schedule: loaded, now: now)
                        self.syncTicker()
                        self.publish(position: pos)
                        if let concreteRepo, let engineBefore {
                            self.scheduleCloudCatalogSync(repo: concreteRepo, engineBefore: engineBefore, force: force)
                        }
                        return
                    }
                }
                self.syncTicker()
                let pos = self.session.tick(schedule: loaded, now: now)
                self.publish(position: pos)
                if let concreteRepo, let engineBefore {
                    self.scheduleCloudCatalogSync(repo: concreteRepo, engineBefore: engineBefore, force: force)
                }
            } else {
                self.pendingStart = false
                self.state.phase = self.connectivity.isOnline ? .error : .offline
                self.state.errorMessage = self.connectivity.isOnline ? "电台节目单暂时不可用" : "当前处于离线状态"
            }
        }
        tasksBox.setLoad(task)
    }

    private func scheduleCloudCatalogSync(
        repo: HitsScheduleRepository,
        engineBefore: PrismRadioCatalogEngine,
        force: Bool
    ) {
        let task = Task { [weak self] in
            let updated = await repo.refreshCloudCatalogIfNeeded(force: force)
            guard !Task.isCancelled, let self else { return }
            let engineAfter = repo.catalogEngine
            guard updated || engineAfter !== engineBefore else { return }
            let now = self.nowProvider()
            let fresh = engineAfter.generateSchedule(
                channelId: PrismRadioCatalog.defaultChannelId,
                date: now
            )
            // Never interrupt a currently playing track mid-song when cloud catalog hot-swaps;
            // defer promotion until natural track rollover in startTicker() or stop().
            if self.session.isActive,
               let activeProgram = self.currentActiveProgram,
               now < activeProgram.window.end,
               fresh.position(at: now).current?.id != activeProgram.id {
                self.pendingCloudSchedule = fresh
                return
            }
            self.pendingCloudSchedule = nil
            self.schedule = fresh
            self.syncTicker()
            if self.session.isActive {
                self.publish(position: self.session.tick(schedule: fresh, now: now))
            } else {
                self.publish(position: fresh.position(at: now))
            }
        }
        tasksBox.setCloudSync(task)
    }

    private func promotePendingCloudScheduleIfReady(now: Date, force: Bool = false) {
        guard let pending = pendingCloudSchedule else { return }
        if force || !session.isActive {
            schedule = pending
            pendingCloudSchedule = nil
            return
        }
        guard let activeProgram = currentActiveProgram else {
            schedule = pending
            pendingCloudSchedule = nil
            return
        }
        if now >= activeProgram.window.end {
            schedule = pending
            pendingCloudSchedule = nil
        }
    }

    public func start() {
        let now = nowProvider()
        promotePendingCloudScheduleIfReady(now: now, force: true)
        guard let loaded = schedule else {
            pendingStart = true
            refresh(force: false)
            return
        }
        pendingStart = false
        guard !session.isActive, loaded.position(at: now).status == .live else { return }
        retriedFailureProgramIds.removeAll()
        lastPrewarmedKey = nil
        let pos = session.start(schedule: loaded, now: now)
        syncTicker()
        publish(position: pos)
    }

    public func stop() {
        let now = nowProvider()
        resolveToken &+= 1
        pendingStart = false
        tasksBox.setPlayResolve(nil)
        tasksBox.setPrewarm(nil)
        isResolvingProgram = false
        currentActiveProgram = nil
        lastPrewarmedKey = nil
        retriedFailureProgramIds.removeAll()
        session.stop()
        promotePendingCloudScheduleIfReady(now: now, force: true)
        syncTicker()
        if let loaded = schedule {
            publish(position: loaded.position(at: now))
        } else {
            state.active = false
            state.buffering = false
        }
    }

    public func retry() {
        let now = nowProvider()
        retriedFailureProgramIds.removeAll()
        promotePendingCloudScheduleIfReady(now: now, force: true)
        if state.phase == .error || state.phase == .expired || state.phase == .offline {
            refresh(force: true)
        } else if let loaded = schedule {
            invalidateCachedAudioAndResolution(for: loaded.position(at: now).current ?? currentActiveProgram)
            bypassCacheOnNextPlay = true
            defer { bypassCacheOnNextPlay = false }
            publish(position: session.retry(schedule: loaded, now: now))
        } else {
            refresh(force: true)
        }
    }

    public func dismissForNewQueue() {
        pendingStart = false
        tasksBox.setPrewarm(nil)
        guard session.isActive else { return }
        prior = nil
        stop()
    }

    @discardableResult
    public func appendAfterStation(_ tracks: [PlaybackTrack]) -> Bool {
        guard session.isActive, !tracks.isEmpty else { return false }
        queuedAfterStation.append(contentsOf: tracks)
        return true
    }

    public func notifyPlaybackFailed() {
        guard session.isActive else { return }
        session.playbackFailed()
        if let loaded = schedule {
            publish(position: session.tick(schedule: loaded, now: nowProvider()))
        } else {
            state.phase = .playbackFailed
            state.buffering = false
            state.errorMessage = PrismRadioSkipPolicy.trackUnavailableErrorMessage
        }
    }

    /// Evaluates one live-clock tick against the current schedule (promoting deferred cloud catalog
    /// swaps on natural rollover and automatically advancing once `now >= currentProgram.window.end`).
    public func tick(now: Date? = nil) {
        let currentNow = now ?? nowProvider()
        promotePendingCloudScheduleIfReady(now: currentNow)
        guard isViewVisible || session.isActive, let loaded = schedule else {
            tasksBox.setTick(nil)
            return
        }
        let pos = session.tick(schedule: loaded, now: currentNow)
        publish(position: pos)
        if session.isActive && pos.status == .scheduleExpired &&
            monotonicMillis() - lastFetchAtMs >= 60_000 {
            refresh(force: true)
        }
    }

    // MARK: - Gated 1s Live Clock Ticker (Runs Strictly When Visible or Active)

    private func syncTicker() {
        if (isViewVisible || session.isActive) && schedule != nil {
            if !tasksBox.hasTick() {
                startTicker()
            }
        } else {
            tasksBox.setTick(nil)
        }
    }

    private func startTicker() {
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { break }
                guard self.isViewVisible || self.session.isActive, self.schedule != nil else {
                    self.tasksBox.setTick(nil)
                    break
                }
                self.tick(now: self.nowProvider())
            }
        }
        tasksBox.setTick(task)
    }

    private func publish(position: HitsPosition) {
        let phase: RadioPhase
        switch position.status {
        case .live: phase = .live
        case .sourceUnavailable: phase = .unavailable
        case .standby: phase = .standby
        case .offAir: phase = .offAir
        case .scheduleExpired: phase = .expired
        case .playbackFailed: phase = .playbackFailed
        }
        let current = position.current
        if current == nil {
            currentActiveProgram = nil
        }
        let subtitle: String? = current.map { prog in
            prog.album.isEmpty ? prog.artist : "\(prog.artist) · \(prog.album)"
        }
        let nextTitle: String? = position.next.map { "\($0.title) · \($0.artist)" }
        let buffering = session.isActive && phase != .playbackFailed && (isResolvingProgram || (playbackEngine?.state.isBuffering ?? false))
        let durationMs = current?.durationMs ?? 0
        let canStart = position.status == .live && !session.isActive
        let errorMessage: String? = phase == .playbackFailed
            ? PrismRadioSkipPolicy.trackUnavailableErrorMessage
            : nil

        // Emit 1s elapsed/duration tick via decoupled callback (zero global SwiftUI invalidations!).
        onProgressTick?(position.elapsedMs, durationMs)

        // Pre-resolve & pre-cache position.next in the background while current program plays or awaits rollover.
        if session.isActive {
            prewarmNextProgramIfNeeded(position.next)
        }

        // Only mutate @Published state when program metadata/phase/active/buffering actually changes!
        if state.phase != phase
            || state.title != current?.title
            || state.subtitle != subtitle
            || state.nextTitle != nextTitle
            || state.active != session.isActive
            || state.canStart != canStart
            || state.artworkUri != current?.coverUrl
            || state.durationMs != durationMs
            || state.buffering != buffering
            || state.schedule != schedule
            || state.errorMessage != errorMessage {
            state = RadioState(
                phase: phase,
                title: current?.title,
                subtitle: subtitle,
                nextTitle: nextTitle,
                active: session.isActive,
                canStart: canStart,
                artworkUri: current?.coverUrl,
                elapsedMs: 0,
                durationMs: durationMs,
                buffering: buffering,
                schedule: schedule,
                errorMessage: errorMessage
            )
        }
    }
}
