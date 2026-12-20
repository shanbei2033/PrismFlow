import SwiftUI
import UniformTypeIdentifiers

// MARK: - Standalone Online Sources Manager View (GDStudio / Built-in / LX Music .js & .json + Batch Speed Test)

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
            VStack(alignment: .leading, spacing: 12) {
                PrismPageHeader(
                    title: PrismL10n.tr("在线音源管理", "Online Sources"),
                    subtitle: PrismL10n.tr("内置多平台音源与落雪 (LX Music) 脚本管理", "Built-in sources & LX Music scripts"),
                    onBack: onBack
                )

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
