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
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled

    public let track: PlaybackTrack?
    public let resolvedArtworkUri: String?
    public let isPlaying: Bool
    public let isLiveRadio: Bool
    public let isAppleMusicActive: Bool
    public let canSkipNext: Bool
    public let artworkRevision: Int
    public let onlineAllowed: Bool
    public let hideArtwork: Bool
    public let presentationModel: FullPlayPresentationModel?
    public let transitionDirection: TrackTransitionDirection
    public let includeGlassBackground: Bool
    public let externalSwipeUpOffset: Binding<CGFloat>?
    public let onOpenFullPlay: () -> Void
    public let onTogglePlay: () -> Void
    public let onNext: () -> Void

    @State private var localSwipeUpOffset: CGFloat = 0

    // Decoupled foreground + outgoing snapshot stage for zero-flash directional Dock track switch!
    @State private var presentedTrackId: String?
    @State private var presentedTitle: String = ""
    @State private var presentedArtist: String = ""
    @State private var presentedArtUri: String?
    @State private var outgoingTrackId: String?
    @State private var outgoingTitle: String = ""
    @State private var outgoingArtist: String = ""
    @State private var outgoingArtUri: String?
    @State private var slideSign: CGFloat = 0
    @State private var switchProgress: CGFloat = 1.0
    @State private var switchToken: Int = 0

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
        presentationModel: FullPlayPresentationModel? = nil,
        transitionDirection: TrackTransitionDirection = .neutral,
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
        self.presentationModel = presentationModel
        self.transitionDirection = transitionDirection
        self.includeGlassBackground = includeGlassBackground
        self.externalSwipeUpOffset = externalSwipeUpOffset
        self.onOpenFullPlay = onOpenFullPlay
        self.onTogglePlay = onTogglePlay
        self.onNext = onNext
    }

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private var effectiveArtUri: String? {
        resolvedArtworkUri ?? track?.artworkUri
    }

    private func displayTitle(for t: PlaybackTrack?) -> String {
        if let title = t?.title, !title.isEmpty { return title }
        return PrismL10n.tr("未在播放", "Not Playing")
    }

    private func displayArtist(for t: PlaybackTrack?) -> String {
        if let artist = t?.artist, !artist.isEmpty { return artist }
        return PrismL10n.tr("PrismFlow 音乐", "PrismFlow Music")
    }

    private func syncDockTrackIfNeeded() {
        let newId = track?.id
        let newTitle = displayTitle(for: track)
        let newArtist = displayArtist(for: track)
        let newArt = effectiveArtUri

        guard let oldId = presentedTrackId else {
            presentedTrackId = newId
            presentedTitle = newTitle
            presentedArtist = newArtist
            presentedArtUri = newArt
            outgoingTrackId = nil
            switchProgress = 1.0
            return
        }

        guard oldId != newId else {
            if presentedTitle != newTitle { presentedTitle = newTitle }
            if presentedArtist != newArtist { presentedArtist = newArtist }
            if presentedArtUri != newArt { presentedArtUri = newArt }
            return
        }

        switchToken &+= 1
        let token = switchToken

        guard animate else {
            outgoingTrackId = nil
            presentedTrackId = newId
            presentedTitle = newTitle
            presentedArtist = newArtist
            presentedArtUri = newArt
            switchProgress = 1.0
            return
        }

        let dirSign: CGFloat = {
            switch transitionDirection {
            case .backward: return -1.0
            case .forward, .neutral: return 1.0
            }
        }()

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            outgoingTrackId = oldId
            outgoingTitle = presentedTitle
            outgoingArtist = presentedArtist
            outgoingArtUri = presentedArtUri
            presentedTrackId = newId
            presentedTitle = newTitle
            presentedArtist = newArtist
            presentedArtUri = newArt
            slideSign = dirSign
            switchProgress = 0.0
        }

        DispatchQueue.main.async {
            guard switchToken == token else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                switchProgress = 1.0
            } completion: {
                guard switchToken == token else { return }
                var cleanTx = Transaction()
                cleanTx.disablesAnimations = true
                withTransaction(cleanTx) {
                    outgoingTrackId = nil
                    switchProgress = 1.0
                }
            }
        }
    }

    private var effectiveSwipeUpOffset: CGFloat {
        externalSwipeUpOffset?.wrappedValue ?? localSwipeUpOffset
    }

    private func setSwipeUpOffset(_ value: CGFloat) {
        localSwipeUpOffset = value
        externalSwipeUpOffset?.wrappedValue = value
    }

    public var body: some View {
        let _ = appLanguage
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        let activeId = presentedTrackId ?? track?.id ?? "PrismFlow"
        let activeArt = presentedTrackId != nil ? presentedArtUri : effectiveArtUri
        let activeTitle = presentedTrackId != nil ? presentedTitle : displayTitle(for: track)
        let activeArtist = presentedTrackId != nil ? presentedArtist : displayArtist(for: track)
        let isSwitching = (outgoingTrackId != nil)
        let inOffset: CGFloat = isSwitching ? (slideSign * 14.0 * (1.0 - switchProgress)) : 0
        let outOffset: CGFloat = -slideSign * 14.0 * switchProgress
        let inOpacity = isSwitching ? Double(min(max(switchProgress, 0), 1)) : 1.0
        let outOpacity = Double(max(0, 1.0 - switchProgress))

        ZStack(alignment: .bottom) {
            HStack(spacing: 10) {
                Button(action: onOpenFullPlay) {
                    HStack(spacing: 10) {
                        ZStack {
                            if let outId = outgoingTrackId {
                                ArtworkImageView(
                                    uri: outgoingArtUri,
                                    cornerRadius: 10,
                                    variantSeed: outId,
                                    revision: artworkRevision,
                                    targetPixelSize: 256,
                                    onlineAllowed: onlineAllowed
                                )
                                .offset(x: outOffset)
                                .opacity(outOpacity)
                            }

                            ArtworkImageView(
                                uri: activeArt,
                                cornerRadius: 10,
                                variantSeed: activeId,
                                revision: artworkRevision,
                                targetPixelSize: 256,
                                onlineAllowed: onlineAllowed
                            )
                            .offset(x: inOffset)
                            .opacity(inOpacity)
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .modifier(
                            DockArtworkVisibilityModifier(
                                hideArtwork: hideArtwork,
                                presentationModel: presentationModel
                            )
                        )
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: PrismDockCoverFrameKey.self,
                                    value: abs(effectiveSwipeUpOffset) < 0.5
                                        ? geo.frame(in: .named("PrismRootSpace"))
                                        : .zero
                                )
                            }
                        )

                        ZStack(alignment: .leading) {
                            if outgoingTrackId != nil {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(outgoingTitle)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(colors.onSurface)
                                        .lineLimit(1)

                                    Text(outgoingArtist)
                                        .font(.system(size: 12))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                                .offset(x: outOffset)
                                .opacity(outOpacity)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(activeTitle)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onSurface)
                                    .lineLimit(1)

                                HStack(spacing: 4) {
                                    if isAppleMusicActive {
                                        Image(systemName: "applelogo")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(colors.primary)
                                    }
                                    Text(activeArtist)
                                        .font(.system(size: 12))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                            }
                            .offset(x: inOffset)
                            .opacity(inOpacity)
                        }
                        .clipped()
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
        .onAppear {
            syncDockTrackIfNeeded()
        }
        .onChange(of: track?.id) { _, _ in
            syncDockTrackIfNeeded()
        }
        .onChange(of: effectiveArtUri) { _, newUri in
            if presentedTrackId == track?.id, presentedArtUri != newUri {
                presentedArtUri = newUri
            }
        }
        .onChange(of: track?.title) { _, _ in
            if presentedTrackId == track?.id {
                presentedTitle = displayTitle(for: track)
                presentedArtist = displayArtist(for: track)
            }
        }
        .onChange(of: track?.artist) { _, _ in
            if presentedTrackId == track?.id {
                presentedArtist = displayArtist(for: track)
            }
        }
        .onChange(of: appLanguage) { _, _ in
            if presentedTrackId == track?.id {
                presentedTitle = displayTitle(for: track)
                presentedArtist = displayArtist(for: track)
            }
        }
    }
}

/// Isolated observer reading ONLY `presentationModel?.isHeroCoverActive` so `LiquidGlassDock.body`
/// NEVER re-evaluates during 120Hz pull-down drags or hero cover springs.
private struct DockArtworkVisibilityModifier: ViewModifier {
    let hideArtwork: Bool
    let presentationModel: FullPlayPresentationModel?

    func body(content: Content) -> some View {
        let isHidden = hideArtwork || (presentationModel?.isHeroCoverActive ?? false)
        content.opacity(isHidden ? 0 : 1)
    }
}
