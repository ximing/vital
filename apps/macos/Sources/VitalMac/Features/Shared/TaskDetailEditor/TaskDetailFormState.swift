import Foundation

/// Value-type container for all editable fields in `TaskDetailEditor`, keeping `TaskDetailEditor`
/// slim while preserving SwiftUI value semantics and clean subview bindings.
struct TaskDetailFormState {
    var title: String = ""
    var notes: String = ""
    var status: TaskStatus = .todo
    var priority: Int = TaskSchedule.defaultTaskPriority
    var pinned: Bool = false
    var delegable: Bool = false
    var isMilestone: Bool = false
    var estimateMinutes: Int = 0
    var hasStartDate: Bool = false
    var startDate: Date = Date()
    var hasDueDate: Bool = false
    var isAllDay: Bool = true
    var dueDate: Date = Date()
    var reminderMode: String = "none"
    var reminderOffsetMinutes: Int = 15
    var customReminderDate: Date = Date()
    var recurrenceKind: String = ""
    var outcomeId: String = ""
    var listId: String = ""
    var selectedTagIds: Set<String> = []

    var formattedEstimate: String {
        guard estimateMinutes > 0 else { return "" }
        if estimateMinutes % 60 == 0 { return "\(estimateMinutes / 60) 小时" }
        return "\(estimateMinutes) 分钟"
    }

    var estimateOptions: [VitalMenuOption<Int>] {
        var presets = [0, 15, 30, 45, 60, 120]
        if estimateMinutes > 0 && !presets.contains(estimateMinutes) {
            presets.append(estimateMinutes)
            presets.sort()
        }
        return presets.map { mins in
            if mins == 0 { return VitalMenuOption(value: 0, label: "未设") }
            if mins % 60 == 0 { return VitalMenuOption(value: mins, label: "\(mins / 60) 小时") }
            return VitalMenuOption(value: mins, label: "\(mins) 分钟")
        }
    }

    func configuredMorePropertiesCount(
        taskStatus: TaskStatus,
        isHabitInstance: Bool,
        isCalendarMirror: Bool
    ) -> Int {
        var count = 0
        if taskStatus != .done && status != .todo { count += 1 }
        if !outcomeId.isEmpty { count += 1 }
        if estimateMinutes > 0 { count += 1 }
        if delegable && !isHabitInstance && !isCalendarMirror { count += 1 }
        return count
    }

    func scheduleState(hasCustomRecurrence: Bool) -> TaskScheduleState {
        TaskScheduleState(
            hasDueDate: hasDueDate,
            dueDate: dueDate,
            hasStartDate: hasStartDate,
            startDate: startDate,
            isAllDay: isAllDay,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            customReminderDate: customReminderDate,
            recurrenceKind: recurrenceKind,
            hasCustomRecurrence: hasCustomRecurrence
        )
    }

    mutating func applyScheduleState(_ next: TaskScheduleState) {
        hasDueDate = next.hasDueDate
        dueDate = next.dueDate
        hasStartDate = next.hasStartDate
        startDate = next.startDate
        isAllDay = next.isAllDay
        if !next.hasDueDate {
            reminderMode = "none"
            recurrenceKind = ""
        } else {
            reminderMode = next.reminderMode
            reminderOffsetMinutes = next.reminderOffsetMinutes
            customReminderDate = next.customReminderDate
            recurrenceKind = next.recurrenceKind
        }
    }

    mutating func clearDates() {
        hasDueDate = false
        hasStartDate = false
        isAllDay = true
        reminderMode = "none"
        recurrenceKind = ""
    }

    @discardableResult
    mutating func quickReschedule(dayOffset: Int, timeZone: TimeZone) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let targetDay = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: Date())) ?? Date()
        var comps = cal.dateComponents([.year, .month, .day], from: targetDay)
        if hasDueDate && !isAllDay {
            let timeComps = cal.dateComponents([.hour, .minute], from: dueDate)
            comps.hour = timeComps.hour ?? 9
            comps.minute = timeComps.minute ?? 0
        } else {
            isAllDay = true
            comps.hour = 9
            comps.minute = 0
        }
        guard let updatedDue = cal.date(from: comps) else { return false }
        if hasDueDate && hasStartDate {
            if isAllDay {
                let dayDelta = cal.dateComponents(
                    [.day],
                    from: cal.startOfDay(for: dueDate),
                    to: cal.startOfDay(for: updatedDue)
                ).day ?? 0
                if let shiftedStart = cal.date(byAdding: .day, value: dayDelta, to: startDate) {
                    startDate = shiftedStart
                } else {
                    hasStartDate = false
                }
            } else {
                let delta = updatedDue.timeIntervalSince(dueDate)
                startDate = startDate.addingTimeInterval(delta)
            }
        } else if !hasDueDate && hasStartDate {
            hasStartDate = false
        }
        dueDate = updatedDue
        hasDueDate = true
        return true
    }

    func diffInput() -> TaskEditorDiffInput {
        TaskEditorDiffInput(
            title: title,
            notes: notes,
            status: status,
            priority: priority,
            pinned: pinned,
            delegable: delegable,
            isMilestone: isMilestone,
            estimateMinutes: estimateMinutes,
            listId: listId,
            outcomeId: outcomeId,
            selectedTagIds: selectedTagIds,
            hasDueDate: hasDueDate,
            dueDate: dueDate,
            hasStartDate: hasStartDate,
            startDate: startDate,
            isAllDay: isAllDay,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            customReminderDate: customReminderDate,
            recurrenceKind: recurrenceKind
        )
    }

    func draftSnapshot(
        baseline: VitalTask,
        baseUpdatedAt: String,
        timeZone: TimeZone
    ) -> TaskDraft {
        TaskDraft(
            taskId: baseline.id,
            title: title,
            notes: notes,
            baseUpdatedAt: baseUpdatedAt,
            savedAt: Date(),
            status: status,
            priority: priority,
            pinned: pinned,
            delegable: delegable,
            isMilestone: isMilestone,
            estimateMinutes: estimateMinutes,
            listId: listId,
            outcomeId: outcomeId,
            tagIds: Array(selectedTagIds),
            dueAtISO: hasDueDate ? (isAllDay ? VitalDate.ymd(dueDate, timeZone: timeZone) : VitalDate.formatISO(dueDate)) : "",
            startAtISO: hasStartDate ? VitalDate.formatISO(startDate) : "",
            isAllDay: isAllDay,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            reminderAtISO: reminderMode == "custom" ? VitalDate.formatISO(customReminderDate) : nil,
            recurrenceKind: recurrenceKind
        )
    }

    mutating func load(from source: VitalTask, draft: TaskDraft?, timeZone: TimeZone) {
        if let draft {
            title = draft.title
            notes = draft.notes
            status = draft.status ?? (source.status == .done ? .todo : source.status)
            priority = draft.priority ?? source.priority
            pinned = draft.pinned ?? source.pinned
            delegable = draft.delegable ?? (source.delegable ?? false)
            isMilestone = draft.isMilestone ?? (source.isMilestone ?? false)
            estimateMinutes = draft.estimateMinutes ?? (source.estimateMinutes ?? 0)
            listId = draft.listId ?? source.listId
            outcomeId = draft.outcomeId ?? (source.outcomeId ?? "")
            selectedTagIds = Set(draft.tagIds ?? source.tagIds)
            isAllDay = draft.isAllDay ?? source.isAllDay
            reminderMode = draft.reminderMode ?? (source.reminderMode ?? "none")
            reminderOffsetMinutes = draft.reminderOffsetMinutes ?? (source.reminderOffsetMinutes ?? 15)
            customReminderDate = VitalDate.parseISO(draft.reminderAtISO) ?? VitalDate.parseISO(source.reminderAt) ?? Date()
            let defaultRecurrence = source.recurrenceKind ?? (source.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
            recurrenceKind = draft.recurrenceKind ?? defaultRecurrence
            if let dueRaw = draft.dueAtISO {
                if dueRaw.isEmpty {
                    hasDueDate = false
                } else if let d = VitalDate.parseISO(dueRaw) ?? VitalDate.parseYMD(dueRaw, timeZone: timeZone) {
                    hasDueDate = true
                    dueDate = d
                }
            } else if let d = VitalDate.parseISO(source.dueAt) {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
            }
            if let startRaw = draft.startAtISO {
                if startRaw.isEmpty {
                    hasStartDate = false
                } else if let sd = VitalDate.parseISO(startRaw) {
                    hasStartDate = true
                    startDate = sd
                }
            } else if let sd = VitalDate.parseISO(source.startAt) {
                hasStartDate = true
                startDate = sd
            } else {
                hasStartDate = false
            }
        } else {
            title = source.title
            notes = source.notes
            status = source.status == .done ? .todo : source.status
            priority = source.priority
            pinned = source.pinned
            delegable = source.delegable ?? false
            isMilestone = source.isMilestone ?? false
            estimateMinutes = source.estimateMinutes ?? 0
            listId = source.listId
            outcomeId = source.outcomeId ?? ""
            selectedTagIds = Set(source.tagIds)
            isAllDay = source.isAllDay
            if let d = VitalDate.parseISO(source.dueAt) {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
                dueDate = Date()
            }
            if let sd = VitalDate.parseISO(source.startAt) {
                hasStartDate = true
                startDate = sd
            } else {
                hasStartDate = false
                startDate = Date()
            }
            reminderMode = source.reminderMode ?? "none"
            reminderOffsetMinutes = source.reminderOffsetMinutes ?? 15
            customReminderDate = VitalDate.parseISO(source.reminderAt) ?? dueDate.addingTimeInterval(-900)
            recurrenceKind = source.recurrenceKind ?? (source.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
        }
    }

    mutating func applyExternalPatch(from latest: VitalTask, changedFields: Set<String>) {
        if changedFields.contains("listId") { listId = latest.listId }
        if changedFields.contains("pinned") { pinned = latest.pinned }
        if changedFields.contains("priority") { priority = latest.priority }
        if changedFields.contains("status"), latest.status != .done { status = latest.status }
        if changedFields.contains("dueAt") || changedFields.contains("dueYmd") {
            if let d = VitalDate.parseISO(latest.dueAt) {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
            }
        }
        if changedFields.contains("startAt") {
            if let sd = VitalDate.parseISO(latest.startAt) {
                hasStartDate = true
                startDate = sd
            } else {
                hasStartDate = false
            }
        }
        if changedFields.contains("isAllDay") { isAllDay = latest.isAllDay }
        if changedFields.contains("reminderMode") { reminderMode = latest.reminderMode ?? "none" }
        if changedFields.contains("reminderOffsetMinutes") { reminderOffsetMinutes = latest.reminderOffsetMinutes ?? 15 }
        if changedFields.contains("reminderAt") {
            customReminderDate = VitalDate.parseISO(latest.reminderAt) ?? dueDate.addingTimeInterval(-900)
        }
        if changedFields.contains("recurrenceKind") || changedFields.contains("recurrence") {
            recurrenceKind = latest.recurrenceKind ?? (latest.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
        }
    }

    mutating func syncUnmodifiedFields(from updated: VitalTask, excluding sentKeys: Set<String>) {
        if !sentKeys.contains("title") { title = updated.title }
        if !sentKeys.contains("notes") { notes = updated.notes }
        if !sentKeys.contains("status") { status = updated.status == .done ? .todo : updated.status }
        if !sentKeys.contains("priority") { priority = updated.priority }
        if !sentKeys.contains("pinned") { pinned = updated.pinned }
        if !sentKeys.contains("delegable") { delegable = updated.delegable ?? false }
        if !sentKeys.contains("isMilestone") { isMilestone = updated.isMilestone ?? false }
        if !sentKeys.contains("estimateMinutes") { estimateMinutes = updated.estimateMinutes ?? 0 }
        if !sentKeys.contains("listId") { listId = updated.listId }
        if !sentKeys.contains("outcomeId") { outcomeId = updated.outcomeId ?? "" }
        if !sentKeys.contains("tagIds") { selectedTagIds = Set(updated.tagIds) }
        if !sentKeys.contains("isAllDay") { isAllDay = updated.isAllDay }
        if !sentKeys.contains("dueAt") && !sentKeys.contains("dueYmd") {
            if let d = VitalDate.parseISO(updated.dueAt) {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
                dueDate = Date()
            }
        }
        if !sentKeys.contains("startAt") {
            if let sd = VitalDate.parseISO(updated.startAt) {
                hasStartDate = true
                startDate = sd
            } else {
                hasStartDate = false
                startDate = Date()
            }
        }
        if !sentKeys.contains("reminderMode") { reminderMode = updated.reminderMode ?? "none" }
        if !sentKeys.contains("reminderOffsetMinutes") { reminderOffsetMinutes = updated.reminderOffsetMinutes ?? 15 }
        if !sentKeys.contains("reminderAt") {
            customReminderDate = VitalDate.parseISO(updated.reminderAt) ?? dueDate.addingTimeInterval(-900)
        }
        if !sentKeys.contains("recurrenceKind") && !sentKeys.contains("recurrence") {
            recurrenceKind = updated.recurrenceKind ?? (updated.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
        }
    }
}
