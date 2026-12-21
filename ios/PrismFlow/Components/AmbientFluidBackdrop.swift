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

// MARK: - Ambient Fluid Backdrop View (0% CPU GPU MeshGradient on iOS 18+, Background-Thread Raster on iOS 17)

public struct AmbientFluidBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @Environment(\.scenePhase) private var scenePhase

    public let mesh: PrismFlowMesh
    public let movingAllowed: Bool
    public let scrimAlpha: Double
    public let landscape: Bool

    @State private var previousMesh: PrismFlowMesh
    @State private var transitionStartDate: Date = .distantPast
    @State private var startDate: Date = Date()
    @State private var fallbackImage: CGImage?

    public init(
        mesh: PrismFlowMesh,
        movingAllowed: Bool = true,
        scrimAlpha: Double = 0.0,
        landscape: Bool = false
    ) {
        self.mesh = mesh
        self.movingAllowed = movingAllowed
        self.scrimAlpha = scrimAlpha
        self.landscape = landscape
        _previousMesh = State(initialValue: mesh)
    }

    private var isMoving: Bool {
        movingAllowed && animationsEnabled && !reduceMotion && scenePhase == .active
    }

    private static let meshTransitionDuration: Double = 0.65

    public var body: some View {
        ZStack {
            mesh.restingSurfaceColor

            if #available(iOS 18.0, *) {
                // Single continuous GPU MeshGradient TimelineView (paused when !isMoving) so
                // pull-down gestures and .opening -> .open NEVER jump the fluid phase back to 0!
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isMoving)) { timeline in
                    let elapsed = Float(max(0, timeline.date.timeIntervalSince(startDate)))
                    let activeMesh = isMoving
                        ? blendedMesh(from: previousMesh, to: mesh, at: timeline.date)
                        : mesh
                    gpuFluidMesh(mesh: activeMesh, seconds: elapsed)
                }
            } else {
                // iOS 17 fallback: rasterized strictly OFF the main thread via background Task.detached.
                if let fallbackImage {
                    Color.clear
                        .overlay {
                            Image(decorative: fallbackImage, scale: 1.0, orientation: .up)
                                .resizable()
                                .interpolation(.medium)
                                .scaledToFill()
                        }
                        .clipped()
                }
            }

            // Adaptive contrast guard scrim driven by peak luminance across all 6 swatches:
            // opens vibrant cover colors behind artwork while ramping smoothly from y=0.48 through Title,
            // Artist, and transport controls so white text always meets >= 4.5:1 WCAG AA contrast!
            let brightFactor = min(max((mesh.maxSwatchLuminance - 0.30) / 0.42, 0.0), 1.0)
            let topScrim = 0.22 + brightFactor * 0.18
            let titleScrim = 0.26 + brightFactor * 0.24
            let bottomMidScrim = 0.46 + brightFactor * 0.24
            let bottomEdgeScrim = 0.58 + brightFactor * 0.22
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(topScrim), location: 0.0),
                    .init(color: Color.black.opacity(topScrim * 0.45), location: 0.11),
                    .init(color: .clear, location: 0.24),
                    .init(color: .clear, location: 0.48),
                    .init(color: Color.black.opacity(titleScrim), location: 0.62),
                    .init(color: Color.black.opacity(bottomMidScrim), location: 0.76),
                    .init(color: Color.black.opacity(bottomEdgeScrim), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Continuous horizontal pager dimming (0 -> 0.50 for Lyrics, 0 -> 0.38 for Queue).
            if scrimAlpha > 0.005 {
                Color.black.opacity(min(max(scrimAlpha, 0), 0.85))
            }
        }
        .ignoresSafeArea()
        .onChange(of: mesh) { oldValue, _ in
            // Capture the currently displayed mid-blend mesh so rapid track skips never snap!
            let now = Date()
            previousMesh = isMoving ? blendedMesh(from: previousMesh, to: oldValue, at: now) : oldValue
            transitionStartDate = now
        }
        .task(id: "\(mesh.rgb.prefix(6).map { Int($0) })|\(landscape)|\(isMoving)") {
            if #available(iOS 18.0, *) {
                return
            }
            let currentMesh = mesh
            let isLandscape = landscape
            let moving = isMoving
            let width = isLandscape ? 64 : 44
            let height = isLandscape ? 44 : 64
            let initial = await Task.detached(priority: .utility) {
                let r = PrismOrganicFieldRaster(width: width, height: height)
                return r.renderCGImage(seconds: 0, mesh: currentMesh)
            }.value
            if !Task.isCancelled, let initial {
                fallbackImage = initial
            }
            guard moving else { return }
            let baseDate = startDate
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 83_000_000) // ~12fps strictly off-main-thread on iOS 17
                if Task.isCancelled { break }
                let secs = Float(max(0, Date().timeIntervalSince(baseDate)))
                let frame = await Task.detached(priority: .utility) {
                    let r = PrismOrganicFieldRaster(width: width, height: height)
                    return r.renderCGImage(seconds: secs, mesh: currentMesh)
                }.value
                if !Task.isCancelled, let frame {
                    fallbackImage = frame
                }
            }
        }
    }

    @available(iOS 18.0, *)
    private func gpuFluidMesh(mesh: PrismFlowMesh, seconds: Float) -> some View {
        let t = Double(seconds)
        let c0 = meshSwatchColor(mesh, index: 0, lightTarget: 0.44)
        let c1 = meshSwatchColor(mesh, index: 1, lightTarget: 0.50)
        let c2 = meshSwatchColor(mesh, index: 2, lightTarget: 0.42)
        let c3 = meshSwatchColor(mesh, index: 3, lightTarget: 0.34)
        let c4 = meshSwatchColor(mesh, index: 4, lightTarget: 0.38)
        let c5 = meshSwatchColor(mesh, index: 5, lightTarget: 0.30)

        let m0 = blendSwatchColor(mesh, a: 0, b: 3, lightTarget: 0.48)
        let m1 = blendSwatchColor(mesh, a: 1, b: 4, lightTarget: 0.54)
        let m2 = blendSwatchColor(mesh, a: 2, b: 5, lightTarget: 0.46)

        let dx1 = Float(sin(t * 0.31) * 0.09)
        let dy1 = Float(cos(t * 0.27) * 0.08)
        let dx2 = Float(cos(t * 0.23 + 1.1) * 0.11)
        let dy2 = Float(sin(t * 0.29 + 0.7) * 0.09)

        return MeshGradient(
            width: 3,
            height: 3,
            points: [
                SIMD2<Float>(0.0, 0.0),
                SIMD2<Float>(0.5 + dx1 * 0.5, 0.0),
                SIMD2<Float>(1.0, 0.0),
                SIMD2<Float>(0.0, 0.48 + dy1 * 0.5),
                SIMD2<Float>(0.5 + dx2, 0.48 + dy2),
                SIMD2<Float>(1.0, 0.52 - dy1 * 0.5),
                SIMD2<Float>(0.0, 1.0),
                SIMD2<Float>(0.5 - dx1 * 0.5, 1.0),
                SIMD2<Float>(1.0, 1.0),
            ],
            colors: [
                c0, c1, c2,
                m0, m1, m2,
                c3, c4, c5,
            ],
            smoothsColors: true
        )
    }

    private func blendedMesh(from start: PrismFlowMesh, to target: PrismFlowMesh, at date: Date) -> PrismFlowMesh {
        let progress = min(max(Float(date.timeIntervalSince(transitionStartDate) / Self.meshTransitionDuration), 0), 1)
        let eased = progress * progress * (3 - 2 * progress)
        return start.blend(with: target, t: eased)
    }

    private func meshSwatchColor(_ mesh: PrismFlowMesh, index: Int, lightTarget: Double) -> Color {
        let base = index * 3
        guard mesh.rgb.count >= base + 3 else { return mesh.restingSurfaceColor }
        let r = Double(mesh.rgb[base]) / 255.0
        let g = Double(mesh.rgb[base + 1]) / 255.0
        let b = Double(mesh.rgb[base + 2]) / 255.0
        return Self.vibrantJewelColor(r: r, g: g, b: b, lightTarget: lightTarget)
    }

    /// Interpolates two swatches in shortest-arc HSL hue space instead of linear RGB averaging
    /// so complementary cover colors (e.g. cyan + orange) NEVER cancel out into muddy gray!
    private func blendSwatchColor(_ mesh: PrismFlowMesh, a: Int, b: Int, lightTarget: Double) -> Color {
        let ba = a * 3
        let bb = b * 3
        guard mesh.rgb.count >= max(ba, bb) + 3 else { return mesh.restingSurfaceColor }
        let hslA = Self.rgbToHSL(
            r: Double(mesh.rgb[ba]) / 255.0,
            g: Double(mesh.rgb[ba + 1]) / 255.0,
            b: Double(mesh.rgb[ba + 2]) / 255.0
        )
        let hslB = Self.rgbToHSL(
            r: Double(mesh.rgb[bb]) / 255.0,
            g: Double(mesh.rgb[bb + 1]) / 255.0,
            b: Double(mesh.rgb[bb + 2]) / 255.0
        )

        let blendedH: Double
        if hslA.s < 0.08 && hslB.s < 0.08 {
            blendedH = hslA.h
        } else if hslA.s < 0.08 {
            blendedH = hslB.h
        } else if hslB.s < 0.08 {
            blendedH = hslA.h
        } else {
            // Weight hue toward the richer swatch and follow shortest angular arc around the hue wheel.
            let weightB = hslB.s / max(hslA.s + hslB.s, 0.001)
            var deltaH = (hslB.h - hslA.h).truncatingRemainder(dividingBy: 360.0)
            if deltaH > 180.0 { deltaH -= 360.0 }
            if deltaH < -180.0 { deltaH += 360.0 }
            var h = (hslA.h + deltaH * weightB).truncatingRemainder(dividingBy: 360.0)
            if h < 0 { h += 360.0 }
            blendedH = h
        }

        // Preserve dominant saturation instead of averaging chroma downward.
        let combinedS = max(max(hslA.s, hslB.s) * 0.88, (hslA.s + hslB.s) * 0.5)
        let combinedL = (hslA.l + hslB.l) * 0.5
        return Self.jewelColorFromHSL(h: blendedH, s: combinedS, l: combinedL, lightTarget: lightTarget)
    }

    /// Lifts chromatic saturation into luminous jewel tones while preserving monochrome/B&W covers
    /// and compressing overly bright highlights so FullPlay feels vibrant (never muddy gray!).
    private static func vibrantJewelColor(r: Double, g: Double, b: Double, lightTarget: Double) -> Color {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        return jewelColorFromHSL(h: hsl.h, s: hsl.s, l: hsl.l, lightTarget: lightTarget)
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

    private static func jewelColorFromHSL(h: Double, s: Double, l: Double, lightTarget: Double) -> Color {
        // Lift chromatic swatches (s >= 0.09) by +0.16..+0.24 up to 0.92; keep true grayscale neutral.
        let boostedS: Double = s >= 0.09 ? min(0.92, s + 0.22 * (1.0 - s * 0.35)) : s * 0.85
        // Gently pull lightness toward rich luminous jewel-tone band (0.16..0.54) without flattening contrast.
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
        // Cap perceptual luminance at 0.46 so bright yellow/lime/cyan/white hues preserve
        // jewel-tone saturation without washing out white FullPlay typography.
        let lum = 0.2126 * rr + 0.7152 * gg + 0.0722 * bb
        if lum > 0.46 {
            let scale = 0.46 / lum
            rr *= scale
            gg *= scale
            bb *= scale
        }
        return Color(red: rr, green: gg, blue: bb)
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
        Canvas { context, size in
            let (c0, c1, c2) = palette
            let rect = CGRect(origin: .zero, size: size)
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [c0, c1]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: size.height)
                )
            )
            let center = CGPoint(x: size.width * 0.74, y: size.height * 0.30)
            let radius = min(size.width, size.height) * 0.67
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(
                    Gradient(colors: [c2.opacity(0.41), .clear]),
                    center: center,
                    startRadius: 0,
                    endRadius: radius
                )
            )
            for i in 1...11 {
                let r = radius * (0.16 + Double(i) * 0.083)
                let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                context.stroke(ring, with: .color(c2.opacity(max(0.02, 0.22 - Double(i) * 0.013))), lineWidth: 0.8)
            }
            let dotR = min(size.width, size.height) * 0.032
            let dot = Path(ellipseIn: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
            context.fill(dot, with: .color(c2.opacity(0.68)))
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
        let dx = Double(prismStableHash(identity) % 79) / 100.0 + 0.1
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let ink = palette.colors.map(\.color)
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(prismHex: 0x303847),
                        ink[0].opacity(subdued ? 0.45 : 0.86),
                        ink[1].opacity(subdued ? 0.45 : 0.86),
                    ]),
                    startPoint: CGPoint(x: dx * size.width, y: 0),
                    endPoint: CGPoint(x: (1 - dx) * size.width, y: size.height)
                )
            )
            let center = CGPoint(x: size.width * 0.78, y: size.height * 0.34)
            let radius = max(size.width, size.height) * 0.65
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(
                    Gradient(colors: [ink[2].opacity(subdued ? 0.19 : 0.48), .clear]),
                    center: center,
                    startRadius: 0,
                    endRadius: radius
                )
            )
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(colors: [.clear, Color(prismHex: 0x080A12, alpha: 0.16), .clear]),
                    startPoint: CGPoint(x: 0, y: size.height * 0.10),
                    endPoint: CGPoint(x: size.width * 0.82, y: size.height * 0.89)
                )
            )
        }
    }
}
