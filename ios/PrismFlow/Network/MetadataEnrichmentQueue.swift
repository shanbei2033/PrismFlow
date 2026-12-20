import Foundation
import Combine

// MARK: - Enrichment Outcome (Used Internally & For Deterministic Unit Tests)

public struct TrackEnrichmentOutcome: Sendable {
    public let patch: TrackMetadataPatch?
    public let disposition: MetadataEnrichmentDisposition
    public let failure: OnlineLookupFailure
    public let retryAfterMillis: Int64?

    public init(
        patch: TrackMetadataPatch? = nil,
        disposition: MetadataEnrichmentDisposition = .clear,
        failure: OnlineLookupFailure = .none,
        retryAfterMillis: Int64? = nil
    ) {
        self.patch = patch
        self.disposition = disposition
        self.failure = failure
        self.retryAfterMillis = retryAfterMillis
    }
}

/// Alias matching UI / AppState coordinator naming.
public typealias TrackEnrichmentCoordinator = MetadataEnrichmentQueue

// MARK: - Bounded 5-Worker Persistent Priority Metadata Enrichment Queue

public final class MetadataEnrichmentQueue: @unchecked Sendable {
    public static let shared = MetadataEnrichmentQueue()
    public static let maxConcurrentWorkers = 5

    public typealias TrackEnrichHandler = @Sendable (CatalogTrack) async -> TrackEnrichmentOutcome

    private let repository: TitleMetadataRepository
    private let retryCoordinator: MetadataRetryCoordinator
    private let customEnricher: TrackEnrichHandler?
    private let statusSubject = CurrentValueSubject<EnrichmentStatus, Never>(.idle)
    private let patchSubject = PassthroughSubject<(trackId: String, patch: TrackMetadataPatch), Never>()

    private let lock = NSLock()
    private var tracksById: [String: CatalogTrack] = [:]
    private var catalogOrder: [String] = []
    private var currentTrackId: String?
    private var visibleTrackIds: [String] = []
    private var inFlight: Set<String> = []
    private var pendingPersistedPatches: [String: TrackMetadataPatch] = [:]
    private var isRunning = false
    private var workerTask: Task<Void, Never>?
    private var persistTask: Task<Void, Never>?
    private var retryWakeTask: Task<Void, Never>?

    public var statusPublisher: AnyPublisher<EnrichmentStatus, Never> {
        statusSubject.eraseToAnyPublisher()
    }

    /// Streams each completed `(trackId, patch)` in real time as each worker finishes.
    public var patchPublisher: AnyPublisher<(trackId: String, patch: TrackMetadataPatch), Never> {
        patchSubject.eraseToAnyPublisher()
    }

    public var currentStatus: EnrichmentStatus {
        statusSubject.value
    }

    /// Invoked whenever a track receives auto-enriched or manually selected metadata/cover.
    public var onPatchApplied: (@Sendable (String, TrackMetadataPatch) -> Void)?

    /// Invoked when blank artist/album is filled so lyrics coordinator can immediately re-trigger lookup.
    public var onMetadataDiscovered: (@Sendable (String, String?, String?) -> Void)?

    public init(
        repository: TitleMetadataRepository = .shared,
        retryCoordinator: MetadataRetryCoordinator = MetadataRetryCoordinator(),
        enricher: TrackEnrichHandler? = nil
    ) {
        self.repository = repository
        self.retryCoordinator = retryCoordinator
        self.customEnricher = enricher
        self.pendingPersistedPatches = enricher == nil ? repository.readPersistedPatches() : [:]
    }

    deinit {
        lock.lock()
        let w = workerTask
        let p = persistTask
        let r = retryWakeTask
        workerTask = nil
        persistTask = nil
        retryWakeTask = nil
        lock.unlock()
        w?.cancel()
        p?.cancel()
        r?.cancel()
    }

    // MARK: - Enqueue & Priority Controls (Never Cancels In-Flight Workers)

    /// Enqueues the ENTIRE library (or additional tracks) missing cover, artist, or album.
    /// Never caps the queue size and NEVER cancels in-flight workers.
    public func enqueue(
        tracks: [CatalogTrack],
        currentId: String? = nil,
        visibleIds: [String] = [],
        autoStart: Bool = true
    ) {
        guard !tracks.isEmpty else { return }
        lock.lock()
        var existingOrder = Set(catalogOrder)
        for track in tracks {
            tracksById[track.id] = track
            if existingOrder.insert(track.id).inserted {
                catalogOrder.append(track.id)
            }
        }
        if let currentId, !currentId.isEmpty {
            self.currentTrackId = currentId
        }
        if !visibleIds.isEmpty {
            self.visibleTrackIds = visibleIds
        }
        let shouldStart = autoStart && !isRunning && isEnrichmentAllowed()
        lock.unlock()

        if shouldStart {
            start()
        }
    }

    /// Replaces the tracked catalog snapshot without cancelling in-flight workers.
    public func updateCatalog(
        tracks: [CatalogTrack],
        currentId: String?,
        visibleIds: [String],
        autoStart: Bool = true
    ) {
        lock.lock()
        var map: [String: CatalogTrack] = [:]
        map.reserveCapacity(tracks.count)
        var order: [String] = []
        order.reserveCapacity(tracks.count)
        for track in tracks {
            map[track.id] = track
            order.append(track.id)
        }
        self.tracksById = map
        self.catalogOrder = order
        self.currentTrackId = currentId
        self.visibleTrackIds = visibleIds
        let shouldStart = autoStart && !isRunning && isEnrichmentAllowed()
        lock.unlock()

        if shouldStart {
            start()
        }
    }

    /// Prioritizes `trackIds` (playing track first, visible tracks next) WITHOUT cancelling in-flight workers.
    public func prioritize(trackIds: [String]) {
        let filtered = deduplicatedOrdered(trackIds.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        guard !filtered.isEmpty else { return }
        lock.lock()
        self.currentTrackId = filtered.first
        self.visibleTrackIds = Array(filtered.dropFirst())
        let shouldStart = !isRunning && isEnrichmentAllowed()
        lock.unlock()

        if shouldStart {
            start()
        }
    }

    /// Prioritizes playing track and visible rows WITHOUT cancelling in-flight workers.
    public func prioritize(currentId: String?, visibleIds: [String]) {
        lock.lock()
        self.currentTrackId = currentId
        self.visibleTrackIds = visibleIds
        let shouldStart = !isRunning && isEnrichmentAllowed()
        lock.unlock()

        if shouldStart {
            start()
        }
    }

    /// Clears backoff and retries every track in `tracks` that is still missing artist, album, or usable cover.
    public func retryMissingTracks(_ tracks: [CatalogTrack], currentId: String? = nil, visibleIds: [String] = []) {
        for track in tracks {
            retryCoordinator.clear(track.id)
        }
        repository.resetProviderHealth()
        enqueue(tracks: tracks, currentId: currentId, visibleIds: visibleIds, autoStart: true)
    }

    /// When AVPlayer / scanner discovers late duration for a track, clear NO_MATCH_COOLDOWN so it can disambiguate.
    public func notifyDurationDiscovered(trackId: String, durationMs: Int64) {
        guard durationMs > 0 else { return }
        retryCoordinator.clearNoMatchCooldownIfPresent(key: trackId)
        lock.lock()
        if var track = tracksById[trackId], track.durationMs <= 0 {
            track.durationMs = durationMs
            tracksById[trackId] = track
        }
        let shouldStart = !isRunning && isEnrichmentAllowed()
        lock.unlock()
        if shouldStart { start() }
    }

    public func start() {
        lock.lock()
        if isRunning {
            lock.unlock()
            return
        }
        guard isEnrichmentAllowed() else {
            lock.unlock()
            return
        }
        isRunning = true
        retryWakeTask?.cancel()
        retryWakeTask = nil
        workerTask = Task.detached(priority: .utility) { [weak self] in
            await self?.runWorkerPool()
        }
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        isRunning = false
        let task = workerTask
        let wake = retryWakeTask
        workerTask = nil
        retryWakeTask = nil
        lock.unlock()
        task?.cancel()
        wake?.cancel()
        statusSubject.send(.idle)
    }

    public func resetAndRestart() {
        retryCoordinator.clearAll()
        repository.resetProviderHealth()
        stop()
        start()
    }

    /// Manual cover/metadata selection: saves cover to manual storage, backfills blank artist/album,
    /// and notifies listeners so automatic lyrics lookup re-triggers immediately.
    public func applyManualCandidate(
        track: CatalogTrack,
        candidate: TrackMetadataCandidate
    ) async -> TrackMetadataPatch? {
        let coverUri = await repository.downloadManualCover(from: candidate, forTrackId: track.id)
        let missingArtist = usefulTag(track.artist) == nil
        let missingAlbum = usefulTag(track.album) == nil
        let backfilledArtist = missingArtist ? usefulTag(candidate.artist) : nil
        let backfilledAlbum = missingAlbum ? usefulTag(candidate.album) : nil

        let patch = TrackMetadataPatch(
            artist: backfilledArtist,
            album: backfilledAlbum,
            coverUri: coverUri
        )
        guard !patch.isEmpty else { return nil }

        retryCoordinator.clear(track.id)
        if let coverUri {
            repository.rememberAlbumCover(
                artist: backfilledArtist ?? usefulTag(track.artist),
                album: backfilledAlbum ?? usefulTag(track.album),
                uri: coverUri
            )
        }
        lock.lock()
        if var existing = tracksById[track.id] {
            if let a = patch.artist { existing.artist = a }
            if let al = patch.album { existing.album = al }
            if let c = patch.coverUri { existing.artworkUri = c }
            tracksById[track.id] = existing
        }
        lock.unlock()
        patchSubject.send((trackId: track.id, patch: patch))
        onPatchApplied?(track.id, patch)
        if backfilledArtist != nil || backfilledAlbum != nil {
            onMetadataDiscovered?(track.id, backfilledArtist, backfilledAlbum)
        }
        return patch
    }

    // MARK: - Bounded 5-Worker Pool

    private func isEnrichmentAllowed() -> Bool {
        customEnricher != nil || OnlineMaterialsPolicy.isEnabled()
    }

    private func runWorkerPool() async {
        var totalCompleted = 0
        var totalUpdated = 0

        while !Task.isCancelled && isEnrichmentAllowed() {
            let dueSnapshot = collectDueIds()
            if dueSnapshot.isEmpty {
                if completeRunOrContinue(updated: totalUpdated) {
                    continue
                }
                scheduleRetryWakeIfNeeded()
                return
            }

            var batchInitialTotal = max(totalCompleted + dueSnapshot.count, dueSnapshot.count)
            statusSubject.send(.running(completed: totalCompleted, total: batchInitialTotal))

            await withTaskGroup(of: (String, Bool).self) { group in
                func spawnIfPossible() {
                    while activeWorkerCount() < Self.maxConcurrentWorkers {
                        guard !Task.isCancelled && isEnrichmentAllowed() else { break }
                        guard let nextTrack = dequeueNextTrack() else { break }
                        group.addTask { [weak self] in
                            guard let self else { return (nextTrack.id, false) }
                            let didUpdate = await self.process(track: nextTrack)
                            return (nextTrack.id, didUpdate)
                        }
                    }
                }

                spawnIfPossible()

                while let (finishedId, didUpdate) = await group.next() {
                    markFinished(finishedId)
                    totalCompleted += 1
                    if didUpdate { totalUpdated += 1 }
                    let remaining = collectDueIds().count + activeWorkerCount()
                    batchInitialTotal = max(batchInitialTotal, totalCompleted + remaining)
                    statusSubject.send(.running(completed: totalCompleted, total: batchInitialTotal))

                    if Task.isCancelled || !isEnrichmentAllowed() {
                        group.cancelAll()
                        break
                    }
                    spawnIfPossible()
                }
            }

            if Task.isCancelled || !isEnrichmentAllowed() {
                finishStopped()
                return
            }

            if !completeRunOrContinue(updated: totalUpdated) {
                scheduleRetryWakeIfNeeded()
                return
            }
        }

        finishStopped()
    }

    private func process(track: CatalogTrack) async -> Bool {
        if Task.isCancelled || !isEnrichmentAllowed() { return false }

        let hasArtist = usefulTag(track.artist) != nil
        let hasAlbum = usefulTag(track.album) != nil
        let hasCover = TitleMetadataRepository.hasUsableCover(track.artworkUri)

        if hasArtist && hasAlbum && hasCover {
            retryCoordinator.clear(track.id)
            return false
        }

        if let customEnricher {
            let outcome = await customEnricher(track)
            // NEVER settle or skip a track that was cancelled mid-flight.
            if Task.isCancelled { return false }
            var didApply = false
            if let patch = outcome.patch, !patch.isEmpty {
                recordPatch(trackId: track.id, patch: patch)
                if patch.artist != nil || patch.album != nil {
                    onMetadataDiscovered?(track.id, patch.artist, patch.album)
                }
                didApply = true
            }
            applyDisposition(
                trackId: track.id,
                disposition: outcome.disposition,
                failure: outcome.failure,
                retryAfterMillis: outcome.retryAfterMillis
            )
            return didApply
        }

        if hasArtist && hasAlbum && !hasCover,
           let cached = repository.cachedAlbumCover(artist: track.artist, album: track.album) {
            let patch = TrackMetadataPatch(coverUri: cached)
            recordPatch(trackId: track.id, patch: patch)
            retryCoordinator.clear(track.id)
            return true
        }

        let lookup = await repository.lookup(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            needCover: !hasCover,
            stopOnFirstMatch: true
        )
        // NEVER settle or skip a cancelled track.
        if Task.isCancelled { return false }

        let best = bestAutomaticMatch(
            title: track.title,
            artist: track.artist,
            album: track.album,
            durationMs: track.durationMs,
            rows: lookup.rows
        )

        var signals = [MetadataFailureSignal(failure: lookup.failure, status: lookup.status)]
        var retryable = lookup.retryableFailure
        var retryAfter = lookup.retryAfterMillis

        var patchArtist: String?
        var patchAlbum: String?
        var patchCover: String?
        var missingCoverWithoutCandidate = false

        if let best {
            patchArtist = hasArtist ? nil : usefulTag(best.artist)
            patchAlbum = hasAlbum ? nil : usefulTag(best.album)
            let resolvedArtist = patchArtist ?? usefulTag(track.artist)
            let resolvedAlbum = patchAlbum ?? usefulTag(track.album)

            if !hasCover {
                if let cached = repository.cachedAlbumCover(artist: resolvedArtist, album: resolvedAlbum) {
                    patchCover = cached
                } else {
                    let matching = [best] + matchingTracks(
                        title: track.title,
                        artist: resolvedArtist,
                        album: resolvedAlbum,
                        durationMs: track.durationMs,
                        candidates: lookup.rows
                    ).filter { sameArtistEntity($0.artist, best.artist) }
                    if safeCoverCandidates(matching).isEmpty {
                        missingCoverWithoutCandidate = true
                    } else {
                        let cover = await repository.fetchCover(options: matching)
                        if Task.isCancelled { return false }
                        patchCover = cover.uri
                        if cover.uri != nil {
                            repository.rememberAlbumCover(artist: resolvedArtist, album: resolvedAlbum, uri: cover.uri)
                        } else {
                            signals.append(MetadataFailureSignal(failure: cover.failure, status: cover.status))
                            retryable = retryable || cover.retryableFailure
                            if let ra = cover.retryAfterMillis {
                                retryAfter = max(retryAfter ?? 0, ra)
                            }
                        }
                    }
                }
            }
        }

        if Task.isCancelled { return false }

        let patch = TrackMetadataPatch(artist: patchArtist, album: patchAlbum, coverUri: patchCover)
        let didApply = !patch.isEmpty
        if didApply {
            recordPatch(trackId: track.id, patch: patch)
            if patchArtist != nil || patchAlbum != nil {
                onMetadataDiscovered?(track.id, patchArtist, patchAlbum)
            }
        }

        let decision = metadataEnrichmentDecision(
            signals: signals,
            hasRetryableFailure: retryable && !didApply,
            hasAutomaticMatch: best != nil,
            missingArtworkWithoutCandidate: !hasCover && patchCover == nil && missingCoverWithoutCandidate
        )

        applyDisposition(
            trackId: track.id,
            disposition: decision.disposition,
            failure: decision.retryCause ?? decision.failure,
            retryAfterMillis: retryAfter
        )

        return didApply
    }

    private func applyDisposition(
        trackId: String,
        disposition: MetadataEnrichmentDisposition,
        failure: OnlineLookupFailure,
        retryAfterMillis: Int64?
    ) {
        switch disposition {
        case .clear:
            retryCoordinator.clear(trackId)
        case .transientRetry:
            retryCoordinator.scheduleRetry(
                key: trackId,
                retryAfterMillis: retryAfterMillis,
                failure: failure
            )
        case .noMatchCooldown:
            retryCoordinator.deferWithoutRetry(key: trackId)
        case .permanent:
            retryCoordinator.deferPermanently(key: trackId)
        }
    }

    private func recordPatch(trackId: String, patch: TrackMetadataPatch) {
        lock.lock()
        let prev = pendingPersistedPatches[trackId]
        let merged = TrackMetadataPatch(
            title: patch.title ?? prev?.title,
            artist: patch.artist ?? prev?.artist,
            album: patch.album ?? prev?.album,
            coverUri: patch.coverUri ?? prev?.coverUri
        )
        pendingPersistedPatches[trackId] = merged
        if var existing = tracksById[trackId] {
            if let a = patch.artist { existing.artist = a }
            if let al = patch.album { existing.album = al }
            if let c = patch.coverUri { existing.artworkUri = c }
            tracksById[trackId] = existing
        }
        lock.unlock()

        patchSubject.send((trackId: trackId, patch: patch))
        onPatchApplied?(trackId, patch)
        if customEnricher == nil {
            scheduleDebouncedPersist()
        }
    }

    private func scheduleDebouncedPersist() {
        lock.lock()
        persistTask?.cancel()
        persistTask = Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.lock.lock()
            let snapshot = self.pendingPersistedPatches
            self.lock.unlock()
            self.repository.writePersistedPatches(snapshot)
        }
        lock.unlock()
    }

    private func scheduleRetryWakeIfNeeded() {
        guard isEnrichmentAllowed() else { return }
        lock.lock()
        let candidateKeys = tracksById.values.compactMap { track -> String? in
            guard track.isLocal else { return nil }
            let needsAny = usefulTag(track.artist) == nil
                || usefulTag(track.album) == nil
                || !TitleMetadataRepository.hasUsableCover(track.artworkUri)
            return needsAny ? track.id : nil
        }
        lock.unlock()

        guard let delayMs = retryCoordinator.nextTransientRetryDelayMillis(for: candidateKeys) else {
            return
        }
        let clampedMs = max(100, min(delayMs, 30 * 60_000))
        lock.lock()
        retryWakeTask?.cancel()
        retryWakeTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clampedMs) * 1_000_000)
            guard let self, !Task.isCancelled else { return }
            self.start()
        }
        lock.unlock()
    }

    private func collectDueIds() -> Set<String> {
        lock.lock()
        let tracks = Array(tracksById.values)
        let active = inFlight
        lock.unlock()

        var due = Set<String>()
        for track in tracks {
            guard !active.contains(track.id), track.isLocal else { continue }
            let needsArtist = usefulTag(track.artist) == nil
            let needsAlbum = usefulTag(track.album) == nil
            let needsCover = !TitleMetadataRepository.hasUsableCover(track.artworkUri)
            if (needsArtist || needsAlbum || needsCover) && retryCoordinator.isDue(track.id) {
                due.insert(track.id)
            }
        }
        return due
    }

    private func dequeueNextTrack() -> CatalogTrack? {
        let due = collectDueIds()
        lock.lock()
        defer { lock.unlock() }
        guard let nextId = nextAutomaticMetadataTrack(
            catalogOrder: catalogOrder,
            currentId: currentTrackId,
            visibleIds: visibleTrackIds,
            dueIds: due,
            excluded: inFlight
        ), let track = tracksById[nextId] else {
            return nil
        }
        inFlight.insert(nextId)
        return track
    }

    private func activeWorkerCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return inFlight.count
    }

    private func markFinished(_ id: String) {
        lock.lock()
        inFlight.remove(id)
        lock.unlock()
    }

    /// Returns `true` if newly-enqueued due tracks arrived right as the pool drained so the loop continues without dropping them.
    private func completeRunOrContinue(updated: Int) -> Bool {
        let remainingDue = collectDueIds()
        lock.lock()
        if !remainingDue.isEmpty && isEnrichmentAllowed() {
            lock.unlock()
            return true
        }
        isRunning = false
        inFlight.removeAll()
        workerTask = nil
        lock.unlock()
        statusSubject.send(.completed(updated: updated))
        return false
    }

    private func finishStopped() {
        lock.lock()
        isRunning = false
        inFlight.removeAll()
        workerTask = nil
        lock.unlock()
    }
}
