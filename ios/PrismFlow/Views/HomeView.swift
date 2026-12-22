import SwiftUI

// MARK: - Home Presentation Tokens

public struct PrismTrendsCoverSlot: Equatable, Sendable {
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let rotationDegrees: Double
    public let offsetX: CGFloat
    public let offsetY: CGFloat
    public let opacity: Double

    public init(
        size: CGFloat,
        cornerRadius: CGFloat,
        rotationDegrees: Double,
        offsetX: CGFloat,
        offsetY: CGFloat,
        opacity: Double
    ) {
        self.size = size
        self.cornerRadius = cornerRadius
        self.rotationDegrees = rotationDegrees
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.opacity = opacity
    }
}

public enum PrismHomeStyle: Sendable {
    /// Approved Plan A Trends hero card height (`204pt` for symmetrical 3-cover gallery + clear editorial footer).
    public static let trendsHeroHeight: CGFloat = 204
    public static let trendsHeroCornerRadius: CGFloat = 22
    public static let trendsShowcaseTopPadding: CGFloat = 18

    /// Floating `首页` header geometry + smooth 24pt top-edge feather fade so scrolling cards dissolve softly
    /// beneath the header instead of getting clipped by a sharp cut, while resting cards stay 100% unobstructed.
    public static let headerSolidHeight: CGFloat = 54
    public static let headerFeatherHeight: CGFloat = 24
    public static var feedTopClearance: CGFloat { headerSolidHeight + headerFeatherHeight }

    /// Plan A symmetrical 3-album showcase geometry (Center Hero #1 + Left Wing #2 + Right Wing #3).
    public static let trendsCenterCover = PrismTrendsCoverSlot(
        size: 104,
        cornerRadius: 14,
        rotationDegrees: 0,
        offsetX: 0,
        offsetY: 0,
        opacity: 1.0
    )
    public static let trendsLeftWingCover = PrismTrendsCoverSlot(
        size: 84,
        cornerRadius: 12,
        rotationDegrees: -8,
        offsetX: -66,
        offsetY: 5,
        opacity: 0.95
    )
    public static let trendsRightWingCover = PrismTrendsCoverSlot(
        size: 84,
        cornerRadius: 12,
        rotationDegrees: 8,
        offsetX: 66,
        offsetY: 5,
        opacity: 0.95
    )

    public struct TrendsPlayButtonSpec: Equatable, Sendable {
        public let size: CGFloat
        public let iconSize: CGFloat
        public let iconOffsetX: CGFloat
        public let fillWhiteOpacity: Double
        public let borderWhiteOpacity: Double
        public let borderLineWidth: CGFloat
        public let shadowBlackOpacity: Double
        public let shadowRadius: CGFloat
        public let shadowY: CGFloat
        public let iconHex: UInt32

        public init(
            size: CGFloat,
            iconSize: CGFloat,
            iconOffsetX: CGFloat,
            fillWhiteOpacity: Double,
            borderWhiteOpacity: Double,
            borderLineWidth: CGFloat,
            shadowBlackOpacity: Double,
            shadowRadius: CGFloat,
            shadowY: CGFloat,
            iconHex: UInt32
        ) {
            self.size = size
            self.iconSize = iconSize
            self.iconOffsetX = iconOffsetX
            self.fillWhiteOpacity = fillWhiteOpacity
            self.borderWhiteOpacity = borderWhiteOpacity
            self.borderLineWidth = borderLineWidth
            self.shadowBlackOpacity = shadowBlackOpacity
            self.shadowRadius = shadowRadius
            self.shadowY = shadowY
            self.iconHex = iconHex
        }
    }

    /// Plan A Apple Music Editorial frosted-white circular Play button for the Top 100 Trends hero card:
    /// crisp and luminous whether Liquid Glass is ON or OFF (zero scrolling CABackdropLayer, never a black circle).
    public static let trendsPlayButton = TrendsPlayButtonSpec(
        size: 46,
        iconSize: 17,
        iconOffsetX: 1,
        fillWhiteOpacity: 0.92,
        borderWhiteOpacity: 0.96,
        borderLineWidth: 0.75,
        shadowBlackOpacity: 0.20,
        shadowRadius: 8,
        shadowY: 3,
        iconHex: 0x181922
    )

    /// Localized Home page title (`首页` / `首頁` / `Home`).
    public static var pageTitle: String {
        PrismL10n.tr("首页", "Home")
    }

    /// Localized Trends hero card title (`Top 100 趋势` / `Top 100 趨勢` / `Top 100 Trending`).
    public static var trendsHeroTitle: String {
        PrismL10n.tr("Top 100 趋势", "Top 100 Trending")
    }

    /// Option B refresh icon color: pure white in Dark Mode, crisp dark ink (`onBackground`) in Light Mode.
    public static func refreshIconColor(for colors: PrismPaletteColors) -> Color {
        colors.isDark ? Color.white : colors.onBackground
    }
}

// MARK: - Home View (1:1 Parity with Android PrismHome)

public struct HomeView: View {
    @Environment(\.prismColors) private var colors
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled

    public let onOpenSearch: () -> Void
    public let onOpenSettings: () -> Void
    public let onOpenRadio: () -> Void
    public let onOpenLibrary: () -> Void
    public let onOpenSection: (PublicHomeSection) -> Void

    @State private var recRefreshSpinCount = 0

    public init(
        onOpenSearch: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void = {},
        onOpenRadio: @escaping () -> Void,
        onOpenLibrary: @escaping () -> Void,
        onOpenSection: @escaping (PublicHomeSection) -> Void
    ) {
        self.onOpenSearch = onOpenSearch
        self.onOpenSettings = onOpenSettings
        self.onOpenRadio = onOpenRadio
        self.onOpenLibrary = onOpenLibrary
        self.onOpenSection = onOpenSection
    }

    private var dailyAlbumSection: PublicHomeSection? {
        guard let edition = uiState.dailyAlbum else { return nil }
        return PublicHomeSection(
            id: "daily-album:\(edition.album.id)",
            title: edition.album.title,
            subtitle: edition.album.artist,
            tracks: edition.tracks
        )
    }

    private func resolvedCover(for track: CatalogTrack) -> String? {
        if let fallback = uiState.resolvedOnlineCovers[track.id], !fallback.isEmpty {
            return fallback
        }
        return track.artworkUri
    }

    public var body: some View {
        let _ = appLanguage
        // Floating pinned Page Header OUTSIDE ScrollView backed by a smooth 24pt top-edge feather gradient
        // so Search taps stay 100% rock-solid while `Top 100 趋势` dissolves gracefully beneath `首页` on scroll.
        ZStack(alignment: .top) {
            homeFeedScroll
                .zIndex(0)

            floatingHomeHeader
                .zIndex(2)
        }
        .background(colors.background)
    }

    private var floatingHomeHeader: some View {
        homeHeader
            .background(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: PrismHomeStyle.headerSolidHeight)
                        .background(colors.background, ignoresSafeAreaEdges: .top)

                    LinearGradient(
                        stops: [
                            .init(color: colors.background, location: 0.0),
                            .init(color: colors.background.opacity(0.82), location: 0.30),
                            .init(color: colors.background.opacity(0.36), location: 0.65),
                            .init(color: colors.background.opacity(0.0), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: PrismHomeStyle.headerFeatherHeight)
                }
                .allowsHitTesting(false)
            }
    }

    private var homeHeader: some View {
        PrismPageHeader(title: PrismHomeStyle.pageTitle, trailing: {
            Button(action: onOpenSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(colors.onSurface)
                    .frame(width: PrismMetrics.minTapTarget, height: PrismMetrics.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PrismPressScaleButtonStyle())
            .accessibilityLabel(PrismL10n.tr("搜索", "Search"))
        })
    }

    private var forYouSectionHeader: some View {
        HStack(alignment: .center) {
            Text(PrismL10n.tr("为你推荐", "For you"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(colors.onBackground)
            Spacer()
            Button {
                if !reduceMotion && animationsEnabled {
                    withAnimation(.spring(response: 0.46, dampingFraction: 0.72)) {
                        recRefreshSpinCount += 1
                    }
                }
                appActions?.refreshRecommendations()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(PrismHomeStyle.refreshIconColor(for: colors))
                    .rotationEffect(.degrees(Double(recRefreshSpinCount) * 360))
                    .frame(width: PrismMetrics.minTapTarget, height: PrismMetrics.minTapTarget)
                    .contentShape(Circle())
            }
            .buttonStyle(PrismPressScaleButtonStyle())
            .accessibilityLabel(PrismL10n.tr("换一批", "Refresh"))
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }

    private var homeFeedScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                let feed = uiState.homeFeed
                let trending = feed?.trending
                let channels = uiState.homeChannels
                let explore = uiState.homeExplore
                let onlineEnabled = uiState.settings.onlineMaterialsEnabled
                let sectionCandidates = uiState.homeSectionCandidates

                if !onlineEnabled
                    && trending == nil && channels.isEmpty && explore.isEmpty && dailyAlbumSection == nil {
                    offlineBlock
                } else {
                    if let trending {
                        let trendingCandidates = sectionCandidates[trending.id]
                            ?? trending.tracks.compactMap { resolvedCover(for: $0) }
                        TrendsFanHeroCardView(
                            section: trending,
                            resolvedCovers: Array(trending.tracks.prefix(4)).map { resolvedCover(for: $0) },
                            fallbackCandidates: trendingCandidates,
                            artworkRevision: uiState.artworkRevision,
                            onlineAllowed: onlineEnabled,
                            onOpen: { onOpenSection(trending) },
                            onPlay: trending.tracks.isEmpty ? nil : { appActions?.playAll(trending.tracks) },
                            onCoverExhausted: {
                                appActions?.requestSectionCoverFallback(for: trending.tracks)
                            }
                        )
                        .padding(.horizontal, PrismMetrics.horizontalPadding)
                    } else if uiState.homeLoading {
                        RoundedRectangle(cornerRadius: PrismHomeStyle.trendsHeroCornerRadius, style: .continuous)
                            .fill(colors.surfaceVariant)
                            .frame(height: PrismHomeStyle.trendsHeroHeight)
                            .overlay(ProgressView().tint(colors.primary))
                            .padding(.horizontal, PrismMetrics.horizontalPadding)
                    } else {
                        PrismEmptyStateView(
                            title: PrismL10n.tr("暂时未能加载", "Couldn't load the feed"),
                            detail: uiState.homeMessage ?? PrismL10n.tr("稍后再试试。", "Give it another try in a moment."),
                            systemName: "arrow.clockwise",
                            buttonTitle: PrismL10n.tr("重试", "Retry")
                        ) {
                            Task { await appActions?.refreshHome(explicitRetry: true) }
                        }
                    }

                    if let msg = uiState.homeMessage, !msg.isEmpty, trending != nil {
                        HStack {
                            Text(msg)
                                .font(.system(size: 12))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Spacer()
                            Button(PrismL10n.tr("刷新", "Refresh")) {
                                Task { await appActions?.refreshHome(explicitRetry: true) }
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.primary)
                            .disabled(uiState.homeLoading)
                        }
                        .padding(.horizontal, PrismMetrics.horizontalPadding)
                        .padding(.top, 4)
                    }

                    // For You Recommendations
                    if onlineEnabled || !uiState.recommendations.isEmpty {
                        forYouSectionHeader

                        if !uiState.recommendations.isEmpty {
                            let picks = Array(uiState.recommendations.prefix(7))
                            let displayPicks: [CatalogTrack] = picks.map { track in
                                var copy = track
                                copy.artworkUri = resolvedCover(for: track)
                                return copy
                            }
                            let currentId = uiState.currentTrackId
                            let resolvingId = uiState.resolvingTrackId
                            let artRev = uiState.artworkRevision
                            ForEach(displayPicks) { displayTrack in
                                PrismTrackRowView(
                                    track: displayTrack,
                                    isCurrent: currentId == displayTrack.id,
                                    isResolving: resolvingId == displayTrack.id,
                                    artworkRevision: artRev,
                                    onlineAllowed: onlineEnabled,
                                    onPlay: { appActions?.playTrack(displayTrack, inContext: displayPicks) },
                                    onMenu: { appActions?.activeSheet = .trackOptions(track: displayTrack, contextTracks: displayPicks) },
                                    onArtworkLoadFailed: { appActions?.requestOnlineCoverFallback(for: displayTrack) }
                                )
                                .onAppear {
                                    if displayTrack.artworkUri?.isEmpty ?? true {
                                        appActions?.requestOnlineCoverFallback(for: displayTrack)
                                    }
                                }
                            }
                        } else {
                            Text(
                                uiState.homeLoading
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
                        let dailyKey = uiState.dailyAlbum.map { "daily:\($0.album.id)" } ?? ""
                        let dailyCandidates = sectionCandidates[dailyKey]
                            ?? (([uiState.dailyAlbum?.album.coverUri].compactMap { $0 })
                                + daily.tracks.compactMap { resolvedCover(for: $0) })
                        PrismSectionHeader(title: albumTitle)
                        EditorialCardView(
                            id: daily.id,
                            title: daily.title,
                            subtitle: daily.subtitle,
                            badgeLabel: albumTitle,
                            primaryArt: dailyCandidates.first,
                            candidateArts: dailyCandidates,
                            preorderedCandidates: sectionCandidates[dailyKey],
                            variant: 2,
                            onlineAllowed: onlineEnabled,
                            onOpen: { onOpenSection(daily) },
                            onPlay: daily.tracks.isEmpty ? nil : { appActions?.playAll(daily.tracks) },
                            onCoverExhausted: {
                                appActions?.requestSectionCoverFallback(for: daily.tracks)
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
                            onlineAllowed: onlineEnabled,
                            sectionCandidates: sectionCandidates,
                            coverResolver: { resolvedCover(for: $0) },
                            onSectionCoverExhausted: { appActions?.requestSectionCoverFallback(for: $0.tracks) }
                        ) { section in
                            onOpenSection(section)
                        }
                    }

                    // Explore Genres Horizontal Rail
                    if !explore.isEmpty {
                        PrismSectionHeader(title: PrismL10n.tr("流派探索", "Explore genres"))
                        HomeFeatureRail(
                            sections: explore,
                            onlineAllowed: onlineEnabled,
                            sectionCandidates: sectionCandidates,
                            coverResolver: { resolvedCover(for: $0) },
                            onSectionCoverExhausted: { appActions?.requestSectionCoverFallback(for: $0.tracks) }
                        ) { section in
                            onOpenSection(section)
                        }
                    }
                }

                // HITS Radio Home Card
                PrismSectionHeader(title: PrismL10n.tr("电台", "Radio"))
                HomeRadioCardView(onOpen: onOpenRadio)
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .task(id: onlineEnabled) {
                        if onlineEnabled && uiState.radioState.phase == .idle {
                            await appActions?.refreshRadioSchedule(forceRefresh: false)
                        }
                    }
            }
            .padding(.top, PrismHomeStyle.headerFeatherHeight)
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .contentMargins(.top, PrismHomeStyle.headerSolidHeight, for: .scrollContent)
        .contentMargins(.top, PrismHomeStyle.headerSolidHeight, for: .scrollIndicators)
        .refreshable {
            await appActions?.refreshHome(explicitRetry: true)
        }
    }

    @ViewBuilder
    private var offlineBlock: some View {
        if uiState.homeLoading {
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
                    detail: uiState.homeMessage ?? PrismL10n.tr("仍然可以播放曲库里的音乐。", "Your library is still available."),
                    systemName: "wifi.slash",
                    buttonTitle: PrismL10n.tr("重试", "Retry")
                ) {
                    Task { await appActions?.refreshHome(explicitRetry: true) }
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
    let sectionCandidates: [String: [String]]
    let coverResolver: (CatalogTrack) -> String?
    let onSectionCoverExhausted: (PublicHomeSection) -> Void
    let onSelect: (PublicHomeSection) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(sections) { section in
                    let preordered = sectionCandidates[section.id]
                    let candidates = preordered ?? section.tracks.compactMap { coverResolver($0) }
                    EditorialCardView(
                        id: section.id,
                        title: section.title,
                        subtitle: section.subtitle,
                        badgeLabel: nil,
                        primaryArt: candidates.first,
                        candidateArts: candidates,
                        preorderedCandidates: preordered,
                        variant: Int(prismStableHash(section.id) % 3),
                        onlineAllowed: onlineAllowed,
                        onOpen: { onSelect(section) },
                        onPlay: nil,
                        onCoverExhausted: {
                            onSectionCoverExhausted(section)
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
    public let preorderedCandidates: [String]?
    public let variant: Int
    public let onlineAllowed: Bool
    public let allowSyncDiskLookup: Bool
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
        preorderedCandidates: [String]? = nil,
        variant: Int,
        onlineAllowed: Bool,
        allowSyncDiskLookup: Bool = false,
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
        self.preorderedCandidates = preorderedCandidates
        self.variant = variant
        self.onlineAllowed = onlineAllowed
        self.allowSyncDiskLookup = allowSyncDiskLookup
        self.onOpen = onOpen
        self.onPlay = onPlay
        self.onCoverExhausted = onCoverExhausted
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let orderedCandidates = preorderedCandidates ?? prismVariedArtworkCandidates(primary: primaryArt, candidates: candidateArts)

        // Native Button (instead of .onTapGesture!) cooperates cleanly with UIScrollView touch-to-scroll;
        // optional Play button sits as a sibling in ZStack so there are zero nested buttons.
        ZStack(alignment: .bottomTrailing) {
            Button(action: onOpen) {
                Color.clear
                    .overlay {
                        ZStack(alignment: .bottomLeading) {
                            EditorialArtworkView(
                                id: id,
                                candidates: orderedCandidates,
                                variant: variant,
                                onlineAllowed: onlineAllowed,
                                allowSyncDiskLookup: false,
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
                            .padding(.leading, 16)
                            .padding(.trailing, onPlay != nil ? 68 : 16)
                            .padding(.vertical, 14)
                        }
                    }
                    .clipShape(shape)
                    .contentShape(shape)
            }
            .buttonStyle(.plain)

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
                .padding(.trailing, 14)
                .padding(.bottom, 14)
            }
        }
    }
}

// MARK: - Feature / Channel / Genre Detail View

public struct FeatureDetailView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState

    public let section: PublicHomeSection
    public let onBack: () -> Void

    public init(section: PublicHomeSection, onBack: @escaping () -> Void) {
        self.section = section
        self.onBack = onBack
    }

    public var body: some View {
        let _ = appLanguage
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

// MARK: - Plan A: Symmetrical 3-Cover Editorial Gallery Trends Hero Card

private struct TrendsFanHeroCardView: View {
    @Environment(\.prismColors) private var colors

    let section: PublicHomeSection
    let resolvedCovers: [String?]
    let fallbackCandidates: [String]
    let artworkRevision: Int
    let onlineAllowed: Bool
    let onOpen: () -> Void
    let onPlay: (() -> Void)?
    let onCoverExhausted: (() -> Void)?

    private var topTracks: [CatalogTrack] {
        Array(section.tracks.prefix(3))
    }

    private func coverURI(at index: Int) -> String? {
        if resolvedCovers.indices.contains(index), let direct = resolvedCovers[index], !direct.isEmpty {
            return direct
        }
        if fallbackCandidates.indices.contains(index) {
            return fallbackCandidates[index]
        }
        return fallbackCandidates.first
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrismHomeStyle.trendsHeroCornerRadius, style: .continuous)
        let titleText = PrismHomeStyle.trendsHeroTitle

        ZStack(alignment: .bottomTrailing) {
            Button(action: onOpen) {
                let backdropCandidates: [String] = {
                    var list: [String] = []
                    if let lead = coverURI(at: 0), !lead.isEmpty {
                        list.append(lead)
                    }
                    for uri in fallbackCandidates where !uri.isEmpty && !list.contains(uri) {
                        list.append(uri)
                    }
                    return list
                }()

                ZStack {
                    // Deeply blurred ambient cover glow + smooth vertical editorial vignette,
                    // strictly bounded and clipped BEFORE `.drawingGroup(opaque: true)` so `.scaleEffect(1.38)`
                    // and `.blur(radius: 22)` NEVER bloat layout bounds outside the 22pt rounded card!
                    ZStack {
                        Color(prismHex: 0x0D101B)

                        EditorialArtworkView(
                            id: "\(section.id)-hero-bg",
                            candidates: backdropCandidates,
                            variant: 1,
                            targetPixelSize: 256,
                            onlineAllowed: onlineAllowed,
                            onExhausted: onCoverExhausted
                        )
                        .scaleEffect(1.38)
                        .blur(radius: 22)

                        LinearGradient(
                            stops: [
                                .init(color: Color(prismHex: 0x0D101B, alpha: 0.10), location: 0.0),
                                .init(color: Color(prismHex: 0x0D101B, alpha: 0.14), location: 0.36),
                                .init(color: Color(prismHex: 0x0D101B, alpha: 0.44), location: 0.70),
                                .init(color: Color(prismHex: 0x0D101B, alpha: 0.78), location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .drawingGroup(opaque: true)

                    // Upper ~65%: Centered symmetrical 3D overlapping 3-album showcase
                    // (Left Wing #2 + Right Wing #3 tucked behind upright Center Hero #1).
                    VStack(spacing: 0) {
                        ZStack {
                            galleryCoverTile(
                                uri: coverURI(at: 1),
                                seed: topTracks.dropFirst(1).first?.id ?? "\(section.id)-2",
                                slot: PrismHomeStyle.trendsLeftWingCover,
                                isHero: false
                            )
                            galleryCoverTile(
                                uri: coverURI(at: 2),
                                seed: topTracks.dropFirst(2).first?.id ?? "\(section.id)-3",
                                slot: PrismHomeStyle.trendsRightWingCover,
                                isHero: false
                            )
                            galleryCoverTile(
                                uri: coverURI(at: 0),
                                seed: topTracks.first?.id ?? "\(section.id)-1",
                                slot: PrismHomeStyle.trendsCenterCover,
                                isHero: true
                            )
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: PrismHomeStyle.trendsCenterCover.size)
                        .padding(.top, PrismHomeStyle.trendsShowcaseTopPadding)

                        Spacer(minLength: 0)
                    }

                    // Lower ~35%: Unobstructed bottom-left editorial title (ZERO overlap with covers!)
                    VStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        Text(titleText)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: Color.black.opacity(0.36), radius: 4, x: 0, y: 1.5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .padding(.leading, 18)
                            .padding(.trailing, onPlay != nil ? 72 : 18)
                            .padding(.bottom, 16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                .frame(maxWidth: .infinity)
                .frame(height: PrismHomeStyle.trendsHeroHeight)
                .clipShape(shape)
                .contentShape(shape)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)

            if let onPlay {
                // Plan A Apple Music Editorial frosted-white circular Play button
                // (consistent whether Liquid Glass is ON or OFF; zero scrolling CABackdropLayer per Apple HIG)
                let playSpec = PrismHomeStyle.trendsPlayButton
                Button(action: onPlay) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(playSpec.fillWhiteOpacity))
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        Color.white.opacity(playSpec.borderWhiteOpacity),
                                        lineWidth: playSpec.borderLineWidth
                                    )
                            )
                            .shadow(
                                color: Color.black.opacity(playSpec.shadowBlackOpacity),
                                radius: playSpec.shadowRadius,
                                x: 0,
                                y: playSpec.shadowY
                            )

                        Image(systemName: "play.fill")
                            .font(.system(size: playSpec.iconSize, weight: .bold))
                            .foregroundStyle(Color(prismHex: playSpec.iconHex))
                            .offset(x: playSpec.iconOffsetX)
                    }
                    .frame(width: playSpec.size, height: playSpec.size)
                    .contentShape(Circle())
                }
                .buttonStyle(PrismBouncyPressButtonStyle())
                .accessibilityLabel(PrismL10n.tr("播放趋势榜单", "Play trending"))
                .padding(.trailing, 14)
                .padding(.bottom, 12)
            }
        }
        .background {
            if !colors.isDark {
                shape
                    .fill(Color(prismHex: 0x0D101B))
                    .padding(0.5)
                    .shadow(color: Color.black.opacity(0.12), radius: 12, x: 0, y: 6)
            }
        }
    }

    private func galleryCoverTile(
        uri: String?,
        seed: String,
        slot: PrismTrendsCoverSlot,
        isHero: Bool
    ) -> some View {
        let tileShape = RoundedRectangle(cornerRadius: slot.cornerRadius, style: .continuous)
        return ZStack {
            tileShape
                .fill(Color(white: 0.10))
                .shadow(
                    color: Color.black.opacity(isHero ? 0.46 : 0.30),
                    radius: isHero ? 14 : 8,
                    x: 0,
                    y: isHero ? 7 : 4
                )

            ArtworkImageView(
                uri: uri,
                cornerRadius: 0,
                variantSeed: seed,
                revision: artworkRevision,
                targetPixelSize: 256,
                onlineAllowed: onlineAllowed
            )
            .clipShape(tileShape)
            .overlay(
                tileShape.strokeBorder(
                    Color.white.opacity(isHero ? 0.45 : 0.20),
                    lineWidth: isHero ? 1.1 : 0.65
                )
            )
        }
        .frame(width: slot.size, height: slot.size)
        .rotationEffect(.degrees(slot.rotationDegrees))
        .offset(x: slot.offsetX, y: slot.offsetY)
        .opacity(slot.opacity)
        .allowsHitTesting(false)
    }
}
