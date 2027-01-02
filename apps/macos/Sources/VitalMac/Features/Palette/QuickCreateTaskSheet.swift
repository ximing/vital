import AppKit
import SwiftUI

/// `⌘N` Quick Create Task modal aligned with Vital Web's lightweight floating card (`QuickCreateOverlay` + `QuickAdd`).
struct QuickCreateTaskSheet: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var showNotes: Bool = false
    @State private var useAI: Bool = false
    @State private var priority: Int = TaskSchedule.defaultTaskPriority
    @State private var schedule: TaskScheduleState = TaskScheduleState.todayDefault()
    @State private var targetListId: String = ""
    @State private var saving: Bool = false
    @FocusState private var titleFocused: Bool

    private var listOptions: [VitalMenuOption<String>] {
        let base = store.lists.map {
            VitalMenuOption(value: $0.id, label: $0.name, icon: $0.kind == "inbox" ? "tray" : "list.bullet")
        }
        return base.isEmpty ? [VitalMenuOption(value: "", label: "默认清单", icon: "tray")] : base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Clean borderless primary input + optional collapsible notes
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: useAI ? "sparkles" : "plus.circle.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.top, 2)

                    TextField(
                        useAI ? "输入自然语言，例如「周五下午 3 点提交季度汇报 紧急」…" : "准备做什么？",
                        text: $title
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .focused($titleFocused)
                    .onSubmit { submit() }
                }

                if !useAI && showNotes {
                    NativeTextEditor(
                        text: $notes,
                        fontSize: 13,
                        placeholder: "补充备注或参考链接（可选，⌘↵ 创建）…",
                        onCommit: { submit() }
                    )
                    .frame(height: 88)
                    .padding(6)
                    .vitalSubtleSurface(cornerRadius: 10)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            // 2. Single compact icon tool strip (Schedule Popover + Priority + List + Notes toggle | AI toggle)
            HStack(spacing: 6) {
                if !useAI {
                    VitalTaskScheduleButton(
                        schedule: $schedule,
                        timeZone: store.userTimeZone,
                        compact: true
                    )

                    VitalPriorityMenuButton(priority: $priority, compact: true)
                }

                VitalCompactListMenu(
                    options: listOptions,
                    selection: $targetListId,
                    placeholder: "默认清单",
                    maxWidth: 136
                )

                if !useAI {
                    let hasNotes = showNotes || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            showNotes.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: hasNotes ? "doc.text.fill" : "doc.text")
                                .font(.system(size: 11.5))
                            Text("备注")
                                .font(.system(size: 11.5, weight: hasNotes ? .semibold : .medium))
                        }
                        .foregroundStyle(hasNotes ? Theme.accent : Theme.muted)
                        .padding(.horizontal, 8)
                        .frame(height: 27)
                        .background(hasNotes ? Theme.selected : Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(hasNotes ? Theme.accent.opacity(0.35) : .clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showNotes ? "收起备注" : "添加备注")
                }

                Spacer(minLength: 4)

                VitalToggleChip(label: "AI 解析", icon: "sparkles", isOn: $useAI)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            VitalDivider(style: .subtle)

            // 3. Minimal keyboard-hint footer bar
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    keyCap(showNotes && !useAI ? "⌘↵" : "↵")
                    Text("创建")
                }
                HStack(spacing: 4) {
                    keyCap("Esc")
                    Text("关闭")
                }
                if useAI {
                    Text("✦ 自然语言自动识别时间与优先级")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button {
                    submit()
                } label: {
                    if saving {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Text("创建")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.surface)
        }
        .frame(width: 510)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            schedule = TaskScheduleState.todayDefault(timeZone: store.userTimeZone)
            if store.activeSection == .todos && !store.selectedListId.hasPrefix("smart:") {
                targetListId = store.selectedListId
            } else {
                targetListId = store.defaultInboxListUUID() ?? ""
            }
            DispatchQueue.main.async { titleFocused = true }
        }
    }

    private func keyCap(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
    }

    private func submit() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !saving else { return }
        saving = true
        let gen = store.sessionGeneration
        let input = QuickTaskInput(
            title: text, useAI: useAI,
            listId: targetListId.isEmpty ? nil : targetListId,
            priority: priority, schedule: schedule, notes: notes
        )
        Task {
            defer { saving = false }
            guard store.sessionGeneration == gen else { return }
            let res = await input.submit(to: store)
            guard store.sessionGeneration == gen else { return }
            switch res {
            case .created, .queuedOffline:
                dismiss()
            case .failed:
                break
            }
        }
    }
}
