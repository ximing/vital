import Foundation

/// Value-type snapshot of a task's scheduling fields shared by both `TaskDetailEditor` and `QuickCreateTaskSheet`.
struct TaskScheduleState: Equatable {
    static let customRecurrenceSentinel = "__custom__"

    var hasDueDate: Bool = false
    var dueDate: Date = Date()
    var hasStartDate: Bool = false
    var startDate: Date = Date()
    var isAllDay: Bool = true
    var reminderMode: String = "none" // "none" | "due" | "offset" | "custom"
    var reminderOffsetMinutes: Int = 15
    var customReminderDate: Date = Date()
    var recurrenceKind: String = "" // "" | daily | weekly | monthly | yearly | weekdays | weekends | legal_workdays | holidays | __custom__
    var hasCustomRecurrence: Bool = false

    var hasAnyDate: Bool { hasDueDate || hasStartDate }

    static func todayDefault(timeZone: TimeZone = .current) -> TaskScheduleState {
        var cal = Calendar.current
        cal.timeZone = timeZone
        var comps = cal.dateComponents([.year, .month, .day], from: Date())
        comps.hour = 9
        comps.minute = 0
        let d = cal.date(from: comps) ?? Date()
        return TaskScheduleState(hasDueDate: true, dueDate: d, isAllDay: true)
    }
}

enum TaskSchedule {
    /// Vital server priority scale (`apps/server/src/db/schema/tasks.ts`):
    /// `0` = P0 紧急 (highest), `1` = P1 高, `2` = P2 中, `3` = P3 普通 (default).
    static let defaultTaskPriority = 3

    /// Server forbids PATCH containing both `recurrence` and `recurrenceKind` in the same payload.
    static func clearDueFields(for task: VitalTask) -> [String: Any] {
        var fields: [String: Any] = [
            "dueAt": NSNull(),
            "startAt": NSNull(),
            "reminderMode": "none",
            "reminderOffsetMinutes": NSNull(),
        ]
        if task.recurrenceKind != nil {
            fields["recurrenceKind"] = NSNull()
        } else if task.recurrence != nil {
            fields["recurrence"] = NSNull()
        }
        return fields
    }

    /// Preserves time-of-day (and proportional `startAt` offset) when rescheduling tasks to a target calendar day in `timeZone`.
    static func rescheduleFields(for task: VitalTask, targetDay: Date, timeZone: TimeZone = .current) -> [String: Any] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let targetYmd = VitalDate.ymd(targetDay, timeZone: timeZone)

        if task.isAllDay || task.dueAt == nil {
            var fields: [String: Any] = [
                "dueYmd": targetYmd,
                "isAllDay": true,
            ]
            if task.isAllDay,
               let origDue = VitalDate.parseISO(task.dueAt),
               let origStart = VitalDate.parseISO(task.startAt) {
                let origDueDay = cal.startOfDay(for: origDue)
                let targetDayStart = cal.startOfDay(for: targetDay)
                let dayDelta = cal.dateComponents([.day], from: origDueDay, to: targetDayStart).day ?? 0
                if let shiftedStart = cal.date(byAdding: .day, value: dayDelta, to: origStart) {
                    fields["startAt"] = VitalDate.formatISO(shiftedStart, timeZone: timeZone)
                } else {
                    fields["startAt"] = NSNull()
                }
            } else if task.startAt != nil {
                fields["startAt"] = NSNull()
            }
            return fields
        }
        guard let origDue = VitalDate.parseISO(task.dueAt) else {
            var fields: [String: Any] = ["dueYmd": targetYmd, "isAllDay": true]
            if task.startAt != nil { fields["startAt"] = NSNull() }
            return fields
        }
        var dayComps = cal.dateComponents([.year, .month, .day], from: targetDay)
        let timeComps = cal.dateComponents([.hour, .minute, .second], from: origDue)
        dayComps.hour = timeComps.hour
        dayComps.minute = timeComps.minute
        dayComps.second = timeComps.second
        guard let newDue = cal.date(from: dayComps) else {
            var fields: [String: Any] = ["dueYmd": targetYmd, "isAllDay": true]
            if task.startAt != nil { fields["startAt"] = NSNull() }
            return fields
        }
        var fields: [String: Any] = [
            "dueAt": VitalDate.formatISO(newDue, timeZone: timeZone),
            "isAllDay": false,
        ]
        if let origStart = VitalDate.parseISO(task.startAt) {
            let delta = newDue.timeIntervalSince(origDue)
            fields["startAt"] = VitalDate.formatISO(origStart.addingTimeInterval(delta), timeZone: timeZone)
        }
        return fields
    }

    static func rescheduleFields(for task: VitalTask, targetDay: Date, calendar: Calendar) -> [String: Any] {
        rescheduleFields(for: task, targetDay: targetDay, timeZone: calendar.timeZone)
    }
}
