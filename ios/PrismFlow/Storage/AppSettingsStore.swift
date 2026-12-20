import Combine
import Foundation

/// Reactive settings persistence store covering all PrismFlow Android + iOS settings.
/// Releases its internal lock BEFORE publishing on Combine so re-entrant subscribers never deadlock.
public final class AppSettingsStore: AppSettingsStoreProtocol, @unchecked Sendable {
    private static let storageKey = "io.prismflow.app-settings-v1"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var _settings: AppSettings
    private let subject: CurrentValueSubject<AppSettings, Never>

    public var settings: AppSettings {
        lock.lock()
        defer { lock.unlock() }
        return _settings
    }

    public var settingsPublisher: AnyPublisher<AppSettings, Never> {
        subject.eraseToAnyPublisher()
    }

    public init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
        let loaded = Self.load(from: userDefaults) ?? AppSettings()
        self._settings = loaded
        self.subject = CurrentValueSubject(loaded)
    }

    public func update(_ transform: (inout AppSettings) -> Void) {
        lock.lock()
        var next = _settings
        transform(&next)
        next = Self.sanitized(next)
        _settings = next
        Self.save(next, to: defaults)
        lock.unlock()

        subject.send(next)
    }

    public func resetToDefaults() {
        lock.lock()
        let defaultsValue = AppSettings()
        _settings = defaultsValue
        Self.save(defaultsValue, to: defaults)
        lock.unlock()

        subject.send(defaultsValue)
    }

    // MARK: - Helpers

    private static func sanitized(_ raw: AppSettings) -> AppSettings {
        var copy = raw
        copy.lyricFontSizePt = LyricSizeConstraints.clamp(copy.lyricFontSizePt)
        copy.lyricOffsetMs = min(max(copy.lyricOffsetMs, -15_000), 15_000)
        copy.audioCacheLimitGB = min(max(copy.audioCacheLimitGB, 0.25), 16.0)
        return copy
    }

    private static func load(from defaults: UserDefaults) -> AppSettings? {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return nil
        }
        return sanitized(decoded)
    }

    private static func save(_ settings: AppSettings, to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
