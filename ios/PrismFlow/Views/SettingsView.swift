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

    @State private var cacheLimitText = ""
    @State private var showFolderPicker = false
    @State private var showFilesPicker = false
    @State private var showClearAudioCacheConfirm = false
    @State private var showClearArtworkCacheConfirm = false
    @State private var exportedLogURL: URL?

    public init(
        onBack: (() -> Void)? = nil,
        onOpenOnlineSources: @escaping () -> Void = {}
    ) {
        self.onBack = onBack
        self.onOpenOnlineSources = onOpenOnlineSources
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

                    PrismOptionRow(
                        systemName: "waveform.badge.magnifyingglass",
                        title: PrismL10n.tr("音源管理（落雪 / 内置）", "Online Sources Manager"),
                        subtitle: PrismL10n.tr(
                            "已启用 \(appState.sourceGroups.filter(\.enabled).count) 个音源 · 音质 \(appState.settings.onlineQuality.displayName)",
                            "\(appState.sourceGroups.filter(\.enabled).count) enabled · \(appState.settings.onlineQuality.rawValue)"
                        ),
                        action: onOpenOnlineSources
                    )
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

// MARK: - Online Sources Manager View (GDStudio / Built-in / LX Music JS & JSON Import & Subscription)

public struct OnlineSourcesView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?

    @State private var subscriptionUrl = ""
    @State private var isSubscribing = false
    @State private var showScriptPicker = false

    public init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                PrismPageHeader(
                    title: PrismL10n.tr("音源管理", "Online Sources"),
                    subtitle: PrismL10n.tr("内置音源与落雪 (LX Music) 脚本管理", "Built-in sources & LX Music scripts"),
                    onBack: onBack
                )

                // Quality preference
                PrismSectionHeader(title: PrismL10n.tr("在线播放音质", "Streaming quality"))
                HStack(spacing: 8) {
                    ForEach(OnlineQualityPreference.allCases, id: \.self) { quality in
                        let selected = appState.settings.onlineQuality == quality
                        Button {
                            appState.updateSettings { $0.onlineQuality = quality }
                        } label: {
                            Text(quality.displayName)
                                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? colors.onPrimaryContainer : colors.onSurface)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(selected ? colors.primaryContainer : colors.surfaceVariant)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Import & Subscribe LX Music (.js / .json)
                PrismSectionHeader(title: PrismL10n.tr("导入或订阅落雪音源", "Import or subscribe LX source"))
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("https://.../source.js", text: $subscriptionUrl)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.system(size: 14))
                            .padding(.horizontal, 12)
                            .frame(height: 42)
                            .background(RoundedRectangle(cornerRadius: 12).fill(colors.surface))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(colors.outlineVariant, lineWidth: 0.75))

                        PrismGlassPillButton(
                            title: isSubscribing ? PrismL10n.tr("订阅中…", "Adding…") : PrismL10n.tr("订阅", "Add"),
                            prominent: true
                        ) {
                            let url = subscriptionUrl
                            isSubscribing = true
                            Task {
                                await appState.subscribeSource(urlString: url)
                                isSubscribing = false
                                subscriptionUrl = ""
                            }
                        }
                        .disabled(isSubscribing || subscriptionUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    Button {
                        showScriptPicker = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.badge.plus")
                            Text(PrismL10n.tr("从「文件」导入本地 .js / .json 音源", "Import local .js / .json source from Files"))
                                .font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(colors.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.primary.opacity(0.12))
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Source Groups List
                PrismSectionHeader(title: PrismL10n.tr("可用音源列表", "Available sources"))

                if appState.sourceGroups.isEmpty {
                    PrismEmptyStateView(
                        title: PrismL10n.tr("暂无音源", "No sources configured"),
                        detail: PrismL10n.tr("导入落雪音源脚本或订阅链接即可拓展在线播放源。", "Import an LX script or subscription URL to add sources."),
                        systemName: "waveform"
                    )
                } else {
                    VStack(spacing: 10) {
                        ForEach(appState.sourceGroups) { group in
                            sourceGroupCard(group)
                        }
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .sheet(isPresented: $showScriptPicker) {
            DocumentPickerView(
                contentTypes: [.json, .javaScript, .plainText, UTType(filenameExtension: "js")].compactMap { $0 },
                allowsMultipleSelection: false
            ) { urls in
                if let first = urls.first {
                    Task { await appState.importSourceFile(url: first) }
                }
            }
        }
    }

    private func sourceGroupCard(_ group: SourceGroup) -> some View {
        let result = appState.sourceCheckResults[group.id]
        let isTesting = appState.testingSourceGroupIds.contains(group.id)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(group.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                        Text(group.builtIn ? PrismL10n.tr("内置", "Built-in") : (group.isLxScript ? "LX JS" : "JSON"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(colors.onPrimaryContainer)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(colors.primaryContainer))
                    }
                    if !group.providers.isEmpty {
                        Text(group.providers.joined(separator: " · "))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { group.enabled },
                    set: { _ in appState.toggleSourceGroup(id: group.id) }
                ))
                .labelsHidden()
                .tint(colors.primary)
            }

            if let result {
                HStack(spacing: 6) {
                    Image(systemName: result.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result.isSuccess ? .green : colors.error)
                        .font(.system(size: 13))
                    Text("\(result.outcome) · \(result.elapsedMs) ms" + (result.httpStatus.map { " · HTTP \($0)" } ?? ""))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }

            HStack(spacing: 12) {
                Button {
                    Task { await appState.testSourceGroup(group) }
                } label: {
                    HStack(spacing: 5) {
                        if isTesting {
                            ProgressView().scaleEffect(0.75)
                        } else {
                            Image(systemName: "bolt.horizontal")
                        }
                        Text(isTesting ? PrismL10n.tr("测试中…", "Testing…") : PrismL10n.tr("测试连通性", "Test source"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(colors.primary)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .disabled(isTesting)

                Spacer()

                if !group.builtIn {
                    Button(role: .destructive) {
                        appState.removeSourceGroup(id: group.id)
                    } label: {
                        Label(PrismL10n.tr("删除", "Delete"), systemImage: "trash")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.error)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(colors.surfaceVariant.opacity(0.78))
        )
    }
}
