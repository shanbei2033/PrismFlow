import SwiftUI

// MARK: - Unified Local + Online Search View (1:1 Parity with PrismSearch)

public struct SearchView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?

    private enum SearchScope: String, CaseIterable, Identifiable {
        case all
        case local
        case online
        var id: String { rawValue }
    }

    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var scope: SearchScope = .all

    public init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var localMatches: [CatalogTrack] {
        guard !trimmedQuery.isEmpty else { return [] }
        return appState.snapshot.search(trimmedQuery)
    }

    private var onlineMatches: [CatalogTrack] {
        guard appState.settings.onlineMaterialsEnabled,
              !submittedQuery.isEmpty,
              submittedQuery == trimmedQuery else {
            return []
        }
        return appState.onlineSearchResults
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                PrismPageHeader(title: PrismL10n.tr("搜索", "Search"), onBack: onBack)

                PrismSearchBar(
                    text: $query,
                    placeholder: PrismL10n.tr("歌曲、艺人或专辑", "Songs, artists, or albums")
                ) {
                    runOnlineSearch()
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Scope filter chips
                HStack(spacing: 8) {
                    scopePill(.all, title: PrismL10n.tr("全部", "All"))
                    scopePill(.local, title: PrismL10n.tr("本地曲库", "Local"))
                    if appState.settings.onlineMaterialsEnabled {
                        scopePill(.online, title: PrismL10n.tr("在线歌曲", "Online"))
                    }
                    Spacer()
                    if appState.settings.onlineMaterialsEnabled && !trimmedQuery.isEmpty {
                        Button {
                            runOnlineSearch()
                        } label: {
                            Text(PrismL10n.tr("搜在线", "Search online"))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(colors.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)
                .padding(.vertical, 4)

                if trimmedQuery.isEmpty {
                    PrismEmptyStateView(
                        title: PrismL10n.tr("从一首歌开始", "Find a song"),
                        detail: PrismL10n.tr("即时筛选本地曲库，按搜索键查找在线可播曲目。", "Filter your library instantly or press Search for online tracks."),
                        systemName: "magnifyingglass"
                    )
                } else {
                    if (scope == .all || scope == .local) && !localMatches.isEmpty {
                        PrismSectionHeader(title: PrismL10n.tr("本地歌曲", "On this device"))
                        ForEach(localMatches) { track in
                            PrismTrackRowView(
                                track: track,
                                isCurrent: appState.playbackState.currentTrack?.id == track.id,
                                isResolving: appState.resolvingTrackId == track.id,
                                artworkRevision: appState.artworkRevision,
                                onlineAllowed: appState.settings.onlineMaterialsEnabled,
                                onPlay: { appState.playTrack(track, inContext: localMatches) },
                                onMenu: { appState.activeSheet = .trackOptions(track: track, contextTracks: localMatches) }
                            )
                            .onAppear {
                                appState.enrichVisibleTracks(ids: [track.id])
                            }
                        }
                    }

                    if (scope == .all || scope == .online) && appState.settings.onlineMaterialsEnabled {
                        if submittedQuery == trimmedQuery && !submittedQuery.isEmpty {
                            PrismSectionHeader(title: PrismL10n.tr("在线歌曲", "Online music"))
                            if appState.isSearchingOnline {
                                HStack(spacing: 10) {
                                    ProgressView().tint(colors.primary)
                                    Text(PrismL10n.tr("正在搜索在线曲库…", "Searching online…"))
                                        .font(.system(size: 14))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                            } else if onlineMatches.isEmpty {
                                Text(PrismL10n.tr("没有找到在线歌曲", "No online tracks found"))
                                    .font(.system(size: 14))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                                    .padding(.vertical, 12)
                            } else {
                                ForEach(onlineMatches) { track in
                                    PrismTrackRowView(
                                        track: track,
                                        isCurrent: appState.playbackState.currentTrack?.id == track.id,
                                        isResolving: appState.resolvingTrackId == track.id,
                                        artworkRevision: appState.artworkRevision,
                                        onlineAllowed: appState.settings.onlineMaterialsEnabled,
                                        onPlay: { appState.playTrack(track, inContext: onlineMatches) },
                                        onMenu: { appState.activeSheet = .trackOptions(track: track, contextTracks: onlineMatches) }
                                    )
                                }
                            }
                        } else if localMatches.isEmpty {
                            PrismEmptyStateView(
                                title: PrismL10n.tr("本地未匹配", "No local match"),
                                detail: PrismL10n.tr("点击下方按钮搜索在线音乐并直接播放。", "Tap below to search and stream online music."),
                                systemName: "globe",
                                buttonTitle: PrismL10n.tr("搜索「\(trimmedQuery)」", "Search \"\(trimmedQuery)\"")
                            ) {
                                runOnlineSearch()
                            }
                        }
                    } else if localMatches.isEmpty {
                        Text(PrismL10n.tr("没有匹配的本地歌曲", "No local tracks found"))
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.horizontal, PrismMetrics.horizontalPadding)
                            .padding(.vertical, 16)
                    }
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .onChange(of: query) { _, newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines) != submittedQuery {
                submittedQuery = ""
            }
        }
    }

    private func runOnlineSearch() {
        let q = trimmedQuery
        guard !q.isEmpty else { return }
        submittedQuery = q
        Task { await appState.searchOnline(query: q) }
    }

    private func scopePill(_ target: SearchScope, title: String) -> some View {
        let selected = scope == target
        return Button {
            scope = target
        } label: {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? colors.onPrimaryContainer : colors.onSurfaceVariant)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? colors.primaryContainer : colors.surfaceVariant)
                )
        }
        .buttonStyle(.plain)
    }
}
