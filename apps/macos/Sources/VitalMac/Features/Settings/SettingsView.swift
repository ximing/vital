import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: VitalStore
    @State private var displayNameInput: String = ""
    @State private var weekStartsOnInput: Int = 1
    @State private var notifyTaskRemind: Bool = true
    @State private var notifyTaskDue: Bool = true
    @State private var quietStartInput: String = ""
    @State private var quietEndInput: String = ""
    @State private var allDayNotifyTimeInput: String = "09:00"
    @State private var convertArchiveInput: Bool = false
    @State private var showOfflineQueueList: Bool = false
    @State private var profileFormDirty: Bool = false
    @State private var notificationFormDirty: Bool = false

    private var formDirty: Bool {
        profileFormDirty || notificationFormDirty
    }

    private func syncFromUser(_ user: UserProfile?, force: Bool = false) {
        guard let user else { return }
        if force || !profileFormDirty {
            displayNameInput = user.displayName
            weekStartsOnInput = user.weekStartsOn
        }
        if force || !notificationFormDirty {
            notifyTaskRemind = user.notifications?.taskRemind ?? true
            notifyTaskDue = user.notifications?.taskDue ?? true
            quietStartInput = user.notifications?.quietHoursStart ?? ""
            quietEndInput = user.notifications?.quietHoursEnd ?? ""
            allDayNotifyTimeInput = user.notifications?.allDayNotifyTime ?? "09:00"
            convertArchiveInput = user.convertArchiveOnComplete ?? false
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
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

            if let toast = store.toast {
                ToastBannerView(toast: toast) {
                    store.toast = nil
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: store.toast)
        .frame(width: 560, height: 680)
        .background(Theme.canvas)
        .tint(Theme.accent)
        .onAppear {
            profileFormDirty = false
            notificationFormDirty = false
            syncFromUser(store.session?.user, force: true)
            store.refreshCalendarAuthState()
            Task {
                await store.refreshUserProfile()
                await store.refreshAvailableCalendars()
            }
        }
        .onChange(of: store.session?.user) { oldUser, next in
            if oldUser?.id != next?.id {
                profileFormDirty = false
                notificationFormDirty = false
                syncFromUser(next, force: true)
            } else if !formDirty {
                syncFromUser(next)
            } else {
                // Only sync whichever form section is still clean so unsaved edits are never wiped.
                syncFromUser(next, force: false)
            }
        }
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
                    Button("打开 Web 版") {
                        store.openWebInBrowser()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button("退出登录") {
                        Task { await store.signOut() }
                    }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
                }

                VitalDivider(style: .subtle)
                    .padding(.vertical, 4)

                HStack(spacing: 10) {
                    Text("昵称")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 42, alignment: .leading)
                    VitalTextField(
                        placeholder: "显示名称",
                        text: Binding(
                            get: { displayNameInput },
                            set: { next in
                                guard next != displayNameInput else { return }
                                displayNameInput = next
                                profileFormDirty = true
                            }
                        ),
                        fontSize: 12.5
                    )
                    VitalSegmentedControl(
                        options: [
                            VitalSegmentedOption(value: 1, label: "周一"),
                            VitalSegmentedOption(value: 0, label: "周日"),
                        ],
                        selection: Binding(
                            get: { weekStartsOnInput },
                            set: { next in
                                guard next != weekStartsOnInput else { return }
                                weekStartsOnInput = next
                                profileFormDirty = true
                            }
                        ),
                        compact: true
                    )
                    .frame(width: 108)
                    Button("保存偏好") {
                        let cleanName = String(displayNameInput.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
                        if cleanName.isEmpty {
                            displayNameInput = session.user.displayName
                        } else {
                            displayNameInput = cleanName
                        }
                        Task {
                            await store.updateUserPreferences(
                                displayName: cleanName.isEmpty ? nil : cleanName,
                                weekStartsOn: weekStartsOnInput
                            )
                            if store.toast?.isError != true {
                                profileFormDirty = false
                                syncFromUser(store.session?.user, force: false)
                            }
                        }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                }

                HStack {
                    Text("账号时区")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    Text("当前时区：\(store.userTimeZone.identifier)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                }

                VitalDivider(style: .subtle)
                    .padding(.vertical, 4)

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

                if !store.offlineQueue.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("待补传离线操作：\(store.offlineQueue.count) 条", systemImage: "icloud.and.arrow.up")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.warning)
                            Spacer()
                            Button(showOfflineQueueList ? "收起明细" : "查看明细") {
                                showOfflineQueueList.toggle()
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                            Button(store.flushingOfflineQueue ? "同步中…" : "立即同步") {
                                Task { await store.flushOfflineQueue(force: true) }
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                            .disabled(store.flushingOfflineQueue)
                        }
                        if showOfflineQueueList {
                            VStack(spacing: 6) {
                                ForEach(store.offlineQueue) { op in
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(op.displaySummary)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Theme.ink)
                                                .lineLimit(1)
                                            if let err = op.lastError, !err.isEmpty {
                                                Text("重试 \(op.attempts) 次 · \(err)")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(Theme.danger)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Button("丢弃") {
                                            store.discardOfflineOperation(id: op.id)
                                        }
                                        .buttonStyle(VitalDangerButtonStyle(compact: true))
                                    }
                                    .padding(10)
                                    .vitalSubtleSurface(cornerRadius: 10)
                                }
                            }
                        }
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
        case .connected: return "WebSocket 已连接（自动心跳保活）"
        case .connecting: return "连接中…"
        case .disconnected: return "离线 / 自动重连中"
        }
    }

    private var appearanceAndGeneralSection: some View {
        settingsCard(title: "通用与常驻") {
            HStack {
                Text("外观主题")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink)
                Spacer()
                VitalSegmentedControl(
                    options: AppearanceMode.allCases.map { VitalSegmentedOption(value: $0, label: $0.label) },
                    selection: $store.appearance,
                    compact: true
                )
                .frame(width: 216)
            }

            VitalSwitchRow(
                title: "登录 macOS 时自动启动 Vital",
                isOn: Binding(
                    get: { store.launchAtLogin },
                    set: { store.setLaunchAtLogin($0) }
                )
            )

            VitalSwitchRow(
                title: "在顶部菜单栏显示 Vital 图标与今日计数",
                isOn: $store.showMenuBarIcon
            )

            VitalSwitchRow(
                title: "显示桌面常驻小组件",
                subtitle: "今日待办与快速收集常驻桌面（⌥⌘W）",
                isOn: $store.showDesktopWidget
            )

            VitalSwitchRow(
                title: "启用全局快速新建热键",
                isOn: $store.globalHotKeyEnabled,
                trailingBadge: "⌃⌥⌘V"
            )

            VitalSwitchRow(
                title: "实时 Markdown 渲染",
                subtitle: "在任务备注、回顾与收集箱编辑时即时排版（可随时切回源码）",
                isOn: $store.liveMarkdownEditorEnabled
            )
        }
    }

    private var notificationsSection: some View {
        settingsCard(title: "提醒与悬浮强提醒") {
            VitalSwitchRow(
                title: "启用 macOS 系统通知中心横幅",
                isOn: $store.systemNotificationsEnabled
            )
            .onChange(of: store.systemNotificationsEnabled) { _, on in
                if on { Task { _ = await store.notificationEngine.requestPermission() } }
            }

            VitalSwitchRow(
                title: "启用置顶悬浮强提醒卡片",
                subtitle: "跨桌面空间浮窗，支持 10 分钟稍后提醒与手动关闭",
                isOn: $store.stickyAlertsEnabled
            )

            if store.isAuthenticated {
                VitalDivider(style: .subtle)
                    .padding(.vertical, 4)

                VitalSwitchRow(
                    title: "任务提前 / 自定义时刻提醒",
                    isOn: Binding(
                        get: { notifyTaskRemind },
                        set: { next in
                            guard next != notifyTaskRemind else { return }
                            notifyTaskRemind = next
                            notificationFormDirty = true
                        }
                    )
                )
                VitalSwitchRow(
                    title: "任务到期时刻提醒",
                    isOn: Binding(
                        get: { notifyTaskDue },
                        set: { next in
                            guard next != notifyTaskDue else { return }
                            notifyTaskDue = next
                            notificationFormDirty = true
                        }
                    )
                )
                VitalSwitchRow(
                    title: "完成转办任务时自动归档对应收集",
                    isOn: Binding(
                        get: { convertArchiveInput },
                        set: { next in
                            guard next != convertArchiveInput else { return }
                            convertArchiveInput = next
                            notificationFormDirty = true
                        }
                    )
                )

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("免打扰开始 (HH:mm)")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                        VitalTextField(
                            placeholder: "22:30",
                            text: Binding(
                                get: { quietStartInput },
                                set: { next in
                                    guard next != quietStartInput else { return }
                                    quietStartInput = next
                                    notificationFormDirty = true
                                }
                            ),
                            fontSize: 12,
                            monospaced: true
                        )
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("免打扰结束 (HH:mm)")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                        VitalTextField(
                            placeholder: "07:30",
                            text: Binding(
                                get: { quietEndInput },
                                set: { next in
                                    guard next != quietEndInput else { return }
                                    quietEndInput = next
                                    notificationFormDirty = true
                                }
                            ),
                            fontSize: 12,
                            monospaced: true
                        )
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("全天提醒时间")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.muted)
                        VitalTextField(
                            placeholder: "09:00",
                            text: Binding(
                                get: { allDayNotifyTimeInput },
                                set: { next in
                                    guard next != allDayNotifyTimeInput else { return }
                                    allDayNotifyTimeInput = next
                                    notificationFormDirty = true
                                }
                            ),
                            fontSize: 12,
                            monospaced: true
                        )
                    }
                    .frame(width: 92)
                }

                if let validationError = quietTimeValidationError {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                        Text(validationError)
                            .font(.system(size: 11.5))
                    }
                    .foregroundStyle(Theme.danger)
                }

                Text("提示：免打扰起止相同或均留空表示关闭；支持跨午夜时段（如 22:30 – 07:30）。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
            }

            HStack {
                if store.isAuthenticated {
                    Button("保存提醒与免打扰偏好") {
                        saveServerNotificationPrefs()
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(quietTimeValidationError != nil)
                    .opacity(quietTimeValidationError == nil ? 1.0 : 0.45)
                }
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

    @MainActor
    static func validateNotificationTimeInputs(
        quietStart: String,
        quietEnd: String,
        allDayNotifyTime: String
    ) -> String? {
        let qs = quietStart.trimmingCharacters(in: .whitespacesAndNewlines)
        let qe = quietEnd.trimmingCharacters(in: .whitespacesAndNewlines)
        let ad = allDayNotifyTime.trimmingCharacters(in: .whitespacesAndNewlines)

        if !(qs.isEmpty && qe.isEmpty) {
            if VitalStore.normalizedHHMM(qs) == nil || VitalStore.normalizedHHMM(qe) == nil {
                return "免打扰时段需成对填写有效 HH:mm（或均留空关闭）"
            }
        }
        if VitalStore.normalizedHHMM(ad) == nil {
            return "全天提醒时间请使用 HH:mm 格式（如 09:00）"
        }
        return nil
    }

    private var quietTimeValidationError: String? {
        Self.validateNotificationTimeInputs(
            quietStart: quietStartInput,
            quietEnd: quietEndInput,
            allDayNotifyTime: allDayNotifyTimeInput
        )
    }

    private func saveServerNotificationPrefs() {
        let qs = quietStartInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let qe = quietEndInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let ad = allDayNotifyTimeInput.trimmingCharacters(in: .whitespacesAndNewlines)

        var notifDict: [String: Any] = [
            "taskRemind": notifyTaskRemind,
            "taskDue": notifyTaskDue,
        ]
        if qs.isEmpty && qe.isEmpty {
            notifDict["quietHoursStart"] = NSNull()
            notifDict["quietHoursEnd"] = NSNull()
        } else if let ns = VitalStore.normalizedHHMM(qs), let ne = VitalStore.normalizedHHMM(qe) {
            notifDict["quietHoursStart"] = ns
            notifDict["quietHoursEnd"] = ne
            quietStartInput = ns
            quietEndInput = ne
        } else {
            store.showToast("免打扰时段需成对填写有效 HH:mm（或均留空关闭）", isError: true)
            return
        }
        if let nad = VitalStore.normalizedHHMM(ad) {
            notifDict["allDayNotifyTime"] = nad
            allDayNotifyTimeInput = nad
        } else {
            store.showToast("全天提醒时间请使用 HH:mm 格式（如 09:00）", isError: true)
            return
        }
        Task {
            await store.updateUserPreferences(
                convertArchiveOnComplete: convertArchiveInput,
                notifications: notifDict
            )
            if store.toast?.isError != true {
                notificationFormDirty = false
                syncFromUser(store.session?.user, force: false)
            }
        }
    }

    private var calendarSection: some View {
        settingsCard(title: "macOS 系统日历同步（EventKit）") {
            VitalSwitchRow(
                title: "自动镜像本机未来 8 天日历日程",
                subtitle: "只读同步到 Vital，绝不修改系统日历",
                isOn: $store.calendarSyncEnabled
            )

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("权限状态：\(store.calendarAuthState.displayText)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                    Text("同步状态：\(store.calendarSyncStatus)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
                Button("立即同步") {
                    Task { await store.syncMacCalendarNow(requestPermissionIfNeeded: true, forceUpload: true) }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(!store.isAuthenticated)

                Button("系统日历权限") {
                    Task {
                        _ = await store.calendarService.openSystemCalendarPrivacySettingsEnsuringEntry()
                        store.refreshCalendarAuthState()
                    }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }

            if !store.availableCalendars.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("选择需要同步的日历源（默认排除节假日与订阅日历，避免超 200 条上限）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(store.availableCalendars) { cal in
                            let checked: Bool = {
                                if let selected = store.selectedCalendarIds {
                                    return selected.contains(cal.id)
                                }
                                return !cal.isSubscribed
                            }()
                            HStack(spacing: 6) {
                                VitalCheckbox(
                                    label: cal.title,
                                    isOn: Binding(
                                        get: { checked },
                                        set: { _ in store.toggleCalendarSelection(cal.id) }
                                    ),
                                    fontSize: 12.5
                                )
                                Text("(\(cal.sourceTitle)\(cal.isSubscribed ? " · 订阅" : ""))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.tertiary)
                                    .lineLimit(1)
                                Spacer()
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .vitalSubtleSurface(cornerRadius: 10)
            }
        }
    }

    private var updateSection: some View {
        settingsCard(title: "版本与更新") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Vital \(UpdateChecker.currentVersion)")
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
            VStack(alignment: .leading, spacing: 13) {
                content()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .vitalCard(cornerRadius: 14)
        }
    }
}
