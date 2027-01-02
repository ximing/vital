import SwiftUI

/// Reusable inline quick-add bar shared by `TodayView` and `TodosView` (aligned with Web's `QuickAdd`).
/// Bundles title entry with inline Schedule Popover, Priority menu, and optional AI natural-language toggle.
struct VitalTaskQuickAddBar: View {
    let store: VitalStore
    let placeholder: String
    var aiPlaceholder: String = "输入自然语言，如「明天下午三点开评审会 高优先级」…"
    var showAIToggle: Bool = false
    var defaultDueToday: Bool = true
    var targetListId: String? = nil
    var compact: Bool = false

    @State private var title: String = ""
    @State private var useAI: Bool = false
    @State private var priority: Int = TaskSchedule.defaultTaskPriority
    @State private var schedule: TaskScheduleState = TaskScheduleState()
    @State private var initializedSchedule: Bool = false
    @State private var submitting: Bool = false

    private var canShowSubmit: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || submitting
    }

    private var submitButton: some View {
        Button {
            submit()
        } label: {
            if submitting {
                ProgressView().controlSize(.mini).tint(Theme.onAccent)
            } else {
                Text("添加")
            }
        }
        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
        .disabled(submitting)
    }

    var body: some View {
        Group {
            if compact {
                // 2-row card composer for narrow Todos column (aligned with Web QuickAdd variant="card")
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: useAI ? "sparkles" : "plus.circle.fill")
                            .font(.system(size: 14.5))
                            .foregroundStyle(Theme.accent)

                        TextField(useAI ? aiPlaceholder : placeholder, text: $title)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink)
                            .onSubmit { submit() }
                    }

                    HStack(spacing: 6) {
                        if !useAI {
                            VitalTaskScheduleButton(
                                schedule: $schedule,
                                timeZone: store.userTimeZone,
                                compact: true
                            )
                            VitalPriorityMenuButton(priority: $priority, compact: true)
                        }

                        if showAIToggle {
                            VitalToggleChip(label: "AI 解析", icon: "sparkles", isOn: $useAI)
                        }

                        Spacer(minLength: 4)

                        if canShowSubmit {
                            submitButton
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: useAI ? "sparkles" : "plus.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.accent)

                    TextField(useAI ? aiPlaceholder : placeholder, text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                        .onSubmit { submit() }

                    if !useAI {
                        VitalTaskScheduleButton(
                            schedule: $schedule,
                            timeZone: store.userTimeZone,
                            compact: true
                        )
                        VitalPriorityMenuButton(priority: $priority, compact: true)
                    }

                    if showAIToggle {
                        VitalToggleChip(label: "AI 解析", icon: "sparkles", isOn: $useAI)
                    }

                    if canShowSubmit {
                        submitButton
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        }
        .vitalCard(cornerRadius: 12)
        .onAppear {
            if !initializedSchedule {
                resetSchedule()
                initializedSchedule = true
            }
        }
        .onChange(of: defaultDueToday) { _, _ in
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resetSchedule()
            }
        }
        .onChange(of: targetListId) { _, _ in
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resetSchedule()
            }
        }
        .onChange(of: store.currentDayKey) { _, _ in
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resetSchedule()
            }
        }
    }

    private func resetSchedule() {
        schedule = defaultDueToday
            ? TaskScheduleState.todayDefault(timeZone: store.userTimeZone)
            : TaskScheduleState()
    }

    private func submit() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !submitting else { return }
        submitting = true
        let gen = store.sessionGeneration
        let input = QuickTaskInput(
            title: text, useAI: useAI,
            listId: useAI ? (targetListId ?? SmartListId.today.rawValue) : targetListId,
            priority: priority, schedule: schedule
        )

        title = ""
        priority = TaskSchedule.defaultTaskPriority
        resetSchedule()

        Task {
            defer { submitting = false }
            guard store.sessionGeneration == gen else { return }
            let res = await input.submit(to: store)
            guard store.sessionGeneration == gen else { return }
            if case .failed = res, title.isEmpty {
                title = text
                priority = input.priority
                schedule = input.schedule
            }
        }
    }
}
