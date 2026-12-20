import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(UIKit)
import UIKit
#endif

#if canImport(ActivityKit)
struct PrismFlowLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PrismLiveActivityAttributes.self) { context in
            // Lock Screen / Notification Banner Live Activity
            PrismLuxuryIslandBannerView(state: context.state, isCompactHeight: false)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "prismflow://nowplaying"))
        } dynamicIsland: { context in
            let accent = Color(prismIslandHex: context.state.accentHex)
            let trackLabel = context.state.trackTitle.isEmpty ? "PrismFlow" : context.state.trackTitle
            let statusLabel = context.state.isPlaying ? "Playing" : "Paused"
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image(systemName: "music.note")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(accent)
                        Text("PrismFlow")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .lineLimit(1)
                    }
                    .padding(.leading, 6)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 4) {
                        Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    .padding(.trailing, 6)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    PrismLuxuryIslandBannerView(state: context.state, isCompactHeight: true)
                        .clipShape(ContainerRelativeShape())
                }
            } compactLeading: {
                PrismIslandMiniArtworkView(
                    jpegData: context.state.coverJPEGData,
                    accent: accent,
                    size: 20,
                    cornerRadius: 5
                )
                .accessibilityLabel(trackLabel)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accent)
                    .accessibilityLabel("\(trackLabel), \(statusLabel)")
            } minimal: {
                PrismIslandMiniArtworkView(
                    jpegData: context.state.coverJPEGData,
                    accent: accent,
                    size: 20,
                    cornerRadius: 5
                )
                .accessibilityLabel("\(trackLabel), \(statusLabel)")
            }
            .keylineTint(accent.opacity(0.65))
            .widgetURL(URL(string: "prismflow://nowplaying"))
        }
    }
}

// MARK: - Luxury Left-38% Feathered Cover-to-Obsidian Banner

private struct PrismLuxuryIslandBannerView: View {
    let state: PrismLiveActivityAttributes.ContentState
    let isCompactHeight: Bool

    private var accent: Color {
        Color(prismIslandHex: state.accentHex)
    }

    private var bannerHeight: CGFloat {
        isCompactHeight ? 90 : 100
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Pure obsidian pure-black base (melts invisibly into OLED Dynamic Island)
            Color.black

            // Left ~38% full-bleed album artwork with 3-stop nonlinear feathered fade into pure black
            GeometryReader { geo in
                let coverWidth = max(96, geo.size.width * 0.42)
                ZStack(alignment: .leading) {
                    Color.clear
                        .frame(width: coverWidth, height: geo.size.height)
                        .overlay {
                            PrismIslandCoverImage(jpegData: state.coverJPEGData, accent: accent, iconSize: 26)
                        }
                        .clipped()
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0.00),
                                    .init(color: .white.opacity(0.85), location: 0.38),
                                    .init(color: .white.opacity(0.25), location: 0.76),
                                    .init(color: .clear, location: 1.00)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )

                    // Seam-only obsidian accent veil: keeps left cover crisp and melts seamlessly into #000000
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.00),
                            .init(color: accent.opacity(0.15), location: 0.26),
                            .init(color: accent.opacity(0.12), location: 0.44),
                            .init(color: Color.black.opacity(0.82), location: 0.60),
                            .init(color: Color.black, location: 0.72)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            }

            // Right-side foreground typography, live lyric line, and accent progress bar
            GeometryReader { geo in
                let leadingInset = max(86, geo.size.width * 0.35)
                VStack(alignment: .leading, spacing: isCompactHeight ? 2 : 3) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(state.trackTitle.isEmpty ? "PrismFlow" : state.trackTitle)
                            .font(.system(size: isCompactHeight ? 14 : 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if !isCompactHeight {
                            Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                    }

                    if !state.artist.isEmpty {
                        Text(state.artist)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.68))
                            .lineLimit(1)
                    }

                    if let lyric = state.lyricLine, !lyric.isEmpty {
                        Text(lyric)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.88))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    PrismIslandProgressBar(state: state, accent: accent)
                }
                .padding(.leading, leadingInset)
                .padding(.trailing, 14)
                .padding(.vertical, isCompactHeight ? 8 : 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(height: bannerHeight)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Cover & Progress Helpers

private struct PrismIslandCoverImage: View {
    let jpegData: Data?
    let accent: Color
    var iconSize: CGFloat = 26

    var body: some View {
        #if canImport(UIKit)
        if let jpegData, let uiImage = UIImage(data: jpegData) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
        } else {
            fallbackArt
        }
        #else
        fallbackArt
        #endif
    }

    private var fallbackArt: some View {
        ZStack {
            LinearGradient(
                colors: [accent.opacity(0.85), accent.opacity(0.32), Color.black],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.75))
        }
    }
}

private struct PrismIslandMiniArtworkView: View {
    let jpegData: Data?
    let accent: Color
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .overlay {
                PrismIslandCoverImage(
                    jpegData: jpegData,
                    accent: accent,
                    iconSize: max(9, size * 0.52)
                )
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
            )
    }
}

private struct PrismIslandProgressBar: View {
    let state: PrismLiveActivityAttributes.ContentState
    let accent: Color

    var body: some View {
        if state.isPlaying,
           state.elapsedSeconds.isFinite,
           state.durationSeconds.isFinite,
           state.durationSeconds > 1 {
            let start = state.updatedAt.addingTimeInterval(-max(0, state.elapsedSeconds))
            let end = start.addingTimeInterval(state.durationSeconds)
            if end > start {
                ProgressView(timerInterval: start...end, countsDown: false) {
                    EmptyView()
                } currentValueLabel: {
                    EmptyView()
                }
                .labelsHidden()
                .progressViewStyle(.linear)
                .tint(accent)
                .frame(height: 4)
            } else {
                staticBar
            }
        } else {
            staticBar
        }
    }

    private var staticBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.16))
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent, Color.white.opacity(0.90)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(3, geo.size.width * CGFloat(state.progressFraction)))
            }
        }
        .frame(height: 3)
    }
}

private extension Color {
    init(prismIslandHex hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}
#endif
