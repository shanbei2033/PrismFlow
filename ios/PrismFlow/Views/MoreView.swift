import SwiftUI

// MARK: - More Hub View (Albums, HITS Radio, Search, Online Sources, Settings)

public struct MoreView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(PrismUIState.self) private var uiState

    public let onSelectDestination: (PrismMoreDestination) -> Void

    public init(onSelectDestination: @escaping (PrismMoreDestination) -> Void) {
        self.onSelectDestination = onSelectDestination
    }

    public var body: some View {
        let _ = appLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                PrismPageHeader(title: PrismL10n.tr("更多", "More"))

                VStack(spacing: 0) {
                    PrismOptionRow(
                        systemName: "gearshape",
                        title: PrismL10n.tr("设置", "Settings"),
                        subtitle: PrismL10n.tr("外观、液态玻璃、本地曲库、歌词与诊断", "Appearance, Liquid Glass, local library, lyrics & diagnostics")
                    ) {
                        onSelectDestination(.settings)
                    }

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "waveform.badge.magnifyingglass",
                        title: PrismL10n.tr("音源管理", "Online Sources"),
                        subtitle: PrismL10n.tr("内置音源、落雪 (LX Music) 脚本导入与音质", "Built-in sources, LX Music scripts & streaming quality")
                    ) {
                        onSelectDestination(.onlineSources)
                    }

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "square.stack",
                        title: PrismL10n.tr("专辑", "Albums"),
                        subtitle: PrismL10n.tr("\(uiState.albumGroups.count) 张专辑", "\(uiState.albumGroups.count) albums")
                    ) {
                        onSelectDestination(.albums)
                    }

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "dot.radiowaves.left.and.right",
                        title: PrismL10n.tr("HITS 电台", "HITS Radio"),
                        subtitle: PrismL10n.tr("24 小时实时节目单与直播", "Live broadcast schedule & station")
                    ) {
                        onSelectDestination(.radio)
                    }

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "magnifyingglass",
                        title: PrismL10n.tr("搜索", "Search"),
                        subtitle: PrismL10n.tr("同时查找本地曲库与在线可播曲目", "Search local library and streamable online music")
                    ) {
                        onSelectDestination(.search)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(colors.surfaceVariant.opacity(0.75))
                )
                .padding(.horizontal, PrismMetrics.horizontalPadding)
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
    }
}
