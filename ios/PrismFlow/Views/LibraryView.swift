import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - iOS Files Picker Wrapper (UIDocumentPickerViewController)

public struct DocumentPickerView: UIViewControllerRepresentable {
    public let contentTypes: [UTType]
    public let allowsMultipleSelection: Bool
    public let onPick: ([URL]) -> Void

    public init(
        contentTypes: [UTType],
        allowsMultipleSelection: Bool = true,
        onPick: @escaping ([URL]) -> Void
    ) {
        self.contentTypes = contentTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.onPick = onPick
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        controller.allowsMultipleSelection = allowsMultipleSelection
        controller.delegate = context.coordinator
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

// MARK: - Library View (1:1 Parity with Android PrismLibrary + iOS Files Import)

public struct LibraryView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var appState: PrismAppState

    public let onOpenSettings: () -> Void

    @State private var searchOpen = false
    @State private var query = ""
    @State private var sortOrder: TrackSortOrder = .titleAscending
    @State private var showFolderPicker = false
    @State private var showFilesPicker = false
    @State private var displayedTracks: [CatalogTrack] = []

    public init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
    }

    private func rebuildDisplayedTracks() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [CatalogTrack]
        if trimmed.isEmpty {
            base = appState.snapshot.tracks
        } else {
            base = appState.snapshot.search(trimmed)
        }
        switch sortOrder {
        case .titleAscending:
            displayedTracks = base.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artistAscending:
            displayedTracks = base.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .albumAscending:
            displayedTracks = base.sorted { $0.album.localizedCaseInsensitiveCompare($1.album) == .orderedAscending }
        case .durationDescending:
            displayedTracks = base.sorted { $0.durationMs > $1.durationMs }
        case .recentlyAdded:
            displayedTracks = base.sorted { ($0.modifiedAtMs ?? 0) > ($1.modifiedAtMs ?? 0) }
        }
    }

    public var body: some View {
        let tracks = displayedTracks
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                PrismPageHeader(
                    title: PrismL10n.tr("曲库", "Library"),
                    subtitle: PrismL10n.tr("\(appState.snapshot.tracks.count) 首歌曲", "\(appState.snapshot.tracks.count) tracks"),
                    trailing: {
                    HStack(spacing: 4) {
                        PrismGlassIconButton(
                            systemName: searchOpen ? "xmark" : "magnifyingglass",
                            accessibilityLabel: searchOpen
                                ? PrismL10n.tr("关闭曲库搜索", "Close library search")
                                : PrismL10n.tr("搜索曲库", "Search library")
                        ) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if searchOpen { query = "" }
                                searchOpen.toggle()
                            }
                        }

                        Menu {
                            Picker(PrismL10n.tr("排序方式", "Sort by"), selection: $sortOrder) {
                                Text(PrismL10n.tr("按歌名", "Title")).tag(TrackSortOrder.titleAscending)
                                Text(PrismL10n.tr("按艺人", "Artist")).tag(TrackSortOrder.artistAscending)
                                Text(PrismL10n.tr("按专辑", "Album")).tag(TrackSortOrder.albumAscending)
                                Text(PrismL10n.tr("按时长", "Duration")).tag(TrackSortOrder.durationDescending)
                                Text(PrismL10n.tr("最近添加", "Recently Added")).tag(TrackSortOrder.recentlyAdded)
                            }
                            Divider()
                            Button {
                                showFolderPicker = true
                            } label: {
                                Label(PrismL10n.tr("导入文件夹", "Import Folder"), systemImage: "folder.badge.plus")
                            }
                            Button {
                                showFilesPicker = true
                            } label: {
                                Label(PrismL10n.tr("导入音频文件", "Import Audio Files"), systemImage: "doc.badge.plus")
                            }
                            Button {
                                Task { await appState.rescanLibrary() }
                            } label: {
                                Label(PrismL10n.tr("重新扫描", "Rescan"), systemImage: "arrow.clockwise")
                            }
                            Button(action: onOpenSettings) {
                                Label(PrismL10n.tr("本地曲库设置", "Library Settings"), systemImage: "gearshape")
                            }
                        } label: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(PrismL10n.tr("排序与导入", "Sort and import"))

                        if !tracks.isEmpty {
                            PrismGlassPillButton(
                                title: PrismL10n.tr("全部播放", "Play all"),
                                systemName: "play.fill"
                            ) {
                                appState.playAll(tracks)
                            }
                        }
                    }
                })

                if searchOpen {
                    PrismSearchBar(
                        text: $query,
                        placeholder: PrismL10n.tr("搜索曲库", "Search library")
                    )
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .padding(.bottom, 8)
                }

                if appState.isImporting {
                    HStack(spacing: 10) {
                        ProgressView().tint(colors.primary)
                        Text(PrismL10n.tr("正在扫描导入本地音乐…", "Importing local music…"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                    .padding(.vertical, 8)
                }

                enrichmentPill

                if tracks.isEmpty {
                    if appState.snapshot.tracks.isEmpty {
                        VStack(spacing: 10) {
                            PrismEmptyStateView(
                                title: PrismL10n.tr("曲库还是空的", "Your library is empty"),
                                detail: PrismL10n.tr("从「文件」选择音乐文件夹或音频文件即可导入。", "Import folders or audio files from the iOS Files app."),
                                systemName: "music.note.list",
                                buttonTitle: PrismL10n.tr("添加音乐文件夹", "Add Music Folder")
                            ) {
                                showFolderPicker = true
                            }
                            HStack(spacing: 16) {
                                Button(PrismL10n.tr("导入单个文件", "Import Files")) {
                                    showFilesPicker = true
                                }
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(colors.primary)

                                Button(PrismL10n.tr("打开设置", "Open Settings"), action: onOpenSettings)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                    } else {
                        PrismEmptyStateView(
                            title: PrismL10n.tr("没有找到匹配歌曲", "No matching songs"),
                            detail: PrismL10n.tr("换个歌名、艺人或专辑试试。", "Try a different title, artist, or album."),
                            systemName: "magnifyingglass"
                        )
                    }
                } else {
                    ForEach(tracks) { track in
                        PrismTrackRowView(
                            track: track,
                            isCurrent: appState.playbackState.currentTrack?.id == track.id,
                            isResolving: appState.resolvingTrackId == track.id,
                            artworkRevision: appState.artworkRevision,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled,
                            enableLongPressMenu: false,
                            onPlay: { appState.playTrack(track, inContext: tracks) },
                            onMenu: { appState.activeSheet = .trackOptions(track: track, contextTracks: tracks) }
                        )
                        .contextMenu {
                            Button {
                                appState.playTrack(track, inContext: tracks)
                            } label: {
                                Label(PrismL10n.tr("播放", "Play"), systemImage: "play.fill")
                            }
                            Button {
                                appState.playNext(track)
                            } label: {
                                Label(PrismL10n.tr("下一首播放", "Play Next"), systemImage: "text.insert")
                            }
                            Button {
                                appState.addToQueue(track)
                            } label: {
                                Label(PrismL10n.tr("添加到队列", "Add to Queue"), systemImage: "text.append")
                            }
                            Button {
                                appState.toggleFavorite(track)
                            } label: {
                                Label(
                                    appState.isFavorite(track.id)
                                        ? PrismL10n.tr("取消收藏", "Remove Favorite")
                                        : PrismL10n.tr("收藏", "Favorite"),
                                    systemImage: appState.isFavorite(track.id) ? "heart.slash" : "heart"
                                )
                            }
                            Button {
                                appState.activeSheet = .addToPlaylist(track: track)
                            } label: {
                                Label(PrismL10n.tr("添加到歌单", "Add to Playlist"), systemImage: "rectangle.stack.badge.plus")
                            }
                            if track.isLocal {
                                Divider()
                                Button {
                                    appState.activeSheet = .pickOnlineCover(track: track)
                                } label: {
                                    Label(PrismL10n.tr("更换封面", "Change Cover"), systemImage: "photo")
                                }
                                Button {
                                    appState.activeSheet = .editTrackMetadata(track: track)
                                } label: {
                                    Label(PrismL10n.tr("编辑元数据", "Edit Metadata"), systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    Task { await appState.removeTrackFromLibrary(track) }
                                } label: {
                                    Label(PrismL10n.tr("从曲库移除", "Remove from Library"), systemImage: "trash")
                                }
                            }
                        }
                        .onAppear {
                            appState.enrichVisibleTracks(ids: [track.id])
                        }
                    }
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .onAppear {
            rebuildDisplayedTracks()
        }
        .onChange(of: appState.snapshot.tracks) { _, _ in
            rebuildDisplayedTracks()
        }
        .onChange(of: query) { _, _ in
            rebuildDisplayedTracks()
        }
        .onChange(of: sortOrder) { _, _ in
            rebuildDisplayedTracks()
        }
        .sheet(isPresented: $showFolderPicker) {
            DocumentPickerView(contentTypes: [.folder], allowsMultipleSelection: false) { urls in
                Task { await appState.importURLs(urls) }
            }
        }
        .sheet(isPresented: $showFilesPicker) {
            DocumentPickerView(contentTypes: [.audio], allowsMultipleSelection: true) { urls in
                Task { await appState.importURLs(urls) }
            }
        }
    }

    @ViewBuilder
    private var enrichmentPill: some View {
        switch appState.enrichmentStatus {
        case .idle:
            EmptyView()
        case .running(let completed, let total):
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.75)
                    .tint(colors.primary)
                Text(PrismL10n.tr("正在自动补全封面与资料 (\(completed)/\(total))", "Enriching metadata (\(completed)/\(total))"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(colors.onPrimaryContainer)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(colors.primaryContainer))
            .padding(.horizontal, PrismMetrics.horizontalPadding)
            .padding(.bottom, 6)
        case .completed(let updated) where updated > 0:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.primary)
                Text(PrismL10n.tr("已自动补全 \(updated) 首歌曲资料", "Enriched \(updated) tracks"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(colors.onPrimaryContainer)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(colors.primaryContainer))
            .padding(.horizontal, PrismMetrics.horizontalPadding)
            .padding(.bottom, 6)
        default:
            EmptyView()
        }
    }
}
