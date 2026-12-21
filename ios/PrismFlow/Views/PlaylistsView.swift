import SwiftUI

public let prismFavoritesPlaylistId = "prismwave-builtin:favorites"

// MARK: - Playlists Grid View (1:1 Parity with Android PrismPlaylists)

public struct PlaylistsView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    public let onOpenFavorites: () -> Void
    public let onOpenPlaylist: (String) -> Void

    @State private var showCreateAlert = false
    @State private var newPlaylistName = ""
    @State private var renameTarget: SavedPlaylist?
    @State private var renameText = ""
    @State private var deleteTarget: SavedPlaylist?

    private let columns = [
        GridItem(.adaptive(minimum: 148), spacing: 14, alignment: .top),
    ]

    public init(
        onOpenFavorites: @escaping () -> Void,
        onOpenPlaylist: @escaping (String) -> Void
    ) {
        self.onOpenFavorites = onOpenFavorites
        self.onOpenPlaylist = onOpenPlaylist
    }

    public var body: some View {
        let _ = appLanguage
        playlistsGrid
            .background(colors.background)
        .alert(PrismL10n.tr("新建歌单", "New playlist"), isPresented: $showCreateAlert) {
            TextField(PrismL10n.tr("歌单名称", "Playlist name"), text: $newPlaylistName)
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) { newPlaylistName = "" }
            Button(PrismL10n.tr("创建", "Create")) {
                let trimmed = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { appActions?.createPlaylist(name: trimmed) }
                newPlaylistName = ""
            }
        }
        .alert(
            PrismL10n.tr("重命名歌单", "Rename playlist"),
            isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )
        ) {
            TextField(PrismL10n.tr("歌单名称", "Playlist name"), text: $renameText)
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) { renameTarget = nil }
            Button(PrismL10n.tr("保存", "Save")) {
                if let target = renameTarget {
                    let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { appActions?.renamePlaylist(id: target.id, name: trimmed) }
                }
                renameTarget = nil
            }
        }
        .alert(
            PrismL10n.tr("删除此歌单？", "Delete this playlist?"),
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )
        ) {
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) { deleteTarget = nil }
            Button(PrismL10n.tr("删除", "Delete"), role: .destructive) {
                if let target = deleteTarget {
                    appActions?.deletePlaylist(id: target.id)
                }
                deleteTarget = nil
            }
        } message: {
            Text(PrismL10n.tr("音乐文件不会被删除。", "Your music files are not deleted."))
        }
    }

    private var playlistsGrid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                PrismPageHeader(title: PrismL10n.tr("歌单", "Playlists"), trailing: {
                    PrismGlassIconButton(
                        systemName: "plus",
                        accessibilityLabel: PrismL10n.tr("新建歌单", "New playlist")
                    ) {
                        newPlaylistName = ""
                        showCreateAlert = true
                    }
                })

                LazyVGrid(columns: columns, spacing: 16) {
                    // Built-in Favorites card
                    let favorites = uiState.favoriteTracks
                    playlistCard(
                        id: prismFavoritesPlaylistId,
                        title: PrismL10n.tr("我最爱的", "My Favorites"),
                        subtitle: PrismL10n.tr("内置收藏 · \(favorites.count) 首歌曲", "Built-in favorites · \(favorites.count) tracks"),
                        customCover: nil,
                        collageUris: [],
                        fallbackArt: favorites.first(where: { $0.artworkUri != nil })?.artworkUri,
                        isFavorites: true,
                        onOpen: onOpenFavorites
                    )
                    .contextMenu {
                        if !favorites.isEmpty {
                            Button {
                                appActions?.playAll(favorites)
                            } label: {
                                Label(PrismL10n.tr("播放全部", "Play all"), systemImage: "play.fill")
                            }
                        }
                    }

                    // User playlists (O(1) precomputed collage & fallback reads — zero resolvedEntries scans on scroll!)
                    ForEach(uiState.playlists) { playlist in
                        let collage = appActions?.collageArtwork(for: playlist) ?? []
                        let fallback = uiState.playlistFallbacks[playlist.id]

                        playlistCard(
                            id: playlist.id,
                            title: playlist.name,
                            subtitle: PrismL10n.tr("\(playlist.entries.count) 首歌曲", "\(playlist.entries.count) tracks"),
                            customCover: playlist.customCoverUri,
                            collageUris: collage,
                            fallbackArt: fallback,
                            isFavorites: false,
                            onOpen: { onOpenPlaylist(playlist.id) }
                        )
                        .contextMenu {
                            if !playlist.entries.isEmpty {
                                Button {
                                    if let entries = appActions?.resolvedEntries(for: playlist), !entries.isEmpty {
                                        appActions?.playAll(entries.map(\.track))
                                    }
                                } label: {
                                    Label(PrismL10n.tr("播放全部", "Play all"), systemImage: "play.fill")
                                }
                            }
                            Button {
                                appActions?.activeSheet = .playlistCollage(playlist: playlist)
                            } label: {
                                Label(PrismL10n.tr("设置四宫格封面", "Set four-cover collage"), systemImage: "square.grid.2x2")
                            }
                            Button {
                                renameText = playlist.name
                                renameTarget = playlist
                            } label: {
                                Label(PrismL10n.tr("重命名歌单", "Rename playlist"), systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                deleteTarget = playlist
                            } label: {
                                Label(PrismL10n.tr("删除歌单", "Delete playlist"), systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
    }

    private func playlistCard(
        id: String,
        title: String,
        subtitle: String,
        customCover: String?,
        collageUris: [String?],
        fallbackArt: String?,
        isFavorites: Bool,
        onOpen: @escaping () -> Void
    ) -> some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 6) {
                PlaylistMosaicCover(
                    playlistId: id,
                    customCoverUri: customCover,
                    collageArtworkUris: collageUris,
                    fallbackArtworkUri: fallbackArt,
                    isFavorites: isFavorites,
                    cornerRadius: 18,
                    revision: uiState.artworkRevision,
                    onlineAllowed: uiState.settings.onlineMaterialsEnabled
                )
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(colors.onSurface)
                    .lineLimit(2)
                    .padding(.top, 2)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Favorites Detail View

public struct FavoritesDetailView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: () -> Void

    public init(onBack: @escaping () -> Void) {
        self.onBack = onBack
    }

    public var body: some View {
        let _ = appLanguage
        let tracks = appState.favoriteTracks
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                PrismPageHeader(
                    title: PrismL10n.tr("我最爱的", "My Favorites"),
                    subtitle: PrismL10n.tr("\(tracks.count) 首歌曲", "\(tracks.count) tracks"),
                    onBack: onBack
                )

                if !tracks.isEmpty {
                    PrismGlassPillButton(
                        title: PrismL10n.tr("全部播放", "Play all"),
                        systemName: "play.fill"
                    ) {
                        appState.playAll(tracks)
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .padding(.bottom, 10)
                }

                if tracks.isEmpty {
                    PrismEmptyStateView(
                        title: PrismL10n.tr("还没有收藏歌曲", "No favorites yet"),
                        detail: PrismL10n.tr("点击播放页或菜单里的爱心即可收藏。", "Tap the heart in Now Playing or any track menu."),
                        systemName: "heart"
                    )
                } else {
                    ForEach(tracks) { track in
                        PrismTrackRowView(
                            track: track,
                            isCurrent: appState.playbackState.currentTrack?.id == track.id,
                            isResolving: appState.resolvingTrackId == track.id,
                            artworkRevision: appState.artworkRevision,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            onPlay: { appState.playTrack(track, inContext: tracks) },
                            onMenu: { appState.activeSheet = .trackOptions(track: track, contextTracks: tracks) }
                        )
                    }
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
    }
}

// MARK: - User Playlist Detail View (Reorder, Collage, Rename, Delete)

public struct PlaylistDetailView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState

    public let playlist: SavedPlaylist
    public let onBack: () -> Void

    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var showDeleteConfirm = false

    public init(playlist: SavedPlaylist, onBack: @escaping () -> Void) {
        self.playlist = playlist
        self.onBack = onBack
    }

    public var body: some View {
        let _ = appLanguage
        let current = appState.playlists.first(where: { $0.id == playlist.id }) ?? playlist
        let resolved = appState.resolvedEntries(for: current)
        let tracks = resolved.map(\.track)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                PrismPageHeader(
                    title: current.name,
                    subtitle: PrismL10n.tr("\(resolved.count) 首歌曲", "\(resolved.count) tracks"),
                    onBack: onBack
                ) {
                    Menu {
                        if !tracks.isEmpty {
                            Button {
                                appState.playAll(tracks)
                            } label: {
                                Label(PrismL10n.tr("播放全部", "Play all"), systemImage: "play.fill")
                            }
                        }
                        Button {
                            appState.activeSheet = .playlistCollage(playlist: current)
                        } label: {
                            Label(PrismL10n.tr("设置四宫格封面", "Set four-cover collage"), systemImage: "square.grid.2x2")
                        }
                        Button {
                            renameText = current.name
                            showRenameAlert = true
                        } label: {
                            Label(PrismL10n.tr("重命名歌单", "Rename playlist"), systemImage: "pencil")
                        }
                        Divider()
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label(PrismL10n.tr("删除歌单", "Delete playlist"), systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(colors.onSurface)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(PrismL10n.tr("歌单选项", "Playlist options"))
                }

                if !tracks.isEmpty {
                    PrismGlassPillButton(
                        title: PrismL10n.tr("全部播放", "Play all"),
                        systemName: "play.fill"
                    ) {
                        appState.playAll(tracks)
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .padding(.bottom, 10)
                }

                if resolved.isEmpty {
                    PrismEmptyStateView(
                        title: PrismL10n.tr("暂无曲目", "No tracks yet"),
                        detail: PrismL10n.tr("从曲库或搜索结果将歌曲添加到此歌单。", "Add tracks from your library or search results."),
                        systemName: "music.note"
                    )
                } else {
                    ForEach(Array(resolved.enumerated()), id: \.element.id) { index, item in
                        PrismTrackRowView(
                            track: item.track,
                            isCurrent: appState.playbackState.currentTrack?.id == item.track.id,
                            isResolving: appState.resolvingTrackId == item.track.id,
                            artworkRevision: appState.artworkRevision,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            enableLongPressMenu: false,
                            onPlay: { appState.playTrack(item.track, inContext: tracks) },
                            onMenu: { appState.activeSheet = .trackOptions(track: item.track, contextTracks: tracks) }
                        )
                        .contextMenu {
                            Button {
                                appState.playTrack(item.track, inContext: tracks)
                            } label: {
                                Label(PrismL10n.tr("播放", "Play"), systemImage: "play.fill")
                            }
                            if index > 0 {
                                Button {
                                    appState.movePlaylistTrack(in: current.id, from: index, to: index - 1)
                                } label: {
                                    Label(PrismL10n.tr("上移一位", "Move up"), systemImage: "arrow.up")
                                }
                            }
                            if index + 1 < resolved.count {
                                Button {
                                    appState.movePlaylistTrack(in: current.id, from: index, to: index + 1)
                                } label: {
                                    Label(PrismL10n.tr("下移一位", "Move down"), systemImage: "arrow.down")
                                }
                            }
                            Button(role: .destructive) {
                                appState.removeTrack(entryId: item.entry.entryId, fromPlaylist: current.id)
                            } label: {
                                Label(PrismL10n.tr("从歌单移除", "Remove from playlist"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .alert(PrismL10n.tr("重命名歌单", "Rename playlist"), isPresented: $showRenameAlert) {
            TextField(PrismL10n.tr("歌单名称", "Playlist name"), text: $renameText)
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
            Button(PrismL10n.tr("保存", "Save")) {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { appState.renamePlaylist(id: current.id, name: trimmed) }
            }
        }
        .alert(PrismL10n.tr("删除此歌单？", "Delete this playlist?"), isPresented: $showDeleteConfirm) {
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
            Button(PrismL10n.tr("删除", "Delete"), role: .destructive) {
                appState.deletePlaylist(id: current.id)
                onBack()
            }
        } message: {
            Text(PrismL10n.tr("音乐文件不会被删除。", "Your music files are not deleted."))
        }
    }
}
