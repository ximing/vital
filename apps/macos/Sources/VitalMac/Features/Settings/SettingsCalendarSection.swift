import SwiftUI

struct SettingsCalendarSection: View {
    let store: VitalStore

    var body: some View {
        SettingsCard(title: "macOS 系统日历同步（EventKit）") {
            VitalSwitchRow(
                title: "自动镜像本机未来 8 天日历日程",
                subtitle: "仅当前账号生效。只读同步到 Vital，绝不修改系统日历",
                isOn: Binding(get: { store.calendarSyncEnabled }, set: { store.setCalendarSyncEnabled($0) })
            )
            .disabled(!store.isAuthenticated)
            .opacity(store.isAuthenticated ? 1.0 : 0.5)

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
                    store.requestCalendarSync()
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
                if let selected = store.selectedCalendarIds, !selected.isSubset(of: store.availableCalendars.map(\.id)) {
                    Text("部分已选日历源不可用，已暂停同步。移除失效来源后，本机独有的对应镜像待办将在同步时移除。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.warning)
                    Button("移除失效来源", role: .destructive) {
                        store.setCalendarSelection(selected.intersection(store.availableCalendars.map(\.id)))
                    }
                }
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
}

/// Offline sync queue summary and expandable operation list rendered inside `SettingsAccountSection`.
struct SettingsOfflineQueueSummary: View {
    let store: VitalStore
    @State private var showOfflineQueueList: Bool = false

    var body: some View {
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
                    .disabled(store.flushingOfflineQueue || !store.offlineQueue.contains { $0.requiresReview != true })
                }
                if store.offlineQueue.contains(where: { $0.requiresReview == true }) {
                    Text("有操作已暂停补传，请展开明细查看原因。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                }
                if showOfflineQueueList {
                    VStack(spacing: 6) {
                        ForEach(store.offlineQueue) { op in
                            OfflineOperationRow(store: store, operation: op)
                        }
                    }
                }
            }
        }
    }
}
