import SwiftUI

// MARK: - Albums View (1:1 Parity with Android PrismAlbums)

public struct AlbumsView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?

    @State private var selectedAlbumId: String?

    private let columns = [
        GridItem(.adaptive(minimum: 142), spacing: 14, alignment: .top),
    ]

    public init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    public var body: some View {
        let albums = appState.albumGroups
        Group {
            if let id = selectedAlbumId, let album = albums.first(where: { $0.id == id }) {
                AlbumDetailView(album: album) {
                    selectedAlbumId = nil
                }
            } else {
                albumsGrid(albums: albums)
            }
        }
        .background(colors.background)
    }

    private func albumsGrid(albums: [AlbumGroup]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                PrismPageHeader(title: PrismL10n.tr("专辑", "Albums"), onBack: onBack)

                if albums.isEmpty {
                    PrismEmptyStateView(
                        title: PrismL10n.tr("还没有专辑", "No albums yet"),
                        detail: PrismL10n.tr("导入带专辑信息的歌曲后会显示在这里。", "Albums appear after importing songs with album information."),
                        systemName: "square.stack"
                    )
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(albums) { album in
                            Button {
                                selectedAlbumId = album.id
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    ArtworkImageView(
                                        uri: album.artworkUri,
                                        cornerRadius: 16,
                                        variantSeed: album.id,
                                        revision: appState.artworkRevision,
                                        targetPixelSize: 360,
                                        onlineAllowed: appState.settings.onlineMaterialsEnabled
                                    )
                                    .aspectRatio(1, contentMode: .fit)

                                    Text(album.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.onSurface)
                                        .lineLimit(2)
                                        .padding(.top, 3)

                                    if !album.artist.isEmpty {
                                        Text(album.artist)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if album.artworkUri == nil {
                                    appState.enrichVisibleTracks(ids: Array(album.tracks.prefix(2).map(\.id)))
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

public struct AlbumDetailView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var appState: PrismAppState

    public let album: AlbumGroup
    public let onBack: () -> Void

    public init(album: AlbumGroup, onBack: @escaping () -> Void) {
        self.album = album
        self.onBack = onBack
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                PrismPageHeader(
                    title: album.title,
                    subtitle: PrismL10n.tr("\(album.tracks.count) 首歌曲", "\(album.tracks.count) tracks"),
                    onBack: onBack
                )

                if !album.tracks.isEmpty {
                    PrismGlassPillButton(
                        title: PrismL10n.tr("全部播放", "Play all"),
                        systemName: "play.fill"
                    ) {
                        appState.playAll(album.tracks)
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .padding(.bottom, 10)
                }

                ForEach(album.tracks) { track in
                    PrismTrackRowView(
                        track: track,
                        isCurrent: appState.playbackState.currentTrack?.id == track.id,
                        isResolving: appState.resolvingTrackId == track.id,
                        artworkRevision: appState.artworkRevision,
                        onlineAllowed: appState.settings.onlineMaterialsEnabled,
                        onPlay: { appState.playTrack(track, inContext: album.tracks) },
                        onMenu: { appState.activeSheet = .trackOptions(track: track, contextTracks: album.tracks) }
                    )
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
    }
}
