import SwiftUI

/// Shared context-menu reschedule submenu (今天 / 明天 / 下周一 / 清除日期) reused across `TodayView` and `TodosView`.
struct VitalTaskRescheduleMenu: View {
    let task: VitalTask
    let store: VitalStore

    var body: some View {
        if task.calendarKey == nil && task.habitId == nil {
            Menu("改期") {
                Button("今天") {
                    let tz = store.userTimeZone
                    let fields = TaskSchedule.rescheduleFields(for: task, targetDay: Date(), timeZone: tz)
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                Button("明天") {
                    let tz = store.userTimeZone
                    var cal = Calendar(identifier: .gregorian)
                    cal.timeZone = tz
                    let tmr = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                    let fields = TaskSchedule.rescheduleFields(for: task, targetDay: tmr, timeZone: tz)
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                Button("下周一") {
                    let tz = store.userTimeZone
                    let mon = VitalDate.nextMonday(from: Date(), timeZone: tz)
                    let fields = TaskSchedule.rescheduleFields(for: task, targetDay: mon, timeZone: tz)
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                if task.dueAt != nil || task.startAt != nil {
                    Divider()
                    Button("清除日期") {
                        let clearFields = TaskSchedule.clearDueFields(for: task)
                        Task { _ = await store.updateTask(task, fields: clearFields, draftMode: .mergeExternalPatch) }
                    }
                }
            }
        }
    }
}
