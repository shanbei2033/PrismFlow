import AVKit
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - AirPlay Route Picker Wrapper

public struct AirPlayRoutePickerView: UIViewRepresentable {
    public let tintColor: UIColor

    public init(tintColor: UIColor = .label) {
        self.tintColor = tintColor
    }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = .systemIndigo
        picker.prioritizesVideoDevices = false
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
    }
}

// MARK: - Diagnostics Share Sheet Wrapper

public struct ShareSheetView: UIViewControllerRepresentable {
    public let activityItems: [Any]

    public init(activityItems: [Any]) {
        self.activityItems = activityItems
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Settings View (100% Parity with Android + Desktop Online Sources Manager)

public struct SettingsView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?
    public let onOpenOnlineSources: () -> Void
    public let onOpenEqualizer: () -> Void

    @State private var cacheLimitText = ""
    @State private var showFolderPicker = false
    @State private var showFilesPicker = false
    @State private var showClearAudioCacheConfirm = false
    @State private var showClearArtworkCacheConfirm = false
    @State private var showNetEaseLogin = false
    @State private var exportedLogURL: URL?

    public init(
        onBack: (() -> Void)? = nil,
        onOpenOnlineSources: @escaping () -> Void = {},
        onOpenEqualizer: @escaping () -> Void = {}
    ) {
        self.onBack = onBack
        self.onOpenOnlineSources = onOpenOnlineSources
        self.onOpenEqualizer = onOpenEqualizer
    }

    private var parsedCacheLimit: Double? {
        let normalized = cacheLimitText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "，", with: ".")
            .replacingOccurrences(of: "．", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value.isFinite, value >= 0.25, value <= 16.0 else {
            return nil
        }
        return value
    }

    private var glassStatus: PrismGlassRendererStatus {
        PrismGlassRendererStatus.resolve(
            enabled: appState.settings.liquidGlassEnabled,
            reduceTransparency: reduceTransparency
        )
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                PrismPageHeader(title: PrismL10n.tr("设置", "Settings"), onBack: onBack)

                // MARK: Appearance
                PrismSectionHeader(title: PrismL10n.tr("外观与动效", "Appearance & Motion"))

                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        themeChip(.dark, title: PrismL10n.tr("深色", "Dark"))
                        themeChip(.light, title: PrismL10n.tr("浅色", "Light"))
                        themeChip(.system, title: PrismL10n.tr("跟随系统", "System"))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    Toggle(isOn: Binding(
                        get: { appState.settings.liquidGlassEnabled },
                        set: { value in appState.updateSettings { $0.liquidGlassEnabled = value } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("液态玻璃", "Liquid Glass"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                            Text(glassStatus.localizedDescription)
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .tint(colors.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    Toggle(isOn: Binding(
                        get: { appState.settings.reduceAnimations },
                        set: { value in appState.updateSettings { $0.reduceAnimations = value } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("减弱动态效果", "Reduce animations"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(colors.onSurface)
                            Text(PrismL10n.tr("暂停播放页流动水纹与过渡缩放", "Pause fluid ambient motion and transitions"))
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .tint(colors.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Audio & Equalizer
                PrismSectionHeader(title: PrismL10n.tr("音效与均衡器", "Audio & Equalizer"))

                Button(action: onOpenEqualizer) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(colors.primaryContainer)
                                .frame(width: 40, height: 40)
                            Image(systemName: "slider.vertical.3")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(colors.onPrimaryContainer)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(PrismL10n.tr("10 段均衡器", "10-Band Equalizer"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.onSurface)
                                Text(
                                    appState.equalizerState.enabled
                                        ? PrismL10n.tr("已开启", "ON")
                                        : PrismL10n.tr("已关闭", "OFF")
                                )
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(appState.equalizerState.enabled ? colors.onPrimaryContainer : colors.onSurfaceVariant)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(
                                    Capsule().fill(
                                        appState.equalizerState.enabled ? colors.primaryContainer : colors.surface
                                    )
                                )
                            }
                            Text(PrismL10n.tr("31Hz–16kHz 实时调音、预设与桌面端 PW-EQ1 分享码", "31Hz–16kHz real-time EQ, presets & desktop PW-EQ1 share codes"))
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: NetEase Cloud Music Account (VIP Priority)
                PrismSectionHeader(title: PrismL10n.tr("网易云音乐账号", "NetEase Cloud Music Account"))

                netEaseAccountCard
                    .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Online Materials, Sources & Auto Enrichment
                PrismSectionHeader(title: PrismL10n.tr("在线资料与音源", "Online Materials & Sources"))

                VStack(spacing: 0) {
                    Toggle(isOn: Binding(
                        get: { appState.settings.onlineMaterialsEnabled },
                        set: { value in appState.updateSettings { $0.onlineMaterialsEnabled = value } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("在线资料总开关", "Online materials"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                            Text(PrismL10n.tr("控制首页发现、在线搜播、自动封面、艺人头像与在线歌词", "Controls discovery, streaming, auto cover, portraits, and lyrics"))
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .tint(colors.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    Toggle(isOn: Binding(
                        get: { appState.settings.autoEnrichmentEnabled },
                        set: { value in appState.updateSettings { $0.autoEnrichmentEnabled = value } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("自动补全元数据与封面", "Auto metadata & cover enrichment"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(colors.onSurface)
                            Text(PrismL10n.tr("导入或浏览本地曲目时自动补全封面、艺人、专辑", "Automatically fill artwork, artist, and album tags"))
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .tint(colors.primary)
                    .disabled(!appState.settings.onlineMaterialsEnabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    Button(action: onOpenOnlineSources) {
                        HStack(spacing: 13) {
                            Image(systemName: "waveform.badge.magnifyingglass")
                                .font(.system(size: 19, weight: .medium))
                                .foregroundStyle(colors.primary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(PrismL10n.tr("在线音源管理", "Online Sources"))
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(colors.onSurface)
                                Text(
                                    PrismL10n.tr(
                                        "已启用 \(appState.sourceGroups.filter(\.enabled).count) 个音源 · 支持落雪脚本与一键测速",
                                        "\(appState.sourceGroups.filter(\.enabled).count) enabled · LX scripts & speed test"
                                    )
                                )
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer(minLength: 4)
                            Text(appState.settings.onlineQuality.rawValue.uppercased())
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(colors.onPrimaryContainer)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(colors.primaryContainer))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant.opacity(0.75))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .frame(minHeight: 54)
                        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Lyrics Sources & Display
                PrismSectionHeader(title: PrismL10n.tr("歌词来源与显示", "Lyrics Sources & Display"))

                VStack(spacing: 0) {
                    lyricSourceToggle(
                        title: "AMLL 逐字歌词",
                        subtitle: PrismL10n.tr("优先匹配 TTML 逐字时间轴", "Prefer word-by-word TTML timelines"),
                        isOn: Binding(
                            get: { appState.settings.amllLyricsEnabled },
                            set: { v in appState.updateSettings { $0.amllLyricsEnabled = v } }
                        )
                    )
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    lyricSourceToggle(
                        title: PrismL10n.tr("网易云歌词 (YRC/LRC)", "NetEase Lyrics (YRC/LRC)"),
                        subtitle: PrismL10n.tr("国内高速直连，支持逐字与翻译", "Fast China routing with word timing & translations"),
                        isOn: Binding(
                            get: { appState.settings.netEaseLyricsEnabled },
                            set: { v in appState.updateSettings { $0.netEaseLyricsEnabled = v } }
                        )
                    )
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    lyricSourceToggle(
                        title: PrismL10n.tr("QQ 音乐歌词 (QRC)", "QQ Music Lyrics (QRC)"),
                        subtitle: PrismL10n.tr("华语与流行曲库补充源", "C-pop & mainstream catalog source"),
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
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    lyricSourceToggle(
                        title: "Unison",
                        subtitle: PrismL10n.tr("精选逐字歌词源", "Curated word-timed lyrics"),
                        isOn: Binding(
                            get: { appState.settings.unisonLyricsEnabled },
                            set: { v in appState.updateSettings { $0.unisonLyricsEnabled = v } }
                        )
                    )
                    Divider().overlay(colors.outlineVariant.opacity(0.45))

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
                    .padding(.vertical, 8)
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Local Library
                PrismSectionHeader(title: PrismL10n.tr("本地曲库", "Local library"))

                VStack(spacing: 0) {
                    PrismOptionRow(
                        systemName: "folder",
                        title: PrismL10n.tr("管理音乐来源", "Manage music sources"),
                        subtitle: PrismL10n.tr("\(appState.sources.count) 个已授权位置", "\(appState.sources.count) authorized locations")
                    ) {
                        appState.activeSheet = .manageSources
                    }
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    PrismOptionRow(
                        systemName: "folder.badge.plus",
                        title: PrismL10n.tr("添加文件夹", "Add folder"),
                        isEnabled: !appState.isImporting
                    ) { showFolderPicker = true }
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    PrismOptionRow(
                        systemName: "doc.badge.plus",
                        title: PrismL10n.tr("导入音乐文件", "Import music files"),
                        isEnabled: !appState.isImporting
                    ) { showFilesPicker = true }
                    Divider().overlay(colors.outlineVariant.opacity(0.45))
                    PrismOptionRow(
                        systemName: "arrow.clockwise",
                        title: PrismL10n.tr("重新扫描", "Rescan"),
                        isEnabled: !appState.isImporting
                    ) {
                        Task { await appState.rescanLibrary() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Audio Output
                PrismSectionHeader(title: PrismL10n.tr("音频输出", "Audio output"))

                HStack(spacing: 12) {
                    Image(systemName: "airplayaudio")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(colors.primary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.availableOutputs.first(where: \.isSelected)?.name ?? PrismL10n.tr("系统默认输出", "System default"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onSurface)
                        Text(PrismL10n.tr("点击右侧按钮切换 AirPlay 或蓝牙设备", "Tap to choose AirPlay or Bluetooth route"))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    Spacer()
                    AirPlayRoutePickerView(tintColor: UIColor(colors.primary))
                        .frame(width: 36, height: 36)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Cache & Artwork Maintenance
                PrismSectionHeader(title: PrismL10n.tr("缓存与封面维护", "Cache & Artwork"))

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(PrismL10n.tr("在线音频缓存", "Online audio cache"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                        Text(appState.cacheUsageText.isEmpty ? PrismL10n.tr("保存在应用固定缓存目录", "Stored in app cache directory") : appState.cacheUsageText)
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)

                        HStack(spacing: 10) {
                            TextField("2.0", text: $cacheLimitText)
                                .keyboardType(.decimalPad)
                                .font(.system(size: 15))
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(RoundedRectangle(cornerRadius: 10).fill(colors.surface))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(colors.outlineVariant, lineWidth: 0.75))
                            Text("GB")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                            PrismGlassPillButton(title: PrismL10n.tr("保存", "Save")) {
                                if let limit = parsedCacheLimit {
                                    appState.setCacheLimit(gb: limit)
                                }
                            }
                            .disabled(parsedCacheLimit == nil)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 6)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "trash",
                        title: PrismL10n.tr("清除缓存歌曲", "Clear cached songs")
                    ) { showClearAudioCacheConfirm = true }

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "sparkles",
                        title: PrismL10n.tr("重新匹配缺失封面", "Retry missing artwork")
                    ) { appState.retryAllMissingArtwork() }

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "photo.on.rectangle.angled",
                        title: PrismL10n.tr("清除自动封面与头像缓存", "Clear auto artwork cache"),
                        subtitle: PrismL10n.tr("会完整保留你手动选择的封面与艺人头像", "Preserves all manual cover & portrait picks")
                    ) { showClearArtworkCacheConfirm = true }
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // MARK: Diagnostics
                PrismSectionHeader(title: PrismL10n.tr("诊断", "Diagnostics"))

                VStack(spacing: 0) {
                    PrismOptionRow(
                        systemName: "square.and.arrow.up",
                        title: PrismL10n.tr("导出诊断日志", "Export diagnostics log"),
                        subtitle: PrismL10n.tr("通过系统分享保存到「文件」或发送排查", "Share or save diagnostic log via Files")
                    ) {
                        exportedLogURL = appState.exportDiagnosticsFile()
                    }
                }
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .onAppear {
            let gb = appState.settings.audioCacheLimitGB
            cacheLimitText = gb.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(gb)) : String(format: "%.1f", gb)
        }
        .sheet(isPresented: $showFolderPicker) {
            DocumentPickerView(contentTypes: [.folder], allowsMultipleSelection: false) { urls in
                Task { await appState.importURLs(urls) }
            }
        }
        .sheet(isPresented: $showFilesPicker) {
            DocumentPickerView(contentTypes: [.audio], allowsMultipleSelection: true) { urls in
                Task { await appState.importURLs(urls) }
            }
        }
        .sheet(isPresented: $showNetEaseLogin) {
            NetEaseLoginSheet()
        }
        .sheet(isPresented: Binding(
            get: { exportedLogURL != nil },
            set: { if !$0 { exportedLogURL = nil } }
        )) {
            if let url = exportedLogURL {
                ShareSheetView(activityItems: [url])
            }
        }
        .alert(PrismL10n.tr("清除在线歌曲缓存？", "Clear online music cache?"), isPresented: $showClearAudioCacheConfirm) {
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
            Button(PrismL10n.tr("确认清除", "Clear"), role: .destructive) { appState.clearAudioCache() }
        } message: {
            Text(PrismL10n.tr("不会删除曲库和歌单。", "Your library and playlists won't be affected."))
        }
        .alert(PrismL10n.tr("清除自动封面缓存？", "Clear auto artwork cache?"), isPresented: $showClearArtworkCacheConfirm) {
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
            Button(PrismL10n.tr("确认清除", "Clear"), role: .destructive) {
                Task { await appState.clearAutoArtworkCacheKeepingManual() }
            }
        } message: {
            Text(PrismL10n.tr("手动挑选的歌曲封面和艺人头像将被完整保留。", "Manual cover and artist portrait picks will be preserved."))
        }
    }

    private var netEaseAccountCard: some View {
        let account = appState.netEaseAccount
        return VStack(spacing: 0) {
            if account.isAuthenticated, let profile = account.profile {
                HStack(spacing: 12) {
                    ArtworkImageView(
                        uri: profile.avatarUrl,
                        cornerRadius: 22,
                        variantSeed: profile.userId,
                        targetPixelSize: 128,
                        onlineAllowed: appState.settings.onlineMaterialsEnabled
                    )
                    .frame(width: 44, height: 44)
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(profile.nickname.isEmpty ? PrismL10n.tr("网易云用户", "NetEase User") : profile.nickname)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                                .lineLimit(1)

                            if profile.isVip {
                                Text(PrismL10n.tr("黑胶 VIP · 优先直连", "VIP · Priority"))
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color(prismHex: 0x3D2600))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color(prismHex: 0xF6C967)))
                            } else {
                                Text(PrismL10n.tr("已连接", "Connected"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(colors.onPrimaryContainer)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(colors.primaryContainer))
                            }
                        }
                        Text(
                            profile.isVip
                                ? PrismL10n.tr("已启用网易云黑胶 VIP 官方完整音源优先直连", "Official NetEase VIP lossless & high-bitrate streaming active")
                                : PrismL10n.tr("已登录普通网易云账号，付费曲目将自动切往多平台完整音源", "Connected — VIP tracks automatically fall back to full multi-platform streams")
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(colors.onSurfaceVariant)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().overlay(colors.outlineVariant.opacity(0.45))

                HStack(spacing: 10) {
                    Button {
                        Task { await appState.refreshNetEaseProfile() }
                    } label: {
                        Label(PrismL10n.tr("刷新状态", "Refresh"), systemImage: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(colors.surface))
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        Task { await appState.signOutNetEaseAccount() }
                    } label: {
                        Label(PrismL10n.tr("退出登录", "Sign Out"), systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(colors.error)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(colors.error.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else {
                Button {
                    showNetEaseLogin = true
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color(prismHex: 0xE62E2D).opacity(0.15))
                                .frame(width: 40, height: 40)
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(Color(prismHex: 0xE62E2D))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("登录网易云音乐账号", "Sign in to NetEase Cloud Music"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                            Text(PrismL10n.tr("支持扫码 / Cookie 绑定，黑胶 VIP 优先直连官方完整无损音源", "QR code or Cookie sign-in — unlocks official VIP priority streaming"))
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
    }

    private func themeChip(_ mode: PrismThemeMode, title: String) -> some View {
        let selected = appState.settings.themeMode == mode
        return Button {
            appState.updateSettings { $0.themeMode = mode }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? colors.onPrimaryContainer : colors.onSurface)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 38)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(selected ? colors.primaryContainer : colors.surface)
                )
        }
        .buttonStyle(.plain)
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
        .disabled(!appState.settings.onlineMaterialsEnabled)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

