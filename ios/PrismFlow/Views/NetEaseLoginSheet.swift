import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - NetEase Cloud Music Account Login Sheet (QR Code + Cookie Binding)

public struct NetEaseLoginSheet: View {
    @Environment(\.prismColors) private var colors
    @Environment(\.prismLanguage) private var appLanguage
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: PrismAppState

    private enum LoginTab: Int, CaseIterable {
        case qrCode = 0
        case cookie = 1
    }

    @State private var selectedTab: LoginTab = .qrCode
    @State private var challenge: NetEaseQrChallenge?
    @State private var qrImage: UIImage?
    @State private var qrLoading = false
    @State private var qrError: String?
    @State private var pollTask: Task<Void, Never>?
    @State private var showShareQR = false

    @State private var rawCookie = ""
    @State private var isSubmittingCookie = false
    @State private var cookieError: String?

    public init() {}

    public var body: some View {
        let _ = appLanguage
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Header Hero
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(prismHex: 0xE62E2D).opacity(0.14))
                                .frame(width: 48, height: 48)
                            Image(systemName: "music.note.house.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Color(prismHex: 0xE62E2D))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(PrismL10n.tr("连接网易云音乐账号", "Connect NetEase Cloud Music"))
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(colors.onSurface)
                            Text(PrismL10n.tr("黑胶 VIP 账号将优先直连官方无损 / 极高音质完整曲目", "VIP accounts stream full official lossless & high-bitrate tracks first"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }

                    // Mode Switcher
                    Picker("", selection: $selectedTab) {
                        Text(PrismL10n.tr("扫码登录", "QR Code")).tag(LoginTab.qrCode)
                        Text(PrismL10n.tr("Cookie 导入", "Cookie")).tag(LoginTab.cookie)
                    }
                    .pickerStyle(.segmented)

                    if selectedTab == .qrCode {
                        qrLoginSection
                    } else {
                        cookieLoginSection
                    }

                    // Privacy Note
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(colors.primary)
                            .padding(.top, 1)
                        Text(PrismL10n.tr("登录凭证仅加密保存在本机 iOS 钥匙串（Keychain）中，仅用于直连网易云官方接口获取完整音源，不会上传至任何第三方服务器。", "Credentials are stored encrypted solely in your device's iOS Keychain and sent only to NetEase's official API."))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(colors.surfaceVariant.opacity(0.55))
                    )
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .background(colors.background)
            .navigationTitle(PrismL10n.tr("网易云音乐登录", "NetEase Sign In"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PrismL10n.tr("关闭", "Close")) {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showShareQR) {
            if let qrImage {
                ShareSheetView(activityItems: [qrImage])
            }
        }
        .onAppear {
            if selectedTab == .qrCode {
                Task { await startQrFlow() }
            }
        }
        .onChange(of: selectedTab) { _, tab in
            if tab == .qrCode {
                if let existing = challenge,
                   appState.netEaseAccount.state != .expired,
                   Date() < existing.expiresAt {
                    startPolling(key: existing.key)
                } else {
                    Task { await startQrFlow() }
                }
            } else {
                pollTask?.cancel()
                pollTask = nil
            }
        }
        .onChange(of: appState.netEaseAccount.isAuthenticated) { _, authed in
            if authed {
                pollTask?.cancel()
                dismiss()
            }
        }
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    // MARK: - QR Code Tab

    private var qrLoginSection: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 220, height: 220)
                    .shadow(color: Color.black.opacity(0.10), radius: 14, x: 0, y: 6)

                if let qrImage {
                    Image(uiImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 186, height: 186)
                        .opacity(appState.netEaseAccount.state == .expired ? 0.22 : 1.0)
                } else if qrLoading {
                    ProgressView()
                        .tint(colors.primary)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 38))
                            .foregroundStyle(Color.gray)
                        Text(qrError ?? PrismL10n.tr("二维码加载失败", "Couldn't load QR code"))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                    }
                }

                if appState.netEaseAccount.state == .expired {
                    Button {
                        Task { await startQrFlow() }
                    } label: {
                        Label(PrismL10n.tr("刷新二维码", "Refresh QR"), systemImage: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.black.opacity(0.82)))
                    }
                    .buttonStyle(PrismPressScaleButtonStyle())
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            // Live Status Pill
            HStack(spacing: 6) {
                Circle()
                    .fill(qrStatusColor)
                    .frame(width: 8, height: 8)
                Text(qrStatusText)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(colors.onSurface)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(colors.surfaceVariant))

            if let activeError = activeQrErrorMessage {
                Text(activeError)
                    .font(.system(size: 12.5))
                    .foregroundStyle(colors.error)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }

            Text(PrismL10n.tr("打开网易云音乐 App 扫一扫上方二维码，或点击下方「保存 / 分享二维码」后在网易云音乐内相册识别登录。", "Scan with the NetEase Cloud Music app, or save/share the QR image to scan from Photos on this iPhone."))
                .font(.system(size: 12.5))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)

            HStack(spacing: 10) {
                Button {
                    Task { await startQrFlow() }
                } label: {
                    Label(PrismL10n.tr("刷新二维码", "Refresh"), systemImage: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onSurface)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(colors.surfaceVariant))
                }
                .buttonStyle(PrismPressScaleButtonStyle())
                .disabled(qrLoading)

                Button {
                    showShareQR = true
                } label: {
                    Label(PrismL10n.tr("保存 / 分享二维码", "Save / Share QR"), systemImage: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(colors.primary))
                }
                .buttonStyle(PrismPressScaleButtonStyle())
                .disabled(qrImage == nil)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(colors.surfaceVariant.opacity(0.45))
        )
    }

    private var activeQrErrorMessage: String? {
        if let qrError, !qrError.isEmpty {
            return qrError
        }
        if case .failed(let msg) = appState.netEaseAccount.state, !msg.isEmpty {
            return msg
        }
        return nil
    }

    private var qrStatusText: String {
        switch appState.netEaseAccount.state {
        case .waitingForScan:
            return PrismL10n.tr("等待扫码…", "Waiting for scan…")
        case .scanned:
            return PrismL10n.tr("已扫码，请在手机网易云音乐点击确认", "Scanned — confirm in NetEase app")
        case .authenticated:
            return PrismL10n.tr("登录成功", "Signed in")
        case .expired:
            return PrismL10n.tr("二维码已过期，请点击刷新", "QR code expired — tap Refresh")
        case .failed:
            return PrismL10n.tr("登录未完成，请重试或切换 Cookie 导入", "Sign-in failed — retry or use Cookie")
        case .disconnected:
            return qrLoading ? PrismL10n.tr("正在生成二维码…", "Generating QR code…") : PrismL10n.tr("等待扫码…", "Waiting for scan…")
        }
    }

    private var qrStatusColor: Color {
        switch appState.netEaseAccount.state {
        case .scanned, .authenticated: return Color(prismHex: 0x34C759)
        case .expired, .failed: return Color(prismHex: 0xFF9F0A)
        case .waitingForScan, .disconnected: return colors.primary
        }
    }

    private func startQrFlow() async {
        pollTask?.cancel()
        pollTask = nil
        qrLoading = true
        qrError = nil
        do {
            let next = try await appState.createNetEaseQrChallenge()
            challenge = next
            qrImage = Self.generateQRCode(from: next.qrURL)
            qrLoading = false
            startPolling(key: next.key)
        } catch {
            qrLoading = false
            qrError = error.localizedDescription
        }
    }

    private func startPolling(key: String) {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                let snap = await appState.pollNetEaseQrChallenge(key: key)
                if snap.isAuthenticated || snap.state == .expired {
                    break
                }
            }
        }
    }

    // MARK: - Cookie Tab

    private var cookieLoginSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PrismL10n.tr("粘贴完整 Cookie 或 MUSIC_U 值", "Paste full Cookie header or MUSIC_U value"))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(colors.onSurface)

            ZStack(alignment: .topLeading) {
                TextEditor(text: $rawCookie)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(colors.onSurface)
                    .frame(minHeight: 110, maxHeight: 150)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(colors.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(colors.outlineVariant, lineWidth: 0.75)
                    )
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                if rawCookie.isEmpty {
                    Text("MUSIC_U=...")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.55))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
            }

            if let cookieError, !cookieError.isEmpty {
                Text(cookieError)
                    .font(.system(size: 12.5))
                    .foregroundStyle(colors.error)
            }

            Button {
                let trimmed = rawCookie.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                isSubmittingCookie = true
                cookieError = nil
                Task {
                    let result = await appState.loginNetEaseWithCookie(trimmed)
                    isSubmittingCookie = false
                    if result.isAuthenticated {
                        dismiss()
                    } else if case .failed(let msg) = result.state {
                        cookieError = msg
                    } else {
                        cookieError = PrismL10n.tr("Cookie 无效或已过期，请重新获取。", "Cookie is invalid or expired.")
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if isSubmittingCookie {
                        ProgressView().tint(colors.onPrimary)
                    }
                    Text(isSubmittingCookie ? PrismL10n.tr("正在验证…", "Verifying…") : PrismL10n.tr("验证并绑定账号", "Verify & Connect"))
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(colors.onPrimary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(colors.primary))
            }
            .buttonStyle(PrismPressScaleButtonStyle())
            .disabled(isSubmittingCookie || rawCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(colors.surfaceVariant.opacity(0.45))
        )
    }

    // MARK: - Crisp CoreImage QR Code Generator (600x600 with 48px White Quiet Zone for Reliable Photos Scanning)

    private static let qrContext = CIContext()

    private static func generateQRCode(from string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cgImage = qrContext.createCGImage(output, from: output.extent) else {
            return nil
        }
        let canvasSize = CGSize(width: 600, height: 600)
        let padding: CGFloat = 48
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: canvasSize))
            ctx.cgContext.interpolationQuality = .none
            let qrRect = CGRect(
                x: padding,
                y: padding,
                width: canvasSize.width - padding * 2,
                height: canvasSize.height - padding * 2
            )
            UIImage(cgImage: cgImage).draw(in: qrRect)
        }
    }
}
