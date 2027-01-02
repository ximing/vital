import AppKit
import Foundation
import XCTest
@testable import VitalMac

@MainActor
final class TaskDiffAndRouterTests: XCTestCase {
    // MARK: - Helpers

    private var shanghaiTZ: TimeZone {
        TimeZone(identifier: "Asia/Shanghai")!
    }

    private func makeTask(
        id: String = "task-1",
        listId: String = "list-1",
        parentId: String? = nil,
        outcomeId: String? = nil,
        title: String = "Initial Title",
        notes: String = "Initial Notes",
        status: TaskStatus = .todo,
        priority: Int = 3,
        pinned: Bool = false,
        estimateMinutes: Int? = nil,
        delegable: Bool? = false,
        calendarKey: String? = nil,
        isMilestone: Bool? = false,
        dueAt: String? = nil,
        startAt: String? = nil,
        reminderMode: String? = nil,
        reminderOffsetMinutes: Int? = nil,
        reminderAt: String? = nil,
        isAllDay: Bool = true,
        recurrence: String? = nil,
        recurrenceKind: String? = nil,
        tagIds: [String] = []
    ) -> VitalTask {
        VitalTask(
            id: id,
            listId: listId,
            parentId: parentId,
            outcomeId: outcomeId,
            title: title,
            notes: notes,
            status: status,
            priority: priority,
            pinned: pinned,
            estimateMinutes: estimateMinutes,
            deferCount: 0,
            delegable: delegable,
            habitId: nil,
            habitSeq: nil,
            calendarKey: calendarKey,
            agentScheduled: false,
            isMilestone: isMilestone,
            dueAt: dueAt,
            startAt: startAt,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            reminderAt: reminderAt,
            isAllDay: isAllDay,
            timezone: "Asia/Shanghai",
            recurrence: recurrence,
            recurrenceKind: recurrenceKind,
            recurrenceDtstart: nil,
            completedAt: nil,
            completionId: nil,
            sortOrder: 0,
            tagIds: tagIds,
            deletedAt: nil,
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: "2027-01-01T00:00:00Z"
        )
    }

    private func makeMatchingInput(for task: VitalTask, timeZone: TimeZone) -> TaskEditorDiffInput {
        var state = TaskDetailFormState()
        state.load(from: task, draft: nil, timeZone: timeZone)
        return state.diffInput()
    }

    // MARK: - TaskDiffBuilder.diffFields Tests

    func testTaskDiffBuilderReturnsEmptyDictionaryForUnchangedTask() throws {
        let tz = shanghaiTZ
        let bareTask = makeTask()
        let bareInput = makeMatchingInput(for: bareTask, timeZone: tz)
        XCTAssertTrue(TaskDiffBuilder.diffFields(from: bareInput, against: bareTask, timeZone: tz).isEmpty)

        let richTask = makeTask(
            outcomeId: "out-1",
            title: "Architecture Spec",
            notes: "## Checklist",
            status: .doing,
            priority: 1,
            pinned: true,
            estimateMinutes: 45,
            delegable: true,
            isMilestone: true,
            dueAt: "2027-01-05T14:30:22+08:00",
            startAt: "2027-01-05T13:00:15+08:00",
            reminderMode: "offset",
            reminderOffsetMinutes: 30,
            isAllDay: false,
            recurrenceKind: "weekdays",
            tagIds: ["tag-a", "tag-b"]
        )
        var richInput = makeMatchingInput(for: richTask, timeZone: tz)
        XCTAssertTrue(TaskDiffBuilder.diffFields(from: richInput, against: richTask, timeZone: tz).isEmpty)

        // Same minute with different seconds must still be treated as unchanged.
        richInput.dueDate = try XCTUnwrap(VitalDate.parseISO("2027-01-05T14:30:55+08:00"))
        richInput.startDate = try XCTUnwrap(VitalDate.parseISO("2027-01-05T13:00:49+08:00"))
        XCTAssertTrue(TaskDiffBuilder.diffFields(from: richInput, against: richTask, timeZone: tz).isEmpty)
    }

    func testTaskDiffBuilderScalarAndCollectionFieldDiffs() {
        let tz = shanghaiTZ
        let baseline = makeTask(
            listId: "list-1",
            outcomeId: nil,
            title: "Old Title",
            notes: "Old Notes",
            status: .todo,
            priority: 3,
            pinned: false,
            estimateMinutes: nil,
            delegable: false,
            isMilestone: false,
            tagIds: ["tag-a"]
        )
        var input = makeMatchingInput(for: baseline, timeZone: tz)
        input.title = "  New Title  "
        input.notes = "Updated markdown notes"
        input.status = .doing
        input.priority = 0
        input.pinned = true
        input.estimateMinutes = 60
        input.delegable = true
        input.outcomeId = "out-9"
        input.isMilestone = true
        input.listId = "list-2"
        input.selectedTagIds = ["tag-b", "tag-c"]

        let diff = TaskDiffBuilder.diffFields(from: input, against: baseline, timeZone: tz)
        XCTAssertEqual(diff["title"] as? String, "New Title")
        XCTAssertEqual(diff["notes"] as? String, "Updated markdown notes")
        XCTAssertEqual(diff["status"] as? String, "doing")
        XCTAssertEqual(diff["priority"] as? Int, 0)
        XCTAssertEqual(diff["pinned"] as? Bool, true)
        XCTAssertEqual(diff["estimateMinutes"] as? Int, 60)
        XCTAssertEqual(diff["delegable"] as? Bool, true)
        XCTAssertEqual(diff["outcomeId"] as? String, "out-9")
        XCTAssertEqual(diff["isMilestone"] as? Bool, true)
        XCTAssertEqual(diff["listId"] as? String, "list-2")
        XCTAssertEqual(Set(diff["tagIds"] as? [String] ?? []), Set(["tag-b", "tag-c"]))

        // Clearing nullable fields (estimateMinutes, outcomeId) produces NSNull, and clearing outcomeId forces isMilestone = false.
        let withValues = makeTask(
            outcomeId: "out-9",
            estimateMinutes: 45,
            delegable: true,
            isMilestone: true
        )
        var clearedInput = makeMatchingInput(for: withValues, timeZone: tz)
        clearedInput.estimateMinutes = 0
        clearedInput.outcomeId = ""
        clearedInput.isMilestone = true // Ignored because outcomeId is empty.
        clearedInput.status = .canceled // Forces delegable = false.
        let clearDiff = TaskDiffBuilder.diffFields(from: clearedInput, against: withValues, timeZone: tz)
        XCTAssertTrue(clearDiff["estimateMinutes"] is NSNull)
        XCTAssertTrue(clearDiff["outcomeId"] is NSNull)
        XCTAssertEqual(clearDiff["isMilestone"] as? Bool, false)
        XCTAssertEqual(clearDiff["delegable"] as? Bool, false)
        XCTAssertEqual(clearDiff["status"] as? String, "canceled")
    }

    func testTaskDiffBuilderRespectsCalendarMirrorSubtaskAndDoneGuards() {
        let tz = shanghaiTZ
        // Calendar mirror suppresses title edits; subtask suppresses pinned & listId edits; done suppresses status & delegable.
        let guarded = makeTask(
            listId: "list-1",
            parentId: "parent-1",
            title: "Synced Event",
            status: .done,
            pinned: false,
            delegable: false,
            calendarKey: "mac:evt-1"
        )
        var input = makeMatchingInput(for: guarded, timeZone: tz)
        input.title = "Attempted Rename"
        input.pinned = true
        input.listId = "list-2"
        input.status = .doing
        input.delegable = true
        let diff = TaskDiffBuilder.diffFields(from: input, against: guarded, timeZone: tz)
        XCTAssertNil(diff["title"])
        XCTAssertNil(diff["pinned"])
        XCTAssertNil(diff["listId"])
        XCTAssertNil(diff["status"])
        XCTAssertNil(diff["delegable"])

        // Smart list IDs and whitespace-only titles must not be emitted.
        let normal = makeTask(listId: "list-1", title: "Keep Me")
        var badInput = makeMatchingInput(for: normal, timeZone: tz)
        badInput.title = "   \n  "
        badInput.listId = SmartListId.today.rawValue
        let badDiff = TaskDiffBuilder.diffFields(from: badInput, against: normal, timeZone: tz)
        XCTAssertNil(badDiff["title"])
        XCTAssertNil(badDiff["listId"])
    }

    func testTaskDiffBuilderClearingDueDateEmitsClearFields() {
        let tz = shanghaiTZ
        // Standard recurrenceKind task: clears dueAt, startAt, reminderMode, reminderOffsetMinutes, recurrenceKind (not recurrence).
        let standardRecurring = makeTask(
            dueAt: "2027-01-10T09:00:00+08:00",
            startAt: "2027-01-10T08:00:00+08:00",
            reminderMode: "offset",
            reminderOffsetMinutes: 15,
            isAllDay: false,
            recurrenceKind: "daily"
        )
        var clearAll = makeMatchingInput(for: standardRecurring, timeZone: tz)
        clearAll.hasDueDate = false
        clearAll.hasStartDate = false
        clearAll.reminderMode = "none"
        clearAll.recurrenceKind = ""
        let diff1 = TaskDiffBuilder.diffFields(from: clearAll, against: standardRecurring, timeZone: tz)
        XCTAssertTrue(diff1["dueAt"] is NSNull)
        XCTAssertTrue(diff1["startAt"] is NSNull)
        XCTAssertEqual(diff1["reminderMode"] as? String, "none")
        XCTAssertTrue(diff1["reminderOffsetMinutes"] is NSNull)
        XCTAssertTrue(diff1["recurrenceKind"] is NSNull)
        XCTAssertNil(diff1["recurrence"])

        // Custom recurrence task (`recurrence != nil`, `recurrenceKind == nil`): clears `recurrence` only.
        let customRecurring = makeTask(
            dueAt: "2027-01-10T09:00:00+08:00",
            isAllDay: false,
            recurrence: "RRULE:FREQ=WEEKLY;INTERVAL=2",
            recurrenceKind: nil
        )
        var clearCustom = makeMatchingInput(for: customRecurring, timeZone: tz)
        clearCustom.hasDueDate = false
        clearCustom.recurrenceKind = ""
        let diff2 = TaskDiffBuilder.diffFields(from: clearCustom, against: customRecurring, timeZone: tz)
        XCTAssertTrue(diff2["dueAt"] is NSNull)
        XCTAssertTrue(diff2["recurrence"] is NSNull)
        XCTAssertNil(diff2["recurrenceKind"])

        // Clearing due date while preserving startAt keeps startAt untouched.
        var clearDueKeepStart = makeMatchingInput(for: standardRecurring, timeZone: tz)
        clearDueKeepStart.hasDueDate = false
        clearDueKeepStart.hasStartDate = true
        let diff3 = TaskDiffBuilder.diffFields(from: clearDueKeepStart, against: standardRecurring, timeZone: tz)
        XCTAssertTrue(diff3["dueAt"] is NSNull)
        XCTAssertNil(diff3["startAt"])
    }

    func testTaskDiffBuilderScheduleAllDayTimedRecurrenceAndReminderTransitions() throws {
        let tz = shanghaiTZ
        // 1. Timed -> All-day emits isAllDay=true & dueYmd (no dueAt).
        let timedTask = makeTask(dueAt: "2027-01-12T15:30:00+08:00", isAllDay: false)
        var toAllDay = makeMatchingInput(for: timedTask, timeZone: tz)
        toAllDay.isAllDay = true
        let allDayDiff = TaskDiffBuilder.diffFields(from: toAllDay, against: timedTask, timeZone: tz)
        XCTAssertEqual(allDayDiff["isAllDay"] as? Bool, true)
        XCTAssertEqual(allDayDiff["dueYmd"] as? String, "2027-01-12")
        XCTAssertNil(allDayDiff["dueAt"])

        // 2. All-day -> Timed emits isAllDay=false & dueAt (no dueYmd).
        let allDayTask = makeTask(dueAt: "2027-01-12T00:00:00+08:00", isAllDay: true)
        var toTimed = makeMatchingInput(for: allDayTask, timeZone: tz)
        toTimed.isAllDay = false
        toTimed.dueDate = try XCTUnwrap(VitalDate.parseISO("2027-01-12T16:45:00+08:00"))
        let timedDiff = TaskDiffBuilder.diffFields(from: toTimed, against: allDayTask, timeZone: tz)
        XCTAssertEqual(timedDiff["isAllDay"] as? Bool, false)
        XCTAssertEqual(timedDiff["dueAt"] as? String, VitalDate.formatISO(toTimed.dueDate, timeZone: tz))
        XCTAssertNil(timedDiff["dueYmd"])

        // 3. Start-only task toggling all-day emits both isAllDay and startAt.
        let startOnly = makeTask(dueAt: nil, startAt: "2027-01-12T09:00:00+08:00", isAllDay: false)
        var toggleStartAllDay = makeMatchingInput(for: startOnly, timeZone: tz)
        toggleStartAllDay.isAllDay = true
        let startDiff = TaskDiffBuilder.diffFields(from: toggleStartAllDay, against: startOnly, timeZone: tz)
        XCTAssertEqual(startDiff["isAllDay"] as? Bool, true)
        XCTAssertNotNil(startDiff["startAt"] as? String)

        // 4. Custom vs standard recurrenceKind transitions.
        let customRecTask = makeTask(
            dueAt: "2027-01-12T09:00:00+08:00",
            isAllDay: false,
            recurrence: "RRULE:FREQ=MONTHLY;BYMONTHDAY=15",
            recurrenceKind: nil
        )
        let keepCustom = makeMatchingInput(for: customRecTask, timeZone: tz)
        XCTAssertEqual(keepCustom.recurrenceKind, TaskScheduleState.customRecurrenceSentinel)
        XCTAssertTrue(TaskDiffBuilder.diffFields(from: keepCustom, against: customRecTask, timeZone: tz).isEmpty)

        var switchToStandard = keepCustom
        switchToStandard.recurrenceKind = "weekly"
        let standardRecDiff = TaskDiffBuilder.diffFields(from: switchToStandard, against: customRecTask, timeZone: tz)
        XCTAssertEqual(standardRecDiff["recurrenceKind"] as? String, "weekly")
        XCTAssertNil(standardRecDiff["recurrence"])

        var clearCustomOnly = keepCustom
        clearCustomOnly.recurrenceKind = ""
        let clearCustomDiff = TaskDiffBuilder.diffFields(from: clearCustomOnly, against: customRecTask, timeZone: tz)
        XCTAssertTrue(clearCustomDiff["recurrence"] is NSNull)
        XCTAssertNil(clearCustomDiff["recurrenceKind"])

        // 5. Reminder modes: due, offset, custom, and back to none.
        var remDue = makeMatchingInput(for: timedTask, timeZone: tz)
        remDue.reminderMode = "due"
        let dueRemDiff = TaskDiffBuilder.diffFields(from: remDue, against: timedTask, timeZone: tz)
        XCTAssertEqual(dueRemDiff["reminderMode"] as? String, "due")
        XCTAssertTrue(dueRemDiff["reminderOffsetMinutes"] is NSNull)
        XCTAssertTrue(dueRemDiff["reminderAt"] is NSNull)

        var remOffset = makeMatchingInput(for: timedTask, timeZone: tz)
        remOffset.reminderMode = "offset"
        remOffset.reminderOffsetMinutes = 45
        let offsetRemDiff = TaskDiffBuilder.diffFields(from: remOffset, against: timedTask, timeZone: tz)
        XCTAssertEqual(offsetRemDiff["reminderMode"] as? String, "offset")
        XCTAssertEqual(offsetRemDiff["reminderOffsetMinutes"] as? Int, 45)
        XCTAssertTrue(offsetRemDiff["reminderAt"] is NSNull)

        var remCustom = makeMatchingInput(for: timedTask, timeZone: tz)
        remCustom.reminderMode = "custom"
        let customDate = try XCTUnwrap(VitalDate.parseISO("2027-01-12T14:00:00+08:00"))
        remCustom.customReminderDate = customDate
        let customRemDiff = TaskDiffBuilder.diffFields(from: remCustom, against: timedTask, timeZone: tz)
        XCTAssertEqual(customRemDiff["reminderMode"] as? String, "custom")
        XCTAssertEqual(customRemDiff["reminderAt"] as? String, VitalDate.formatISO(customDate, timeZone: tz))
        XCTAssertTrue(customRemDiff["reminderOffsetMinutes"] is NSNull)

        let taskWithOffset = makeTask(
            dueAt: "2027-01-12T15:30:00+08:00",
            reminderMode: "offset",
            reminderOffsetMinutes: 15,
            isAllDay: false
        )
        var changedOffset = makeMatchingInput(for: taskWithOffset, timeZone: tz)
        changedOffset.reminderOffsetMinutes = 60
        let changedOffsetDiff = TaskDiffBuilder.diffFields(from: changedOffset, against: taskWithOffset, timeZone: tz)
        XCTAssertEqual(changedOffsetDiff["reminderMode"] as? String, "offset")
        XCTAssertEqual(changedOffsetDiff["reminderOffsetMinutes"] as? Int, 60)
    }

    // MARK: - KeyboardShortcutRouter.resolve Tests

    func testKeyboardShortcutRouterNamedKeyCodesAndFindEscapeRouting() {
        XCTAssertEqual(VitalKeyCode.returnKey.rawValue, 36)
        XCTAssertEqual(VitalKeyCode.space.rawValue, 49)
        XCTAssertEqual(VitalKeyCode.delete.rawValue, 51)
        XCTAssertEqual(VitalKeyCode.escape.rawValue, 53)
        XCTAssertEqual(VitalKeyCode.keypadEnter.rawValue, 76)
        XCTAssertEqual(VitalKeyCode.downArrow.rawValue, 125)
        XCTAssertEqual(VitalKeyCode.upArrow.rawValue, 126)
        XCTAssertTrue(VitalKeyCode.returnKey.isReturnOrEnter)
        XCTAssertTrue(VitalKeyCode.keypadEnter.isReturnOrEnter)
        XCTAssertFalse(VitalKeyCode.escape.isReturnOrEnter)

        let scopeId = UUID()

        // Escape closes Find bar first, unless IME has marked text or key repeats.
        let findCtx = KeyboardShortcutRouter.KeyContext(
            escapeFindScopeId: scopeId,
            isInspectorOpen: true
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.escape.rawValue,
                modifiers: [],
                charactersIgnoringModifiers: nil,
                isARepeat: false,
                context: findCtx
            ),
            .closeEditorFind(scopeId: scopeId)
        )
        var imeCtx = findCtx
        imeCtx.hasMarkedText = true
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.escape.rawValue,
                modifiers: [],
                charactersIgnoringModifiers: nil,
                isARepeat: false,
                context: imeCtx
            ),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.escape.rawValue,
                modifiers: [],
                charactersIgnoringModifiers: nil,
                isARepeat: true,
                context: findCtx
            ),
            .passThrough
        )

        // Escape with inspector open: blurs textView, passes through other controls, closes inspector on neutral responder.
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.escape.rawValue,
                modifiers: [],
                charactersIgnoringModifiers: nil,
                isARepeat: false,
                context: .init(isInspectorOpen: true, firstResponderIsTextView: true, firstResponderIsTextOrControl: true, firstResponderIsWindowNeutral: false)
            ),
            .blurFirstResponder
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.escape.rawValue,
                modifiers: [],
                charactersIgnoringModifiers: nil,
                isARepeat: false,
                context: .init(isInspectorOpen: true, firstResponderIsTextView: false, firstResponderIsTextOrControl: true, firstResponderIsWindowNeutral: false)
            ),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.escape.rawValue,
                modifiers: [],
                charactersIgnoringModifiers: nil,
                isARepeat: false,
                context: .init(isInspectorOpen: true, firstResponderIsTextView: false, firstResponderIsTextOrControl: false, firstResponderIsWindowNeutral: true)
            ),
            .closeTaskInspector
        )

        // Find stepping via Cmd+G, Shift+Cmd+G, Shift+Return, and Shift+KeypadEnter.
        let activeFindCtx = KeyboardShortcutRouter.KeyContext(
            activeFindScopeId: scopeId,
            isFindFieldFocused: true
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: 5,
                modifiers: [.command],
                charactersIgnoringModifiers: "g",
                isARepeat: false,
                context: activeFindCtx
            ),
            .stepEditorFind(delta: 1, scopeId: scopeId)
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: 5,
                modifiers: [.command, .shift],
                charactersIgnoringModifiers: "G",
                isARepeat: false,
                context: activeFindCtx
            ),
            .stepEditorFind(delta: -1, scopeId: scopeId)
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.returnKey.rawValue,
                modifiers: [.shift],
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                context: activeFindCtx
            ),
            .stepEditorFind(delta: -1, scopeId: scopeId)
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.keypadEnter.rawValue,
                modifiers: [.shift],
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                context: activeFindCtx
            ),
            .stepEditorFind(delta: -1, scopeId: scopeId)
        )
        var unfocusedFindCtx = activeFindCtx
        unfocusedFindCtx.isFindFieldFocused = false
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(
                keyCode: VitalKeyCode.returnKey.rawValue,
                modifiers: [.shift],
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                context: unfocusedFindCtx
            ),
            .passThrough
        )
    }

    func testKeyboardShortcutRouterTaskNavigationToggleDeleteAndFocusGuards() throws {
        // Todos list neutral focus supports Up, Down, Space, Cmd+Delete.
        let todosNeutral = KeyboardShortcutRouter.KeyContext(
            firstResponderIsTextView: false,
            firstResponderIsTextOrControl: false,
            firstResponderIsWindowNeutral: true,
            activeSection: .todos,
            hasTargetTask: true,
            canDeleteTargetTask: true
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.upArrow.rawValue, modifiers: [], charactersIgnoringModifiers: nil, isARepeat: false, context: todosNeutral),
            .selectAdjacentTask(isTodos: true, delta: -1)
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.downArrow.rawValue, modifiers: [], charactersIgnoringModifiers: nil, isARepeat: true, context: todosNeutral),
            .selectAdjacentTask(isTodos: true, delta: 1)
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.space.rawValue, modifiers: [], charactersIgnoringModifiers: " ", isARepeat: false, context: todosNeutral),
            .toggleTargetTask
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.space.rawValue, modifiers: [], charactersIgnoringModifiers: " ", isARepeat: true, context: todosNeutral),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.delete.rawValue, modifiers: [.command], charactersIgnoringModifiers: nil, isARepeat: false, context: todosNeutral),
            .deleteTargetTask
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.delete.rawValue, modifiers: [.command], charactersIgnoringModifiers: nil, isARepeat: true, context: todosNeutral),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.delete.rawValue, modifiers: [], charactersIgnoringModifiers: nil, isARepeat: false, context: todosNeutral),
            .passThrough
        )

        // Today section with inspector open routes to Today task stepping (isTodos: false).
        let todayInspectorCtx = KeyboardShortcutRouter.KeyContext(
            isInspectorOpen: true,
            firstResponderIsTextView: false,
            firstResponderIsTextOrControl: false,
            firstResponderIsWindowNeutral: true,
            activeSection: .today,
            isTodayInspectorOpen: true,
            hasTargetTask: true,
            canDeleteTargetTask: true
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.downArrow.rawValue, modifiers: [], charactersIgnoringModifiers: nil, isARepeat: false, context: todayInspectorCtx),
            .selectAdjacentTask(isTodos: false, delta: 1)
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.space.rawValue, modifiers: [], charactersIgnoringModifiers: " ", isARepeat: false, context: todayInspectorCtx),
            .toggleTargetTask
        )

        // Today without inspector (or other sections like .reports) suppresses list navigation / delete.
        let todayClosedCtx = KeyboardShortcutRouter.KeyContext(
            activeSection: .today,
            isTodayInspectorOpen: false,
            hasTargetTask: true,
            canDeleteTargetTask: true
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.downArrow.rawValue, modifiers: [], charactersIgnoringModifiers: nil, isARepeat: false, context: todayClosedCtx),
            .passThrough
        )
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.delete.rawValue, modifiers: [.command], charactersIgnoringModifiers: nil, isARepeat: false, context: todayClosedCtx),
            .passThrough
        )

        // Text-editor focus & AppKit control focus MUST suppress arrows, Space, and Cmd+Delete.
        let editingTextCtx = KeyboardShortcutRouter.KeyContext(
            firstResponderIsTextView: true,
            firstResponderIsTextOrControl: true,
            firstResponderIsWindowNeutral: false,
            activeSection: .todos,
            hasTargetTask: true,
            canDeleteTargetTask: true
        )
        for (code, mods) in [
            (VitalKeyCode.upArrow.rawValue, KeyboardShortcutRouter.KeyModifiers()),
            (VitalKeyCode.downArrow.rawValue, KeyboardShortcutRouter.KeyModifiers()),
            (VitalKeyCode.space.rawValue, KeyboardShortcutRouter.KeyModifiers()),
            (VitalKeyCode.delete.rawValue, KeyboardShortcutRouter.KeyModifiers.command),
        ] {
            XCTAssertEqual(
                KeyboardShortcutRouter.resolve(keyCode: code, modifiers: mods, charactersIgnoringModifiers: nil, isARepeat: false, context: editingTextCtx),
                .passThrough
            )
        }

        // Protected tasks (habits / calendar mirrors) cannot be deleted via Cmd+Delete.
        var protectedCtx = todosNeutral
        protectedCtx.canDeleteTargetTask = false
        XCTAssertEqual(
            KeyboardShortcutRouter.resolve(keyCode: VitalKeyCode.delete.rawValue, modifiers: [.command], charactersIgnoringModifiers: nil, isARepeat: false, context: protectedCtx),
            .passThrough
        )

        // Modal/sheet guard in handleLocalKeyDown passes events through when activeRootSheet != nil.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vital-5b-router-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = VitalStore(baseStorageDirectory: dir, persistPreferences: false)
        store.activateSession(
            StoredSession(
                origin: "https://example.invalid",
                accessToken: "tok",
                refreshToken: "ref",
                user: UserProfile(id: "u1", email: "u@example.invalid", displayName: "U")
            ),
            persistToKeychain: false
        )
        store.activeSection = .todos
        store.presentRootSheet(.commandPalette)
        let router = KeyboardShortcutRouter(store: store, mainWindowProvider: { nil })
        let syntheticEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{7f}",
                charactersIgnoringModifiers: "\u{7f}",
                isARepeat: false,
                keyCode: VitalKeyCode.delete.rawValue
            )
        )
        let resultEvent = router.handleLocalKeyDown(syntheticEvent)
        XCTAssertTrue(resultEvent === syntheticEvent)
    }

    // MARK: - DocumentSaveCoordinator Tests

    func testDocumentSaveCoordinatorHydrationStaleTokenRejection() async throws {
        let coord = DocumentSaveCoordinator(isHydrating: false)
        var firstBodyRan = false
        var secondBodyRan = false
        var firstLatestFinished = false
        var firstAlwaysFinished = false
        var secondLatestFinished = false
        var secondAlwaysFinished = false

        coord.performHydration(
            { firstBodyRan = true },
            onLatestFinish: { firstLatestFinished = true },
            onAlwaysFinish: { firstAlwaysFinished = true }
        )
        XCTAssertTrue(firstBodyRan)
        XCTAssertTrue(coord.isHydrating)

        // Supersede the first hydration before the main queue drains.
        coord.performHydration(
            { secondBodyRan = true },
            onLatestFinish: { secondLatestFinished = true },
            onAlwaysFinish: { secondAlwaysFinished = true }
        )
        XCTAssertTrue(secondBodyRan)
        XCTAssertTrue(coord.isHydrating)

        let deadline = Date().addingTimeInterval(1.0)
        while coord.isHydrating || !secondAlwaysFinished, Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertFalse(coord.isHydrating)
        XCTAssertFalse(firstLatestFinished)
        XCTAssertTrue(firstAlwaysFinished)
        XCTAssertTrue(secondLatestFinished)
        XCTAssertTrue(secondAlwaysFinished)
    }

    func testDocumentSaveCoordinatorEditVersioningAndSaveCoalescingEscalation() async throws {
        let coord = DocumentSaveCoordinator(sessionGeneration: 10, isHydrating: false)
        XCTAssertTrue(coord.isSessionValid(10))
        XCTAssertFalse(coord.isSessionValid(11))
        XCTAssertEqual(coord.editVersion, 0)
        XCTAssertFalse(coord.dirty)
        XCTAssertTrue(coord.isSaveCurrent(sentVersion: 0))
        XCTAssertNil(coord.takePendingSave())

        // Recording edits increments editVersion and invalidates prior sent versions.
        coord.markEdited()
        coord.dirty = true
        coord.recoveredDraft = true
        coord.lastDraftSavedAt = Date()
        XCTAssertEqual(coord.editVersion, 1)
        XCTAssertFalse(coord.isSaveCurrent(sentVersion: 0))
        XCTAssertTrue(coord.isSaveCurrent(sentVersion: 1))

        coord.markEdited()
        XCTAssertEqual(coord.editVersion, 2)
        XCTAssertFalse(coord.isSaveCurrent(sentVersion: 1))

        // Coalescing: silent auto-save followed by explicit user save escalates silent -> false & showErrorToast -> true.
        coord.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: nil)
        XCTAssertTrue(coord.pendingSaveAfterInFlight)
        XCTAssertTrue(coord.pendingSaveEnforceVersion)
        XCTAssertTrue(coord.pendingSaveSilent)
        XCTAssertNil(coord.pendingSaveShowErrorToast)
        XCTAssertFalse(coord.isSaveCurrent(sentVersion: 2))

        // Explicit user save escalates toast and non-silent behavior.
        coord.coalescePendingSave(enforceVersion: true, silent: false, showErrorToast: true)
        XCTAssertTrue(coord.pendingSaveEnforceVersion)
        XCTAssertFalse(coord.pendingSaveSilent)
        XCTAssertEqual(coord.pendingSaveShowErrorToast, true)

        // A later silent auto-save must NOT downgrade the escalated explicit save, while enforceVersion=false wins.
        coord.coalescePendingSave(enforceVersion: false, silent: true, showErrorToast: false)
        XCTAssertFalse(coord.pendingSaveEnforceVersion)
        XCTAssertFalse(coord.pendingSaveSilent)
        XCTAssertEqual(coord.pendingSaveShowErrorToast, true)

        let taken = try XCTUnwrap(coord.takePendingSave())
        XCTAssertFalse(taken.enforceVersion)
        XCTAssertFalse(taken.silent)
        XCTAssertEqual(taken.showErrorToast, true)

        // Taking resets all pending flags cleanly.
        XCTAssertFalse(coord.pendingSaveAfterInFlight)
        XCTAssertTrue(coord.pendingSaveEnforceVersion)
        XCTAssertTrue(coord.pendingSaveSilent)
        XCTAssertNil(coord.pendingSaveShowErrorToast)
        XCTAssertNil(coord.takePendingSave())
        XCTAssertTrue(coord.isSaveCurrent(sentVersion: 2))

        // Nil -> false -> true escalation path for showErrorToast.
        coord.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: nil)
        coord.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: false)
        XCTAssertEqual(coord.pendingSaveShowErrorToast, false)
        coord.coalescePendingSave(enforceVersion: true, silent: true, showErrorToast: true)
        XCTAssertEqual(coord.pendingSaveShowErrorToast, true)
        coord.resetPendingSave()
        XCTAssertFalse(coord.pendingSaveAfterInFlight)

        // markClean clears dirty & draft recovery metadata.
        coord.markClean()
        XCTAssertFalse(coord.dirty)
        XCTAssertFalse(coord.recoveredDraft)
        XCTAssertNil(coord.lastDraftSavedAt)

        // markDisappeared cancels scheduled auto-save; markVisible allows new schedules to fire.
        var autoSaveCount = 0
        coord.markAppeared(sessionGeneration: 12)
        XCTAssertTrue(coord.isSessionValid(12))
        coord.scheduleAutoSave(after: 30_000_000) {
            autoSaveCount += 1
        }
        coord.markDisappeared()
        XCTAssertTrue(coord.isDisappeared)
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(autoSaveCount, 0)

        coord.markVisible()
        XCTAssertFalse(coord.isDisappeared)
        coord.scheduleAutoSave(after: 10_000_000) {
            autoSaveCount += 1
        }
        let deadline = Date().addingTimeInterval(1.0)
        while autoSaveCount == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(autoSaveCount, 1)
    }
}
