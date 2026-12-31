import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: VitalStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                accountSection
                appearanceAndGeneralSection
                notificationsSection
                calendarSection
                updateSection
            }
            .padding(20)
        }
        .frame(width: 540, height: 610)
        .background(Theme.canvas)
    }

    private var accountSection: some View {
        settingsCard(title: "账号与连接") {
            if let session = store.session {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Theme.selected)
                            .frame(width: 40, height: 40)
                        Text(String(session.user.displayName.prefix(1)).uppercased())
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Theme.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.user.displayName)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("\(session.user.email) · \(session.origin)")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("退出登录") {
                        Task { await store.signOut() }
                    }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
                }

                Divider().overlay(Theme.hairline)

                HStack {
                    Text("实时同步状态")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.wsState == .connected ? Theme.accent : Theme.warning)
                            .frame(width: 7, height: 7)
                        Text(wsStateText)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                }
            } else {
                Text("尚未登录，请在主窗口完成统一账号、邮箱或扫码登录。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    private var wsStateText: String {
        switch store.wsState {
        case .connected: return "WebSocket 已连接"
        case .connecting: return "连接中…"
        case .disconnected: return "离线 / 重连中"
        }
    }

    private var appearanceAndGeneralSection: some View {
        settingsCard(title: "通用与常驻") {
            HStack {
                Text("外观主题")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Picker("", selection: $store.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }

            Divider().overlay(Theme.hairline)

            Toggle("登录 macOS 时自动启动 Vital Native", isOn: Binding(
                get: { store.launchAtLogin },
                set: { store.setLaunchAtLogin($0) }
            ))
            .font(.system(size: 13))

            Toggle("在顶部菜单栏显示 Vital 图标与今日计数", isOn: $store.showMenuBarIcon)
                .font(.system(size: 13))

            Toggle("显示桌面常驻小组件（今日待办 & 快速新建，⌥⌘W）", isOn: $store.showDesktopWidget)
                .font(.system(size: 13))

            HStack {
                Text("全局快速新建热键")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text("⌃⌥⌘V")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.selected, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var notificationsSection: some View {
        settingsCard(title: "提醒与悬浮强提醒") {
            Toggle("启用 macOS 系统通知中心横幅", isOn: $store.systemNotificationsEnabled)
                .font(.system(size: 13))
                .onChange(of: store.systemNotificationsEnabled) { _, on in
                    if on { Task { _ = await store.notificationEngine.requestPermission() } }
                }

            Toggle("启用置顶悬浮强提醒卡片（跨桌面空间，必须手动关闭）", isOn: $store.stickyAlertsEnabled)
                .font(.system(size: 13))

            HStack {
                Spacer()
                Button("发送一条测试强提醒") {
                    let testItem = StickyAlertItem(
                        id: "test:\(UUID().uuidString)",
                        title: "Vital 强提醒测试",
                        body: "点击卡片即可直接跳回 Vital 主窗口。",
                        url: "/today"
                    )
                    store.onShowStickyAlert?(testItem)
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }
        }
    }

    private var calendarSection: some View {
        settingsCard(title: "macOS 系统日历同步（EventKit）") {
            Toggle("自动将本机未来 8 天日历日程镜像到 Vital（只读，不修改系统日历）", isOn: $store.calendarSyncEnabled)
                .font(.system(size: 13))

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("权限状态：\(store.calendarService.authorizationState.displayText)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                    Text("同步状态：\(store.calendarSyncStatus)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
                Button("立即同步") {
                    Task { await store.syncMacCalendarNow(requestPermissionIfNeeded: true) }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(!store.isAuthenticated)

                Button("系统日历权限") {
                    store.calendarService.openSystemCalendarPrivacySettings()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }
        }
    }

    private var updateSection: some View {
        settingsCard(title: "版本与更新") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vital Native \(UpdateChecker.currentVersion)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("独立包标识 \(VitalProtocol.bundleIdentifier) · 协议 \(VitalProtocol.urlScheme)://")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
                Button {
                    Task { await store.checkForUpdates() }
                } label: {
                    if store.checkingUpdate {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("检查更新")
                    }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(store.checkingUpdate)
            }

            if let msg = store.updateStatusMessage {
                HStack {
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(store.updateInfo != nil ? Theme.accent : Theme.muted)
                    Spacer()
                    if let info = store.updateInfo {
                        Button("下载新版 DMG") {
                            NSWorkspace.shared.open(info.downloadURL ?? info.htmlURL)
                        }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    }
                }
            }
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        }
    }
}
