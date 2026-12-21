import SwiftUI

// MARK: - Localization & Formatting

public enum PrismL10n {
    /// Cached once at process startup so high-frequency 120Hz `body` evaluations never hit
    /// `Locale.preferredLanguages` (CF mutex + NSArray bridging) on every string lookup.
    public static let isChinese: Bool = {
        guard let preferred = Locale.preferredLanguages.first else { return false }
        return preferred.lowercased().hasPrefix("zh")
    }()

    public static func tr(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }
}

public func prismFormatDuration(_ ms: Int64) -> String {
    let sec = max(0, ms) / 1000
    let seconds = sec % 60
    let minutes = (sec / 60) % 60
    let hours = sec / 3600
    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%d:%02d", minutes, seconds)
}

// MARK: - Color Hex Helper

public extension Color {
    init(prismHex hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// MARK: - Semantic Color Palette (1:1 Parity with Android PrismNativeApp)

public struct PrismPaletteColors: Sendable {
    public let primary: Color
    public let onPrimary: Color
    public let primaryContainer: Color
    public let onPrimaryContainer: Color
    public let background: Color
    public let onBackground: Color
    public let surface: Color
    public let onSurface: Color
    public let surfaceVariant: Color
    public let onSurfaceVariant: Color
    public let outlineVariant: Color
    public let error: Color
    public let plainBarSurface: Color
    public let isDark: Bool

    public static let dark = PrismPaletteColors(
        primary: Color(prismHex: 0xB8B3FF),
        onPrimary: Color(prismHex: 0x201D45),
        primaryContainer: Color(prismHex: 0x39395E),
        onPrimaryContainer: Color(prismHex: 0xF1EFFF),
        background: Color(prismHex: 0x0E1017),
        onBackground: Color(prismHex: 0xF7F7FC),
        surface: Color(prismHex: 0x141721),
        onSurface: Color(prismHex: 0xF7F7FC),
        surfaceVariant: Color(prismHex: 0x1D202A),
        onSurfaceVariant: Color(prismHex: 0xBCBDCC),
        outlineVariant: Color(prismHex: 0x343847),
        error: Color(prismHex: 0xFFABAA),
        plainBarSurface: Color(prismHex: 0x171922),
        isDark: true
    )

    public static let light = PrismPaletteColors(
        primary: Color(prismHex: 0x575398),
        onPrimary: .white,
        primaryContainer: Color(prismHex: 0xE5E2FF),
        onPrimaryContainer: Color(prismHex: 0x27244C),
        background: Color(prismHex: 0xF8F8FE),
        onBackground: Color(prismHex: 0x1C1E29),
        surface: .white,
        onSurface: Color(prismHex: 0x1C1E29),
        surfaceVariant: Color(prismHex: 0xEAEAF5),
        onSurfaceVariant: Color(prismHex: 0x595C71),
        outlineVariant: Color(prismHex: 0xD8D9E7),
        error: Color(prismHex: 0xAC262C),
        plainBarSurface: Color(prismHex: 0xF8F8FE),
        isDark: false
    )

    public static func forScheme(_ colorScheme: ColorScheme) -> PrismPaletteColors {
        colorScheme == .dark ? .dark : .light
    }
}

// MARK: - Full Play Contrast Guard (1:1 Parity with PrismFullPlayContrast.kt)

public enum PrismFullPlayContrast {
    public static let controlScrimAlpha: Double = 0.84
    public static let lyricsScrimAlpha: Double = 0.50
    public static let queueScrimAlpha: Double = 0.38
    public static let lyricActiveAlpha: Double = 1.0
    public static let lyricMinAlpha: Double = 0.46
    public static let translationAlphaFactor: Double = 0.82

    /// Upper-bound ambient luminance emitted by PrismOrganicFieldRaster after highlight compression.
    public static func organicCompressedLuminance(_ coverLuminance: Double) -> Double {
        let safe = min(max(coverLuminance, 0.0), 1.0)
        let compression = 0.76 / (1.0 + max(0.0, safe - 0.42) * 1.7)
        return min(max(safe * compression * compression, 0.0), 1.0)
    }

    public static func whiteInkContrastRatio(
        coverLuminance: Double,
        blackScrimAlpha: Double,
        foregroundAlpha: Double = 1.0
    ) -> Double {
        let safeCover = min(max(coverLuminance, 0.0), 1.0)
        let safeScrim = min(max(blackScrimAlpha, 0.0), 1.0)
        let safeFg = min(max(foregroundAlpha, 0.0), 1.0)
        let background = safeCover * (1.0 - safeScrim)
        let foreground = background * (1.0 - safeFg) + safeFg
        return (foreground + 0.05) / (background + 0.05)
    }
}

// MARK: - Layout Metrics

public enum PrismMetrics {
    public static let dockHeight: CGFloat = 64
    public static let navigationHeight: CGFloat = 64
    public static let chromeGap: CGFloat = 8
    /// Bottom padding from physical screen edge on Face ID iPhones (hugs the 13pt Home Indicator pill closely).
    public static let chromeBottomMarginFaceID: CGFloat = 17
    /// Bottom padding from physical screen edge on non-Home-Indicator devices.
    public static let chromeBottomMarginCompact: CGFloat = 10
    public static let chromeBottomMargin: CGFloat = 8
    public static let contentBelowChrome: CGFloat = 14
    public static let horizontalPadding: CGFloat = 20
    public static let minTapTarget: CGFloat = 44

    /// Total reserved bottom inset so scrollable content clears the floating Dock and Tab Bar
    /// comfortably across both Face ID and non-Home-Indicator devices.
    public static var bottomChromeClearance: CGFloat {
        dockHeight + navigationHeight + chromeGap + chromeBottomMarginCompact + contentBelowChrome
    }
}

// MARK: - Environment Keys

private struct PrismPaletteEnvironmentKey: EnvironmentKey {
    static let defaultValue: PrismPaletteColors = .dark
}

private struct PrismLiquidGlassEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

private struct PrismAnimationsEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

public extension EnvironmentValues {
    var prismColors: PrismPaletteColors {
        get { self[PrismPaletteEnvironmentKey.self] }
        set { self[PrismPaletteEnvironmentKey.self] = newValue }
    }

    var prismLiquidGlassEnabled: Bool {
        get { self[PrismLiquidGlassEnabledKey.self] }
        set { self[PrismLiquidGlassEnabledKey.self] = newValue }
    }

    var prismAnimationsEnabled: Bool {
        get { self[PrismAnimationsEnabledKey.self] }
        set { self[PrismAnimationsEnabledKey.self] = newValue }
    }
}
