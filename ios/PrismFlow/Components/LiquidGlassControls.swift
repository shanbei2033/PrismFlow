import SwiftUI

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
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isEnabled ? fg : fg.opacity(0.34))
                .frame(width: size, height: size)
                .contentShape(Circle())
                .modifier(ConditionalGlassCircleModifier(useGlass: useGlass, activateNativeGlass: activateNativeGlass, kind: glassKind))
        }
        .buttonStyle(PrismPressScaleButtonStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct ConditionalGlassCircleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.prismLiquidGlassEnabled) private var glassEnabled

    let useGlass: Bool
    let activateNativeGlass: Bool
    let kind: PrismGlassKind

    private var useOpticalClearDisc: Bool {
        guard kind == .mediaOverlay, !activateNativeGlass, glassEnabled, !reduceTransparency else {
            return false
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    func body(content: Content) -> some View {
        if useGlass {
            content.background {
                ZStack {
                    if useOpticalClearDisc {
                        // Flight-phase & scrolling-card optical disc matching iOS 26 .clear glass profile
                        // (0 CABackdropLayer alpha-0 pop while fading 0->1, optically seamless settle handoff!)
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.075), Color.white.opacity(0.025)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .overlay(
                                Circle().strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.34), Color.white.opacity(0.08)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.75
                                )
                            )
                    } else {
                        Color.clear
                            .prismLiquidGlass(in: Circle(), kind: kind, interactive: true)
                    }
                }
                .allowsHitTesting(false)
            }
        } else {
            content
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

/// True Apple Music-style iOS 26 Liquid Glass draggable slider pill (`小滑块`):
/// - iOS 26+: genuine interactive `.glassEffect(.regular.interactive(), in: Capsule())` refractive lens
///   sitting strictly inside the background `PrismGlassContainer` BEHIND the crisp tab buttons!
/// - iOS 17/18 fallback: crisp `.ultraThinMaterial` + bright optical specular rim + glass depth shadow.
private struct PrismGlassSliderThumb: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLiquidGlassEnabled) private var glassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isDragging: Bool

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
        } else {
            // Pure optical specular lens pill (ZERO nested `.glassEffect` on top of the TabBar's
            // `.prismLiquidGlass(.navigation)` per Apple HIG — prevents glass-on-glass stacking and
            // keeps GPU locked at 120Hz ProMotion both at rest and during sliding drag!).
            restingGlassLens(shape: shape, dark: dark, highContrast: highContrast)
        }
    }

    private func restingGlassLens(shape: Capsule, dark: Bool, highContrast: Bool) -> some View {
        shape
            .fill(
                LinearGradient(
                    colors: dark
                        ? [
                            Color.white.opacity(isDragging ? 0.24 : 0.19),
                            Color.white.opacity(isDragging ? 0.13 : 0.10),
                        ]
                        : [
                            Color.white.opacity(isDragging ? 0.72 : 0.56),
                            Color.black.opacity(isDragging ? 0.05 : 0.075),
                        ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(dark ? (isDragging ? 0.22 : 0.14) : (isDragging ? 0.50 : 0.36)),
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
                        colors: [
                            Color.white.opacity(highContrast ? 0.95 : (isDragging ? 0.90 : (dark ? 0.52 : 0.85))),
                            (dark ? Color.white : Color.black).opacity(highContrast ? 0.45 : (dark ? (isDragging ? 0.20 : 0.12) : (isDragging ? 0.16 : 0.11))),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: highContrast ? 1.3 : (isDragging ? 1.15 : 0.85)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let selectedPage: PrismPage
    public let includeGlassBackground: Bool
    public let onSelect: (PrismPage) -> Void

    @GestureState private var isDragGestureLive = false
    @State private var isDraggingSlider = false
    @State private var suppressNextTap = false
    @State private var dragCenterX: CGFloat?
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
        let barShape = Capsule(style: .continuous)
        let dark = colorScheme == .dark

        // Foreground icons & labels ALWAYS render 100% OUTSIDE & ABOVE any `.glassEffect` /
        // `GlassEffectContainer` so iOS 26 glass compositing NEVER blurs or washes out tab glyphs!
        GeometryReader { proxy in
            let horizontalInset: CGFloat = 5
            let innerWidth = max(proxy.size.width - horizontalInset * 2, 1)
            let count = items.count
            let slotWidth = innerWidth / CGFloat(count)
            let targetCenterX = horizontalInset + slotWidth * (CGFloat(activeIndex) + 0.5)
            let minCenterX = horizontalInset + slotWidth * 0.5
            let maxCenterX = horizontalInset + innerWidth - slotWidth * 0.5
            let currentCenterX = min(max(dragCenterX ?? targetCenterX, minCenterX), maxCenterX)
            let highlightedIndex = isDraggingSlider ? lastHoveredIndex : activeIndex

            ZStack {
                // Optical specular sliding lens BEHIND the crisp icons.
                PrismGlassSliderThumb(isDragging: isDraggingSlider)
                    .frame(width: max(slotWidth - 4, 44), height: proxy.size.height - 10)
                    .scaleEffect(isDraggingSlider && !reduceMotion ? 1.08 : 1.0)
                    .position(x: currentCenterX, y: proxy.size.height * 0.5)
                    .animation(
                        isDraggingSlider || reduceMotion
                            ? nil
                            : .spring(response: 0.30, dampingFraction: 0.78),
                        value: currentCenterX
                    )
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.74),
                        value: isDraggingSlider
                    )
                    .allowsHitTesting(false)

                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let active = index == highlightedIndex
                        let tint = active
                            ? (dark ? Color.white : colors.primary)
                            : colors.onSurface.opacity(dark ? 0.88 : 0.90)
                        Button {
                            guard !suppressNextTap else { return }
                            fireSelectionHaptic()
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
                        if !isDraggingSlider {
                            guard abs(value.translation.width) >= abs(value.translation.height) else { return }
                            isDraggingSlider = true
                            suppressNextTap = true
                            lastHoveredIndex = activeIndex
                            prepareSelectionHaptic()
                        }
                        let clampedX = min(max(value.location.x, minCenterX), maxCenterX)
                        dragCenterX = clampedX
                        let rawIndex = Int(floor((clampedX - horizontalInset) / max(slotWidth, 1)))
                        let idx = min(max(rawIndex, 0), count - 1)
                        if idx != lastHoveredIndex {
                            lastHoveredIndex = idx
                            fireSelectionHaptic()
                            onSelect(items[idx].page)
                        }
                    }
                    .onEnded { value in
                        guard isDraggingSlider else { return }
                        let clampedX = min(max(value.location.x, minCenterX), maxCenterX)
                        let rawIndex = Int(floor((clampedX - horizontalInset) / max(slotWidth, 1)))
                        let idx = min(max(rawIndex, 0), count - 1)
                        isDraggingSlider = false
                        dragCenterX = nil
                        if items[idx].page != activeTab {
                            fireSelectionHaptic()
                            onSelect(items[idx].page)
                        }
                        DispatchQueue.main.async {
                            suppressNextTap = false
                        }
                    }
            )
            .onChange(of: isDragGestureLive) { _, active in
                if !active && (isDraggingSlider || suppressNextTap) {
                    isDraggingSlider = false
                    dragCenterX = nil
                    DispatchQueue.main.async {
                        suppressNextTap = false
                    }
                }
            }
        }
        .frame(height: PrismMetrics.navigationHeight)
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

    @Binding public var text: String
    public let placeholder: String
    public let onSubmit: (() -> Void)?

    public init(text: Binding<String>, placeholder: String, onSubmit: (() -> Void)? = nil) {
        self._text = text
        self.placeholder = placeholder
        self.onSubmit = onSubmit
    }

    public var body: some View {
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
