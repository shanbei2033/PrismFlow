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
    static let mzstaticSize = try! NSRegularExpression(pattern: #"/(\d{2,4})x(\d{2,4})bb(?:-\d+)?\.(?:jpg|jpeg|png|webp)$"#, options: .caseInsensitive)
    static let dzcdnSize = try! NSRegularExpression(pattern: #"/(\d{2,4})x(\d{2,4})-(\d+-\d+-\d+-\d+)\.(?:jpg|jpeg|png)$"#, options: .caseInsensitive)
    static let kugouSize = try! NSRegularExpression(pattern: #"/(stdmusic|uploadpic)/(?:\{size\}|%7bsize%7d|\d{2,4})/"#, options: .caseInsensitive)
    static let kuwoSize = try! NSRegularExpression(pattern: #"/star/albumcover/(?:70|100|120|150|240|300|500)/"#, options: .caseInsensitive)
    static let audiusSize = try! NSRegularExpression(pattern: #"/(150x150|480x480)\.(?:jpg|jpeg|png)$"#, options: .caseInsensitive)
    static let caaSize = try! NSRegularExpression(pattern: #"-(?:250|500)\.(?:jpg|jpeg|png)$"#, options: .caseInsensitive)
}

/// Rewrites remote artwork URLs to compact CDN thumbnails for lists/grids (<=360px -> ~300px)
/// or high-res hero/FullPlay (>360px -> 800px–1200px) across all major music CDNs.
/// Preserves signed/authenticated query URLs verbatim and never downgrades an already-higher-res URL.
public func sizedArtworkURL(_ urlString: String, targetPixels: Int) -> String {
    guard !urlString.isEmpty else { return urlString }
    let isThumb = targetPixels <= 360

    // Pre-substitute literal `{size}` / `%7Bsize%7D` for Kugou URLs BEFORE `URLComponents(string:)`,
    // because Apple Foundation rejects unescaped `{` / `}` in URLComponents!
    var workingURL = urlString
    if workingURL.lowercased().contains("kugou.com") {
        let kugouTarget = isThumb ? "240" : "480"
        workingURL = workingURL
            .replacingOccurrences(of: "{size}", with: kugouTarget, options: .caseInsensitive)
            .replacingOccurrences(of: "%7bsize%7d", with: kugouTarget, options: .caseInsensitive)
    }

    guard let components = URLComponents(string: workingURL),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let host = components.host?.lowercased() else {
        return workingURL
    }

    // 1. NetEase music.126.net -> ?param=300y300 or ?param=1000y1000 (NEVER touch signed/auth query URLs!)
    if host == "music.126.net" || host.hasSuffix(".music.126.net") {
        let existingItems = components.queryItems ?? []
        let allowedQueryNames: Set<String> = ["param", "quality"]
        let hasSigningOrExtraParams = existingItems.contains { !allowedQueryNames.contains($0.name.lowercased()) }
        if hasSigningOrExtraParams {
            return urlString
        }
        let targetSize = isThumb ? 300 : 1000
        var mutable = components
        mutable.scheme = "https"
        var items = existingItems.filter { $0.name.lowercased() != "param" }
        items.append(URLQueryItem(name: "param", value: "\(targetSize)y\(targetSize)"))
        mutable.queryItems = items
        return mutable.url?.absoluteString ?? urlString
    }

    // 2. QQ Music y.gtimg.cn -> T002R300x300M000 / T002R800x800M000 (or T001R for artist portraits)
    if host == "y.gtimg.cn" || host.hasSuffix(".y.gtimg.cn") {
        let targetSize = isThumb ? 300 : 800
        var mutable = components
        mutable.scheme = "https"
        var path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if ArtworkSizingPatterns.qqT002.firstMatch(in: path, range: fullRange) != nil {
            path = ArtworkSizingPatterns.qqT002.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "T002R\(targetSize)x\(targetSize)M000"
            )
            mutable.percentEncodedPath = path
            return mutable.url?.absoluteString ?? urlString
        }
        if ArtworkSizingPatterns.qqT001.firstMatch(in: path, range: fullRange) != nil {
            path = ArtworkSizingPatterns.qqT001.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "T001R\(targetSize)x\(targetSize)M000"
            )
            mutable.percentEncodedPath = path
            return mutable.url?.absoluteString ?? urlString
        }
        return mutable.url?.absoluteString ?? urlString
    }

    // 3. Apple mzstatic.com -> /300x300bb.jpg or /1200x1200bb.jpg (never downgrades >=1200px originals)
    if host == "mzstatic.com" || host.hasSuffix(".mzstatic.com") {
        let targetSize = isThumb ? 300 : 1200
        var mutable = components
        mutable.scheme = "https"
        let path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if let match = ArtworkSizingPatterns.mzstaticSize.firstMatch(in: path, range: fullRange),
           match.numberOfRanges >= 3,
           let wRange = Range(match.range(at: 1), in: path),
           let hRange = Range(match.range(at: 2), in: path) {
            let curW = Int(path[wRange]) ?? 0
            let curH = Int(path[hRange]) ?? 0
            if !isThumb && max(curW, curH) >= targetSize {
                return mutable.url?.absoluteString ?? urlString
            }
            mutable.percentEncodedPath = ArtworkSizingPatterns.mzstaticSize.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "/\(targetSize)x\(targetSize)bb.jpg"
            )
            return mutable.url?.absoluteString ?? urlString
        }
        return mutable.url?.absoluteString ?? urlString
    }

    // 4. Deezer dzcdn.net / api.deezer.com
    if host == "dzcdn.net" || host.hasSuffix(".dzcdn.net") {
        let targetSize = isThumb ? 250 : 1000
        var mutable = components
        mutable.scheme = "https"
        let path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if let match = ArtworkSizingPatterns.dzcdnSize.firstMatch(in: path, range: fullRange),
           match.numberOfRanges >= 4,
           let wRange = Range(match.range(at: 1), in: path),
           let hRange = Range(match.range(at: 2), in: path) {
            let curMax = max(Int(path[wRange]) ?? 0, Int(path[hRange]) ?? 0)
            if !isThumb && curMax >= targetSize {
                return mutable.url?.absoluteString ?? urlString
            }
            mutable.percentEncodedPath = ArtworkSizingPatterns.dzcdnSize.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "/\(targetSize)x\(targetSize)-$3.jpg"
            )
            return mutable.url?.absoluteString ?? urlString
        }
        return mutable.url?.absoluteString ?? urlString
    }
    if host == "api.deezer.com" && components.path.lowercased().hasSuffix("/image") {
        var mutable = components
        mutable.scheme = "https"
        var items = (mutable.queryItems ?? []).filter { $0.name.lowercased() != "size" }
        items.append(URLQueryItem(name: "size", value: isThumb ? "medium" : "xl"))
        mutable.queryItems = items
        return mutable.url?.absoluteString ?? urlString
    }

    // 5. Kugou imge.kugou.com / singerimg.kugou.com -> 240 (thumb) or 480 (HD, universally valid HTTP 200 on Kugou CDN)
    if host == "kugou.com" || host.hasSuffix(".kugou.com") {
        let targetSize = isThumb ? 240 : 480
        var mutable = components
        mutable.scheme = "https"
        let path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if ArtworkSizingPatterns.kugouSize.firstMatch(in: path, range: fullRange) != nil {
            mutable.percentEncodedPath = ArtworkSizingPatterns.kugouSize.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "/$1/\(targetSize)/"
            )
            return mutable.url?.absoluteString ?? workingURL
        }
        return mutable.url?.absoluteString ?? workingURL
    }

    // 6. Kuwo img*.kuwo.cn -> /star/albumcover/300/ or /star/albumcover/500/
    if host == "kuwo.cn" || host.hasSuffix(".kuwo.cn") {
        let targetSize = isThumb ? 300 : 500
        var mutable = components
        mutable.scheme = "https"
        let path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if ArtworkSizingPatterns.kuwoSize.firstMatch(in: path, range: fullRange) != nil {
            mutable.percentEncodedPath = ArtworkSizingPatterns.kuwoSize.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "/star/albumcover/\(targetSize)/"
            )
            return mutable.url?.absoluteString ?? urlString
        }
        return mutable.url?.absoluteString ?? urlString
    }

    // 7. GDStudio types=pic -> size=300 or size=500
    if host == "music-api.gdstudio.xyz" {
        let items = components.queryItems ?? []
        if items.contains(where: { $0.name.lowercased() == "types" && $0.value?.lowercased() == "pic" }) {
            var mutable = components
            mutable.scheme = "https"
            var nextItems = items.filter { $0.name.lowercased() != "size" }
            nextItems.append(URLQueryItem(name: "size", value: isThumb ? "300" : "500"))
            mutable.queryItems = nextItems
            return mutable.url?.absoluteString ?? urlString
        }
        return urlString
    }

    // 8. MusicBrainz Cover Art Archive -> -500.jpg or -1200.jpg
    if host == "coverartarchive.org" || host.hasSuffix(".coverartarchive.org") {
        let targetSize = isThumb ? 500 : 1200
        var mutable = components
        mutable.scheme = "https"
        let path = mutable.percentEncodedPath
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if ArtworkSizingPatterns.caaSize.firstMatch(in: path, range: fullRange) != nil {
            mutable.percentEncodedPath = ArtworkSizingPatterns.caaSize.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: "-\(targetSize).jpg"
            )
            return mutable.url?.absoluteString ?? urlString
        }
        return mutable.url?.absoluteString ?? urlString
    }

    // 9. Audius / IPFS content-node covers ending in /150x150.jpg or /480x480.jpg -> /480x480.jpg or /1000x1000.jpg
    let path = components.percentEncodedPath
    let lowerPath = path.lowercased()
    if host.contains("audius") || lowerPath.contains("/ipfs/") || lowerPath.contains("/content/") {
        let fullRange = NSRange(path.startIndex..<path.endIndex, in: path)
        if ArtworkSizingPatterns.audiusSize.firstMatch(in: path, range: fullRange) != nil {
            var mutable = components
            mutable.scheme = "https"
            let target = isThumb ? "/480x480.jpg" : "/1000x1000.jpg"
            mutable.percentEncodedPath = ArtworkSizingPatterns.audiusSize.stringByReplacingMatches(
                in: path, range: fullRange, withTemplate: target
            )
            return mutable.url?.absoluteString ?? workingURL
        }
    }

    return workingURL
}

private let knownPlaceholderNetEaseArtworkIds: Set<String> = [
    "109951165647004069",
    "109951165812420806",
    "3250156395654666",
    "18777459580949494",
    "19115009651789984",
    "109951163240682406",
    "18686200114669622",
    "5639395138885805"
]

/// Returns `true` strictly for Mainland-China-fast (or Akamai-China-edge) HTTPS artwork CDNs,
/// rejecting slow/geo-blocked overseas hosts like `api.deezer.com`, `dzcdn.net`, `coverartarchive.org`, and `audius.co`.
public func isChinaFastArtworkHost(_ urlString: String) -> Bool {
    guard let components = URLComponents(string: urlString),
          components.scheme?.lowercased() == "https",
          let host = components.host?.lowercased(),
          !host.isEmpty else {
        return false
    }
    let fastDomains = [
        "mzstatic.com",
        "music.126.net",
        "y.gtimg.cn",
        "y.qq.com",
        "kuwo.cn",
        "kugou.com",
        "migu.cn"
    ]
    return fastDomains.contains { host == $0 || host.hasSuffix(".\($0)") }
}

/// Validates that `urlString` points to a real, non-placeholder, Mainland-China-fast HTTPS cover URL
/// and returns its HD-upgraded URL (`1200px` Apple, `1000px` NetEase, `800px` QQ).
public func usableHighResChinaCoverURL(_ urlString: String?) -> String? {
    guard let normalized = normalizeOnlineMediaURL(urlString),
          isChinaFastArtworkHost(normalized) else {
        return nil
    }
    let lower = normalized.lowercased()
    if lower.contains("_0.jpg") || lower.contains("t002r300x300m000.jpg") || lower.contains("t002r500x500m000.jpg") || lower.contains("t002r800x800m000.jpg") {
        return nil
    }
    if lower.contains("music.126.net") {
        for placeholderId in knownPlaceholderNetEaseArtworkIds where lower.contains(placeholderId) {
            return nil
        }
    }
    return sizedArtworkURL(normalized, targetPixels: 1200)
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
    private var remoteCoverMaxEdge: [String: Int] = [:]
    private var remoteCoverUpgradeAttempted: Set<String> = []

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
        guard data.count >= minImageBytes && data.count <= maxImageBytes,
              let dims = imagePixelDimensions(data: data) else {
            return false
        }
        return dims.width >= 16 && dims.height >= 16
    }

    /// Header-only pixel dimensions via ImageIO (reads SOF metadata only, zero pixel decode).
    public static func imagePixelDimensions(data: Data) -> (width: Int, height: Int)? {
        guard data.count >= minImageBytes else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (w, h)
    }

    /// Header-only pixel dimensions for a cached file URL (zero pixel decode).
    public static func imagePixelDimensions(fileURL: URL) -> (width: Int, height: Int)? {
        guard fileURL.isFileURL else { return nil }
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        return (w, h)
    }

    /// Header-only pixel edge inspection via ImageIO (reads SOF metadata only, zero pixel decode).
    public static func imageMaxPixelEdge(data: Data) -> Int {
        guard let dims = imagePixelDimensions(data: data) else { return 0 }
        return max(dims.width, dims.height)
    }

    /// Header-only pixel edge inspection for a cached file URL (zero pixel decode).
    public static func imageMaxPixelEdge(fileURL: URL) -> Int {
        guard let dims = imagePixelDimensions(fileURL: fileURL) else { return 0 }
        return max(dims.width, dims.height)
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
        remoteCoverMaxEdge = remoteCoverMaxEdge.filter { map[$0.key] != nil }
        remoteCoverUpgradeAttempted = remoteCoverUpgradeAttempted.filter { map[$0] != nil }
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

    /// Returns the cached max pixel edge for `diskURL` (lazily inspected via header-only ImageIO on first call).
    /// Call off `@MainActor` when `diskURL` has not been inspected in this session yet.
    public func remoteCoverMaxPixelEdge(at diskURL: URL, for urlString: String) -> Int {
        let key = Self.remoteCoverKey(urlString)
        guard !key.isEmpty else { return 0 }
        let hash = sha256Hex(key)
        lock.lock()
        if let cached = remoteCoverMaxEdge[hash] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let measured = Self.imageMaxPixelEdge(fileURL: diskURL)
        if measured > 0 {
            lock.lock()
            remoteCoverMaxEdge[hash] = max(remoteCoverMaxEdge[hash] ?? 0, measured)
            lock.unlock()
        }
        return measured
    }

    /// Returns `true` when an HD caller (`targetPixelSize >= 600`, e.g. FullPlay) hit a low-res row thumbnail
    /// (`maxEdge < 600`) on disk and has not yet confirmed that upstream caps below 600px in this session.
    public func needsRemoteCoverHDUpgrade(for urlString: String, diskURL: URL, targetPixelSize: Int) -> Bool {
        guard targetPixelSize >= 600 else { return false }
        let key = Self.remoteCoverKey(urlString)
        guard !key.isEmpty else { return false }
        let hash = sha256Hex(key)
        let alreadyAttempted: Bool = lock.withLock { remoteCoverUpgradeAttempted.contains(hash) }
        if alreadyAttempted { return false }
        let edge = remoteCoverMaxPixelEdge(at: diskURL, for: urlString)
        return edge > 0 && edge < 600
    }

    /// Marks `urlString` as having completed a valid online HD probe whose upstream max resolution is < 600px,
    /// preventing repeated HD re-downloads for genuinely small original covers during this session.
    public func markRemoteCoverUpgradeAttempted(for urlString: String) {
        let key = Self.remoteCoverKey(urlString)
        guard !key.isEmpty else { return }
        let hash = sha256Hex(key)
        lock.lock()
        remoteCoverUpgradeAttempted.insert(hash)
        lock.unlock()
    }

    public func isRemoteCoverUpgradeAttempted(for urlString: String) -> Bool {
        let key = Self.remoteCoverKey(urlString)
        guard !key.isEmpty else { return false }
        let hash = sha256Hex(key)
        lock.lock()
        defer { lock.unlock() }
        return remoteCoverUpgradeAttempted.contains(hash)
    }

    /// Persists downloaded remote cover bytes into `Application Support/PrismFlow/RemoteCovers/<sha256>.jpg`
    /// and updates the O(1) in-memory index so subsequent cold restarts hit disk instantaneously.
    /// Strictly anti-downgrade: never overwrites an existing higher-resolution HD file with a smaller thumbnail!
    @discardableResult
    public func storeRemoteCover(_ data: Data, for urlString: String) -> URL? {
        let key = Self.remoteCoverKey(urlString)
        guard !key.isEmpty else { return nil }
        guard let normalized = Self.normalizeJPEG(from: data, maxEdge: 1200, maxPixels: 24_000_000, quality: 0.90) else {
            return nil
        }
        let incomingEdge = Self.imageMaxPixelEdge(data: normalized)
        guard incomingEdge >= 16 else { return nil }

        let hash = sha256Hex(key)
        let file = remoteCoversDirectory.appendingPathComponent("\(hash).jpg")
        lock.lock()
        defer { lock.unlock() }

        // Atomic anti-downgrade guard inside lock: inspect existing disk resolution (including cold-start files
        // not yet in remoteCoverIndex) before overwriting so concurrent downloads never leave a blurry thumbnail on disk.
        let existingFile = remoteCoverIndex[hash] ?? file
        if FileManager.default.fileExists(atPath: existingFile.path) {
            let existingEdge = remoteCoverMaxEdge[hash] ?? Self.imageMaxPixelEdge(fileURL: existingFile)
            if existingEdge > 0 {
                remoteCoverIndex[hash] = existingFile
                remoteCoverMaxEdge[hash] = existingEdge
                if existingEdge >= incomingEdge {
                    return existingFile
                }
            }
        }

        do {
            try FileManager.default.createDirectory(at: remoteCoversDirectory, withIntermediateDirectories: true)
            try normalized.write(to: file, options: .atomic)
        } catch {
            return nil
        }
        remoteCoverIndex[hash] = file
        remoteCoverMaxEdge[hash] = incomingEdge
        if incomingEdge >= 600 {
            remoteCoverUpgradeAttempted.remove(hash)
        }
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
                let droppedHash = droppedURL.deletingPathExtension().lastPathComponent.lowercased()
                remoteCoverIndex.removeValue(forKey: droppedHash)
                remoteCoverMaxEdge.removeValue(forKey: droppedHash)
                remoteCoverUpgradeAttempted.remove(droppedHash)
            }
        }
        return file
    }

    public func clearRemoteCoversCache() {
        lock.lock()
        defer { lock.unlock() }
        remoteCoverIndex.removeAll()
        remoteCoverMaxEdge.removeAll()
        remoteCoverUpgradeAttempted.removeAll()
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
