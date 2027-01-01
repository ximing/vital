import Foundation
import XCTest
@testable import VitalMac

final class ProtocolTests: XCTestCase {
    func testOriginNormalization() throws {
        XCTAssertEqual(try VitalProtocol.normalizedOrigin(""), "https://vital.aimo.plus")
        XCTAssertEqual(try VitalProtocol.normalizedOrigin("vital.aimo.plus/"), "https://vital.aimo.plus")
        XCTAssertEqual(try VitalProtocol.normalizedOrigin("https://vital.aimo.plus/today?x=1"), "https://vital.aimo.plus")
        XCTAssertEqual(try VitalProtocol.normalizedOrigin("http://localhost:3010/"), "http://localhost:3010")
        XCTAssertThrowsError(try VitalProtocol.normalizedOrigin("ftp://example.com"))
    }

    func testWebSocketURLConversion() throws {
        XCTAssertEqual(
            try VitalProtocol.webSocketURL(origin: "https://vital.aimo.plus").absoluteString,
            "wss://vital.aimo.plus/api/v1/sync/events"
        )
        XCTAssertEqual(
            try VitalProtocol.webSocketURL(origin: "http://127.0.0.1:3010").absoluteString,
            "ws://127.0.0.1:3010/api/v1/sync/events"
        )
    }

    func testOidcCodeExtractionUsesVitalScheme() {
        let valid = URL(string: "vital://auth/callback?code=12345678")!
        XCTAssertEqual(VitalProtocol.extractOidcCode(from: valid), "12345678")

        let wrongScheme = URL(string: "aimomac://auth/callback?code=12345678")!
        XCTAssertNil(VitalProtocol.extractOidcCode(from: wrongScheme))

        let shortCode = URL(string: "vital://auth/callback?code=1234")!
        XCTAssertNil(VitalProtocol.extractOidcCode(from: shortCode))

        let failed = URL(string: "vital://auth/callback?error=oidc_failed")!
        XCTAssertNil(VitalProtocol.extractOidcCode(from: failed))
    }

    func testVersionComparison() {
        XCTAssertTrue(VitalProtocol.isVersionNewer(latest: "v0.34.8", current: "0.34.7"))
        XCTAssertTrue(VitalProtocol.isVersionNewer(latest: "1.0.0", current: "0.99.9"))
        XCTAssertFalse(VitalProtocol.isVersionNewer(latest: "v0.34.7", current: "0.34.7"))
        XCTAssertFalse(VitalProtocol.isVersionNewer(latest: "0.34.6", current: "0.34.7"))
    }

    func testCalendarKeyGenerationAndLengthBudget() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 10, minute: 0))!

        let single = VitalProtocol.makeCalendarKey(
            externalIdentifier: "ext-123",
            eventIdentifier: "evt-999",
            isRecurring: false,
            occurrenceDate: date,
            calendar: cal
        )
        XCTAssertEqual(single, "mac:ext-123")

        let recurring = VitalProtocol.makeCalendarKey(
            externalIdentifier: "ext-123",
            eventIdentifier: "evt-999",
            isRecurring: true,
            occurrenceDate: date,
            calendar: cal
        )
        XCTAssertEqual(recurring, "mac:ext-123:2026-12-31")

        let longId = String(repeating: "a", count: 260)
        let bounded = VitalProtocol.makeCalendarKey(
            externalIdentifier: longId,
            eventIdentifier: nil,
            isRecurring: true,
            occurrenceDate: date,
            calendar: cal
        )
        XCTAssertNotNil(bounded)
        XCTAssertEqual(bounded?.count, 200)
        XCTAssertTrue(bounded?.hasPrefix("mac:") == true)
        XCTAssertTrue(bounded?.hasSuffix(":2026-12-31") == true)
    }

    func testRouteParsing() {
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "/todos/lists/list-1?task=task-9"),
            .todos(listId: "list-1", taskId: "task-9")
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "https://vital.aimo.plus/inbox/inb-42"),
            .inbox(itemId: "inb-42")
        )
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/reports/rep-7"), .reports(reportId: "rep-7"))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/today/threads/out-42"), .outcome(id: "out-42"))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/schedule"), .schedule)
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/habits"), .habits)
    }

    func testWidgetPlacementFallbackOnRemovedMonitor() {
        let primary = CGRect(x: 0, y: 0, width: 1512, height: 940)
        let offscreen = "2800 400 336 296"
        let resolved = VitalWidgetPlacement.resolveFrame(saved: offscreen, screens: [primary])
        XCTAssertTrue(primary.contains(resolved))

        let validSaved = "100 120 336 296"
        let kept = VitalWidgetPlacement.resolveFrame(saved: validSaved, screens: [primary])
        XCTAssertEqual(kept.origin.x, 100)
        XCTAssertEqual(kept.origin.y, 120)
    }

    func testScheduleOverlapLayoutDistributesColumns() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let dayStart = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 0, minute: 0))!
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!

        func makeEvent(_ id: String, startH: Int, endH: Int) -> CalendarInstance {
            let s = cal.date(byAdding: .hour, value: startH, to: dayStart)!
            let e = cal.date(byAdding: .hour, value: endH, to: dayStart)!
            return CalendarInstance(
                taskId: id, listId: "l1", title: id,
                occurrenceAt: VitalDate.formatISO(s, timeZone: cal.timeZone),
                endsAt: VitalDate.formatISO(e, timeZone: cal.timeZone),
                habitId: nil, calendarKey: nil, isAllDay: false, status: .todo, priority: 0, pinned: false
            )
        }

        // a (09-11) overlaps b (10-12); c (14-15) is isolated
        let placed = ScheduleLayout.layoutDayEvents([
            makeEvent("a", startH: 9, endH: 11),
            makeEvent("b", startH: 10, endH: 12),
            makeEvent("c", startH: 14, endH: 15),
        ], dayStart: dayStart, dayEnd: dayEnd)

        XCTAssertEqual(placed.count, 3)
        let pa = placed.first(where: { $0.instance.taskId == "a" })
        let pb = placed.first(where: { $0.instance.taskId == "b" })
        let pc = placed.first(where: { $0.instance.taskId == "c" })
        XCTAssertEqual(pa?.columnCount, 2)
        XCTAssertEqual(pb?.columnCount, 2)
        XCTAssertTrue(pa?.column != pb?.column)
        XCTAssertEqual(pc?.columnCount, 1)
        XCTAssertEqual(pc?.column, 0)
    }

    func testReportPeriodExclusiveEndFormatting() {
        XCTAssertEqual(VitalDate.displayReportPeriod(start: "2026-12-31", end: "2027-01-01"), "2026-12-31")
        XCTAssertEqual(VitalDate.displayReportPeriod(start: "2026-12-28", end: "2027-01-04"), "2026-12-28 ~ 2027-01-03")
        XCTAssertEqual(VitalDate.displayReportPeriod(start: "2026-12-31", end: "2026-12-31"), "2026-12-31")
    }

    @MainActor
    func testHHMMNormalizationAndInboxMimeWhitelist() {
        XCTAssertEqual(VitalStore.normalizedHHMM("7:00"), "07:00")
        XCTAssertEqual(VitalStore.normalizedHHMM("22:30"), "22:30")
        XCTAssertEqual(VitalStore.normalizedHHMM("22：30"), "22:30")
        XCTAssertNil(VitalStore.normalizedHHMM("25:00"))
        XCTAssertNil(VitalStore.normalizedHHMM("not-a-time"))
        XCTAssertTrue(VitalStore.supportedInboxAssetMimes.contains("image/png"))
        XCTAssertTrue(VitalStore.supportedInboxAssetMimes.contains("video/mp4"))
        XCTAssertFalse(VitalStore.supportedInboxAssetMimes.contains("application/pdf"))
    }

    @MainActor
    func testPriorityScaleMatchesVitalServerAndClearDueFieldsExclusive() {
        // Vital server scale: 0 = 紧急, 1 = 高, 2 = 中, 3 = 普通 (default)
        XCTAssertEqual(TaskSchedule.defaultTaskPriority, 3)
        XCTAssertEqual(Theme.priorityLabel(0), "紧急")
        XCTAssertEqual(Theme.priorityLabel(1), "高")
        XCTAssertEqual(Theme.priorityLabel(2), "中")
        XCTAssertEqual(Theme.priorityLabel(3), "普通")
        XCTAssertTrue(Theme.isElevatedPriority(0))
        XCTAssertTrue(Theme.isElevatedPriority(1))
        XCTAssertTrue(Theme.isElevatedPriority(2))
        XCTAssertFalse(Theme.isElevatedPriority(3))

        let now = "2026-12-31T08:00:00Z"
        let presetTask = VitalTask(
            id: "t-preset", listId: "l1", parentId: nil, outcomeId: nil,
            title: "A", notes: "", status: .todo, priority: 3, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: now, startAt: nil, reminderMode: "due", reminderOffsetMinutes: nil, reminderAt: now,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: "FREQ=DAILY", recurrenceKind: "daily", recurrenceDtstart: now,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: now, updatedAt: now
        )
        let f1 = TaskSchedule.clearDueFields(for: presetTask)
        XCTAssertFalse(f1["recurrence"] != nil && f1["recurrenceKind"] != nil)
        XCTAssertNotNil(f1["recurrenceKind"])

        let customTask = VitalTask(
            id: "t-custom", listId: "l1", parentId: nil, outcomeId: nil,
            title: "B", notes: "", status: .todo, priority: 3, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: now, startAt: nil, reminderMode: "due", reminderOffsetMinutes: nil, reminderAt: now,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: "FREQ=WEEKLY;INTERVAL=2", recurrenceKind: nil, recurrenceDtstart: now,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: now, updatedAt: now
        )
        let f2 = TaskSchedule.clearDueFields(for: customTask)
        XCTAssertFalse(f2["recurrence"] != nil && f2["recurrenceKind"] != nil)
        XCTAssertNotNil(f2["recurrence"])

        XCTAssertEqual(VitalStore.normalizedWebURL("vital.aimo.plus/guide"), "https://vital.aimo.plus/guide")
        XCTAssertEqual(VitalStore.normalizedWebURL("https://example.com/x"), "https://example.com/x")
        XCTAssertNil(VitalStore.normalizedWebURL("   "))
        XCTAssertNil(VitalStore.normalizedWebURL("just plain text"))
    }

    @MainActor
    func testVitalTimeOptionsAndReschedulePreservePrecision() {
        let with37 = VitalTimeOptions.minuteChoices(including: 37)
        XCTAssertTrue(with37.contains(37))
        XCTAssertEqual(with37, with37.sorted())
        XCTAssertEqual(VitalTimeOptions.minuteChoices(including: 15).count, 12)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 14, minute: 30))!
        let due = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 15, minute: 15))!
        let nextDay = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9, minute: 0))!
        let timedTask = VitalTask(
            id: "t-timed", listId: "l1", parentId: nil, outcomeId: nil,
            title: "评审会", notes: "", status: .todo, priority: 1, pinned: false,
            estimateMinutes: 45, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: VitalDate.formatISO(due, timeZone: cal.timeZone),
            startAt: VitalDate.formatISO(start, timeZone: cal.timeZone),
            reminderMode: "due", reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: "2026-12-31T08:00:00Z", updatedAt: "2026-12-31T08:00:00Z"
        )
        let fields = TaskSchedule.rescheduleFields(for: timedTask, targetDay: nextDay, timeZone: cal.timeZone)
        XCTAssertEqual(fields["isAllDay"] as? Bool, false)
        let newDue = VitalDate.parseISO(fields["dueAt"] as? String)
        let newStart = VitalDate.parseISO(fields["startAt"] as? String)
        XCTAssertNotNil(newDue)
        XCTAssertNotNil(newStart)
        if let newDue, let newStart {
            XCTAssertEqual(cal.component(.hour, from: newDue), 15)
            XCTAssertEqual(cal.component(.minute, from: newDue), 15)
            XCTAssertEqual(cal.component(.hour, from: newStart), 14)
            XCTAssertEqual(cal.component(.minute, from: newStart), 30)
        }
    }

    func testSameMinuteComparisonAndCrossYearWeekBoundary() {
        var cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        cal.timeZone = tz
        let t1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 14, minute: 30, second: 45))!
        let t2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 14, minute: 31, second: 0))!
        let t3 = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 14, minute: 30, second: 0))!
        // 15-second delta crossing a minute boundary must be treated as changed!
        XCTAssertFalse(VitalDate.sameMinute(t1, t2, timeZone: tz))
        XCTAssertTrue(VitalDate.sameMinute(t1, t3, timeZone: tz))

        // Dec 28, 2026 (Mon) and Jan 1, 2027 (Fri) belong to the exact same Monday-start week!
        let dec28 = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10, minute: 0))!
        let jan01 = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 18, minute: 0))!
        XCTAssertEqual(
            VitalDate.startOfWeekYMD(for: dec28, weekStartsOn: 1, timeZone: tz),
            VitalDate.startOfWeekYMD(for: jan01, weekStartsOn: 1, timeZone: tz)
        )
        XCTAssertEqual(VitalDate.startOfWeekYMD(for: jan01, weekStartsOn: 1, timeZone: tz), "2026-12-28")
    }

    @MainActor
    func testSettingsNotificationTimeValidation() {
        XCTAssertNil(SettingsView.validateNotificationTimeInputs(quietStart: "", quietEnd: "", allDayNotifyTime: "09:00"))
        XCTAssertNil(SettingsView.validateNotificationTimeInputs(quietStart: "22:30", quietEnd: "07:30", allDayNotifyTime: "09:00"))
        XCTAssertNil(SettingsView.validateNotificationTimeInputs(quietStart: "22：30", quietEnd: "7:30", allDayNotifyTime: "9:00"))
        XCTAssertNotNil(SettingsView.validateNotificationTimeInputs(quietStart: "22:30", quietEnd: "", allDayNotifyTime: "09:00"))
        XCTAssertNotNil(SettingsView.validateNotificationTimeInputs(quietStart: "", quietEnd: "07:30", allDayNotifyTime: "09:00"))
        XCTAssertNotNil(SettingsView.validateNotificationTimeInputs(quietStart: "25:00", quietEnd: "07:30", allDayNotifyTime: "09:00"))
        XCTAssertNotNil(SettingsView.validateNotificationTimeInputs(quietStart: "", quietEnd: "", allDayNotifyTime: ""))
        XCTAssertNotNil(SettingsView.validateNotificationTimeInputs(quietStart: "", quietEnd: "", allDayNotifyTime: "24:00"))
    }

    func testVitalScheduleSummaryFormattingAndOverdue() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 10, minute: 0))!
        let yesterday = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 16, minute: 0))!
        let todayAfternoon = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 16, minute: 30))!
        let tomorrow = cal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 9, minute: 0))!

        // Empty schedule
        let empty = TaskScheduleState()
        XCTAssertEqual(VitalScheduleSummary.label(for: empty, now: now, timeZone: tz), "添加日期")
        XCTAssertFalse(VitalScheduleSummary.isOverdue(empty, isDone: false, now: now, timeZone: tz))

        // Today timed
        let todayTimed = TaskScheduleState(hasDueDate: true, dueDate: todayAfternoon, isAllDay: false)
        XCTAssertEqual(VitalScheduleSummary.label(for: todayTimed, now: now, timeZone: tz), "今天 \(VitalDate.shortTime(todayAfternoon, timeZone: tz))")
        XCTAssertTrue(VitalScheduleSummary.isToday(todayTimed, now: now, timeZone: tz))
        XCTAssertFalse(VitalScheduleSummary.isOverdue(todayTimed, isDone: false, now: now, timeZone: tz))

        // Yesterday overdue unless done
        let overdue = TaskScheduleState(hasDueDate: true, dueDate: yesterday, isAllDay: true)
        XCTAssertEqual(VitalScheduleSummary.label(for: overdue, now: now, timeZone: tz), "昨天")
        XCTAssertTrue(VitalScheduleSummary.isOverdue(overdue, isDone: false, now: now, timeZone: tz))
        XCTAssertFalse(VitalScheduleSummary.isOverdue(overdue, isDone: true, now: now, timeZone: tz))

        // Multi-day all-day range
        let range = TaskScheduleState(hasDueDate: true, dueDate: tomorrow, hasStartDate: true, startDate: now, isAllDay: true)
        XCTAssertEqual(VitalScheduleSummary.label(for: range, now: now, timeZone: tz), "今天 – 明天")

        // Reminder & recurrence micro labels
        XCTAssertEqual(VitalScheduleSummary.shortReminderLabel(mode: "offset", offsetMinutes: 15), "15分前")
        XCTAssertEqual(VitalScheduleSummary.shortReminderLabel(mode: "offset", offsetMinutes: 1440), "1天前")
        XCTAssertEqual(VitalScheduleSummary.shortRecurrenceLabel("weekly"), "每周")
        XCTAssertNil(VitalScheduleSummary.shortReminderLabel(mode: "none", offsetMinutes: 15))
    }

    func testNextMondayComputation() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz

        // 2026-12-27 (Sun), 2026-12-28 (Mon), 2026-12-30 (Wed), 2027-01-02 (Sat)
        let sunday = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 15, minute: 30))!
        let monday = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 9, minute: 45))!
        let wednesday = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 18, minute: 0))!
        let saturday = cal.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 21, minute: 15))!

        XCTAssertEqual(cal.component(.weekday, from: sunday), 1)
        XCTAssertEqual(cal.component(.weekday, from: monday), 2)
        XCTAssertEqual(cal.component(.weekday, from: wednesday), 4)
        XCTAssertEqual(cal.component(.weekday, from: saturday), 7)

        let fromSun = VitalDate.nextMonday(from: sunday, timeZone: tz)
        let fromMon = VitalDate.nextMonday(from: monday, timeZone: tz)
        let fromWed = VitalDate.nextMonday(from: wednesday, timeZone: tz)
        let fromSat = VitalDate.nextMonday(from: saturday, timeZone: tz)

        XCTAssertEqual(VitalDate.ymd(fromSun, timeZone: tz), "2026-12-28") // +1 day
        XCTAssertEqual(VitalDate.ymd(fromMon, timeZone: tz), "2027-01-04") // +7 days
        XCTAssertEqual(VitalDate.ymd(fromWed, timeZone: tz), "2027-01-04") // +5 days
        XCTAssertEqual(VitalDate.ymd(fromSat, timeZone: tz), "2027-01-04") // +2 days

        for candidate in [fromSun, fromMon, fromWed, fromSat] {
            XCTAssertEqual(cal.component(.weekday, from: candidate), 2)
            XCTAssertEqual(cal.component(.hour, from: candidate), 0)
            XCTAssertEqual(cal.component(.minute, from: candidate), 0)
        }
    }

    @MainActor
    func testTimezoneAwareDateFormattingAndReschedule() throws {
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let auckland = try XCTUnwrap(TimeZone(identifier: "Pacific/Auckland"))

        // 1. `VitalDate.relativeDueLabel` formats both day label and clock time consistently in explicit timezones.
        // `now` = 2026-12-31T10:00:00Z (Shanghai: Dec 31 18:00; Los Angeles: Dec 31 02:00)
        // `due` = 2026-12-31T17:30:00Z (Shanghai: Jan 01 01:30 -> "明天 01:30"; Los Angeles: Dec 31 09:30 -> "今天 09:30")
        let now = try XCTUnwrap(VitalDate.parseISO("2026-12-31T10:00:00Z"))
        let futureDueISO = "2026-12-31T17:30:00Z"
        let futureDueDate = try XCTUnwrap(VitalDate.parseISO(futureDueISO))

        let shanghaiLabel = try XCTUnwrap(VitalDate.relativeDueLabel(dueAt: futureDueISO, isAllDay: false, now: now, timeZone: shanghai))
        XCTAssertEqual(shanghaiLabel.text, "明天 01:30")
        XCTAssertFalse(shanghaiLabel.overdue)

        let laLabel = try XCTUnwrap(VitalDate.relativeDueLabel(dueAt: futureDueISO, isAllDay: false, now: now, timeZone: losAngeles))
        XCTAssertEqual(laLabel.text, "今天 09:30")
        XCTAssertFalse(laLabel.overdue)

        XCTAssertEqual(VitalDate.shortTime(futureDueDate, timeZone: shanghai), "01:30")
        XCTAssertEqual(VitalDate.shortTime(futureDueDate, timeZone: losAngeles), "09:30")
        XCTAssertEqual(VitalDate.shortDate(futureDueDate, timeZone: shanghai), "1月1日")
        XCTAssertEqual(VitalDate.shortDate(futureDueDate, timeZone: losAngeles), "12月31日")
        XCTAssertEqual(VitalDate.shortDateTime(futureDueDate, timeZone: shanghai), "1月1日 01:30")
        XCTAssertEqual(VitalDate.shortDateTime(futureDueDate, timeZone: losAngeles), "12月31日 09:30")

        // Overdue instant on the same day in both timezones
        let overdueISO = "2026-12-31T08:15:00Z"
        let shanghaiOverdue = try XCTUnwrap(VitalDate.relativeDueLabel(dueAt: overdueISO, isAllDay: false, now: now, timeZone: shanghai))
        XCTAssertEqual(shanghaiOverdue.text, "今天 16:15")
        XCTAssertTrue(shanghaiOverdue.overdue)

        let laOverdue = try XCTUnwrap(VitalDate.relativeDueLabel(dueAt: overdueISO, isAllDay: false, now: now, timeZone: losAngeles))
        XCTAssertEqual(laOverdue.text, "今天 00:15")
        XCTAssertTrue(laOverdue.overdue)

        // 2. `nextMonday(..., timeZone:)` -> `TaskSchedule.rescheduleFields(..., timeZone:)` always yields Monday's YMD
        // regardless of host `TimeZone.current` (Shanghai 00:00+08 is Sun in UTC/US; Auckland 00:00+13 is Sun in Shanghai).
        let refWed = try XCTUnwrap(VitalDate.parseISO("2026-12-30T10:00:00Z"))
        let monShanghai = VitalDate.nextMonday(from: refWed, timeZone: shanghai)
        let monAuckland = VitalDate.nextMonday(from: refWed, timeZone: auckland)

        let allDayTask = VitalTask(
            id: "t-tz-allday", listId: "l1", parentId: nil, outcomeId: nil,
            title: "周一例会准备", notes: "", status: .todo, priority: 2, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: "2026-12-30T00:00:00+08:00", startAt: nil,
            reminderMode: "none", reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: true, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: "2026-12-30T00:00:00Z", updatedAt: "2026-12-30T00:00:00Z"
        )

        let shanghaiReschedule = TaskSchedule.rescheduleFields(for: allDayTask, targetDay: monShanghai, timeZone: shanghai)
        XCTAssertEqual(shanghaiReschedule["dueYmd"] as? String, "2027-01-04")
        XCTAssertEqual(shanghaiReschedule["isAllDay"] as? Bool, true)

        let aucklandReschedule = TaskSchedule.rescheduleFields(for: allDayTask, targetDay: monAuckland, timeZone: auckland)
        XCTAssertEqual(aucklandReschedule["dueYmd"] as? String, "2027-01-04")
        XCTAssertEqual(aucklandReschedule["isAllDay"] as? Bool, true)

        // Timed task rescheduling preserves hour/minute in the target timezone
        var aucklandCal = Calendar(identifier: .gregorian)
        aucklandCal.timeZone = auckland
        let origStart = try XCTUnwrap(aucklandCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 9, minute: 15)))
        let origDue = try XCTUnwrap(aucklandCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 10, minute: 45)))
        let timedTask = VitalTask(
            id: "t-tz-timed", listId: "l1", parentId: nil, outcomeId: nil,
            title: "跨时区评审", notes: "", status: .todo, priority: 1, pinned: false,
            estimateMinutes: 90, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: VitalDate.formatISO(origDue, timeZone: auckland),
            startAt: VitalDate.formatISO(origStart, timeZone: auckland),
            reminderMode: "due", reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: false, timezone: "Pacific/Auckland", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 1, tagIds: [], deletedAt: nil,
            createdAt: "2026-12-30T00:00:00Z", updatedAt: "2026-12-30T00:00:00Z"
        )
        let timedFields = TaskSchedule.rescheduleFields(for: timedTask, targetDay: monAuckland, timeZone: auckland)
        XCTAssertEqual(timedFields["isAllDay"] as? Bool, false)
        let shiftedDue = try XCTUnwrap(VitalDate.parseISO(timedFields["dueAt"] as? String))
        let shiftedStart = try XCTUnwrap(VitalDate.parseISO(timedFields["startAt"] as? String))
        XCTAssertEqual(VitalDate.ymd(shiftedDue, timeZone: auckland), "2027-01-04")
        XCTAssertEqual(aucklandCal.component(.hour, from: shiftedDue), 10)
        XCTAssertEqual(aucklandCal.component(.minute, from: shiftedDue), 45)
        XCTAssertEqual(aucklandCal.component(.hour, from: shiftedStart), 9)
        XCTAssertEqual(aucklandCal.component(.minute, from: shiftedStart), 15)

        // 3. `TaskSchedule.clearDueFields(for:)` clears both `dueAt` and `startAt`.
        let cleared = TaskSchedule.clearDueFields(for: timedTask)
        XCTAssertTrue(cleared["dueAt"] is NSNull)
        XCTAssertTrue(cleared["startAt"] is NSNull)
        XCTAssertEqual(cleared["reminderMode"] as? String, "none")
    }

    func testV10VitalSchemeCaseInsensitiveAndInboxJobsAndLinkNormalization() {
        // Unified `vital://` parsing directly inside `VitalProtocol.parseAppRoute` (case-insensitive)
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "vital://TODOS?task=123"), .todos(listId: nil, taskId: "123"))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "VITAL://Todos?task="), .todos(listId: nil, taskId: nil))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "vital://inbox/jobs"), .inbox(itemId: nil))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "/inbox/JOBS"), .inbox(itemId: nil))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "vital://inbox/inb-42"), .inbox(itemId: "inb-42"))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "vital://REPORTS/rep-9"), .reports(reportId: "rep-9"))
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "vital://HABITS"), .habits)
        XCTAssertEqual(VitalProtocol.parseAppRoute(from: "vital://Schedule"), .schedule)
        XCTAssertEqual(VitalProtocol.routePath(fromVitalURLString: "vital://todos?task=abc"), "/todos?task=abc")
        XCTAssertNil(VitalProtocol.routePath(fromVitalURLString: "https://vital.aimo.plus/todos"))

        // Link URL normalizer (`VitalMarkdownEditor.normalizedLinkURL`)
        XCTAssertEqual(VitalMarkdownEditor.normalizedLinkURL("https://example.com/a"), "https://example.com/a")
        XCTAssertEqual(VitalMarkdownEditor.normalizedLinkURL("http://localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(VitalMarkdownEditor.normalizedLinkURL("mailto:hi@example.com"), "mailto:hi@example.com")
        XCTAssertEqual(VitalMarkdownEditor.normalizedLinkURL("vital://todos?task=1"), "vital://todos?task=1")
        XCTAssertEqual(VitalMarkdownEditor.normalizedLinkURL("/api/v1/uploads/abc"), "/api/v1/uploads/abc")
        XCTAssertEqual(VitalMarkdownEditor.normalizedLinkURL("#section-1"), "#section-1")
        XCTAssertEqual(VitalMarkdownEditor.normalizedLinkURL("github.com/ximing/vital"), "https://github.com/ximing/vital")
        XCTAssertNil(VitalMarkdownEditor.normalizedLinkURL("javascript:alert(1)"))
        XCTAssertNil(VitalMarkdownEditor.normalizedLinkURL("data:text/html,hi"))
        XCTAssertNil(VitalMarkdownEditor.normalizedLinkURL("file:///etc/passwd"))
        XCTAssertNil(VitalMarkdownEditor.normalizedLinkURL("//evil.example/path"))
        XCTAssertNil(VitalMarkdownEditor.normalizedLinkURL("not a url"))
        XCTAssertNil(VitalMarkdownEditor.normalizedLinkURL("   "))
    }

    func testV11LinkParenthesesEscapingAndChecklistPrefix() {
        // P2-21: Wikipedia / bracketed URLs escape parentheses so `[title](url)` stays valid Markdown
        XCTAssertEqual(
            VitalMarkdownEditor.normalizedLinkURL("https://en.wikipedia.org/wiki/Swift_(programming_language)"),
            "https://en.wikipedia.org/wiki/Swift_%28programming_language%29"
        )
        XCTAssertNil(VitalMarkdownEditor.normalizedLinkURL("javascript:alert(1)"))

        // P2-16: Prefix-based checklist parsing avoids false positive on `- [ ] fix [x] bug`
        let unchecked = MarkdownDocumentView.parseChecklistLine("- [ ] fix [x] bug")
        XCTAssertEqual(unchecked?.checked, false)
        XCTAssertEqual(unchecked?.content, "fix [x] bug")

        let checkedPlus = MarkdownDocumentView.parseChecklistLine("+ [X] done task")
        XCTAssertEqual(checkedPlus?.checked, true)
        XCTAssertEqual(checkedPlus?.content, "done task")

        XCTAssertNil(MarkdownDocumentView.parseChecklistLine("plain [x] text"))
    }
}
