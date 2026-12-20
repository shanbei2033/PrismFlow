import SwiftUI

// MARK: - Root Coordinate Space Cover Frame Preference Keys

public struct PrismDockCoverFrameKey: PreferenceKey {
    public static var defaultValue: CGRect = .zero
    public static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 {
            value = next
        }
    }
}

public struct PrismFullPlayCoverFrameKey: PreferenceKey {
    public static var defaultValue: CGRect = .zero
    public static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0 && next.height > 0 {
            value = next
        }
    }
}

/// Floating Liquid Glass bottom playback bar (Dock):
/// measures its 44x44 cover rect in `PrismRootSpace` for deterministic Dock -> FullPlay cover zoom flight.
public struct LiquidGlassDock: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let track: PlaybackTrack?
    public let isPlaying: Bool
    public let isLiveRadio: Bool
    public let canSkipNext: Bool
    public let artworkRevision: Int
    public let onlineAllowed: Bool
    public let hideArtwork: Bool
    public let onOpenFullPlay: () -> Void
    public let onTogglePlay: () -> Void
    public let onNext: () -> Void

    @State private var swipeUpOffset: CGFloat = 0

    public init(
        track: PlaybackTrack?,
        isPlaying: Bool,
        isLiveRadio: Bool = false,
        canSkipNext: Bool,
        artworkRevision: Int = 0,
        onlineAllowed: Bool = true,
        hideArtwork: Bool = false,
        onOpenFullPlay: @escaping () -> Void,
        onTogglePlay: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) {
        self.track = track
        self.isPlaying = isPlaying
        self.isLiveRadio = isLiveRadio
        self.canSkipNext = canSkipNext
        self.artworkRevision = artworkRevision
        self.onlineAllowed = onlineAllowed
        self.hideArtwork = hideArtwork
        self.onOpenFullPlay = onOpenFullPlay
        self.onTogglePlay = onTogglePlay
        self.onNext = onNext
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
                            targetPixelSize: 256,
                            onlineAllowed: onlineAllowed
                        )
                        .frame(width: 44, height: 44)
                        .opacity(hideArtwork ? 0 : 1)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: PrismDockCoverFrameKey.self,
                                    value: abs(swipeUpOffset) < 0.5
                                        ? geo.frame(in: .named("PrismRootSpace"))
                                        : .zero
                                )
                            }
                        )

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

            if let track {
                DockProgressBarView(
                    fallbackDurationMs: track.durationMs,
                    isLiveRadio: isLiveRadio
                )
            }
        }
        .frame(height: PrismMetrics.dockHeight)
        .prismLiquidGlass(in: shape, kind: .player, interactive: true)
        .offset(y: swipeUpOffset)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard value.translation.height < 0,
                          abs(value.translation.height) > abs(value.translation.width) else { return }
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

private struct DockProgressBarView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var progressState: PlaybackProgressState

    let fallbackDurationMs: Int64
    let isLiveRadio: Bool

    private var fraction: CGFloat {
        guard !isLiveRadio else { return 1.0 }
        let total = progressState.durationMs > 0 ? progressState.durationMs : fallbackDurationMs
        guard total > 0 else { return 0 }
        return CGFloat(min(max(Double(progressState.positionMs) / Double(total), 0), 1))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - 36)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(colors.onSurface.opacity(0.12))
                    .frame(width: width, height: 2.5)
                Capsule()
                    .fill(colors.primary)
                    .frame(width: width * fraction, height: 2.5)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(height: 3)
        .padding(.bottom, 3)
        .allowsHitTesting(false)
    }
}
