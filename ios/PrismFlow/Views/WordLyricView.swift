import SwiftUI

// MARK: - Word-by-Word Karaoke Lyrics Page (1:1 Parity with PrismWordLyric.kt + PrismFullPlay LyricsPage)

public struct WordLyricView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prismAnimationsEnabled) private var animationsEnabled
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appState: PrismAppState
    @EnvironmentObject private var progressState: PlaybackProgressState

    public let isActivePage: Bool
    public let onOpenTools: () -> Void

    @State private var isDragging = false
    @State private var isBrowsing = false
    @State private var resumeAutoScrollAt: Date = .distantPast
    @State private var sharpenClearTask: Task<Void, Never>?

    // Cached sorted lyrics (rebuilt only when appState.lyrics changes, never every 200ms)
    @State private var cachedLines: [TimedLyric] = []

    // Extrapolated clock anchors bounded to playback engine position ticks
    @State private var anchorPositionMs: Int64 = 0
    @State private var anchorDate: Date = Date()
    @State private var lastTrackId: String?

    public init(isActivePage: Bool = true, onOpenTools: @escaping () -> Void) {
        self.isActivePage = isActivePage
        self.onOpenTools = onOpenTools
    }

    private var animate: Bool {
        animationsEnabled && !reduceMotion
    }

    private var hasWordTiming: Bool {
        cachedLines.hasWordTiming
    }

    private var isTimed: Bool {
        hasWordTiming || cachedLines.contains { $0.startMs > 0 }
    }

    private var isKaraokeClockRunning: Bool {
        isActivePage
            && scenePhase == .active
            && hasWordTiming
            && appState.playbackState.isPlaying
            && !appState.playbackState.isBuffering
    }

    private static func activeLineIndex(in lines: [TimedLyric], at playbackMs: Int64) -> Int {
        var low = 0
        var high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].startMs <= playbackMs {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low - 1
    }

    public var body: some View {
        let lines = cachedLines
        let fontSize = CGFloat(LyricSizeConstraints.clamp(appState.settings.lyricFontSizePt))
        let adjustedMs = progressState.positionMs - appState.settings.lyricOffsetMs
        let activeIndex = Self.activeLineIndex(in: lines, at: adjustedMs)

        GeometryReader { proxy in
            ZStack(alignment: .top) {
                if lines.isEmpty && !appState.plainLyrics.isEmpty {
                    plainLyricsView(fontSize: fontSize)
                } else if lines.isEmpty {
                    emptyLyricsView
                } else {
                    // Outer ScrollView NEVER runs a 60Hz TimelineView — only the single active
                    // word-timed row sweeps at 60Hz inside WordKaraokeLineView!
                    ScrollViewReader { scrollProxy in
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 18) {
                                Color.clear.frame(height: proxy.size.height * 0.26)

                                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                    let emphasize = !isTimed || index == activeIndex || (activeIndex < 0 && index == 0)
                                    let distance = activeIndex >= 0 ? abs(index - activeIndex) : index
                                    let blurRadius: CGFloat = {
                                        if emphasize || isBrowsing || isDragging || reduceMotion { return 0 }
                                        return distance <= 1 ? 2.1 : 3.0
                                    }()
                                    let minAlpha = (isBrowsing && !emphasize) ? 0.68 : PrismFullPlayContrast.lyricMinAlpha
                                    let lineAlpha = emphasize ? PrismFullPlayContrast.lyricActiveAlpha : minAlpha

                                    lyricLineRow(
                                        line: line,
                                        emphasize: emphasize,
                                        alpha: lineAlpha,
                                        blurRadius: blurRadius,
                                        fontSize: fontSize
                                    )
                                    .id(index)
                                }

                                if let credit = appState.lyricCredit {
                                    lyricCreditFooter(credit)
                                }

                                Color.clear.frame(height: proxy.size.height * 0.52)
                            }
                            .padding(.horizontal, 24)
                        }
                        .modifier(
                            LyricScrollPhaseObserver(
                                onDragBegan: {
                                    isDragging = true
                                    isBrowsing = true
                                    sharpenClearTask?.cancel()
                                },
                                onDragEnded: {
                                    isDragging = false
                                    resumeAutoScrollAt = Date().addingTimeInterval(6.5)
                                    sharpenClearTask?.cancel()
                                    sharpenClearTask = Task {
                                        try? await Task.sleep(nanoseconds: 2_200_000_000)
                                        guard !Task.isCancelled else { return }
                                        await MainActor.run {
                                            withAnimation(animate ? .easeOut(duration: 0.28) : nil) {
                                                isBrowsing = false
                                            }
                                        }
                                    }
                                }
                            )
                        )
                        .onChange(of: activeIndex) { _, newIndex in
                            guard isActivePage, isTimed, newIndex >= 0, !isDragging, Date() >= resumeAutoScrollAt else { return }
                            if animate {
                                withAnimation(.easeInOut(duration: 0.36)) {
                                    scrollProxy.scrollTo(newIndex, anchor: UnitPoint(x: 0.5, y: 0.34))
                                }
                            } else {
                                scrollProxy.scrollTo(newIndex, anchor: UnitPoint(x: 0.5, y: 0.34))
                            }
                        }
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.075),
                                    .init(color: .black, location: 0.88),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }

                    if appState.onlineLyricsLoading && appState.lyricAvailability == .searching && !hasWordTiming {
                        Text(PrismL10n.tr("正在匹配逐字歌词…", "Looking for word timing…"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                            .padding(.top, 8)
                    }
                }
            }
        }
        .onAppear {
            cachedLines = appState.lyrics.sorted { $0.startMs < $1.startMs }
            syncClockAnchor()
        }
        .onChange(of: appState.lyrics) { _, newLyrics in
            cachedLines = newLyrics.sorted { $0.startMs < $1.startMs }
        }
        .onChange(of: progressState.positionMs) { _, _ in
            syncClockAnchor()
        }
        .onChange(of: appState.playbackState.currentTrack?.id) { _, newId in
            if newId != lastTrackId {
                lastTrackId = newId
                isBrowsing = false
                isDragging = false
                resumeAutoScrollAt = .distantPast
                syncClockAnchor()
            }
        }
    }

    private func syncClockAnchor() {
        anchorPositionMs = progressState.positionMs
        anchorDate = Date()
    }

    private func lyricLineRow(
        line: TimedLyric,
        emphasize: Bool,
        alpha: Double,
        blurRadius: CGFloat,
        fontSize: CGFloat
    ) -> some View {
        let inactiveInk = Color(prismHex: 0xBFC5D0)
        let lineColor = (emphasize ? Color.white : inactiveInk).opacity(alpha)
        let translationSize = max(13, fontSize * 0.5)

        return VStack(alignment: .leading, spacing: 5) {
            if emphasize && line.hasWordTiming {
                WordKaraokeLineView(
                    line: line,
                    anchorPositionMs: anchorPositionMs,
                    anchorDate: anchorDate,
                    lyricOffsetMs: appState.settings.lyricOffsetMs,
                    isClockRunning: isKaraokeClockRunning,
                    fontSize: fontSize
                )
            } else {
                Text(line.text)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(lineColor)
                    .lineSpacing(6)
                    .shadow(color: Color.black.opacity(emphasize ? 0.50 : 0.34), radius: emphasize ? 4 : 2.5, x: 0, y: 1.5)
            }

            if let translation = line.translation, !translation.isEmpty {
                Text(translation)
                    .font(.system(size: translationSize, weight: .medium))
                    .foregroundStyle(lineColor.opacity(PrismFullPlayContrast.translationAlphaFactor))
                    .lineSpacing(4)
                    .shadow(color: Color.black.opacity(0.34), radius: 2.5, x: 0, y: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .scaleEffect(emphasize ? 1.0 : 0.965, anchor: .leading)
        .blur(radius: blurRadius)
        .animation(animate ? .easeInOut(duration: 0.26) : nil, value: emphasize)
        .animation(animate ? .easeInOut(duration: 0.28) : nil, value: blurRadius)
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onTapGesture {
            if isTimed && !appState.radioState.active {
                let target = max(0, line.startMs + appState.settings.lyricOffsetMs)
                appState.seek(to: target)
                isBrowsing = false
                resumeAutoScrollAt = .distantPast
            } else if !isTimed {
                onOpenTools()
            }
        }
        .onLongPressGesture(perform: onOpenTools)
    }

    private func plainLyricsView(fontSize: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                Text(PrismL10n.tr("纯文本歌词", "Plain-text lyrics"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.80))
                    .shadow(color: Color.black.opacity(0.34), radius: 2, x: 0, y: 1)
                    .padding(.bottom, 4)

                ForEach(Array(appState.plainLyrics.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineSpacing(6)
                        .shadow(color: Color.black.opacity(0.42), radius: 3, x: 0, y: 1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onTapGesture(perform: onOpenTools)
                }

                if let credit = appState.lyricCredit {
                    lyricCreditFooter(credit)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 84)
        }
    }

    private var emptyLyricsView: some View {
        let (title, detail, buttonTitle, action): (String, String, String?, (() -> Void)?) = {
            if appState.playbackState.currentTrack == nil {
                return (
                    PrismL10n.tr("请先选择一首歌", "Choose a song first"),
                    PrismL10n.tr("播放后会显示这首歌的歌词。", "Lyrics appear here for the current song."),
                    nil,
                    nil
                )
            }
            switch appState.lyricAvailability {
            case .idle, .checkingLocal:
                return (
                    PrismL10n.tr("正在读取歌词…", "Reading lyrics…"),
                    PrismL10n.tr("先检查内嵌歌词和本地 LRC。", "Checking embedded lyrics and local LRC first."),
                    nil,
                    nil
                )
            case .searching:
                return (
                    PrismL10n.tr("正在查找歌词…", "Searching for lyrics…"),
                    PrismL10n.tr("正在自动匹配逐字与同步歌词。", "Matching word-timed and synced lyrics automatically."),
                    nil,
                    nil
                )
            case .offline:
                return (
                    PrismL10n.tr("离线，暂时无法查找", "Offline, unable to look up"),
                    PrismL10n.tr("联网后会继续查找，也可以先导入本地歌词。", "Lookup resumes online; you can also import a local file."),
                    PrismL10n.tr("歌词工具", "Lyric tools"),
                    onOpenTools
                )
            case .retryable:
                return (
                    PrismL10n.tr("歌词暂时没查完", "Lyrics lookup is incomplete"),
                    PrismL10n.tr("弱网下请求未完成，点击立即重试。", "Network request did not finish. Tap to retry."),
                    PrismL10n.tr("重试", "Retry"),
                    { appState.loadLyricsForCurrentTrack(forceOnline: true) }
                )
            case .permissionDenied:
                return (
                    PrismL10n.tr("来源拒绝了查询", "Provider denied the request"),
                    PrismL10n.tr("可切换歌词来源或导入本地歌词。", "Try another lyric source or import a local file."),
                    PrismL10n.tr("选择歌词", "Choose lyrics"),
                    onOpenTools
                )
            case .rateLimited:
                return (
                    PrismL10n.tr("来源暂时限流", "Provider rate limited"),
                    PrismL10n.tr("请稍后手动重试或选择本地歌词。", "Please retry manually in a moment or pick local lyrics."),
                    PrismL10n.tr("稍后重试", "Try later"),
                    { appState.loadLyricsForCurrentTrack(forceOnline: true) }
                )
            case .parseFailure:
                return (
                    PrismL10n.tr("来源响应无法解析", "Provider response could not be parsed"),
                    PrismL10n.tr("响应格式异常，请重试或选择其他候选。", "Invalid response format. Retry or pick another candidate."),
                    PrismL10n.tr("重试", "Retry"),
                    { appState.loadLyricsForCurrentTrack(forceOnline: true) }
                )
            case .ambiguous:
                return (
                    PrismL10n.tr("还没配准这首歌", "Recording not matched yet"),
                    PrismL10n.tr("可手动挑选歌词候选或补全歌名与艺人。", "Pick a lyric candidate or update title/artist tags."),
                    PrismL10n.tr("手动挑选歌词", "Pick lyrics"),
                    onOpenTools
                )
            case .notFound:
                return (
                    PrismL10n.tr("可用来源未找到歌词", "No match in available sources"),
                    PrismL10n.tr("可以手动搜索歌词或导入本地歌词文件。", "Search manually or import a local lyrics file."),
                    PrismL10n.tr("歌词工具", "Lyric tools"),
                    onOpenTools
                )
            }
        }()

        return VStack {
            Spacer()
            PrismEmptyStateView(
                title: title,
                detail: detail,
                systemName: "quote.bubble",
                buttonTitle: buttonTitle,
                foregroundOverride: .white,
                action: action
            )
            .shadow(color: Color.black.opacity(0.36), radius: 3, x: 0, y: 1.5)
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpenTools)
    }

    private func lyricCreditFooter(_ credit: OnlineLyricCredit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let url = URL(string: credit.sourceUrl) {
                Link(PrismL10n.tr("歌词来自 ", "Lyrics from ") + credit.sourceName, destination: url)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.86))
                    .shadow(color: Color.black.opacity(0.34), radius: 2, x: 0, y: 1)
            }
            if !credit.contributor.isEmpty, let url = URL(string: credit.contributorUrl) {
                Link(PrismL10n.tr("提交者：", "Submitted by: ") + credit.contributor, destination: url)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.78))
                    .shadow(color: Color.black.opacity(0.32), radius: 2, x: 0, y: 1)
            }
        }
        .padding(.top, 14)
    }
}

// MARK: - Non-Interfering Scroll Phase Observer (Never Traps Horizontal TabView(.page) Swipes!)

private struct LyricScrollPhaseObserver: ViewModifier {
    let onDragBegan: () -> Void
    let onDragEnded: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { oldPhase, newPhase in
                if newPhase == .interacting || newPhase == .tracking {
                    onDragBegan()
                } else if (oldPhase == .interacting || oldPhase == .decelerating || oldPhase == .tracking) && newPhase == .idle {
                    onDragEnded()
                }
            }
        } else {
            content
        }
    }
}

// MARK: - Isolated 60Hz Word-by-Word Karaoke Sweep Text Renderer (Only Active Line Ticks!)

private struct WordKaraokeLineView: View {
    let line: TimedLyric
    let anchorPositionMs: Int64
    let anchorDate: Date
    let lyricOffsetMs: Int64
    let isClockRunning: Bool
    let fontSize: CGFloat

    private func clockMs(at date: Date) -> Int64 {
        guard isClockRunning else {
            return anchorPositionMs - lyricOffsetMs
        }
        let elapsed = Int64(min(max(date.timeIntervalSince(anchorDate) * 1000.0, 0), 500))
        return anchorPositionMs + elapsed - lyricOffsetMs
    }

    private func attributedLine(at clockMs: Int64) -> AttributedString {
        var result = AttributedString()
        let dimColor = Color(prismHex: 0xC4CAD4).opacity(0.44)

        for word in line.words {
            let duration = max(word.endMs - word.startMs, 1)
            let progress: Double
            if clockMs >= word.endMs {
                progress = 1.0
            } else if clockMs <= word.startMs {
                progress = 0.0
            } else {
                progress = min(max(Double(clockMs - word.startMs) / Double(duration), 0.0), 1.0)
            }

            if progress <= 0.0 {
                var seg = AttributedString(word.text)
                seg.foregroundColor = dimColor
                result.append(seg)
            } else if progress >= 1.0 {
                var seg = AttributedString(word.text)
                seg.foregroundColor = .white
                result.append(seg)
            } else {
                let chars = Array(word.text)
                let exact = progress * Double(chars.count)
                let fullCount = Int(floor(exact))
                let partialFraction = exact - Double(fullCount)

                if fullCount > 0 {
                    var sung = AttributedString(String(chars[0..<fullCount]))
                    sung.foregroundColor = .white
                    result.append(sung)
                }
                if fullCount < chars.count {
                    var activeChar = AttributedString(String(chars[fullCount]))
                    let blendedAlpha = 0.44 + 0.56 * partialFraction
                    activeChar.foregroundColor = Color.white.opacity(blendedAlpha)
                    result.append(activeChar)
                }
                if fullCount + 1 < chars.count {
                    var upcoming = AttributedString(String(chars[(fullCount + 1)..<chars.count]))
                    upcoming.foregroundColor = dimColor
                    result.append(upcoming)
                }
            }
        }
        return result
    }

    var body: some View {
        if isClockRunning {
            // Native ProMotion 120Hz cadence (zero 60Hz clamp!).
            TimelineView(.animation(paused: false)) { timeline in
                Text(attributedLine(at: clockMs(at: timeline.date)))
                    .font(.system(size: fontSize, weight: .bold))
                    .lineSpacing(6)
                    .shadow(color: Color.black.opacity(0.50), radius: 4, x: 0, y: 1.5)
            }
        } else {
            Text(attributedLine(at: anchorPositionMs - lyricOffsetMs))
                .font(.system(size: fontSize, weight: .bold))
                .lineSpacing(6)
                .shadow(color: Color.black.opacity(0.50), radius: 4, x: 0, y: 1.5)
        }
    }
}
