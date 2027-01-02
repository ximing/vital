import AppKit
import SwiftUI

struct TodayTasksColumnView: View {
    let store: VitalStore
    @State private var bucketsCache = TodayTaskBuckets.Cache()

    var body: some View {
        let _ = store.overdueBoundaryTick
        let buckets = bucketsCache.buckets(
            dashboardTasks: store.todayStore.todayTasks,
            tasksRevision: store.todayStore.todayTasksRevision,
            completedTasks: store.todayStore.todayCompletedTasks,
            completedRevision: store.todayStore.todayCompletedTasksRevision,
            timeZone: store.userTimeZone,
            dayKey: store.currentDayKey
        )
        let inspectingTaskId = store.isInspectorOpen(in: .today) ? store.todayInspectorTaskId : nil
        VStack(alignment: .leading, spacing: 14) {
            OfflineTasksBanner(store: store, maxVisible: 4, compact: false)
            if !buckets.overdue.isEmpty {
                TodayTaskGroupCard(title: "已逾期", count: buckets.overdue.count, accent: Theme.danger, items: buckets.overdue, inspectingTaskId: inspectingTaskId, store: store)
            }
            TodayTaskGroupCard(title: "今日待办", count: buckets.regular.count, accent: Theme.accent, items: buckets.regular, inspectingTaskId: inspectingTaskId, store: store)
            if !buckets.done.isEmpty {
                TodayTaskGroupCard(title: "今日已完成", count: buckets.done.count, accent: Theme.muted, items: buckets.done, inspectingTaskId: inspectingTaskId, store: store)
            }
        }
        .onAppear {
            store.visibleTodayTaskIds = buckets.orderedIds
        }
        .onChange(of: buckets.orderedIds) { _, next in
            store.visibleTodayTaskIds = next
        }
    }
}

struct TodayTaskGroupCard: View {
    let title: String
    let count: Int
    let accent: Color
    let items: [TaskDisplayItem]
    let inspectingTaskId: String?
    let store: VitalStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("\(count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(accent.opacity(0.12), in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 8)

            if items.isEmpty {
                Text("今日待办已清空，享受专注时间。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            } else {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        TodayTaskRowView(item: item, isInspecting: inspectingTaskId == item.id, store: store)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .vitalCard(cornerRadius: 14)
    }
}

struct TodayTaskRowView: View {
    let item: TaskDisplayItem
    let isInspecting: Bool
    let store: VitalStore

    var body: some View {
        let task = item.task
        let due = item.dueLabel
        let hasTrailingMeta = task.calendarKey != nil || due != nil
        HStack(spacing: 0) {
            Button {
                Task { await store.toggleTaskCompletion(task) }
            } label: {
                Image(systemName: task.status == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(task.status == .done ? Theme.accent : Theme.priorityColor(task.priority))
                    .frame(minHeight: 24)
                    .padding(.leading, 8)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.status == .done ? "标记「\(task.title)」为未完成" : "完成任务「\(task.title)」")

            Button {
                VitalMarkdownEditorRegistry.commitActiveIME()
                NSApp.keyWindow?.makeFirstResponder(nil)
                withAnimation(.easeOut(duration: 0.18)) {
                    store.openTaskInspector(task: task, in: .today)
                }
            } label: {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        if task.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.accent)
                        }
                        Text(task.title)
                            .font(.system(size: 14))
                            .strikethrough(task.status == .done)
                            .foregroundStyle(task.status == .done ? Theme.muted : Theme.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if hasTrailingMeta {
                        Spacer(minLength: 8)

                        HStack(spacing: 6) {
                            if task.calendarKey != nil {
                                HStack(spacing: 3) {
                                    Image(systemName: "calendar")
                                        .font(.system(size: 9.5, weight: .medium))
                                    Text("日历")
                                        .font(.system(size: 10.5, weight: .medium))
                                }
                                .foregroundStyle(Theme.warning)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.warningSoft, in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                                .help("系统日历镜像（只读）")
                            }
                            if let due {
                                Text(due.text)
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(due.overdue && task.status != .done ? Theme.danger : Theme.muted)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vitalHover(cornerRadius: 8, active: isInspecting)
        .contextMenu {
            Button("在右侧浮层编辑") {
                VitalMarkdownEditorRegistry.commitActiveIME()
                NSApp.keyWindow?.makeFirstResponder(nil)
                withAnimation(.easeOut(duration: 0.18)) {
                    store.openTaskInspector(task: task, in: .today)
                }
            }
            Button(task.status == .done ? "标记为未完成" : "标记为完成") {
                Task { await store.toggleTaskCompletion(task) }
            }
            if task.parentId == nil {
                Button(task.pinned ? "取消置顶" : "置顶任务") {
                    Task { _ = await store.updateTask(task, fields: ["pinned": !task.pinned], draftMode: .mergeExternalPatch) }
                }
            }
            VitalTaskRescheduleMenu(task: task, store: store)
            Button("在待办页查看") {
                VitalMarkdownEditorRegistry.commitActiveIME()
                store.closeTaskInspector()
                store.activeSection = .todos
                Task { await store.openTaskDeepLink(listId: task.listId, taskId: task.id) }
            }
            if task.habitId == nil && task.calendarKey == nil {
                Divider()
                Button("删除任务", role: .destructive) {
                    Task { await store.deleteTask(task) }
                }
            }
        }
    }
}
