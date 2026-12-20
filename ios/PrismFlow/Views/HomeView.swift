import SwiftUI

// MARK: - Home View (1:1 Parity with Android PrismHome)

public struct HomeView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var appState: PrismAppState

    public let onOpenSearch: () -> Void
    public let onOpenSettings: () -> Void
    public let onOpenRadio: () -> Void
    public let onOpenLibrary: () -> Void

    @State private var selectedSection: PublicHomeSection?

    public init(
        onOpenSearch: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenRadio: @escaping () -> Void,
        onOpenLibrary: @escaping () -> Void
    ) {
        self.onOpenSearch = onOpenSearch
        self.onOpenSettings = onOpenSettings
        self.onOpenRadio = onOpenRadio
        self.onOpenLibrary = onOpenLibrary
    }

    private var dailyAlbumSection: PublicHomeSection? {
        guard let edition = appState.dailyAlbum else { return nil }
        return PublicHomeSection(
            id: "daily-album:\(edition.album.id)",
            title: edition.album.title,
            subtitle: edition.album.artist,
            tracks: edition.tracks
        )
    }

    public var body: some View {
        Group {
            if let section = selectedSection {
                FeatureDetailView(section: section) {
                    selectedSection = nil
                }
            } else {
                homeFeedScroll
            }
        }
        .background(colors.background)
    }

    private var homeFeedScroll: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                PrismPageHeader(title: "PrismFlow", trailing: {
                    HStack(spacing: 2) {
                        PrismGlassIconButton(
                            systemName: "magnifyingglass",
                            accessibilityLabel: PrismL10n.tr("搜索", "Search"),
                            action: onOpenSearch
                        )
                        PrismGlassIconButton(
                            systemName: "gearshape",
                            accessibilityLabel: PrismL10n.tr("设置", "Settings"),
                            action: onOpenSettings
                        )
                    }
                })

                let feed = appState.homeFeed
                let trending = feed?.trending
                let rails = feed?.distinctRails(language: PrismL10n.isChinese ? "zh-Hans" : "en-US")
                let channels = rails?.channels ?? []
                let explore = rails?.explore ?? []

                if !appState.settings.onlineMaterialsEnabled
                    && trending == nil && channels.isEmpty && explore.isEmpty && dailyAlbumSection == nil {
                    offlineBlock
                } else {
                    // Trends Banner
                    PrismSectionHeader(title: PrismL10n.tr("趋势", "Trending"))

                    if let trending {
                        let trendingCandidates = trending.tracks.compactMap { appState.resolvedOnlineCover(for: $0) }
                        EditorialCardView(
                            id: trending.id,
                            title: trending.title.isEmpty ? PrismL10n.tr("趋势", "Trending") : trending.title,
                            subtitle: trending.subtitle,
                            badgeLabel: nil,
                            primaryArt: trendingCandidates.first,
                            candidateArts: trendingCandidates,
                            variant: 1,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            onOpen: { selectedSection = trending },
                            onPlay: trending.tracks.isEmpty ? nil : { appState.playAll(trending.tracks) },
                            onCoverExhausted: {
                                if let lead = trending.tracks.first {
                                    appState.requestOnlineCoverFallback(for: lead)
                                }
                            }
                        )
                        .frame(height: 208)
                        .padding(.horizontal, PrismMetrics.horizontalPadding)
                    } else if appState.homeLoading {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(colors.surfaceVariant)
                            .frame(height: 196)
                            .overlay(ProgressView().tint(colors.primary))
                            .padding(.horizontal, PrismMetrics.horizontalPadding)
                    } else {
                        PrismEmptyStateView(
                            title: PrismL10n.tr("暂时未能加载", "Couldn't load the feed"),
                            detail: appState.homeMessage ?? PrismL10n.tr("稍后再试试。", "Give it another try in a moment."),
                            systemName: "arrow.clockwise",
                            buttonTitle: PrismL10n.tr("重试", "Retry")
                        ) {
                            Task { await appState.refreshHome(explicitRetry: true) }
                        }
                    }

                    if let msg = appState.homeMessage, !msg.isEmpty, trending != nil {
                        HStack {
                            Text(msg)
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Spacer()
                            Button(PrismL10n.tr("刷新", "Refresh")) {
                                Task { await appState.refreshHome(explicitRetry: true) }
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.primary)
                            .disabled(appState.homeLoading)
                        }
                        .padding(.horizontal, PrismMetrics.horizontalPadding)
                        .padding(.top, 4)
                    }

                    // For You Recommendations
                    if appState.settings.onlineMaterialsEnabled || !appState.recommendations.isEmpty {
                        PrismSectionHeader(
                            title: PrismL10n.tr("为你推荐", "For you"),
                            actionTitle: PrismL10n.tr("换一批", "Refresh")
                        ) {
                            appState.refreshRecommendations()
                        }

                        if !appState.recommendations.isEmpty {
                            Text(
                                appState.recommendationsFromLibrary
                                    ? PrismL10n.tr("根据你的曲库", "Based on your library")
                                    : PrismL10n.tr("发现好歌", "Discover music")
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.horizontal, PrismMetrics.horizontalPadding)
                            .padding(.bottom, 4)

                            let picks = Array(appState.recommendations.prefix(7))
                            ForEach(picks) { track in
                                let art = appState.resolvedOnlineCover(for: track)
                                let displayTrack: CatalogTrack = {
                                    var copy = track
                                    copy.artworkUri = art
                                    return copy
                                }()
                                PrismTrackRowView(
                                    track: displayTrack,
                                    isCurrent: appState.playbackState.currentTrack?.id == track.id,
                                    isResolving: appState.resolvingTrackId == track.id,
                                    artworkRevision: appState.artworkRevision,
                                    onlineAllowed: appState.settings.onlineMaterialsEnabled,
                                    onPlay: { appState.playTrack(displayTrack, inContext: picks) },
                                    onMenu: { appState.activeSheet = .trackOptions(track: displayTrack, contextTracks: picks) },
                                    onArtworkLoadFailed: { appState.requestOnlineCoverFallback(for: track) }
                                )
                                .onAppear {
                                    if displayTrack.artworkUri?.isEmpty ?? true {
                                        appState.requestOnlineCoverFallback(for: track)
                                    }
                                }
                            }
                        } else {
                            Text(
                                appState.homeLoading
                                    ? PrismL10n.tr("正在寻找好歌…", "Finding music…")
                                    : PrismL10n.tr("暂未找到推荐，稍后可换一批。", "No picks yet. Try refreshing later.")
                            )
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.horizontal, PrismMetrics.horizontalPadding)
                            .padding(.vertical, 10)
                        }
                    }

                    // Daily Album
                    if let daily = dailyAlbumSection {
                        let albumTitle = PrismL10n.tr("每日专辑", "Album of the day")
                        let dailyCandidates = daily.tracks.compactMap { appState.resolvedOnlineCover(for: $0) }
                        PrismSectionHeader(title: albumTitle)
                        EditorialCardView(
                            id: daily.id,
                            title: daily.title,
                            subtitle: daily.subtitle,
                            badgeLabel: albumTitle,
                            primaryArt: appState.dailyAlbum?.album.coverUri ?? dailyCandidates.first,
                            candidateArts: dailyCandidates,
                            variant: 2,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            onOpen: { selectedSection = daily },
                            onPlay: daily.tracks.isEmpty ? nil : { appState.playAll(daily.tracks) },
                            onCoverExhausted: {
                                if let lead = daily.tracks.first {
                                    appState.requestOnlineCoverFallback(for: lead)
                                }
                            }
                        )
                        .frame(height: 172)
                        .padding(.horizontal, PrismMetrics.horizontalPadding)
                    }

                    // Channels Horizontal Rail
                    if !channels.isEmpty {
                        PrismSectionHeader(title: PrismL10n.tr("频道", "Channels"))
                        HomeFeatureRail(
                            sections: channels,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            coverResolver: { appState.resolvedOnlineCover(for: $0) },
                            onCoverExhausted: { appState.requestOnlineCoverFallback(for: $0) }
                        ) { section in
                            selectedSection = section
                        }
                    }

                    // Explore Genres Horizontal Rail
                    if !explore.isEmpty {
                        PrismSectionHeader(title: PrismL10n.tr("流派探索", "Explore genres"))
                        HomeFeatureRail(
                            sections: explore,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            coverResolver: { appState.resolvedOnlineCover(for: $0) },
                            onCoverExhausted: { appState.requestOnlineCoverFallback(for: $0) }
                        ) { section in
                            selectedSection = section
                        }
                    }
                }

                // HITS Radio Home Card
                PrismSectionHeader(title: PrismL10n.tr("电台", "Radio"))
                HomeRadioCardView(onOpen: onOpenRadio)
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .task(id: appState.settings.onlineMaterialsEnabled) {
                        if appState.settings.onlineMaterialsEnabled && appState.radioState.phase == .idle {
                            await appState.refreshRadioSchedule(forceRefresh: false)
                        }
                    }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .refreshable {
            await appState.refreshHome(explicitRetry: true)
        }
    }

    @ViewBuilder
    private var offlineBlock: some View {
        if appState.homeLoading {
            VStack(spacing: 12) {
                ProgressView().tint(colors.primary)
                Text(PrismL10n.tr("正在检查网络…", "Checking connection…"))
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)
            }
            .frame(maxWidth: .infinity)
            .padding(32)
        } else {
            VStack(spacing: 6) {
                PrismEmptyStateView(
                    title: PrismL10n.tr("离线模式", "Offline mode"),
                    detail: appState.homeMessage ?? PrismL10n.tr("仍然可以播放曲库里的音乐。", "Your library is still available."),
                    systemName: "wifi.slash",
                    buttonTitle: PrismL10n.tr("重试", "Retry")
                ) {
                    Task { await appState.refreshHome(explicitRetry: true) }
                }
                Button(PrismL10n.tr("打开曲库", "Open library"), action: onOpenLibrary)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.primary)
                    .padding(.bottom, 8)
            }
        }
    }
}

// MARK: - Horizontal Feature Rail

private struct HomeFeatureRail: View {
    let sections: [PublicHomeSection]
    let onlineAllowed: Bool
    let coverResolver: (CatalogTrack) -> String?
    let onCoverExhausted: (CatalogTrack) -> Void
    let onSelect: (PublicHomeSection) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(sections) { section in
                    let candidates = section.tracks.compactMap { coverResolver($0) }
                    EditorialCardView(
                        id: section.id,
                        title: section.title,
                        subtitle: section.subtitle,
                        badgeLabel: nil,
                        primaryArt: candidates.first,
                        candidateArts: candidates,
                        variant: Int(prismStableHash(section.id) % 3),
                        onlineAllowed: onlineAllowed,
                        onOpen: { onSelect(section) },
                        onPlay: nil,
                        onCoverExhausted: {
                            if let lead = section.tracks.first {
                                onCoverExhausted(lead)
                            }
                        }
                    )
                    .frame(width: 248, height: 146)
                }
            }
            .padding(.horizontal, PrismMetrics.horizontalPadding)
        }
    }
}

// MARK: - Editorial Banner Card (Content Layer)

public struct EditorialCardView: View {
    public let id: String
    public let title: String
    public let subtitle: String
    public let badgeLabel: String?
    public let primaryArt: String?
    public let candidateArts: [String]
    public let variant: Int
    public let onlineAllowed: Bool
    public let onOpen: () -> Void
    public let onPlay: (() -> Void)?
    public let onCoverExhausted: (() -> Void)?

    public init(
        id: String,
        title: String,
        subtitle: String,
        badgeLabel: String?,
        primaryArt: String?,
        candidateArts: [String],
        variant: Int,
        onlineAllowed: Bool,
        onOpen: @escaping () -> Void,
        onPlay: (() -> Void)?,
        onCoverExhausted: (() -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.badgeLabel = badgeLabel
        self.primaryArt = primaryArt
        self.candidateArts = candidateArts
        self.variant = variant
        self.onlineAllowed = onlineAllowed
        self.onOpen = onOpen
        self.onPlay = onPlay
        self.onCoverExhausted = onCoverExhausted
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let localFirst: [String] = ([primaryArt].compactMap { $0 } + candidateArts)
            .filter { !$0.lowercased().hasPrefix("http") && !$0.isEmpty }
        let orderedCandidates = localFirst + prismVariedArtworkCandidates(primary: primaryArt, candidates: candidateArts)

        Color.clear
            .overlay {
                ZStack(alignment: .bottomLeading) {
                    EditorialArtworkView(
                        id: id,
                        candidates: orderedCandidates,
                        variant: variant,
                        onlineAllowed: onlineAllowed,
                        onExhausted: onCoverExhausted
                    )

                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: 0.35),
                            .init(color: Color(prismHex: 0x080B13, alpha: 0.74), location: 0.72),
                            .init(color: Color(prismHex: 0x060810, alpha: 0.96), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    HStack(alignment: .bottom, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            if let badgeLabel, !badgeLabel.isEmpty, badgeLabel != title {
                                Text(badgeLabel)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color(prismHex: 0xE8E1F4))
                                    .lineLimit(1)
                            }
                            Text(title.isEmpty ? PrismL10n.tr("精选", "Featured") : title)
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            if !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color(prismHex: 0xDBD8E8))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        if let onPlay {
                            Button(action: onPlay) {
                                ZStack {
                                    Circle()
                                        .fill(Color(prismHex: 0xF6F0FA, alpha: 0.88))
                                        .frame(width: 42, height: 42)
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(Color(prismHex: 0x1C1626))
                                        .offset(x: 1)
                                }
                                .frame(width: 44, height: 44)
                            }
                            .buttonStyle(PrismPressScaleButtonStyle())
                            .accessibilityLabel(PrismL10n.tr("播放全部", "Play all"))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
            .clipped()
            .clipShape(shape)
            .contentShape(shape)
            .onTapGesture(perform: onOpen)
    }
}

// MARK: - Feature / Channel / Genre Detail View

public struct FeatureDetailView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var appState: PrismAppState

    public let section: PublicHomeSection
    public let onBack: () -> Void

    public init(section: PublicHomeSection, onBack: @escaping () -> Void) {
        self.section = section
        self.onBack = onBack
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                PrismPageHeader(
                    title: section.title,
                    subtitle: PrismL10n.tr("\(section.tracks.count) 首歌曲", "\(section.tracks.count) tracks"),
                    onBack: onBack
                )

                if !section.tracks.isEmpty {
                    PrismGlassPillButton(
                        title: PrismL10n.tr("全部播放", "Play all"),
                        systemName: "play.fill"
                    ) {
                        appState.playAll(section.tracks)
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .padding(.bottom, 10)
                }

                if section.tracks.isEmpty {
                    PrismEmptyStateView(
                        title: PrismL10n.tr("暂无曲目", "No tracks yet"),
                        detail: PrismL10n.tr("这里还没有可显示的歌曲。", "There are no songs here yet."),
                        systemName: "music.note"
                    )
                } else {
                    ForEach(section.tracks) { track in
                        let art = appState.resolvedOnlineCover(for: track)
                        let displayTrack: CatalogTrack = {
                            var copy = track
                            copy.artworkUri = art
                            return copy
                        }()
                        PrismTrackRowView(
                            track: displayTrack,
                            isCurrent: appState.playbackState.currentTrack?.id == track.id,
                            isResolving: appState.resolvingTrackId == track.id,
                            artworkRevision: appState.artworkRevision,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            onPlay: { appState.playTrack(displayTrack, inContext: section.tracks) },
                            onMenu: { appState.activeSheet = .trackOptions(track: displayTrack, contextTracks: section.tracks) },
                            onArtworkLoadFailed: { appState.requestOnlineCoverFallback(for: track) }
                        )
                        .onAppear {
                            if displayTrack.artworkUri?.isEmpty ?? true {
                                appState.requestOnlineCoverFallback(for: track)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .onAppear {
            appState.prefetchOnlineTracks(Array(section.tracks.prefix(4)))
        }
    }
}
