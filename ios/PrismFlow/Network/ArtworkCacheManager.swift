import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Thumbnail URL Sizing (10x Faster Artwork Downloads in Mainland China)

private enum ArtworkSizingPatterns {
    static let qqT002 = try! NSRegularExpression(pattern: #"T002R\d+x\d+M000"#, options: .caseInsensitive)
    static let qqT001 = try! NSRegularExpression(pattern: #"T001R\d+x\d+M000"#, options: .caseInsensitive)
    static let mzstaticSize = try! NSRegularExpression(pattern: #"/\d+x\d+bb\.(?:jpg|jpeg|png)$"#, options: .caseInsensitive)
}

/// Rewrites remote artwork URLs to compact CDN thumbnails for lists/grids (<=360px -> 300px) or high-res hero/FullPlay (>360px -> 800px).
/// Cuts NetEase/QQ/Apple artwork transfer sizes from ~3MB raw images down to ~25-60KB in Mainland China.
public func sizedArtworkURL(_ urlString: String, targetPixels: Int) -> String {
    guard !urlString.isEmpty,
          let components = URLComponents(string: urlString),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let host = components.host?.lowercased() else {
        return urlString
    }

    let size = targetPixels <= 360 ? 300 : 800

    // NetEase music.126.net -> ?param=300y300 or ?param=800y800
    if host == "music.126.net" || host.hasSuffix(".music.126.net") {
        var mutable = components
        mutable.scheme = "https"
        var items = (mutable.queryItems ?? []).filter { $0.name.lowercased() != "param" }
        items.append(URLQueryItem(name: "param", value: "\(size)y\(size)"))
        mutable.queryItems = items
        return mutable.url?.absoluteString ?? urlString
    }

    // QQ Music y.gtimg.cn -> T002R300x300M000 / T002R800x800M000 (or T001R for artist portraits)
    if host == "y.gtimg.cn" || host.hasSuffix(".y.gtimg.cn") {
        var mutable = components
        mutable.scheme = "https"
        var path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if ArtworkSizingPatterns.qqT002.firstMatch(in: path, range: fullRange) != nil {
            path = ArtworkSizingPatterns.qqT002.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "T002R\(size)x\(size)M000"
            )
            mutable.percentEncodedPath = path
            return mutable.url?.absoluteString ?? urlString
        }
        if ArtworkSizingPatterns.qqT001.firstMatch(in: path, range: fullRange) != nil {
            path = ArtworkSizingPatterns.qqT001.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "T001R\(size)x\(size)M000"
            )
            mutable.percentEncodedPath = path
            return mutable.url?.absoluteString ?? urlString
        }
        return mutable.url?.absoluteString ?? urlString
    }

    // Apple mzstatic.com -> /300x300bb.jpg or /800x800bb.jpg
    if host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") {
        var mutable = components
        mutable.scheme = "https"
        let path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if ArtworkSizingPatterns.mzstaticSize.firstMatch(in: path, range: fullRange) != nil {
            mutable.percentEncodedPath = ArtworkSizingPatterns.mzstaticSize.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "/\(size)x\(size)bb.jpg"
            )
            return mutable.url?.absoluteString ?? urlString
        }
        return mutable.url?.absoluteString ?? urlString
    }

    return urlString
}

// MARK: - Artwork Cache Manager (Manual vs Auto Cache Separation)

public final class ArtworkCacheManager: @unchecked Sendable {
    public static let shared = ArtworkCacheManager()

    /// Dedicated high-concurrency URLSession for artwork thumbnails & covers (12 connections/host, 150MB disk + 40MB RAM cache, 4s timeout).
    public static let artworkURLSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 12
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 8.0
        config.waitsForConnectivity = false
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("prismflow-artwork-urlcache-v1", isDirectory: true)
        config.urlCache = URLCache(
            memoryCapacity: 40 * 1024 * 1024,
            diskCapacity: 150 * 1024 * 1024,
            directory: cacheDir
        )
        return URLSession(configuration: config)
    }()

    /// Downloads artwork bytes using CDN thumbnail sizing and high-concurrency URLSession.
    public func downloadArtworkData(from urlString: String, targetPixels: Int) async -> Data? {
        let httpsURL = urlString.lowercased().hasPrefix("http://") ? "https://" + urlString.dropFirst(7) : urlString
        let sized = sizedArtworkURL(httpsURL, targetPixels: targetPixels)
        guard let url = URL(string: sized),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4.0
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        request.setValue(ChinaWeakNetworkClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        if let host = url.host?.lowercased() {
            if host == "music.126.net" || host.hasSuffix(".music.126.net") {
                request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            } else if host == "y.gtimg.cn" || host.hasSuffix(".y.gtimg.cn") {
                request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            } else if host.hasSuffix("gdstudio.xyz") || host.hasSuffix("kuwo.cn") || host.hasSuffix("joox.com") {
                request.setValue("https://music.gdstudio.xyz/", forHTTPHeaderField: "Referer")
            }
        }
        do {
            let (data, response) = try await Self.artworkURLSession.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  data.count >= Self.minImageBytes && data.count <= Self.maxImageBytes else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    /// Off-main-thread ImageIO thumbnail decoding to exact pixel target (never decodes full 3000x3000 image into RAM).
    public static func decodeDownsampledCGImage(data: Data, maxPixelSize: Int) -> CGImage? {
        guard data.count >= minImageBytes, maxPixelSize > 0 else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    public static func decodeDownsampledCGImage(fileURL: URL, maxPixelSize: Int) -> CGImage? {
        guard fileURL.isFileURL, maxPixelSize > 0 else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, options as CFDictionary) else { return nil }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }

    #if canImport(UIKit)
    public static func decodePreparedUIImage(data: Data, maxPixelSize: Int) -> UIImage? {
        guard let cg = decodeDownsampledCGImage(data: data, maxPixelSize: maxPixelSize) else { return nil }
        let image = UIImage(cgImage: cg)
        return image.preparingForDisplay() ?? image
    }

    public static func decodePreparedUIImage(fileURL: URL, maxPixelSize: Int) -> UIImage? {
        guard let cg = decodeDownsampledCGImage(fileURL: fileURL, maxPixelSize: maxPixelSize) else { return nil }
        let image = UIImage(cgImage: cg)
        return image.preparingForDisplay() ?? image
    }
    #endif

    public static let maxImageBytes = 4 * 1024 * 1024
    public static let minImageBytes = 10
    public static let albumCacheMaxBytes: Int64 = 96 * 1024 * 1024
    public static let albumCacheMaxFiles = 500
    public static let remoteCoversCacheMaxBytes: Int64 = 96 * 1024 * 1024
    public static let remoteCoversCacheMaxFiles = 600
    public static let portraitCacheMaxBytes: Int64 = 24 * 1024 * 1024
    public static let portraitCacheMaxFiles = 256

    public let autoAlbumDirectory: URL
    public let manualAlbumDirectory: URL
    public let autoPortraitDirectory: URL
    public let manualPortraitDirectory: URL
    public let remoteCoversDirectory: URL

    private let lock = NSLock()
    private var versions: [String: Int] = [:]
    private var generation: Int = 0
    private var evictedAlbumURIs: Set<String> = []
    private var manualPortraitIndex: [String: URL] = [:]
    private var autoPortraitIndex: [String: URL] = [:]
    private var remoteCoverIndex: [String: URL] = [:]

    public init(cachesBase: URL? = nil, supportBase: URL? = nil) {
        let fm = FileManager.default
        let support = supportBase ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let appRoot = support.appendingPathComponent("PrismFlow", isDirectory: true)
        let root = appRoot.appendingPathComponent("ArtworkCache", isDirectory: true)

        // Persist BOTH auto and manual artwork under Application Support/PrismFlow/ArtworkCache/
        // and remote Home/Trends/Channel/Genre covers under Application Support/PrismFlow/RemoteCovers/
        // so iOS never purges enriched covers/portraits on low-storage sweeps.
        if let cachesBase {
            self.autoAlbumDirectory = cachesBase.appendingPathComponent("album-art-enrichment-v1", isDirectory: true)
            self.autoPortraitDirectory = cachesBase.appendingPathComponent("artist-portraits-v1", isDirectory: true)
            self.remoteCoversDirectory = cachesBase.appendingPathComponent("RemoteCovers", isDirectory: true)
        } else {
            self.autoAlbumDirectory = root.appendingPathComponent("album-art-auto", isDirectory: true)
            self.autoPortraitDirectory = root.appendingPathComponent("artist-portraits-auto", isDirectory: true)
            self.remoteCoversDirectory = appRoot.appendingPathComponent("RemoteCovers", isDirectory: true)
        }
        self.manualAlbumDirectory = root.appendingPathComponent("album-art-manual", isDirectory: true)
        self.manualPortraitDirectory = root.appendingPathComponent("artist-portraits-manual", isDirectory: true)
        migrateLegacyManualArtworkIfNeeded(supportBase: support)
        rebuildPortraitDiskIndex()
        rebuildRemoteCoverDiskIndex()
    }

    private func migrateLegacyManualArtworkIfNeeded(supportBase: URL) {
        let fm = FileManager.default
        let pairs: [(URL, URL)] = [
            (supportBase.appendingPathComponent("artist-portraits-manual", isDirectory: true), manualPortraitDirectory),
            (supportBase.appendingPathComponent("album-art-manual", isDirectory: true), manualAlbumDirectory)
        ]
        for (legacy, target) in pairs where legacy != target {
            guard let files = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil), !files.isEmpty else {
                continue
            }
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            for file in files {
                let dest = target.appendingPathComponent(file.lastPathComponent)
                if !fm.fileExists(atPath: dest.path) {
                    try? fm.moveItem(at: file, to: dest)
                }
            }
        }
    }

    /// Detects real image file extension from magic bytes (never `.img`).
    public static func imageExtension(from data: Data) -> String {
        guard data.count >= 4 else { return "jpg" }
        let b = [UInt8](data.prefix(12))
        if b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return "png" }
        if b[0] == 0xFF && b[1] == 0xD8 { return "jpg" }
        if b.count >= 12,
           b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46,
           b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
            return "webp"
        }
        return "jpg"
    }

    public static func isValidImageData(_ data: Data) -> Bool {
        guard data.count >= minImageBytes && data.count <= maxImageBytes else { return false }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return false
        }
        return w >= 16 && h >= 16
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
        let allowedExts: Set<String> = ["jpg", "jpeg", "png", "webp"]
        for url in urls where allowedExts.contains(url.pathExtension.lowercased()) {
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

    /// Populates the synchronous in-memory disk index for cached remote Home/Trends/Channel/Genre covers.
    public func rebuildRemoteCoverDiskIndex() {
        let map = Self.scanPortraitDirectory(remoteCoversDirectory)
        lock.lock()
        remoteCoverIndex = map
        lock.unlock()
    }

    private static func remoteCoverKey(_ urlString: String) -> String {
        var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("//") {
            trimmed = "https:" + trimmed
        } else if trimmed.lowercased().hasPrefix("http://") {
            trimmed = "https://" + trimmed.dropFirst(7)
        }
        return trimmed
    }

    /// O(1) synchronous lookup of a persisted remote cover file URL for zero-flash Frame-0 rendering on cold start.
    public func cachedRemoteCoverURLSync(for urlString: String) -> URL? {
        let key = Self.remoteCoverKey(urlString)
        guard !key.isEmpty else { return nil }
        let hash = sha256Hex(key)
        lock.lock()
        defer { lock.unlock() }
        return remoteCoverIndex[hash]
    }

    /// Persists downloaded remote cover bytes into `Application Support/PrismFlow/RemoteCovers/<sha256>.jpg`
    /// and updates the O(1) in-memory index so subsequent cold restarts hit disk instantaneously.
    @discardableResult
    public func storeRemoteCover(_ data: Data, for urlString: String) -> URL? {
        let key = Self.remoteCoverKey(urlString)
        guard !key.isEmpty else { return nil }
        guard let normalized = Self.normalizeJPEG(from: data, maxEdge: 1024, maxPixels: 24_000_000, quality: 0.89) else {
            return nil
        }
        let hash = sha256Hex(key)
        let file = remoteCoversDirectory.appendingPathComponent("\(hash).jpg")
        lock.lock()
        defer { lock.unlock() }
        do {
            try FileManager.default.createDirectory(at: remoteCoversDirectory, withIntermediateDirectories: true)
            try normalized.write(to: file, options: .atomic)
        } catch {
            return nil
        }
        remoteCoverIndex[hash] = file
        let uri = file.absoluteString
        generation += 1
        versions[uri] = generation
        let evicted = pruneDirectoryLocked(
            remoteCoversDirectory,
            keeping: file,
            maxBytes: Self.remoteCoversCacheMaxBytes,
            maxFiles: Self.remoteCoversCacheMaxFiles
        )
        for dropped in evicted {
            versions.removeValue(forKey: dropped)
            if let droppedURL = URL(string: dropped) {
                remoteCoverIndex.removeValue(forKey: droppedURL.deletingPathExtension().lastPathComponent.lowercased())
            }
        }
        return file
    }

    public func clearRemoteCoversCache() {
        lock.lock()
        defer { lock.unlock() }
        remoteCoverIndex.removeAll()
        if let files = try? FileManager.default.contentsOfDirectory(at: remoteCoversDirectory, includingPropertiesForKeys: nil) {
            for f in files {
                versions.removeValue(forKey: f.absoluteString)
                try? FileManager.default.removeItem(at: f)
            }
        }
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
        clearRemoteCoversCache()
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
        let allowedExts: Set<String> = ["jpg", "jpeg", "png", "webp"]
        for url in urls where allowedExts.contains(url.pathExtension.lowercased()) {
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
