import CoreGraphics
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Palette Extraction (1:1 Port of PrismPalette.kt)

public struct PrismSwatch: Equatable, Sendable {
    public let hue: Float
    public let saturation: Float
    public let lightness: Float

    public init(hue: Float, saturation: Float, lightness: Float) {
        self.hue = hue
        self.saturation = saturation
        self.lightness = lightness
    }

    public var color: Color {
        let (r, g, b) = PrismSwatch.hslToRgb(h: hue, s: saturation, l: lightness)
        return Color(.sRGB, red: Double(r), green: Double(g), blue: Double(b), opacity: 1.0)
    }

    public var argb: UInt32 {
        let (r, g, b) = PrismSwatch.hslToRgb(h: hue, s: saturation, l: lightness)
        let ri = UInt32(min(max(Int((r * 255).rounded()), 0), 255))
        let gi = UInt32(min(max(Int((g * 255).rounded()), 0), 255))
        let bi = UInt32(min(max(Int((b * 255).rounded()), 0), 255))
        return 0xFF00_0000 | (ri << 16) | (gi << 8) | bi
    }

    private static func hslToRgb(h: Float, s: Float, l: Float) -> (Float, Float, Float) {
        if s <= 0.0001 { return (l, l, l) }
        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let hp = ((h.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)) / 60.0
        let x = c * (1.0 - abs(hp.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let (r1, g1, b1): (Float, Float, Float)
        switch Int(hp) {
        case 0: (r1, g1, b1) = (c, x, 0)
        case 1: (r1, g1, b1) = (x, c, 0)
        case 2: (r1, g1, b1) = (0, c, x)
        case 3: (r1, g1, b1) = (0, x, c)
        case 4: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        let m = l - c * 0.5
        return (min(max(r1 + m, 0), 1), min(max(g1 + m, 0), 1), min(max(b1 + m, 0), 1))
    }
}

public struct PrismCoverPalette: Equatable, Sendable {
    public let left: PrismSwatch
    public let right: PrismSwatch
    public let lower: PrismSwatch

    public var colors: [PrismSwatch] { [left, right, lower] }

    public static func identity(seed: String) -> PrismCoverPalette {
        let hash = prismStableHash(seed)
        let h = Float(hash % 360)
        return PrismCoverPalette(
            left: PrismSwatch(hue: wrapHue(h - 14), saturation: 0.53, lightness: 0.38),
            right: PrismSwatch(hue: wrapHue(h + 26), saturation: 0.59, lightness: 0.56),
            lower: PrismSwatch(hue: wrapHue(h - 46), saturation: 0.44, lightness: 0.44)
        )
    }

    public static func extract(width: Int, height: Int, argb: [UInt32], seed: String) -> PrismCoverPalette {
        guard width > 0, height > 0, width * height <= argb.count else {
            return identity(seed: seed)
        }

        struct Bucket {
            var count: Int = 0
            var r: Int = 0
            var g: Int = 0
            var b: Int = 0

            func average() -> PrismSwatch {
                let denom = Float(255 * max(count, 1))
                return PrismCoverPalette.rgbToHsl(Float(r) / denom, Float(g) / denom, Float(b) / denom)
            }
        }

        var buckets: [Int: Bucket] = [:]
        var weight = 0
        let stepY = max(1, height / 48)
        let stepX = max(1, width / 48)

        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let p = argb[y * width + x]
                if (p >> 24) >= 160 {
                    let r = Int((p >> 16) & 0xFF)
                    let g = Int((p >> 8) & 0xFF)
                    let b = Int(p & 0xFF)
                    let tone = rgbToHsl(Float(r) / 255.0, Float(g) / 255.0, Float(b) / 255.0)
                    let lightBin = min(max(Int(tone.lightness * 6), 0), 5)
                    let hasChroma = (max(r, max(g, b)) - min(r, min(g, b))) >= 23 && tone.saturation >= 0.16
                    let colorBin = hasChroma ? 1 + Int(wrapHue(tone.hue + 12) / 30.0) : 0
                    let key = colorBin * 6 + lightBin
                    var bucket = buckets[key] ?? Bucket()
                    bucket.r += r
                    bucket.g += g
                    bucket.b += b
                    bucket.count += 1
                    buckets[key] = bucket
                    weight += 1
                }
                x += stepX
            }
            y += stepY
        }

        let ranked = buckets.sorted { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
            return lhs.key < rhs.key
        }
        guard let largest = ranked.first else { return identity(seed: seed) }

        let minCount = max(weight / 30, 1)
        let candidates = ranked.filter { $0.value.count >= minCount }.map { ($0.key, $0.value.average()) }
        let base = largest.value.average()
        let accent = candidates.first { $0.0 >= 6 && differs($0.1, base) }?.1
        let secondary = candidates.first { _, color in
            differs(color, base) && (accent == nil || differs(color, accent!))
        }?.1

        func soften(_ c: PrismSwatch) -> PrismSwatch {
            let isChromatic = c.saturation >= 0.09
            let boostedSat: Float = isChromatic ? min(c.saturation + 0.18 * (1.0 - c.saturation * 0.4), 0.92) : 0
            return PrismSwatch(
                hue: isChromatic ? c.hue : 0,
                saturation: boostedSat,
                lightness: min(max(c.lightness, 0.18), 0.82)
            )
        }

        let a = soften(base)
        let lighter = base.lightness < 0.57
        let delta: Float = lighter ? 0.15 : -0.15
        let second = accent ?? secondary
        let b = second.map(soften) ?? PrismSwatch(
            hue: a.hue,
            saturation: a.saturation,
            lightness: min(max(a.lightness + delta, 0.11), 0.89)
        )
        let c: PrismSwatch
        if let accent, let secondary {
            _ = accent
            c = soften(secondary)
        } else if accent != nil {
            c = PrismSwatch(hue: a.hue, saturation: a.saturation, lightness: min(max(a.lightness + delta, 0.11), 0.89))
        } else if secondary != nil {
            let d2: Float = lighter ? 0.13 : -0.13
            c = PrismSwatch(hue: a.hue, saturation: a.saturation, lightness: min(max(a.lightness + d2, 0.11), 0.89))
        } else {
            let d3: Float = lighter ? 0.29 : -0.29
            c = PrismSwatch(hue: a.hue, saturation: a.saturation, lightness: min(max(a.lightness + d3, 0.11), 0.89))
        }
        return PrismCoverPalette(left: a, right: b, lower: c)
    }

    private static func differs(_ a: PrismSwatch, _ b: PrismSwatch) -> Bool {
        let rawHue = abs(b.hue - a.hue)
        let hueDiff = min(rawHue, 360 - rawHue)
        return abs(b.lightness - a.lightness) >= 0.16
            || abs(b.saturation - a.saturation) >= 0.15
            || (min(b.saturation, a.saturation) >= 0.16 && hueDiff >= 24)
    }

    private static func wrapHue(_ v: Float) -> Float {
        let m = v.truncatingRemainder(dividingBy: 360)
        return m < 0 ? m + 360 : m
    }

    private static func rgbToHsl(_ r: Float, _ g: Float, _ b: Float) -> PrismSwatch {
        let hi = max(r, max(g, b))
        let lo = min(r, min(g, b))
        let delta = hi - lo
        let l = (hi + lo) * 0.5
        if delta < 0.0001 { return PrismSwatch(hue: 0, saturation: 0, lightness: l) }
        let hRaw: Float
        if hi == r {
            hRaw = (g - b) / delta
        } else if hi == g {
            hRaw = 2 + (b - r) / delta
        } else {
            hRaw = 4 + (r - g) / delta
        }
        let s = delta / max(1 - abs(2 * l - 1), 0.0001)
        return PrismSwatch(hue: wrapHue(hRaw * 60), saturation: s, lightness: l)
    }
}

public func prismStableHash(_ text: String) -> UInt32 {
    var hash: UInt32 = 2166136261
    for byte in text.utf8 {
        hash ^= UInt32(byte)
        hash &*= 16777619
    }
    return hash
}

// MARK: - 3x2 6-Color Flow Mesh (1:1 Port of PrismFlowMesh.kt)

public struct PrismFlowMesh: Sendable, Equatable {
    public static let samples = 6
    public static let texture = 16
    public static let offset = 3 * samples
    private static let bins = 512
    private static let radius = 11

    private static let kernel: [Float] = {
        var raw = [Float](repeating: 0, count: 2 * radius + 1)
        let sigma = 22.0 * Float(texture) / 96.0
        var total: Float = 0
        for i in 0..<raw.count {
            let x = Float(i - radius) / sigma
            let v = exp(-0.5 * x * x)
            raw[i] = v
            total += v
        }
        for i in 0..<raw.count { raw[i] /= total }
        return raw
    }()

    public let rgb: [Float]

    public init(rgb: [Float]) {
        self.rgb = rgb
    }

    public static func fallback(seed: String) -> PrismFlowMesh {
        let swatches = PrismCoverPalette.identity(seed: seed).colors.map(\.argb)
        var pixels = [UInt32](repeating: 0, count: 24 * 16)
        for i in 0..<pixels.count {
            pixels[i] = swatches[(i % 24) / 8]
        }
        return sample(width: 24, height: 16, argb: pixels)
    }

    public static func sample(from cgImage: CGImage, seed: String) -> PrismFlowMesh {
        let w = 96
        let h = 96
        var pixels = [UInt32](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let rendered = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else { return fallback(seed: seed) }
        return sample(width: w, height: h, argb: pixels)
    }

    public static func sample(width: Int, height: Int, argb: [UInt32]) -> PrismFlowMesh {
        guard width >= 1, width <= 512, height >= 1, height <= 512, argb.count >= width * height else {
            return fallback(seed: "default")
        }

        var counts = [Int](repeating: 0, count: bins)
        var local = [Int](repeating: 0, count: bins * samples)
        var binColors = [Float](repeating: 0, count: bins * 3)
        var tex = [Float](repeating: 0, count: texture * texture * 3)
        var weights = [Int](repeating: 0, count: texture * texture)

        for y in 0..<height {
            let texY = y * texture / height
            let regionY = y * 2 / height
            for x in 0..<width {
                let c = argb[y * width + x]
                let a = Int((c >> 24) & 0xFF)
                let r = Int((c >> 16) & 0xFF)
                let g = Int((c >> 8) & 0xFF)
                let b = Int(c & 0xFF)

                let cell = texY * texture + (x * texture / width)
                let opacity = Float(a) / 255.0
                tex[cell * 3] += Float(r) * opacity
                tex[cell * 3 + 1] += Float(g) * opacity
                tex[cell * 3 + 2] += Float(b) * opacity
                weights[cell] += 1

                if a < 24 { continue }
                let bin = (r >> 5) * 64 + (g >> 5) * 8 + (b >> 5)
                binColors[bin * 3] += Float(r)
                binColors[bin * 3 + 1] += Float(g)
                binColors[bin * 3 + 2] += Float(b)
                counts[bin] += 1

                let region = regionY * 3 + (x * 3 / width)
                local[region * bins + bin] += 1
            }
        }

        for i in 0..<bins {
            let count = counts[i]
            if count == 0 { continue }
            let j = i * 3
            let r = Float(Int(binColors[j] / Float(count))) / 255.0
            let g = Float(Int(binColors[j + 1] / Float(count))) / 255.0
            let b = Float(Int(binColors[j + 2] / Float(count))) / 255.0

            let hi = max(r, max(g, b))
            let lo = min(r, min(g, b))
            let l = (hi + lo) * 0.5
            let d = hi - lo
            let s: Float = d == 0 ? 0 : d / max(1 - abs(2 * l - 1), 0.0001)
            let newS: Float = (s < 0.08 || l < 0.04 || l > 0.96) ? 0 : min(0.88, s * 1.25)
            let newL = min(max(0.16 + l * 0.7, 0.18), 0.65)
            let scale: Float = d == 0 ? 0 : (1 - abs(2 * newL - 1)) * newS / d

            binColors[j] = ((newL + (r - l) * scale) * 255.0).rounded()
            binColors[j + 1] = ((newL + (g - l) * scale) * 255.0).rounded()
            binColors[j + 2] = ((newL + (b - l) * scale) * 255.0).rounded()
        }

        var result = [Float](repeating: 0, count: offset + tex.count)
        for region in 0..<samples {
            var bestScore: Float = 0
            var pick = -1
            for i in 0..<bins {
                if counts[i] == 0 { continue }
                let j = i * 3
                let r = binColors[j]
                let g = binColors[j + 1]
                let b = binColors[j + 2]
                var distance: Float = 1.0
                for n in 0..<region {
                    let dr = r - result[n * 3]
                    let dg = g - result[n * 3 + 1]
                    let db = b - result[n * 3 + 2]
                    distance = min(distance, (dr * dr + dg * dg + db * db) / (96.0 * 96.0))
                }
                let chroma = max(r, max(g, b)) - min(r, min(g, b))
                let w = Float(local[region * bins + i]) + Float(counts[i]) * 0.06
                let score = sqrt(w) * (0.075 + distance) * (1.0 + chroma / 145.0)
                if score > bestScore {
                    bestScore = score
                    pick = j
                }
            }
            if pick >= 0 {
                result[region * 3] = binColors[pick]
                result[region * 3 + 1] = binColors[pick + 1]
                result[region * 3 + 2] = binColors[pick + 2]
            } else {
                result[region * 3] = 42
                result[region * 3 + 1] = 45
                result[region * 3 + 2] = 52
            }
        }

        for i in 0..<tex.count {
            tex[i] /= Float(max(weights[i / 3], 1))
        }

        var horizontal = [Float](repeating: 0, count: tex.count)
        for y in 0..<texture {
            for x in 0..<texture {
                let out = (y * texture + x) * 3
                for k in -radius...radius {
                    let sx = min(max(x + k, 0), texture - 1)
                    let src = (y * texture + sx) * 3
                    let kw = kernel[k + radius]
                    horizontal[out] += kw * tex[src]
                    horizontal[out + 1] += kw * tex[src + 1]
                    horizontal[out + 2] += kw * tex[src + 2]
                }
            }
        }

        for y in 0..<texture {
            for x in 0..<texture {
                let out = offset + (y * texture + x) * 3
                for k in -radius...radius {
                    let sy = min(max(y + k, 0), texture - 1)
                    let src = (sy * texture + x) * 3
                    let kw = kernel[k + radius]
                    result[out] += kw * horizontal[src]
                    result[out + 1] += kw * horizontal[src + 1]
                    result[out + 2] += kw * horizontal[src + 2]
                }
            }
        }

        return PrismFlowMesh(rgb: result)
    }

    public func blend(with other: PrismFlowMesh, t: Float) -> PrismFlowMesh {
        if t <= 0 { return self }
        if t >= 1 { return other }
        guard rgb.count == other.rgb.count else { return other }
        var out = [Float](repeating: 0, count: rgb.count)
        for i in 0..<rgb.count {
            out[i] = rgb[i] + (other.rgb[i] - rgb[i]) * t
        }
        return PrismFlowMesh(rgb: out)
    }

    public var restingSurfaceColor: Color {
        guard rgb.count >= 15 else { return Color(prismHex: 0x111114) }
        let baseR = 17.0 / 255.0
        let baseG = 17.0 / 255.0
        let baseB = 20.0 / 255.0
        let mixR = baseR + (Double(rgb[12]) / 255.0 - baseR) * 0.48
        let mixG = baseG + (Double(rgb[13]) / 255.0 - baseG) * 0.48
        let mixB = baseB + (Double(rgb[14]) / 255.0 - baseB) * 0.48
        return Color(.sRGB, red: mixR, green: mixG, blue: mixB, opacity: 1.0)
    }

    public var surfaceLuminance: Double {
        guard rgb.count >= 15 else { return 0.1 }
        return (0.2126 * Double(rgb[12]) + 0.7152 * Double(rgb[13]) + 0.0722 * Double(rgb[14])) / 255.0
    }

    /// Maximum perceptual luminance across all 6 extracted cover swatches so bright yellow,
    /// pastel, or white regions anywhere on the cover engage the adaptive contrast guard.
    public var maxSwatchLuminance: Double {
        let swatchCount = min(rgb.count / 3, 6)
        guard swatchCount > 0 else { return 0.1 }
        var peak = 0.0
        for i in 0..<swatchCount {
            let base = i * 3
            let lum = (0.2126 * Double(rgb[base]) + 0.7152 * Double(rgb[base + 1]) + 0.0722 * Double(rgb[base + 2])) / 255.0
            if lum > peak { peak = lum }
        }
        return peak
    }
}

// MARK: - Organic Fluid Field Rasterizer (1:1 Port of PrismOrganicAmbientArt.kt)

public final class PrismOrganicFieldRaster {
    public let width: Int
    public let height: Int
    private let seed: UInt32
    private var bytes: [UInt8]
    private var broadFront: [Float]
    private var broadBack: [Float]
    private var broadCellZ: Int = Int.min
    private let dither: [Float]
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    public init(width: Int = 64, height: Int = 92, seed: UInt32 = 0x51a7c3d9) {
        self.width = max(width, 2)
        self.height = max(height, 2)
        self.seed = seed
        let count = self.width * self.height
        self.bytes = [UInt8](repeating: 255, count: count * 4)
        self.broadFront = [Float](repeating: 0, count: count)
        self.broadBack = [Float](repeating: 0, count: count)
        var d = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let col = index % self.width
            let row = index / self.width
            let cell = (col * 39 + row * 53 + (col ^ row) * 11) & 63
            d[index] = (Float(cell) / 63.0 - 0.5) * 0.7 + 0.5
        }
        self.dither = d
    }

    public func renderCGImage(seconds: Float, mesh: PrismFlowMesh) -> CGImage? {
        let palette = mesh.rgb
        guard palette.count >= PrismFlowMesh.offset + PrismFlowMesh.texture * PrismFlowMesh.texture * 3 else {
            return nil
        }

        let last = PrismFlowMesh.texture - 1
        let stride = PrismFlowMesh.texture * 3
        let safeTime = seconds.isFinite ? max(seconds, 0) : 0
        let broadCoordZ = safeTime * 0.16
        let currentBroadCellZ = Int(floor(broadCoordZ))
        if currentBroadCellZ != broadCellZ {
            rebuildBroadNoiseLayers(cellZ: currentBroadCellZ)
            broadCellZ = currentBroadCellZ
        }
        let broadBlendZ = smooth(broadCoordZ - Float(currentBroadCellZ))
        let maxDim = Float(max(width, height))
        let aspectW = Float(width) / maxDim
        let aspectH = Float(height) / maxDim

        for row in 0..<height {
            let normalizedY = (Float(row) + 0.5) / Float(height)
            let controlScale = Self.organicControlScale(normalizedY)
            for col in 0..<width {
                let normalizedX = (Float(col) + 0.5) / Float(width)
                let index = row * width + col
                let broad = mix(broadFront[index], broadBack[index], broadBlendZ) * 2.0 - 1.0
                let detail = valueNoise(
                    normalizedX * 3.2 + broad * 0.32,
                    normalizedY * 3.4 - broad * 0.22,
                    safeTime * 0.24,
                    salt: 0x2468ace1
                )
                let lower = valueNoise(
                    normalizedX * 1.35 + detail * 0.16,
                    normalizedY * 1.55 + broad * 0.18,
                    safeTime * 0.11,
                    salt: 0x7f4a7c15
                )

                let flowX = normalizedX + broad * 0.12 + detail * 0.038
                let flowY = normalizedY + broad * 0.085 + lower * 0.065
                let across = flowX * 2.25 - 0.125
                let left = across < 1.0 ? 0 : 1
                let horizontal = ease(across - Float(left))
                let vertical = ease((flowY - 0.09) / 0.82)

                let pixelX = min(max(0.5 + (flowX - 0.5) * aspectW, 0), 1) * Float(last)
                let pixelY = min(max(0.5 + (flowY - 0.5) * aspectH, 0), 1) * Float(last)
                let textureX = min(Int(pixelX), last - 1)
                let textureY = min(Int(pixelY), last - 1)
                let texel = PrismFlowMesh.offset + textureY * stride + textureX * 3
                let fx = pixelX - Float(textureX)
                let fy = pixelY - Float(textureY)

                let c0 = sample(palette, left * 3 + 0, 9, horizontal, vertical)
                let t0 = sample(palette, texel + 0, stride, fx, fy)
                let r = c0 + (t0 - c0) * 0.18

                let c1 = sample(palette, left * 3 + 1, 9, horizontal, vertical)
                let t1 = sample(palette, texel + 1, stride, fx, fy)
                let g = c1 + (t1 - c1) * 0.18

                let c2 = sample(palette, left * 3 + 2, 9, horizontal, vertical)
                let t2 = sample(palette, texel + 2, stride, fx, fy)
                let b = c2 + (t2 - c2) * 0.18

                let luminance = (0.213 * r + 0.715 * g + 0.072 * b) / 255.0
                let highlightCompression = 0.76 / (1.0 + max(0, luminance - 0.42) * 1.7)
                let light = highlightCompression * (0.985 + lower * 0.025) * controlScale
                let shimmer = 255.0 * 0.006 * (0.5 + 0.5 * lower)
                let dith = dither[index]

                let baseByte = index * 4
                bytes[baseByte] = UInt8(min(max(Int(r * light + shimmer + dith), 0), 255))
                bytes[baseByte + 1] = UInt8(min(max(Int(g * light + shimmer + dith), 0), 255))
                bytes[baseByte + 2] = UInt8(min(max(Int(b * light + shimmer + dith), 0), 255))
                bytes[baseByte + 3] = 255
            }
        }

        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    public static func organicControlScale(_ normalizedY: Float) -> Float {
        let top = 0.42 * (1.0 - min(max(normalizedY / 0.24, 0), 1))
        let bottom = 0.58 * min(max((normalizedY - 0.58) / 0.30, 0), 1)
        return 1.0 - max(top, bottom)
    }

    private func rebuildBroadNoiseLayers(cellZ: Int) {
        for row in 0..<height {
            let normalizedY = (Float(row) + 0.5) / Float(height)
            let coordY = normalizedY * 2.0
            let cellY = Int(floor(coordY))
            let blendY = smooth(coordY - Float(cellY))
            for col in 0..<width {
                let normalizedX = (Float(col) + 0.5) / Float(width)
                let coordX = normalizedX * 1.8
                let cellX = Int(floor(coordX))
                let blendX = smooth(coordX - Float(cellX))
                let idx = row * width + col
                broadFront[idx] = interpolateNoisePlane(cellX, cellY, cellZ, 0x13579bdf, blendX, blendY)
                broadBack[idx] = interpolateNoisePlane(cellX, cellY, cellZ + 1, 0x13579bdf, blendX, blendY)
            }
        }
    }

    private func valueNoise(_ x: Float, _ y: Float, _ z: Float, salt: UInt32) -> Float {
        let cx = Int(floor(x))
        let cy = Int(floor(y))
        let cz = Int(floor(z))
        let bx = smooth(x - Float(cx))
        let by = smooth(y - Float(cy))
        let bz = smooth(z - Float(cz))
        let front = interpolateNoisePlane(cx, cy, cz, salt, bx, by)
        let back = interpolateNoisePlane(cx, cy, cz + 1, salt, bx, by)
        return mix(front, back, bz) * 2.0 - 1.0
    }

    private func interpolateNoisePlane(
        _ cx: Int,
        _ cy: Int,
        _ cz: Int,
        _ salt: UInt32,
        _ bx: Float,
        _ by: Float
    ) -> Float {
        let a = mix(lattice(cx, cy, cz, salt), lattice(cx + 1, cy, cz, salt), bx)
        let b = mix(lattice(cx, cy + 1, cz, salt), lattice(cx + 1, cy + 1, cz, salt), bx)
        return mix(a, b, by)
    }

    private func lattice(_ cx: Int, _ cy: Int, _ cz: Int, _ salt: UInt32) -> Float {
        Float(hash(cx, cy, cz, seed ^ salt)) / Float(Int32.max)
    }

    private func hash(_ cx: Int, _ cy: Int, _ cz: Int, _ salt: UInt32) -> UInt32 {
        var v = salt
            ^ UInt32(bitPattern: Int32(truncatingIfNeeded: cx)).multipliedReportingOverflow(by: 0x1f123bb5).partialValue
            ^ UInt32(bitPattern: Int32(truncatingIfNeeded: cy)).multipliedReportingOverflow(by: 0x5f356495).partialValue
            ^ UInt32(bitPattern: Int32(truncatingIfNeeded: cz)).multipliedReportingOverflow(by: 0x6c8e9cf5).partialValue
        v = (v ^ (v >> 16)) &* 0x7feb352d
        v = (v ^ (v >> 15)) &* 0x846ca68b
        return (v ^ (v >> 16)) >> 1
    }

    private func sample(_ palette: [Float], _ offset: Int, _ stride: Int, _ h: Float, _ v: Float) -> Float {
        let top = palette[offset] + (palette[offset + 3] - palette[offset]) * h
        let bottom = palette[offset + stride] + (palette[offset + stride + 3] - palette[offset + stride]) * h
        return top + (bottom - top) * v
    }

    private func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    private func smooth(_ v: Float) -> Float { v * v * (3.0 - 2.0 * v) }
    private func ease(_ v: Float) -> Float { smooth(min(max(v, 0), 1)) }
}

// MARK: - GlowMusic-Grade Adaptive Pale-Cover Velvet Luminance Compression

public enum AmbientBackdropLuminanceGuard: Sendable {
    public struct LayerProfile: Equatable, Sendable {
        public let coverBrightness: Double
        public let brightFactor: Double
        public let compressionRamp: Double
        public let silkBaseOpacity: Double
        public let silkPlusLighterOpacity: Double
        public let silkScreenOpacity: Double
        public let primaryOrbOpacity: Double
        public let secondaryOrbOpacity: Double
        public let velvetGuard: Double
        public let topGuard: Double
        public let bottomTransportGuard: Double
    }

    /// C1 smoothstep in `[0, 1]` matching GlowMusic `MetalLyricShaders.metal`.
    public static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    public static func srgbToLinear(_ channel: Double) -> Double {
        let c = min(max(channel, 0.0), 1.0)
        if c <= 0.04045 { return c / 12.92 }
        return pow((c + 0.055) / 1.055, 2.4)
    }

    /// Combines extracted cover mesh swatches and once-sampled silk artwork luminance into `[0, 1]`.
    public static func coverBrightness(mesh: PrismFlowMesh, silkLuminance: Double?) -> Double {
        let meshBrightness = max(mesh.surfaceLuminance, mesh.maxSwatchLuminance * 0.92)
        if let silkLuminance {
            return min(max(max(silkLuminance, meshBrightness), 0.0), 1.0)
        }
        return min(max(meshBrightness, 0.0), 1.0)
    }

    /// Computes adaptive layer opacities and continuous full-height velvet darkening so dark covers
    /// stay jewel-toned and vivid while bright/pale/B&W covers hold >= 5.5:1 WCAG white-ink contrast.
    public static func profile(for rawCoverBrightness: Double) -> LayerProfile {
        let cb = min(max(rawCoverBrightness, 0.0), 1.0)
        let brightFactor = smoothstep(0.28, 0.78, cb)
        let midToneRamp = smoothstep(0.20, 0.56, cb) * 0.80
        let ramp = max(brightFactor, midToneRamp)

        let silkBase = 0.92 - ramp * 0.34
        let silkPlusLighter = 0.34 - ramp * 0.26
        let silkScreen = 0.30 - ramp * 0.24
        let primaryOrb = 0.56 - ramp * 0.32
        let secondaryOrb = 0.48 - ramp * 0.28
        let velvet = 0.12 + ramp * 0.36

        return LayerProfile(
            coverBrightness: cb,
            brightFactor: brightFactor,
            compressionRamp: ramp,
            silkBaseOpacity: silkBase,
            silkPlusLighterOpacity: silkPlusLighter,
            silkScreenOpacity: silkScreen,
            primaryOrbOpacity: primaryOrb,
            secondaryOrbOpacity: secondaryOrb,
            velvetGuard: velvet,
            topGuard: min(velvet + 0.04, 0.56),
            bottomTransportGuard: min(velvet + 0.08, 0.58)
        )
    }

    public static let deepBaseMaxLuminance: Double = 0.18
    public static let accentOrbMaxLuminance: Double = 0.46

    /// Shared jewel-tone HSL -> sRGB mapping with an explicit perceptual luminance cap so
    /// `deepBase` stays <= `0.18` sRGB even on pure-white/B&W covers while accent orbs stay <= `0.46`.
    public static func jewelSwatchRGB(
        r: Double,
        g: Double,
        b: Double,
        lightTarget: Double,
        maxLuminance: Double = accentOrbMaxLuminance
    ) -> (r: Double, g: Double, b: Double) {
        let hi = max(r, max(g, b))
        let lo = min(r, min(g, b))
        let delta = hi - lo
        let l = (hi + lo) * 0.5
        let s: Double
        var h: Double
        if delta < 0.0001 {
            s = 0
            h = 0
        } else {
            s = delta / max(1.0 - abs(2.0 * l - 1.0), 0.0001)
            if hi == r {
                h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0) * 60.0
            } else if hi == g {
                h = ((b - r) / delta + 2.0) * 60.0
            } else {
                h = ((r - g) / delta + 4.0) * 60.0
            }
            if h < 0 { h += 360.0 }
        }

        let boostedS: Double = s >= 0.09 ? min(0.92, s + 0.22 * (1.0 - s * 0.35)) : s * 0.85
        let blendedL = l * 0.58 + lightTarget * 0.42
        let clampedL = min(max(blendedL, 0.16), 0.54)

        let c = (1.0 - abs(2.0 * clampedL - 1.0)) * boostedS
        let hp = h / 60.0
        let x = c * (1.0 - abs(hp.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let (r1, g1, b1): (Double, Double, Double)
        switch Int(hp) {
        case 0: (r1, g1, b1) = (c, x, 0)
        case 1: (r1, g1, b1) = (x, c, 0)
        case 2: (r1, g1, b1) = (0, c, x)
        case 3: (r1, g1, b1) = (0, x, c)
        case 4: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        let m = clampedL - c * 0.5
        var rr = min(max(r1 + m, 0), 1)
        var gg = min(max(g1 + m, 0), 1)
        var bb = min(max(b1 + m, 0), 1)
        let cap = min(max(maxLuminance, 0.05), 1.0)
        let lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb
        if lum > cap {
            let scale = cap / lum
            rr *= scale
            gg *= scale
            bb *= scale
        }
        return (rr, gg, bb)
    }

    /// Conservative worst-case output sRGB channel over the middle reading band (`0.24..0.48`)
    /// after `deepBase` (`<= 0.18`), silk base, `.plusLighter`, `.screen`, optional accent orb peak,
    /// and uniform velvet guard.
    public static func worstCaseOutputSrgb(coverBrightness: Double, includeAccentOrb: Bool = true) -> Double {
        let p = profile(for: coverBrightness)
        let cb = p.coverBrightness
        let deepBase = min(cb * 0.35, deepBaseMaxLuminance)
        let c1 = cb * p.silkBaseOpacity + deepBase * (1.0 - p.silkBaseOpacity)
        let c2 = min(c1 + cb * p.silkPlusLighterOpacity, 1.0)
        let c3 = 1.0 - (1.0 - c2) * (1.0 - cb * p.silkScreenOpacity)
        let preVelvet: Double
        if includeAccentOrb {
            // Accent orbs are capped at perceptual luminance <= 0.46 by `jewelSwatchRGB`;
            // include worst-case center peak (`0.46 * primaryOrbOpacity * 0.5` radial reading-band peak).
            preVelvet = 1.0 - (1.0 - c3) * (1.0 - accentOrbMaxLuminance * p.primaryOrbOpacity * 0.5)
        } else {
            preVelvet = c3
        }
        return min(max(preVelvet * (1.0 - p.velvetGuard), 0.0), 1.0)
    }

    /// Exact WCAG 2.1 contrast ratio for pure white (`#FFFFFF`) text over the worst-case output
    /// background luminance at `coverBrightness`.
    public static func worstCaseWhiteInkContrastRatio(coverBrightness: Double, includeAccentOrb: Bool = true) -> Double {
        let outSrgb = worstCaseOutputSrgb(coverBrightness: coverBrightness, includeAccentOrb: includeAccentOrb)
        let linearBg = srgbToLinear(outSrgb)
        return (1.0 + 0.05) / (linearBg + 0.05)
    }

    #if canImport(UIKit)
    /// Samples average + 75th-percentile perceptual luminance of a silk `UIImage`, cached once per
    /// `UIImage` identity via a weak-keyed table (zero per-frame CPU cost, zero memory leaks).
    public static func cachedSilkLuminance(for image: UIImage?) -> Double? {
        guard let image else { return nil }
        return SilkLuminanceCache.shared.luminance(for: image)
    }

    public static func sampleLuminance(from cgImage: CGImage) -> Double {
        let side = 18
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drew = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(
                    data: ptr,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: side * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drew else { return 0.25 }

        var samples: [Double] = []
        samples.reserveCapacity(side * side)
        var sum = 0.0
        for i in 0..<(side * side) {
            let base = i * 4
            let a = Double(pixels[base + 3]) / 255.0
            guard a >= 0.1 else { continue }
            let invA = 1.0 / max(a, 0.001)
            let r = min(Double(pixels[base]) / 255.0 * invA, 1.0)
            let g = min(Double(pixels[base + 1]) / 255.0 * invA, 1.0)
            let b = min(Double(pixels[base + 2]) / 255.0 * invA, 1.0)
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            samples.append(lum)
            sum += lum
        }
        guard !samples.isEmpty else { return 0.25 }
        samples.sort()
        let mean = sum / Double(samples.count)
        let q75Index = min(Int(Double(samples.count - 1) * 0.75), samples.count - 1)
        let q75 = samples[q75Index]
        return min(max(mean * 0.55 + q75 * 0.45, 0.0), 1.0)
    }
    #endif
}

#if canImport(UIKit)
private final class SilkLuminanceCache: @unchecked Sendable {
    static let shared = SilkLuminanceCache()

    private let lock = NSLock()
    private let table = NSMapTable<UIImage, NSNumber>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: [.strongMemory]
    )

    private init() {}

    func luminance(for image: UIImage) -> Double? {
        lock.lock()
        if let cached = table.object(forKey: image) {
            lock.unlock()
            return cached.doubleValue
        }
        lock.unlock()

        guard let cgImage = image.cgImage else { return nil }
        let computed = AmbientBackdropLuminanceGuard.sampleLuminance(from: cgImage)

        lock.lock()
        table.setObject(NSNumber(value: computed), forKey: image)
        lock.unlock()
        return computed
    }
}
#endif

// MARK: - Apple Music-Style Organic Flowing Silk Artwork + Vibrant Accent Orbs Backdrop

public struct AmbientFluidBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @Environment(\.scenePhase) private var scenePhase

    public let mesh: PrismFlowMesh
    public let silkImage: UIImage?
    public let movingAllowed: Bool
    public let scrimAlpha: Double
    public let landscape: Bool

    @State private var previousMesh: PrismFlowMesh
    @State private var previousSilkImage: UIImage?
    @State private var transitionStartDate: Date = .distantPast
    @State private var accumulatedElapsed: Double = 0
    @State private var resumeDate: Date? = Date()

    public init(
        mesh: PrismFlowMesh,
        silkImage: UIImage? = nil,
        movingAllowed: Bool = true,
        scrimAlpha: Double = 0.0,
        landscape: Bool = false
    ) {
        self.mesh = mesh
        self.silkImage = silkImage
        self.movingAllowed = movingAllowed
        self.scrimAlpha = scrimAlpha
        self.landscape = landscape
        _previousMesh = State(initialValue: mesh)
        _previousSilkImage = State(initialValue: silkImage)
    }

    private var isMoving: Bool {
        movingAllowed && animationsEnabled && !reduceMotion && scenePhase == .active
    }

    private static let transitionDuration: Double = 0.85

    public var body: some View {
        let baseSwatches = accentColors(for: mesh)
        let currentSilkLum = AmbientBackdropLuminanceGuard.cachedSilkLuminance(for: silkImage)
        let previousSilkLum = AmbientBackdropLuminanceGuard.cachedSilkLuminance(for: previousSilkImage)

        ZStack {
            // Deep luminous resting canvas derived from dominant cover swatch
            baseSwatches.deepBase

            // 30fps GPU-composited Apple Music organic fluid engine (near-0% CPU, 0 vertical stripes!):
            // 3 counter-rotating scaled-up (2.0x-2.3x) 72x72 silk-blurred artwork layers orbiting
            // on non-periodic cycles (18s, 26s, 34s) + 2 vibrant Accent Color radial light orbs
            // drifting along gentle Lissajous orbits (15s, 23s), followed by GlowMusic's continuous
            // adaptive velvet darkening pass so ALL covers (dark jewel-tone to bright B&W) stay legible!
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isMoving)) { timeline in
                let elapsed: Double = {
                    guard isMoving, let resume = resumeDate else { return accumulatedElapsed }
                    return accumulatedElapsed + max(0, timeline.date.timeIntervalSince(resume))
                }()
                let blendProgress = min(max(timeline.date.timeIntervalSince(transitionStartDate) / Self.transitionDuration, 0), 1)
                let eased = isMoving ? (blendProgress * blendProgress * (3 - 2 * blendProgress)) : 1.0
                let activeMesh = (eased < 0.999) ? previousMesh.blend(with: mesh, t: Float(eased)) : mesh
                let swatches = (eased < 0.999) ? accentColors(for: activeMesh) : baseSwatches
                let activeSilkLum: Double? = {
                    if eased < 0.999, let prev = previousSilkLum, let cur = currentSilkLum {
                        return prev + (cur - prev) * eased
                    }
                    return currentSilkLum
                }()
                let activeBrightness = AmbientBackdropLuminanceGuard.coverBrightness(
                    mesh: activeMesh,
                    silkLuminance: activeSilkLum
                )
                let profile = AmbientBackdropLuminanceGuard.profile(for: activeBrightness)
                let baseVelvet = min(max(profile.velvetGuard, scrimAlpha), 0.88)
                let topVelvet = min(max(profile.topGuard, scrimAlpha), 0.88)
                let bottomMidVelvet = min(max(profile.velvetGuard + 0.04, scrimAlpha), 0.88)
                let bottomEdgeVelvet = min(max(profile.bottomTransportGuard, scrimAlpha), 0.88)

                GeometryReader { geo in
                    let span = max(geo.size.width, geo.size.height)
                    ZStack {
                        // Outgoing silk artwork crossfade during 0.85s track transition
                        if eased < 0.999, let prevImg = previousSilkImage, prevImg !== silkImage {
                            silkArtworkLayers(image: prevImg, span: span, seconds: elapsed, profile: profile)
                                .opacity(1.0 - eased)
                        }

                        if let curImg = silkImage {
                            silkArtworkLayers(image: curImg, span: span, seconds: elapsed, profile: profile)
                                .opacity(previousSilkImage !== silkImage && eased < 0.999 ? eased : 1.0)
                        } else {
                            // Clean rich multi-orb ambient fallback when track has no cover image
                            noCoverOrganicGradient(swatches: swatches, span: span, seconds: elapsed)
                        }

                        // 2 Vibrant Accent Color Radial Light Orbs (Lissajous orbits, adaptively attenuated on bright covers)
                        accentLightOrbs(swatches: swatches, size: geo.size, seconds: elapsed, profile: profile)

                        // Continuous full-height adaptive velvet darkening pass across ALL vertical stops
                        // (including the middle 0.24..0.48 Queue & Lyrics band — zero bright washout hole,
                        // >= 5.5:1 WCAG contrast on pale/white covers while dark covers stay vivid!).
                        LinearGradient(
                            stops: [
                                .init(color: Color.black.opacity(topVelvet), location: 0.0),
                                .init(color: Color.black.opacity(baseVelvet), location: 0.14),
                                .init(color: Color.black.opacity(baseVelvet), location: 0.48),
                                .init(color: Color.black.opacity(baseVelvet), location: 0.72),
                                .init(color: Color.black.opacity(bottomMidVelvet), location: 0.88),
                                .init(color: Color.black.opacity(bottomEdgeVelvet), location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }
            }
        }
        .ignoresSafeArea()
        .onChange(of: isMoving) { _, moving in
            let now = Date()
            if moving {
                resumeDate = now
            } else {
                if let resume = resumeDate {
                    accumulatedElapsed += max(0, now.timeIntervalSince(resume))
                }
                resumeDate = nil
            }
        }
        .onChange(of: mesh) { oldValue, newValue in
            guard isMoving else {
                previousMesh = newValue
                transitionStartDate = .distantPast
                return
            }
            let now = Date()
            let progress = min(max(Float(now.timeIntervalSince(transitionStartDate) / Self.transitionDuration), 0), 1)
            previousMesh = previousMesh.blend(with: oldValue, t: progress)
            transitionStartDate = now
        }
        .onChange(of: silkImage) { oldImg, newImg in
            guard oldImg !== newImg else { return }
            guard isMoving else {
                previousSilkImage = newImg
                transitionStartDate = .distantPast
                return
            }
            previousSilkImage = oldImg
            transitionStartDate = Date()
        }
    }

    /// 3 counter-rotating scaled-up silk artwork layers on non-periodic 18s / 26s / 34s cycles,
    /// with additive `.plusLighter` & `.screen` passes smoothly dialed back on bright/pale covers.
    private func silkArtworkLayers(
        image: UIImage,
        span: CGFloat,
        seconds t: Double,
        profile: AmbientBackdropLuminanceGuard.LayerProfile
    ) -> some View {
        let twoPi = Double.pi * 2.0
        let angle1 = (t / 18.0) * twoPi
        let angle2 = -(t / 26.0) * twoPi + 1.4
        let angle3 = (t / 34.0) * twoPi + 3.1

        let drift1X = CGFloat(sin(t * 0.21)) * span * 0.12
        let drift1Y = CGFloat(cos(t * 0.17)) * span * 0.10
        let drift2X = CGFloat(cos(t * 0.15 + 0.8)) * span * 0.15
        let drift2Y = CGFloat(sin(t * 0.19 + 1.3)) * span * 0.13
        let drift3X = CGFloat(sin(t * 0.12 + 2.4)) * span * 0.14
        let drift3Y = CGFloat(cos(t * 0.14 + 0.6)) * span * 0.14

        return ZStack {
            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: span * 2.00, height: span * 2.00)
                .rotationEffect(.radians(angle1))
                .offset(x: drift1X, y: drift1Y)
                .opacity(profile.silkBaseOpacity)

            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: span * 2.15, height: span * 2.15)
                .rotationEffect(.radians(angle2))
                .offset(x: drift2X, y: drift2Y)
                .blendMode(.plusLighter)
                .opacity(profile.silkPlusLighterOpacity)

            Image(uiImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: span * 2.30, height: span * 2.30)
                .rotationEffect(.radians(angle3))
                .offset(x: drift3X, y: drift3Y)
                .blendMode(.screen)
                .opacity(profile.silkScreenOpacity)
        }
    }

    private func noCoverOrganicGradient(
        swatches: (deepBase: Color, primaryAccent: Color, secondaryAccent: Color, tertiary: Color),
        span: CGFloat,
        seconds t: Double
    ) -> some View {
        let a1 = (t / 22.0) * Double.pi * 2.0
        let a2 = -(t / 30.0) * Double.pi * 2.0
        return ZStack {
            LinearGradient(
                colors: [swatches.primaryAccent, swatches.deepBase, swatches.tertiary],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [swatches.secondaryAccent.opacity(0.75), swatches.primaryAccent.opacity(0.35), .clear],
                center: UnitPoint(x: 0.5 + 0.28 * cos(a1), y: 0.38 + 0.22 * sin(a1)),
                startRadius: 10,
                endRadius: span * 0.72
            )
            RadialGradient(
                colors: [swatches.tertiary.opacity(0.70), .clear],
                center: UnitPoint(x: 0.5 + 0.30 * sin(a2), y: 0.66 + 0.22 * cos(a2)),
                startRadius: 10,
                endRadius: span * 0.68
            )
        }
    }

    /// 2 vibrant Accent Color radial light orbs drifting along gentle 15s & 23s Lissajous orbits,
    /// smoothly attenuated on pale covers so they never fog out Queue or Lyrics typography.
    private func accentLightOrbs(
        swatches: (deepBase: Color, primaryAccent: Color, secondaryAccent: Color, tertiary: Color),
        size: CGSize,
        seconds t: Double,
        profile: AmbientBackdropLuminanceGuard.LayerProfile
    ) -> some View {
        let twoPi = Double.pi * 2.0
        let span = max(size.width, size.height)

        // Orb 1: 15s Lissajous orbit
        let p1 = (t / 15.0) * twoPi
        let orb1X = CGFloat(sin(p1)) * size.width * 0.32
        let orb1Y = CGFloat(sin(p1 * 2.0 + 0.7)) * size.height * 0.24 - size.height * 0.12

        // Orb 2: 23s Lissajous orbit (counter-phase)
        let p2 = (t / 23.0) * twoPi + 1.9
        let orb2X = CGFloat(cos(p2)) * size.width * 0.34
        let orb2Y = CGFloat(sin(p2 * 1.5 + 1.1)) * size.height * 0.26 + size.height * 0.14

        return ZStack {
            RadialGradient(
                colors: [
                    swatches.primaryAccent.opacity(profile.primaryOrbOpacity),
                    swatches.primaryAccent.opacity(profile.primaryOrbOpacity * 0.32),
                    .clear,
                ],
                center: .center,
                startRadius: 4,
                endRadius: span * 0.52
            )
            .frame(width: span * 1.05, height: span * 1.05)
            .offset(x: orb1X, y: orb1Y)
            .blendMode(.screen)

            RadialGradient(
                colors: [
                    swatches.secondaryAccent.opacity(profile.secondaryOrbOpacity),
                    swatches.secondaryAccent.opacity(profile.secondaryOrbOpacity * 0.30),
                    .clear,
                ],
                center: .center,
                startRadius: 4,
                endRadius: span * 0.48
            )
            .frame(width: span * 0.96, height: span * 0.96)
            .offset(x: orb2X, y: orb2Y)
            .blendMode(.screen)
        }
    }

    private func accentColors(for mesh: PrismFlowMesh) -> (deepBase: Color, primaryAccent: Color, secondaryAccent: Color, tertiary: Color) {
        // Pick the two most vibrant distinct swatches from the 6 cover samples for glowing accent orbs
        var scored: [(index: Int, sat: Double, h: Double, l: Double)] = []
        scored.reserveCapacity(6)
        for i in 0..<6 {
            let base = i * 3
            guard mesh.rgb.count >= base + 3 else { continue }
            let hsl = Self.rgbToHSL(
                r: Double(mesh.rgb[base]) / 255.0,
                g: Double(mesh.rgb[base + 1]) / 255.0,
                b: Double(mesh.rgb[base + 2]) / 255.0
            )
            scored.append((i, hsl.s, hsl.h, hsl.l))
        }
        scored.sort { $0.sat > $1.sat }
        let pIdx = scored.first?.index ?? 0
        let sIdx = scored.first(where: { cand in
            guard let first = scored.first else { return false }
            let diff = abs(cand.h - first.h)
            return min(diff, 360.0 - diff) >= 22.0
        })?.index ?? (scored.dropFirst().first?.index ?? 1)
        let tIdx = scored.last?.index ?? 4

        let deepBase = meshSwatchColor(
            mesh,
            index: tIdx,
            lightTarget: 0.22,
            maxLuminance: AmbientBackdropLuminanceGuard.deepBaseMaxLuminance
        )
        let primaryAccent = meshSwatchColor(mesh, index: pIdx, lightTarget: 0.50)
        let secondaryAccent = meshSwatchColor(mesh, index: sIdx, lightTarget: 0.46)
        let tertiary = meshSwatchColor(mesh, index: 3, lightTarget: 0.34)
        return (deepBase, primaryAccent, secondaryAccent, tertiary)
    }

    private func meshSwatchColor(
        _ mesh: PrismFlowMesh,
        index: Int,
        lightTarget: Double,
        maxLuminance: Double = AmbientBackdropLuminanceGuard.accentOrbMaxLuminance
    ) -> Color {
        let base = index * 3
        guard mesh.rgb.count >= base + 3 else { return mesh.restingSurfaceColor }
        let r = Double(mesh.rgb[base]) / 255.0
        let g = Double(mesh.rgb[base + 1]) / 255.0
        let b = Double(mesh.rgb[base + 2]) / 255.0
        return Self.vibrantJewelColor(r: r, g: g, b: b, lightTarget: lightTarget, maxLuminance: maxLuminance)
    }

    private static func vibrantJewelColor(
        r: Double,
        g: Double,
        b: Double,
        lightTarget: Double,
        maxLuminance: Double = AmbientBackdropLuminanceGuard.accentOrbMaxLuminance
    ) -> Color {
        let rgb = AmbientBackdropLuminanceGuard.jewelSwatchRGB(
            r: r,
            g: g,
            b: b,
            lightTarget: lightTarget,
            maxLuminance: maxLuminance
        )
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    private static func rgbToHSL(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let hi = max(r, max(g, b))
        let lo = min(r, min(g, b))
        let delta = hi - lo
        let l = (hi + lo) * 0.5
        guard delta >= 0.0001 else { return (0, 0, l) }
        let s = delta / max(1.0 - abs(2.0 * l - 1.0), 0.0001)
        var h: Double
        if hi == r {
            h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0) * 60.0
        } else if hi == g {
            h = ((b - r) / delta + 2.0) * 60.0
        } else {
            h = ((r - g) / delta + 4.0) * 60.0
        }
        if h < 0 { h += 360.0 }
        return (h, s, l)
    }
}

// MARK: - Editorial & Generated Placeholder Covers (1:1 Parity with AbstractCover & PrismGeneratedCover)

public struct AbstractCoverView: View {
    public let variant: Int

    public init(variant: Int = 0) {
        self.variant = variant
    }

    private var palette: (Color, Color, Color) {
        switch ((variant % 3) + 3) % 3 {
        case 1:
            return (Color(prismHex: 0x2B3D66), Color(prismHex: 0x111D31), Color(prismHex: 0x8BBCD0))
        case 2:
            return (Color(prismHex: 0x51384F), Color(prismHex: 0x26203B), Color(prismHex: 0xE09BAA))
        default:
            return (Color(prismHex: 0x3D3B69), Color(prismHex: 0x14192C), Color(prismHex: 0xA7A5EB))
        }
    }

    public var body: some View {
        let (c0, c1, c2) = palette
        // Lightweight GPU-composited SwiftUI gradients (zero per-cell CPU Canvas rasterization on 120Hz scroll!).
        ZStack {
            LinearGradient(
                colors: [c0, c1],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [c2.opacity(0.42), c2.opacity(0.14), .clear],
                center: UnitPoint(x: 0.74, y: 0.30),
                startRadius: 2,
                endRadius: 160
            )
        }
    }
}

public struct PrismGeneratedCoverView: View {
    public let identity: String
    public let subdued: Bool

    public init(identity: String, subdued: Bool = false) {
        self.identity = identity
        self.subdued = subdued
    }

    public var body: some View {
        let palette = PrismCoverPalette.identity(seed: identity)
        let ink = palette.colors.map(\.color)
        let dx = Double(prismStableHash(identity) % 79) / 100.0 + 0.1
        let alpha: Double = subdued ? 0.45 : 0.86
        ZStack {
            LinearGradient(
                colors: [
                    Color(prismHex: 0x303847),
                    ink[0].opacity(alpha),
                    ink[1].opacity(alpha),
                ],
                startPoint: UnitPoint(x: dx, y: 0),
                endPoint: UnitPoint(x: 1.0 - dx, y: 1.0)
            )
            RadialGradient(
                colors: [ink[2].opacity(subdued ? 0.19 : 0.48), .clear],
                center: UnitPoint(x: 0.78, y: 0.34),
                startRadius: 0,
                endRadius: 140
            )
        }
    }
}
