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
    public let resolvedArtworkUri: String?
    public let isPlaying: Bool
    public let isLiveRadio: Bool
    public let isAppleMusicActive: Bool
    public let canSkipNext: Bool
    public let artworkRevision: Int
    public let onlineAllowed: Bool
    public let hideArtwork: Bool
    public let includeGlassBackground: Bool
    public let externalSwipeUpOffset: Binding<CGFloat>?
    public let onOpenFullPlay: () -> Void
    public let onTogglePlay: () -> Void
    public let onNext: () -> Void

    @State private var localSwipeUpOffset: CGFloat = 0

    public init(
        track: PlaybackTrack?,
        resolvedArtworkUri: String? = nil,
        isPlaying: Bool,
        isLiveRadio: Bool = false,
        isAppleMusicActive: Bool = false,
        canSkipNext: Bool,
        artworkRevision: Int = 0,
        onlineAllowed: Bool = true,
        hideArtwork: Bool = false,
        includeGlassBackground: Bool = true,
        externalSwipeUpOffset: Binding<CGFloat>? = nil,
        onOpenFullPlay: @escaping () -> Void,
        onTogglePlay: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) {
        self.track = track
        self.resolvedArtworkUri = resolvedArtworkUri
        self.isPlaying = isPlaying
        self.isLiveRadio = isLiveRadio
        self.isAppleMusicActive = isAppleMusicActive
        self.canSkipNext = canSkipNext
        self.artworkRevision = artworkRevision
        self.onlineAllowed = onlineAllowed
        self.hideArtwork = hideArtwork
        self.includeGlassBackground = includeGlassBackground
        self.externalSwipeUpOffset = externalSwipeUpOffset
        self.onOpenFullPlay = onOpenFullPlay
        self.onTogglePlay = onTogglePlay
        self.onNext = onNext
    }

    private var effectiveSwipeUpOffset: CGFloat {
        externalSwipeUpOffset?.wrappedValue ?? localSwipeUpOffset
    }

    private func setSwipeUpOffset(_ value: CGFloat) {
        localSwipeUpOffset = value
        externalSwipeUpOffset?.wrappedValue = value
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        ZStack(alignment: .bottom) {
            HStack(spacing: 10) {
                Button(action: onOpenFullPlay) {
                    HStack(spacing: 10) {
                        ArtworkImageView(
                            uri: resolvedArtworkUri ?? track?.artworkUri,
                            cornerRadius: 10,
                            variantSeed: track?.id ?? "PrismFlow",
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
                                    value: abs(effectiveSwipeUpOffset) < 0.5
                                        ? geo.frame(in: .global)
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

                            HStack(spacing: 4) {
                                if isAppleMusicActive {
                                    Image(systemName: "applelogo")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                                Text(
                                    track?.artist.isEmpty == false
                                        ? (track?.artist ?? "")
                                        : PrismL10n.tr("PrismFlow 音乐", "PrismFlow Music")
                                )
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                            }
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
        }
        .frame(height: PrismMetrics.dockHeight)
        .background {
            if includeGlassBackground {
                Color.clear
                    .prismLiquidGlass(in: shape, kind: .player, interactive: false)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(shape)
        .offset(y: effectiveSwipeUpOffset)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard value.translation.height < 0,
                          abs(value.translation.height) > abs(value.translation.width) else { return }
                    setSwipeUpOffset(max(value.translation.height * 0.25, -14))
                }
                .onEnded { value in
                    let shouldOpen = value.translation.height < -28 || value.predictedEndTranslation.height < -70
                    withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8)) {
                        setSwipeUpOffset(0)
                    }
                    if shouldOpen {
                        onOpenFullPlay()
                    }
                }
        )
    }
}
