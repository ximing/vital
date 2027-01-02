import SwiftUI

/// Isolated sheet view so typing in `eventTitle` never re-runs the 7×24 `ScheduleView` layout.
struct NewScheduleEventSheet: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var eventTitle: String = ""
    @State private var eventStart: Date
    @State private var eventEnd: Date
    @State private var eventAllDay: Bool
    @State private var saving: Bool = false

    init(store: VitalStore, initialStart: Date, initialAllDay: Bool) {
        self.store = store
        self._eventStart = State(initialValue: initialStart)
        self._eventEnd = State(initialValue: initialStart.addingTimeInterval(3600))
        self._eventAllDay = State(initialValue: initialAllDay)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建日程")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)

            VitalTextField(placeholder: "日程标题", text: $eventTitle, autoFocus: true) {
                submit()
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("开始时间")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    VitalDateField(placeholder: "开始时间", date: $eventStart, isAllDay: eventAllDay, timeZone: store.userTimeZone)
                        .onChange(of: eventStart) { _, next in
                            if eventEnd <= next {
                                eventEnd = next.addingTimeInterval(3600)
                            }
                        }
                }
                .frame(maxWidth: .infinity)

                if !eventAllDay {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("结束时间")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                        VitalDateField(placeholder: "结束时间", date: $eventEnd, isAllDay: false, timeZone: store.userTimeZone)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            VitalCheckbox(label: "全天日程", isOn: $eventAllDay)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button("创建") { submit() }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(saving || eventTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(Theme.surface)
    }

    private func submit() {
        let t = eventTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            let finalEnd = max(eventEnd, eventStart.addingTimeInterval(900))
            let res = await store.createTaskQuickWithResult(
                title: t,
                dueYmd: eventAllDay ? VitalDate.ymd(eventStart, timeZone: store.userTimeZone) : nil,
                dueAt: eventAllDay ? nil : finalEnd,
                startAt: eventAllDay ? nil : eventStart,
                isAllDay: eventAllDay
            )
            switch res {
            case .created, .queuedOffline:
                dismiss()
            case .failed:
                break
            }
        }
    }
}
