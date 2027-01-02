import Foundation

/// Snapshot values before suspending, so edits in either quick-add form belong
/// to the next submission. The offline intent keeps the resulting wire fields.
struct QuickTaskInput {
    let title: String
    let useAI: Bool
    let listId: String?
    let priority: Int
    let schedule: TaskScheduleState
    var notes: String = ""

    @MainActor
    func submit(to store: VitalStore) async -> QuickTaskCreateResult {
        let due = !useAI && schedule.hasDueDate
        let reminder = due && schedule.reminderMode != "none" ? schedule.reminderMode : nil
        return await store.createTaskQuickWithResult(
            title: title,
            useAI: useAI,
            listId: listId,
            dueYmd: due && schedule.isAllDay ? VitalDate.ymd(schedule.dueDate, timeZone: store.userTimeZone) : nil,
            dueAt: due && !schedule.isAllDay ? schedule.dueDate : nil,
            startAt: !useAI && schedule.hasStartDate ? schedule.startDate : nil,
            isAllDay: schedule.isAllDay,
            priority: priority,
            notes: useAI ? "" : notes,
            reminderMode: reminder,
            reminderOffsetMinutes: reminder == "offset" ? schedule.reminderOffsetMinutes : nil,
            reminderAt: reminder == "custom" ? schedule.customReminderDate : nil,
            recurrenceKind: due && !schedule.recurrenceKind.isEmpty ? schedule.recurrenceKind : nil
        )
    }
}
