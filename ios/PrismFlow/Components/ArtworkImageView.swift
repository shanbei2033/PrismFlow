import Combine
import CoreGraphics
import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Artwork Cache & Loader (mtime/revision aware, High-Res Full Play Target)

public final class PrismArtworkLoader: @unchecked Sendable {
    public static let shared = PrismArtworkLoader()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let meshCache = NSCache<NSString, FlowMeshBox>()
    private let session: URLSession

    private final class FlowMeshBox: NSObject {
        let mesh: PrismFlowMesh
        init(_ mesh: PrismFlowMesh) { self.mesh = mesh }
    }

    private init() {
        memoryCache.countLimit = 240
        memoryCache.totalCostLimit = 64 * 1024 * 1024 // 64 MB
        meshCache.countLimit = 96

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 18
        config.urlCache = URLCache(
            memoryCapacity: 24 * 1024 * 1024,
            diskCapacity: 96 * 1024 * 1024
        )
        self.session = URLSession(configuration: config)
    }

    public func clearMemoryCache() {
        memoryCache.removeAllObjects()
        meshCache.removeAllObjects()
    }

    /// Synchronous Frame-0 lookup: returns NSCache hit immediately, or synchronously
    /// downsamples a local `file://` image (e.g. cached artist portrait / cover) into NSCache
    /// so cold-start views render with zero placeholder flash.
    public func cachedImageSync(
        uri: String?,
        targetPixelSize: Int = 256,
        revision: Int = 0
    ) -> UIImage? {
        guard let raw = uri?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let stamp = Self.fileStamp(for: raw)
        let cacheKey = "\(raw)|\(targetPixelSize)|\(revision)|\(stamp)" as NSString
        if let cached = memoryCache.object(forKey: cacheKey) {
            return cached
        }
        let lower = raw.lowercased()
        guard !lower.hasPrefix("http://") && !lower.hasPrefix("https://") else {
            return nil
        }
        let fileURL = raw.hasPrefix("file://") ? URL(string: raw) : URL(fileURLWithPath: raw)
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path),
              let decoded = Self.downsampleLocalFile(at: fileURL, maxPixelSize: targetPixelSize) else {
            return nil
        }
        let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
        memoryCache.setObject(decoded, forKey: cacheKey, cost: max(cost, 1))
        return decoded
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

        let stamp = Self.fileStamp(for: raw)
        let cacheKey = "\(raw)|\(targetPixelSize)|\(revision)|\(stamp)" as NSString
        if let cached = memoryCache.object(forKey: cacheKey) {
            return cached
        }

        let decoded: UIImage?
        if raw.lowercased().hasPrefix("http://") || raw.lowercased().hasPrefix("https://") {
            guard onlineAllowed, let url = URL(string: raw) else { return nil }
            decoded = await fetchRemoteImage(url: url, maxPixelSize: targetPixelSize)
        } else {
            let fileURL = raw.hasPrefix("file://") ? URL(string: raw) : URL(fileURLWithPath: raw)
            guard let fileURL else { return nil }
            decoded = await Task.detached(priority: .userInitiated) {
                Self.downsampleLocalFile(at: fileURL, maxPixelSize: targetPixelSize)
            }.value
        }

        if let decoded {
            let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
            memoryCache.setObject(decoded, forKey: cacheKey, cost: max(cost, 1))
        }
        return decoded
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
        request.timeoutInterval = 10
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { return nil }
            return await Task.detached(priority: .userInitiated) {
                Self.downsampleData(data, maxPixelSize: maxPixelSize)
            }.value
        } catch {
            return nil
        }
    }

    private static func fileStamp(for uri: String) -> String {
        guard !uri.lowercased().hasPrefix("http") else { return "remote" }
        let path = uri.hasPrefix("file://") ? (URL(string: uri)?.path ?? uri) : uri
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return "missing"
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return "\(Int64(mtime * 1000)):\(size)"
    }

    private static func downsampleLocalFile(at url: URL, maxPixelSize: Int) -> UIImage? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return UIImage(contentsOfFile: url.path)
        }
        return downsampleImageSource(source, maxPixelSize: maxPixelSize)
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

// MARK: - Editorial Multi-Origin Candidate Ordering (1:1 Parity with PrismEditorialArtwork.kt)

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

// MARK: - ArtworkImageView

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
        _image = State(
            initialValue: PrismArtworkLoader.shared.cachedImageSync(
                uri: uri,
                targetPixelSize: targetPixelSize,
                revision: revision
            )
        )
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let displayedImage = image ?? PrismArtworkLoader.shared.cachedImageSync(
            uri: uri,
            targetPixelSize: targetPixelSize,
            revision: revision
        )
        ZStack {
            if displayedImage == nil {
                if useGeneratedPlaceholder {
                    PrismGeneratedCoverView(identity: variantSeed, subdued: subduedPlaceholder)
                } else {
                    AbstractCoverView(variant: Int(prismStableHash(variantSeed) % 3))
                }
            }
            if let displayedImage {
                Image(uiImage: displayedImage)
                    .resizable()
                    .scaledToFill()
            }
        }
        .clipShape(shape)
        .task(id: "\(uri ?? "")|\(revision)|\(targetPixelSize)|\(onlineAllowed)") {
            guard let uri, !uri.isEmpty else {
                image = nil
                onLoadFailed?()
                return
            }
            if let syncHit = PrismArtworkLoader.shared.cachedImageSync(
                uri: uri,
                targetPixelSize: targetPixelSize,
                revision: revision
            ) {
                image = syncHit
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

// MARK: - Editorial Multi-Candidate Artwork View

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
        let firstSync = candidates.lazy.compactMap {
            PrismArtworkLoader.shared.cachedImageSync(uri: $0, targetPixelSize: 640, revision: 0)
        }.first
        _image = State(initialValue: firstSync)
    }

    public var body: some View {
        ZStack {
            if image == nil {
                AbstractCoverView(variant: variant)
            }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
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

// MARK: - Full Play High-Res Artwork + Reactive 3D Tilt

public struct FullPlayArtworkView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let image: UIImage?
    public let seed: String
    public let cornerRadius: CGFloat

    @State private var isPressed = false
    @State private var touchPoint: CGPoint = .zero

    public init(image: UIImage?, seed: String, cornerRadius: CGFloat = 18) {
        self.image = image
        self.seed = seed
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let tiltX: Double = (isPressed && !reduceMotion) ? Double(-touchPoint.y * 6.0) : 0
            let tiltY: Double = (isPressed && !reduceMotion) ? Double(touchPoint.x * 6.0) : 0
            let scale: CGFloat = (isPressed && !reduceMotion) ? 1.025 : 1.0

            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                } else {
                    AbstractCoverView(variant: Int(prismStableHash(seed) % 3))
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(color: Color.black.opacity(0.38), radius: 24, x: 0, y: 12)
            .scaleEffect(scale)
            .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.72), value: isPressed)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.78), value: touchPoint)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard size.width > 0, size.height > 0 else { return }
                        let dist = hypot(value.translation.width, value.translation.height)
                        if dist > 14 {
                            if isPressed {
                                isPressed = false
                                touchPoint = .zero
                            }
                            return
                        }
                        isPressed = true
                        let nx = min(max(value.location.x / size.width * 2 - 1, -1), 1)
                        let ny = min(max(value.location.y / size.height * 2 - 1, -1), 1)
                        touchPoint = CGPoint(x: nx, y: ny)
                    }
                    .onEnded { _ in
                        isPressed = false
                        touchPoint = .zero
                    }
            )
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
