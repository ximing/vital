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

/// Pure snapshot of `TaskDetailEditor` form fields for deterministic PATCH diff generation.
struct TaskEditorDiffInput: Equatable, Sendable {
    var title: String
    var notes: String
    var status: TaskStatus
    var priority: Int
    var pinned: Bool
    var delegable: Bool
    var isMilestone: Bool
    var estimateMinutes: Int
    var listId: String
    var outcomeId: String
    var selectedTagIds: Set<String>
    var hasDueDate: Bool
    var dueDate: Date
    var hasStartDate: Bool
    var startDate: Date
    var isAllDay: Bool
    var reminderMode: String
    var reminderOffsetMinutes: Int
    var customReminderDate: Date
    var recurrenceKind: String
}

enum TaskDiffBuilder {
    /// Computes ONLY the fields that actually differ from `task` so concurrent edits on unrelated fields
    /// and sequential self-saves never diff against a stale SwiftUI value snapshot.
    static func diffFields(
        from input: TaskEditorDiffInput,
        against task: VitalTask,
        timeZone: TimeZone = .current
    ) -> [String: Any] {
        let baseline = task
        var fields: [String: Any] = [:]
        let isCalendarMirror = (baseline.calendarKey != nil)
        let cleanTitle = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isCalendarMirror && !cleanTitle.isEmpty && cleanTitle != baseline.title {
            fields["title"] = cleanTitle
        }
        if input.notes != baseline.notes { fields["notes"] = input.notes }
        if baseline.status != .done && input.status != baseline.status {
            fields["status"] = input.status.rawValue
        }
        if input.priority != baseline.priority { fields["priority"] = input.priority }
        if baseline.parentId == nil && input.pinned != baseline.pinned {
            fields["pinned"] = input.pinned
        }
        let effectiveDelegable = (baseline.status == .done)
            ? (baseline.delegable ?? false)
            : ((baseline.status == .canceled || input.status == .canceled) ? false : input.delegable)
        let effectiveMilestone = input.outcomeId.isEmpty ? false : input.isMilestone
        let effectiveReminder = input.hasDueDate ? input.reminderMode : "none"
        let effectiveRecurrence = input.hasDueDate ? input.recurrenceKind : ""

        if effectiveDelegable != (baseline.delegable ?? false) {
            fields["delegable"] = effectiveDelegable
        }
        if effectiveMilestone != (baseline.isMilestone ?? false) {
            fields["isMilestone"] = effectiveMilestone
        }
        let origEst = baseline.estimateMinutes ?? 0
        if input.estimateMinutes != origEst {
            fields["estimateMinutes"] = input.estimateMinutes > 0 ? input.estimateMinutes : NSNull()
        }
        if baseline.parentId == nil
            && !input.listId.isEmpty
            && !input.listId.hasPrefix("smart:")
            && input.listId != baseline.listId {
            fields["listId"] = input.listId
        }
        if input.outcomeId != (baseline.outcomeId ?? "") {
            fields["outcomeId"] = input.outcomeId.isEmpty ? NSNull() : input.outcomeId
        }
        if Set(baseline.tagIds) != input.selectedTagIds {
            fields["tagIds"] = Array(input.selectedTagIds)
        }

        let origHasDue = (baseline.dueAt != nil)
        let origDueDate = VitalDate.parseISO(baseline.dueAt)
        let dueChanged: Bool = {
            if input.hasDueDate != origHasDue { return true }
            if !input.hasDueDate { return false }
            if input.isAllDay != baseline.isAllDay { return true }
            guard let origDueDate else { return true }
            if input.isAllDay {
                return VitalDate.ymd(input.dueDate, timeZone: timeZone) != VitalDate.ymd(origDueDate, timeZone: timeZone)
            }
            return !VitalDate.sameMinute(input.dueDate, origDueDate, timeZone: timeZone)
        }()

        let customSentinel = TaskScheduleState.customRecurrenceSentinel
        let origRecurrenceToken = baseline.recurrenceKind ?? (baseline.recurrence != nil ? customSentinel : "")
        if input.hasDueDate && effectiveRecurrence != origRecurrenceToken {
            if effectiveRecurrence.isEmpty {
                // Server forbids sending both `recurrence` and `recurrenceKind`; clear whichever is currently set.
                if baseline.recurrenceKind != nil {
                    fields["recurrenceKind"] = NSNull()
                } else if baseline.recurrence != nil {
                    fields["recurrence"] = NSNull()
                }
            } else if effectiveRecurrence != customSentinel {
                fields["recurrenceKind"] = effectiveRecurrence
            }
        }

        let origReminder = baseline.reminderMode ?? "none"
        let origOffset = baseline.reminderOffsetMinutes ?? 15
        let origCustomAt = VitalDate.parseISO(baseline.reminderAt)
        let customReminderChanged: Bool = {
            guard effectiveReminder == "custom" else { return false }
            guard let origCustomAt else { return true }
            return !VitalDate.sameMinute(input.customReminderDate, origCustomAt, timeZone: timeZone)
        }()
        if input.hasDueDate && (
            effectiveReminder != origReminder
            || (effectiveReminder == "offset" && input.reminderOffsetMinutes != origOffset)
            || customReminderChanged
        ) {
            fields["reminderMode"] = effectiveReminder
            if effectiveReminder == "offset" {
                fields["reminderOffsetMinutes"] = input.reminderOffsetMinutes
                fields["reminderAt"] = NSNull()
            } else if effectiveReminder == "custom" {
                fields["reminderAt"] = VitalDate.formatISO(input.customReminderDate, timeZone: timeZone)
                fields["reminderOffsetMinutes"] = NSNull()
            } else {
                fields["reminderOffsetMinutes"] = NSNull()
                fields["reminderAt"] = NSNull()
            }
        }

        // Independent `isAllDay` check so start-only tasks (`hasStartDate && !hasDueDate`) can toggle all-day cleanly!
        let allDayChanged = (input.hasDueDate || input.hasStartDate) && (input.isAllDay != baseline.isAllDay)
        if allDayChanged {
            fields["isAllDay"] = input.isAllDay
        }

        if dueChanged {
            if input.hasDueDate {
                fields["isAllDay"] = input.isAllDay
                if input.isAllDay {
                    fields["dueYmd"] = VitalDate.ymd(input.dueDate, timeZone: timeZone)
                } else {
                    fields["dueAt"] = VitalDate.formatISO(input.dueDate, timeZone: timeZone)
                }
            } else {
                for (k, v) in TaskSchedule.clearDueFields(for: baseline) {
                    if k == "startAt" && input.hasStartDate { continue }
                    fields[k] = v
                }
            }
        }

        let origHasStart = (baseline.startAt != nil)
        let origStartDate = VitalDate.parseISO(baseline.startAt)
        let startChanged: Bool = {
            if input.hasStartDate != origHasStart { return true }
            if !input.hasStartDate { return false }
            if allDayChanged { return true }
            guard let origStartDate else { return true }
            if input.isAllDay {
                return VitalDate.ymd(input.startDate, timeZone: timeZone) != VitalDate.ymd(origStartDate, timeZone: timeZone)
            }
            return !VitalDate.sameMinute(input.startDate, origStartDate, timeZone: timeZone)
        }()
        if startChanged {
            fields["startAt"] = input.hasStartDate ? VitalDate.formatISO(input.startDate, timeZone: timeZone) : NSNull()
        }
        return fields
    }
}
