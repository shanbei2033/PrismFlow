import Combine
import CoreGraphics
import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Artwork Cache & Loader (Zero Main-Thread Disk I/O, 120Hz ProMotion Ready)

public final class PrismArtworkLoader: @unchecked Sendable {
    public static let shared = PrismArtworkLoader()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let meshCache = NSCache<NSString, FlowMeshBox>()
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
        meshCache.removeAllObjects()
    }

    /// Pure O(1) in-memory NSCache lookup (0.01ms, ZERO disk I/O on Main Thread!).
    public func cachedImageInMemory(
        uri: String?,
        targetPixelSize: Int = 256,
        revision: Int = 0
    ) -> UIImage? {
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let key = Self.memoryKey(raw: raw, targetPixelSize: targetPixelSize, revision: revision)
        return memoryCache.object(forKey: key)
    }

    /// Background utility warmer for local file:// portraits/covers so Artists renders with zero flash AND zero main-thread I/O.
    public func preloadLocalFilesIntoMemory(
        uris: [String],
        targetPixelSize: Int = 280,
        revision: Int = 0
    ) {
        let unique = Array(Set(uris.filter { !$0.isEmpty && !$0.lowercased().hasPrefix("http") }))
        guard !unique.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            for raw in unique {
                let key = Self.memoryKey(raw: raw, targetPixelSize: targetPixelSize, revision: revision)
                if self.memoryCache.object(forKey: key) != nil { continue }
                guard let fileURL = Self.resolveLocalFileURL(raw),
                      let decoded = self.downsampleLocalFile(at: fileURL, maxPixelSize: Self.bucketedPixelSize(targetPixelSize)) else {
                    continue
                }
                let prepared = await decoded.byPreparingForDisplay() ?? decoded
                let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
                self.memoryCache.setObject(prepared, forKey: key, cost: max(cost, 1))
            }
        }
    }

    public func loadImage(
        uri: String?,
        targetPixelSize: Int = 256,
        revision: Int = 0,
        onlineAllowed: Bool = true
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
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") {
            let sized = sizedArtworkURL(raw, targetPixels: bucket)
            guard onlineAllowed, let url = URL(string: sized) ?? URL(string: raw) else { return nil }
            decoded = await fetchRemoteImage(url: url, maxPixelSize: bucket)
        } else {
            guard let fileURL = Self.resolveLocalFileURL(raw) else { return nil }
            decoded = await Task.detached(priority: .userInitiated) { [self] in
                self.downsampleLocalFile(at: fileURL, maxPixelSize: bucket)
            }.value
        }

        guard let decoded else { return nil }
        let prepared = await decoded.byPreparingForDisplay() ?? decoded
        let cost = Int(prepared.size.width * prepared.size.height * prepared.scale * prepared.scale * 4)
        memoryCache.setObject(prepared, forKey: cacheKey, cost: max(cost, 1))
        return prepared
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

    private func fetchRemoteImage(url: URL, maxPixelSize: Int) async -> UIImage? {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 4.0
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard !data.isEmpty, data.count <= 12 * 1024 * 1024 else { return nil }
            return await Task.detached(priority: .userInitiated) {
                Self.downsampleData(data, maxPixelSize: maxPixelSize)
            }.value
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

// MARK: - Editorial Multi-Origin Candidate Ordering

public func prismVariedArtworkCandidates(primary: String?, candidates: [String], limit: Int = 6) -> [String] {
    let cap = min(max(limit, 0), 8)
    guard cap > 0 else { return [] }
    var orderedInput: [String] = []
    if let primary { orderedInput.append(primary) }
    orderedInput.append(contentsOf: candidates)

    var seen = Set<String>()
    var grouped: [String: [String]] = [:]
    var providerOrder: [String] = []

    for raw in orderedInput.prefix(96) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              let host = url.host?.lowercased(), !host.isEmpty else { continue }
        let provider: String
        if host == "deezer.com" || host.hasSuffix(".deezer.com") || host == "dzcdn.net" || host.hasSuffix(".dzcdn.net") {
            provider = "deezer"
        } else if host == "audius.co" || host.hasSuffix(".audius.co") {
            provider = "audius"
        } else if host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") {
            provider = "itunes"
        } else {
            provider = host
        }
        if grouped[provider] == nil { providerOrder.append(provider) }
        grouped[provider, default: []].append(trimmed)
    }

    var result: [String] = []
    result.reserveCapacity(cap)
    for i in 0..<cap {
        for provider in providerOrder {
            if let urls = grouped[provider], i < urls.count {
                result.append(urls[i])
                if result.count == cap { return result }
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
        _image = State(
            initialValue: PrismArtworkLoader.shared.cachedImageInMemory(
                uri: uri,
                targetPixelSize: targetPixelSize,
                revision: revision
            )
        )
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let displayedImage = image ?? PrismArtworkLoader.shared.cachedImageInMemory(
            uri: uri,
            targetPixelSize: targetPixelSize,
            revision: revision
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
            .clipped()
            .clipShape(shape)
            .contentShape(shape)
            .task(id: "\(uri ?? "")|\(revision)|\(targetPixelSize)|\(onlineAllowed)") {
                guard let uri, !uri.isEmpty else {
                    image = nil
                    onLoadFailed?()
                    return
                }
                if let memHit = PrismArtworkLoader.shared.cachedImageInMemory(
                    uri: uri,
                    targetPixelSize: targetPixelSize,
                    revision: revision
                ) {
                    image = memHit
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
                    if loaded == nil {
                        onLoadFailed?()
                    }
                }
            }
    }
}

// MARK: - Editorial Multi-Candidate Artwork View (Strictly Bounded)

public struct EditorialArtworkView: View {
    public let id: String
    public let candidates: [String]
    public let variant: Int
    public let onlineAllowed: Bool
    public let onExhausted: (() -> Void)?

    @State private var image: UIImage?

    public init(
        id: String,
        candidates: [String],
        variant: Int = 0,
        onlineAllowed: Bool = true,
        onExhausted: (() -> Void)? = nil
    ) {
        self.id = id
        self.candidates = candidates
        self.variant = variant
        self.onlineAllowed = onlineAllowed
        self.onExhausted = onExhausted
        let memHit = candidates.lazy.compactMap {
            PrismArtworkLoader.shared.cachedImageInMemory(uri: $0, targetPixelSize: 640, revision: 0)
        }.first
        _image = State(initialValue: memHit)
    }

    public var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    AbstractCoverView(variant: variant)
                }
            }
            .clipped()
            .task(id: "\(id)|\(candidates.joined(separator: ","))|\(onlineAllowed)") {
                guard !candidates.isEmpty else {
                    image = nil
                    onExhausted?()
                    return
                }
                for url in candidates {
                    if Task.isCancelled { return }
                    let isLocal = !url.lowercased().hasPrefix("http")
                    if !isLocal && !onlineAllowed { continue }
                    if let loaded = await PrismArtworkLoader.shared.loadImage(
                        uri: url,
                        targetPixelSize: 640,
                        revision: 0,
                        onlineAllowed: onlineAllowed
                    ) {
                        if !Task.isCancelled { image = loaded }
                        return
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
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    AbstractCoverView(variant: Int(prismStableHash(seed) % 3))
                }
            }
            .clipped()
            .clipShape(shape)
            .shadow(color: Color.black.opacity(0.40), radius: 26, x: 0, y: 14)
    }
}
