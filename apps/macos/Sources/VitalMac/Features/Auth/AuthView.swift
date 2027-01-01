import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct AuthView: View {
    @ObservedObject var store: VitalStore

    enum LoginTab: String, CaseIterable, Identifiable {
        case oidc = "统一登录"
        case password = "邮箱登录"
        case qr = "扫码登录"
        var id: String { rawValue }
    }

    @State private var tab: LoginTab = .oidc
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var manualCode: String = ""
    @State private var showManualCode: Bool = false
    @State private var showServerConfig: Bool = false

    private static let sharedCIContext = CIContext()

    @State private var qrTicket: QrLoginTicket?
    @State private var qrImage: NSImage?
    @State private var qrStatusText: String = "正在生成二维码…"
    @State private var qrPollTask: Task<Void, Never>?
    @State private var probeTask: Task<Void, Never>?

    private var availableTabs: [LoginTab] {
        store.oidcAvailable ? LoginTab.allCases : [.password, .qr]
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left brand panel
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        VitalBrandMark(size: 38, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Vital")
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(Theme.ink)
                            Text("macOS 原生版")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.accent)
                        }
                    }

                    Text("把待办、日程、收集与复盘\n装进轻巧常驻的原生工作台。")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineSpacing(5)

                    VStack(alignment: .leading, spacing: 12) {
                        featureRow("bolt.fill", "纯 SwiftUI + AppKit，零 WebView 低占用后台常驻")
                        featureRow("calendar", "原生 EventKit 读取系统日历，跨午夜镜像保护")
                        featureRow("bell.badge", "WebSocket 实时同步，系统通知与置顶强提醒")
                        featureRow("lock.shield", "凭据仅存系统钥匙串，多账号本地草稿严格隔离")
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 10) {
                    VitalDivider(style: .subtle)

                    Button {
                        showServerConfig.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "server.rack")
                            Text("服务端：\(store.serverOriginInput)")
                                .lineLimit(1)
                            Image(systemName: showServerConfig ? "chevron.up" : "chevron.down")
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .vitalHover(cornerRadius: 7)
                    }
                    .buttonStyle(.plain)

                    if showServerConfig {
                        VitalTextField(placeholder: "https://vital.aimo.plus", text: $store.serverOriginInput, fontSize: 12.5, monospaced: true) {
                            Task {
                                await store.probeOidcAvailability()
                                if tab == .qr { startQrFlow() }
                            }
                        }
                        .onChange(of: store.serverOriginInput) { _, _ in
                            probeTask?.cancel()
                            probeTask = Task {
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                guard !Task.isCancelled else { return }
                                await store.probeOidcAvailability()
                                if tab == .qr {
                                    startQrFlow()
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .frame(width: 360)
            .frame(maxHeight: .infinity, alignment: .leading)
            .background(Theme.railSurface)

            VitalDivider(style: .pane, axis: .vertical)

            // Right sign-in form
            VStack(alignment: .leading, spacing: 20) {
                Spacer()

                VitalSegmentedControl(
                    options: availableTabs.map { VitalSegmentedOption(value: $0, label: $0.rawValue) },
                    selection: $tab
                )
                .onChange(of: tab) { _, next in
                    store.authError = nil
                    if next == .qr {
                        startQrFlow()
                    } else {
                        stopQrFlow()
                    }
                }
                .onChange(of: store.oidcAvailable) { _, available in
                    if !available && tab == .oidc {
                        tab = .password
                    }
                }
                .onAppear {
                    if !store.oidcAvailable && tab == .oidc {
                        tab = .password
                    }
                }

                switch tab {
                case .oidc:
                    oidcSection
                case .password:
                    passwordSection
                case .qr:
                    qrSection
                }

                if let err = store.authError, !err.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.danger)
                        Text(err)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.danger)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.dangerSoft, in: RoundedRectangle(cornerRadius: 8))
                }

                Spacer()
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surface)
        }
        .background(Theme.canvas)
        .tint(Theme.accent)
        .onDisappear {
            stopQrFlow()
            probeTask?.cancel()
        }
    }

    private func featureRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .center, spacing: 11) {
            ZStack {
                Circle()
                    .fill(Theme.selected)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var oidcSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("统一账号登录")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text("通过系统安全认证窗口完成 Aimo 统一账号登录（PKCE + vital:// 回调）。")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .lineSpacing(3)

            Button {
                Task { await store.signInWithOIDC() }
            } label: {
                HStack(spacing: 8) {
                    if store.authLoading {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Image(systemName: "person.badge.key.fill")
                    }
                    Text("使用统一账号登录")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(VitalPrimaryButtonStyle())
            .disabled(store.authLoading)

            Button {
                showManualCode.toggle()
            } label: {
                Text(showManualCode ? "收起手动登录码" : "浏览器未自动返回？输入 8 位登录码")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
            }
            .buttonStyle(.plain)

            if showManualCode {
                let trimmedManualCode = manualCode.trimmingCharacters(in: .whitespacesAndNewlines)
                HStack(spacing: 8) {
                    VitalTextField(placeholder: "输入 8 位数字登录码", text: $manualCode, fontSize: 13, monospaced: true) {
                        let code = manualCode.trimmingCharacters(in: .whitespacesAndNewlines)
                        if code.count == 8 {
                            Task { await store.redeemManualOIDCCode(code) }
                        }
                    }
                    Button("验证登录") {
                        let code = manualCode.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard code.count == 8 else { return }
                        Task { await store.redeemManualOIDCCode(code) }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(store.authLoading || trimmedManualCode.count != 8)
                }
            }
        }
    }

    private var passwordSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("邮箱密码登录")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.ink)

            VStack(alignment: .leading, spacing: 6) {
                Text("邮箱")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                VitalTextField(placeholder: "name@example.com", text: $email, autoFocus: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("密码")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                VitalSecureField(placeholder: "请输入密码", text: $password) {
                    guard !store.authLoading, !email.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty else { return }
                    Task { await store.signInWithPassword(email: email, password: password) }
                }
            }

            Button {
                Task { await store.signInWithPassword(email: email, password: password) }
            } label: {
                HStack {
                    if store.authLoading {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    }
                    Text("登录")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(VitalPrimaryButtonStyle())
            .disabled(store.authLoading || email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
        }
    }

    private var qrSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手机扫码登录")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.ink)
            Text("打开已登录 Vital 的手机客户端（鸿蒙或安卓），扫描下方二维码确认登录。")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)

            HStack(spacing: 20) {
                ZStack {
                    if let qrImg = qrImage {
                        Image(nsImage: qrImg)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 152, height: 152)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 176, height: 176)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white)
                        .shadow(color: Theme.cardShadow, radius: 6, x: 0, y: 2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text(qrStatusText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    Button("刷新二维码") {
                        startQrFlow()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                }
            }
        }
    }

    private func startQrFlow() {
        stopQrFlow()
        qrTicket = nil
        qrImage = nil
        qrStatusText = "正在生成二维码…"
        qrPollTask = Task {
            do {
                let ticket = try await store.createQrLoginTicket()
                guard !Task.isCancelled else { return }
                qrTicket = ticket
                qrImage = generateQRImage(from: ticket.qrPayload)
                qrStatusText = "等待手机扫码…"
                var consecutivePollErrors = 0
                while !Task.isCancelled && !store.isAuthenticated {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { return }
                    do {
                        let status = try await store.pollQrLoginTicket(ticket)
                        consecutivePollErrors = 0
                        switch status {
                        case "pending":
                            qrStatusText = "等待手机扫码…"
                        case "scanned":
                            qrStatusText = "已扫码，请在手机上确认"
                        case "confirmed":
                            qrStatusText = "登录成功！"
                            return
                        case "expired":
                            qrStatusText = "二维码已过期，请点击刷新"
                            return
                        case "cancelled":
                            qrStatusText = "已在手机端取消"
                            return
                        default:
                            break
                        }
                    } catch {
                        if Task.isCancelled { return }
                        consecutivePollErrors += 1
                        if consecutivePollErrors >= 3 {
                            qrStatusText = "轮询失败：\(error.localizedDescription)"
                            return
                        }
                    }
                }
            } catch {
                if !Task.isCancelled {
                    qrStatusText = "获取二维码失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func stopQrFlow() {
        qrPollTask?.cancel()
        qrPollTask = nil
    }

    private func generateQRImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = Self.sharedCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 152, height: 152))
    }
}
