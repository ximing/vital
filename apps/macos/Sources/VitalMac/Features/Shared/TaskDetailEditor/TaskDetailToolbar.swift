import AppKit
import SwiftUI

/// Top toolbar, conflict banner, and subtask parent breadcrumb for `TaskDetailEditor`.
struct TaskDetailToolbar: View {
    let task: VitalTask
    let store: VitalStore
    @Binding var form: TaskDetailFormState
    let scheduleBinding: Binding<TaskScheduleState>
    let saveCoordinator: DocumentSaveCoordinator
    let isCalendarMirror: Bool
    let isHabitInstance: Bool
    let onSelectTask: ((String) -> Void)?
    let onOpenInTodos: (() -> Void)?
    let onClose: (() -> Void)?
    let onFieldEdited: () -> Void
    let onToggleCompletion: () -> Void
    let onSaveExplicit: () -> Void
    let onForceOverrideSave: () -> Void
    let onReloadLatest: () -> Void
    let onQuickReschedule: (Int) -> Void

    private var listMenuOptions: [VitalMenuOption<String>] {
        store.lists.map {
            VitalMenuOption(value: $0.id, label: $0.name, icon: $0.kind == "inbox" ? "tray" : "list.bullet")
        }
    }

    private var parentTaskTitle: String? {
        guard let pid = task.parentId else { return nil }
        return store.cachedTask(id: pid)?.title
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button(action: onToggleCompletion) {
                    ZStack {
                        if task.status == .done {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 20, height: 20)
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Theme.onAccent)
                        } else if task.status == .canceled {
                            Circle()
                                .fill(Theme.surfaceMuted)
                                .frame(width: 20, height: 20)
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                        } else {
                            Circle()
                                .strokeBorder(
                                    Theme.isElevatedPriority(form.priority) ? Theme.priorityColor(form.priority) : Theme.tertiary,
                                    lineWidth: 1.6
                                )
                                .frame(width: 20, height: 20)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .vitalHover(cornerRadius: 8)
                }
                .buttonStyle(.plain)
                .disabled(saveCoordinator.saving)
                .help(task.status == .done ? "重新打开任务" : (task.status == .canceled ? "重新打开已取消的任务" : "完成任务"))
                .accessibilityLabel(task.status == .done ? "重新打开任务" : (task.status == .canceled ? "重新打开已取消的任务" : "完成任务"))

                VitalTaskScheduleButton(
                    schedule: scheduleBinding,
                    isDone: task.status == .done,
                    timeZone: store.userTimeZone,
                    disabled: isCalendarMirror || isHabitInstance,
                    onCommit: onFieldEdited
                )

                if saveCoordinator.recoveredDraft {
                    HStack(spacing: 4) {
                        Circle().fill(Theme.warning).frame(width: 6, height: 6)
                        Text("已恢复草稿")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.warning)
                    }
                } else if saveCoordinator.saving {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini).tint(Theme.accent)
                        Text("保存中")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                } else if saveCoordinator.dirty {
                    Button(action: onSaveExplicit) {
                        HStack(spacing: 4) {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            Text("保存")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(Theme.selected, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(form.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("立即保存 (⌘↵)")
                }

                Spacer(minLength: 4)

                if task.parentId == nil && task.status != .done {
                    Button {
                        form.pinned.toggle()
                        onFieldEdited()
                    } label: {
                        Image(systemName: form.pinned ? "pin.fill" : "pin")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(form.pinned ? Theme.accent : Theme.muted)
                            .frame(width: 28, height: 28)
                            .vitalHover(cornerRadius: 8, active: form.pinned)
                    }
                    .buttonStyle(.plain)
                    .help(form.pinned ? "取消置顶" : "置顶任务")
                }

                VitalPriorityMenuButton(priority: $form.priority, compact: true)
                    .onChange(of: form.priority) { _, _ in onFieldEdited() }

                if task.parentId == nil {
                    VitalCompactListMenu(
                        options: listMenuOptions,
                        selection: $form.listId,
                        placeholder: "选择清单",
                        fallbackLabel: "已归档清单",
                        maxWidth: 108
                    )
                    .disabled(isHabitInstance)
                    .opacity(isHabitInstance ? 0.55 : 1.0)
                    .help(isHabitInstance ? "习惯实例所属清单由习惯模板决定" : "移动任务所属清单")
                    .onChange(of: form.listId) { _, _ in onFieldEdited() }
                }

                moreMenu

                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .vitalHover(cornerRadius: 8)
                    }
                    .buttonStyle(.plain)
                    .help("关闭详情 (Esc)")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background {
                // Keep ⌘↵ always bound cleanly even when toolbar save pill is hidden
                Button("") {
                    saveCoordinator.commitActiveIME(resignFirstResponder: true)
                    onSaveExplicit()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saveCoordinator.saving || form.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(0)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }

            if let conflict = store.taskConflict(for: task.id) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text("版本冲突：\(conflict)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.danger)
                    Spacer()
                    Button("拉取最新", action: onReloadLatest)
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .disabled(saveCoordinator.saving)
                    Button("覆盖保存", action: onForceOverrideSave)
                        .buttonStyle(VitalDangerButtonStyle(compact: true))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Theme.dangerSoft)
            }

            // Subtask parent breadcrumb right under the toolbar (Web & HarmonyOS style)
            if let parentId = task.parentId {
                HStack(spacing: 6) {
                    Button {
                        saveCoordinator.commitActiveIME(resignFirstResponder: true)
                        if let onSelectTask {
                            onSelectTask(parentId)
                        } else if store.tasks.contains(where: { $0.id == parentId }) {
                            store.selectTask(parentId)
                        } else {
                            Task { await store.openTaskDeepLink(listId: task.listId, taskId: parentId) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(parentTaskTitle ?? "返回所属父任务")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Theme.selected, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button(action: onSaveExplicit) {
                Label("立即保存 (⌘↵)", systemImage: "square.and.arrow.down")
            }
            .disabled(saveCoordinator.saving || form.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Divider()

            Button(action: onToggleCompletion) {
                Label(
                    task.status == .done ? "重新打开任务" : (task.status == .canceled ? "重新打开为待办" : "标记为完成"),
                    systemImage: task.status == .done ? "arrow.uturn.backward.circle" : "checkmark.circle"
                )
            }
            .disabled(saveCoordinator.saving)

            if task.status != .done {
                if form.status == .doing {
                    Button {
                        form.status = .todo
                        onFieldEdited()
                    } label: {
                        Label("标为待办", systemImage: "circle")
                    }
                } else {
                    Button {
                        form.status = .doing
                        onFieldEdited()
                    } label: {
                        Label("标为进行中", systemImage: "play.circle")
                    }
                }
                if form.status != .canceled {
                    Button {
                        form.status = .canceled
                        if form.delegable { form.delegable = false }
                        onFieldEdited()
                    } label: {
                        Label("取消任务", systemImage: "xmark.circle")
                    }
                }
            }

            if !isCalendarMirror && !isHabitInstance {
                Divider()
                Button {
                    onQuickReschedule(0)
                } label: {
                    Label("安排到今天", systemImage: "sun.max")
                }
                Button {
                    onQuickReschedule(1)
                } label: {
                    Label("安排到明天", systemImage: "sunrise")
                }
                if form.hasDueDate || form.hasStartDate {
                    Button {
                        form.clearDates()
                        onFieldEdited()
                    } label: {
                        Label("清除日期", systemImage: "calendar.badge.minus")
                    }
                }
            }

            if isHabitInstance {
                Divider()
                Button {
                    saveCoordinator.commitActiveIME(resignFirstResponder: true)
                    store.closeTaskInspector()
                    store.activeSection = .habits
                    Task { await store.refreshHabits() }
                } label: {
                    Label("前往习惯页", systemImage: "repeat.circle")
                }
            }

            if let onOpenInTodos {
                Divider()
                Button(action: onOpenInTodos) {
                    Label("在待办页查看", systemImage: "arrow.up.right.square")
                }
            }

            if !isHabitInstance && !isCalendarMirror {
                Divider()

                Button(role: .destructive) {
                    Task { await store.deleteTask(task) }
                } label: {
                    Label("删除任务", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .fixedSize()
        .vitalHover(cornerRadius: 8)
        .help("更多任务操作")
    }
}
