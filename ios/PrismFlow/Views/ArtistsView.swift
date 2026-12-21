import SwiftUI

// MARK: - Artists View (1:1 Parity with Android PrismArtistGrid)

public struct ArtistsView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    public let onOpenArtist: (String) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 118), spacing: 14, alignment: .top),
    ]

    public init(onOpenArtist: @escaping (String) -> Void) {
        self.onOpenArtist = onOpenArtist
    }

    public var body: some View {
        let _ = appLanguage
        artistGrid(groups: uiState.artistGroups)
            .background(colors.background)
    }

    private func artistGrid(groups: [ArtistGroup]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                PrismPageHeader(title: PrismL10n.tr("艺人", "Artists"), trailing: {
                    if !groups.isEmpty {
                        if uiState.isRefreshingPortraits {
                            ProgressView()
                                .tint(colors.primary)
                                .frame(width: 44, height: 44)
                        } else {
                            PrismGlassIconButton(
                                systemName: "arrow.clockwise",
                                accessibilityLabel: PrismL10n.tr("刷新艺人头像", "Refresh artist portraits")
                            ) {
                                let visibleNames = groups.map(\.name)
                                Task { await appActions?.refreshVisibleArtistPortraits(visibleNames) }
                            }
                        }
                    }
                })

                if groups.isEmpty {
                    PrismEmptyStateView(
                        title: PrismL10n.tr("还没有艺人", "No artists yet"),
                        detail: PrismL10n.tr("从曲库已导入歌曲的艺人标签整理。", "Artists appear from the tags in your library."),
                        systemName: "person.2"
                    )
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(groups) { group in
                            ArtistPortraitCardView(
                                group: group,
                                portraitUri: group.portraitUri,
                                revision: uiState.portraitRevision,
                                onlineAllowed: uiState.settings.onlineMaterialsEnabled,
                                onOpen: { onOpenArtist(group.id) },
                                onEditPortrait: {
                                    appActions?.activeSheet = .pickArtistPortrait(artistName: group.name)
                                }
                            )
                            .onAppear {
                                if group.portraitUri == nil {
                                    appActions?.ensureArtistPortrait(artistName: group.name)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
    }
}

private struct ArtistPortraitCardView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage

    let group: ArtistGroup
    let portraitUri: String?
    let revision: Int
    let onlineAllowed: Bool
    let onOpen: () -> Void
    let onEditPortrait: () -> Void

    private var initialCharacter: String {
        guard let first = group.name.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return "?"
        }
        return String(first).uppercased()
    }

    var body: some View {
        let _ = appLanguage
        let resolvedPortraitUri = portraitUri ?? group.portraitUri
        let hasPortrait = !(resolvedPortraitUri?.isEmpty ?? true)
        Button(action: onOpen) {
            VStack(spacing: 7) {
                Group {
                    if hasPortrait, let resolvedPortraitUri {
                        ArtworkImageView(
                            uri: resolvedPortraitUri,
                            cornerRadius: 0,
                            variantSeed: "artist:\(group.id)",
                            revision: revision,
                            targetPixelSize: 280,
                            onlineAllowed: onlineAllowed,
                            useGeneratedPlaceholder: true,
                            subduedPlaceholder: true
                        )
                    } else {
                        ZStack {
                            PrismGeneratedCoverView(identity: "artist:\(group.id)", subdued: true)
                            Text(initialCharacter)
                                .font(.system(size: 36, weight: .semibold))
                                .foregroundStyle(Color(prismHex: 0xF6F5FF))
                        }
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(Circle())

                Text(group.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onSurface)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text(PrismL10n.tr("\(group.tracks.count) 首歌曲", "\(group.tracks.count) tracks"))
                    .font(.system(size: 12))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onOpen) {
                Label(PrismL10n.tr("查看歌曲", "Open Artist"), systemImage: "music.note.list")
            }
            Button(action: onEditPortrait) {
                Label(PrismL10n.tr("更换艺人头像", "Change Artist Portrait"), systemImage: "person.crop.circle")
            }
        }
    }
}

// MARK: - Artist Detail View

public struct ArtistDetailView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState

    public let artist: ArtistGroup
    public let onBack: () -> Void

    public init(artist: ArtistGroup, onBack: @escaping () -> Void) {
        self.artist = artist
        self.onBack = onBack
    }

    public var body: some View {
        let _ = appLanguage
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                PrismPageHeader(
                    title: artist.name,
                    subtitle: PrismL10n.tr("\(artist.tracks.count) 首歌曲", "\(artist.tracks.count) tracks"),
                    onBack: onBack
                ) {
                    PrismGlassIconButton(
                        systemName: "person.crop.circle",
                        accessibilityLabel: PrismL10n.tr("更换艺人头像", "Change artist portrait")
                    ) {
                        appState.activeSheet = .pickArtistPortrait(artistName: artist.name)
                    }
                }

                if !artist.tracks.isEmpty {
                    PrismGlassPillButton(
                        title: PrismL10n.tr("全部播放", "Play all"),
                        systemName: "play.fill"
                    ) {
                        appState.playAll(artist.tracks)
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .padding(.bottom, 10)
                }

                ForEach(artist.tracks) { track in
                    PrismTrackRowView(
                        track: track,
                        isCurrent: appState.playbackState.currentTrack?.id == track.id,
                        isResolving: appState.resolvingTrackId == track.id,
                        artworkRevision: appState.artworkRevision,
                        onlineAllowed: appState.settings.onlineMaterialsEnabled,
                        onPlay: { appState.playTrack(track, inContext: artist.tracks) },
                        onMenu: { appState.activeSheet = .trackOptions(track: track, contextTracks: artist.tracks) }
                    )
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
    }
}
