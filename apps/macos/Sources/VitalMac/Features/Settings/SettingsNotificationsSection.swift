import SwiftUI

struct SettingsNotificationsSection: View {
    @Bindable var store: VitalStore
    @State private var notifyTaskRemind: Bool = true
    @State private var notifyTaskDue: Bool = true
    @State private var quietStartInput: String = ""
    @State private var quietEndInput: String = ""
    @State private var allDayNotifyTimeInput: String = "09:00"
    @State private var convertArchiveInput: Bool = false
    @State private var notificationFormDirty: Bool = false

    private var quietTimeValidationError: String? {
        SettingsView.validateNotificationTimeInputs(
            quietStart: quietStartInput,
            quietEnd: quietEndInput,
            allDayNotifyTime: allDayNotifyTimeInput
        )
    }

    private func syncFromUser(_ user: UserProfile?, force: Bool = false) {
        guard let user else { return }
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
        SettingsCard(title: "提醒与悬浮强提醒") {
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
        .onAppear {
            notificationFormDirty = false
            syncFromUser(store.session?.user, force: true)
        }
        .onChange(of: store.session?.user) { oldUser, next in
            if oldUser?.id != next?.id {
                notificationFormDirty = false
                syncFromUser(next, force: true)
            } else if !notificationFormDirty {
                syncFromUser(next, force: false)
            }
        }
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
            let ok = await store.updateUserPreferences(
                convertArchiveOnComplete: convertArchiveInput,
                notifications: notifDict
            )
            if ok {
                notificationFormDirty = false
                syncFromUser(store.session?.user, force: false)
            }
        }
    }
}
