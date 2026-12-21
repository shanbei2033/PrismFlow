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
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    public let onOpenSettings: () -> Void

    private enum LibraryTrackFilter: Hashable {
        case all
        case local
        case online
    }

    @State private var searchOpen = false
    @State private var query = ""
    @State private var sortOrder: TrackSortOrder = .titleAscending
    @State private var sourceFilter: LibraryTrackFilter = .all
    @State private var showFolderPicker = false
    @State private var showFilesPicker = false
    @State private var displayedTracks: [CatalogTrack] = []

    public init(onOpenSettings: @escaping () -> Void) {
        self.onOpenSettings = onOpenSettings
    }

    private func rebuildDisplayedTracks() {
        guard let appActions else {
            displayedTracks = []
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let searched: [CatalogTrack]
        if trimmed.isEmpty {
            searched = appActions.snapshot.tracks
        } else {
            searched = appActions.snapshot.search(trimmed)
        }
        let activeFilter: LibraryTrackFilter = uiState.savedOnlineTrackCount > 0 ? sourceFilter : .all
        let base: [CatalogTrack]
        switch activeFilter {
        case .all: base = searched
        case .local: base = searched.filter(\.isLocal)
        case .online: base = searched.filter { !$0.isLocal }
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
        let _ = appLanguage
        let tracks = displayedTracks
        let currentTrackId = uiState.currentTrackId
        let resolvingTrackId = uiState.resolvingTrackId
        let artworkRevision = uiState.artworkRevision
        let onlineEnabled = uiState.settings.onlineMaterialsEnabled

        // Pinned Page Header & Search Bar OUTSIDE List (zero SwiftUI List multi-button row tap forwarding!)
        // + Native UICollectionView-backed List below for true 120Hz cell recycling & finger-sticky scrolling!
        VStack(spacing: 0) {
            PrismPageHeader(
                title: PrismL10n.tr("曲库", "Library"),
                subtitle: PrismL10n.tr("\(uiState.libraryTrackCount) 首歌曲", "\(uiState.libraryTrackCount) tracks"),
                trailing: {
                    HStack(spacing: 4) {
                        PrismGlassIconButton(
                            systemName: searchOpen ? "xmark" : "magnifyingglass",
                            accessibilityLabel: searchOpen
                                ? PrismL10n.tr("关闭曲库搜索", "Close library search")
                                : PrismL10n.tr("搜索曲库", "Search library")
                        ) {
                            withAnimation(.snappy(duration: 0.22)) {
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
                                Task { await appActions?.rescanLibrary() }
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
                            PrismGlassIconButton(
                                systemName: "play.fill",
                                accessibilityLabel: PrismL10n.tr("全部播放", "Play all"),
                                tint: colors.onPrimaryContainer,
                                size: 44,
                                iconSize: 16
                            ) {
                                appActions?.playAll(tracks)
                            }
                            .background(Circle().fill(colors.primaryContainer))
                        }
                    }
                }
            )

            if uiState.savedOnlineTrackCount > 0 {
                HStack(spacing: 8) {
                    filterChip(.all, title: PrismL10n.tr("全部", "All"))
                    filterChip(.local, title: PrismL10n.tr("本地", "Local"))
                    filterChip(.online, title: PrismL10n.tr("在线", "Online"))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)
                .padding(.bottom, 8)
            }

            if searchOpen {
                PrismSearchBar(
                    text: $query,
                    placeholder: PrismL10n.tr("搜索曲库", "Search library")
                )
                .padding(.horizontal, PrismMetrics.horizontalPadding)
                .padding(.bottom, 8)
            }

            if uiState.isImporting {
                HStack(spacing: 10) {
                    ProgressView().tint(colors.primary)
                    Text(PrismL10n.tr("正在扫描导入本地音乐…", "Importing local music…"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PrismMetrics.horizontalPadding)
                .padding(.vertical, 8)
            }

            LibraryEnrichmentPillView()
                .frame(maxWidth: .infinity, alignment: .leading)

            if tracks.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    Group {
                        if uiState.libraryTrackCount == 0 {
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
                                    .buttonStyle(.plain)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.primary)

                                    Button(PrismL10n.tr("打开设置", "Open Settings"), action: onOpenSettings)
                                        .buttonStyle(.plain)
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
                    }
                    .padding(.bottom, PrismMetrics.bottomChromeClearance)
                }
            } else {
                List {
                    ForEach(tracks) { track in
                        PrismTrackRowView(
                            track: track,
                            isCurrent: currentTrackId == track.id,
                            isResolving: resolvingTrackId == track.id,
                            artworkRevision: artworkRevision,
                            onlineAllowed: onlineEnabled,
                            showCloudBadge: !track.isLocal,
                            enableLongPressMenu: false,
                            onPlay: { appActions?.playTrack(track, inContext: tracks) },
                            onMenu: { appActions?.activeSheet = .trackOptions(track: track, contextTracks: tracks) }
                        )
                        .padding(.vertical, 1)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        .onAppear {
                            if track.isLocal && (track.artworkUri?.isEmpty != false
                                || track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                                appActions?.enrichVisibleTracks(ids: [track.id])
                            }
                        }
                    }

                    // Explicit trailing clearance INSIDE List so rows scroll cleanly behind the glass Dock & TabBar!
                    Color.clear
                        .frame(height: PrismMetrics.bottomChromeClearance)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 1)
            }
        }
        .background(colors.background)
        .onAppear {
            rebuildDisplayedTracks()
        }
        .onChange(of: uiState.catalogVersion) { _, _ in
            rebuildDisplayedTracks()
        }
        .onChange(of: query) { _, _ in
            rebuildDisplayedTracks()
        }
        .onChange(of: sortOrder) { _, _ in
            rebuildDisplayedTracks()
        }
        .onChange(of: sourceFilter) { _, _ in
            rebuildDisplayedTracks()
        }
        .onChange(of: uiState.savedOnlineTrackCount) { _, count in
            if count == 0 && sourceFilter != .all {
                sourceFilter = .all
            }
            rebuildDisplayedTracks()
        }
        .sheet(isPresented: $showFolderPicker) {
            DocumentPickerView(contentTypes: [.folder], allowsMultipleSelection: false) { urls in
                Task { await appActions?.importURLs(urls) }
            }
        }
        .sheet(isPresented: $showFilesPicker) {
            DocumentPickerView(contentTypes: [.audio], allowsMultipleSelection: true) { urls in
                Task { await appActions?.importURLs(urls) }
            }
        }
    }

    private func filterChip(_ filter: LibraryTrackFilter, title: String) -> some View {
        let selected = sourceFilter == filter
        return Button {
            withAnimation(.snappy(duration: 0.20)) {
                sourceFilter = filter
            }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? colors.onPrimaryContainer : colors.onSurfaceVariant)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? colors.primaryContainer : colors.surfaceVariant.opacity(0.75))
                )
        }
        .buttonStyle(.plain)
    }
}

/// Isolated observer for `uiState.enrichmentStatus` so enrichment progress ticks never invalidate Library rows.
private struct LibraryEnrichmentPillView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(PrismUIState.self) private var uiState

    var body: some View {
        let _ = appLanguage
        switch uiState.enrichmentStatus {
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
