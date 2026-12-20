import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Scheme B: Luxury In-App Immersive Dynamic Island Pill
// Pure obsidian capsule emerging smoothly from the top Dynamic Island / safe-area anchor
// with left ~38% album artwork dissolving via a 3-stop feathered gradient mask into pure #000000 black.

public struct PrismIslandBannerEvent: Equatable, Identifiable {
    public let id: UUID
    public let trackId: String
    public let title: String
    public let subtitle: String
    public let artworkUri: String?
    public let accentHex: UInt32
    public let symbolName: String?
    public let isPlaying: Bool

    public init(
        id: UUID = UUID(),
        trackId: String,
        title: String,
        subtitle: String,
        artworkUri: String?,
        accentHex: UInt32 = 0x8F8AE8,
        symbolName: String? = nil,
        isPlaying: Bool = true
    ) {
        self.id = id
        self.trackId = trackId
        self.title = title
        self.subtitle = subtitle
        self.artworkUri = artworkUri
        self.accentHex = accentHex
        self.symbolName = symbolName
        self.isPlaying = isPlaying
    }
}

public struct ImmersiveDynamicIslandPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    public let event: PrismIslandBannerEvent
    public let artworkImage: UIImage?
    public let artworkRevision: Int
    public let onlineAllowed: Bool
    public let onTap: () -> Void
    public let onDismiss: () -> Void

    @GestureState private var isSwipeActive: Bool = false
    @State private var dragOffsetY: CGFloat = 0

    public init(
        event: PrismIslandBannerEvent,
        artworkImage: UIImage?,
        artworkRevision: Int = 0,
        onlineAllowed: Bool = true,
        onTap: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.event = event
        self.artworkImage = artworkImage
        self.artworkRevision = artworkRevision
        self.onlineAllowed = onlineAllowed
        self.onTap = onTap
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let accent = Color(prismHex: event.accentHex)
        let shape = Capsule(style: .continuous)

        Button(action: onTap) {
            ZStack(alignment: .leading) {
                // Pure Obsidian #000000 Base
                Color.black

                // Left ~38% Album Artwork dissolving seamlessly via 4-stop nonlinear feathered mask
                // into deep obsidian (#000000) well BEFORE text starts at x ~= 114pt (bright-cover safe!)
                GeometryReader { geo in
                    let artWidth = max(geo.size.width * 0.38, 118)
                    ZStack(alignment: .leading) {
                        Group {
                            if let artworkImage {
                                Color.clear
                                    .overlay {
                                        Image(uiImage: artworkImage)
                                            .resizable()
                                            .interpolation(.high)
                                            .scaledToFill()
                                    }
                                    .clipped()
                            } else {
                                ArtworkImageView(
                                    uri: event.artworkUri,
                                    cornerRadius: 0,
                                    variantSeed: event.trackId,
                                    revision: artworkRevision,
                                    targetPixelSize: 256,
                                    onlineAllowed: onlineAllowed
                                )
                            }
                        }
                        .frame(width: artWidth, height: geo.size.height)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black.opacity(1.0), location: 0.0),
                                    .init(color: .black.opacity(0.84), location: 0.34),
                                    .init(color: .black.opacity(0.18), location: 0.78),
                                    .init(color: .black.opacity(0.0), location: 1.0),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                        // Subtle cover-accent-tinted obsidian atmospheric bridge reaching >=75% dark by text start (33%)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: accent.opacity(0.16), location: 0.22),
                                .init(color: Color.black.opacity(0.78), location: 0.33),
                                .init(color: .black, location: 0.58),
                                .init(color: .black, location: 1.0),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                }
                .allowsHitTesting(false)

                // Foreground Typography + Album-Tinted Animated Waveform
                HStack(spacing: 10) {
                    // Left artwork breathing window (~114pt total leading offset so white text sits over pure dark obsidian)
                    Color.clear
                        .frame(width: 96, height: 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title.isEmpty ? PrismL10n.tr("正在播放", "Now Playing") : event.title)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(event.subtitle)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    if let symbolName = event.symbolName {
                        Image(systemName: symbolName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(accent)
                            .frame(width: 26, height: 26)
                    } else {
                        IslandMiniWaveform(accent: accent, isAnimating: event.isPlaying && !reduceMotion && scenePhase == .active)
                            .frame(width: 24, height: 18)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 16)
            }
            .frame(height: 54)
            .frame(maxWidth: 344)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            accent.opacity(0.55),
                            Color.white.opacity(0.18),
                            accent.opacity(0.22),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.65
                )
            )
            .shadow(color: Color.black.opacity(0.52), radius: 20, x: 0, y: 10)
            .shadow(color: accent.opacity(0.22), radius: 12, x: 0, y: 4)
        }
        .buttonStyle(.plain)
        .offset(y: min(0, dragOffsetY))
        .gesture(
            DragGesture(minimumDistance: 8)
                .updating($isSwipeActive) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    if value.translation.height < 0 {
                        dragOffsetY = value.translation.height
                    }
                }
                .onEnded { value in
                    if value.translation.height < -18 {
                        onDismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8)) {
                            dragOffsetY = 0
                        }
                    }
                }
        )
        .onChange(of: isSwipeActive) { _, active in
            if !active && dragOffsetY != 0 {
                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8)) {
                    dragOffsetY = 0
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(event.title), \(event.subtitle)")
        .accessibilityHint(PrismL10n.tr("轻点打开播放页", "Tap to open Now Playing"))
    }
}

private struct IslandMiniWaveform: View {
    let accent: Color
    let isAnimating: Bool

    var body: some View {
        if isAnimating {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: false)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                bars(
                    h0: 0.35 + 0.60 * abs(sin(t * 4.4)),
                    h1: 0.40 + 0.60 * abs(sin(t * 5.6 + 1.1)),
                    h2: 0.32 + 0.62 * abs(sin(t * 4.9 + 2.3)),
                    h3: 0.36 + 0.55 * abs(sin(t * 6.1 + 0.6))
                )
            }
        } else {
            bars(h0: 0.45, h1: 0.82, h2: 0.60, h3: 0.40)
        }
    }

    private func bars(h0: Double, h1: Double, h2: Double, h3: Double) -> some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array([h0, h1, h2, h3].enumerated()), id: \.offset) { _, h in
                Capsule(style: .continuous)
                    .fill(accent)
                    .frame(width: 2.8, height: max(4, CGFloat(h) * 16))
            }
        }
    }
}
