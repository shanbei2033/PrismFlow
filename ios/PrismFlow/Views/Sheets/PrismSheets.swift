import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Root Sheet Router (Apple HIG: single active sheet, grabber visible, Cancel + Done/Save)

public struct PrismSheetRouterView: View {
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState
    public let sheet: PrismActiveSheet

    public init(sheet: PrismActiveSheet) {
        self.sheet = sheet
    }

    public var body: some View {
        let _ = appLanguage
        switch sheet {
        case .trackOptions(let track, let context):
            TrackOptionsSheet(track: track, contextTracks: context)
        case .editTrackMetadata(let track):
            TrackMetadataEditorSheet(track: track)
        case .pickOnlineCover(let track):
            OnlineCoverPickerSheet(track: track)
        case .pickArtistPortrait(let artistName):
            ArtistPortraitPickerSheet(artistName: artistName)
        case .pickLyrics(let track):
            LyricPickerSheet(track: track)
        case .lyricTools(let track):
            LyricToolsSheet(track: track)
        case .addToPlaylist(let track):
            AddToPlaylistSheet(track: track)
        case .trackInfo(let track):
            TrackInfoSheet(track: track)
        case .manageSources:
            ManageSourcesSheet()
        case .playlistCollage(let playlist):
            PlaylistCollageSheet(playlist: playlist)
        }
    }
}

// MARK: - 1. Track Options Sheet

public struct TrackOptionsSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let track: CatalogTrack
    let contextTracks: [CatalogTrack]

    @State private var showRemoveConfirm = false

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            ScrollView {
                VStack(spacing: 4) {
                    // Track summary header
                    HStack(spacing: 12) {
                        ArtworkImageView(
                            uri: track.artworkUri,
                            cornerRadius: 10,
                            variantSeed: track.title,
                            revision: appState.artworkRevision,
                            targetPixelSize: 160,
                            onlineAllowed: appState.settings.onlineMaterialsEnabled
                        )
                        .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                                .lineLimit(2)
                            Text(track.displayArtist)
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(systemName: "play.fill", title: PrismL10n.tr("立即播放", "Play now")) {
                        dismiss()
                        appState.playTrack(track, inContext: contextTracks)
                    }
                    PrismOptionRow(systemName: "text.insert", title: PrismL10n.tr("下一首播放", "Play next")) {
                        dismiss()
                        appState.playNext(track)
                    }
                    PrismOptionRow(systemName: "text.append", title: PrismL10n.tr("添加到播放队列", "Add to queue")) {
                        dismiss()
                        appState.addToQueue(track)
                    }
                    let isFav = appState.isFavorite(track.id)
                    PrismOptionRow(
                        systemName: isFav ? "heart.fill" : "heart",
                        title: isFav ? PrismL10n.tr("取消收藏", "Remove favorite") : PrismL10n.tr("收藏到我最爱的", "Add to favorites")
                    ) {
                        appState.toggleFavorite(track)
                        dismiss()
                    }
                    if !track.isLocal
                        && !track.id.lowercased().hasPrefix("hits:")
                        && !(track.playbackUri?.lowercased().hasPrefix("applemusic://companion/") ?? false) {
                        let _ = appState.savedOnlineIdsVersion
                        let inLibrary = appState.isSavedInLibrary(track)
                        PrismOptionRow(
                            systemName: inLibrary ? "checkmark.circle.fill" : "plus.circle",
                            title: inLibrary
                                ? PrismL10n.tr("从曲库移除", "Remove from library")
                                : PrismL10n.tr("添加到曲库", "Add to library"),
                            isDestructive: inLibrary
                        ) {
                            appState.toggleSaveOnlineTrackToLibrary(track)
                            dismiss()
                        }
                    }
                    PrismOptionRow(systemName: "rectangle.stack.badge.plus", title: PrismL10n.tr("添加到歌单", "Add to playlist")) {
                        appState.activeSheet = .addToPlaylist(track: track)
                    }
                    if track.isLocal {
                        PrismOptionRow(systemName: "photo", title: PrismL10n.tr("更换封面", "Change cover")) {
                            appState.activeSheet = .pickOnlineCover(track: track)
                        }
                        PrismOptionRow(systemName: "pencil", title: PrismL10n.tr("编辑元数据", "Edit metadata")) {
                            appState.activeSheet = .editTrackMetadata(track: track)
                        }
                    }
                    PrismOptionRow(systemName: "quote.bubble", title: PrismL10n.tr("选择或匹配歌词", "Pick lyrics")) {
                        appState.activeSheet = .pickLyrics(track: track)
                    }
                    PrismOptionRow(systemName: "info.circle", title: PrismL10n.tr("曲目信息", "Track information")) {
                        appState.activeSheet = .trackInfo(track: track)
                    }
                    if track.isLocal {
                        PrismOptionRow(
                            systemName: "trash",
                            title: PrismL10n.tr("从曲库移除", "Remove from library"),
                            isDestructive: true
                        ) {
                            showRemoveConfirm = true
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .navigationTitle(PrismL10n.tr("曲目选项", "Track options"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("关闭", "Close")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .alert(PrismL10n.tr("从曲库移除此歌曲？", "Remove this song from the library?"), isPresented: $showRemoveConfirm) {
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
            Button(PrismL10n.tr("确认移除", "Remove"), role: .destructive) {
                Task {
                    await appState.removeTrackFromLibrary(track)
                    dismiss()
                }
            }
        } message: {
            Text(PrismL10n.tr("不会删除你的原始音乐文件。", "Your original music file is not deleted."))
        }
    }
}

// MARK: - 2. Track Metadata Editor Sheet (With Online Auto-Fill Candidates)

public struct TrackMetadataEditorSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let track: CatalogTrack

    @State private var titleText: String
    @State private var artistText: String
    @State private var albumText: String
    @State private var candidates: [TrackMetadataCandidate] = []
    @State private var searching = false

    public init(track: CatalogTrack) {
        self.track = track
        _titleText = State(initialValue: track.title)
        _artistText = State(initialValue: track.artist)
        _albumText = State(initialValue: track.album)
    }

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            Form {
                Section(PrismL10n.tr("手动编辑", "Manual tags")) {
                    TextField(PrismL10n.tr("歌曲名称", "Title"), text: $titleText)
                    TextField(PrismL10n.tr("艺人", "Artist"), text: $artistText)
                    TextField(PrismL10n.tr("专辑", "Album"), text: $albumText)
                }

                if appState.settings.onlineMaterialsEnabled {
                    Section {
                        Button {
                            Task { await lookupCandidates() }
                        } label: {
                            HStack {
                                Image(systemName: "magnifyingglass")
                                Text(searching ? PrismL10n.tr("正在匹配在线资料…", "Searching online…") : PrismL10n.tr("搜索在线元数据候选", "Search online metadata"))
                                Spacer()
                                if searching { ProgressView() }
                            }
                        }
                        .disabled(searching)

                        ForEach(candidates) { candidate in
                            Button {
                                titleText = candidate.title
                                artistText = candidate.artist
                                albumText = candidate.album
                            } label: {
                                HStack(spacing: 10) {
                                    ArtworkImageView(
                                        uri: candidate.coverRef,
                                        cornerRadius: 8,
                                        variantSeed: candidate.id,
                                        targetPixelSize: 120,
                                        onlineAllowed: true
                                    )
                                    .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(colors.onSurface)
                                        Text("\(candidate.artist) · \(candidate.album)")
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                        Text(candidate.source.displayName)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(colors.primary)
                                    }
                                }
                            }
                        }
                    } header: {
                        Text(PrismL10n.tr("在线匹配候选", "Online candidates"))
                    }
                }
            }
            .navigationTitle(PrismL10n.tr("编辑元数据", "Edit metadata"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("取消", "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(PrismL10n.tr("保存", "Save")) {
                        appState.saveManualMetadata(
                            trackId: track.id,
                            title: titleText.trimmingCharacters(in: .whitespacesAndNewlines),
                            artist: artistText.trimmingCharacters(in: .whitespacesAndNewlines),
                            album: albumText.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        dismiss()
                    }
                    .disabled(titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func lookupCandidates() async {
        searching = true
        defer { searching = false }
        candidates = await appState.metadataService.searchMetadata(
            title: titleText.isEmpty ? track.title : titleText,
            artist: artistText.isEmpty ? nil : artistText,
            album: albumText.isEmpty ? nil : albumText,
            durationMs: track.durationMs
        )
    }
}

// MARK: - 3. Online & Local Cover Picker Sheet

public struct OnlineCoverPickerSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let track: CatalogTrack

    @State private var candidates: [TrackMetadataCandidate] = []
    @State private var isLoading = true
    @State private var selectedPhotoItem: PhotosPickerItem?

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(track.title)
                        .font(.system(size: 14))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 18)

                    if isLoading {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(PrismL10n.tr("正在查找在线封面…", "Finding online artwork…"))
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                    } else if candidates.isEmpty {
                        Text(PrismL10n.tr("暂未找到匹配封面，可从相册选图或重试。", "No matching covers found. Choose from Photos or retry."))
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(candidates) { item in
                            Button {
                                appState.saveManualCover(
                                    trackId: track.id,
                                    coverUri: item.coverRef,
                                    backfillArtist: item.artist,
                                    backfillAlbum: item.album
                                )
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImageView(
                                        uri: item.coverRef,
                                        cornerRadius: 12,
                                        variantSeed: item.id,
                                        targetPixelSize: 220,
                                        onlineAllowed: true
                                    )
                                    .frame(width: 76, height: 76)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.album.isEmpty ? item.title : item.album)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(colors.onSurface)
                                            .lineLimit(2)
                                        Text("\(item.artist) · \(item.source.displayName)")
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                .padding(10)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(colors.surfaceVariant.opacity(0.65))
                                )
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 16)
                        }
                    }

                    Divider().overlay(colors.outlineVariant.opacity(0.45)).padding(.vertical, 4)

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        HStack(spacing: 12) {
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 19))
                                .foregroundStyle(colors.primary)
                                .frame(width: 24)
                            Text(PrismL10n.tr("从系统相册选图", "Choose from Photos"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(colors.onSurface)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                    }

                    PrismOptionRow(systemName: "arrow.clockwise", title: PrismL10n.tr("重新查找在线封面", "Search online again")) {
                        Task { await loadCovers() }
                    }

                    PrismOptionRow(systemName: "arrow.uturn.backward", title: PrismL10n.tr("恢复自动封面", "Restore automatic cover")) {
                        appState.saveManualCover(trackId: track.id, coverUri: nil)
                        dismiss()
                    }
                }
                .padding(.vertical, 10)
            }
            .navigationTitle(PrismL10n.tr("选择封面", "Choose artwork"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("取消", "Cancel")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await loadCovers() }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let savedURL = await saveManualImageDataAsync(data, prefix: "cover_\(track.id)") {
                    appState.saveManualCover(trackId: track.id, coverUri: savedURL.absoluteString)
                    dismiss()
                }
            }
        }
    }

    private func loadCovers() async {
        isLoading = true
        defer { isLoading = false }
        guard appState.settings.onlineMaterialsEnabled else {
            candidates = []
            return
        }
        candidates = await appState.metadataService.searchCovers(
            title: track.title,
            artist: track.artist.isEmpty ? nil : track.artist,
            album: track.album.isEmpty ? nil : track.album
        )
    }
}

// MARK: - 4. Artist Portrait Picker Sheet

public struct ArtistPortraitPickerSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let artistName: String

    @State private var candidates: [ArtistPortraitCandidate] = []
    @State private var isLoading = false
    @State private var selectedPhotoItem: PhotosPickerItem?

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(PrismL10n.tr("轻触头像即可立即应用，或从相册选择自定义照片。", "Tap a portrait to apply, or choose a photo from your library."))
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 18)

                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(PrismL10n.tr("正在查找艺人头像…", "Searching artist portraits…"))
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                    } else if !candidates.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(candidates) { item in
                                    Button {
                                        Task {
                                            await appState.saveManualArtistPortrait(candidate: item, for: artistName)
                                            dismiss()
                                        }
                                    } label: {
                                        VStack(spacing: 6) {
                                            ArtworkImageView(
                                                uri: item.imageUrl,
                                                cornerRadius: 48,
                                                variantSeed: item.id,
                                                targetPixelSize: 240,
                                                onlineAllowed: true
                                            )
                                            .frame(width: 96, height: 96)
                                            .clipShape(Circle())
                                            Text(item.source.displayName)
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundStyle(colors.onSurfaceVariant)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 6)
                        }
                    }

                    PrismOptionRow(systemName: "magnifyingglass", title: PrismL10n.tr("查找在线头像", "Find online portraits")) {
                        Task { await searchPortraits() }
                    }

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        HStack(spacing: 12) {
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 19))
                                .foregroundStyle(colors.primary)
                                .frame(width: 24)
                            Text(PrismL10n.tr("从相册选图", "Choose from Photos"))
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(colors.onSurface)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                    }

                    PrismOptionRow(systemName: "arrow.uturn.backward", title: PrismL10n.tr("恢复自动头像", "Restore automatic portrait")) {
                        appState.restoreAutomaticArtistPortrait(for: artistName)
                        dismiss()
                    }
                }
                .padding(.vertical, 10)
            }
            .navigationTitle(artistName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("取消", "Cancel")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await searchPortraits() }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    appState.saveManualArtistPortrait(photoData: data, for: artistName)
                    dismiss()
                }
            }
        }
    }

    private func searchPortraits() async {
        guard appState.settings.onlineMaterialsEnabled else { return }
        isLoading = true
        defer { isLoading = false }
        candidates = await appState.portraitService.searchPortraits(for: artistName)
    }
}

// MARK: - 5. Lyric Tools Sheet (Font Size 20-44pt, Timing Offset, Re-Search, Import Local)

public struct LyricToolsSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let track: CatalogTrack
    @State private var showLyricFilePicker = false

    private var formattedOffset: String {
        let sec = Double(appState.settings.lyricOffsetMs) / 1000.0
        let sign = sec >= 0 ? "+" : ""
        return PrismL10n.tr("当前偏移 \(sign)\(String(format: "%.1f", sec)) 秒", "Current offset \(sign)\(String(format: "%.1f", sec)) s")
    }

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(track.title)
                        .font(.system(size: 14))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 18)

                    // Font size 20-44pt
                    HStack {
                        Text(PrismL10n.tr("歌词字号", "Lyric size"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                        Spacer()
                        Button {
                            appState.setLyricFontSize(appState.settings.lyricFontSizePt - LyricSizeConstraints.stepPt)
                        } label: {
                            Text("A−")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 44, height: 36)
                        }
                        .disabled(appState.settings.lyricFontSizePt <= LyricSizeConstraints.minPt)

                        Text("\(appState.settings.lyricFontSizePt) pt")
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .foregroundStyle(colors.primary)
                            .frame(minWidth: 48)

                        Button {
                            appState.setLyricFontSize(appState.settings.lyricFontSizePt + LyricSizeConstraints.stepPt)
                        } label: {
                            Text("A+")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(width: 44, height: 36)
                        }
                        .disabled(appState.settings.lyricFontSizePt >= LyricSizeConstraints.maxPt)
                    }
                    .padding(.horizontal, 18)

                    // Timing offset
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(formattedOffset)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                            Spacer()
                            Button(PrismL10n.tr("重置", "Reset")) {
                                appState.resetLyricOffset()
                            }
                            .font(.system(size: 14, weight: .medium))
                            .disabled(appState.settings.lyricOffsetMs == 0)
                        }

                        HStack(spacing: 10) {
                            Button {
                                appState.adjustLyricOffset(by: -200)
                            } label: {
                                Text(PrismL10n.tr("提前 0.2 秒", "0.2 s earlier"))
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onPrimaryContainer)
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .background(RoundedRectangle(cornerRadius: 14).fill(colors.primaryContainer))
                            }
                            .buttonStyle(PrismPressScaleButtonStyle())

                            Button {
                                appState.adjustLyricOffset(by: 200)
                            } label: {
                                Text(PrismL10n.tr("延后 0.2 秒", "0.2 s later"))
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onPrimaryContainer)
                                    .frame(maxWidth: .infinity, minHeight: 46)
                                    .background(RoundedRectangle(cornerRadius: 14).fill(colors.primaryContainer))
                            }
                            .buttonStyle(PrismPressScaleButtonStyle())
                        }
                    }
                    .padding(.horizontal, 18)

                    Divider().overlay(colors.outlineVariant.opacity(0.45))

                    PrismOptionRow(
                        systemName: "magnifyingglass",
                        title: appState.onlineLyricsLoading
                            ? PrismL10n.tr("正在找歌词…", "Searching for lyrics…")
                            : PrismL10n.tr("重新自动匹配歌词", "Search online again"),
                        isEnabled: !appState.onlineLyricsLoading
                    ) {
                        dismiss()
                        appState.loadLyricsForCurrentTrack(forceOnline: true)
                    }

                    PrismOptionRow(systemName: "list.bullet.rectangle", title: PrismL10n.tr("挑选在线歌词候选", "Pick online lyrics candidate")) {
                        appState.activeSheet = .pickLyrics(track: track)
                    }

                    PrismOptionRow(systemName: "doc.text", title: PrismL10n.tr("选择本地歌词文件 (.lrc/.qrc/.yrc/.txt)", "Choose local lyrics file")) {
                        showLyricFilePicker = true
                    }

                    PrismOptionRow(systemName: "arrow.uturn.backward", title: PrismL10n.tr("清除手动歌词并恢复自动", "Restore automatic lyrics")) {
                        appState.clearManualLyrics(for: track)
                        dismiss()
                    }
                }
                .padding(.vertical, 12)
            }
            .navigationTitle(PrismL10n.tr("调整歌词", "Adjust lyrics"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(PrismL10n.tr("完成", "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showLyricFilePicker) {
            DocumentPickerView(
                contentTypes: [
                    .plainText,
                    .data,
                    UTType(filenameExtension: "lrc"),
                    UTType(filenameExtension: "qrc"),
                    UTType(filenameExtension: "yrc"),
                ].compactMap { $0 },
                allowsMultipleSelection: false
            ) { urls in
                if let url = urls.first {
                    appState.importLocalLyricFile(url: url, for: track)
                    dismiss()
                }
            }
        }
    }
}

// MARK: - 6. Online Lyric Picker Sheet

public struct LyricPickerSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let track: CatalogTrack

    @State private var titleText: String
    @State private var artistText: String
    @State private var candidates: [OnlineLyricCandidate] = []
    @State private var isLoading = true
    @State private var lastSearchWasArtistOnly = false
    @State private var lastSearchedArtist = ""
    @State private var hasTriggeredInitialSearch = false
    @State private var searchTask: Task<Void, Never>?

    public init(track: CatalogTrack) {
        self.track = track
        _titleText = State(initialValue: track.title)
        _artistText = State(initialValue: track.artist)
    }

    private var trimmedTitle: String {
        titleText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedArtist: String {
        artistText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Compact Editable Search Header + 1-Tap Search by Artist
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "music.note")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .frame(width: 18)
                            TextField(PrismL10n.tr("歌名（可输入原语言标题）", "Title (or original language title)"), text: $titleText)
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurface)
                                .submitLabel(.search)
                                .onSubmit { triggerSearch(artistOnly: false) }
                            if !titleText.isEmpty {
                                Button {
                                    titleText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.65))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(PrismL10n.tr("清空歌名", "Clear title"))
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(colors.outlineVariant.opacity(0.6), lineWidth: 0.75)
                        )

                        HStack(spacing: 8) {
                            Image(systemName: "person")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .frame(width: 18)
                            TextField(PrismL10n.tr("艺人名称", "Artist name"), text: $artistText)
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurface)
                                .submitLabel(.search)
                                .onSubmit { triggerSearch(artistOnly: trimmedTitle.isEmpty) }
                            if !artistText.isEmpty {
                                Button {
                                    artistText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.65))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(PrismL10n.tr("清空艺人", "Clear artist"))
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(colors.outlineVariant.opacity(0.6), lineWidth: 0.75)
                        )

                        HStack(spacing: 8) {
                            Button {
                                triggerSearch(artistOnly: false)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(PrismL10n.tr("搜索", "Search"))
                                        .font(.system(size: 14, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(colors.onPrimary)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(colors.primary)
                                )
                            }
                            .buttonStyle(PrismPressScaleButtonStyle())
                            .disabled(trimmedTitle.isEmpty && trimmedArtist.isEmpty)

                            Button {
                                titleText = ""
                                triggerSearch(artistOnly: true)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "music.mic")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(PrismL10n.tr("仅搜艺人歌词", "Search by artist"))
                                        .font(.system(size: 14, weight: .semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .foregroundStyle(colors.onPrimaryContainer)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(colors.primaryContainer)
                                )
                            }
                            .buttonStyle(PrismPressScaleButtonStyle())
                            .disabled(trimmedArtist.isEmpty)
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(colors.surfaceVariant.opacity(0.7))
                    )
                    .padding(.horizontal, 16)

                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(
                                lastSearchWasArtistOnly
                                    ? PrismL10n.tr("正在检索艺人曲库歌词…", "Searching artist catalog lyrics…")
                                    : PrismL10n.tr("正在检索多源歌词候选…", "Searching lyric candidates…")
                            )
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 16)
                    } else if candidates.isEmpty {
                        VStack(spacing: 8) {
                            PrismEmptyStateView(
                                title: PrismL10n.tr("未找到歌词候选", "No lyric candidates"),
                                detail: PrismL10n.tr(
                                    "翻译歌名搜不到时，点「仅搜艺人歌词」或输入原语言歌名",
                                    "If a translated title has no match, tap \"Search by artist\" or enter the original title."
                                ),
                                systemName: "quote.bubble"
                            )
                        }
                    } else {
                        if lastSearchWasArtistOnly && !lastSearchedArtist.isEmpty {
                            Text(
                                PrismL10n.tr(
                                    "以下为「\(lastSearchedArtist)」的艺人曲库歌词，轻触即可应用",
                                    "Artist catalog lyrics for \"\(lastSearchedArtist)\" — tap to apply"
                                )
                            )
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.horizontal, 18)
                        }

                        ForEach(candidates) { candidate in
                            Button {
                                appState.applyLyricCandidate(candidate, for: track)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(candidate.title)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(colors.onSurface)
                                            .multilineTextAlignment(.leading)
                                        Spacer(minLength: 4)
                                        Text(
                                            candidate.hasWordTiming
                                                ? PrismL10n.tr("逐字", "Word")
                                                : (!candidate.lines.isEmpty ? PrismL10n.tr("同步", "Synced") : PrismL10n.tr("纯文本", "Plain"))
                                        )
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(colors.onPrimaryContainer)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(colors.primaryContainer))
                                    }
                                    HStack(spacing: 6) {
                                        Text("\(candidate.artist) · \(candidate.sourceName)")
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                        if candidate.durationMs > 0 {
                                            Text("· \(prismFormatDuration(candidate.durationMs))")
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(colors.onSurfaceVariant.opacity(0.85))
                                        }
                                    }
                                    if let preview = candidate.lines.first?.text ?? candidate.plainLines.first {
                                        Text(preview)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.8))
                                            .lineLimit(1)
                                    }
                                }
                                .padding(12)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(colors.surfaceVariant.opacity(0.72))
                                )
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 16)
                        }
                    }
                }
                .padding(.vertical, 10)
            }
            .navigationTitle(PrismL10n.tr("挑选在线歌词", "Pick online lyrics"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("取消", "Cancel")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !hasTriggeredInitialSearch else { return }
            hasTriggeredInitialSearch = true
            triggerSearch(artistOnly: false)
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
        }
    }

    private func triggerSearch(artistOnly: Bool) {
        searchTask?.cancel()
        let queryTitle = artistOnly ? "" : trimmedTitle
        let queryArtist = trimmedArtist
        let effectiveArtistOnly = artistOnly || (queryTitle.isEmpty && !queryArtist.isEmpty)
        lastSearchWasArtistOnly = effectiveArtistOnly
        lastSearchedArtist = queryArtist
        isLoading = true

        searchTask = Task {
            let results: [OnlineLyricCandidate]
            if let coordinator = appState.lyricsService as? LyricCoordinator {
                results = await coordinator.searchCandidates(
                    for: track,
                    queryTitle: queryTitle,
                    queryArtist: queryArtist,
                    artistOnly: effectiveArtistOnly
                )
            } else if let plan = LyricCoordinator.buildSearchPlan(
                for: track,
                queryTitle: queryTitle,
                queryArtist: queryArtist,
                artistOnly: effectiveArtistOnly
            ) {
                results = await appState.lyricsService.searchCandidates(for: track, key: plan.key)
            } else {
                results = []
            }
            guard !Task.isCancelled else { return }
            candidates = results
            isLoading = false
        }
    }
}

// MARK: - 7. Add To Playlist Sheet

public struct AddToPlaylistSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let track: CatalogTrack
    @State private var newName = ""

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            List {
                Section(PrismL10n.tr("新建歌单并加入", "Create new playlist")) {
                    HStack {
                        TextField(PrismL10n.tr("输入歌单名称", "Playlist name"), text: $newName)
                        Button(PrismL10n.tr("创建", "Create")) {
                            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            if let created = appState.collectionsStore.createPlaylist(name: trimmed) {
                                appState.addTrack(track, toPlaylist: created.id)
                                dismiss()
                            }
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !appState.playlists.isEmpty {
                    Section(PrismL10n.tr("现有歌单", "Existing playlists")) {
                        ForEach(appState.playlists) { playlist in
                            Button {
                                appState.addTrack(track, toPlaylist: playlist.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "rectangle.stack")
                                        .foregroundStyle(colors.primary)
                                    Text(playlist.name)
                                        .foregroundStyle(colors.onSurface)
                                    Spacer()
                                    Text("\(playlist.entries.count)")
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(PrismL10n.tr("添加到歌单", "Add to playlist"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("取消", "Cancel")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 8. Track Info Sheet

public struct TrackInfoSheet: View {
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    let track: CatalogTrack

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            List {
                infoRow(PrismL10n.tr("歌曲", "Title"), value: track.title)
                infoRow(PrismL10n.tr("艺人", "Artist"), value: track.displayArtist)
                infoRow(PrismL10n.tr("专辑", "Album"), value: track.displayAlbum)
                infoRow(PrismL10n.tr("时长", "Duration"), value: track.durationMs > 0 ? prismFormatDuration(track.durationMs) : "—")
                infoRow(PrismL10n.tr("来源", "Source"), value: track.isLocal ? PrismL10n.tr("本地曲库", "Local library") : (track.provider ?? PrismL10n.tr("在线", "Online")))
                if let size = track.fileSize, size > 0 {
                    infoRow(PrismL10n.tr("文件大小", "File size"), value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
            }
            .navigationTitle(PrismL10n.tr("曲目信息", "Track info"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(PrismL10n.tr("完成", "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - 9. Manage Local Sources Sheet

public struct ManageSourcesSheet: View {
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    @State private var showFolderPicker = false
    @State private var showFilesPicker = false
    @State private var pendingRemovalSource: CatalogSource?

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            List {
                if appState.sources.isEmpty {
                    Text(PrismL10n.tr("尚未添加任何本地文件夹或音乐文件。", "No local folders or files imported yet."))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.sources) { source in
                        HStack {
                            Image(systemName: source.isDirectory ? "folder.fill" : "music.note")
                                .foregroundStyle(.indigo)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.displayName)
                                    .font(.system(size: 15, weight: .medium))
                                Text(source.hasPermission ? PrismL10n.tr("已授权访问", "Permission granted") : PrismL10n.tr("需重新授权", "Permission needed"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                pendingRemovalSource = source
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(PrismL10n.tr("移除来源", "Remove source"))
                        }
                    }
                }

                Section {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label(PrismL10n.tr("添加文件夹", "Add folder"), systemImage: "folder.badge.plus")
                    }
                    Button {
                        showFilesPicker = true
                    } label: {
                        Label(PrismL10n.tr("导入音频文件", "Import audio files"), systemImage: "doc.badge.plus")
                    }
                }
            }
            .navigationTitle(PrismL10n.tr("管理音乐来源", "Manage music sources"))
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                PrismL10n.tr("移除音乐来源？", "Remove music source?"),
                isPresented: Binding(
                    get: { pendingRemovalSource != nil },
                    set: { if !$0 { pendingRemovalSource = nil } }
                ),
                presenting: pendingRemovalSource
            ) { source in
                Button(PrismL10n.tr("移除", "Remove"), role: .destructive) {
                    Task { await appState.removeSource(id: source.id) }
                    pendingRemovalSource = nil
                }
                Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {
                    pendingRemovalSource = nil
                }
            } message: { source in
                Text(PrismL10n.tr("将从曲库移除「\(source.displayName)」，不会删除设备上的原文件。", "Removes \"\(source.displayName)\" from your library without deleting files on your device."))
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(PrismL10n.tr("完成", "Done")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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
}

// MARK: - 10. Four-Cover Playlist Collage Sheet (1:1 Parity with PlaylistCollageDialog)

public struct PlaylistCollageSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let playlist: SavedPlaylist
    @State private var selectedEntryIds: [String]

    public init(playlist: SavedPlaylist) {
        self.playlist = playlist
        _selectedEntryIds = State(initialValue: playlist.collageEntryIds)
    }

    public var body: some View {
        let _ = appLanguage
        let resolved = appState.resolvedEntries(for: playlist)
        let candidates = resolved.filter { !($0.track.artworkUri?.isEmpty ?? true) }
        let selectedArts = selectedEntryIds.compactMap { id in
            candidates.first(where: { $0.entry.entryId == id })?.track.artworkUri
        }
        let isReady = selectedEntryIds.count == 4 && Set(selectedArts).count == 4

        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text(PrismL10n.tr("依次选择 4 张不同的专辑封面（已选 \(selectedEntryIds.count)/4）。", "Pick 4 distinct album covers in order (\(selectedEntryIds.count)/4)."))
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, 18)
                    .padding(.top, 8)

                List(candidates) { item in
                    let idx = selectedEntryIds.firstIndex(of: item.entry.entryId)
                    let duplicateArt = idx == nil && selectedEntryIds.contains { existingId in
                        candidates.first(where: { $0.entry.entryId == existingId })?.track.artworkUri == item.track.artworkUri
                    }
                    let enabled = idx != nil || (selectedEntryIds.count < 4 && !duplicateArt)

                    Button {
                        if let existingIdx = idx {
                            selectedEntryIds.remove(at: existingIdx)
                        } else if enabled {
                            selectedEntryIds.append(item.entry.entryId)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkImageView(
                                uri: item.track.artworkUri,
                                cornerRadius: 6,
                                variantSeed: item.track.title,
                                revision: appState.artworkRevision,
                                targetPixelSize: 120,
                                onlineAllowed: appState.settings.onlineMaterialsEnabled
                            )
                            .frame(width: 40, height: 40)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.track.title)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(colors.onSurface)
                                    .lineLimit(1)
                                Text(item.track.displayArtist)
                                    .font(.system(size: 12))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if let idx {
                                Text("\(idx + 1)")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(colors.onPrimary)
                                    .frame(width: 24, height: 24)
                                    .background(Circle().fill(colors.primary))
                            }
                        }
                    }
                    .disabled(!enabled)
                    .opacity(enabled ? 1 : 0.45)
                }

                if !playlist.collageEntryIds.isEmpty {
                    Button(PrismL10n.tr("恢复默认封面", "Use default cover")) {
                        appState.setPlaylistCollage(playlistId: playlist.id, entryIds: nil)
                        dismiss()
                    }
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
                }
            }
            .navigationTitle(PrismL10n.tr("四宫格封面", "Four-cover collage"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("取消", "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(PrismL10n.tr("保存", "Save")) {
                        appState.setPlaylistCollage(playlistId: playlist.id, entryIds: selectedEntryIds)
                        dismiss()
                    }
                    .disabled(!isReady)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 1B. FullPlay Playback Options Sheet (Spring-Animated Native Sheet)

public struct PlaybackOptionsSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    let track: CatalogTrack?
    let isRadioActive: Bool
    let isAppleMusicCompanion: Bool
    let onDeferredAction: (@escaping () -> Void) -> Void
    let onOpenEqualizer: () -> Void

    public init(
        track: CatalogTrack?,
        isRadioActive: Bool,
        isAppleMusicCompanion: Bool,
        onDeferredAction: @escaping (@escaping () -> Void) -> Void,
        onOpenEqualizer: @escaping () -> Void
    ) {
        self.track = track
        self.isRadioActive = isRadioActive
        self.isAppleMusicCompanion = isAppleMusicCompanion
        self.onDeferredAction = onDeferredAction
        self.onOpenEqualizer = onOpenEqualizer
    }

    private func openAfterDismiss(_ action: @escaping () -> Void) {
        onDeferredAction(action)
    }

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let track {
                        HStack(spacing: 12) {
                            ArtworkImageView(
                                uri: appState.resolvedOnlineCover(for: track),
                                cornerRadius: 12,
                                variantSeed: track.id,
                                revision: appState.artworkRevision,
                                targetPixelSize: 200,
                                onlineAllowed: appState.settings.onlineMaterialsEnabled
                            )
                            .frame(width: 52, height: 52)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(colors.onSurface)
                                    .lineLimit(1)
                                Text(track.displayArtist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .padding(.bottom, 10)

                        Divider().padding(.horizontal, 18)

                        let canToggleOnlineLibrary = !track.isLocal
                            && !isRadioActive
                            && !isAppleMusicCompanion
                            && !track.id.lowercased().hasPrefix("hits:")
                            && !(track.playbackUri?.lowercased().hasPrefix("applemusic://companion/") ?? false)

                        if canToggleOnlineLibrary {
                            let _ = appState.savedOnlineIdsVersion
                            let inLibrary = appState.isSavedInLibrary(track)
                            PrismOptionRow(
                                systemName: inLibrary ? "checkmark.circle.fill" : "plus.circle",
                                title: inLibrary
                                    ? PrismL10n.tr("从曲库移除", "Remove from library")
                                    : PrismL10n.tr("添加到曲库", "Add to library"),
                                isDestructive: inLibrary
                            ) {
                                appState.toggleSaveOnlineTrackToLibrary(track)
                                dismiss()
                            }
                        }

                        if !isAppleMusicCompanion {
                            let _ = appState.favoriteIdsVersion
                            let isFav = appState.isFavorite(track.id)
                            PrismOptionRow(
                                systemName: isFav ? "heart.fill" : "heart",
                                title: isFav
                                    ? PrismL10n.tr("取消收藏", "Remove favorite")
                                    : PrismL10n.tr("收藏到我最爱的", "Add to favorites")
                            ) {
                                appState.toggleFavorite(track)
                                dismiss()
                            }
                            PrismOptionRow(
                                systemName: "rectangle.stack.badge.plus",
                                title: PrismL10n.tr("添加到歌单", "Add to playlist")
                            ) {
                                openAfterDismiss {
                                    appState.activeSheet = .addToPlaylist(track: track)
                                }
                            }
                        }

                        if track.isLocal {
                            PrismOptionRow(
                                systemName: "photo",
                                title: PrismL10n.tr("更换封面", "Change cover")
                            ) {
                                openAfterDismiss {
                                    appState.activeSheet = .pickOnlineCover(track: track)
                                }
                            }
                            PrismOptionRow(
                                systemName: "pencil",
                                title: PrismL10n.tr("编辑艺人和专辑", "Edit artist and album")
                            ) {
                                openAfterDismiss {
                                    appState.activeSheet = .editTrackMetadata(track: track)
                                }
                            }
                        }

                        PrismOptionRow(
                            systemName: "text.quote",
                            title: PrismL10n.tr("调整歌词 · 重新查找", "Adjust lyrics · Search again")
                        ) {
                            openAfterDismiss {
                                appState.activeSheet = .lyricTools(track: track)
                            }
                        }

                        PrismOptionRow(
                            systemName: "quote.bubble",
                            title: PrismL10n.tr("手动挑选歌词", "Pick online lyrics")
                        ) {
                            openAfterDismiss {
                                appState.activeSheet = .pickLyrics(track: track)
                            }
                        }
                    }

                    PrismOptionRow(
                        systemName: "slider.vertical.3",
                        title: PrismL10n.tr("10段EQ", "10-Band EQ")
                    ) {
                        openAfterDismiss {
                            onOpenEqualizer()
                        }
                    }

                    if let track {
                        PrismOptionRow(
                            systemName: "info.circle",
                            title: PrismL10n.tr("曲目信息", "Track information")
                        ) {
                            openAfterDismiss {
                                appState.activeSheet = .trackInfo(track: track)
                            }
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .navigationTitle(PrismL10n.tr("播放选项", "Playback options"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("关闭", "Close")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Local Manual Image Storage Helper (Off-Main-Thread Atomic Write)

private func saveManualImageDataAsync(_ data: Data, prefix: String) async -> URL? {
    await Task.detached(priority: .userInitiated) {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("PrismFlowManualArt", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = prefix.replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
        let fileURL = dir.appendingPathComponent("\(safeName)_\(Int(Date().timeIntervalSince1970)).jpg")
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }.value
}
