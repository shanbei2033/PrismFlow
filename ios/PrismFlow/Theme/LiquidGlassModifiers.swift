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

    public static func resolve(enabled: Bool, reduceTransparency: Bool) -> PrismGlassRendererStatus {
        guard enabled else { return .off }
        if reduceTransparency { return .reducedTransparency }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return .nativeLiquidGlass
        }
        #endif
        return .translucentFallback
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
            if !isGlassActive || reduceTransparency {
                let fillColor = Color.black.opacity(reduceTransparency ? 0.68 : 0.56)
                let rimColor = Color.white.opacity(highContrast ? 0.55 : 0.28)
                content
                    .background(fillColor, in: shape)
                    .overlay(shape.strokeBorder(rimColor, lineWidth: highContrast ? 1.1 : 0.75))
            } else {
                #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    nativeLiquidGlassBody(content: content)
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
                nativeLiquidGlassBody(content: content)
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
    private func nativeLiquidGlassBody(content: Content) -> some View {
        let baseGlass: Glass = (kind == .mediaOverlay) ? .clear : .regular
        let tintedGlass: Glass = if let tint {
            baseGlass.tint(tint)
        } else {
            baseGlass
        }
        let configuredGlass: Glass = (interactive && !reduceMotion)
            ? tintedGlass.interactive()
            : tintedGlass

        content
            .glassEffect(configuredGlass, in: shape)
    }
    #endif

    private func mediaOverlayOpticalFallback(content: Content, shape: S, highContrast: Bool) -> some View {
        let fillColor = Color.white.opacity(highContrast ? 0.24 : 0.15)
        let rimColor = Color.white.opacity(highContrast ? 0.55 : 0.26)
        return content
            .background {
                ZStack {
                    shape.fill(AnyShapeStyle(.ultraThinMaterial))
                    shape.fill(fillColor)
                }
            }
            .overlay(shape.strokeBorder(rimColor, lineWidth: highContrast ? 1.1 : 0.75))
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
            return Color.black.opacity(0.62)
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
