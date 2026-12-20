import Combine
import Foundation

/// Persists 10-band equalizer state (enabled flag, band gains, and custom user presets) atomically.
/// Unlocks internal `NSLock` strictly before publishing via Combine to guarantee zero re-entrant deadlocks.
public final class EqualizerStore: EqualizerStoreProtocol, @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()
    private var _state: EqualizerState
    private let subject: CurrentValueSubject<EqualizerState, Never>

    public var state: EqualizerState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public var statePublisher: AnyPublisher<EqualizerState, Never> {
        subject.eraseToAnyPublisher()
    }

    public init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? Self.defaultDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("equalizer-v1.json")
        let initial = Self.load(from: self.fileURL)
        self._state = initial
        self.subject = CurrentValueSubject(initial)
    }

    // MARK: - EqualizerStoreProtocol

    public func apply(enabled: Bool, gains: [Int]) {
        let clamped = EqualizerPreset.clampedGains(gains)
        var nextToPublish: EqualizerState?
        lock.lock()
        if _state.enabled != enabled || _state.gains != clamped {
            let next = EqualizerState(enabled: enabled, gains: clamped, savedPresets: _state.savedPresets)
            _state = next
            saveLocked(next)
            nextToPublish = next
        }
        lock.unlock()

        if let nextToPublish {
            subject.send(nextToPublish)
        }
    }

    public func setEnabled(_ enabled: Bool) {
        var nextToPublish: EqualizerState?
        lock.lock()
        if _state.enabled != enabled {
            let next = EqualizerState(enabled: enabled, gains: _state.gains, savedPresets: _state.savedPresets)
            _state = next
            saveLocked(next)
            nextToPublish = next
        }
        lock.unlock()

        if let nextToPublish {
            subject.send(nextToPublish)
        }
    }

    public func setBand(index: Int, gain: Int) {
        guard (0..<EqualizerPreset.bandCount).contains(index) else { return }
        let clamped = min(max(gain, -EqualizerPreset.gainLimit), EqualizerPreset.gainLimit)
        var nextToPublish: EqualizerState?
        lock.lock()
        if _state.gains[index] != clamped {
            var updatedGains = _state.gains
            updatedGains[index] = clamped
            let next = EqualizerState(enabled: _state.enabled, gains: updatedGains, savedPresets: _state.savedPresets)
            _state = next
            saveLocked(next)
            nextToPublish = next
        }
        lock.unlock()

        if let nextToPublish {
            subject.send(nextToPublish)
        }
    }

    public func resetToFlat() {
        var nextToPublish: EqualizerState?
        lock.lock()
        if _state.gains != EqualizerPreset.flatGains {
            let next = EqualizerState(enabled: _state.enabled, gains: EqualizerPreset.flatGains, savedPresets: _state.savedPresets)
            _state = next
            saveLocked(next)
            nextToPublish = next
        }
        lock.unlock()

        if let nextToPublish {
            subject.send(nextToPublish)
        }
    }

    public func savePreset(_ preset: EqualizerPreset) throws {
        guard EqualizerPreset.isValidGains(preset.gains) else {
            throw EqualizerError.invalidGains
        }
        guard preset.isValid else {
            throw EqualizerError.invalidPresetName
        }

        var nextToPublish: EqualizerState?
        var errorToThrow: Error?

        lock.lock()
        let existingNames = (EqualizerPreset.builtIns + _state.savedPresets).map { $0.name.lowercased() }
        if existingNames.contains(preset.name.lowercased()) {
            errorToThrow = EqualizerError.duplicatePresetName
        } else {
            var updatedPresets = _state.savedPresets
            updatedPresets.append(preset)
            let next = EqualizerState(enabled: _state.enabled, gains: preset.gains, savedPresets: updatedPresets)
            _state = next
            saveLocked(next)
            nextToPublish = next
        }
        lock.unlock()

        if let errorToThrow {
            throw errorToThrow
        }
        if let nextToPublish {
            subject.send(nextToPublish)
        }
    }

    @discardableResult
    public func deletePreset(named name: String) -> Bool {
        var nextToPublish: EqualizerState?
        lock.lock()
        if let idx = _state.savedPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            var updatedPresets = _state.savedPresets
            updatedPresets.remove(at: idx)
            let next = EqualizerState(enabled: _state.enabled, gains: _state.gains, savedPresets: updatedPresets)
            _state = next
            saveLocked(next)
            nextToPublish = next
        }
        lock.unlock()

        if let nextToPublish {
            subject.send(nextToPublish)
            return true
        }
        return false
    }

    public func importShareCode(_ code: String) throws -> EqualizerPreset {
        guard let preset = EqualizerPreset.parse(code) else {
            throw EqualizerError.invalidShareCode
        }
        try savePreset(preset)
        return preset
    }

    // MARK: - Persistence

    private static func load(from url: URL) -> EqualizerState {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(EqualizerState.self, from: data) else {
            return .default
        }
        // Filter out any corrupted or duplicate preset entries defensively
        var seen = Set(EqualizerPreset.builtIns.map { $0.name.lowercased() })
        var validSaved: [EqualizerPreset] = []
        for preset in decoded.savedPresets where preset.isValid {
            if seen.insert(preset.name.lowercased()).inserted {
                validSaved.append(preset)
            }
        }
        return EqualizerState(
            enabled: decoded.enabled,
            gains: EqualizerPreset.clampedGains(decoded.gains),
            savedPresets: validSaved
        )
    }

    private func saveLocked(_ state: EqualizerState) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PrismFlow", isDirectory: true)
    }
}
