import Foundation

/// Manages playback queue order, shuffle timeline, repeat modes, play-next / add-to-queue,
/// context queue construction, and local-only snapshot persistence.
public final class PlaybackQueueManager {
    public static let maxRememberedTracks: Int = 250

    public private(set) var queue: [PlaybackTrack] = []
    public private(set) var currentIndex: Int = -1
    public private(set) var shuffleEnabled: Bool = false
    public private(set) var repeatMode: PlaybackRepeatMode = .off

    /// Holds indices into `queue` representing the active shuffle traversal order.
    private var shuffleOrder: [Int] = []
    private let storageDirectory: URL
    private let snapshotFileURL: URL
    private let snapshotWriteQueue = DispatchQueue(label: "io.prismflow.playback.snapshot", qos: .utility)

    internal var snapshotFileLocation: URL { snapshotFileURL }

    public var currentTrack: PlaybackTrack? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    public var mode: PlaybackMode {
        PlaybackMode.from(repeatMode: repeatMode, shuffle: shuffleEnabled)
    }

    public init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? Self.defaultDirectory()
        self.storageDirectory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.snapshotFileURL = dir.appendingPathComponent("playback-snapshot-v1.json")
    }

    // MARK: - Queue Mutations

    public func setQueue(_ tracks: [PlaybackTrack], startIndex: Int) {
        queue = tracks
        if tracks.isEmpty {
            currentIndex = -1
            shuffleOrder = []
        } else {
            currentIndex = min(max(startIndex, 0), tracks.count - 1)
            rebuildShuffleOrder(anchorIndex: currentIndex)
        }
    }

    @discardableResult
    public func selectIndex(_ index: Int) -> PlaybackTrack? {
        guard index >= 0 && index < queue.count else { return nil }
        currentIndex = index
        if shuffleEnabled && !shuffleOrder.contains(index) {
            rebuildShuffleOrder(anchorIndex: index)
        }
        return queue[index]
    }

    public func playNext(_ track: PlaybackTrack) {
        if queue.isEmpty || currentIndex < 0 {
            setQueue([track], startIndex: 0)
            return
        }
        let insertIndex = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertIndex)
        if shuffleEnabled {
            // Shift indices >= insertIndex up by 1 and place insertIndex right after currentIndex
            shuffleOrder = shuffleOrder.map { $0 >= insertIndex ? $0 + 1 : $0 }
            if let pos = shuffleOrder.firstIndex(of: currentIndex) {
                shuffleOrder.insert(insertIndex, at: pos + 1)
            } else {
                shuffleOrder.append(insertIndex)
            }
        }
    }

    public func addToQueue(_ track: PlaybackTrack) {
        if queue.isEmpty {
            setQueue([track], startIndex: 0)
            return
        }
        let newIndex = queue.count
        queue.append(track)
        if shuffleEnabled {
            shuffleOrder.append(newIndex)
        }
    }

    @discardableResult
    public func remove(at index: Int) -> Bool {
        guard index >= 0 && index < queue.count else { return false }
        let removedCurrent = (index == currentIndex)
        queue.remove(at: index)

        if queue.isEmpty {
            currentIndex = -1
            shuffleOrder = []
            return removedCurrent
        }

        if index < currentIndex {
            currentIndex -= 1
        } else if currentIndex >= queue.count {
            currentIndex = queue.count - 1
        }

        if shuffleEnabled {
            shuffleOrder.removeAll { $0 == index }
            shuffleOrder = shuffleOrder.map { $0 > index ? $0 - 1 : $0 }
            if shuffleOrder.count != queue.count {
                rebuildShuffleOrder(anchorIndex: currentIndex)
            }
        }
        return removedCurrent
    }

    public func move(from source: Int, to destination: Int) {
        guard source >= 0 && source < queue.count,
              destination >= 0 && destination < queue.count,
              source != destination else {
            return
        }
        let item = queue.remove(at: source)
        queue.insert(item, at: destination)

        if currentIndex == source {
            currentIndex = destination
        } else if source < currentIndex && destination >= currentIndex {
            currentIndex -= 1
        } else if source > currentIndex && destination <= currentIndex {
            currentIndex += 1
        }

        if shuffleEnabled {
            rebuildShuffleOrder(anchorIndex: currentIndex)
        }
    }

    public func updateTrackMetadata(_ updated: PlaybackTrack) {
        for i in queue.indices where queue[i].id == updated.id {
            queue[i].title = updated.title
            queue[i].artist = updated.artist
            queue[i].album = updated.album
            if let art = updated.artworkUri {
                queue[i].artworkUri = art
            }
            if updated.durationMs > 0 {
                queue[i].durationMs = updated.durationMs
            }
        }
    }

    @discardableResult
    public func updateResolvedStream(
        at index: Int,
        trackId: String,
        uri: String,
        headers: [String: String],
        artworkUri: String? = nil,
        durationMs: Int64? = nil
    ) -> PlaybackTrack? {
        let targetIndex: Int
        if index >= 0 && index < queue.count && queue[index].id == trackId {
            targetIndex = index
        } else if let matched = queue.firstIndex(where: { $0.id == trackId }) {
            targetIndex = matched
        } else {
            return nil
        }

        queue[targetIndex].uri = uri
        queue[targetIndex].headers = headers
        if let art = artworkUri, !art.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (queue[targetIndex].artworkUri?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            queue[targetIndex].artworkUri = art
        }
        if let dur = durationMs, dur > 0, queue[targetIndex].durationMs <= 0 {
            queue[targetIndex].durationMs = dur
        }
        return queue[targetIndex]
    }

    @discardableResult
    public func resetToVirtualOnlineURI(at index: Int) -> PlaybackTrack? {
        guard index >= 0 && index < queue.count, !queue[index].isLocal else { return nil }
        let virtualURI = PlaybackTrack.virtualOnlineURI(for: queue[index].toCatalogTrack())
        queue[index].uri = virtualURI
        queue[index].headers = [:]
        return queue[index]
    }

    public func clear() {
        queue = []
        currentIndex = -1
        shuffleOrder = []
    }

    // MARK: - Playback Modes

    public func setMode(_ mode: PlaybackMode) {
        repeatMode = mode.repeatMode
        let wasShuffle = shuffleEnabled
        shuffleEnabled = mode.isShuffle
        if shuffleEnabled && (!wasShuffle || shuffleOrder.count != queue.count) {
            rebuildShuffleOrder(anchorIndex: currentIndex)
        } else if !shuffleEnabled {
            shuffleOrder = []
        }
    }

    public func cycleMode() -> PlaybackMode {
        let next = mode.next()
        setMode(next)
        return next
    }

    public func setShuffle(_ enabled: Bool) {
        shuffleEnabled = enabled
        if enabled {
            rebuildShuffleOrder(anchorIndex: currentIndex)
        } else {
            shuffleOrder = []
        }
    }

    public func setRepeatMode(_ mode: PlaybackRepeatMode) {
        repeatMode = mode
    }

    // MARK: - Navigation

    public var canSkipNext: Bool {
        guard !queue.isEmpty, currentIndex >= 0 else { return false }
        if queue.count == 1 { return repeatMode == .all || repeatMode == .one }
        if repeatMode == .all || shuffleEnabled { return true }
        return currentIndex + 1 < queue.count
    }

    public var canSkipPrevious: Bool {
        guard !queue.isEmpty, currentIndex >= 0 else { return false }
        if queue.count == 1 { return repeatMode == .all || repeatMode == .one }
        if repeatMode == .all || shuffleEnabled { return true }
        return currentIndex > 0
    }

    /// Computes the next track index. When `manual == false` (track ended naturally),
    /// `.one` repeats the same track; when `manual == true`, `.one` advances if possible (or restarts when single-track).
    public func nextIndex(manual: Bool) -> Int? {
        guard !queue.isEmpty, currentIndex >= 0 else { return nil }
        if !manual && repeatMode == .one {
            return currentIndex
        }
        if queue.count == 1 && repeatMode == .one {
            return 0
        }

        if shuffleEnabled {
            if shuffleOrder.count != queue.count {
                rebuildShuffleOrder(anchorIndex: currentIndex)
            }
            guard let pos = shuffleOrder.firstIndex(of: currentIndex) else {
                return shuffleOrder.first
            }
            if pos + 1 < shuffleOrder.count {
                return shuffleOrder[pos + 1]
            }
            return (repeatMode == .all || manual) ? shuffleOrder.first : nil
        }

        if currentIndex + 1 < queue.count {
            return currentIndex + 1
        }
        return (repeatMode == .all) ? 0 : nil
    }

    public func previousIndex() -> Int? {
        guard !queue.isEmpty, currentIndex >= 0 else { return nil }

        if shuffleEnabled {
            if shuffleOrder.count != queue.count {
                rebuildShuffleOrder(anchorIndex: currentIndex)
            }
            guard let pos = shuffleOrder.firstIndex(of: currentIndex) else {
                return shuffleOrder.first
            }
            if pos > 0 {
                return shuffleOrder[pos - 1]
            }
            return (repeatMode == .all) ? shuffleOrder.last : nil
        }

        if currentIndex > 0 {
            return currentIndex - 1
        }
        return (repeatMode == .all) ? (queue.count - 1) : nil
    }

    @discardableResult
    public func advanceNext(manual: Bool) -> PlaybackTrack? {
        guard let next = nextIndex(manual: manual) else { return nil }
        currentIndex = next
        return queue[next]
    }

    @discardableResult
    public func advancePrevious() -> PlaybackTrack? {
        guard let prev = previousIndex() else { return nil }
        currentIndex = prev
        return queue[prev]
    }

    /// Returns up to `limit` upcoming queue indices honoring `shuffleOrder` and `.repeatAll` wrap-around.
    public func upcomingTrackIndices(limit: Int = 2) -> [Int] {
        guard limit > 0, !queue.isEmpty, currentIndex >= 0, currentIndex < queue.count else { return [] }
        let maxCount = min(limit, max(0, queue.count - 1))
        guard maxCount > 0 else { return [] }

        var result: [Int] = []
        if shuffleEnabled {
            if shuffleOrder.count != queue.count {
                rebuildShuffleOrder(anchorIndex: currentIndex)
            }
            guard let pos = shuffleOrder.firstIndex(of: currentIndex) else { return [] }
            for step in 1...maxCount {
                let nextPos = pos + step
                if nextPos < shuffleOrder.count {
                    result.append(shuffleOrder[nextPos])
                } else if repeatMode == .all {
                    let wrapped = shuffleOrder[nextPos % shuffleOrder.count]
                    if wrapped != currentIndex && !result.contains(wrapped) {
                        result.append(wrapped)
                    }
                } else {
                    break
                }
            }
            return result
        }

        for step in 1...maxCount {
            let candidate = currentIndex + step
            if candidate < queue.count {
                result.append(candidate)
            } else if repeatMode == .all {
                let wrapped = candidate % queue.count
                if wrapped != currentIndex && !result.contains(wrapped) {
                    result.append(wrapped)
                }
            } else {
                break
            }
        }
        return result
    }

    public func upcomingTracks(limit: Int = 2) -> [PlaybackTrack] {
        upcomingTrackIndices(limit: limit).map { queue[$0] }
    }

    // MARK: - Context Queue Policy (Android Parity)

    public static func contextPlaybackQueue(
        orderedTrackIds: [String],
        selectedId: String,
        resolveTrack: (String) -> PlaybackTrack?,
        isPlayable: (PlaybackTrack) -> Bool = { !$0.uri.isEmpty }
    ) -> ContextPlaybackQueue? {
        contextPlaybackEntries(
            orderedEntries: orderedTrackIds.map { PlaybackContextEntry(entryId: $0, trackId: $0) },
            selectedEntryId: selectedId,
            resolveTrack: resolveTrack,
            isPlayable: isPlayable
        )
    }

    public static func contextPlaybackEntries(
        orderedEntries: [PlaybackContextEntry],
        selectedEntryId: String,
        resolveTrack: (String) -> PlaybackTrack?,
        isPlayable: (PlaybackTrack) -> Bool = { !$0.uri.isEmpty }
    ) -> ContextPlaybackQueue? {
        guard !selectedEntryId.isEmpty,
              orderedEntries.contains(where: { $0.entryId == selectedEntryId }) else {
            return nil
        }
        var seen = Set<String>()
        var playable: [PlaybackTrack] = []
        var selectedIndex = -1

        for entry in orderedEntries {
            guard !entry.entryId.isEmpty, seen.insert(entry.entryId).inserted else { continue }
            let track: PlaybackTrack? = entry.trackId.isEmpty
                ? nil
                : resolveTrack(entry.trackId).flatMap { ($0.id == entry.trackId && isPlayable($0)) ? $0 : nil }
            if track == nil && entry.entryId == selectedEntryId {
                return nil
            }
            guard let track else { continue }
            if entry.entryId == selectedEntryId {
                selectedIndex = playable.count
            }
            playable.append(track)
        }

        guard selectedIndex >= 0 else { return nil }
        return ContextPlaybackQueue(tracks: playable, startIndex: selectedIndex)
    }

    // MARK: - Snapshot Persistence (Local Tracks Only, Max 250)

    public static func makeLocalSnapshot(
        queue: [PlaybackTrack],
        currentIndex: Int,
        positionMs: Int64,
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode
    ) -> PlaybackSnapshot {
        let indexedLocals = queue.enumerated().filter {
            !$0.element.isVirtualOnlineURI &&
                !$0.element.isAppleMusicURI &&
                ($0.element.isLocal || $0.element.uri.lowercased().hasPrefix("file://"))
        }
        let focusedLocalPos = indexedLocals.firstIndex(where: { $0.offset == currentIndex }) ?? -1

        let offset: Int
        if focusedLocalPos >= maxRememberedTracks {
            let maxOffset = max(0, indexedLocals.count - maxRememberedTracks)
            offset = min(focusedLocalPos - maxRememberedTracks / 2, maxOffset)
        } else {
            offset = 0
        }

        let windowed = indexedLocals.dropFirst(offset).prefix(maxRememberedTracks).map { _, track -> PlaybackTrack in
            var safe = track
            // Never persist remote/signed artwork URLs or custom HTTP headers into the resume snapshot
            if let art = safe.artworkUri, !art.hasPrefix("file://") {
                safe.artworkUri = nil
            }
            safe.headers = [:]
            return safe
        }

        let resolvedIndex = focusedLocalPos >= 0 ? max(0, focusedLocalPos - offset) : 0
        let resolvedPosition: Int64 = focusedLocalPos >= 0 ? max(0, positionMs) : 0
        return PlaybackSnapshot(
            tracks: Array(windowed),
            index: min(resolvedIndex, max(0, windowed.count - 1)),
            positionMs: resolvedPosition,
            shuffle: shuffle,
            repeatMode: repeatMode
        )
    }

    public func saveSnapshot(positionMs: Int64) {
        let snap = Self.makeLocalSnapshot(
            queue: queue,
            currentIndex: currentIndex,
            positionMs: positionMs,
            shuffle: shuffleEnabled,
            repeatMode: repeatMode
        )
        let targetURL = snapshotFileURL
        snapshotWriteQueue.sync {
            guard let data = try? JSONEncoder().encode(snap) else { return }
            try? data.write(to: targetURL, options: .atomic)
        }
    }

    public func saveSnapshotAsync(positionMs: Int64) {
        let snap = Self.makeLocalSnapshot(
            queue: queue,
            currentIndex: currentIndex,
            positionMs: positionMs,
            shuffle: shuffleEnabled,
            repeatMode: repeatMode
        )
        let targetURL = snapshotFileURL
        snapshotWriteQueue.async {
            guard let data = try? JSONEncoder().encode(snap) else { return }
            try? data.write(to: targetURL, options: .atomic)
        }
    }

    public func loadSnapshot() -> PlaybackSnapshot? {
        let targetURL = snapshotFileURL
        let rawData: Data? = snapshotWriteQueue.sync {
            try? Data(contentsOf: targetURL)
        }
        guard let data = rawData,
              let snap = try? JSONDecoder().decode(PlaybackSnapshot.self, from: data),
              !snap.tracks.isEmpty else {
            return nil
        }
        let rebasedTracks = snap.tracks.map { track -> PlaybackTrack in
            var copy = track
            if copy.uri.lowercased().hasPrefix("file://") {
                copy.uri = SandboxPathRebaser.rebaseManagedFileURI(copy.uri, storageDirectory: storageDirectory)
            }
            if let art = copy.artworkUri, art.lowercased().hasPrefix("file://") {
                copy.artworkUri = SandboxPathRebaser.rebaseManagedFileURI(art, storageDirectory: storageDirectory)
            }
            return copy
        }
        return PlaybackSnapshot(
            tracks: rebasedTracks,
            index: snap.index,
            positionMs: snap.positionMs,
            shuffle: snap.shuffle,
            repeatMode: snap.repeatMode
        )
    }

    public func restore(from snapshot: PlaybackSnapshot) {
        guard !snapshot.tracks.isEmpty else { return }
        let safeIndex = min(max(snapshot.index, 0), snapshot.tracks.count - 1)
        setQueue(snapshot.tracks, startIndex: safeIndex)
        repeatMode = snapshot.repeatMode
        setShuffle(snapshot.shuffle)
    }

    // MARK: - Shuffle Helper

    private func rebuildShuffleOrder(anchorIndex: Int) {
        guard !queue.isEmpty else {
            shuffleOrder = []
            return
        }
        var rest = Array(queue.indices).filter { $0 != anchorIndex }
        rest.shuffle()
        if anchorIndex >= 0 && anchorIndex < queue.count {
            shuffleOrder = [anchorIndex] + rest
        } else {
            shuffleOrder = rest
        }
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }
}
