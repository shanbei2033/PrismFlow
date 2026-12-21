import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Crisp Bouncy Press Feedback Style for Circular Glass Controls

#if canImport(UIKit)
@MainActor
private final class PrismLightImpactHapticEngine {
    static let shared = PrismLightImpactHapticEngine()
    private let generator = UIImpactFeedbackGenerator(style: .light)

    private init() {}

    func fire() {
        generator.impactOccurred()
        generator.prepare()
    }
}
#endif

/// Snappy iOS spring-rebound button style for circular Liquid Glass controls (FullPlay Back, More,
/// Prev, Next): compresses crisply (`0.86`) on press and rebounds visibly (`dampingFraction: 0.52`)
/// with a light impact haptic while honoring Reduce Motion.
public struct PrismBouncyPressButtonStyle: ButtonStyle {
    public let pressedScale: CGFloat
    public let response: Double
    public let dampingFraction: Double
    public let hapticEnabled: Bool

    public init(
        pressedScale: CGFloat = 0.86,
        response: Double = 0.26,
        dampingFraction: Double = 0.52,
        hapticEnabled: Bool = true
    ) {
        self.pressedScale = pressedScale
        self.response = response
        self.dampingFraction = dampingFraction
        self.hapticEnabled = hapticEnabled
    }

    public func makeBody(configuration: Configuration) -> some View {
        PrismBouncyPressBody(
            configuration: configuration,
            pressedScale: pressedScale,
            response: response,
            dampingFraction: dampingFraction,
            hapticEnabled: hapticEnabled
        )
    }
}

private struct PrismBouncyPressBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let configuration: ButtonStyleConfiguration
    let pressedScale: CGFloat
    let response: Double
    let dampingFraction: Double
    let hapticEnabled: Bool

    var body: some View {
        let pressAnimation: Animation = .spring(response: max(response * 0.62, 0.14), dampingFraction: 0.72)
        let releaseAnimation: Animation = .spring(response: response, dampingFraction: dampingFraction)
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(
                reduceMotion ? nil : (configuration.isPressed ? pressAnimation : releaseAnimation),
                value: configuration.isPressed
            )
            .onChange(of: configuration.isPressed) { _, isPressed in
                if isPressed && hapticEnabled {
                    #if canImport(UIKit)
                    PrismLightImpactHapticEngine.shared.fire()
                    #endif
                }
            }
    }
}

// MARK: - Floating Liquid Glass Icon Button (Apple HIG >= 44x44 pt hit region)

public struct PrismGlassIconButton: View {
    @Environment(\.prismColors) private var colors

    public let systemName: String
    public let accessibilityLabel: String
    public let tint: Color?
    public let useGlass: Bool
    public let activateNativeGlass: Bool
    public let glassKind: PrismGlassKind
    public let isEnabled: Bool
    public let size: CGFloat
    public let iconSize: CGFloat
    public let action: () -> Void

    public init(
        systemName: String,
        accessibilityLabel: String,
        tint: Color? = nil,
        useGlass: Bool = false,
        activateNativeGlass: Bool = true,
        glassKind: PrismGlassKind = .control,
        isEnabled: Bool = true,
        size: CGFloat = PrismMetrics.minTapTarget,
        iconSize: CGFloat = 19,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.accessibilityLabel = accessibilityLabel
        self.tint = tint
        self.useGlass = useGlass
        self.activateNativeGlass = activateNativeGlass
        self.glassKind = glassKind
        self.isEnabled = isEnabled
        self.size = max(size, PrismMetrics.minTapTarget)
        self.iconSize = iconSize
        self.action = action
    }

    public var body: some View {
        let fg = tint ?? colors.onSurface
        let isProminentGlassControl = useGlass || glassKind == .mediaOverlay
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isEnabled ? fg : fg.opacity(0.34))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .modifier(ConditionalGlassCircleModifier(useGlass: useGlass, activateNativeGlass: activateNativeGlass, kind: glassKind))
        }
        .buttonStyle(
            PrismBouncyPressButtonStyle(
                pressedScale: isProminentGlassControl ? 0.86 : 0.88,
                response: 0.26,
                dampingFraction: isProminentGlassControl ? 0.52 : 0.58,
                hapticEnabled: isProminentGlassControl
            )
        )
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Deterministic surface resolution for `PrismGlassIconButton` so Frame-0 native `.mediaOverlay` glass
/// mounts stably without runtime view-tree swaps, while scrolling content cards (`activateNativeGlass == false`)
/// render a clean optical clear disc with zero scrolling `CABackdropLayer`.
public enum PrismGlassCircleSurfaceMode: Sendable, Equatable {
    case none
    case opticalClearDisc
    case nativeOrFallbackGlass

    public static func resolve(
        useGlass: Bool,
        activateNativeGlass: Bool,
        kind: PrismGlassKind,
        glassEnabled: Bool,
        reduceTransparency: Bool
    ) -> PrismGlassCircleSurfaceMode {
        guard useGlass else { return .none }
        if kind == .mediaOverlay, !activateNativeGlass, glassEnabled, !reduceTransparency {
            return .opticalClearDisc
        }
        return .nativeOrFallbackGlass
    }
}

private struct ConditionalGlassCircleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.prismLiquidGlassEnabled) private var glassEnabled
    @Environment(\.colorSchemeContrast) private var contrast

    let useGlass: Bool
    let activateNativeGlass: Bool
    let kind: PrismGlassKind

    func body(content: Content) -> some View {
        let mode = PrismGlassCircleSurfaceMode.resolve(
            useGlass: useGlass,
            activateNativeGlass: activateNativeGlass,
            kind: kind,
            glassEnabled: glassEnabled,
            reduceTransparency: reduceTransparency
        )
        switch mode {
        case .none:
            content
        case .opticalClearDisc:
            let highContrast = contrast == .increased
            content.background {
                // Scrolling content-card optical disc (e.g., Trends hero Play button):
                // zero scrolling CABackdropLayer per Apple HIG, crisp white symbol legibility over bright art.
                Circle()
                    .fill(Color.black.opacity(highContrast ? 0.34 : 0.22))
                    .overlay(
                        Circle().fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.16), Color.white.opacity(0.03)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    )
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(highContrast ? 0.78 : 0.46),
                                    Color.white.opacity(highContrast ? 0.28 : 0.14),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: highContrast ? 1.1 : 0.75
                        )
                    )
                    .allowsHitTesting(false)
            }
        case .nativeOrFallbackGlass:
            content.background {
                Color.clear
                    .prismLiquidGlass(in: Circle(), kind: kind, interactive: true)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Floating Liquid Glass Pill Button

public struct PrismGlassPillButton: View {
    @Environment(\.prismColors) private var colors

    public let title: String
    public let systemName: String?
    public let prominent: Bool
    public let useGlass: Bool
    public let action: () -> Void

    public init(
        title: String,
        systemName: String? = nil,
        prominent: Bool = false,
        useGlass: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemName = systemName
        self.prominent = prominent
        self.useGlass = useGlass
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(prominent ? colors.onPrimary : colors.onPrimaryContainer)
            .padding(.horizontal, 14)
            .frame(minHeight: 38)
            .background {
                if !useGlass {
                    Capsule(style: .continuous)
                        .fill(prominent ? colors.primary : colors.primaryContainer)
                }
            }
            .modifier(ConditionalGlassCapsuleModifier(
                useGlass: useGlass,
                tint: prominent ? colors.primary : nil
            ))
        }
        .buttonStyle(PrismPressScaleButtonStyle())
    }
}

private struct ConditionalGlassCapsuleModifier: ViewModifier {
    let useGlass: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if useGlass {
            content.prismLiquidGlass(in: Capsule(style: .continuous), kind: .control, interactive: true, tint: tint)
        } else {
            content
        }
    }
}

// MARK: - Apple Music Style Draggable Sliding Liquid Glass Bottom Tab Bar

/// Pure, deterministic 120Hz physics helper for the Apple Music-style Liquid Glass tab bar slider.
public enum PrismGlassSliderPhysics: Sendable {
    public struct Scale2D: Sendable, Equatable {
        public let x: CGFloat
        public let y: CGFloat

        public init(x: CGFloat, y: CGFloat) {
            self.x = x
            self.y = y
        }
    }

    /// Maximum horizontal organic stretch added to the refractive lens droplet during fast swipes.
    public static let maxDragStretch: CGFloat = 0.08
    /// Base scale for the elevated refractive droplet while finger-dragging across tabs.
    public static let dragBaseScaleX: CGFloat = 1.15
    public static let dragScaleY: CGFloat = 1.12
    /// Scale for the elevated refractive droplet during tap-to-switch spring flight.
    public static let glideScaleX: CGFloat = 1.09
    public static let glideScaleY: CGFloat = 1.07
    /// Frame-0 commit delay before launching tap-glide spring so the droplet visibly flies across slots (~10ms).
    public static let tapGlideLaunchDelayNs: UInt64 = 10_000_000
    /// Duration of the tap-to-switch refractive glide window (~280ms spring flight).
    public static let tapGlideDurationNs: UInt64 = 280_000_000
    /// Brief settle window when releasing a finger drag off-center so the droplet stays refractive until landed.
    public static let dragSettleDurationNs: UInt64 = 180_000_000

    /// Computes organic horizontal stretch strictly clamped to `0.0...0.08` from instantaneous drag speed
    /// (`pts / sec`) smoothed with an exponential moving average for jitter-free 120Hz ProMotion feel.
    public static func velocityStretch(
        deltaX: CGFloat,
        deltaTime: TimeInterval,
        previousStretch: CGFloat
    ) -> CGFloat {
        let safePrev = previousStretch.isFinite ? max(0, min(previousStretch, maxDragStretch)) : 0
        guard deltaTime > 0.0005, deltaTime < 0.25, deltaX.isFinite, deltaTime.isFinite else {
            return max(0, min(safePrev * 0.65, maxDragStretch))
        }
        let speedPtPerSec = abs(deltaX) / CGFloat(deltaTime)
        let normalized = max(0, min((speedPtPerSec - 120) / 1280, 1))
        let target = normalized * maxDragStretch
        let smoothed = safePrev * 0.55 + target * 0.45
        return max(0, min(smoothed, maxDragStretch))
    }

    /// Computes the elevated refractive droplet scale for the active interaction phase.
    public static func dropletScale(
        isDragging: Bool,
        isGliding: Bool,
        dragStretch: CGFloat,
        reduceMotion: Bool
    ) -> Scale2D {
        guard !reduceMotion else { return Scale2D(x: 1.0, y: 1.0) }
        let clampedStretch = dragStretch.isFinite ? max(0, min(dragStretch, maxDragStretch)) : 0
        if isDragging {
            return Scale2D(x: dragBaseScaleX + clampedStretch, y: dragScaleY)
        }
        if isGliding {
            return Scale2D(x: glideScaleX, y: glideScaleY)
        }
        return Scale2D(x: 1.0, y: 1.0)
    }

    /// Whether the elevated refractive lens droplet should mount above the 5 tab buttons.
    public static func shouldElevateRefractiveLens(
        isDragging: Bool,
        isGliding: Bool,
        glassEnabled: Bool,
        reduceTransparency: Bool
    ) -> Bool {
        glassEnabled && !reduceTransparency && (isDragging || isGliding)
    }

    /// Resolves the hovered tab slot index cleanly across any tab bar width.
    public static func slotIndex(
        forX x: CGFloat,
        horizontalInset: CGFloat,
        slotWidth: CGFloat,
        count: Int
    ) -> Int {
        guard count > 0, slotWidth > 0, x.isFinite else { return 0 }
        let raw = Int(floor((x - horizontalInset) / slotWidth))
        return min(max(raw, 0), count - 1)
    }
}

/// Resting crystalline glass capsule sitting BEHIND the crisp active tab icon/label:
/// - iOS 26+: ultra-clear crystalline caustic rim + delicate top optical specular (ZERO milky acrylic fog!).
/// - iOS 17/18 fallback: `.ultraThinMaterial` + bright refractive caustic rim + lift shadow during drag/glide.
/// - Reduce Transparency / Glass Off: clean opaque `primaryContainer` selection pill.
private struct PrismGlassSliderThumb: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLiquidGlassEnabled) private var glassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let isDragging: Bool
    let isGliding: Bool

    var body: some View {
        let shape = Capsule(style: .continuous)
        let dark = colorScheme == .dark
        let highContrast = contrast == .increased

        if !glassEnabled || reduceTransparency {
            shape
                .fill(colors.primaryContainer.opacity(highContrast ? 1.0 : 0.94))
                .overlay(
                    shape.strokeBorder(
                        (dark ? Color.white : Color.black).opacity(highContrast ? 0.55 : 0.18),
                        lineWidth: highContrast ? 1.25 : 0.75
                    )
                )
        } else if PrismGlassRendererStatus.isNativeLiquidGlassAvailable {
            crystallineRestingCapsule(shape: shape, dark: dark, highContrast: highContrast)
        } else {
            legacyMaterialFallbackCapsule(shape: shape, dark: dark, highContrast: highContrast)
        }
    }

    private func crystallineRestingCapsule(shape: Capsule, dark: Bool, highContrast: Bool) -> some View {
        // Ultra-clear optical crystal interior (low haze so the live Liquid Glass bar shines through,
        // avoiding flat matte white acrylic) framed by a sharp Fresnel caustic rim.
        shape
            .fill(
                LinearGradient(
                    stops: dark
                        ? [
                            .init(color: Color.white.opacity(0.13), location: 0.0),
                            .init(color: Color.white.opacity(0.03), location: 0.48),
                            .init(color: Color.white.opacity(0.075), location: 1.0),
                        ]
                        : [
                            .init(color: Color.white.opacity(0.42), location: 0.0),
                            .init(color: Color.white.opacity(0.09), location: 0.50),
                            .init(color: Color.white.opacity(0.20), location: 1.0),
                        ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(dark ? 0.18 : 0.38),
                            Color.clear,
                        ],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(highContrast ? 0.96 : (dark ? 0.62 : 0.92)), location: 0.0),
                            .init(color: (dark ? Color.white : Color.black).opacity(highContrast ? 0.42 : (dark ? 0.10 : 0.08)), location: 0.50),
                            .init(color: Color.white.opacity(highContrast ? 0.72 : (dark ? 0.28 : 0.48)), location: 1.0),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: highContrast ? 1.3 : 0.85
                )
            )
            .shadow(
                color: Color.black.opacity(dark ? 0.22 : 0.07),
                radius: 4,
                x: 0,
                y: 1.5
            )
    }

    private func legacyMaterialFallbackCapsule(shape: Capsule, dark: Bool, highContrast: Bool) -> some View {
        let lifted = isDragging || isGliding
        return ZStack {
            shape.fill(AnyShapeStyle(.ultraThinMaterial))
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(dark ? (lifted ? 0.20 : 0.12) : (lifted ? 0.54 : 0.36)), location: 0.0),
                        .init(color: Color.white.opacity(0.02), location: 0.48),
                        .init(color: Color.white.opacity(dark ? 0.09 : 0.18), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(highContrast ? 0.96 : (lifted ? 0.94 : (dark ? 0.60 : 0.90))), location: 0.0),
                        .init(color: (dark ? Color.white : Color.black).opacity(highContrast ? 0.44 : (dark ? 0.14 : 0.10)), location: 0.50),
                        .init(color: Color.white.opacity(highContrast ? 0.72 : (lifted ? 0.52 : (dark ? 0.26 : 0.46))), location: 1.0),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: highContrast ? 1.35 : (lifted ? 1.15 : 0.85)
            )
        )
        .shadow(
            color: Color.black.opacity(dark ? (isDragging ? 0.38 : 0.22) : (isDragging ? 0.16 : 0.08)),
            radius: isDragging ? 11 : (isGliding ? 8 : 4),
            x: 0,
            y: isDragging ? 4 : 1.5
        )
    }
}

/// Elevated Apple Music-style optical refractive Liquid Glass lens droplet mounted ABOVE the 5 tab buttons
/// strictly while dragging or tap-gliding:
/// - iOS 26+: TRUE `.glassEffect(.clear, in: Capsule(style: .continuous))` Metal refraction lens that
///   genuinely bends, magnifies, and refracts the tab icons, labels, and backdrop through the moving droplet!
/// - iOS 17/18 fallback: crystal-clear optical specular sheen + bright Fresnel caustic rim (zero fog over icons!).
private struct PrismRefractiveSliderDroplet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let isDragging: Bool

    var body: some View {
        let shape = Capsule(style: .continuous)
        let dark = colorScheme == .dark
        let highContrast = contrast == .increased

        if PrismGlassRendererStatus.isNativeLiquidGlassAvailable {
            Color.clear
                .prismRefractiveClearLens(in: shape)
                .overlay {
                    opticalCausticOverlay(shape: shape, dark: dark, highContrast: highContrast)
                }
                .shadow(
                    color: Color.black.opacity(dark ? 0.32 : 0.14),
                    radius: isDragging ? 12 : 8,
                    x: 0,
                    y: isDragging ? 5 : 3
                )
        } else {
            opticalCausticOverlay(shape: shape, dark: dark, highContrast: highContrast)
        }
    }

    private func opticalCausticOverlay(shape: Capsule, dark: Bool, highContrast: Bool) -> some View {
        shape
            .fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(dark ? 0.20 : 0.30), location: 0.0),
                        .init(color: Color.white.opacity(0.02), location: 0.34),
                        .init(color: Color.clear, location: 0.72),
                        .init(color: Color.white.opacity(dark ? 0.10 : 0.16), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(highContrast ? 0.98 : (dark ? 0.88 : 0.96)), location: 0.0),
                            .init(color: Color.white.opacity(dark ? 0.20 : 0.30), location: 0.48),
                            .init(color: Color.white.opacity(dark ? 0.48 : 0.62), location: 1.0),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: highContrast ? 1.4 : 1.05
                )
            )
    }
}

#if canImport(UIKit)
@MainActor
private final class PrismSelectionHapticEngine {
    static let shared = PrismSelectionHapticEngine()
    private let generator = UISelectionFeedbackGenerator()

    private init() {}

    func prepare() {
        generator.prepare()
    }

    func fire() {
        generator.selectionChanged()
        generator.prepare()
    }
}
#endif

public struct PrismFloatingTabBar: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.prismLiquidGlassEnabled) private var glassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let selectedPage: PrismPage
    public let includeGlassBackground: Bool
    public let onSelect: (PrismPage) -> Void

    @GestureState private var isDragGestureLive = false
    @State private var isDraggingSlider = false
    @State private var isGlidingSlider = false
    @State private var glidePositionX: CGFloat?
    @State private var glideResetTask: Task<Void, Never>?
    @State private var suppressNextTap = false
    @State private var dragCenterX: CGFloat?
    @State private var lastDragSampleX: CGFloat?
    @State private var lastDragSampleTime: TimeInterval?
    @State private var dragStretch: CGFloat = 0
    @State private var lastHoveredIndex: Int = 0

    private struct TabItem: Identifiable {
        let page: PrismPage
        let title: String
        let symbol: String
        let filledSymbol: String
        var id: PrismPage { page }
    }

    private var items: [TabItem] {
        [
            TabItem(page: .home, title: PrismL10n.tr("首页", "Home"), symbol: "house", filledSymbol: "house.fill"),
            TabItem(page: .artists, title: PrismL10n.tr("艺人", "Artists"), symbol: "person.2", filledSymbol: "person.2.fill"),
            TabItem(page: .library, title: PrismL10n.tr("曲库", "Library"), symbol: "music.note.list", filledSymbol: "music.note.list"),
            TabItem(page: .playlists, title: PrismL10n.tr("歌单", "Playlists"), symbol: "rectangle.stack", filledSymbol: "rectangle.stack.fill"),
            TabItem(page: .more, title: PrismL10n.tr("更多", "More"), symbol: "ellipsis.circle", filledSymbol: "ellipsis.circle.fill"),
        ]
    }

    private var activeTab: PrismPage {
        switch selectedPage {
        case .search: return .home
        case .albums, .settings, .radio: return .more
        case .favorites: return .playlists
        case .home, .artists, .library, .playlists, .more: return selectedPage
        }
    }

    private var activeIndex: Int {
        items.firstIndex(where: { $0.page == activeTab }) ?? 0
    }

    public init(
        selectedPage: PrismPage,
        includeGlassBackground: Bool = true,
        onSelect: @escaping (PrismPage) -> Void
    ) {
        self.selectedPage = selectedPage
        self.includeGlassBackground = includeGlassBackground
        self.onSelect = onSelect
    }

    public var body: some View {
        let _ = appLanguage
        let barShape = Capsule(style: .continuous)
        let dark = colorScheme == .dark
        let nativeGlass = PrismGlassRendererStatus.isNativeLiquidGlassAvailable
        let isLensElevated = PrismGlassSliderPhysics.shouldElevateRefractiveLens(
            isDragging: isDraggingSlider,
            isGliding: isGlidingSlider,
            glassEnabled: glassEnabled,
            reduceTransparency: reduceTransparency
        )
        let dropletScale = PrismGlassSliderPhysics.dropletScale(
            isDragging: isDraggingSlider,
            isGliding: isGlidingSlider,
            dragStretch: dragStretch,
            reduceMotion: reduceMotion
        )

        GeometryReader { proxy in
            let horizontalInset: CGFloat = 5
            let innerWidth = max(proxy.size.width - horizontalInset * 2, 1)
            let count = items.count
            let slotWidth = innerWidth / CGFloat(count)
            let targetCenterX = horizontalInset + slotWidth * (CGFloat(activeIndex) + 0.5)
            let minCenterX = horizontalInset + slotWidth * 0.5
            let maxCenterX = horizontalInset + innerWidth - slotWidth * 0.5
            let rawCenterX = dragCenterX ?? glidePositionX ?? targetCenterX
            let currentCenterX = min(max(rawCenterX, minCenterX), maxCenterX)
            let highlightedIndex = isDraggingSlider ? lastHoveredIndex : activeIndex
            let pillWidth = max(slotWidth - 4, 44)
            let pillHeight = max(proxy.size.height - 10, 40)

            ZStack {
                // Layer 1 (BEHIND icons): Crystalline resting glass capsule so resting icons stay 100% razor-sharp!
                // On iOS 26+, dims smoothly while the elevated `.glassEffect(.clear)` droplet takes over to prevent
                // glass-on-glass muddiness; on iOS 17/18 fallback, stays lifted with `.ultraThinMaterial`.
                PrismGlassSliderThumb(isDragging: isDraggingSlider, isGliding: isGlidingSlider)
                    .frame(width: pillWidth, height: pillHeight)
                    .scaleEffect(
                        x: nativeGlass ? 1.0 : dropletScale.x,
                        y: nativeGlass ? 1.0 : dropletScale.y
                    )
                    .opacity(isLensElevated && nativeGlass ? 0.14 : 1.0)
                    .position(x: currentCenterX, y: proxy.size.height * 0.5)
                    .animation(
                        isDraggingSlider || reduceMotion
                            ? nil
                            : .spring(response: 0.30, dampingFraction: 0.78),
                        value: currentCenterX
                    )
                    .animation(
                        reduceMotion ? nil : .easeOut(duration: 0.18),
                        value: isLensElevated
                    )
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.74),
                        value: isDraggingSlider
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                // Layer 2 (FOREGROUND): 5 crisp tab buttons
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let active = index == highlightedIndex
                        let tint = active
                            ? (dark ? Color.white : colors.primary)
                            : colors.onSurface.opacity(dark ? 0.88 : 0.90)
                        Button {
                            guard !suppressNextTap else { return }
                            fireSelectionHaptic()
                            if item.page != activeTab {
                                beginTapGlide(fromCenterX: currentCenterX)
                            }
                            onSelect(item.page)
                        } label: {
                            VStack(spacing: 2.5) {
                                Image(systemName: active ? item.filledSymbol : item.symbol)
                                    .font(.system(size: 19, weight: active ? .semibold : .medium))
                                Text(item.title)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .foregroundStyle(tint)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(active ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, horizontalInset)

                // Layer 3 (ABOVE icons while dragging or gliding): Authentic Apple Music iOS 26
                // `.glassEffect(.clear, in: Capsule())` refractive lens droplet that genuinely bends and
                // magnifies the tab icons & labels underneath as it slides across the bar!
                if isLensElevated {
                    PrismRefractiveSliderDroplet(isDragging: isDraggingSlider)
                        .frame(width: pillWidth, height: pillHeight)
                        .scaleEffect(x: dropletScale.x, y: dropletScale.y)
                        .position(x: currentCenterX, y: proxy.size.height * 0.5)
                        .animation(
                            isDraggingSlider || reduceMotion
                                ? nil
                                : .spring(response: 0.30, dampingFraction: 0.78),
                            value: currentCenterX
                        )
                        .animation(
                            reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.76),
                            value: isDraggingSlider
                        )
                        .animation(
                            reduceMotion ? nil : .interactiveSpring(response: 0.16, dampingFraction: 0.82),
                            value: dragStretch
                        )
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background {
                if includeGlassBackground {
                    Color.clear
                        .prismLiquidGlass(in: barShape, kind: .navigation, interactive: false)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(barShape)
            .simultaneousGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .local)
                    .updating($isDragGestureLive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        let now = value.time.timeIntervalSinceReferenceDate
                        if !isDraggingSlider {
                            guard abs(value.translation.width) >= abs(value.translation.height) else { return }
                            glideResetTask?.cancel()
                            glideResetTask = nil
                            glidePositionX = nil
                            isGlidingSlider = false
                            withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.76)) {
                                isDraggingSlider = true
                            }
                            suppressNextTap = true
                            lastHoveredIndex = activeIndex
                            lastDragSampleX = value.location.x
                            lastDragSampleTime = now
                            dragStretch = 0
                            prepareSelectionHaptic()
                        } else if let prevX = lastDragSampleX, let prevTime = lastDragSampleTime {
                            dragStretch = PrismGlassSliderPhysics.velocityStretch(
                                deltaX: value.location.x - prevX,
                                deltaTime: now - prevTime,
                                previousStretch: dragStretch
                            )
                            lastDragSampleX = value.location.x
                            lastDragSampleTime = now
                        }
                        let clampedX = min(max(value.location.x, minCenterX), maxCenterX)
                        dragCenterX = clampedX
                        let idx = PrismGlassSliderPhysics.slotIndex(
                            forX: clampedX,
                            horizontalInset: horizontalInset,
                            slotWidth: slotWidth,
                            count: count
                        )
                        if idx != lastHoveredIndex {
                            lastHoveredIndex = idx
                            fireSelectionHaptic()
                            onSelect(items[idx].page)
                        }
                    }
                    .onEnded { value in
                        guard isDraggingSlider else { return }
                        let clampedX = min(max(value.location.x, minCenterX), maxCenterX)
                        let idx = PrismGlassSliderPhysics.slotIndex(
                            forX: clampedX,
                            horizontalInset: horizontalInset,
                            slotWidth: slotWidth,
                            count: count
                        )
                        let settleTargetX = horizontalInset + slotWidth * (CGFloat(idx) + 0.5)
                        let needsSnapSettle = abs(clampedX - settleTargetX) > 1.5
                        if items[idx].page != activeTab {
                            fireSelectionHaptic()
                            onSelect(items[idx].page)
                        }
                        dragStretch = 0
                        lastDragSampleX = nil
                        lastDragSampleTime = nil
                        dragCenterX = nil
                        if needsSnapSettle && !reduceMotion && glassEnabled && !reduceTransparency {
                            // Keep refractive droplet continuously mounted during the final spring snap,
                            // then smoothly cross-dissolve back into the crisp resting crystalline capsule!
                            isGlidingSlider = true
                            isDraggingSlider = false
                            scheduleGlideFadeOut(after: PrismGlassSliderPhysics.dragSettleDurationNs)
                        } else {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                isDraggingSlider = false
                                isGlidingSlider = false
                            }
                        }
                        DispatchQueue.main.async {
                            suppressNextTap = false
                        }
                    }
            )
            .onChange(of: activeIndex) { oldIndex, newIndex in
                guard oldIndex != newIndex, !isDraggingSlider, !isGlidingSlider, !suppressNextTap else { return }
                let oldCenterX = horizontalInset + slotWidth * (CGFloat(oldIndex) + 0.5)
                beginTapGlide(fromCenterX: oldCenterX)
            }
            .onChange(of: isDragGestureLive) { _, active in
                if !active && isDraggingSlider {
                    // System cancelled the drag before `.onEnded` fired -> clean reset without
                    // interfering with normal `.onEnded` post-drag refractive snap settle.
                    glideResetTask?.cancel()
                    glideResetTask = nil
                    dragStretch = 0
                    lastDragSampleX = nil
                    lastDragSampleTime = nil
                    dragCenterX = nil
                    glidePositionX = nil
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        isDraggingSlider = false
                        isGlidingSlider = false
                    }
                    DispatchQueue.main.async {
                        suppressNextTap = false
                    }
                }
            }
            .onDisappear {
                glideResetTask?.cancel()
                glideResetTask = nil
                isGlidingSlider = false
                isDraggingSlider = false
                glidePositionX = nil
                dragCenterX = nil
                lastDragSampleX = nil
                lastDragSampleTime = nil
                dragStretch = 0
                suppressNextTap = false
            }
        }
        .frame(height: PrismMetrics.navigationHeight)
    }

    private func beginTapGlide(fromCenterX: CGFloat) {
        guard !reduceMotion, glassEnabled, !reduceTransparency else { return }
        glideResetTask?.cancel()
        if !isGlidingSlider {
            // Anchor Frame 0 at the departing slot so the newly mounted refractive droplet visibly flies
            // across all intervening tabs instead of popping straight onto the destination slot.
            glidePositionX = fromCenterX
            withAnimation(.spring(response: 0.20, dampingFraction: 0.80)) {
                isGlidingSlider = true
            }
        }
        glideResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: PrismGlassSliderPhysics.tapGlideLaunchDelayNs)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                glidePositionX = nil
            }
            try? await Task.sleep(nanoseconds: PrismGlassSliderPhysics.tapGlideDurationNs)
            guard !Task.isCancelled, !isDraggingSlider else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                isGlidingSlider = false
            }
        }
    }

    private func scheduleGlideFadeOut(after durationNs: UInt64) {
        glideResetTask?.cancel()
        glideResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled, !isDraggingSlider else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                isGlidingSlider = false
            }
        }
    }

    private func prepareSelectionHaptic() {
        #if canImport(UIKit)
        PrismSelectionHapticEngine.shared.prepare()
        #endif
    }

    private func fireSelectionHaptic() {
        #if canImport(UIKit)
        PrismSelectionHapticEngine.shared.fire()
        #endif
    }
}

// MARK: - Search Field

public struct PrismSearchBar: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage

    @Binding public var text: String
    public let placeholder: String
    public let onSubmit: (() -> Void)?

    public init(text: Binding<String>, placeholder: String, onSubmit: (() -> Void)? = nil) {
        self._text = text
        self.placeholder = placeholder
        self.onSubmit = onSubmit
    }

    public var body: some View {
        let _ = appLanguage
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)

            TextField(placeholder, text: $text)
                .font(.system(size: 15))
                .foregroundStyle(colors.onSurface)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(onSubmit != nil ? .search : .done)
                .onSubmit { onSubmit?() }

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(PrismL10n.tr("清空", "Clear"))
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(colors.outlineVariant.opacity(0.75), lineWidth: 0.75)
        )
    }
}

// MARK: - Content-Layer Reusable Components (No Liquid Glass per Apple HIG)

public struct PrismPageHeader<Trailing: View>: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage

    public let title: String
    public let subtitle: String?
    public let onBack: (() -> Void)?
    private let trailing: Trailing

    public init(
        title: String,
        subtitle: String? = nil,
        onBack: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onBack = onBack
        self.trailing = trailing()
    }

    public var body: some View {
        let _ = appLanguage
        HStack(spacing: 8) {
            if let onBack {
                PrismGlassIconButton(
                    systemName: "chevron.left",
                    accessibilityLabel: PrismL10n.tr("返回", "Back"),
                    action: onBack
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.leading, onBack == nil ? 20 : 10)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

public struct PrismSectionHeader: View {
    @Environment(\.prismColors) private var colors

    public let title: String
    public let actionTitle: String?
    public let action: (() -> Void)?

    public init(title: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(colors.onBackground)
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(colors.primary)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

public struct PrismEmptyStateView: View {
    @Environment(\.prismColors) private var colors

    public let title: String
    public let detail: String
    public let systemName: String
    public let buttonTitle: String?
    public let action: (() -> Void)?
    public let foregroundOverride: Color?

    public init(
        title: String,
        detail: String,
        systemName: String,
        buttonTitle: String? = nil,
        foregroundOverride: Color? = nil,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.detail = detail
        self.systemName = systemName
        self.buttonTitle = buttonTitle
        self.foregroundOverride = foregroundOverride
        self.action = action
    }

    public var body: some View {
        let fg = foregroundOverride ?? colors.onBackground
        let secondary = foregroundOverride?.opacity(0.78) ?? colors.onSurfaceVariant
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 19, style: .continuous)
                    .fill(foregroundOverride != nil ? Color.white.opacity(0.14) : colors.surfaceVariant)
                    .frame(width: 58, height: 58)
                Image(systemName: systemName)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(foregroundOverride ?? colors.primary)
            }
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(fg)
                .multilineTextAlignment(.center)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(secondary)
                    .multilineTextAlignment(.center)
            }
            if let buttonTitle, let action {
                PrismGlassPillButton(title: buttonTitle, action: action)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 36)
    }
}

public struct PrismOptionRow: View {
    @Environment(\.prismColors) private var colors

    public let systemName: String
    public let title: String
    public let subtitle: String?
    public let isEnabled: Bool
    public let isDestructive: Bool
    public let showsChevron: Bool
    public let action: () -> Void

    public init(
        systemName: String,
        title: String,
        subtitle: String? = nil,
        isEnabled: Bool = true,
        isDestructive: Bool = false,
        showsChevron: Bool = true,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.title = title
        self.subtitle = subtitle
        self.isEnabled = isEnabled
        self.isDestructive = isDestructive
        self.showsChevron = showsChevron
        self.action = action
    }

    public var body: some View {
        let fg: Color = {
            if !isEnabled { return colors.onSurfaceVariant.opacity(0.6) }
            if isDestructive { return colors.error }
            return colors.onSurface
        }()
        let iconTint: Color = {
            if !isEnabled { return colors.onSurfaceVariant.opacity(0.6) }
            if isDestructive { return colors.error }
            return colors.primary
        }()

        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: systemName)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(iconTint)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(fg)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                Spacer(minLength: 4)
                if showsChevron && isEnabled {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.75))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 52)
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

// MARK: - Track Row (1:1 Parity with PrismTrackRow)

public struct PrismTrackRowView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage

    public let track: CatalogTrack
    public let isCurrent: Bool
    public let isResolving: Bool
    public let artworkRevision: Int
    public let onlineAllowed: Bool
    public let showInformationBadge: Bool
    public let showCloudBadge: Bool
    public let enableLongPressMenu: Bool
    public let onPlay: () -> Void
    public let onMenu: () -> Void
    public let onArtworkLoadFailed: (() -> Void)?

    public init(
        track: CatalogTrack,
        isCurrent: Bool,
        isResolving: Bool = false,
        artworkRevision: Int = 0,
        onlineAllowed: Bool = true,
        showInformationBadge: Bool = false,
        showCloudBadge: Bool = false,
        enableLongPressMenu: Bool = false,
        onPlay: @escaping () -> Void,
        onMenu: @escaping () -> Void,
        onArtworkLoadFailed: (() -> Void)? = nil
    ) {
        self.track = track
        self.isCurrent = isCurrent
        self.isResolving = isResolving
        self.artworkRevision = artworkRevision
        self.onlineAllowed = onlineAllowed
        self.showInformationBadge = showInformationBadge
        self.showCloudBadge = showCloudBadge
        self.enableLongPressMenu = enableLongPressMenu
        self.onPlay = onPlay
        self.onMenu = onMenu
        self.onArtworkLoadFailed = onArtworkLoadFailed
    }

    private var safeTitle: String {
        let t = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? PrismL10n.tr("未知曲目", "Unknown track") : t
    }

    private var canAttemptPlayback: Bool {
        track.isPlayable || (!track.isLocal && onlineAllowed)
    }

    private var detailText: String {
        let parts = [track.artist, track.album == track.title ? "" : track.album]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter {
                !$0.isEmpty
                    && $0.caseInsensitiveCompare("unknown") != .orderedSame
                    && $0.caseInsensitiveCompare("unknown artist") != .orderedSame
                    && $0.caseInsensitiveCompare("unknown album") != .orderedSame
            }
        var unique: [String] = []
        for p in parts where !unique.contains(p) { unique.append(p) }
        return unique.joined(separator: " • ")
    }

    public var body: some View {
        let _ = appLanguage
        HStack(spacing: 12) {
            Button {
                if canAttemptPlayback {
                    onPlay()
                } else {
                    onMenu()
                }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        ArtworkImageView(
                            uri: track.artworkUri,
                            cornerRadius: 10,
                            variantSeed: track.title.isEmpty ? track.id : track.title,
                            revision: artworkRevision,
                            targetPixelSize: 160,
                            onlineAllowed: onlineAllowed,
                            onLoadFailed: onArtworkLoadFailed
                        )
                        if isResolving {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.8)
                        }
                    }
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(safeTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isCurrent ? colors.primary : colors.onSurface)
                            .lineLimit(2)
                        if !detailText.isEmpty || showCloudBadge {
                            HStack(spacing: 4) {
                                if showCloudBadge {
                                    Image(systemName: "icloud")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                                if !detailText.isEmpty {
                                    Text(detailText)
                                        .font(.system(size: 12))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                            }
                        }
                        if showInformationBadge && !canAttemptPlayback {
                            Text(PrismL10n.tr("离线不可播", "Offline unavailable"))
                                .font(.system(size: 11))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            Button(action: onMenu) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(PrismL10n.tr("曲目操作", "Track actions"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .frame(minHeight: 62)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isCurrent ? colors.primary.opacity(0.11) : Color.clear)
        )
        .padding(.horizontal, 14)
        .modifier(ConditionalLongPressModifier(enabled: enableLongPressMenu, action: onMenu))
    }
}

private struct ConditionalLongPressModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onLongPressGesture(perform: action)
        } else {
            content
        }
    }
}

// MARK: - Native NavigationStack Swipe-Back Enabler & Top Status Bar Safe-Area Protection

public struct PrismPushedScreenModifier: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .navigationBar)
            .background(InteractivePopGestureEnabler())
    }
}

public extension View {
    /// Hides the system nav bar on custom-header pushed screens while preserving iOS's
    /// native interactive left-edge swipe-back gesture and 120Hz push/pop transitions.
    func prismPushedScreen() -> some View {
        modifier(PrismPushedScreenModifier())
    }
}

@MainActor
private final class PrismSafeInteractivePopDelegate: NSObject, UIGestureRecognizerDelegate {
    private static let delegates = NSMapTable<UINavigationController, PrismSafeInteractivePopDelegate>.weakToStrongObjects()

    private weak var navigationController: UINavigationController?

    private init(navigationController: UINavigationController) {
        self.navigationController = navigationController
        super.init()
    }

    static func install(on nav: UINavigationController) {
        guard let popGesture = nav.interactivePopGestureRecognizer else { return }
        let delegate: PrismSafeInteractivePopDelegate
        if let existing = delegates.object(forKey: nav) {
            delegate = existing
        } else {
            delegate = PrismSafeInteractivePopDelegate(navigationController: nav)
            delegates.setObject(delegate, forKey: nav)
        }
        popGesture.isEnabled = true
        if popGesture.delegate !== delegate {
            popGesture.delegate = delegate
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav = navigationController else { return false }
        guard nav.viewControllers.count > 1 else { return false }
        if let coordinator = nav.transitionCoordinator, coordinator.isAnimated {
            return false
        }
        return true
    }
}

private struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> EnablerViewController {
        EnablerViewController()
    }

    func updateUIViewController(_ uiViewController: EnablerViewController, context: Context) {
        uiViewController.enableInteractivePop()
    }

    final class EnablerViewController: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            enableInteractivePop()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enableInteractivePop()
        }

        func enableInteractivePop() {
            guard let nav = navigationController else { return }
            PrismSafeInteractivePopDelegate.install(on: nav)
        }
    }
}

/// Keeps scrolled content cleanly separated from the iOS status bar / Dynamic Island on all screens.
public struct PrismStatusBarProtectionOverlay: View {
    @Environment(\.prismColors) private var colors

    public let topInset: CGFloat

    public init(topInset: CGFloat) {
        self.topInset = topInset
    }

    public var body: some View {
        if topInset > 0 {
            LinearGradient(
                stops: [
                    .init(color: colors.background.opacity(0.96), location: 0.0),
                    .init(color: colors.background.opacity(0.84), location: 0.72),
                    .init(color: colors.background.opacity(0.0), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: topInset + 10)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
        }
    }
}
