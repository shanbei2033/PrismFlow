import SwiftUI
import UniformTypeIdentifiers

// MARK: - Standalone Online Sources Manager View (GDStudio / Built-in / LX Music .js & .json + Batch Speed Test)

public struct OnlineSourcesView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?

    @State private var subscriptionUrl = ""
    @State private var isSubscribing = false
    @State private var showScriptPicker = false
    @State private var showNetEaseLogin = false
    @State private var showNetEaseAccountActions = false

    public init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    public var body: some View {
        let _ = appLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PrismPageHeader(
                    title: PrismL10n.tr("在线音源管理", "Online Sources"),
                    subtitle: PrismL10n.tr("内置多平台音源与落雪 (LX Music) 脚本管理", "Built-in sources & LX Music scripts"),
                    onBack: onBack
                )

                // NetEase VIP Priority Status Banner
                Button {
                    if appState.netEaseAccount.isAuthenticated {
                        showNetEaseAccountActions = true
                    } else {
                        showNetEaseLogin = true
                    }
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color(prismHex: 0xE62E2D).opacity(0.16))
                                .frame(width: 40, height: 40)
                            Image(systemName: appState.netEaseAccount.isVipAuthenticated ? "crown.fill" : "music.note.house.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(appState.netEaseAccount.isVipAuthenticated ? Color(prismHex: 0xF5B642) : Color(prismHex: 0xE62E2D))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(
                                    appState.netEaseAccount.isAuthenticated
                                        ? (appState.netEaseAccount.profile?.nickname ?? PrismL10n.tr("网易云音乐已连接", "NetEase Connected"))
                                        : PrismL10n.tr("登录网易云音乐账号", "Sign in to NetEase Cloud Music")
                                )
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                                .lineLimit(1)

                                if appState.netEaseAccount.isVipAuthenticated {
                                    Text(PrismL10n.tr("黑胶 VIP · 优先直连", "VIP · Priority"))
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(Color(prismHex: 0x3D2600))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2.5)
                                        .background(Capsule().fill(Color(prismHex: 0xF6C967)))
                                }
                            }
                            Text(
                                appState.netEaseAccount.isVipAuthenticated
                                    ? PrismL10n.tr("搜索与播放优先使用你的网易云黑胶 VIP 无损官方直连", "Search & streaming prioritize your official NetEase VIP stream")
                                    : PrismL10n.tr("支持扫码或 Cookie 绑定，VIP 账号自动开启官方无损优先直连", "Scan QR or import Cookie to unlock official NetEase VIP priority")
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(colors.surfaceVariant.opacity(0.78))
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Content-Layer Quality Selector (never Liquid Glass inside scrolling content)
                PrismSectionHeader(title: PrismL10n.tr("在线播放音质", "Streaming quality"))
                HStack(spacing: 8) {
                    ForEach(OnlineQualityPreference.allCases, id: \.self) { quality in
                        let selected = appState.settings.onlineQuality == quality
                        Button {
                            appState.updateSettings { $0.onlineQuality = quality }
                        } label: {
                            Text(quality.displayName)
                                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? colors.onPrimary : colors.onSurface)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 42)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(selected ? colors.primary : colors.surfaceVariant)
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            selected ? Color.clear : colors.outlineVariant.opacity(0.65),
                                            lineWidth: 0.75
                                        )
                                )
                        }
                        .buttonStyle(PrismPressScaleButtonStyle())
                    }
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // One-tap Test All Sources bar
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            PrismL10n.tr(
                                "已启用 \(appState.sourceGroups.filter(\.enabled).count) / \(appState.sourceGroups.count) 个音源",
                                "\(appState.sourceGroups.filter(\.enabled).count) of \(appState.sourceGroups.count) enabled"
                            )
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onSurface)
                        Text(PrismL10n.tr("使用多首热门曲目实测真实响应延迟与可用率", "Probes multiple popular tracks for real latency & health"))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    Spacer()
                    PrismGlassPillButton(
                        title: appState.isTestingAllSources
                            ? PrismL10n.tr("测速中…", "Testing…")
                            : PrismL10n.tr("一键测速全部音源", "Test All"),
                        systemName: appState.isTestingAllSources ? nil : "gauge.with.dots.needle.67percent",
                        prominent: true,
                        useGlass: false
                    ) {
                        Task { await appState.testAllSourceGroups() }
                    }
                    .disabled(appState.isTestingAllSources || appState.sourceGroups.isEmpty)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(colors.surfaceVariant.opacity(0.78))
                )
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
                            .frame(height: 44)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(colors.surface))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(colors.outlineVariant, lineWidth: 0.75))

                        PrismGlassPillButton(
                            title: isSubscribing ? PrismL10n.tr("订阅中…", "Adding…") : PrismL10n.tr("订阅", "Add"),
                            prominent: true,
                            useGlass: false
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
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.primary.opacity(0.12))
                        )
                    }
                    .buttonStyle(PrismPressScaleButtonStyle())
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.surfaceVariant.opacity(0.75)))
                .padding(.horizontal, PrismMetrics.horizontalPadding)
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .sheet(isPresented: $showNetEaseLogin) {
            NetEaseLoginSheet()
        }
        .confirmationDialog(
            appState.netEaseAccount.profile?.nickname ?? PrismL10n.tr("网易云音乐账号", "NetEase Cloud Music"),
            isPresented: $showNetEaseAccountActions,
            titleVisibility: .visible
        ) {
            Button(PrismL10n.tr("刷新账号状态", "Refresh account status")) {
                Task { await appState.refreshNetEaseProfile() }
            }
            Button(PrismL10n.tr("切换 / 重新登录", "Switch / Sign in again")) {
                showNetEaseLogin = true
            }
            Button(PrismL10n.tr("退出登录", "Sign Out"), role: .destructive) {
                Task { await appState.signOutNetEaseAccount() }
            }
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
        }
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

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(group.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                        Text(group.builtIn ? PrismL10n.tr("内置", "Built-in") : (group.isLxScript ? "LX JS" : "JSON"))
                            .font(.system(size: 11, weight: .bold))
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
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: result.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                        Text(result.isSuccess ? "\(result.elapsedMs) ms" : result.outcome)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(result.isSuccess ? Color.green : colors.error)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill((result.isSuccess ? Color.green : colors.error).opacity(0.14))
                    )

                    if !result.title.isEmpty {
                        Text("♪ \(result.title) · \(result.effectiveProvider)")
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    } else if let status = result.httpStatus {
                        Text("HTTP \(status)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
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
                        Text(isTesting ? PrismL10n.tr("测速中…", "Testing…") : PrismL10n.tr("测速", "Test"))
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(colors.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(colors.primary.opacity(0.12)))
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
