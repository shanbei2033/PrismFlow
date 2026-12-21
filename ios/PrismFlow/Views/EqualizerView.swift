import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 10-Band Liquid Glass Equalizer View (100% Windows PrismWave Equalizer.cs Parity)

public struct EqualizerView: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    public let onBack: (() -> Void)?
    public let isSheet: Bool

    @State private var showSavePresetAlert = false
    @State private var newPresetName = ""
    @State private var showImportSheet = false
    @State private var importCodeText = ""
    @State private var importError: String?
    @State private var presetToDelete: EqualizerPreset?

    public init(onBack: (() -> Void)? = nil, isSheet: Bool = false) {
        self.onBack = onBack
        self.isSheet = isSheet
    }

    private var eq: EqualizerState {
        appState.equalizerState
    }

    private var headroomText: String {
        let db = Int(eq.headroomDb.rounded())
        if !eq.enabled {
            return PrismL10n.tr("直通模式 · 未启用", "Bypassed · Off")
        } else if db < 0 {
            return PrismL10n.tr("\(db) dB 防削波保护", "\(db) dB headroom guard")
        } else {
            return PrismL10n.tr("0 dB · 无削波风险", "0 dB · Zero clipping risk")
        }
    }

    public var body: some View {
        let _ = appLanguage
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerView

                if appState.playbackState.playbackBackend == .appleMusic {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.primary)
                            .padding(.top, 1)
                        Text(
                            PrismL10n.tr(
                                "当前由系统 Apple Music 播放（DRM 保护），10段EQ 仅作用于本地及非 DRM 在线曲目。",
                                "Playing via system Apple Music (DRM-protected). 10-Band EQ applies to local and non-DRM online tracks."
                            )
                        )
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(colors.primaryContainer.opacity(0.42))
                    )
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                }

                // Master Enable + Headroom Protection Card
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(PrismL10n.tr("启用均衡器", "Enable Equalizer"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(colors.onSurface)
                        HStack(spacing: 6) {
                            Circle()
                                .fill(eq.enabled ? colors.primary : colors.onSurfaceVariant.opacity(0.45))
                                .frame(width: 7, height: 7)
                            Text(headroomText)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { eq.enabled },
                        set: { appState.setEqualizerEnabled($0) }
                    ))
                    .labelsHidden()
                    .tint(colors.primary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(colors.surfaceVariant.opacity(0.78))
                )
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Interactive 10-Band Smooth Cubic Bezier Frequency Response Curve
                EqualizerCurveCanvas(
                    gains: eq.gains,
                    enabled: eq.enabled,
                    accent: colors.primary,
                    surface: colors.surfaceVariant,
                    onSurface: colors.onSurface,
                    outline: colors.outlineVariant
                )
                .frame(height: 148)
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Presets Strip (6 Built-in + Custom Presets)
                PrismSectionHeader(
                    title: PrismL10n.tr("音效预设", "Presets"),
                    actionTitle: PrismL10n.tr("重置平直", "Flat")
                ) {
                    appState.resetEqualizerToFlat()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(EqualizerPreset.builtIns) { preset in
                            presetChip(preset: preset, isCustom: false)
                        }
                        ForEach(eq.savedPresets) { preset in
                            presetChip(preset: preset, isCustom: true)
                        }
                    }
                    .padding(.horizontal, PrismMetrics.horizontalPadding)
                }

                // 10-Band Vertical Sliders (-12 .. +12 dB)
                PrismSectionHeader(title: PrismL10n.tr("10 段频响微调（双击滑块归零）", "10-Band Sliders (Double-tap to zero)"))

                VStack(spacing: 0) {
                    HStack(spacing: 2) {
                        ForEach(0..<EqualizerPreset.bandCount, id: \.self) { index in
                            EqualizerBandSlider(
                                label: EqualizerPreset.frequencyLabels[index],
                                gain: eq.gains[index],
                                enabled: eq.enabled,
                                accent: colors.primary,
                                onSurface: colors.onSurface,
                                onSurfaceVariant: colors.onSurfaceVariant,
                                trackBackground: colors.outlineVariant.opacity(0.35)
                            ) { nextGain in
                                appState.setEqualizerBand(index: index, gain: nextGain)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 14)
                }
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(colors.surfaceVariant.opacity(0.72))
                )
                .padding(.horizontal, PrismMetrics.horizontalPadding)

                // Preset Management & Desktop PW-EQ1 Share Code Tools
                PrismSectionHeader(title: PrismL10n.tr("自定义与分享（兼容桌面端 PW-EQ1）", "Custom & Desktop PW-EQ1 Share"))

                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        actionTileButton(
                            title: PrismL10n.tr("保存为预设", "Save Preset"),
                            systemName: "square.and.arrow.down",
                            prominent: true
                        ) {
                            newPresetName = ""
                            showSavePresetAlert = true
                        }

                        actionTileButton(
                            title: PrismL10n.tr("复制分享码", "Copy Code"),
                            systemName: "doc.on.doc",
                            prominent: false
                        ) {
                            let code = appState.currentEqualizerShareCode(
                                named: eq.activePresetName ?? PrismL10n.tr("自定义预设", "Custom EQ")
                            )
                            #if canImport(UIKit)
                            UIPasteboard.general.string = code
                            #endif
                            appState.showNotice(PrismL10n.tr("已复制 PW-EQ1 均衡器分享码", "Copied PW-EQ1 equalizer share code"))
                        }
                    }

                    actionTileButton(
                        title: PrismL10n.tr("导入 PW-EQ1 分享码", "Import PW-EQ1 Share Code"),
                        systemName: "square.and.arrow.down.on.square",
                        prominent: false
                    ) {
                        importError = nil
                        #if canImport(UIKit)
                        if let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                           clip.hasPrefix(EqualizerPreset.sharePrefix) {
                            importCodeText = clip
                        } else {
                            importCodeText = ""
                        }
                        #else
                        importCodeText = ""
                        #endif
                        showImportSheet = true
                    }
                }
                .padding(.horizontal, PrismMetrics.horizontalPadding)
            }
            .padding(.bottom, isSheet ? 32 : PrismMetrics.bottomChromeClearance)
        }
        .background(colors.background)
        .alert(PrismL10n.tr("保存均衡器预设", "Save Equalizer Preset"), isPresented: $showSavePresetAlert) {
            TextField(PrismL10n.tr("预设名称（1–24 字）", "Preset name (1–24 chars)"), text: $newPresetName)
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
            Button(PrismL10n.tr("保存", "Save")) {
                let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                do {
                    try appState.saveEqualizerPreset(name: trimmed, gains: eq.gains)
                } catch {
                    appState.showNotice(error.localizedDescription)
                }
            }
        } message: {
            Text(PrismL10n.tr("将当前的 10 段频响保存为自定义预设。", "Save the current 10-band curve as a custom preset."))
        }
        .alert(
            PrismL10n.tr("删除预设？", "Delete preset?"),
            isPresented: Binding(
                get: { presetToDelete != nil },
                set: { if !$0 { presetToDelete = nil } }
            )
        ) {
            Button(PrismL10n.tr("取消", "Cancel"), role: .cancel) {}
            Button(PrismL10n.tr("删除", "Delete"), role: .destructive) {
                if let target = presetToDelete {
                    appState.deleteEqualizerPreset(named: target.name)
                }
                presetToDelete = nil
            }
        } message: {
            if let target = presetToDelete {
                Text(PrismL10n.tr("将删除自定义预设「\(target.name)」。", "Remove custom preset \"\(target.name)\"."))
            }
        }
        .sheet(isPresented: $showImportSheet) {
            importShareCodeSheet
        }
    }

    @ViewBuilder
    private var headerView: some View {
        if isSheet {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PrismL10n.tr("10段EQ", "10-Band EQ"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(colors.onSurface)
                    Text(PrismL10n.tr("实时音频调音与预设管理", "Real-time audio tuning & presets"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                Spacer()
                Button(PrismL10n.tr("完成", "Done")) {
                    dismiss()
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(colors.primary)
            }
            .padding(.horizontal, PrismMetrics.horizontalPadding)
            .padding(.top, 18)
            .padding(.bottom, 4)
        } else {
            PrismPageHeader(
                title: PrismL10n.tr("10段EQ", "10-Band EQ"),
                subtitle: PrismL10n.tr("实时音频调音与桌面端 PW-EQ1 预设互通", "Real-time tuning & Desktop PW-EQ1 preset sync"),
                onBack: onBack
            )
        }
    }

    private func presetChip(preset: EqualizerPreset, isCustom: Bool) -> some View {
        let selected = eq.gains == preset.gains
        return HStack(spacing: 4) {
            Button {
                appState.applyEqualizerPreset(preset)
            } label: {
                Text(preset.name)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? colors.onPrimary : colors.onSurface)
                    .padding(.leading, 14)
                    .padding(.trailing, isCustom ? 6 : 14)
                    .frame(minHeight: 38)
            }
            .buttonStyle(.plain)

            if isCustom {
                Button {
                    presetToDelete = preset
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? colors.onPrimary.opacity(0.82) : colors.onSurfaceVariant)
                        .frame(minWidth: 32, minHeight: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(PrismL10n.tr("删除预设", "Delete preset"))
            }
        }
        .background(
            Capsule(style: .continuous)
                .fill(selected ? colors.primary : colors.surfaceVariant)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(selected ? Color.clear : colors.outlineVariant.opacity(0.55), lineWidth: 0.75)
        )
    }

    private func actionTileButton(
        title: String,
        systemName: String,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: systemName)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(prominent ? colors.onPrimary : colors.onSurface)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(prominent ? colors.primary : colors.surfaceVariant)
            )
        }
        .buttonStyle(PrismPressScaleButtonStyle())
    }

    private var importShareCodeSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(PrismL10n.tr("粘贴以 PW-EQ1: 开头的桌面端或移动端分享码", "Paste a PW-EQ1: share code from Desktop or mobile"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(colors.onSurfaceVariant)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $importCodeText)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(colors.onSurface)
                        .frame(minHeight: 110, maxHeight: 160)
                        .padding(8)
                        .scrollContentBackground(.hidden)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(colors.surface))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(colors.outlineVariant, lineWidth: 0.75)
                        )
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if importCodeText.isEmpty {
                        Text("PW-EQ1:{\"Name\":\"My EQ\",\"Gains\":[0,0,0,0,0,0,0,0,0,0]}")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.55))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 16)
                            .allowsHitTesting(false)
                    }
                }

                if let importError, !importError.isEmpty {
                    Text(importError)
                        .font(.system(size: 12.5))
                        .foregroundStyle(colors.error)
                }

                Button {
                    do {
                        _ = try appState.importEqualizerShareCode(importCodeText)
                        showImportSheet = false
                    } catch {
                        importError = error.localizedDescription
                    }
                } label: {
                    Text(PrismL10n.tr("导入并应用", "Import & Apply"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(colors.primary))
                }
                .buttonStyle(PrismPressScaleButtonStyle())
                .disabled(importCodeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()
            }
            .padding(20)
            .background(colors.background)
            .navigationTitle(PrismL10n.tr("导入分享码", "Import Share Code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("取消", "Cancel")) {
                        showImportSheet = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Smooth 10-Band Cubic Bezier Frequency Response Curve Canvas

private struct EqualizerCurveCanvas: View {
    let gains: [Int]
    let enabled: Bool
    let accent: Color
    let surface: Color
    let onSurface: Color
    let outline: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(surface.opacity(0.75))

            Canvas { context, size in
                // Leave 54pt leading clearance so 31 Hz / 63 Hz curve nodes never overlap "+12 / 0 / -12 dB" axis labels
                let padLeading: CGFloat = 54
                let padTrailing: CGFloat = 16
                let padY: CGFloat = 18
                let plotW = max(size.width - padLeading - padTrailing, 1)
                let plotH = max(size.height - padY * 2, 1)
                let midY = padY + plotH * 0.5

                // Horizontal reference gridlines (+12, +6, 0, -6, -12 dB)
                for level in [-12.0, -6.0, 0.0, 6.0, 12.0] {
                    let y = padY + plotH * CGFloat((12.0 - level) / 24.0)
                    var grid = Path()
                    grid.move(to: CGPoint(x: padLeading, y: y))
                    grid.addLine(to: CGPoint(x: padLeading + plotW, y: y))
                    let isZero = level == 0.0
                    context.stroke(
                        grid,
                        with: .color(outline.opacity(isZero ? 0.55 : 0.24)),
                        style: StrokeStyle(lineWidth: isZero ? 1.0 : 0.6, dash: isZero ? [] : [4, 4])
                    )
                }

                let clamped = EqualizerPreset.clampedGains(gains)
                let count = clamped.count
                guard count >= 2 else { return }

                let points: [CGPoint] = clamped.enumerated().map { idx, gain in
                    let x = padLeading + plotW * (CGFloat(idx) / CGFloat(count - 1))
                    let effectiveGain = enabled ? Double(gain) : 0.0
                    let norm = (12.0 - effectiveGain) / 24.0
                    let y = padY + plotH * CGFloat(norm)
                    return CGPoint(x: x, y: y)
                }

                // Catmull-Rom -> cubic Bezier smooth curve through all 10 frequency points
                var strokePath = Path()
                strokePath.move(to: points[0])
                for i in 0..<(points.count - 1) {
                    let p0 = points[max(i - 1, 0)]
                    let p1 = points[i]
                    let p2 = points[i + 1]
                    let p3 = points[min(i + 2, points.count - 1)]
                    let cp1 = CGPoint(
                        x: p1.x + (p2.x - p0.x) / 6.0,
                        y: min(max(p1.y + (p2.y - p0.y) / 6.0, padY), padY + plotH)
                    )
                    let cp2 = CGPoint(
                        x: p2.x - (p3.x - p1.x) / 6.0,
                        y: min(max(p2.y - (p3.y - p1.y) / 6.0, padY), padY + plotH)
                    )
                    strokePath.addCurve(to: p2, control1: cp1, control2: cp2)
                }

                // Soft translucent area fill anchored to 0 dB center line
                var fillPath = strokePath
                fillPath.addLine(to: CGPoint(x: points.last!.x, y: midY))
                fillPath.addLine(to: CGPoint(x: points[0].x, y: midY))
                fillPath.closeSubpath()

                let tintColor = enabled ? accent : onSurface.opacity(0.32)
                context.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [tintColor.opacity(0.34), tintColor.opacity(0.06)]),
                        startPoint: CGPoint(x: 0, y: padY),
                        endPoint: CGPoint(x: 0, y: padY + plotH)
                    )
                )

                // Soft glow + crisp main curve
                context.stroke(
                    strokePath,
                    with: .color(tintColor.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 6.0, lineCap: .round, lineJoin: .round)
                )
                context.stroke(
                    strokePath,
                    with: .color(tintColor),
                    style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)
                )

                // Frequency nodes
                for pt in points {
                    let dot = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                    context.fill(Path(ellipseIn: dot), with: .color(tintColor))
                }
            }

            // dB Scale Labels on Left Edge
            VStack {
                Text("+12 dB")
                Spacer()
                Text("0 dB")
                Spacer()
                Text("-12 dB")
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(onSurface.opacity(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .padding(.vertical, 10)
            .allowsHitTesting(false)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(outline.opacity(0.35), lineWidth: 0.75)
        )
    }
}

// MARK: - Vertical Single-Band Equalizer Slider with 0 dB Haptic Detent

#if canImport(UIKit)
@MainActor
private final class EqualizerSliderHaptic {
    static let shared = EqualizerSliderHaptic()
    private let tick = UISelectionFeedbackGenerator()
    private let detent = UIImpactFeedbackGenerator(style: .light)

    private init() {}

    func prepare() {
        tick.prepare()
        detent.prepare()
    }

    func step(to gain: Int) {
        if gain == 0 {
            detent.impactOccurred()
            detent.prepare()
        } else {
            tick.selectionChanged()
            tick.prepare()
        }
    }
}
#endif

private struct EqualizerBandSlider: View {
    let label: String
    let gain: Int
    let enabled: Bool
    let accent: Color
    let onSurface: Color
    let onSurfaceVariant: Color
    let trackBackground: Color
    let onChange: (Int) -> Void

    @GestureState private var isDragging = false

    private var gainText: String {
        gain > 0 ? "+\(gain)" : "\(gain)"
    }

    var body: some View {
        VStack(spacing: 8) {
            Text(gainText)
                .font(.system(size: 11, weight: gain != 0 && enabled ? .bold : .medium, design: .monospaced))
                .foregroundStyle(gain != 0 && enabled ? accent : onSurfaceVariant)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            GeometryReader { geo in
                let h = max(geo.size.height, 1)
                let thumbDiameter: CGFloat = isDragging ? 20 : 16
                let usableH = max(h - thumbDiameter, 1)
                let norm = CGFloat(EqualizerPreset.gainLimit - gain) / CGFloat(EqualizerPreset.gainLimit * 2)
                let thumbY = thumbDiameter * 0.5 + norm * usableH
                let centerY = h * 0.5
                let fillTop = min(thumbY, centerY)
                let fillHeight = abs(thumbY - centerY)
                let activeColor = enabled ? accent : onSurfaceVariant.opacity(0.45)

                ZStack(alignment: .top) {
                    // Base vertical track
                    Capsule(style: .continuous)
                        .fill(trackBackground)
                        .frame(width: 4, height: h)

                    // 0 dB center notch
                    Rectangle()
                        .fill(onSurfaceVariant.opacity(0.45))
                        .frame(width: 10, height: 1)
                        .offset(y: centerY - 0.5)

                    // Active fill from 0 dB center to thumb
                    Capsule(style: .continuous)
                        .fill(activeColor)
                        .frame(width: 4, height: max(fillHeight, 2))
                        .offset(y: fillTop)

                    // Thumb knob
                    Circle()
                        .fill(Color.white)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .overlay(
                            Circle().strokeBorder(activeColor, lineWidth: isDragging ? 2.5 : 2.0)
                        )
                        .shadow(color: Color.black.opacity(0.22), radius: isDragging ? 5 : 2.5, x: 0, y: 1.5)
                        .offset(y: thumbY - thumbDiameter * 0.5)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    // minimumDistance: 4 beats parent ScrollView cleanly while allowing <4pt double-taps to reach onTapGesture(count: 2)!
                    DragGesture(minimumDistance: 4)
                        .updating($isDragging) { _, state, _ in
                            if !state {
                                #if canImport(UIKit)
                                EqualizerSliderHaptic.shared.prepare()
                                #endif
                            }
                            state = true
                        }
                        .onChanged { value in
                            let clampedY = min(max(value.location.y - thumbDiameter * 0.5, 0), usableH)
                            let ratio = 1.0 - (clampedY / usableH)
                            let rawGain = -Double(EqualizerPreset.gainLimit) + Double(ratio) * Double(EqualizerPreset.gainLimit * 2)
                            let snapped = min(max(Int(rawGain.rounded()), -EqualizerPreset.gainLimit), EqualizerPreset.gainLimit)
                            if snapped != gain {
                                #if canImport(UIKit)
                                EqualizerSliderHaptic.shared.step(to: snapped)
                                #endif
                                onChange(snapped)
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    if gain != 0 {
                        #if canImport(UIKit)
                        EqualizerSliderHaptic.shared.step(to: 0)
                        #endif
                        onChange(0)
                    }
                }
            }
            .frame(height: 158)

            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(onSurface.opacity(0.84))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) Hz")
        .accessibilityValue("\(gainText) dB")
    }
}
