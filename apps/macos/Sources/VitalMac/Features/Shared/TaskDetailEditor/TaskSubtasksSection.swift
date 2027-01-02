import AppKit
import SwiftUI

/// Subtasks checklist and quick-add row inside `TaskDetailEditor`.
struct TaskSubtasksSection: View {
    let task: VitalTask
    let store: VitalStore
    let isCalendarMirror: Bool
    let onSelectTask: ((String) -> Void)?

    @State private var newSubtaskTitle: String = ""

    private var subtasks: [VitalTask] {
        var map: [String: VitalTask] = [:]
        for item in store.tasks where item.parentId == task.id && item.deletedAt == nil {
            map[item.id] = item
        }
        for item in store.todayInspectorTasks.values where item.parentId == task.id && item.deletedAt == nil {
            if let existing = map[item.id] {
                if item.updatedAt >= existing.updatedAt { map[item.id] = item }
            } else {
                map[item.id] = item
            }
        }
        return map.values.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.createdAt < rhs.createdAt
        }
    }

    var body: some View {
        let canCreateSubtasks = !isCalendarMirror
        let currentSubtasks = subtasks
        if canCreateSubtasks || !currentSubtasks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("子任务")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    if !currentSubtasks.isEmpty {
                        let doneCount = currentSubtasks.filter { $0.status == .done }.count
                        Text("\(doneCount)/\(currentSubtasks.count)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.selected, in: Capsule())
                    }
                    Spacer()
                }

                if !currentSubtasks.isEmpty {
                    VStack(spacing: 2) {
                        ForEach(currentSubtasks) { sub in
                            HStack(spacing: 8) {
                                Button {
                                    Task { await store.toggleTaskCompletion(sub) }
                                } label: {
                                    Image(systemName: sub.status == .done ? "checkmark.circle.fill" : (sub.status == .canceled ? "xmark.circle" : "circle"))
                                        .font(.system(size: 14))
                                        .foregroundStyle(sub.status == .done ? Theme.accent : (sub.status == .canceled ? Theme.tertiary : Theme.muted))
                                        .padding(.leading, 8)
                                        .padding(.vertical, 7)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    sub.status == .done
                                        ? "标记子任务「\(sub.title)」为未完成"
                                        : (sub.status == .canceled ? "重新打开子任务「\(sub.title)」" : "完成子任务「\(sub.title)」")
                                )
                                Button {
                                    DocumentSaveCoordinator.commitActiveIME(resignFirstResponder: true)
                                    if let onSelectTask {
                                        onSelectTask(sub.id)
                                    } else {
                                        store.selectTask(sub.id)
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(sub.title)
                                            .font(.system(size: 13))
                                            .strikethrough(sub.status == .done || sub.status == .canceled)
                                            .foregroundStyle((sub.status == .done || sub.status == .canceled) ? Theme.muted : Theme.ink)
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Theme.tertiary)
                                    }
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    Task { await store.deleteTask(sub) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.tertiary)
                                        .padding(.trailing, 8)
                                        .padding(.vertical, 7)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("删除子任务")
                            }
                            .vitalHover(cornerRadius: 7)
                        }
                    }
                }

                if canCreateSubtasks {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.accent.opacity(0.85))
                        TextField("添加子任务…", text: $newSubtaskTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink)
                            .onSubmit { addSubtask() }
                        if !newSubtaskTitle.trimmingCharacters(in: .whitespaces).isEmpty {
                            Button("添加") { addSubtask() }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .vitalSubtleSurface(cornerRadius: 9)
                }
            }
            .padding(.top, 10)
        }
    }

    private func addSubtask() {
        guard task.parentId == nil && !isCalendarMirror else { return }
        let text = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        newSubtaskTitle = ""
        Task {
            _ = await store.createTaskQuick(title: text, listId: task.listId, parentId: task.id)
        }
    }
}
