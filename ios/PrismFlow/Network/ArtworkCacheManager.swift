import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

// MARK: - Artwork Cache Manager (Manual vs Auto Cache Separation)

public final class ArtworkCacheManager: @unchecked Sendable {
    public static let shared = ArtworkCacheManager()

    public static let maxImageBytes = 4 * 1024 * 1024
    public static let minImageBytes = 10
    public static let albumCacheMaxBytes: Int64 = 96 * 1024 * 1024
    public static let albumCacheMaxFiles = 500
    public static let portraitCacheMaxBytes: Int64 = 24 * 1024 * 1024
    public static let portraitCacheMaxFiles = 256

    public let autoAlbumDirectory: URL
    public let manualAlbumDirectory: URL
    public let autoPortraitDirectory: URL
    public let manualPortraitDirectory: URL

    private let lock = NSLock()
    private var versions: [String: Int] = [:]
    private var generation: Int = 0
    private var evictedAlbumURIs: Set<String> = []
    private var manualPortraitIndex: [String: URL] = [:]
    private var autoPortraitIndex: [String: URL] = [:]

    public init(cachesBase: URL? = nil, supportBase: URL? = nil) {
        let fm = FileManager.default
        let caches = cachesBase ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let support = supportBase ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory

        self.autoAlbumDirectory = caches.appendingPathComponent("album-art-enrichment-v1", isDirectory: true)
        self.autoPortraitDirectory = caches.appendingPathComponent("artist-portraits-v1", isDirectory: true)
        self.manualAlbumDirectory = support.appendingPathComponent("album-art-manual", isDirectory: true)
        self.manualPortraitDirectory = support.appendingPathComponent("artist-portraits-manual", isDirectory: true)
        rebuildPortraitDiskIndex()
    }

    /// Populates the synchronous in-memory disk portrait index so Frame 0 renders cached portraits with zero flash.
    public func rebuildPortraitDiskIndex() {
        let manualMap = Self.scanPortraitDirectory(manualPortraitDirectory)
        let autoMap = Self.scanPortraitDirectory(autoPortraitDirectory)
        lock.lock()
        manualPortraitIndex = manualMap
        autoPortraitIndex = autoMap
        lock.unlock()
    }

    private static func scanPortraitDirectory(_ dir: URL) -> [String: URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [:] }
        var map: [String: URL] = [:]
        map.reserveCapacity(urls.count)
        for url in urls where url.pathExtension.lowercased() == "jpg" {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true,
                  let size = values?.fileSize,
                  size >= minImageBytes && size <= maxImageBytes else { continue }
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            if stem.count == 64 {
                map[stem] = url
            }
        }
        return map
    }

    /// O(1) synchronous lookup of a cached manual or auto portrait URL for Frame 0 rendering (zero disk I/O).
    public func cachedPortraitURLSync(artistKey: String) -> URL? {
        guard !artistKey.isEmpty else { return nil }
        let hash = sha256Hex(artistKey)
        lock.lock()
        defer { lock.unlock() }
        return manualPortraitIndex[hash] ?? autoPortraitIndex[hash]
    }

    public func preloadCachedPortraits(artistKeys: [(name: String, key: String)]) -> [String: URL] {
        lock.lock()
        defer { lock.unlock() }
        var out: [String: URL] = [:]
        for item in artistKeys where !item.key.isEmpty {
            let hash = sha256Hex(item.key)
            if let url = manualPortraitIndex[hash] ?? autoPortraitIndex[hash] {
                out[item.name] = url
            }
        }
        return out
    }

    public func imageVersion(for uri: String?) -> Int {
        guard let uri else { return 0 }
        lock.lock()
        defer { lock.unlock() }
        return versions[uri] ?? 0
    }

    @discardableResult
    public func bumpVersion(for uri: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        versions[uri] = generation
        return generation
    }

    public func takeEvictedAlbumURIs() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        let out = evictedAlbumURIs
        evictedAlbumURIs.removeAll()
        return out
    }

    // MARK: - Validation & Image Normalization

    public static func usableArtworkFile(at url: URL) -> Bool {
        guard url.isFileURL else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size >= minImageBytes && size <= maxImageBytes else {
            return false
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return false
        }
        return w >= 16 && h >= 16
    }

    /// Normalizes downloaded artwork bytes to bounded JPEG without retaining huge bitmaps.
    public static func normalizeJPEG(
        from data: Data,
        maxEdge: Int = 1536,
        maxPixels: Int64 = 24_000_000,
        quality: CGFloat = 0.91
    ) -> Data? {
        guard data.count >= minImageBytes && data.count <= maxImageBytes else { return nil }
        let cfData = data as CFData
        guard let source = CGImageSourceCreateWithData(cfData, nil) else { return nil }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        guard (32...8_192).contains(width), (32...8_192).contains(height),
              Int64(width) * Int64(height) <= maxPixels else {
            return nil
        }

        let targetMax = min(max(width, height), maxEdge)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMax,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let destProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let result = output as Data
        return (result.count >= minImageBytes && result.count <= maxImageBytes) ? result : nil
    }

    // MARK: - Auto Album Cover Storage

    public func autoAlbumFileURL(forRemoteURL remoteURL: String) -> URL {
        autoAlbumDirectory.appendingPathComponent("\(sha256Hex(remoteURL)).jpg")
    }

    public func cachedAutoAlbumURI(forRemoteURL remoteURL: String) -> String? {
        let file = autoAlbumFileURL(forRemoteURL: remoteURL)
        guard Self.usableArtworkFile(at: file) else { return nil }
        touchModificationDate(file)
        return file.absoluteString
    }

    public func storeAutoAlbumCover(data: Data, forRemoteURL remoteURL: String) -> String? {
        guard let normalized = Self.normalizeJPEG(from: data, maxEdge: 1536, maxPixels: 24_000_000, quality: 0.91) else {
            return nil
        }
        let file = autoAlbumFileURL(forRemoteURL: remoteURL)
        lock.lock()
        defer { lock.unlock() }
        do {
            try FileManager.default.createDirectory(at: autoAlbumDirectory, withIntermediateDirectories: true)
            try normalized.write(to: file, options: .atomic)
        } catch {
            return nil
        }
        let uri = file.absoluteString
        generation += 1
        versions[uri] = generation
        let evicted = pruneDirectoryLocked(
            autoAlbumDirectory,
            keeping: file,
            maxBytes: Self.albumCacheMaxBytes,
            maxFiles: Self.albumCacheMaxFiles
        )
        evictedAlbumURIs.formUnion(evicted)
        return uri
    }

    public func storeManualAlbumCover(data: Data, trackId: String) -> String? {
        guard let normalized = Self.normalizeJPEG(from: data, maxEdge: 1536, maxPixels: 24_000_000, quality: 0.91) else {
            return nil
        }
        let file = manualAlbumDirectory.appendingPathComponent("\(sha256Hex(trackId)).jpg")
        lock.lock()
        defer { lock.unlock() }
        do {
            try FileManager.default.createDirectory(at: manualAlbumDirectory, withIntermediateDirectories: true)
            try normalized.write(to: file, options: .atomic)
        } catch {
            return nil
        }
        let uri = file.absoluteString
        generation += 1
        versions[uri] = generation
        return uri
    }

    // MARK: - Artist Portrait Storage (Auto vs Manual Strictly Separated)

    public func manualPortraitFileURL(artistKey: String) -> URL {
        manualPortraitDirectory.appendingPathComponent("\(sha256Hex(artistKey)).jpg")
    }

    public func autoPortraitFileURL(artistKey: String) -> URL {
        autoPortraitDirectory.appendingPathComponent("\(sha256Hex(artistKey)).jpg")
    }

    public func optionPortraitFileURL(remoteURL: String) -> URL {
        autoPortraitDirectory.appendingPathComponent("\(sha256Hex("option:" + remoteURL)).jpg")
    }

    public func manualPortraitURI(artistKey: String) -> String? {
        let file = manualPortraitFileURL(artistKey: artistKey)
        return Self.usableArtworkFile(at: file) ? file.absoluteString : nil
    }

    public func autoPortraitURI(artistKey: String) -> String? {
        let file = autoPortraitFileURL(artistKey: artistKey)
        guard Self.usableArtworkFile(at: file) else { return nil }
        touchModificationDate(file)
        return file.absoluteString
    }

    public func storeAutoPortrait(data: Data, to file: URL) -> String? {
        guard let normalized = Self.normalizeJPEG(from: data, maxEdge: 640, maxPixels: 20_000_000, quality: 0.87) else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        do {
            try FileManager.default.createDirectory(at: autoPortraitDirectory, withIntermediateDirectories: true)
            try normalized.write(to: file, options: .atomic)
        } catch {
            return nil
        }
        let uri = file.absoluteString
        let hash = file.deletingPathExtension().lastPathComponent.lowercased()
        autoPortraitIndex[hash] = file
        generation += 1
        versions[uri] = generation
        let evicted = pruneDirectoryLocked(
            autoPortraitDirectory,
            keeping: file,
            maxBytes: Self.portraitCacheMaxBytes,
            maxFiles: Self.portraitCacheMaxFiles
        )
        for dropped in evicted {
            versions.removeValue(forKey: dropped)
            if let droppedURL = URL(string: dropped) {
                autoPortraitIndex.removeValue(forKey: droppedURL.deletingPathExtension().lastPathComponent.lowercased())
            }
        }
        return uri
    }

    public func storeManualPortrait(data: Data, artistKey: String) throws -> String {
        guard let normalized = Self.normalizeJPEG(from: data, maxEdge: 640, maxPixels: 20_000_000, quality: 0.87) else {
            throw NSError(domain: "PrismFlow.ArtworkCache", code: 1, userInfo: [NSLocalizedDescriptionKey: "艺人头像不可用。"])
        }
        let file = manualPortraitFileURL(artistKey: artistKey)
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: manualPortraitDirectory, withIntermediateDirectories: true)
        try normalized.write(to: file, options: .atomic)
        let uri = file.absoluteString
        manualPortraitIndex[sha256Hex(artistKey)] = file
        generation += 1
        versions[uri] = generation
        return uri
    }

    public func discardManualPortrait(artistKey: String) {
        let file = manualPortraitFileURL(artistKey: artistKey)
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: file)
        manualPortraitIndex.removeValue(forKey: sha256Hex(artistKey))
        versions.removeValue(forKey: file.absoluteString)
    }

    // MARK: - Clear Auto Caches Only (Manual Picks Are ALWAYS Preserved)

    public func clearAutoAlbumCache() {
        lock.lock()
        defer { lock.unlock() }
        if let files = try? FileManager.default.contentsOfDirectory(at: autoAlbumDirectory, includingPropertiesForKeys: nil) {
            for f in files {
                evictedAlbumURIs.insert(f.absoluteString)
                versions.removeValue(forKey: f.absoluteString)
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    public func clearAutoPortraitCache() {
        lock.lock()
        defer { lock.unlock() }
        autoPortraitIndex.removeAll()
        if let files = try? FileManager.default.contentsOfDirectory(at: autoPortraitDirectory, includingPropertiesForKeys: nil) {
            for f in files {
                versions.removeValue(forKey: f.absoluteString)
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    public func clearAllAutoCachesKeepingManual() {
        clearAutoAlbumCache()
        clearAutoPortraitCache()
    }

    // MARK: - Helpers

    private func touchModificationDate(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func pruneDirectoryLocked(
        _ dir: URL,
        keeping currentFile: URL,
        maxBytes: Int64,
        maxFiles: Int
    ) -> [String] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var entries: [(url: URL, size: Int64, modified: Date)] = []
        var totalSize: Int64 = 0
        for url in urls where url.pathExtension.lowercased() == "jpg" {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? Date.distantPast
            entries.append((url, size, modified))
            totalSize += size
        }

        if totalSize <= maxBytes && entries.count <= maxFiles { return [] }

        var evicted: [String] = []
        var count = entries.count
        for item in entries.filter({ $0.url != currentFile }).sorted(by: { $0.modified < $1.modified }) {
            if totalSize <= maxBytes && count <= maxFiles { break }
            if (try? fm.removeItem(at: item.url)) != nil {
                evicted.append(item.url.absoluteString)
                totalSize -= item.size
                count -= 1
            }
        }
        return evicted
    }
}

// MARK: - Artwork Source Precedence Policy

public func preferredLocalArtwork(cachedOrEmbedded: String?, sidecar: String?) -> String? {
    cachedOrEmbedded ?? sidecar
}

public func preferredArtworkUri(manual: String?, local: String?, online: String?) -> String? {
    manual ?? local ?? online
}

// MARK: - Async Semaphore for Bounded Concurrency

public actor AsyncSemaphore {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Error>] = []

    public init(value: Int) {
        self.permits = max(1, value)
    }

    public func acquire() async throws {
        try Task.checkCancellation()
        if permits > 0 {
            permits -= 1
            return
        }
        try await withCheckedThrowingContinuation { continuation in
            waiters.append(continuation)
        }
    }

    public func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            permits += 1
        }
    }

    public nonisolated func withPermit<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try await acquire()
        do {
            let result = try await operation()
            await release()
            return result
        } catch {
            await release()
            throw error
        }
    }
}
