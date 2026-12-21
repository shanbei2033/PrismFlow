import Foundation
import Combine

// MARK: - HITS Radio Live Station Controller (@MainActor)

private final class StationTasksBox: @unchecked Sendable {
    private let lock = NSLock()
    var loadTask: Task<Void, Never>?
    var tickTask: Task<Void, Never>?
    var playResolveTask: Task<Void, Never>?

    func setLoad(_ task: Task<Void, Never>?) {
        lock.lock(); loadTask = task; lock.unlock()
    }
    func hasLoad() -> Bool {
        lock.lock(); defer { lock.unlock() }; return loadTask != nil
    }
    func setTick(_ task: Task<Void, Never>?) {
        lock.lock(); tickTask?.cancel(); tickTask = task; lock.unlock()
    }
    func setPlayResolve(_ task: Task<Void, Never>?) {
        lock.lock(); playResolveTask?.cancel(); playResolveTask = task; lock.unlock()
    }
    func cancelAll() {
        lock.lock()
        let l = loadTask; let t = tickTask; let p = playResolveTask
        loadTask = nil; tickTask = nil; playResolveTask = nil
        lock.unlock()
        l?.cancel(); t?.cancel(); p?.cancel()
    }
}

@MainActor
public final class StationController: ObservableObject {
    @Published public private(set) var state: RadioState = RadioState()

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
    private let connectivity: ConnectivityMonitor
    private let tasksBox = StationTasksBox()

    private var schedule: HitsSchedule?
    private var lastFetchAtMs: Int64 = 0
    private var pendingStart = false
    private var prior: PriorQueue?
    private var queuedAfterStation: [PlaybackTrack] = []
    private lazy var session: HitsSession<PriorQueue?> = makeSession()

    public var isActive: Bool { session.isActive }

    public init(
        repository: HitsRadioServiceProtocol = HitsScheduleRepository.shared,
        resolver: OnlinePlaybackResolverProtocol = OnlinePlaybackResolver.shared,
        playbackEngine: PlaybackEngineProtocol? = nil,
        connectivity: ConnectivityMonitor = .shared
    ) {
        self.repository = repository
        self.resolver = resolver
        self.playbackEngine = playbackEngine
        self.connectivity = connectivity
        startTicker()
    }

    deinit {
        tasksBox.cancelAll()
    }

    private func makeSession() -> HitsSession<PriorQueue?> {
        HitsSession(
            snapshot: { [weak self] in
                guard let self, let engine = self.playbackEngine else { return nil }
                let st = engine.state
                let snap = PriorQueue(
                    tracks: st.queue,
                    index: st.currentIndex,
                    positionMs: st.positionMs,
                    wasPlaying: st.isPlaying,
                    mode: st.mode
                )
                self.prior = snap
                self.queuedAfterStation.removeAll()
                return snap
            },
            playAtOffset: { [weak self] program, offsetMs in
                self?.beginPlayingProgram(program, offsetMs: offsetMs)
            },
            pauseStation: { [weak self] in
                self?.tasksBox.setPlayResolve(nil)
                guard let engine = self?.playbackEngine else { return }
                if engine.state.currentTrack?.id.hasPrefix("hits:") == true {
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
                }
                self.queuedAfterStation.removeAll()
                self.prior = nil
            }
        )
    }

    private func beginPlayingProgram(_ program: HitsProgram, offsetMs: Int64) {
        tasksBox.setPlayResolve(nil)
        guard let engine = playbackEngine else { return }

        let task = Task { [weak self] in
            guard let self else { return }
            let resolvedURL: String
            var headers: [String: String] = [:]

            if let direct = program.audioUrl,
               (direct.lowercased().hasPrefix("https://") || direct.lowercased().hasPrefix("http://")) {
                resolvedURL = direct
            } else {
                let catalogTrack = CatalogTrack(
                    id: "hits:\(program.id)",
                    title: program.title,
                    artist: program.artist,
                    album: program.album,
                    durationMs: program.durationMs,
                    artworkUri: program.coverUrl,
                    playbackUri: program.audioUrl,
                    provider: program.provider,
                    isLocal: false
                )
                if let res = await self.resolver.resolve(track: catalogTrack, quality: .high320) {
                    resolvedURL = res.playbackUrl
                    headers = res.headers
                } else {
                    self.session.playbackFailed()
                    if let schedule = self.schedule {
                        self.publish(position: self.session.tick(schedule: schedule, now: Date()))
                    }
                    return
                }
            }

            if Task.isCancelled || !self.session.isActive { return }
            let now = Date()
            if now >= program.window.end { return }
            let liveOffsetMs = max(0, Int64(now.timeIntervalSince(program.window.start) * 1000.0))
            let track = PlaybackTrack(
                id: "hits:\(program.id)",
                title: program.title,
                artist: program.artist,
                album: program.album,
                uri: resolvedURL,
                artworkUri: program.coverUrl,
                durationMs: program.durationMs,
                isLocal: false,
                provider: program.provider,
                headers: headers
            )
            engine.playStream(track: track, offsetMs: liveOffsetMs, headers: headers)
        }
        tasksBox.setPlayResolve(task)
    }

    // MARK: - Public Controls

    public func ensureSchedule() {
        let today = utcDateString(for: Date())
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
            if !self.connectivity.isOnline && self.schedule == nil {
                self.pendingStart = false
                self.state.phase = .offline
                return
            }
            if let loaded = await self.repository.fetchSchedule(forceRefresh: force) {
                self.schedule = loaded
                let now = Date()
                if self.pendingStart && !self.session.isActive {
                    self.pendingStart = false
                    if loaded.position(at: now).status == .live {
                        let pos = self.session.start(schedule: loaded, now: now)
                        self.publish(position: pos)
                        return
                    }
                }
                let pos = self.session.tick(schedule: loaded, now: now)
                self.publish(position: pos)
            } else {
                self.pendingStart = false
                self.state.phase = self.connectivity.isOnline ? .error : .offline
                self.state.errorMessage = self.connectivity.isOnline ? "电台节目单暂时不可用" : "当前处于离线状态"
            }
        }
        tasksBox.setLoad(task)
    }

    public func start() {
        guard let loaded = schedule else {
            pendingStart = true
            refresh(force: false)
            return
        }
        pendingStart = false
        let now = Date()
        guard !session.isActive, loaded.position(at: now).status == .live else { return }
        let pos = session.start(schedule: loaded, now: now)
        publish(position: pos)
    }

    public func stop() {
        pendingStart = false
        tasksBox.setPlayResolve(nil)
        session.stop()
        if let loaded = schedule {
            publish(position: loaded.position(at: Date()))
        } else {
            state.active = false
        }
    }

    public func retry() {
        if state.phase == .error || state.phase == .expired || state.phase == .offline {
            refresh(force: true)
        } else if let loaded = schedule {
            publish(position: session.retry(schedule: loaded, now: Date()))
        } else {
            refresh(force: true)
        }
    }

    public func dismissForNewQueue() {
        pendingStart = false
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
            publish(position: session.tick(schedule: loaded, now: Date()))
        }
    }

    // MARK: - 1s Live Clock Ticker

    private func startTicker() {
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, let loaded = self.schedule else { continue }
                let pos = self.session.tick(schedule: loaded, now: Date())
                self.publish(position: pos)
                if self.session.isActive && pos.status == .scheduleExpired &&
                    monotonicMillis() - self.lastFetchAtMs >= 60_000 {
                    self.refresh(force: true)
                }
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
        let subtitle: String? = current.map { prog in
            prog.album.isEmpty ? prog.artist : "\(prog.artist) · \(prog.album)"
        }
        let nextTitle: String? = position.next.map { "\($0.title) - \($0.artist)" }
        let buffering = session.isActive && (playbackEngine?.state.isBuffering ?? false)

        state = RadioState(
            phase: phase,
            title: current?.title,
            subtitle: subtitle,
            nextTitle: nextTitle,
            active: session.isActive,
            canStart: position.status == .live && !session.isActive,
            artworkUri: current?.coverUrl,
            elapsedMs: position.elapsedMs,
            durationMs: current?.durationMs ?? 0,
            buffering: buffering,
            schedule: schedule,
            errorMessage: nil
        )
    }
}
