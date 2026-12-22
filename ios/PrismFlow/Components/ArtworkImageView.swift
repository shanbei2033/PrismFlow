import Combine
import CoreGraphics
import CoreImage
import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Artwork Cache & Loader (Zero Main-Thread Disk I/O, 120Hz ProMotion Ready)

public final class PrismArtworkLoader: @unchecked Sendable {
    public static let shared = PrismArtworkLoader()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let silkBackdropCache = NSCache<NSString, UIImage>()
    private let meshCache = NSCache<NSString, FlowMeshBox>()
    private static let sharedCIContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false,
    ])
    private let session: URLSession
    private let resolverLock = NSLock()
    private var _localURLResolver: (@Sendable (URL) -> (url: URL, scopedRoots: [URL]))?

    public func setLocalURLResolver(_ resolver: (@Sendable (URL) -> (url: URL, scopedRoots: [URL]))?) {
        resolverLock.lock()
        _localURLResolver = resolver
        resolverLock.unlock()
    }

    private func resolveLocalAccess(for url: URL) -> (url: URL, scopedRoots: [URL]) {
        resolverLock.lock()
        let resolver = _localURLResolver
        resolverLock.unlock()
        if let resolver {
            return resolver(url)
        }
        let started = url.startAccessingSecurityScopedResource()
        return (url, started ? [url] : [])
    }

    /// Bucket pixel sizes into 256 / 512 / 1024 so Home, Library, Dock, and FullPlay share NSCache hits.
    public static func bucketedPixelSize(_ requested: Int) -> Int {
        if requested <= 280 { return 256 }
        if requested <= 540 { return 512 }
        return 1024
    }

    /// Handles both percent-encoded `file://` URLs and unencoded local paths with Chinese/spaces.
    public static func resolveLocalFileURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("file://") {
            if let parsed = URL(string: trimmed), parsed.isFileURL {
                return parsed
            }
            let stripped = String(trimmed.dropFirst("file://".count))
            let decoded = stripped.removingPercentEncoding ?? stripped
            return URL(fileURLWithPath: decoded)
        }
        return URL(fileURLWithPath: trimmed)
    }

    private final class FlowMeshBox: NSObject {
        let mesh: PrismFlowMesh
        init(_ mesh: PrismFlowMesh) { self.mesh = mesh }
    }

    private init() {
        memoryCache.countLimit = 320
        memoryCache.totalCostLimit = 80 * 1024 * 1024 // 80 MB decoded bitmap budget
        silkBackdropCache.countLimit = 24
        silkBackdropCache.totalCostLimit = 2 * 1024 * 1024
        meshCache.countLimit = 96

        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 12
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 8.0
        config.waitsForConnectivity = false
        config.urlCache = URLCache(
            memoryCapacity: 40 * 1024 * 1024,
            diskCapacity: 150 * 1024 * 1024
        )
        self.session = URLSession(configuration: config)
    }

    public func clearMemoryCache() {
        memoryCache.removeAllObjects()
        silkBackdropCache.removeAllObjects()
        meshCache.removeAllObjects()
    }

    /// Pure O(1) in-memory NSCache lookup (0.01ms, ZERO disk I/O on Main Thread!).
    /// Falls back to larger cached buckets (512, 1024) on a smaller-bucket miss so dismissing
    /// FullPlay back to the 44x44 Dock never flashes a placeholder for 1-3 frames.
    /// When `allowSmallerFallback` is true (used strictly for Frame-0 display while high-res decodes),
    /// also falls back to a 256px bucket already decoded by Home/Library/Dock rows.
    public func cachedImageInMemory(
        uri: String?,
        targetPixelSize: Int = 256,
        revision: Int = 0,
        allowSmallerFallback: Bool = false
    ) -> UIImage? {
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let requestedBucket = Self.bucketedPixelSize(targetPixelSize)
        if let exact = memoryCache.object(forKey: Self.memoryKey(raw: raw, targetPixelSize: requestedBucket, revision: revision)) {
            return exact
        }
        if requestedBucket < 512,
           let medium = memoryCache.object(forKey: Self.memoryKey(raw: raw, targetPixelSize: 512, revision: revision)) {
            return medium
        }
        if requestedBucket < 1024,
           let large = memoryCache.object(forKey: Self.memoryKey(raw: raw, targetPixelSize: 1024, revision: revision)) {
            return large
        }
        if allowSmallerFallback {
            if requestedBucket > 512,
               let medium = memoryCache.object(forKey: Self.memoryKey(raw: raw, targetPixelSize: 512, revision: revision)) {
                return medium
            }
            if requestedBucket > 256,
               let thumb = memoryCache.object(forKey: Self.memoryKey(raw: raw, targetPixelSize: 256, revision: revision)) {
                return thumb
            }
        }
        return nil
    }

    /// Pure O(1) in-memory NSCache lookup with optional synchronous local `RemoteCovers` disk fallback
    /// (ONLY used for above-the-fold cold-start Trends/Home hero cards, NEVER scrolling list rows!).
    public func cachedImageInMemoryOrSyncDisk(
        uri: String?,
        targetPixelSize: Int = 640,
        revision: Int = 0
    ) -> UIImage? {
        if let mem = cachedImageInMemory(uri: uri, targetPixelSize: targetPixelSize, revision: revision) {
            return mem
        }
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let isRemote = raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://")
        let localURL: URL?
        if isRemote {
            localURL = ArtworkCacheManager.shared.cachedRemoteCoverURLSync(for: raw)
        } else {
            localURL = Self.resolveLocalFileURL(raw)
        }
        let requestedBucket = Self.bucketedPixelSize(targetPixelSize)
        guard let localURL, let decoded = downsampleLocalFile(at: localURL, maxPixelSize: requestedBucket) else {
            return nil
        }
        // Never poison high-res buckets (640/1024) with a low-res (< 600px) cached thumbnail!
        let needsUpgrade = isRemote && ArtworkCacheManager.shared.needsRemoteCoverHDUpgrade(
            for: raw,
            diskURL: localURL,
            targetPixelSize: requestedBucket
        )
        let storeBucket = needsUpgrade ? 256 : requestedBucket
        let key = Self.memoryKey(raw: raw, targetPixelSize: storeBucket, revision: revision)
        let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
        memoryCache.setObject(decoded, forKey: key, cost: max(cost, 1))
        return decoded
    }

    /// Background utility warmer for local file:// portraits/covers AND persisted RemoteCovers so cold starts
    /// render with zero flash AND zero main-thread I/O.
    public func preloadLocalFilesIntoMemory(
        uris: [String],
        targetPixelSize: Int = 280,
        revision: Int = 0
    ) {
        let unique = Array(Set(uris.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return }
        let requestedBucket = Self.bucketedPixelSize(targetPixelSize)
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            for raw in unique {
                let targetKey = Self.memoryKey(raw: raw, targetPixelSize: requestedBucket, revision: revision)
                if self.memoryCache.object(forKey: targetKey) != nil { continue }
                let isRemote = raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://")
                let fileURL: URL?
                if isRemote {
                    fileURL = ArtworkCacheManager.shared.cachedRemoteCoverURLSync(for: raw)
                } else {
                    fileURL = Self.resolveLocalFileURL(raw)
                }
                guard let fileURL,
                      let decoded = self.downsampleLocalFile(at: fileURL, maxPixelSize: requestedBucket) else {
                    continue
                }
                let needsUpgrade = isRemote && ArtworkCacheManager.shared.needsRemoteCoverHDUpgrade(
                    for: raw,
                    diskURL: fileURL,
                    targetPixelSize: requestedBucket
                )
                let storeKey = needsUpgrade
                    ? Self.memoryKey(raw: raw, targetPixelSize: 256, revision: revision)
                    : targetKey
                let prepared = await decoded.byPreparingForDisplay() ?? decoded
                let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
                self.memoryCache.setObject(prepared, forKey: storeKey, cost: max(cost, 1))
            }
        }
    }

    public func loadImage(
        uri: String?,
        targetPixelSize: Int = 256,
        revision: Int = 0,
        onlineAllowed: Bool = true,
        timeoutSeconds: TimeInterval = 4.0
    ) async -> UIImage? {
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        let bucket = Self.bucketedPixelSize(targetPixelSize)
        let cacheKey = Self.memoryKey(raw: raw, targetPixelSize: bucket, revision: revision)
        if let cached = memoryCache.object(forKey: cacheKey) {
            return cached
        }

        let decoded: UIImage?
        var storeBucket = bucket
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") {
            // Run RemoteCovers disk lookup, header-only pixel-edge inspection, and !needsUpgrade decode
            // strictly OFF @MainActor in one Task.detached block (zero main-thread disk syscalls!).
            let diskOutcome: (diskURL: URL?, needsUpgrade: Bool, decoded: UIImage?) = await Task.detached(priority: .userInitiated) { [self] in
                guard let diskURL = ArtworkCacheManager.shared.cachedRemoteCoverURLSync(for: raw) else {
                    return (nil, false, nil)
                }
                let needsUpgrade = ArtworkCacheManager.shared.needsRemoteCoverHDUpgrade(
                    for: raw,
                    diskURL: diskURL,
                    targetPixelSize: bucket
                )
                if !needsUpgrade {
                    return (diskURL, false, self.downsampleLocalFile(at: diskURL, maxPixelSize: bucket))
                }
                return (diskURL, true, nil)
            }.value

            if let diskDecoded = diskOutcome.decoded {
                let prepared = await diskDecoded.byPreparingForDisplay() ?? diskDecoded
                let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
                memoryCache.setObject(prepared, forKey: cacheKey, cost: max(cost, 1))
                return prepared
            }

            if let diskURL = diskOutcome.diskURL, diskOutcome.needsUpgrade {
                // Disk file is a low-res (<600px) thumbnail while caller wants HD (>=600px).
                // Try online HD upgrade first; if offline or transient error, decode at full native pixels
                // (`maxPixelSize: bucket`) and cache STRICTLY under bucket 256 (NEVER 1024!) without marking attempted!
                if onlineAllowed {
                    let sized = sizedArtworkURL(raw, targetPixels: bucket)
                    if let url = URL(string: sized) ?? URL(string: raw),
                       let hdImage = await fetchRemoteImage(url: url, cacheKeyURL: raw, maxPixelSize: bucket, timeoutSeconds: timeoutSeconds) {
                        let hdMaxEdge = Int(max(hdImage.size.width * hdImage.scale, hdImage.size.height * hdImage.scale).rounded())
                        if hdMaxEdge < 600 {
                            // Upstream genuinely caps below 600px — avoid repeating HD requests this session.
                            ArtworkCacheManager.shared.markRemoteCoverUpgradeAttempted(for: raw)
                        }
                        let prepared = await hdImage.byPreparingForDisplay() ?? hdImage
                        let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
                        memoryCache.setObject(prepared, forKey: cacheKey, cost: max(cost, 1))
                        return prepared
                    }
                }
                let fallbackDecoded = await Task.detached(priority: .userInitiated) { [self] in
                    self.downsampleLocalFile(at: diskURL, maxPixelSize: bucket)
                }.value
                if let fallbackDecoded {
                    let prepared = await fallbackDecoded.byPreparingForDisplay() ?? fallbackDecoded
                    let thumbKey = Self.memoryKey(raw: raw, targetPixelSize: 256, revision: revision)
                    let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
                    memoryCache.setObject(prepared, forKey: thumbKey, cost: max(cost, 1))
                    return prepared
                }
            }

            // Cold miss (no disk file yet): fetch sized HD URL first, falling back once to `raw` if `sized != raw` fails.
            let sized = sizedArtworkURL(raw, targetPixels: bucket)
            guard onlineAllowed else { return nil }
            var fetched: UIImage?
            var usedRawFallback = false
            if let sizedURL = URL(string: sized) {
                fetched = await fetchRemoteImage(url: sizedURL, cacheKeyURL: raw, maxPixelSize: bucket, timeoutSeconds: timeoutSeconds)
            }
            if fetched == nil, sized != raw, let rawURL = URL(string: raw) {
                usedRawFallback = true
                fetched = await fetchRemoteImage(url: rawURL, cacheKeyURL: raw, maxPixelSize: bucket, timeoutSeconds: timeoutSeconds)
            }
            if let fetched, usedRawFallback, bucket >= 600 {
                let edge = Int(max(fetched.size.width * fetched.scale, fetched.size.height * fetched.scale).rounded())
                if edge < 600 {
                    // Never poison bucket 1024 with a low-res raw fallback after a transient primary-HD failure!
                    storeBucket = 256
                }
            }
            decoded = fetched
        } else {
            guard let fileURL = Self.resolveLocalFileURL(raw) else { return nil }
            decoded = await Task.detached(priority: .userInitiated) { [self] in
                self.downsampleLocalFile(at: fileURL, maxPixelSize: bucket)
            }.value
        }

        guard let decoded else { return nil }
        let prepared = await decoded.byPreparingForDisplay() ?? decoded
        let finalKey = storeBucket == bucket
            ? cacheKey
            : Self.memoryKey(raw: raw, targetPixelSize: storeBucket, revision: revision)
        let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
        memoryCache.setObject(prepared, forKey: finalKey, cost: max(cost, 1))
        return prepared
    }

    /// Pre-bakes a tiny 72x72 silk-blurred & vibrance-boosted cover artwork UIImage off Main Thread
    /// (<20 KB RAM) for Apple Music-style counter-rotating organic FullPlay fluid backdrops!
    public func cachedSilkBackdropImage(cacheIdentity: String) -> UIImage? {
        silkBackdropCache.object(forKey: cacheIdentity as NSString)
    }

    public func prepareSilkBackdropImage(for image: UIImage?, cacheIdentity: String) async -> UIImage? {
        let key = cacheIdentity as NSString
        if let existing = silkBackdropCache.object(forKey: key) {
            return existing
        }
        guard let cgImage = image?.cgImage else { return nil }
        let baked: UIImage? = await Task.detached(priority: .userInitiated) {
            let side = 72
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            guard let ctx = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return nil }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            guard let tiny = ctx.makeImage() else { return nil }

            let input = CIImage(cgImage: tiny)
            let extent = input.extent
            let clamped = input.clampedToExtent()
            let blurred = clamped.applyingGaussianBlur(sigma: 10.5).cropped(to: extent)
            let vibrant: CIImage
            if let filter = CIFilter(name: "CIColorControls") {
                filter.setValue(blurred, forKey: kCIInputImageKey)
                filter.setValue(1.52, forKey: kCIInputSaturationKey)
                filter.setValue(1.06, forKey: kCIInputContrastKey)
                filter.setValue(-0.04, forKey: kCIInputBrightnessKey)
                vibrant = (filter.outputImage ?? blurred).cropped(to: extent)
            } else {
                vibrant = blurred
            }
            guard let outCG = Self.sharedCIContext.createCGImage(vibrant, from: extent) else {
                return UIImage(cgImage: tiny)
            }
            return UIImage(cgImage: outCG)
        }.value

        if let baked {
            let prepared = await baked.byPreparingForDisplay() ?? baked
            let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
            silkBackdropCache.setObject(prepared, forKey: key, cost: max(cost, 1))
            return prepared
        }
        return nil
    }

    public func extractMesh(for image: UIImage?, cacheIdentity: String) async -> PrismFlowMesh {
        let key = cacheIdentity as NSString
        if let boxed = meshCache.object(forKey: key) {
            return boxed.mesh
        }
        guard let cgImage = image?.cgImage else {
            return PrismFlowMesh.fallback(seed: cacheIdentity)
        }
        let mesh = await Task.detached(priority: .userInitiated) {
            PrismFlowMesh.sample(from: cgImage, seed: cacheIdentity)
        }.value
        meshCache.setObject(FlowMeshBox(mesh), forKey: key)
        return mesh
    }

    private func fetchRemoteImage(url: URL, cacheKeyURL: String, maxPixelSize: Int, timeoutSeconds: TimeInterval = 4.0) async -> UIImage? {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = max(1.0, min(timeoutSeconds, 8.0))
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        if let host = url.host?.lowercased() {
            if host == "music.126.net" || host.hasSuffix(".126.net") {
                request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            } else if host == "y.gtimg.cn" || host.hasSuffix(".gtimg.cn") {
                request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            } else if host == "kuwo.cn" || host.hasSuffix(".kuwo.cn") {
                request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
            }
        }
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard !data.isEmpty, data.count <= 12 * 1024 * 1024 else { return nil }
            // Persist downloaded remote cover off-main-thread for zero-flash cold starts!
            let rawKey = cacheKeyURL
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                _ = ArtworkCacheManager.shared.storeRemoteCover(data, for: rawKey)
                return Self.downsampleData(data, maxPixelSize: maxPixelSize)
            }.value
            return decoded
        } catch {
            return nil
        }
    }

    private static func memoryKey(raw: String, targetPixelSize: Int, revision: Int) -> NSString {
        "\(raw)|\(bucketedPixelSize(targetPixelSize))|\(revision)" as NSString
    }

    private func downsampleLocalFile(at url: URL, maxPixelSize: Int) -> UIImage? {
        let access = resolveLocalAccess(for: url)
        defer {
            for root in access.scopedRoots {
                root.stopAccessingSecurityScopedResource()
            }
        }
        let targetURL = access.url
        guard let source = CGImageSourceCreateWithURL(targetURL as CFURL, nil) else {
            return UIImage(contentsOfFile: targetURL.path)
        }
        return Self.downsampleImageSource(source, maxPixelSize: maxPixelSize)
    }

    private static func downsampleData(_ data: Data, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        return downsampleImageSource(source, maxPixelSize: maxPixelSize)
    }

    private static func downsampleImageSource(_ source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 64),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Editorial Multi-Origin Candidate Ordering (Local file:// FIRST -> China-Fast CDN -> Slow Overseas)

private func prismArtworkHostTier(_ host: String) -> (tier: Int, provider: String) {
    if host == "music.126.net" || host.hasSuffix(".126.net") {
        return (0, "netease")
    }
    if host == "y.gtimg.cn" || host.hasSuffix(".gtimg.cn") {
        return (0, "qq")
    }
    if host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") {
        return (0, "itunes")
    }
    if host == "gdstudio.xyz" || host.hasSuffix(".gdstudio.xyz") || host == "gdstudio.org" || host.hasSuffix(".gdstudio.org") {
        return (0, "gdstudio")
    }
    if host == "kuwo.cn" || host.hasSuffix(".kuwo.cn") {
        return (0, "kuwo")
    }
    if host == "kugou.com" || host.hasSuffix(".kugou.com") {
        return (0, "kugou")
    }
    if host == "migu.cn" || host.hasSuffix(".migu.cn") {
        return (0, "migu")
    }
    if host == "joox.com" || host.hasSuffix(".joox.com") {
        return (0, "joox")
    }
    if host == "deezer.com" || host.hasSuffix(".deezer.com") || host == "dzcdn.net" || host.hasSuffix(".dzcdn.net") {
        return (2, "deezer")
    }
    if host == "audius.co" || host.hasSuffix(".audius.co") || host.contains("audius") {
        return (2, "audius")
    }
    if host == "scdn.co" || host.hasSuffix(".scdn.co") || host == "spotify.com" || host.hasSuffix(".spotify.com") {
        return (2, "spotify")
    }
    return (1, host)
}

/// Returns `true` for local `file://` cached covers AND China-fast CDN hosts (`music.126.net`, `y.gtimg.cn`, `mzstatic.com`, `gdstudio`, `kuwo`, `kugou`, `migu`, `joox`).
public func prismIsChinaFastArtworkURL(_ raw: String?) -> Bool {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return false
    }
    let lower = trimmed.lowercased()
    if lower.hasPrefix("file://") || trimmed.hasPrefix("/") {
        return true
    }
    guard let url = URL(string: trimmed),
          let scheme = url.scheme?.lowercased(),
          (scheme == "https" || scheme == "http"),
          let host = url.host?.lowercased(), !host.isEmpty else {
        return false
    }
    return prismArtworkHostTier(host).tier == 0
}

public func prismVariedArtworkCandidates(primary: String?, candidates: [String], limit: Int = 6) -> [String] {
    let cap = min(max(limit, 0), 8)
    guard cap > 0 else { return [] }
    var orderedInput: [String] = []
    if let primary { orderedInput.append(primary) }
    orderedInput.append(contentsOf: candidates)

    var seen = Set<String>()
    var localCandidates: [String] = []
    var tierGrouped: [Int: [String: [String]]] = [:]
    var tierProviderOrder: [Int: [String]] = [:]

    for raw in orderedInput.prefix(96) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        let lower = trimmed.lowercased()

        // 1. ALWAYS preserve local file:// cached fallback covers at highest priority!
        if lower.hasPrefix("file://") || trimmed.hasPrefix("/") {
            if seen.insert(trimmed).inserted {
                localCandidates.append(trimmed)
            }
            continue
        }

        // 2. Upgrade http:// -> https:// for known China-fast CDN hosts if any feed returns http://.
        let normalized: String
        if lower.hasPrefix("http://") {
            let upgraded = "https://" + trimmed.dropFirst("http://".count)
            if let u = URL(string: upgraded), let h = u.host?.lowercased(), prismArtworkHostTier(h).tier == 0 {
                normalized = upgraded
            } else {
                continue
            }
        } else {
            normalized = trimmed
        }

        guard seen.insert(normalized).inserted else { continue }
        guard let url = URL(string: normalized),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              let host = url.host?.lowercased(), !host.isEmpty else { continue }

        let (tier, provider) = prismArtworkHostTier(host)
        if tierGrouped[tier, default: [:]][provider] == nil {
            tierProviderOrder[tier, default: []].append(provider)
        }
        tierGrouped[tier, default: [:]][provider, default: []].append(normalized)
    }

    var result: [String] = []
    result.reserveCapacity(cap)

    // Prepend local file:// cached covers FIRST
    for local in localCandidates {
        result.append(local)
        if result.count == cap { return result }
    }

    // Then Tier 0 (China-fast) -> Tier 1 (general) -> Tier 2 (slow overseas Deezer/Audius)
    for tier in [0, 1, 2] {
        guard let providers = tierProviderOrder[tier], !providers.isEmpty,
              let grouped = tierGrouped[tier] else { continue }
        for i in 0..<cap {
            for provider in providers {
                if let urls = grouped[provider], i < urls.count {
                    result.append(urls[i])
                    if result.count == cap { return result }
                }
            }
        }
    }
    return result
}

// MARK: - ArtworkImageView (Strictly Bounded — NEVER bleeds outside its frame)

public struct ArtworkImageView: View {
    public let uri: String?
    public let cornerRadius: CGFloat
    public let variantSeed: String
    public let revision: Int
    public let targetPixelSize: Int
    public let onlineAllowed: Bool
    public let useGeneratedPlaceholder: Bool
    public let subduedPlaceholder: Bool
    public let onLoadFailed: (() -> Void)?

    @State private var image: UIImage?
    @State private var loadedKey: String = ""

    private var currentKey: String {
        "\(uri ?? "")|\(revision)|\(targetPixelSize)"
    }

    public init(
        uri: String?,
        cornerRadius: CGFloat = 12,
        variantSeed: String = "",
        revision: Int = 0,
        targetPixelSize: Int = 256,
        onlineAllowed: Bool = true,
        useGeneratedPlaceholder: Bool = false,
        subduedPlaceholder: Bool = false,
        onLoadFailed: (() -> Void)? = nil
    ) {
        self.uri = uri
        self.cornerRadius = cornerRadius
        self.variantSeed = variantSeed
        self.revision = revision
        self.targetPixelSize = targetPixelSize
        self.onlineAllowed = onlineAllowed
        self.useGeneratedPlaceholder = useGeneratedPlaceholder
        self.subduedPlaceholder = subduedPlaceholder
        self.onLoadFailed = onLoadFailed
        // O(1) pure in-memory NSCache hit only — zero disk I/O on Main Thread!
        let initialKey = "\(uri ?? "")|\(revision)|\(targetPixelSize)"
        let exactHit = PrismArtworkLoader.shared.cachedImageInMemory(
            uri: uri,
            targetPixelSize: targetPixelSize,
            revision: revision
        )
        let previewHit = exactHit ?? PrismArtworkLoader.shared.cachedImageInMemory(
            uri: uri,
            targetPixelSize: targetPixelSize,
            revision: revision,
            allowSmallerFallback: true
        )
        let isEmptyURI = (uri == nil || uri?.isEmpty == true)
        _image = State(initialValue: previewHit)
        _loadedKey = State(initialValue: (exactHit != nil || (isEmptyURI && onLoadFailed == nil)) ? initialKey : "")
    }

    public var body: some View {
        let key = currentKey
        let displayedImage = (loadedKey == key ? image : nil) ?? PrismArtworkLoader.shared.cachedImageInMemory(
            uri: uri,
            targetPixelSize: targetPixelSize,
            revision: revision,
            allowSmallerFallback: true
        )

        Color.clear
            .overlay {
                if let displayedImage {
                    Image(uiImage: displayedImage)
                        .resizable()
                        .scaledToFill()
                } else if useGeneratedPlaceholder {
                    PrismGeneratedCoverView(identity: variantSeed, subdued: subduedPlaceholder)
                } else {
                    AbstractCoverView(variant: Int(prismStableHash(variantSeed) % 3))
                }
            }
            .modifier(ArtworkCornerClipModifier(cornerRadius: cornerRadius))
            .task(id: "\(key)|\(onlineAllowed)") {
                guard let uri, !uri.isEmpty else {
                    if image != nil { image = nil }
                    if onLoadFailed != nil {
                        if loadedKey != key { loadedKey = key }
                        onLoadFailed?()
                    }
                    return
                }
                guard loadedKey != key || image == nil else { return }
                if let memHit = PrismArtworkLoader.shared.cachedImageInMemory(
                    uri: uri,
                    targetPixelSize: targetPixelSize,
                    revision: revision
                ) {
                    if image !== memHit || loadedKey != key {
                        image = memHit
                        loadedKey = key
                    }
                    return
                }
                let loaded = await PrismArtworkLoader.shared.loadImage(
                    uri: uri,
                    targetPixelSize: targetPixelSize,
                    revision: revision,
                    onlineAllowed: onlineAllowed
                )
                if !Task.isCancelled {
                    image = loaded
                    loadedKey = key
                    if loaded == nil {
                        onLoadFailed?()
                    }
                }
            }
    }
}

private struct ArtworkCornerClipModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if cornerRadius > 0 {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content
                .clipShape(shape)
                .contentShape(shape)
        } else {
            content.clipped()
        }
    }
}

// MARK: - Editorial Multi-Candidate Artwork View (Strictly Bounded)

public struct EditorialArtworkView: View {
    public let id: String
    public let candidates: [String]
    public let variant: Int
    public let targetPixelSize: Int
    public let onlineAllowed: Bool
    public let allowSyncDiskLookup: Bool
    public let onExhausted: (() -> Void)?

    @State private var image: UIImage?
    @State private var loadedKey: String = ""

    private var currentKey: String {
        "\(id)|\(targetPixelSize)|\(candidates.joined(separator: ","))"
    }

    public init(
        id: String,
        candidates: [String],
        variant: Int = 0,
        targetPixelSize: Int = 640,
        onlineAllowed: Bool = true,
        allowSyncDiskLookup: Bool = false,
        onExhausted: (() -> Void)? = nil
    ) {
        self.id = id
        self.candidates = candidates
        self.variant = variant
        self.targetPixelSize = targetPixelSize
        self.onlineAllowed = onlineAllowed
        self.allowSyncDiskLookup = allowSyncDiskLookup
        self.onExhausted = onExhausted
        let initialKey = "\(id)|\(targetPixelSize)|\(candidates.joined(separator: ","))"
        // Pure O(1) NSCache lookup on Main Thread (zero synchronous CGImageSource disk decode!).
        let memHit = candidates.lazy.compactMap { uri -> UIImage? in
            PrismArtworkLoader.shared.cachedImageInMemory(uri: uri, targetPixelSize: targetPixelSize, revision: 0, allowSmallerFallback: true)
        }.first
        _image = State(initialValue: memHit)
        _loadedKey = State(initialValue: memHit != nil ? initialKey : "")
    }

    public var body: some View {
        let key = currentKey
        let px = targetPixelSize
        let displayedImage = (loadedKey == key ? image : nil) ?? candidates.lazy.compactMap { uri -> UIImage? in
            PrismArtworkLoader.shared.cachedImageInMemory(uri: uri, targetPixelSize: px, revision: 0, allowSmallerFallback: true)
        }.first

        Color.clear
            .overlay {
                if let displayedImage {
                    Image(uiImage: displayedImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    AbstractCoverView(variant: variant)
                }
            }
            .clipped()
            .task(id: "\(key)|\(onlineAllowed)") {
                guard !candidates.isEmpty else {
                    image = nil
                    loadedKey = key
                    onExhausted?()
                    return
                }
                if let memHit = candidates.lazy.compactMap({
                    PrismArtworkLoader.shared.cachedImageInMemory(uri: $0, targetPixelSize: px, revision: 0, allowSmallerFallback: true)
                }).first {
                    if !Task.isCancelled {
                        image = memHit
                        loadedKey = key
                    }
                    return
                }

                // 1. Try local file:// cached covers first (instant local disk decode).
                let localUrls = candidates.filter { !$0.lowercased().hasPrefix("http") }
                for localUrl in localUrls {
                    if Task.isCancelled { return }
                    if let loaded = await PrismArtworkLoader.shared.loadImage(
                        uri: localUrl,
                        targetPixelSize: px,
                        revision: 0,
                        onlineAllowed: false
                    ) {
                        if !Task.isCancelled {
                            image = loaded
                            loadedKey = key
                        }
                        return
                    }
                }

                // 2. Race top 3 remote candidates concurrently with a tight 2.2s timeout (never 6x4s serial stall!).
                if onlineAllowed {
                    let remoteTop = Array(candidates.filter { $0.lowercased().hasPrefix("http") }.prefix(3))
                    if !remoteTop.isEmpty {
                        let winner: UIImage? = await withTaskGroup(of: UIImage?.self) { group in
                            for remoteUrl in remoteTop {
                                group.addTask {
                                    await PrismArtworkLoader.shared.loadImage(
                                        uri: remoteUrl,
                                        targetPixelSize: px,
                                        revision: 0,
                                        onlineAllowed: true,
                                        timeoutSeconds: 2.2
                                    )
                                }
                            }
                            for await result in group {
                                if let loaded = result {
                                    group.cancelAll()
                                    return loaded
                                }
                            }
                            return nil
                        }
                        if let winner {
                            if !Task.isCancelled {
                                image = winner
                                loadedKey = key
                            }
                            return
                        }
                    }
                }

                if !Task.isCancelled {
                    onExhausted?()
                }
            }
    }
}

// MARK: - Full Play High-Res Artwork (Strictly Bounded + Non-Blocking Press Scale)

public struct FullPlayArtworkView: View {
    public let image: UIImage?
    public let seed: String
    public let cornerRadius: CGFloat

    public init(image: UIImage?, seed: String, cornerRadius: CGFloat = 18) {
        self.image = image
        self.seed = seed
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .background {
                // Fast CoreAnimation analytic rounded-rect shadow path (avoids offscreen 1024px alpha blur!)
                // matching FullPlayHeroCoverMetrics' fixed shadow so settle handoff is 100% pixel-seamless.
                shape
                    .fill(Color(prismHex: 0x10131C))
                    .shadow(
                        color: Color.black.opacity(FullPlayHeroCoverMetrics.fixedShadowColorOpacity),
                        radius: FullPlayHeroCoverMetrics.fixedShadowRadius,
                        x: 0,
                        y: FullPlayHeroCoverMetrics.fixedShadowY
                    )
            }
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .clipShape(shape)
                } else {
                    AbstractCoverView(variant: Int(prismStableHash(seed) % 3))
                        .clipShape(shape)
                }
            }
    }
}
