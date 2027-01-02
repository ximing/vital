import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct AuthView: View {
    @Bindable var store: VitalStore
    @Environment(\.colorScheme) private var colorScheme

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
    @State private var resources = AuthViewResources()

    /// Instance-scoped lazy cache so CoreImage Metal GPU context and hero bitmaps are allocated on demand
    /// and released immediately once `AuthView` unmounts after sign-in.
    @MainActor
    private final class AuthViewResources {
        private var cachedCIContext: CIContext?
        private var cachedDarkHero: NSImage?
        private var loadedDarkHero = false
        private var cachedLightHero: NSImage?
        private var loadedLightHero = false

        var ciContext: CIContext {
            if let existing = cachedCIContext { return existing }
            let created = CIContext()
            cachedCIContext = created
            return created
        }

        func heroImage(for colorScheme: ColorScheme) -> NSImage? {
            if colorScheme == .dark {
                if !loadedDarkHero {
                    loadedDarkHero = true
                    cachedDarkHero = Self.loadBundledArtwork(named: "auth-hero-dark")
                }
                return cachedDarkHero
            } else {
                if !loadedLightHero {
                    loadedLightHero = true
                    cachedLightHero = Self.loadBundledArtwork(named: "auth-hero-light")
                }
                return cachedLightHero
            }
        }

        func releaseAll() {
            cachedCIContext = nil
            cachedDarkHero = nil
            loadedDarkHero = false
            cachedLightHero = nil
            loadedLightHero = false
        }

        private static func loadBundledArtwork(named name: String) -> NSImage? {
            for ext in ["jpg", "png"] {
                if let path = Bundle.main.path(forResource: name, ofType: ext),
                   let img = NSImage(contentsOfFile: path) {
                    return img
                }
            }
            #if DEBUG
            // Development / offscreen preview fallback when running directly via SwiftPM/swiftc outside `.app`
            let sourceURL = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // Auth
                .deletingLastPathComponent() // Features
                .deletingLastPathComponent() // VitalMac
                .deletingLastPathComponent() // Sources
                .deletingLastPathComponent() // apps/macos
                .appendingPathComponent("Resources/\(name).jpg")
            if let img = NSImage(contentsOf: sourceURL) {
                return img
            }
            #endif
            return nil
        }
    }

    @State private var qrTicket: QrLoginTicket?
    @State private var qrImage: NSImage?
    @State private var qrStatusText: String = "正在生成二维码…"
    @State private var qrPollTask: Task<Void, Never>?
    @State private var probeTask: Task<Void, Never>?

    private var availableTabs: [LoginTab] {
        store.oidcAvailable ? LoginTab.allCases : [.password, .qr]
    }

    private var displayServerHost: String {
        let trimmed = store.serverOriginInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = URL(string: trimmed)?.host, !host.isEmpty {
            return host
        }
        return trimmed.isEmpty ? "vital.aimo.plus" : trimmed
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left brand & editorial showcase
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    VitalBrandMark(size: 34, cornerRadius: 9)
                    Text("Vital")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(Theme.ink)
                }

                Spacer(minLength: 18)

                VStack(alignment: .leading, spacing: 20) {
                    heroArtwork

                    VStack(alignment: .leading, spacing: 8) {
                        Text("把每一天的事，安排得从容有序。")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4)
                        Text("待办、日程、灵感与复盘，安放在同一处安静的空间。")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .lineSpacing(3)
                    }

                    VStack(alignment: .leading, spacing: 11) {
                        highlightRow("checkmark.circle.fill", "今天与待办", "聚焦当下要做的事，轻点即刻推进")
                        highlightRow("calendar", "日程与习惯", "一眼看清时间节奏，留住每日坚持")
                        highlightRow("sparkles", "收集与复盘", "随手记下灵感文章，沉淀每周成长")
                    }
                    .padding(.top, 2)
                }

                Spacer(minLength: 18)

                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            showServerConfig.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "globe")
                                .font(.system(size: 11.5))
                            Text(displayServerHost)
                                .lineLimit(1)
                            Image(systemName: showServerConfig ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .vitalHover(cornerRadius: 7)
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled()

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
            .padding(.top, 42)
            .padding(.bottom, 24)
            .frame(width: 420)
            .frame(maxHeight: .infinity, alignment: .leading)
            .background(Theme.railSurface)

            VitalDivider(style: .pane, axis: .vertical)

            // Right sign-in panel (balanced max width, zero stretched buttons)
            VStack(alignment: .center, spacing: 0) {
                Spacer(minLength: 24)

                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("欢迎回来")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Theme.ink)
                        Text("登录你的 Vital 账号，在各端同步日程与记录。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.muted)
                    }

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
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.dangerSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .frame(maxWidth: 380, alignment: .leading)

                Spacer(minLength: 24)
            }
            .padding(.horizontal, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surface)
        }
        .background(Theme.canvas)
        .tint(Theme.accent)
        .onDisappear {
            stopQrFlow()
            probeTask?.cancel()
            resources.releaseAll()
        }
    }

    @ViewBuilder
    private var heroArtwork: some View {
        let artwork = resources.heroImage(for: colorScheme)
        Group {
            if let artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .frame(height: 224)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
                    )
            } else {
                // Pure SwiftUI fallback if bundled artwork is unavailable
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Theme.surfaceSubtle)
                    Circle()
                        .fill(Theme.warning.opacity(0.28))
                        .frame(width: 64, height: 64)
                        .offset(x: 42, y: -32)
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(Theme.accent.opacity(0.65))
                        .offset(x: -24, y: 12)
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(Theme.ink.opacity(0.85))
                        .offset(x: 56, y: -14)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 200)
            }
        }
    }

    private func highlightRow(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        HStack(alignment: .center, spacing: 11) {
            ZStack {
                Circle()
                    .fill(Theme.selected)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("·")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
        }
    }

    private var oidcSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("前往 Aimo 账号页面完成授权，登录成功后会自动回到 Vital。")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .lineSpacing(4)

            Button {
                Task { await store.signInWithOIDC() }
            } label: {
                HStack(spacing: 8) {
                    if store.authLoading {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Image(systemName: "person.badge.key.fill")
                    }
                    Text("使用 Aimo 账号登录")
                }
                .frame(maxWidth: .infinity)
                .frame(height: 22)
            }
            .buttonStyle(VitalPrimaryButtonStyle())
            .focusEffectDisabled()
            .disabled(store.authLoading)

            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showManualCode.toggle()
                }
            } label: {
                Text(showManualCode ? "收起手动登录码" : "浏览器未自动返回？输入 8 位登录码")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.vertical, 3)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()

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
                .frame(height: 22)
            }
            .buttonStyle(VitalPrimaryButtonStyle())
            .focusEffectDisabled()
            .disabled(store.authLoading || email.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
        }
    }

    private var qrSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("打开手机端 Vital 扫一扫，即可快速登录当前电脑。")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .lineSpacing(3)

            HStack(spacing: 18) {
                ZStack {
                    if let qrImg = qrImage {
                        Image(nsImage: qrImg)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 148, height: 148)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: 170, height: 170)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white)
                        .shadow(color: Theme.cardShadow, radius: 6, x: 0, y: 2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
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
        guard let cgImage = resources.ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 152, height: 152))
    }
}
