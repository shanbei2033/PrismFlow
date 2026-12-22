import SwiftUI

// MARK: - Liquid Glass Semantics (Apple HIG Two-Layer Discipline)

/// Liquid Glass belongs strictly on the floating functional layer (Dock, Tab Bar,
/// floating controls, and media playback controls) — never on content cards or list rows.
public enum PrismGlassKind: Sendable {
    case player
    case navigation
    case control
    case mediaOverlay
}

public enum PrismGlassRendererStatus: Sendable, Equatable {
    case off
    case nativeLiquidGlass
    case translucentFallback
    case reducedTransparency

    public var localizedDescription: String {
        switch self {
        case .off:
            return PrismL10n.tr("已关闭 · 使用普通底栏", "Off · Plain bars")
        case .nativeLiquidGlass:
            return PrismL10n.tr("已启用 · 系统原生 Liquid Glass", "Enabled · Native iOS Liquid Glass")
        case .translucentFallback:
            return PrismL10n.tr("已启用 · 透明折射材质", "Enabled · Translucent specular material")
        case .reducedTransparency:
            return PrismL10n.tr("兼容样式 · 系统已降低透明度", "Compatibility · Reduce Transparency is enabled")
        }
    }

    public static var isNativeLiquidGlassAvailable: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    public static func resolve(enabled: Bool, reduceTransparency: Bool) -> PrismGlassRendererStatus {
        guard enabled else { return .off }
        if reduceTransparency { return .reducedTransparency }
        return isNativeLiquidGlassAvailable ? .nativeLiquidGlass : .translucentFallback
    }
}

/// Deterministic, Sendable styling metrics shared across native iOS 26 Liquid Glass and iOS 17/18 fallbacks.
public enum PrismLiquidGlassStyle: Sendable {
    public enum MediaOverlaySurfaceStyle: Sendable, Equatable {
        case nativeLiquidGlass
        case opticalFallback
        /// Plan A Glass-OFF surface: airy translucent white-tinted optical disc with directional white Fresnel rim (NO black fill!).
        case planATranslucentDisc
        /// Accessibility Reduce Transparency surface: opaque dark high-contrast surface for WCAG compliance.
        case reducedTransparencyOpaque
    }

    public struct RimSpec: Sendable, Equatable {
        public let topOpacity: Double
        public let bottomOpacity: Double
        public let lineWidth: CGFloat

        public init(topOpacity: Double, bottomOpacity: Double, lineWidth: CGFloat) {
            self.topOpacity = topOpacity
            self.bottomOpacity = bottomOpacity
            self.lineWidth = lineWidth
        }
    }

    public struct MediaOverlayPlainDiscSpec: Sendable, Equatable {
        public let fillWhiteOpacity: Double
        public let rim: RimSpec

        public init(fillWhiteOpacity: Double, rim: RimSpec) {
            self.fillWhiteOpacity = fillWhiteOpacity
            self.rim = rim
        }
    }

    /// Resolves the deterministic `.mediaOverlay` rendering mode across Liquid Glass ON/OFF and Reduce Transparency.
    public static func mediaOverlaySurfaceStyle(
        glassEnabled: Bool,
        reduceTransparency: Bool,
        nativeLiquidGlassAvailable: Bool = PrismGlassRendererStatus.isNativeLiquidGlassAvailable
    ) -> MediaOverlaySurfaceStyle {
        if reduceTransparency {
            return .reducedTransparencyOpaque
        }
        guard glassEnabled else {
            return .planATranslucentDisc
        }
        return nativeLiquidGlassAvailable ? .nativeLiquidGlass : .opticalFallback
    }

    /// Plan A Glass-OFF optical disc tokens for `.mediaOverlay` buttons when `!isGlassActive && !reduceTransparency`:
    /// airy white-tinted translucent disc (`0.14` / `0.24` HC) + crisp directional white Fresnel rim (`0.44 -> 0.16` / `0.85 -> 0.35` HC),
    /// strictly zero black fill!
    public static func mediaOverlayPlainDiscSpec(highContrast: Bool) -> MediaOverlayPlainDiscSpec {
        MediaOverlayPlainDiscSpec(
            fillWhiteOpacity: highContrast ? 0.24 : 0.14,
            rim: RimSpec(
                topOpacity: highContrast ? 0.85 : 0.44,
                bottomOpacity: highContrast ? 0.35 : 0.16,
                lineWidth: highContrast ? 1.15 : 0.75
            )
        )
    }

    /// Bright directional Fresnel specular rim for `.mediaOverlay` controls so circular buttons stay
    /// crisp and legible even over pale/white album covers (e.g., snow/B&W artwork) without darkening glass.
    public static func mediaOverlayRim(highContrast: Bool) -> RimSpec {
        RimSpec(
            topOpacity: highContrast ? 0.85 : 0.42,
            bottomOpacity: highContrast ? 0.35 : 0.14,
            lineWidth: highContrast ? 1.15 : 0.75
        )
    }

    /// Returns whether `.interactive()` glass touch physics should be enabled under accessibility settings.
    public static func usesInteractiveGlass(interactive: Bool, reduceMotion: Bool) -> Bool {
        interactive && !reduceMotion
    }
}

// MARK: - Liquid Glass Surface Modifier

public struct PrismLiquidGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLiquidGlassEnabled) private var envGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private let shape: S
    private let kind: PrismGlassKind
    private let interactive: Bool
    private let tint: Color?
    private let overrideEnabled: Bool?

    public init(
        in shape: S,
        kind: PrismGlassKind = .control,
        interactive: Bool = false,
        tint: Color? = nil,
        enabled: Bool? = nil
    ) {
        self.shape = shape
        self.kind = kind
        self.interactive = interactive
        self.tint = tint
        self.overrideEnabled = enabled
    }

    private var isGlassActive: Bool {
        overrideEnabled ?? envGlassEnabled
    }

    public func body(content: Content) -> some View {
        let dark = colorScheme == .dark || kind == .mediaOverlay
        let highContrast = contrast == .increased

        if kind == .mediaOverlay {
            // Native iOS 26 `.glassEffect(.clear.interactive(), in: shape)` for FullPlay media overlay buttons
            // (applied strictly inside `.background` on `Color.clear` BEHIND the crisp white SF Symbol so
            // icons stay razor-sharp!), honoring Reduce Transparency, Reduce Motion, Increase Contrast, and iOS 17/18!
            if reduceTransparency {
                let fillColor = reducedTransparencyBackground(dark: true)
                let rimColor = Color.white.opacity(highContrast ? 0.65 : 0.34)
                content
                    .background(fillColor, in: shape)
                    .overlay(shape.strokeBorder(rimColor, lineWidth: highContrast ? 1.25 : 0.85))
            } else if !isGlassActive {
                // Plan A Glass-OFF surface: airy translucent white-tinted optical disc with crisp directional
                // white Fresnel rim — strictly NO ugly solid black circle!
                let spec = PrismLiquidGlassStyle.mediaOverlayPlainDiscSpec(highContrast: highContrast)
                let fillColor = tint ?? Color.white.opacity(spec.fillWhiteOpacity)
                content
                    .background(fillColor, in: shape)
                    .overlay(
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(spec.rim.topOpacity),
                                    Color.white.opacity(spec.rim.bottomOpacity),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: spec.rim.lineWidth
                        )
                    )
            } else {
                #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    nativeLiquidGlassBody(content: content, highContrast: highContrast)
                } else {
                    mediaOverlayOpticalFallback(content: content, shape: shape, highContrast: highContrast)
                }
                #else
                mediaOverlayOpticalFallback(content: content, shape: shape, highContrast: highContrast)
                #endif
            }
        } else if !isGlassActive {
            content
                .background(plainBackground(dark: dark), in: shape)
                .overlay(
                    shape.strokeBorder(
                        colors.outlineVariant.opacity(highContrast ? 0.9 : 0.45),
                        lineWidth: highContrast ? 1.0 : 0.5
                    )
                )
                .shadow(
                    color: Color.black.opacity(dark ? 0.28 : 0.10),
                    radius: kind == .player ? 10 : 6,
                    x: 0,
                    y: kind == .player ? 4 : 2
                )
        } else if reduceTransparency {
            content
                .background(reducedTransparencyBackground(dark: dark), in: shape)
                .overlay(
                    shape.strokeBorder(
                        (dark ? Color.white : Color.black).opacity(highContrast ? 0.42 : 0.20),
                        lineWidth: highContrast ? 1.25 : 0.75
                    )
                )
                .shadow(
                    color: Color.black.opacity(dark ? 0.34 : 0.14),
                    radius: 8,
                    x: 0,
                    y: 3
                )
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                nativeLiquidGlassBody(content: content, highContrast: highContrast)
            } else {
                fallbackGlassBody(content: content, dark: dark, highContrast: highContrast)
            }
            #else
            fallbackGlassBody(content: content, dark: dark, highContrast: highContrast)
            #endif
        }
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeLiquidGlassBody(content: Content, highContrast: Bool) -> some View {
        let baseGlass: Glass = (kind == .mediaOverlay) ? .clear : .regular
        let tintedGlass: Glass = if let tint {
            baseGlass.tint(tint)
        } else {
            baseGlass
        }
        let configuredGlass: Glass = PrismLiquidGlassStyle.usesInteractiveGlass(
            interactive: interactive,
            reduceMotion: reduceMotion
        )
            ? tintedGlass.interactive()
            : tintedGlass

        if kind == .mediaOverlay {
            let rim = PrismLiquidGlassStyle.mediaOverlayRim(highContrast: highContrast)
            content
                .glassEffect(configuredGlass, in: shape)
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(rim.topOpacity),
                                Color.white.opacity(rim.bottomOpacity),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: rim.lineWidth
                    )
                )
        } else {
            content
                .glassEffect(configuredGlass, in: shape)
        }
    }
    #endif

    private func mediaOverlayOpticalFallback(content: Content, shape: S, highContrast: Bool) -> some View {
        let fillColor = Color.white.opacity(highContrast ? 0.24 : 0.14)
        let rim = PrismLiquidGlassStyle.mediaOverlayRim(highContrast: highContrast)
        return content
            .background {
                ZStack {
                    shape.fill(AnyShapeStyle(.ultraThinMaterial))
                    shape.fill(fillColor)
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(rim.topOpacity),
                            Color.white.opacity(rim.bottomOpacity),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: rim.lineWidth
                )
            )
    }

    private func fallbackGlassBody(content: Content, dark: Bool, highContrast: Bool) -> some View {
        let topRimOpacity: Double = {
            if kind == .mediaOverlay { return highContrast ? 0.55 : 0.34 }
            if dark { return highContrast ? 0.42 : 0.24 }
            return highContrast ? 0.95 : 0.88
        }()
        let bottomRimOpacity: Double = {
            if kind == .mediaOverlay { return 0.10 }
            return dark ? 0.06 : 0.11
        }()
        let tintOpacity: Double = {
            switch kind {
            case .mediaOverlay: return 0.20
            case .player: return dark ? 0.54 : 0.72
            case .navigation: return dark ? 0.62 : 0.78
            case .control: return dark ? 0.48 : 0.68
            }
        }()

        let baseTintColor: Color = tint ?? (dark ? Color(prismHex: 0x10131C) : Color.white)
        let shoulderAlpha = dark ? tintOpacity * 0.62 : tintOpacity * 0.68

        return content
            .background {
                ZStack {
                    shape.fill(kind == .navigation ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(.ultraThinMaterial))
                    shape.fill(
                        LinearGradient(
                            stops: [
                                .init(color: baseTintColor.opacity(shoulderAlpha), location: 0.0),
                                .init(color: baseTintColor.opacity(tintOpacity), location: 0.18),
                                .init(color: baseTintColor.opacity(tintOpacity), location: 0.82),
                                .init(color: baseTintColor.opacity(shoulderAlpha), location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    // Subtle top specular sheen for optical glass depth.
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(dark ? 0.13 : 0.48),
                                Color.clear,
                                Color.black.opacity(dark ? 0.08 : 0.03),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(topRimOpacity),
                            (dark ? Color.white : Color.black).opacity(bottomRimOpacity),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: highContrast ? 1.1 : 0.75
                )
            )
            .shadow(
                color: Color.black.opacity(dark ? 0.34 : 0.12),
                radius: kind == .player ? 16 : 10,
                x: 0,
                y: kind == .player ? 6 : 4
            )
    }

    private func plainBackground(dark: Bool) -> Color {
        if let tint { return tint }
        if kind == .mediaOverlay {
            return Color.white.opacity(PrismLiquidGlassStyle.mediaOverlayPlainDiscSpec(highContrast: false).fillWhiteOpacity)
        }
        return dark ? PrismPaletteColors.dark.plainBarSurface : PrismPaletteColors.light.plainBarSurface
    }

    private func reducedTransparencyBackground(dark: Bool) -> Color {
        if let tint { return tint }
        if kind == .mediaOverlay {
            return Color(prismHex: 0x161822)
        }
        return dark ? PrismPaletteColors.dark.surfaceVariant : PrismPaletteColors.light.surface
    }
}

public extension View {
    /// Applies native iOS 26 Liquid Glass with a lush iOS 17/18 translucent specular fallback,
    /// honoring Reduce Transparency, Reduce Motion, Increase Contrast, and the in-app toggle.
    func prismLiquidGlass<S: InsettableShape>(
        in shape: S,
        kind: PrismGlassKind = .control,
        interactive: Bool = false,
        tint: Color? = nil,
        enabled: Bool? = nil
    ) -> some View {
        modifier(
            PrismLiquidGlassModifier(
                in: shape,
                kind: kind,
                interactive: interactive,
                tint: tint,
                enabled: enabled
            )
        )
    }

    /// Applies pure native iOS 26 `.glassEffect(.clear, in: shape)` optical refraction without `.interactive()`,
    /// designed for non-hit-tested moving refractive droplets (such as the Apple Music tab bar slider lens).
    func prismRefractiveClearLens<S: InsettableShape>(in shape: S) -> some View {
        modifier(PrismRefractiveClearLensModifier(in: shape))
    }
}

public struct PrismRefractiveClearLensModifier<S: InsettableShape>: ViewModifier {
    private let shape: S

    public init(in shape: S) {
        self.shape = shape
    }

    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.glassEffect(.clear, in: shape)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

// MARK: - GlassEffectContainer Wrapper (Prevents Glass-on-Glass Stacking)

public struct PrismGlassContainer<Content: View>: View {
    @Environment(\.prismLiquidGlassEnabled) private var glassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let spacing: CGFloat
    private let content: Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), glassEnabled, !reduceTransparency {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

// MARK: - Press Feedback Button Style (Apple HIG Buttons > Best Practices)

public struct PrismPressScaleButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let pressedScale: CGFloat

    public init(pressedScale: CGFloat = 0.94) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.78),
                value: configuration.isPressed
            )
    }
}
