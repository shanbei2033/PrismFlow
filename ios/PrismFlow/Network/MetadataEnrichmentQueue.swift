import Foundation
import Combine

// MARK: - Bounded 5-Worker Automatic Metadata Enrichment Queue

public final class MetadataEnrichmentQueue: @unchecked Sendable {
    public static let maxConcurrentWorkers = 5

    private let repository: TitleMetadataRepository
    private let retryCoordinator: MetadataRetryCoordinator
    private let statusSubject = CurrentValueSubject<EnrichmentStatus, Never>(.idle)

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

    public var statusPublisher: AnyPublisher<EnrichmentStatus, Never> {
        statusSubject.eraseToAnyPublisher()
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
        retryCoordinator: MetadataRetryCoordinator = MetadataRetryCoordinator()
    ) {
        self.repository = repository
        self.retryCoordinator = retryCoordinator
        self.pendingPersistedPatches = repository.readPersistedPatches()
    }

    public func updateCatalog(
        tracks: [CatalogTrack],
        currentId: String?,
        visibleIds: [String],
        autoStart: Bool = true
    ) {
        lock.lock()
        var map: [String: CatalogTrack] = [:]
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
        let shouldStart = autoStart && !isRunning && OnlineMaterialsPolicy.isEnabled()
        lock.unlock()

        if shouldStart {
            start()
        }
    }

    public func prioritize(currentId: String?, visibleIds: [String]) {
        lock.lock()
        self.currentTrackId = currentId
        self.visibleTrackIds = visibleIds
        lock.unlock()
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
        let shouldStart = !isRunning && OnlineMaterialsPolicy.isEnabled()
        lock.unlock()
        if shouldStart { start() }
    }

    public func start() {
        lock.lock()
        if isRunning {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        workerTask = Task.detached(priority: .utility) { [weak self] in
            await self?.runWorkerPool()
        }
    }

    public func stop() {
        lock.lock()
        isRunning = false
        let task = workerTask
        workerTask = nil
        lock.unlock()
        task?.cancel()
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
        onPatchApplied?(track.id, patch)
        if backfilledArtist != nil || backfilledAlbum != nil {
            onMetadataDiscovered?(track.id, backfilledArtist, backfilledAlbum)
        }
        return patch
    }

    // MARK: - Worker Loop

    private func runWorkerPool() async {
        let dueSnapshot = collectDueIds()
        let initialTotal = dueSnapshot.count
        if initialTotal == 0 {
            finishRun(updated: 0)
            return
        }

        var completed = 0
        var updated = 0
        statusSubject.send(.running(completed: 0, total: initialTotal))

        await withTaskGroup(of: (String, Bool).self) { group in
            func spawnIfPossible() {
                while activeWorkerCount() < Self.maxConcurrentWorkers {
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
                completed += 1
                if didUpdate { updated += 1 }
                let total = max(initialTotal, completed + collectDueIds().count)
                statusSubject.send(.running(completed: completed, total: total))

                if Task.isCancelled || !OnlineMaterialsPolicy.isEnabled() {
                    group.cancelAll()
                    break
                }
                spawnIfPossible()
            }
        }

        finishRun(updated: updated)
    }

    private func process(track: CatalogTrack) async -> Bool {
        if Task.isCancelled || !OnlineMaterialsPolicy.isEnabled() { return false }
        let hasArtist = usefulTag(track.artist) != nil
        let hasAlbum = usefulTag(track.album) != nil
        let hasCover = track.artworkUri != nil && !(track.artworkUri ?? "").isEmpty

        if hasArtist && hasAlbum && hasCover {
            retryCoordinator.clear(track.id)
            return false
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

        switch decision.disposition {
        case .clear:
            retryCoordinator.clear(track.id)
        case .transientRetry:
            retryCoordinator.scheduleRetry(
                key: track.id,
                retryAfterMillis: retryAfter,
                failure: decision.retryCause ?? decision.failure
            )
        case .noMatchCooldown:
            retryCoordinator.deferWithoutRetry(key: track.id)
        case .permanent:
            retryCoordinator.deferPermanently(key: track.id)
        }

        return didApply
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

        onPatchApplied?(trackId, patch)
        scheduleDebouncedPersist()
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
            let needsCover = track.artworkUri == nil || (track.artworkUri ?? "").isEmpty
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

    private func finishRun(updated: Int) {
        lock.lock()
        isRunning = false
        inFlight.removeAll()
        lock.unlock()
        statusSubject.send(.completed(updated: updated))
    }
}
