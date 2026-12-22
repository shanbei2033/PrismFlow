import SwiftUI

// MARK: - Home HITS Radio Shortcut Card (1:1 Parity with HomeRadioCard)

public struct HomeRadioCardView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(PrismUIState.self) private var uiState
    @Environment(\.prismApp) private var appActions

    public let onOpen: () -> Void

    public init(onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
    }

    public var body: some View {
        let _ = appLanguage
        let radio = uiState.radioState
        let channelTitle: String = {
            if !radio.channelName.isEmpty { return radio.channelName }
            return PrismL10n.tr("精选综合 FM", "精選綜合 FM", "Curated FM")
        }()
        let description: String = {
            if radio.showSchedule, let t = radio.title, !t.isEmpty {
                if let sub = radio.subtitle, !sub.isEmpty {
                    let artistPart = sub.components(separatedBy: " · ").first ?? sub
                    return "\(t) · \(artistPart)"
                }
                return t
            }
            switch radio.phase {
            case .offline: return PrismL10n.tr("网络未连接", "You're offline")
            case .loading: return PrismL10n.tr("正在读取节目表", "Loading the schedule")
            case .error: return PrismL10n.tr("未能加载节目表", "Couldn't load the schedule")
            case .offAir: return PrismL10n.tr("当前时段未开播", "Off air for now")
            default: return PrismL10n.tr("4 个精选 FM 频道 · 24 小时连播", "4 curated FM channels · 24/7 live")
            }
        }()

        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    if radio.showSchedule, let art = radio.artworkUri, !art.isEmpty {
                        ArtworkImageView(
                            uri: art,
                            cornerRadius: 11,
                            variantSeed: "hits-radio-\(radio.channelId)",
                            targetPixelSize: 160,
                            onlineAllowed: uiState.settings.onlineMaterialsEnabled
                        )
                        .frame(width: 48, height: 48)
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.primaryContainer)
                                .frame(width: 48, height: 48)
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(colors.onPrimaryContainer)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(channelTitle)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                                .lineLimit(1)
                            if let daypart = radio.daypartLabel, !daypart.isEmpty {
                                Text(daypart)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(colors.onPrimaryContainer)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(colors.primaryContainer))
                            }
                        }
                        Text(description)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if radio.active {
                PrismGlassIconButton(
                    systemName: "xmark",
                    accessibilityLabel: PrismL10n.tr("退出电台", "Leave station"),
                    action: { appActions?.stopRadio() }
                )
            } else if radio.canStart {
                PrismGlassIconButton(
                    systemName: "play.fill",
                    accessibilityLabel: PrismL10n.tr("收听直播", "Listen live"),
                    tint: colors.primary,
                    action: { appActions?.startRadio() }
                )
            } else {
                PrismGlassIconButton(
                    systemName: "chevron.right",
                    accessibilityLabel: PrismL10n.tr("打开电台", "Open radio"),
                    tint: colors.onSurfaceVariant,
                    action: onOpen
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 68)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(colors.surfaceVariant)
        )
    }
}

// MARK: - HITS Live Radio View (1:1 Parity with PrismRadioPage)

public struct RadioView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?

    public init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    public var body: some View {
        let _ = appLanguage
        let radio = appState.radioState
        let channels = appState.radioChannels
        let activeChannel = appState.activeRadioChannel
        let resolvedChannelName = activeChannel.localizedName(for: appLanguage)
        let activeTagline = activeChannel.localizedTagline(for: appLanguage)

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PrismPageHeader(
                    title: resolvedChannelName,
                    subtitle: PrismL10n.tr("电台", "Radio"),
                    onBack: onBack
                ) {
                    PrismGlassIconButton(
                        systemName: "arrow.clockwise",
                        accessibilityLabel: PrismL10n.tr("刷新节目表", "Refresh schedule"),
                        isEnabled: radio.phase != .loading
                    ) {
                        Task { await appState.refreshRadioSchedule(forceRefresh: true) }
                    }
                }

                // 4-Channel FM Selector Bar
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(channels) { channel in
                            let selected = channel.id == activeChannel.id
                            Button {
                                appState.selectRadioChannel(channel.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: selected ? "dot.radiowaves.left.and.right" : "radio")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(channel.localizedName(for: appLanguage))
                                        .font(.system(size: 13.5, weight: selected ? .bold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(selected ? colors.onPrimary : colors.onSurface)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 38)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(selected ? colors.primary : colors.surfaceVariant)
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            selected ? Color.clear : colors.outlineVariant.opacity(0.5),
                                            lineWidth: 0.75
                                        )
                                )
                            }
                            .buttonStyle(PrismPressScaleButtonStyle())
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                }

                // Active Channel Tagline & Current Beijing Daypart Vibe
                HStack(spacing: 8) {
                    Text(activeTagline)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if let daypart = radio.daypartLabel, !daypart.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "clock")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(daypart)
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(colors.onPrimaryContainer)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(colors.primaryContainer))
                    }
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Hero Station Artwork
                StationHeroArtwork(
                    artworkUri: radio.showSchedule ? radio.artworkUri : nil,
                    programTitle: radio.showSchedule ? (radio.title ?? "") : "",
                    channelLabel: resolvedChannelName,
                    onlineAllowed: appState.settings.onlineMaterialsEnabled
                )
                .frame(height: 212)
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Program Info & Status Pill
                VStack(alignment: .leading, spacing: 8) {
                    RadioStatusPillView(phase: radio.phase)

                    Text(programHeadline(for: radio))
                        .font(.system(size: 25, weight: .bold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(2)

                    Text(programDetail(for: radio))
                        .font(.system(size: 14))
                        .foregroundStyle(colors.onSurfaceVariant)

                    RadioLiveProgressBarView(isActiveOrShowing: radio.showSchedule)
                }
                .padding(.horizontal, 22)

                // Station Action Controls
                VStack(spacing: 8) {
                    if radio.active || radio.canStart {
                        Button {
                            if radio.active { appState.stopRadio() } else { appState.startRadio() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: radio.active ? "xmark" : "play.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                Text(radio.active ? PrismL10n.tr("退出电台", "Leave station") : PrismL10n.tr("收听直播", "Listen live"))
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .foregroundStyle(radio.active ? colors.onPrimaryContainer : colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 50)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(radio.active ? colors.primaryContainer : colors.primary)
                            )
                        }
                        .buttonStyle(PrismPressScaleButtonStyle())

                        if radio.canRetry {
                            Button(PrismL10n.tr("重试", "Retry")) {
                                if radio.phase == .playbackFailed && radio.active {
                                    appState.retryRadio()
                                } else {
                                    Task { await appState.refreshRadioSchedule(forceRefresh: true) }
                                }
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                    } else if radio.canRetry || radio.phase == .idle {
                        Button {
                            Task { await appState.refreshRadioSchedule(forceRefresh: true) }
                        } label: {
                            Text(radio.canRetry ? PrismL10n.tr("重试", "Retry") : PrismL10n.tr("刷新节目表", "Refresh schedule"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onPrimaryContainer)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(colors.primaryContainer)
                                )
                        }
                        .buttonStyle(PrismPressScaleButtonStyle())
                    } else if radio.phase == .loading {
                        ProgressView()
                            .tint(colors.primary)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                }
                .padding(.horizontal, 22)

                // Next Up Card
                if radio.showSchedule, let next = radio.nextTitle, !next.isEmpty {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(colors.primaryContainer)
                                .frame(width: 40, height: 40)
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(colors.primary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(PrismL10n.tr("接下来", "Next up"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Text(next)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onSurface)
                                .lineLimit(2)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                }

                // Upcoming Schedule List
                if let schedule = radio.schedule, !schedule.programs.isEmpty {
                    let now = Date()
                    let upcoming = schedule.programs.filter { $0.window.end > now }.prefix(12)
                    if !upcoming.isEmpty {
                        PrismSectionHeader(title: PrismL10n.tr("节目表", "Schedule"))
                        VStack(spacing: 6) {
                            ForEach(Array(upcoming)) { program in
                                let isLiveNow = program.window.contains(now)
                                HStack(spacing: 12) {
                                    Text(formatTimeWindow(program.window.start))
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(isLiveNow ? colors.primary : colors.onSurfaceVariant)
                                        .frame(width: 46, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(program.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(isLiveNow ? colors.primary : colors.onSurface)
                                            .lineLimit(1)
                                        Text(program.artist)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if isLiveNow {
                                        Text(PrismL10n.tr("直播中", "LIVE"))
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(colors.primary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Capsule().fill(colors.primary.opacity(0.16)))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(isLiveNow ? colors.primary.opacity(0.10) : colors.surfaceVariant.opacity(0.6))
                                )
                            }
                        }
                        .padding(.horizontal, PrismMetrics.horizontalPadding)
                    }
                }
            }
            .padding(.bottom, PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .onAppear {
            appState.setRadioViewVisible(true)
        }
        .onDisappear {
            appState.setRadioViewVisible(false)
        }
        .task {
            await appState.refreshRadioSchedule(forceRefresh: false)
        }
    }

    private func programHeadline(for radio: RadioState) -> String {
        if radio.showSchedule, let t = radio.title, !t.isEmpty { return t }
        switch radio.phase {
        case .offAir: return PrismL10n.tr("电台暂时停播", "The station is off air")
        case .standby: return PrismL10n.tr("等待下个节目", "Waiting for the next program")
        case .expired: return PrismL10n.tr("节目表已过期", "The schedule has expired")
        case .offline: return PrismL10n.tr("网络未连接", "You're offline")
        case .error: return PrismL10n.tr("未能加载节目表", "Couldn't load the schedule")
        case .playbackFailed: return PrismL10n.tr("暂时无法播放", "Couldn't play this broadcast")
        case .unavailable: return PrismL10n.tr("暂时没有可用音源", "No audio source is available")
        case .loading: return PrismL10n.tr("正在加载节目表", "Loading the schedule")
        default: return PrismL10n.tr("HITS 直播电台", "HITS Live Radio")
        }
    }

    private func programDetail(for radio: RadioState) -> String {
        switch radio.phase {
        case .live:
            if radio.buffering { return PrismL10n.tr("正在连接音源…", "Connecting to audio…") }
            return radio.subtitle?.isEmpty == false
                ? (radio.subtitle ?? "")
                : PrismL10n.tr("按节目表实时收听。", "Listen live on the station schedule.")
        case .unavailable: return PrismL10n.tr("该节目已排播，暂没有可播放的音源。", "This program is scheduled, but has no playable source.")
        case .offAir: return PrismL10n.tr("当前时段未开播。", "There's no broadcast in this time slot.")
        case .standby: return PrismL10n.tr("开播后可加入直播。", "Join the station when the next program begins.")
        case .expired: return PrismL10n.tr("刷新节目表后再试。", "Refresh the schedule and try again.")
        case .offline: return PrismL10n.tr("连接网络后可刷新节目表。", "Connect to the internet and refresh the schedule.")
        case .error: return PrismL10n.tr("弱网或服务繁忙，稍后可重试获取节目表。", "Weak network or busy service. Try again shortly.")
        case .playbackFailed:
            if let errorMessage = radio.errorMessage, !errorMessage.isEmpty {
                return errorMessage
            }
            return PrismRadioSkipPolicy.trackUnavailableErrorMessage
        case .loading: return PrismL10n.tr("正在确认当前节目与音源。", "Checking the current program and audio source.")
        case .idle: return PrismL10n.tr("节目更新后即可查看当前播出内容。", "Current programming appears once the schedule loads.")
        }
    }

    private static let timeWindowFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: PrismRadioCatalogEngine.beijingTimeZoneOffsetSeconds)
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func formatTimeWindow(_ date: Date) -> String {
        Self.timeWindowFormatter.string(from: date)
    }
}

private struct RadioLiveProgressBarView: View {
    @Environment(\.prismColors) private var colors
    @EnvironmentObject private var radioProgress: RadioProgressState

    let isActiveOrShowing: Bool

    var body: some View {
        if isActiveOrShowing, let progress = radioProgress.progress {
            VStack(spacing: 4) {
                ProgressView(value: progress)
                    .tint(colors.primary)
                HStack {
                    Text(prismFormatDuration(min(radioProgress.elapsedMs, radioProgress.durationMs)))
                    Spacer()
                    Text(prismFormatDuration(radioProgress.durationMs))
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(colors.onSurfaceVariant)
            }
            .padding(.top, 4)
        }
    }
}

private struct RadioStatusPillView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    let phase: RadioPhase

    private var spec: (String, Color) {
        switch phase {
        case .live: return (PrismL10n.tr("直播时段", "ON AIR"), colors.primary)
        case .offAir: return (PrismL10n.tr("停播", "OFF AIR"), colors.onSurfaceVariant)
        case .expired: return (PrismL10n.tr("节目表过期", "OUTDATED SCHEDULE"), colors.error)
        case .playbackFailed: return (PrismL10n.tr("播放失败", "PLAYBACK ERROR"), colors.error)
        case .error: return (PrismL10n.tr("节目表不可用", "SCHEDULE UNAVAILABLE"), colors.error)
        case .unavailable: return (PrismL10n.tr("音源不可用", "SOURCE UNAVAILABLE"), colors.onSurfaceVariant)
        case .loading: return (PrismL10n.tr("加载中", "LOADING"), colors.onSurfaceVariant)
        case .standby: return (PrismL10n.tr("待播", "STANDBY"), colors.onSurfaceVariant)
        case .offline: return (PrismL10n.tr("离线", "OFFLINE"), colors.onSurfaceVariant)
        case .idle: return (PrismL10n.tr("HITS 电台", "HITS RADIO"), colors.onSurfaceVariant)
        }
    }

    var body: some View {
        let _ = appLanguage
        let (label, tint) = spec
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.14)))
    }
}

private struct StationHeroArtwork: View {
    let artworkUri: String?
    let programTitle: String
    let channelLabel: String
    let onlineAllowed: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            if let uri = artworkUri, !uri.isEmpty {
                ArtworkImageView(
                    uri: uri,
                    cornerRadius: 20,
                    variantSeed: "hits-hero",
                    targetPixelSize: 640,
                    onlineAllowed: onlineAllowed
                )
            } else {
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size)
                    context.fill(
                        Path(rect),
                        with: .linearGradient(
                            Gradient(colors: [
                                Color(prismHex: 0x272952),
                                Color(prismHex: 0x141B37),
                                Color(prismHex: 0x11131F),
                            ]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: size.width, y: size.height)
                        )
                    )
                    let origin = CGPoint(x: size.width * 0.78, y: size.height * 0.32)
                    let radius = min(size.width, size.height) * 0.68
                    context.fill(
                        Path(ellipseIn: CGRect(x: origin.x - radius, y: origin.y - radius, width: radius * 2, height: radius * 2)),
                        with: .radialGradient(
                            Gradient(colors: [Color(prismHex: 0x5259C8, alpha: 0.50), .clear]),
                            center: origin,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                    for i in 1...9 {
                        let r = radius * (0.18 + Double(i) * 0.105)
                        let ring = Path(ellipseIn: CGRect(x: origin.x - r, y: origin.y - r, width: r * 2, height: r * 2))
                        context.stroke(ring, with: .color(Color(prismHex: 0xB4B1FF, alpha: max(0.05, 0.37 - Double(i) * 0.028))), lineWidth: 1)
                    }
                    let dotR = min(size.width, size.height) * 0.03
                    context.fill(
                        Path(ellipseIn: CGRect(x: origin.x - dotR, y: origin.y - dotR, width: dotR * 2, height: dotR * 2)),
                        with: .color(Color(prismHex: 0xC8C8FF, alpha: 0.85))
                    )
                }
            }

            LinearGradient(
                colors: [.clear, Color(prismHex: 0x0A0D1D, alpha: 0.12), Color(prismHex: 0x060812, alpha: 0.88)],
                startPoint: .top,
                endPoint: .bottom
            )

            Text(!programTitle.isEmpty && artworkUri != nil ? programTitle : (channelLabel.isEmpty ? "Prism FM" : channelLabel))
                .font(.system(size: !programTitle.isEmpty && artworkUri != nil ? 24 : 30, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
        }
        .clipShape(shape)
    }
}
