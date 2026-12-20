import SwiftUI

/// Floating Liquid Glass bottom playback bar (Dock) with 1:1 Android layout parity:
/// cover art, title & artist, Liquid Glass Play/Pause & Next controls, slim bottom progress bar,
/// plus tap and swipe-up gesture to expand into Full Play.
public struct LiquidGlassDock: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let track: PlaybackTrack?
    public let isPlaying: Bool
    public let positionMs: Int64
    public let durationMs: Int64
    public let isLiveRadio: Bool
    public let canSkipNext: Bool
    public let artworkRevision: Int
    public let onlineAllowed: Bool
    public let onOpenFullPlay: () -> Void
    public let onTogglePlay: () -> Void
    public let onNext: () -> Void

    @State private var swipeUpOffset: CGFloat = 0

    public init(
        track: PlaybackTrack?,
        isPlaying: Bool,
        positionMs: Int64,
        durationMs: Int64,
        isLiveRadio: Bool = false,
        canSkipNext: Bool,
        artworkRevision: Int = 0,
        onlineAllowed: Bool = true,
        onOpenFullPlay: @escaping () -> Void,
        onTogglePlay: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) {
        self.track = track
        self.isPlaying = isPlaying
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.isLiveRadio = isLiveRadio
        self.canSkipNext = canSkipNext
        self.artworkRevision = artworkRevision
        self.onlineAllowed = onlineAllowed
        self.onOpenFullPlay = onOpenFullPlay
        self.onTogglePlay = onTogglePlay
        self.onNext = onNext
    }

    private var progressFraction: CGFloat {
        guard !isLiveRadio else { return 1.0 }
        let total = durationMs > 0 ? durationMs : (track?.durationMs ?? 0)
        guard total > 0 else { return 0 }
        return CGFloat(min(max(Double(positionMs) / Double(total), 0), 1))
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        ZStack(alignment: .bottom) {
            HStack(spacing: 10) {
                Button(action: onOpenFullPlay) {
                    HStack(spacing: 10) {
                        ArtworkImageView(
                            uri: track?.artworkUri,
                            cornerRadius: 10,
                            variantSeed: track?.title ?? "PrismFlow",
                            revision: artworkRevision,
                            targetPixelSize: 160,
                            onlineAllowed: onlineAllowed
                        )
                        .frame(width: 44, height: 44)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                track?.title.isEmpty == false
                                    ? (track?.title ?? "")
                                    : PrismL10n.tr("未在播放", "Not Playing")
                            )
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                            .lineLimit(1)

                            Text(
                                track?.artist.isEmpty == false
                                    ? (track?.artist ?? "")
                                    : PrismL10n.tr("PrismFlow 音乐", "PrismFlow Music")
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(PrismL10n.tr("打开播放页", "Open now playing"))

                HStack(spacing: 2) {
                    Button(action: onTogglePlay) {
                        ZStack {
                            Circle()
                                .fill(colors.onSurface.opacity(0.14))
                                .frame(width: 36, height: 36)
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(track != nil ? colors.onSurface : colors.onSurface.opacity(0.34))
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                    }
                    .buttonStyle(PrismPressScaleButtonStyle())
                    .disabled(track == nil)
                    .accessibilityLabel(isPlaying ? PrismL10n.tr("暂停", "Pause") : PrismL10n.tr("播放", "Play"))

                    PrismGlassIconButton(
                        systemName: "forward.end.fill",
                        accessibilityLabel: PrismL10n.tr("下一首", "Next"),
                        tint: colors.onSurface,
                        isEnabled: canSkipNext,
                        size: 44,
                        iconSize: 16,
                        action: onNext
                    )
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)

            // Slim bottom progress bar inside the floating Dock.
            if track != nil {
                GeometryReader { proxy in
                    let width = max(0, proxy.size.width - 36)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(colors.onSurface.opacity(0.12))
                            .frame(width: width, height: 2.5)
                        Capsule()
                            .fill(colors.primary)
                            .frame(width: width * progressFraction, height: 2.5)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .frame(height: 3)
                .padding(.bottom, 3)
                .allowsHitTesting(false)
            }
        }
        .frame(height: PrismMetrics.dockHeight)
        .prismLiquidGlass(in: shape, kind: .player, interactive: true)
        .offset(y: swipeUpOffset)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard value.translation.height < 0 else { return }
                    swipeUpOffset = max(value.translation.height * 0.25, -14)
                }
                .onEnded { value in
                    let shouldOpen = value.translation.height < -28 || value.predictedEndTranslation.height < -70
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8)) {
                        swipeUpOffset = 0
                    }
                    if shouldOpen {
                        onOpenFullPlay()
                    }
                }
        )
    }
}
