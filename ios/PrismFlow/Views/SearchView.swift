import SwiftUI

// MARK: - Unified Local + Online Search View (Collapsible Local Songs + Instant Online Resolution)

public struct SearchView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
    @State private var isLocalCollapsed = false
    @State private var userToggledLocal = false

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
        let _ = appLanguage
        let locals = localMatches
        let onlines = onlineMatches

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
                    // Collapsible Local Songs section
                    if (scope == .all || scope == .local) && !locals.isEmpty {
                        localSectionHeader(count: locals.count)

                        if !isLocalCollapsed {
                            ForEach(locals) { track in
                                PrismTrackRowView(
                                    track: track,
                                    isCurrent: appState.playbackState.currentTrack?.id == track.id,
                                    isResolving: appState.resolvingTrackId == track.id,
                                    artworkRevision: appState.artworkRevision,
                                    onlineAllowed: appState.settings.onlineMaterialsEnabled,
                                    showCloudBadge: !track.isLocal,
                                    onPlay: { appState.playTrack(track, inContext: locals) },
                                    onMenu: { appState.activeSheet = .trackOptions(track: track, contextTracks: locals) }
                                )
                                .onAppear {
                                    if track.isLocal {
                                        appState.enrichVisibleTracks(ids: [track.id])
                                    }
                                }
                            }
                        } else {
                            // Compact collapsed hint bar letting user expand with 1 tap while Online Songs sit immediately below
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                    userToggledLocal = true
                                    isLocalCollapsed = false
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "music.note.list")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(colors.primary)
                                    Text(PrismL10n.tr("已收起 \(locals.count) 首本地匹配歌曲，轻触展开", "\(locals.count) local matches collapsed — tap to expand"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                    Spacer()
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(colors.surfaceVariant.opacity(0.65))
                                )
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, PrismMetrics.horizontalPadding)
                            .padding(.bottom, 4)
                        }
                    }

                    // Online Songs section
                    if (scope == .all || scope == .online) && appState.settings.onlineMaterialsEnabled {
                        if submittedQuery == trimmedQuery && !submittedQuery.isEmpty {
                            PrismSectionHeader(
                                title: onlines.isEmpty
                                    ? PrismL10n.tr("在线歌曲", "Online music")
                                    : PrismL10n.tr("在线歌曲 (\(onlines.count))", "Online music (\(onlines.count))")
                            )
                            if appState.isSearchingOnline {
                                HStack(spacing: 10) {
                                    ProgressView().tint(colors.primary)
                                    Text(PrismL10n.tr("正在搜索在线曲库…", "Searching online…"))
                                        .font(.system(size: 14))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                            } else if onlines.isEmpty {
                                Text(PrismL10n.tr("没有找到在线歌曲", "No online tracks found"))
                                    .font(.system(size: 14))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                                    .padding(.vertical, 12)
                            } else {
                                ForEach(onlines) { track in
                                    let resolvedArt = appState.resolvedOnlineCover(for: track)
                                    let displayTrack = resolvedArt == track.artworkUri
                                        ? track
                                        : updatedArtwork(track, uri: resolvedArt)
                                    PrismTrackRowView(
                                        track: displayTrack,
                                        isCurrent: appState.playbackState.currentTrack?.id == track.id,
                                        isResolving: appState.resolvingTrackId == track.id,
                                        artworkRevision: appState.artworkRevision,
                                        onlineAllowed: appState.settings.onlineMaterialsEnabled,
                                        onPlay: { appState.playTrack(displayTrack, inContext: onlines) },
                                        onMenu: { appState.activeSheet = .trackOptions(track: displayTrack, contextTracks: onlines) },
                                        onArtworkLoadFailed: { appState.requestOnlineCoverFallback(for: track) }
                                    )
                                    .onAppear {
                                        if displayTrack.artworkUri?.isEmpty ?? true {
                                            appState.requestOnlineCoverFallback(for: track)
                                        }
                                    }
                                }
                            }
                        } else if locals.isEmpty {
                            PrismEmptyStateView(
                                title: PrismL10n.tr("本地未匹配", "No local match"),
                                detail: PrismL10n.tr("点击下方按钮搜索在线音乐并直接播放。", "Tap below to search and stream online music."),
                                systemName: "globe",
                                buttonTitle: PrismL10n.tr("搜索「\(trimmedQuery)」", "Search \"\(trimmedQuery)\"")
                            ) {
                                runOnlineSearch()
                            }
                        }
                    } else if locals.isEmpty {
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
                userToggledLocal = false
                isLocalCollapsed = false
            }
        }
        .onChange(of: appState.onlineSearchResults.count) { _, newCount in
            if newCount > 0 && localMatches.count > 3 && scope == .all && !userToggledLocal {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    isLocalCollapsed = true
                }
            }
        }
    }

    private func localSectionHeader(count: Int) -> some View {
        HStack(alignment: .center) {
            Text(PrismL10n.tr("本地歌曲 (\(count))", "On this device (\(count))"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(colors.onBackground)
            Spacer()
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    userToggledLocal = true
                    isLocalCollapsed.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(isLocalCollapsed ? PrismL10n.tr("展开", "Expand") : PrismL10n.tr("收起", "Collapse"))
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: isLocalCollapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(colors.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(colors.primary.opacity(0.12))
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isLocalCollapsed ? PrismL10n.tr("展开本地歌曲", "Expand local songs") : PrismL10n.tr("收起本地歌曲", "Collapse local songs"))
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func updatedArtwork(_ track: CatalogTrack, uri: String?) -> CatalogTrack {
        var copy = track
        copy.artworkUri = uri
        return copy
    }

    private func runOnlineSearch() {
        let q = trimmedQuery
        guard !q.isEmpty else { return }
        submittedQuery = q
        userToggledLocal = false
        Task { await appState.searchOnline(query: q) }
    }

    private func scopePill(_ target: SearchScope, title: String) -> some View {
        let selected = scope == target
        return Button {
            scope = target
            if target == .local {
                isLocalCollapsed = false
            }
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
