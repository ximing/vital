import SwiftUI

struct SettingsAccountSection: View {
    let store: VitalStore
    @State private var displayNameInput: String = ""
    @State private var weekStartsOnInput: Int = 1
    @State private var profileFormDirty: Bool = false

    private var wsStateText: String {
        switch store.wsState {
        case .connected: return "WebSocket 已连接（自动心跳保活）"
        case .connecting: return "连接中…"
        case .disconnected: return "离线 / 自动重连中"
        }
    }

    private func syncFromUser(_ user: UserProfile?, force: Bool = false) {
        guard let user else { return }
        if force || !profileFormDirty {
            displayNameInput = user.displayName
            weekStartsOnInput = user.weekStartsOn
        }
    }

    var body: some View {
        SettingsCard(title: "账号与连接") {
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
                            let ok = await store.updateUserPreferences(
                                displayName: cleanName.isEmpty ? nil : cleanName,
                                weekStartsOn: weekStartsOnInput
                            )
                            if ok {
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

                SettingsOfflineQueueSummary(store: store)
            } else {
                Text("尚未登录，请在主窗口完成统一账号、邮箱或扫码登录。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            }
        }
        .onAppear {
            profileFormDirty = false
            syncFromUser(store.session?.user, force: true)
        }
        .onChange(of: store.session?.user) { oldUser, next in
            if oldUser?.id != next?.id {
                profileFormDirty = false
                syncFromUser(next, force: true)
            } else if !profileFormDirty {
                syncFromUser(next, force: false)
            }
        }
    }
}
