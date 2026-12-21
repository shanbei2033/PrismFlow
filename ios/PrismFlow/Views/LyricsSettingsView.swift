import SwiftUI

// MARK: - Dedicated Lyrics Sources & Display Settings Screen

public struct LyricsSettingsView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?

    public init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    private var offsetSummary: String {
        let ms = appState.settings.lyricOffsetMs
        if ms == 0 {
            return PrismL10n.tr("0 ms（默认同步）", "0 ms (Default sync)")
        }
        let sign = ms > 0 ? "+" : ""
        return "\(sign)\(ms) ms"
    }

    public var body: some View {
        let _ = appLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                PrismPageHeader(
                    title: PrismL10n.tr("歌词来源与显示", "Lyrics Sources & Display"),
                    onBack: onBack
                )

                // MARK: Display & Font Size
                PrismSectionHeader(title: PrismL10n.tr("歌词显示", "Display"))

                VStack(spacing: 0) {
                    // Lyric font size 20-44pt
                    HStack {
                        Text(PrismL10n.tr("歌词字号", "Lyric font size"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onSurface)
                        Spacer()
                        Button {
                            appState.setLyricFontSize(appState.settings.lyricFontSizePt - LyricSizeConstraints.stepPt)
                        } label: {
                            Text("A−")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 44, height: 36)
                        }
                        .disabled(appState.settings.lyricFontSizePt <= LyricSizeConstraints.minPt)

                        Text("\(appState.settings.lyricFontSizePt) pt")
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(colors.primary)
                            .frame(minWidth: 46)

                        Button {
                            appState.setLyricFontSize(appState.settings.lyricFontSizePt + LyricSizeConstraints.stepPt)
                        } label: {
                            Text("A+")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 44, height: 36)
                        }
                        .disabled(appState.settings.lyricFontSizePt >= LyricSizeConstraints.maxPt)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    // Live Font Preview
                    VStack(alignment: .leading, spacing: 4) {
                        Text(PrismL10n.tr("随光流动的逐字歌词预览", "Word-by-word lyrics preview"))
                            .font(.system(size: CGFloat(appState.settings.lyricFontSizePt), weight: .bold))
                            .foregroundStyle(colors.onSurface)
                            .lineLimit(2)
                        Text(PrismL10n.tr("翻译与副行将自动按 82% 对比度柔和呈现", "Translations render smoothly at 82% contrast"))
                            .font(.system(size: max(12, CGFloat(appState.settings.lyricFontSizePt) * 0.56), weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    // Timing offset summary + quick reset
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("全局歌词时间偏移", "Global timing offset"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(colors.onSurface)
                            Text(offsetSummary)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Spacer()
                        if appState.settings.lyricOffsetMs != 0 {
                            Button(PrismL10n.tr("重置", "Reset")) {
                                appState.resetLyricOffset()
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.primary)
                            .frame(minWidth: 44, minHeight: 36)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Online Lyrics Sources
                PrismSectionHeader(title: PrismL10n.tr("在线歌词源", "Online Lyrics Sources"))

                if !appState.settings.onlineMaterialsEnabled {
                    Text(PrismL10n.tr("“在线资料总开关”已关闭，以下开关将保存为偏好并在开启后生效。", "Online materials is off — these toggles are saved and apply once re-enabled."))
                        .font(.system(size: 12))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, PrismMetrics.horizontalPadding)
                        .padding(.bottom, 6)
                }

                VStack(spacing: 0) {
                    lyricSourceToggle(
                        title: PrismL10n.tr("AMLL 逐字歌词 (TTML)", "AMLL Word-Synced (TTML)"),
                        subtitle: PrismL10n.tr("优先匹配 AMLL API 与静态镜像逐字时间轴", "Prefer AMLL API & static mirror word-by-word TTML"),
                        isOn: Binding(
                            get: { appState.settings.amllLyricsEnabled },
                            set: { v in appState.updateSettings { $0.amllLyricsEnabled = v } }
                        )
                    )
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    lyricSourceToggle(
                        title: PrismL10n.tr("社区 TTML 歌词库 (LunaBeat / Zennmn)", "Community TTML Hubs (LunaBeat / Zennmn)"),
                        subtitle: PrismL10n.tr("Apple Music 社区逐字歌词与双语翻译源", "Community word-synced TTML & bilingual translations"),
                        isOn: Binding(
                            get: { appState.settings.unisonLyricsEnabled },
                            set: { v in appState.updateSettings { $0.unisonLyricsEnabled = v } }
                        )
                    )
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    lyricSourceToggle(
                        title: PrismL10n.tr("网易云歌词 (YRC/LRC)", "NetEase Lyrics (YRC/LRC)"),
                        subtitle: PrismL10n.tr("国内高速直连，支持逐字与中文翻译回填", "Fast China routing with word timing & CN translations"),
                        isOn: Binding(
                            get: { appState.settings.netEaseLyricsEnabled },
                            set: { v in appState.updateSettings { $0.netEaseLyricsEnabled = v } }
                        )
                    )
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    lyricSourceToggle(
                        title: PrismL10n.tr("QQ / 酷狗公开歌词 (LRC)", "QQ & Kugou Public Lyrics (LRC)"),
                        subtitle: PrismL10n.tr("华语与流行曲库公开 LRC 及翻译补充源", "Public C-pop & mainstream LRC with CN translations"),
                        isOn: Binding(
                            get: { appState.settings.qqLyricsEnabled },
                            set: { v in appState.updateSettings { $0.qqLyricsEnabled = v } }
                        )
                    )
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    lyricSourceToggle(
                        title: "LRCLIB",
                        subtitle: PrismL10n.tr("开源社区同步歌词库", "Open synced lyrics database"),
                        isOn: Binding(
                            get: { appState.settings.lrcLibLyricsEnabled },
                            set: { v in appState.updateSettings { $0.lrcLibLyricsEnabled = v } }
                        )
                    )
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
    }

    private func lyricSourceToggle(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onSurface)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(colors.onSurfaceVariant)
            }
        }
        .tint(colors.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
