import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var store: VitalStore

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SettingsAccountSection(store: store)
                    appearanceAndGeneralSection
                    SettingsNotificationsSection(store: store)
                    SettingsCalendarSection(store: store)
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
            store.refreshCalendarAuthState()
            Task {
                await store.refreshUserProfile()
                await store.refreshAvailableCalendars()
            }
        }
    }

    private var appearanceAndGeneralSection: some View {
        SettingsCard(title: "通用与常驻") {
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

    private var updateSection: some View {
        SettingsCard(title: "版本与更新") {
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
}

struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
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
