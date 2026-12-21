import AVKit
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - AirPlay Route Picker Wrapper

public struct AirPlayRoutePickerView: UIViewRepresentable {
    public let tintColor: UIColor
    public let activeTintColor: UIColor

    public init(tintColor: UIColor = .label, activeTintColor: UIColor = .systemIndigo) {
        self.tintColor = tintColor
        self.activeTintColor = activeTintColor
    }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.prioritizesVideoDevices = false
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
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
    @Environment(\.prismLanguage) private var prismLanguage
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?
    public let onOpenOnlineSources: () -> Void
    public let onOpenEqualizer: () -> Void
    public let onOpenLyricsSettings: () -> Void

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
        onOpenEqualizer: @escaping () -> Void = {},
        onOpenLyricsSettings: @escaping () -> Void = {}
    ) {
        self.onBack = onBack
        self.onOpenOnlineSources = onOpenOnlineSources
        self.onOpenEqualizer = onOpenEqualizer
        self.onOpenLyricsSettings = onOpenLyricsSettings
    }

    private var enabledLyricSourceCount: Int {
        let s = appState.settings
        return [
            s.amllLyricsEnabled,
            s.unisonLyricsEnabled,
            s.netEaseLyricsEnabled,
            s.qqLyricsEnabled,
            s.lrcLibLyricsEnabled,
        ].filter { $0 }.count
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

    private var selectedLanguage: PrismAppLanguage {
        PrismAppLanguage.parse(appState.settings.preferredLanguage)
    }

    private var selectedLanguageLabel: String {
        switch selectedLanguage {
        case .system: return PrismL10n.tr("跟随系统", "跟隨系統", "System")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }

    public var body: some View {
        let _ = prismLanguage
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

                    NavigationLink {
                        LanguageSelectionListView()
                            .prismPushedScreen()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "globe")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.primary)
                                .frame(width: 24)
                            Text(PrismL10n.tr("语言", "語言", "Language"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                            Spacer(minLength: 4)
                            Text(selectedLanguageLabel)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant.opacity(0.75))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(minHeight: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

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

                // MARK: EQ
                PrismSectionHeader(title: PrismL10n.tr("EQ", "EQ"))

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
                                Text(PrismL10n.tr("10段EQ", "10-Band EQ"))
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

                // MARK: Apple Music (System Playback Fallback & Companion Linkage)
                PrismSectionHeader(title: PrismL10n.tr("Apple Music", "Apple Music"))

                appleMusicCard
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

                // MARK: Lyrics Sources & Display (Dedicated Sub-Screen)
                PrismSectionHeader(title: PrismL10n.tr("歌词", "Lyrics"))

                Button(action: onOpenLyricsSettings) {
                    HStack(spacing: 13) {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(colors.primary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("歌词来源与显示", "Lyrics Sources & Display"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(colors.onSurface)
                            Text(
                                PrismL10n.tr(
                                    "已启用 \(enabledLyricSourceCount)/5 个来源 · \(appState.settings.lyricFontSizePt) pt",
                                    "\(enabledLyricSourceCount)/5 sources enabled · \(appState.settings.lyricFontSizePt) pt"
                                )
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Spacer(minLength: 4)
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

    private var appleMusicStatusText: (String, Color, Color) {
        switch appState.appleMusicAuthStatus {
        case .authorized:
            return (PrismL10n.tr("已授权", "Authorized"), colors.onPrimaryContainer, colors.primaryContainer)
        case .notDetermined:
            return (PrismL10n.tr("未授权", "Not authorized"), colors.onSurfaceVariant, colors.surface)
        case .denied:
            return (PrismL10n.tr("已拒绝", "Denied"), colors.error, colors.error.opacity(0.14))
        case .restricted:
            return (PrismL10n.tr("权限受限", "Restricted"), colors.onSurfaceVariant, colors.surface)
        case .unavailable:
            return (PrismL10n.tr("不可用", "Unavailable"), colors.onSurfaceVariant, colors.surface)
        }
    }

    private var appleMusicCard: some View {
        let (badgeText, badgeFg, badgeBg) = appleMusicStatusText
        let auth = appState.appleMusicAuthStatus

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(prismHex: 0xFA233B).opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: "applelogo")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color(prismHex: 0xFA233B))
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Apple Music")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                        Text(badgeText)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(badgeFg)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(badgeBg))
                    }
                    Text(
                        auth == .authorized
                            ? PrismL10n.tr("媒体资料库已就绪，可开启音源补齐或系统联动", "Media library ready for catalog fallback and companion sync")
                            : PrismL10n.tr("授权媒体与 Apple Music 权限以启用播放补齐与系统联动", "Authorize Media & Apple Music access for playback & linkage")
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(colors.onSurfaceVariant)
                }

                Spacer(minLength: 4)

                if auth == .notDetermined {
                    PrismGlassPillButton(title: PrismL10n.tr("授权", "Authorize")) {
                        Task { await appState.requestAppleMusicAuthorization() }
                    }
                } else if auth == .denied {
                    PrismGlassPillButton(title: PrismL10n.tr("去设置", "Settings")) {
                        #if canImport(UIKit)
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                        #endif
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider().overlay(colors.outlineVariant.opacity(0.45))

            Toggle(isOn: Binding(
                get: { appState.settings.appleMusicSourceEnabled },
                set: { value in appState.setAppleMusicSourceEnabled(value) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PrismL10n.tr("Apple Music 音源补齐 / 在线兜底", "Apple Music Source Fallback"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.onSurface)
                    Text(PrismL10n.tr("在线曲目暂无可用音源时通过系统 Apple Music 播放（需订阅）", "Fall back to system Apple Music playback when online sources fail (subscription required)"))
                        .font(.system(size: 12))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .tint(colors.primary)
            .disabled(auth == .unavailable || auth == .restricted)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            Divider().overlay(colors.outlineVariant.opacity(0.45))

            Toggle(isOn: Binding(
                get: { appState.settings.appleMusicCompanionSyncEnabled },
                set: { value in appState.setAppleMusicCompanionSyncEnabled(value) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PrismL10n.tr("系统 Apple Music 播控联动", "System Apple Music Companion Sync"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.onSurface)
                    Text(PrismL10n.tr("在系统音乐 App 播放时自动同步封面、进度与逐字歌词", "Automatically sync artwork, timeline & word-synced lyrics when playing in Music.app"))
                        .font(.system(size: 12))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .tint(colors.primary)
            .disabled(auth == .unavailable || auth == .restricted)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            Divider().overlay(colors.outlineVariant.opacity(0.45))

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.top, 1)
                Text(
                    PrismL10n.tr(
                        "Apple Music 曲目由系统音乐服务播放（受 DRM 保护），不经过应用内 10段EQ 与本地音频缓存。",
                        "Apple Music tracks play via the system Music daemon (DRM-protected) and bypass in-app 10-Band EQ and local audio cache."
                    )
                )
                .font(.system(size: 11.5))
                .foregroundStyle(colors.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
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
}

// MARK: - Native List-Style Language Selection Screen

public struct LanguageSelectionListView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var prismLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    public init() {}

    private var selectedLanguage: PrismAppLanguage {
        PrismAppLanguage.parse(appState.settings.preferredLanguage)
    }

    private let options: [PrismAppLanguage] = [.system, .zhHans, .zhHant, .en]

    private func rowTitle(for option: PrismAppLanguage) -> String {
        switch option {
        case .system: return PrismL10n.tr("跟随系统", "跟隨系統", "System")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }

    private func rowSubtitle(for option: PrismAppLanguage) -> String? {
        guard option == .system else { return nil }
        let resolvedName = PrismAppLanguage.resolveSystem().nativeDisplayName
        return PrismL10n.tr(
            "当前系统语言：\(resolvedName)",
            "目前系統語言：\(resolvedName)",
            "System default: \(resolvedName)"
        )
    }

    public var body: some View {
        let _ = prismLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                PrismPageHeader(
                    title: PrismL10n.tr("语言", "語言", "Language"),
                    onBack: { dismiss() }
                )

                VStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        let isSelected = selectedLanguage == option
                        Button {
                            appState.updateSettings { $0.preferredLanguage = option.rawValue }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rowTitle(for: option))
                                        .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(colors.onSurface)
                                    if let subtitle = rowSubtitle(for: option) {
                                        Text(subtitle)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                    }
                                }
                                Spacer(minLength: 8)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .frame(minHeight: 52)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])

                        if index < options.count - 1 {
                            Divider()
                                .overlay(colors.outlineVariant.opacity(0.45))
                                .padding(.leading, 16)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(colors.surfaceVariant.opacity(0.75))
                )
                .padding(.horizontal, PrismMetrics.horizontalPadding)
                .padding(.top, 6)
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
    }
}

