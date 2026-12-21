import CryptoKit
import Foundation

/// Online audio cache manager with SHA-256 keying, O(1) in-memory index (zero main-thread directory scans),
/// size budget LRU pruning, and active-lease protection.
/// Local audio files, covers, logs, and playlists never enter this cache.
public final class AudioCacheManager: AudioCacheManagerProtocol, @unchecked Sendable {
    public static let minimumLimitBytes: Int64 = 256 * 1024 * 1024
    public static let maximumLimitBytes: Int64 = 16 * 1024 * 1024 * 1024
    public static let defaultLimitBytes: Int64 = 2 * 1024 * 1024 * 1024

    private let cacheDirectory: URL
    private let lock = NSLock()
    private let maintenanceQueue = DispatchQueue(label: "io.prismflow.audiocache.maintenance", qos: .utility)
    private var _limitBytes: Int64
    private var activeLeases: [String: Int] = [:]
    private var deferredDeletions: Set<String> = []
    private var keyIndex: [String: URL] = [:]
    private var indexLoaded: Bool = false

    public var limitBytes: Int64 {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _limitBytes
        }
        set {
            let clamped = min(max(newValue, Self.minimumLimitBytes), Self.maximumLimitBytes)
            lock.lock()
            _limitBytes = clamped
            lock.unlock()
            pruneToBudget()
        }
    }

    public init(directory: URL? = nil, limitBytes: Int64 = AudioCacheManager.defaultLimitBytes) {
        let base = directory ?? Self.defaultDirectory()
        self.cacheDirectory = base
        self._limitBytes = min(max(limitBytes, Self.minimumLimitBytes), Self.maximumLimitBytes)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        rebuildIndexLocked()
    }

    public static func cacheKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func canCache(url: URL, headers: [String: String] = [:]) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else {
            return false
        }
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") || path.hasSuffix(".m3u") || path.hasSuffix(".mpd") || path.contains(".ism/") {
            return false
        }
        for key in headers.keys {
            let lower = key.lowercased()
            if lower == "authorization" || lower == "cookie" {
                return false
            }
        }
        return true
    }

    public static func responseAllowsPrivateReplay(headers: [String: String]) -> Bool {
        for (key, value) in headers {
            let lowerKey = key.lowercased()
            if lowerKey == "cache-control" {
                let directives = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                for directive in directives {
                    if directive == "no-store" || directive == "no-cache" { return false }
                    if directive.hasPrefix("max-age=") {
                        let raw = directive.dropFirst("max-age=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                        if Int64(raw) == 0 { return false }
                    }
                }
            } else if lowerKey == "pragma" && value.lowercased().contains("no-cache") {
                return false
            } else if lowerKey == "vary" {
                let parts = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.contains("*") { return false }
            }
        }
        return true
    }

    public func acquireLease(for remoteURL: URL) {
        let key = Self.cacheKey(for: remoteURL)
        lock.lock()
        activeLeases[key, default: 0] += 1
        lock.unlock()
    }

    public func releaseLease(for remoteURL: URL) {
        let key = Self.cacheKey(for: remoteURL)
        var shouldDelete = false
        lock.lock()
        if let count = activeLeases[key] {
            if count > 1 {
                activeLeases[key] = count - 1
            } else {
                activeLeases.removeValue(forKey: key)
                if deferredDeletions.remove(key) != nil {
                    shouldDelete = true
                    keyIndex.removeValue(forKey: key)
                }
            }
        }
        lock.unlock()
        if shouldDelete {
            removeFilesMatchingKey(key)
        }
    }

    /// O(1) main-thread-safe cache lookup backed by in-memory index; touches mtime asynchronously off-main.
    public func cachedURL(for remoteURL: URL) -> URL? {
        guard Self.canCache(url: remoteURL) else { return nil }
        let key = Self.cacheKey(for: remoteURL)
        lock.lock()
        if deferredDeletions.contains(key) {
            lock.unlock()
            return nil
        }
        if !indexLoaded {
            rebuildIndexLocked()
        }
        let candidate = keyIndex[key]
        lock.unlock()

        guard let match = candidate else { return nil }
        guard FileManager.default.fileExists(atPath: match.path) else {
            lock.lock()
            if keyIndex[key] == match {
                keyIndex.removeValue(forKey: key)
            }
            lock.unlock()
            return nil
        }

        // Touch mtime asynchronously off-main for LRU tracking (zero 120Hz UI stutter)
        let matchPath = match.path
        maintenanceQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: matchPath)
        }
        return match
    }

    @discardableResult
    public func store(data: Data, for remoteURL: URL, fileExtension: String? = nil) throws -> URL {
        let key = Self.cacheKey(for: remoteURL)
        let ext: String = {
            if let provided = fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !provided.isEmpty {
                return provided.lowercased()
            }
            let urlExt = remoteURL.pathExtension.lowercased()
            return urlExt.isEmpty ? "audio" : urlExt
        }()
        let target = cacheDirectory.appendingPathComponent("\(key).\(ext)")
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        lock.lock()
        deferredDeletions.remove(key)
        if let existing = keyIndex[key], existing != target {
            try? FileManager.default.removeItem(at: existing)
        }
        lock.unlock()

        try data.write(to: target, options: .atomic)

        lock.lock()
        keyIndex[key] = target
        indexLoaded = true
        lock.unlock()

        pruneToBudget()
        return target
    }

    public func currentUsageBytes() -> Int64 {
        allCachedFiles().reduce(0) { $0 + $1.size }
    }

    public func formattedUsageText() -> String {
        let bytes = currentUsageBytes()
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    public func pruneToBudget() {
        lock.lock()
        defer { lock.unlock() }
        let cap = _limitBytes
        var files = allCachedFiles()
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        guard total > cap else { return }

        // Evict oldest modified files first under lock, skipping actively leased tracks (zero TOCTOU race)
        files.sort { $0.modifiedAt < $1.modifiedAt }
        for item in files {
            if total <= cap { break }
            if (activeLeases[item.key] ?? 0) > 0 { continue }
            if (try? FileManager.default.removeItem(at: item.url)) != nil {
                keyIndex.removeValue(forKey: item.key)
                total -= item.size
            }
        }
    }

    public func clearAll() {
        let files = allCachedFiles()
        lock.lock()
        for item in files {
            if (activeLeases[item.key] ?? 0) > 0 {
                deferredDeletions.insert(item.key)
            } else {
                try? FileManager.default.removeItem(at: item.url)
            }
            keyIndex.removeValue(forKey: item.key)
        }
        lock.unlock()
    }

    // MARK: - Helpers

    private struct CachedEntry {
        let url: URL
        let key: String
        let size: Int64
        let modifiedAt: Date
    }

    private func rebuildIndexLocked() {
        var fresh: [String: URL] = [:]
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in urls {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    let key = url.deletingPathExtension().lastPathComponent
                    if !key.isEmpty {
                        fresh[key] = url
                    }
                }
            }
        }
        keyIndex = fresh
        indexLoaded = true
    }

    private func allCachedFiles() -> [CachedEntry] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls.compactMap { url in
            guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else {
                return nil
            }
            let size = Int64(vals.fileSize ?? 0)
            let modified = vals.contentModificationDate ?? Date.distantPast
            let key = url.deletingPathExtension().lastPathComponent
            return CachedEntry(url: url, key: key, size: size, modifiedAt: modified)
        }
    }

    private func removeFilesMatchingKey(_ key: String) {
        for item in allCachedFiles() where item.key == key {
            try? FileManager.default.removeItem(at: item.url)
        }
    }

    private static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("prismwave-online-audio-v1", isDirectory: true)
    }
}
