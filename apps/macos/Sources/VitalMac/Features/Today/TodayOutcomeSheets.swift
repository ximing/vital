import SwiftUI

struct NewOutcomeSheet: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var saving: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建线程")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)
            VitalTextField(placeholder: "线程名称（如：macOS 原生版发布、年度健康计划）", text: $name, autoFocus: true, onSubmit: submit)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button("创建", action: submit)
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func submit() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            if await store.createOutcome(name: clean) != nil {
                dismiss()
            }
        }
    }
}

struct OutcomeDetailSheet: View {
    let detail: OutcomeDetail
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: Bool = false
    @State private var renameText: String = ""
    @State private var busy: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if renaming {
                        HStack(spacing: 8) {
                            VitalTextField(placeholder: "线程名称", text: $renameText, autoFocus: true) {
                                commitRename()
                            }
                            Button("保存") { commitRename() }
                                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                                .disabled(busy || renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                            Button("取消") { renaming = false }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text(detail.outcome.name)
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(Theme.ink)
                            if detail.outcome.status != "open" {
                                Text("已关闭")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Theme.surfaceSubtle, in: Capsule())
                            }
                        }
                    }
                    if let next = detail.outcome.agentHeadline ?? detail.outcome.ruleNextStep {
                        Text(next)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                    }
                }
                Spacer()
                if !renaming {
                    Button("重命名") {
                        renameText = detail.outcome.name
                        renaming = true
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(busy)

                    if detail.outcome.status == "open" {
                        Button("关闭线程") {
                            busy = true
                            Task {
                                defer { busy = false }
                                _ = await store.closeOutcome(id: detail.outcome.id)
                            }
                        }
                        .buttonStyle(VitalDangerButtonStyle(compact: true))
                        .disabled(busy)
                    } else {
                        Button("重新打开") {
                            busy = true
                            Task {
                                defer { busy = false }
                                _ = await store.reopenOutcome(id: detail.outcome.id)
                            }
                        }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                        .disabled(busy)
                    }
                }
                Button("完成") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("关联任务（\(detail.tasks.count)）")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 8)
                        if detail.tasks.isEmpty {
                            Text("暂无关联任务")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.tertiary)
                                .padding(.horizontal, 8)
                        } else {
                            VStack(spacing: 2) {
                                ForEach(detail.tasks) { task in
                                    HStack(spacing: 8) {
                                        Button {
                                            Task {
                                                await store.toggleTaskCompletion(task)
                                                await store.openOutcomeDetail(detail.outcome.id, onlyIfOpen: true)
                                            }
                                        } label: {
                                            Image(systemName: task.status == .done ? "checkmark.circle.fill" : (task.status == .canceled ? "xmark.circle" : "circle"))
                                                .foregroundStyle(task.status == .done ? Theme.accent : (task.status == .canceled ? Theme.tertiary : Theme.priorityColor(task.priority)))
                                                .padding(.leading, 8)
                                                .padding(.vertical, 6)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(
                                            task.status == .done
                                                ? "标记「\(task.title)」为未完成"
                                                : (task.status == .canceled ? "重新打开「\(task.title)」" : "完成任务「\(task.title)」")
                                        )

                                        Button {
                                            store.selectedOutcomeDetail = nil
                                            dismiss()
                                            store.openTaskInspector(task: task, in: .today)
                                        } label: {
                                            HStack {
                                                Text(task.title)
                                                    .font(.system(size: 13.5))
                                                    .strikethrough(task.status == .done || task.status == .canceled)
                                                    .foregroundStyle((task.status == .done || task.status == .canceled) ? Theme.muted : Theme.ink)
                                                    .lineLimit(1)
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(Theme.tertiary)
                                            }
                                            .padding(.trailing, 8)
                                            .padding(.vertical, 6)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .vitalHover(cornerRadius: 8)
                                }
                            }
                        }
                    }

                    if !detail.habits.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("关联习惯（\(detail.habits.count)）")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 8)
                            VStack(spacing: 2) {
                                ForEach(detail.habits) { habit in
                                    let target = habit.effectiveTarget
                                    let done = habit.todayDone >= target
                                    HStack(spacing: 8) {
                                        Button {
                                            Task {
                                                await store.tickHabit(habit)
                                                await store.openOutcomeDetail(detail.outcome.id, onlyIfOpen: true)
                                            }
                                        } label: {
                                            Image(systemName: done ? "checkmark.circle.fill" : "plus.circle")
                                                .foregroundStyle(done ? Theme.accent : Theme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(done ? "习惯「\(habit.name)」今日已达标" : "习惯「\(habit.name)」今日打卡")
                                        .disabled(!habit.active || done)

                                        Text(habit.name)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(habit.active ? Theme.ink : Theme.muted)
                                        Spacer()
                                        Text("\(habit.todayDone)/\(target)")
                                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                                            .foregroundStyle(done ? Theme.accent : Theme.muted)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .vitalHover(cornerRadius: 8)
                                }
                            }
                        }
                    }

                    if !detail.materials.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("关联收集资料（\(detail.materials.count)）")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 8)
                            VStack(spacing: 2) {
                                ForEach(detail.materials) { mat in
                                    Button {
                                        store.selectedOutcomeDetail = nil
                                        dismiss()
                                        Task { await store.openInboxItemDeepLink(itemId: mat.id) }
                                    } label: {
                                        HStack(alignment: .top, spacing: 8) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(mat.title)
                                                    .font(.system(size: 13.5, weight: .medium))
                                                    .foregroundStyle(Theme.ink)
                                                    .lineLimit(1)
                                                if let ex = mat.excerpt, !ex.isEmpty {
                                                    Text(ex)
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(Theme.muted)
                                                        .lineLimit(2)
                                                }
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(Theme.tertiary)
                                                .padding(.top, 3)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .vitalHover(cornerRadius: 8)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 20)
            }
        }
        .frame(width: 560, height: 480)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func commitRename() {
        let clean = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            if await store.renameOutcome(id: detail.outcome.id, name: clean) {
                renaming = false
            }
        }
    }
}

extension OutcomeDetail: Identifiable {
    var id: String { outcome.id }
}
