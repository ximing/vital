import Foundation
import Observation
import os
import XCTest
@testable import VitalMac

@MainActor
final class SyncAndDraftTests: XCTestCase {
    func testAccountStoreIsolatesDraftsAndCursorsPerAccount() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AccountStore(baseDirectory: tempDir)
        let draftA = TaskDraft(taskId: "t1", title: "A 的草稿", notes: "笔记 A", baseUpdatedAt: "2026-12-31T08:00:00Z", savedAt: Date())
        let draftB = TaskDraft(taskId: "t1", title: "B 的草稿", notes: "笔记 B", baseUpdatedAt: "2026-12-31T08:00:00Z", savedAt: Date())

        store.saveTaskDraft(draftA, origin: "https://vital.aimo.plus", userId: "user-a", immediate: true)
        store.saveTaskDraft(draftB, origin: "https://vital.aimo.plus", userId: "user-b", immediate: true)
        store.saveSyncCursor("s1|2026-12-31T08:00:00Z||2026-12-31T08:00:00Z||2026-12-31T08:00:00Z|", origin: "https://vital.aimo.plus", userId: "user-a")
        store.flushAllSync()

        // Reload via fresh AccountStore instance to verify real disk persistence
        let freshStore = AccountStore(baseDirectory: tempDir)
        XCTAssertEqual(freshStore.loadTaskDrafts(origin: "https://vital.aimo.plus", userId: "user-a")["t1"]?.title, "A 的草稿")
        XCTAssertEqual(freshStore.loadTaskDrafts(origin: "https://vital.aimo.plus", userId: "user-b")["t1"]?.title, "B 的草稿")
        XCTAssertNotNil(freshStore.loadSyncCursor(origin: "https://vital.aimo.plus", userId: "user-a"))
        XCTAssertNil(freshStore.loadSyncCursor(origin: "https://vital.aimo.plus", userId: "user-b"))

        store.removeTaskDraft(taskId: "t1", origin: "https://vital.aimo.plus", userId: "user-a")
        store.flushAllSync()
        XCTAssertTrue(store.loadTaskDrafts(origin: "https://vital.aimo.plus", userId: "user-a").isEmpty)
        XCTAssertEqual(store.loadTaskDrafts(origin: "https://vital.aimo.plus", userId: "user-b")["t1"]?.title, "B 的草稿")
    }

    func testOfflineQueueAndCalendarFilterPersistence() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-queue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AccountStore(baseDirectory: tempDir)
        let op = OfflineOperation(kind: .createTask, payload: ["title": "离线任务", "listId": "l1"], label: "离线任务")
        XCTAssertEqual(op.displaySummary, "新建任务：离线任务")
        store.saveOfflineQueue([op], origin: "https://vital.aimo.plus", userId: "u1")
        store.saveSelectedCalendarIds(["cal-work", "cal-home"], origin: "https://vital.aimo.plus", userId: "u1")
        let cachedList = VitalList(id: "list-inbox-1", kind: "inbox", name: "收集箱", color: nil, icon: nil, parentId: nil, sortOrder: 0, pinned: false, isArchived: false, createdAt: nil, updatedAt: nil)
        store.saveCachedLists([cachedList], origin: "https://vital.aimo.plus", userId: "u1")
        store.flushAllSync()

        let fresh = AccountStore(baseDirectory: tempDir)
        let loadedQueue = fresh.loadOfflineQueue(origin: "https://vital.aimo.plus", userId: "u1")
        XCTAssertEqual(loadedQueue.count, 1)
        XCTAssertEqual(loadedQueue.first?.payload["title"], "离线任务")
        XCTAssertEqual(fresh.loadCachedLists(origin: "https://vital.aimo.plus", userId: "u1").first?.id, "list-inbox-1")

        let loadedCals = fresh.loadSelectedCalendarIds(origin: "https://vital.aimo.plus", userId: "u1")
        XCTAssertEqual(loadedCals, Set(["cal-work", "cal-home"]))
    }

    func testReportDraftRoundTrip() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-report-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AccountStore(baseDirectory: tempDir)
        let rep = ReportDraft(reportId: "r-1", title: "12月31日复盘", bodyMd: "- 完成 Swift 客户端首期", baseRevision: 3, savedAt: Date())
        store.saveReportDraft(rep, origin: "https://vital.aimo.plus", userId: "u1")

        let loaded = store.loadReportDrafts(origin: "https://vital.aimo.plus", userId: "u1")["r-1"]
        XCTAssertEqual(loaded?.title, "12月31日复盘")
        XCTAssertEqual(loaded?.baseRevision, 3)
    }

    func testNotificationEngineDeduplicatesAndScansDueTasks() {
        let engine = NotificationEngine()
        var triggered: [StickyAlertItem] = []
        engine.onTriggerStickyAlert = { triggered.append($0) }

        let now = Date()
        let twoMinutesAgo = VitalDate.formatISOUTC(now.addingTimeInterval(-120))
        let task = VitalTask(
            id: "task-due-1",
            listId: "list-1",
            parentId: nil,
            outcomeId: nil,
            title: "提交架构评审",
            notes: "",
            status: .todo,
            priority: 2,
            pinned: false,
            estimateMinutes: 30,
            deferCount: 0,
            delegable: false,
            habitId: nil,
            habitSeq: nil,
            calendarKey: nil,
            agentScheduled: false,
            isMilestone: false,
            dueAt: twoMinutesAgo,
            startAt: nil,
            reminderMode: "due",
            reminderOffsetMinutes: nil,
            reminderAt: twoMinutesAgo,
            isAllDay: false,
            timezone: "Asia/Shanghai",
            recurrence: nil,
            recurrenceKind: nil,
            recurrenceDtstart: nil,
            completedAt: nil,
            completionId: nil,
            sortOrder: 0,
            tagIds: [],
            deletedAt: nil,
            createdAt: twoMinutesAgo,
            updatedAt: twoMinutesAgo
        )

        let first = engine.scanDueTasks([task], now: now, stickyEnabled: true, systemNotificationsEnabled: false)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(triggered.count, 1)

        // Second scan must deduplicate
        let second = engine.scanDueTasks([task], now: now, stickyEnabled: true, systemNotificationsEnabled: false)
        XCTAssertEqual(second.count, 0)
        XCTAssertEqual(triggered.count, 1)
    }

    func testOffsetReminderScanAndCrossChannelDedupe() {
        let engine = NotificationEngine()
        var triggered: [StickyAlertItem] = []
        engine.onTriggerStickyAlert = { triggered.append($0) }

        let now = Date()
        // Due in 13 minutes with 15-minute offset reminder (so trigger was 2 minutes ago; server sets `reminderAt: nil`)
        let dueIn13m = VitalDate.formatISOUTC(now.addingTimeInterval(13 * 60))
        let task = VitalTask(
            id: "task-offset-1",
            listId: "list-1",
            parentId: nil,
            outcomeId: nil,
            title: "周会前准备",
            notes: "",
            status: .todo,
            priority: 2,
            pinned: false,
            estimateMinutes: 30,
            deferCount: 0,
            delegable: false,
            habitId: nil,
            habitSeq: nil,
            calendarKey: nil,
            agentScheduled: false,
            isMilestone: false,
            dueAt: dueIn13m,
            startAt: nil,
            reminderMode: "offset",
            reminderOffsetMinutes: 15,
            reminderAt: nil,
            isAllDay: false,
            timezone: "Asia/Shanghai",
            recurrence: nil,
            recurrenceKind: nil,
            recurrenceDtstart: nil,
            completedAt: nil,
            completionId: nil,
            sortOrder: 0,
            tagIds: [],
            deletedAt: nil,
            createdAt: dueIn13m,
            updatedAt: dueIn13m
        )

        // First, offset reminder fires locally
        let fired = engine.scanDueTasks([task], now: now, stickyEnabled: true, systemNotificationsEnabled: false)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(triggered.count, 1)

        // Subsequent WS `notify` for the same task within 10 minutes must be deduplicated
        let wsAlert = StickyAlertItem(
            id: "ws-server-notif-999",
            title: "周会前准备",
            body: "距离到期还有 15 分钟",
            url: "/todos/lists/list-1?task=task-offset-1"
        )
        let delivered = engine.deliver(alert: wsAlert, stickyEnabled: true, systemNotificationsEnabled: false, now: now.addingTimeInterval(30))
        XCTAssertFalse(delivered)
        XCTAssertEqual(triggered.count, 1)
    }

    func testNotificationEngineRespectsReminderModeNoneAndNoDoubleFireOffset() {
        let engine = NotificationEngine()
        var triggered: [StickyAlertItem] = []
        engine.onTriggerStickyAlert = { triggered.append($0) }

        let now = Date()
        let twoMinutesAgo = VitalDate.formatISOUTC(now.addingTimeInterval(-120))
        let silentTask = VitalTask(
            id: "task-silent-1", listId: "l1", parentId: nil, outcomeId: nil,
            title: "无需提醒的任务", notes: "", status: .todo, priority: 3, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: twoMinutesAgo, startAt: nil, reminderMode: "none", reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: twoMinutesAgo, updatedAt: twoMinutesAgo
        )
        let offsetTaskAtDue = VitalTask(
            id: "task-offset-due", listId: "l1", parentId: nil, outcomeId: nil,
            title: "已过提前提醒窗口的任务", notes: "", status: .todo, priority: 2, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: twoMinutesAgo, startAt: nil, reminderMode: "offset", reminderOffsetMinutes: 15, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 1, tagIds: [], deletedAt: nil,
            createdAt: twoMinutesAgo, updatedAt: twoMinutesAgo
        )

        let fired = engine.scanDueTasks([silentTask, offsetTaskAtDue], now: now, stickyEnabled: true, systemNotificationsEnabled: false)
        XCTAssertEqual(fired.count, 0)
        XCTAssertEqual(triggered.count, 0)
    }

    func testNotificationEngineHonorsQuietHoursAndServerPrefs() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let overnightPrefs = NotificationPrefs(
            taskRemind: true,
            taskDue: true,
            quietHoursStart: "22:00",
            quietHoursEnd: "07:00"
        )
        let lateNight = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 30))!
        let earlyMorning = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 6, minute: 15))!
        let midday = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12, minute: 0))!

        XCTAssertTrue(NotificationEngine.isInQuietHours(prefs: overnightPrefs, now: lateNight, calendar: cal))
        XCTAssertTrue(NotificationEngine.isInQuietHours(prefs: overnightPrefs, now: earlyMorning, calendar: cal))
        XCTAssertFalse(NotificationEngine.isInQuietHours(prefs: overnightPrefs, now: midday, calendar: cal))

        let engine = NotificationEngine()
        let twoMinutesBeforeMidday = VitalDate.formatISOUTC(midday.addingTimeInterval(-120))
        let unsetModeDueTask = VitalTask(
            id: "task-due-pref", listId: "l1", parentId: nil, outcomeId: nil,
            title: "到期任务", notes: "", status: .todo, priority: 2, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: twoMinutesBeforeMidday, startAt: nil, reminderMode: nil, reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: twoMinutesBeforeMidday, updatedAt: twoMinutesBeforeMidday
        )
        let mutedDuePrefs = NotificationPrefs(taskRemind: true, taskDue: false)
        let blockedByPref = engine.scanDueTasks([unsetModeDueTask], now: midday, stickyEnabled: true, systemNotificationsEnabled: false, prefs: mutedDuePrefs, timeZone: cal.timeZone)
        XCTAssertEqual(blockedByPref.count, 0)

        let allowed = engine.scanDueTasks([unsetModeDueTask], now: midday, stickyEnabled: true, systemNotificationsEnabled: false, prefs: overnightPrefs, timeZone: cal.timeZone)
        XCTAssertEqual(allowed.count, 1)

        // All-day task fires at configured `allDayNotifyTime` (e.g. 09:30)
        let allDayMorning = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 32))!
        let createdEarlier = VitalDate.formatISOUTC(cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 20, minute: 0))!)
        let allDayTask = VitalTask(
            id: "task-allday-1", listId: "l1", parentId: nil, outcomeId: nil,
            title: "提交年报", notes: "", status: .todo, priority: 2, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: VitalDate.formatISOUTC(cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 0, minute: 0))!),
            startAt: nil, reminderMode: "due", reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: true, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: createdEarlier, updatedAt: createdEarlier
        )
        let allDayPrefs = NotificationPrefs(taskRemind: true, taskDue: true, allDayNotifyTime: "09:30")
        let allDayFired = engine.scanDueTasks([allDayTask], now: allDayMorning, stickyEnabled: true, systemNotificationsEnabled: false, prefs: allDayPrefs, timeZone: cal.timeZone)
        XCTAssertEqual(allDayFired.count, 1)

        // Stage-aware dedup: offset alert 5 minutes before due must NOT suppress the due alert 5 minutes later
        let offsetAlert = StickyAlertItem(id: "local:offset:t-stage:due:5", title: "站会", body: "距离任务到期还有 5 分钟", url: "/todos/lists/l1?task=t-stage")
        let dueAlert = StickyAlertItem(id: "local:due:t-stage:due", title: "站会", body: "任务已到期", url: "/todos/lists/l1?task=t-stage")
        XCTAssertTrue(engine.deliver(alert: offsetAlert, stickyEnabled: false, systemNotificationsEnabled: false, now: midday))
        XCTAssertTrue(engine.deliver(alert: dueAlert, stickyEnabled: false, systemNotificationsEnabled: false, now: midday.addingTimeInterval(300)))
    }

    func testWSNotifyCrossChannelStageDeduplication() {
        let engine = NotificationEngine()
        var triggered: [StickyAlertItem] = []
        engine.onTriggerStickyAlert = { triggered.append($0) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12, minute: 0))!
        let createdEarlier = VitalDate.formatISOUTC(now.addingTimeInterval(-3600))

        // 1. Task title itself contains "到期": WS `notify` ("任务提醒") must still deduplicate with local offset reminder.
        let dueIn13m = VitalDate.formatISOUTC(now.addingTimeInterval(13 * 60))
        let passportOffsetTask = VitalTask(
            id: "task-passport-1", listId: "list-1", parentId: nil, outcomeId: nil,
            title: "办理护照到期换发", notes: "", status: .todo, priority: 2, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: dueIn13m, startAt: nil, reminderMode: "offset", reminderOffsetMinutes: 15, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: createdEarlier, updatedAt: createdEarlier
        )
        let firedOffset = engine.scanDueTasks([passportOffsetTask], now: now, stickyEnabled: true, systemNotificationsEnabled: false, timeZone: cal.timeZone)
        XCTAssertEqual(firedOffset.count, 1)
        XCTAssertEqual(triggered.count, 1)

        let wsRemindPassport = StickyAlertItem(
            id: "ws-notif-passport-remind",
            title: "任务提醒",
            body: "「办理护照到期换发」提醒到了（2026-12-31 12:00）",
            url: "/todos/lists/list-1?task=task-passport-1"
        )
        XCTAssertFalse(
            engine.deliver(alert: wsRemindPassport, stickyEnabled: true, systemNotificationsEnabled: false, now: now.addingTimeInterval(30))
        )
        XCTAssertEqual(triggered.count, 1)

        // 2. Explicit `reminderMode == "due"` local reminder must deduplicate with WS `notify` ("任务提醒").
        let twoMinutesAgo = VitalDate.formatISOUTC(now.addingTimeInterval(-120))
        let explicitDueTask = VitalTask(
            id: "task-mode-due-1", listId: "list-1", parentId: nil, outcomeId: nil,
            title: "提交月度预算", notes: "", status: .todo, priority: 2, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: twoMinutesAgo, startAt: nil, reminderMode: "due", reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 1, tagIds: [], deletedAt: nil,
            createdAt: createdEarlier, updatedAt: createdEarlier
        )
        let firedDueMode = engine.scanDueTasks([explicitDueTask], now: now, stickyEnabled: true, systemNotificationsEnabled: false, timeZone: cal.timeZone)
        XCTAssertEqual(firedDueMode.count, 1)
        XCTAssertEqual(triggered.count, 2)

        let wsRemindForDueMode = StickyAlertItem(
            id: "ws-notif-mode-due-remind",
            title: "任务提醒",
            body: "「提交月度预算」提醒到了（2026-12-31 11:58）",
            url: "/todos/lists/list-1?task=task-mode-due-1"
        )
        XCTAssertFalse(
            engine.deliver(alert: wsRemindForDueMode, stickyEnabled: true, systemNotificationsEnabled: false, now: now.addingTimeInterval(30))
        )
        XCTAssertEqual(triggered.count, 2)

        // 3. WS `notify` ("任务到期") 5 minutes after a local offset reminder belongs to "due" vs "remind" stage and must NOT be swallowed.
        let dueIn5m = VitalDate.formatISOUTC(now.addingTimeInterval(5 * 60))
        let stageTask = VitalTask(
            id: "task-stage-sep-1", listId: "list-1", parentId: nil, outcomeId: nil,
            title: "站会同步", notes: "", status: .todo, priority: 2, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: dueIn5m, startAt: nil, reminderMode: "offset", reminderOffsetMinutes: 5, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 2, tagIds: [], deletedAt: nil,
            createdAt: createdEarlier, updatedAt: createdEarlier
        )
        let firedStageOffset = engine.scanDueTasks([stageTask], now: now, stickyEnabled: true, systemNotificationsEnabled: false, timeZone: cal.timeZone)
        XCTAssertEqual(firedStageOffset.count, 1)
        XCTAssertEqual(triggered.count, 3)

        let wsDueFiveMinutesLater = StickyAlertItem(
            id: "ws-notif-stage-due",
            title: "任务到期",
            body: "「站会同步」到期（2026-12-31 12:05）",
            url: "/todos/lists/list-1?task=task-stage-sep-1"
        )
        XCTAssertTrue(
            engine.deliver(alert: wsDueFiveMinutesLater, stickyEnabled: true, systemNotificationsEnabled: false, now: now.addingTimeInterval(5 * 60))
        )
        XCTAssertEqual(triggered.count, 4)
    }

    func testOpenInboxItemDeepLinkSwitchesSection() async {
        let store = VitalStore(persistPreferences: false)
        store.activeSection = .today
        await store.openInboxItemDeepLink(itemId: "inb-demo-1")
        XCTAssertEqual(store.activeSection, .inbox)
    }

    func makeTestTask(
        id: String,
        listId: String = "list-work",
        parentId: String? = nil,
        title: String,
        status: TaskStatus = .todo,
        priority: Int = 2,
        pinned: Bool = false,
        dueAt: String? = nil,
        isAllDay: Bool = true,
        updatedAt: String
    ) -> VitalTask {
        VitalTask(
            id: id,
            listId: listId,
            parentId: parentId,
            outcomeId: nil,
            title: title,
            notes: "",
            status: status,
            priority: priority,
            pinned: pinned,
            estimateMinutes: nil,
            deferCount: 0,
            delegable: false,
            habitId: nil,
            habitSeq: nil,
            calendarKey: nil,
            agentScheduled: false,
            isMilestone: false,
            dueAt: dueAt,
            startAt: nil,
            reminderMode: "none",
            reminderOffsetMinutes: nil,
            reminderAt: nil,
            isAllDay: isAllDay,
            timezone: "Asia/Shanghai",
            recurrence: nil,
            recurrenceKind: nil,
            recurrenceDtstart: nil,
            completedAt: nil,
            completionId: nil,
            sortOrder: 0,
            tagIds: [],
            deletedAt: nil,
            createdAt: updatedAt,
            updatedAt: updatedAt
        )
    }

    func makeStubbedStore(tempDir: URL) -> VitalStore {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockVitalStoreAPIProtocol.self]
        let session = URLSession(configuration: cfg)
        let store = VitalStore(transport: session, baseStorageDirectory: tempDir, persistPreferences: false)
        let user = UserProfile(
            id: "u-test",
            email: "test@vital.plus",
            displayName: "测试用户",
            timezone: "Asia/Shanghai"
        )
        store.activateSession(
            StoredSession(
                origin: "https://vital.aimo.plus",
                accessToken: "test-access-token",
                refreshToken: "test-refresh-token",
                user: user
            ),
            persistToKeychain: false
        )
        return store
    }

    func testSelectTaskPreservesDatelessSubtaskOfPinnedParentAndEvictsOnUnrelatedSwitch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-pin-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let now = Date()
        let todayISO = VitalDate.formatISOUTC(now)
        let futureISO = VitalDate.formatISOUTC(now.addingTimeInterval(2 * 86_400))
        let patchedAt = VitalDate.formatISOUTC(now.addingTimeInterval(15))

        let parent = makeTestTask(id: "parent-1", title: "父任务", dueAt: todayISO, updatedAt: todayISO)
        let datelessChild = makeTestTask(id: "child-1", parentId: parent.id, title: "无日期子任务", dueAt: nil, updatedAt: todayISO)
        let otherToday = makeTestTask(id: "other-1", title: "今日其他任务", dueAt: todayISO, updatedAt: todayISO)
        var movedParent = parent
        movedParent.dueAt = futureISO
        movedParent.updatedAt = patchedAt

        let movedParentData = try JSONEncoder().encode(movedParent)
        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calendarData = try JSONEncoder().encode(CalendarResponse(instances: []))
        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(parent.id)" {
                return (200, movedParentData)
            }
            if path == "/api/v1/tasks/counts" {
                return (200, countsData)
            }
            if path == "/api/v1/tasks/calendar" {
                return (200, calendarData)
            }
            return (404, Data())
        }

        store.selectedListId = SmartListId.today.rawValue
        store.tasks = [parent, datelessChild, otherToday]
        store.selectedTaskId = parent.id

        // Auto-save moves parent out of `smart:today` while keeping it pinned in place
        let updated = await store.updateTask(
            parent,
            fields: ["dueAt": futureISO],
            silentToast: true,
            draftMode: .preserveEditorManaged,
            keepSelectedInPlace: true
        )
        XCTAssertEqual(updated?.dueAt, futureISO)
        XCTAssertTrue(store.tasks.contains(where: { $0.id == parent.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == datelessChild.id }))

        // Clicking the dateless subtask of the pinned parent must NOT evict the target subtask or its parent
        store.selectTask(datelessChild.id)
        XCTAssertEqual(store.selectedTaskId, datelessChild.id)
        XCTAssertTrue(store.tasks.contains(where: { $0.id == datelessChild.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == parent.id }))

        // Switching to an unrelated task must reclaim both the out-of-list parent and its dateless subtask
        store.selectTask(otherToday.id)
        XCTAssertEqual(store.selectedTaskId, otherToday.id)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == parent.id }))
        XCTAssertFalse(store.tasks.contains(where: { $0.id == datelessChild.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == otherToday.id }))
    }

    func testExternalTaskPatchMergesDraftAndLoadSubtasksGuardsParentPresence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-extpatch-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let t0 = "2026-12-31T08:00:00Z"
        let t1 = "2026-12-31T08:05:00Z"
        let t2 = "2026-12-31T08:06:00Z"

        let task = makeTestTask(id: "t-ext-1", title: "原始标题", priority: 3, pinned: false, dueAt: t0, updatedAt: t0)
        var afterExternal = task
        afterExternal.pinned = true
        afterExternal.priority = 1
        afterExternal.updatedAt = t1

        var afterEditorSave = afterExternal
        afterEditorSave.title = "编辑中标题"
        afterEditorSave.updatedAt = t2

        let childLoaded = makeTestTask(id: "sub-loaded", parentId: task.id, title: "有效子任务", dueAt: nil, updatedAt: t2)
        let childOrphan = makeTestTask(id: "sub-orphan", parentId: task.id, title: "滞后孤儿子任务", dueAt: nil, updatedAt: t2)

        let extData = try JSONEncoder().encode(afterExternal)
        let editorData = try JSONEncoder().encode(afterEditorSave)
        let listWithLoaded = try JSONEncoder().encode(TaskCollection(items: [afterEditorSave, childLoaded], nextCursor: nil))
        let listWithOrphan = try JSONEncoder().encode(TaskCollection(items: [childOrphan], nextCursor: nil))

        let stateLock = NSLock()
        var patchCallCount = 0
        var listCallCount = 0
        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(task.id)" {
                stateLock.lock()
                patchCallCount += 1
                let count = patchCallCount
                stateLock.unlock()
                return (200, count == 1 ? extData : editorData)
            }
            if request.httpMethod == "GET" && path == "/api/v1/tasks" {
                stateLock.lock()
                listCallCount += 1
                let count = listCallCount
                stateLock.unlock()
                return (200, count == 1 ? listWithLoaded : listWithOrphan)
            }
            return (404, Data())
        }

        store.activeSection = .todos
        store.selectedListId = SmartListId.today.rawValue
        store.tasks = [task]
        store.selectedTaskId = task.id

        // Save a dirty draft representing active editor edits
        let initialDraft = TaskDraft(
            taskId: task.id,
            title: "编辑中标题",
            notes: "本地草稿笔记",
            baseUpdatedAt: t0,
            savedAt: Date(),
            priority: 3,
            pinned: false
        )
        store.saveTaskDraft(initialDraft, immediate: true)
        XCTAssertTrue(store.hasUnsavedWork)
        XCTAssertNotNil(store.taskDrafts[task.id])

        // 1. External quick-action patch merges orthogonal fields & advances baseUpdatedAt without losing title/notes
        let extUpdated = await store.updateTask(
            task,
            fields: ["pinned": true, "priority": 1],
            silentToast: true,
            draftMode: .mergeExternalPatch
        )
        XCTAssertEqual(extUpdated?.updatedAt, t1)
        XCTAssertEqual(store.externalTaskPatches[task.id]?.taskId, task.id)
        XCTAssertEqual(store.externalTaskPatches[task.id]?.previousUpdatedAt, t0)
        XCTAssertEqual(store.externalTaskPatches[task.id]?.updatedAt, t1)
        XCTAssertEqual(store.externalTaskPatches[task.id]?.changedFields, Set(["pinned", "priority"]))

        let mergedDraft = store.latestTaskDraft(taskId: task.id)
        XCTAssertEqual(mergedDraft?.title, "编辑中标题")
        XCTAssertEqual(mergedDraft?.notes, "本地草稿笔记")
        XCTAssertEqual(mergedDraft?.baseUpdatedAt, t1)
        XCTAssertEqual(mergedDraft?.pinned, true)
        XCTAssertEqual(mergedDraft?.priority, 1)

        // 2. Editor-managed save leaves draft lifecycle to editor and does not overwrite externalTaskPatches
        let firstNoticeNonce = store.externalTaskPatches[task.id]?.nonce
        let editorUpdated = await store.updateTask(
            afterExternal,
            fields: ["title": "编辑中标题"],
            silentToast: true,
            draftMode: .preserveEditorManaged
        )
        XCTAssertEqual(editorUpdated?.updatedAt, t2)
        XCTAssertNotNil(store.taskDrafts[task.id])
        XCTAssertEqual(store.externalTaskPatches[task.id]?.nonce, firstNoticeNonce)

        // 3. Clearing draft resets unsaved work cleanly
        store.clearTaskDraft(taskId: task.id)
        XCTAssertNil(store.taskDrafts[task.id])
        XCTAssertFalse(store.hasUnsavedWork)

        // 4. `loadSubtasksForParent` appends subtasks while parent is present, and ignores orphan results once parent is gone
        await store.loadSubtasksForParent(afterEditorSave)
        XCTAssertTrue(store.tasks.contains(where: { $0.id == childLoaded.id }))

        store.tasks.removeAll { $0.id == afterEditorSave.id }
        await store.loadSubtasksForParent(afterEditorSave)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == childOrphan.id }))
    }

    func testExternalTaskPatchPreservesDivergedDraftConflictAndChainsConsecutivePatches() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-extchain-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let t0 = "2026-12-31T08:00:00Z"
        let t1 = "2026-12-31T08:05:00Z"
        let t2 = "2026-12-31T08:10:00Z"

        let chainBase = makeTestTask(id: "t-chain-1", title: "连续外改任务", priority: 3, pinned: false, dueAt: t0, updatedAt: t0)
        var chainAfterPin = chainBase
        chainAfterPin.pinned = true
        chainAfterPin.updatedAt = t1

        var chainAfterPriority = chainAfterPin
        chainAfterPriority.priority = 1
        chainAfterPriority.updatedAt = t2

        let divergedServerAtT1 = makeTestTask(id: "t-diverged-1", title: "服务端新版", priority: 3, pinned: false, dueAt: t0, updatedAt: t1)
        var divergedServerAtT2 = divergedServerAtT1
        divergedServerAtT2.pinned = true
        divergedServerAtT2.updatedAt = t2

        let chainPinData = try JSONEncoder().encode(chainAfterPin)
        let chainPriorityData = try JSONEncoder().encode(chainAfterPriority)
        let divergedT2Data = try JSONEncoder().encode(divergedServerAtT2)

        final class PatchTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var chainCalls = 0
            func nextChainCall() -> Int {
                lock.lock()
                defer { lock.unlock() }
                chainCalls += 1
                return chainCalls
            }
        }
        let tracker = PatchTracker()

        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(chainBase.id)" {
                return (200, tracker.nextChainCall() == 1 ? chainPinData : chainPriorityData)
            }
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(divergedServerAtT1.id)" {
                return (200, divergedT2Data)
            }
            return (404, Data())
        }

        // 1. Two consecutive unconsumed external patches chain previousUpdatedAt (t0 -> t2) and union changedFields
        store.activeSection = .todos
        store.tasks = [chainBase, divergedServerAtT1]
        store.selectedTaskId = chainBase.id

        _ = await store.updateTask(chainBase, fields: ["pinned": true], silentToast: true, draftMode: .mergeExternalPatch)
        let notice1 = try XCTUnwrap(store.externalTaskPatches[chainBase.id])
        XCTAssertEqual(notice1.previousUpdatedAt, t0)
        XCTAssertEqual(notice1.updatedAt, t1)
        XCTAssertEqual(notice1.changedFields, Set(["pinned"]))

        _ = await store.updateTask(chainAfterPin, fields: ["priority": 1], silentToast: true, draftMode: .mergeExternalPatch)
        let notice2 = try XCTUnwrap(store.externalTaskPatches[chainBase.id])
        XCTAssertEqual(notice2.previousUpdatedAt, t0)
        XCTAssertEqual(notice2.updatedAt, t2)
        XCTAssertEqual(notice2.changedFields, Set(["pinned", "priority"]))
        XCTAssertNotEqual(notice2.nonce, notice1.nonce)

        // Nonce-guarded consume ignores stale nonce and removes only on matching nonce
        store.consumeExternalTaskPatch(taskId: chainBase.id, nonce: notice1.nonce)
        XCTAssertEqual(store.externalTaskPatches[chainBase.id]?.nonce, notice2.nonce)
        store.consumeExternalTaskPatch(taskId: chainBase.id, nonce: notice2.nonce)
        XCTAssertNil(store.externalTaskPatches[chainBase.id])

        // 2. Diverged draft (baseUpdatedAt == t0, server at t1, external patch t1 -> t2) preserves conflict & baseUpdatedAt
        store.activeSection = .todos
        store.selectedTaskId = divergedServerAtT1.id
        let staleDraft = TaskDraft(
            taskId: divergedServerAtT1.id,
            title: "本地冲突标题",
            notes: "本地冲突笔记",
            baseUpdatedAt: t0,
            savedAt: Date(),
            priority: 3,
            pinned: false
        )
        store.saveTaskDraft(staleDraft, immediate: true)
        let conflictText = "任务已在其他设备更新，可拉取最新或覆盖保存"
        store.taskConflictMessage = conflictText

        let divergedUpdated = await store.updateTask(
            divergedServerAtT1,
            fields: ["pinned": true],
            silentToast: true,
            draftMode: .mergeExternalPatch
        )
        XCTAssertEqual(divergedUpdated?.updatedAt, t2)
        XCTAssertEqual(store.latestTaskDraft(taskId: divergedServerAtT1.id)?.baseUpdatedAt, t0)
        XCTAssertEqual(store.latestTaskDraft(taskId: divergedServerAtT1.id)?.title, "本地冲突标题")
        XCTAssertEqual(store.taskConflict(for: divergedServerAtT1.id), conflictText)
        XCTAssertEqual(store.taskConflictMessage, conflictText)
        XCTAssertEqual(store.externalTaskPatches[divergedServerAtT1.id]?.previousUpdatedAt, t1)
        XCTAssertEqual(store.externalTaskPatches[divergedServerAtT1.id]?.updatedAt, t2)

        // 3. `externalChangedFields` isolates completion status vs recurring roll-forward schedule shifts
        var nonRecurringBefore = makeTestTask(
            id: "t-nr-1",
            title: "一次性任务",
            status: .todo,
            dueAt: "2026-12-31T09:00:00Z",
            isAllDay: false,
            updatedAt: t0
        )
        nonRecurringBefore.startAt = "2026-12-31T08:00:00Z"
        nonRecurringBefore.reminderMode = "custom"
        nonRecurringBefore.reminderAt = "2026-12-31T08:45:00Z"

        var nonRecurringAfter = nonRecurringBefore
        nonRecurringAfter.status = .done
        nonRecurringAfter.completedAt = t1
        nonRecurringAfter.completionId = "comp-nr-1"
        nonRecurringAfter.updatedAt = t1

        let nonRecurringChanged = VitalStore.externalChangedFields(
            before: nonRecurringBefore,
            after: nonRecurringAfter,
            explicit: ["status"]
        )
        XCTAssertEqual(nonRecurringChanged, Set(["status"]))

        var recurringBefore = makeTestTask(
            id: "t-rec-1",
            title: "每日重复任务",
            status: .todo,
            dueAt: "2026-12-31T09:00:00Z",
            isAllDay: false,
            updatedAt: t0
        )
        recurringBefore.reminderMode = "custom"
        recurringBefore.reminderAt = "2026-12-31T08:45:00Z"
        recurringBefore.recurrenceKind = "daily"

        var recurringAfter = recurringBefore
        recurringAfter.dueAt = "2027-01-01T09:00:00Z"
        recurringAfter.reminderAt = "2027-01-01T08:45:00Z"
        recurringAfter.updatedAt = t1

        let recurringChanged = VitalStore.externalChangedFields(
            before: recurringBefore,
            after: recurringAfter,
            explicit: ["status"]
        )
        XCTAssertEqual(recurringChanged, Set(["status", "dueAt", "reminderAt"]))
    }

    func testPinnedParentSubtaskEditAndParentEvictionCascadesDatelessSubtasks() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-cascade-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let now = Date()
        let todayISO = VitalDate.formatISOUTC(now)
        let futureISO = VitalDate.formatISOUTC(now.addingTimeInterval(2 * 86_400))
        let t1 = VitalDate.formatISOUTC(now.addingTimeInterval(15))
        let t2 = VitalDate.formatISOUTC(now.addingTimeInterval(30))

        let otherToday = makeTestTask(id: "other-today", title: "今日常规任务", dueAt: todayISO, updatedAt: todayISO)

        // Part A fixtures
        let parentP = makeTestTask(id: "parent-a", title: "置顶父任务 P", dueAt: todayISO, updatedAt: todayISO)
        let childC = makeTestTask(id: "child-a", parentId: parentP.id, title: "无日期子任务 C", status: .todo, dueAt: nil, updatedAt: todayISO)
        var movedP = parentP
        movedP.dueAt = futureISO
        movedP.updatedAt = t1
        var doingC = childC
        doingC.status = .doing
        doingC.updatedAt = t2

        // Part B fixtures
        let parentP2 = makeTestTask(id: "parent-b", title: "非置顶父任务 P2", dueAt: todayISO, updatedAt: todayISO)
        let childC2 = makeTestTask(id: "child-b", parentId: parentP2.id, title: "无日期子任务 C2", dueAt: nil, updatedAt: todayISO)
        var movedP2 = parentP2
        movedP2.dueAt = futureISO
        movedP2.updatedAt = t1

        // Part C fixtures
        var parentP3 = makeTestTask(id: "parent-c", title: "重复父任务 P3", status: .todo, dueAt: todayISO, updatedAt: todayISO)
        parentP3.recurrenceKind = "daily"
        let childC3 = makeTestTask(id: "child-c", parentId: parentP3.id, title: "无日期子任务 C3", dueAt: nil, updatedAt: todayISO)
        var rolledP3 = parentP3
        rolledP3.status = .todo
        rolledP3.dueAt = futureISO
        rolledP3.updatedAt = t1

        let movedPData = try JSONEncoder().encode(movedP)
        let doingCData = try JSONEncoder().encode(doingC)
        let movedP2Data = try JSONEncoder().encode(movedP2)
        let completeP3Data = try JSONEncoder().encode(
            CompleteTaskResponse(task: rolledP3, undo: .init(completionId: "comp-p3"))
        )
        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calendarData = try JSONEncoder().encode(CalendarResponse(instances: []))

        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(parentP.id)" {
                return (200, movedPData)
            }
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(childC.id)" {
                return (200, doingCData)
            }
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(parentP2.id)" {
                return (200, movedP2Data)
            }
            if request.httpMethod == "POST" && path == "/api/v1/tasks/\(parentP3.id)/complete" {
                return (200, completeP3Data)
            }
            if path == "/api/v1/tasks/counts" {
                return (200, countsData)
            }
            if path == "/api/v1/tasks/calendar" {
                return (200, calendarData)
            }
            return (404, Data())
        }

        // Part A: Editing dateless subtask C while parent P is pinned preserves parent pin & cleanly reclaims both later
        store.selectedListId = SmartListId.today.rawValue
        store.tasks = [parentP, childC, otherToday]
        store.selectedTaskId = parentP.id

        _ = await store.updateTask(
            parentP,
            fields: ["dueAt": futureISO],
            silentToast: true,
            draftMode: .preserveEditorManaged,
            keepSelectedInPlace: true
        )
        XCTAssertTrue(store.tasks.contains(where: { $0.id == parentP.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == childC.id }))

        store.selectTask(childC.id)
        XCTAssertEqual(store.selectedTaskId, childC.id)

        _ = await store.updateTask(
            childC,
            fields: ["status": TaskStatus.doing.rawValue],
            silentToast: true,
            draftMode: .preserveEditorManaged,
            keepSelectedInPlace: true
        )
        XCTAssertEqual(store.tasks.first(where: { $0.id == childC.id })?.status, .doing)

        store.selectTask(parentP.id)
        XCTAssertEqual(store.selectedTaskId, parentP.id)
        XCTAssertTrue(store.tasks.contains(where: { $0.id == parentP.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == childC.id }))

        store.selectTask(otherToday.id)
        XCTAssertEqual(store.selectedTaskId, otherToday.id)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == parentP.id }))
        XCTAssertFalse(store.tasks.contains(where: { $0.id == childC.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == otherToday.id }))

        // Part B: External reschedule of non-pinned parent P2 cascade-evicts dateless child C2
        store.tasks = [parentP2, childC2, otherToday]
        store.selectedTaskId = otherToday.id

        _ = await store.updateTask(
            parentP2,
            fields: ["dueAt": futureISO],
            silentToast: true,
            draftMode: .mergeExternalPatch,
            keepSelectedInPlace: false
        )
        XCTAssertFalse(store.tasks.contains(where: { $0.id == parentP2.id }))
        XCTAssertFalse(store.tasks.contains(where: { $0.id == childC2.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == otherToday.id }))

        // Part C: Recurring parent P3 roll-forward completion cascade-evicts both P3 and dateless child C3
        store.tasks = [parentP3, childC3, otherToday]
        store.selectedTaskId = parentP3.id

        await store.toggleTaskCompletion(parentP3)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == parentP3.id }))
        XCTAssertFalse(store.tasks.contains(where: { $0.id == childC3.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == otherToday.id }))
    }

    func testSignOutInvalidatesRefreshTokenPreventingDetachedUploadRefresh() async {
        defer { MockVitalStoreAPIProtocol.setHandler(nil) }

        final class UploadAuthCounters: @unchecked Sendable {
            private let lock = NSLock()
            private var _abortHits = 0
            private var _discardHits = 0
            private var _refreshHits = 0

            func recordAbort() { lock.lock(); _abortHits += 1; lock.unlock() }
            func recordDiscard() { lock.lock(); _discardHits += 1; lock.unlock() }
            func recordRefresh() { lock.lock(); _refreshHits += 1; lock.unlock() }

            var snapshot: (abort: Int, discard: Int, refresh: Int) {
                lock.lock()
                defer { lock.unlock() }
                return (_abortHits, _discardHits, _refreshHits)
            }
        }
        let counters = UploadAuthCounters()
        let unauthorizedBody = Data(#"{"error":{"code":"UNAUTHORIZED","message":"token expired"}}"#.utf8)

        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST" && path == "/api/v1/uploads/up-1/abort" {
                counters.recordAbort()
                return (401, unauthorizedBody)
            }
            if request.httpMethod == "DELETE" && path == "/api/v1/uploads/up-1" {
                counters.recordDiscard()
                return (401, unauthorizedBody)
            }
            if path == "/api/v1/auth/refresh" {
                counters.recordRefresh()
                return (200, Data())
            }
            return (404, Data())
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockVitalStoreAPIProtocol.self]
        let session = URLSession(configuration: cfg)
        let api = VitalAPI(
            origin: "https://vital.aimo.plus",
            accessToken: "expired-access-token",
            refreshToken: "active-refresh-token",
            transport: session
        )

        // Even before sign-out, abortUpload / discardUpload pass allowRefresh: false so 401 never triggers refresh
        await api.abortUpload(id: "up-1")
        await api.discardUpload(id: "up-1")
        XCTAssertEqual(counters.snapshot.refresh, 0)

        // Sign-out invalidates refresh token
        api.invalidateRefreshToken()
        XCTAssertTrue(api.refreshToken.isEmpty)

        // Both normal and detached (cancelled parent task) upload cleanups must never hit /api/v1/auth/refresh
        await api.abortUpload(id: "up-1")
        await api.discardUpload(id: "up-1")

        let cancelledParent = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            XCTAssertTrue(Task.isCancelled)
            await api.abortUpload(id: "up-1")
            await api.discardUpload(id: "up-1")
        }
        cancelledParent.cancel()
        await cancelledParent.value

        // Wait deterministically for detached cleanup requests to finish hitting the mock transport
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            let snap = counters.snapshot
            if snap.abort >= 3 && snap.discard >= 3 { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)

        let finalCounts = counters.snapshot
        XCTAssertEqual(finalCounts.abort, 3)
        XCTAssertEqual(finalCounts.discard, 3)
        XCTAssertEqual(finalCounts.refresh, 0)
    }

    func testTodayInspectorHotCacheSubtasksAndExternalPatch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-today-drawer-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let now = Date()
        let todayISO = VitalDate.formatISOUTC(now)
        let futureISO = VitalDate.formatISOUTC(now.addingTimeInterval(3 * 86_400))
        let t1 = "2027-01-01T08:05:00Z"
        let t2 = "2027-01-01T08:10:00Z"

        let parent = makeTestTask(id: "today-p1", title: "今天侧边浮层任务", dueAt: todayISO, updatedAt: todayISO)
        let sub = makeTestTask(id: "today-c1", parentId: parent.id, title: "浮层子任务", dueAt: nil, updatedAt: todayISO)
        var afterPin = parent
        afterPin.pinned = true
        afterPin.updatedAt = t1
        var afterReschedule = afterPin
        afterReschedule.dueAt = futureISO
        afterReschedule.updatedAt = t2

        let pinData = try JSONEncoder().encode(afterPin)
        let rescheduleData = try JSONEncoder().encode(afterReschedule)
        let listData = try JSONEncoder().encode(TaskCollection(items: [afterPin, sub], nextCursor: nil))
        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calData = try JSONEncoder().encode(CalendarResponse(instances: []))

        let lock = NSLock()
        var patchStep = 0
        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "PATCH" && path == "/api/v1/tasks/\(parent.id)" {
                lock.lock()
                patchStep += 1
                let step = patchStep
                lock.unlock()
                return (200, step == 1 ? pinData : rescheduleData)
            }
            if request.httpMethod == "GET" && path == "/api/v1/tasks" {
                return (200, listData)
            }
            if request.httpMethod == "DELETE" && path == "/api/v1/tasks/\(parent.id)" {
                return (204, Data())
            }
            if path == "/api/v1/tasks/counts" { return (200, countsData) }
            if path == "/api/v1/tasks/calendar" { return (200, calData) }
            return (404, Data())
        }

        store.activeSection = .today
        store.tasks = [] // Todos list intentionally empty (cold launch on Today)
        store.todayDashboard = TodayDashboard(
            outcomes: [],
            tasks: [parent],
            nextCursor: nil,
            taskTotal: 1,
            doneTodayCount: 0,
            pulse: TodayPulse(inboxPending: 0, reportStreak: 1, todayReportId: nil, upcomingDay: nil),
            now: TodayNow(continuousMinutes: 0, quiet: true, recommendations: [], reason: ""),
            generatedAt: todayISO
        )

        // 1. Hot-cache open in Today never leaves `.today` and populates activeEditedTaskId
        store.openTodayInspector(task: parent)
        XCTAssertEqual(store.activeSection, .today)
        XCTAssertEqual(store.activeEditedTaskId, parent.id)
        XCTAssertEqual(store.inspectedTodayTask?.id, parent.id)

        // 2. External quick-action from Today row publishes externalTaskPatches for the open Today drawer
        let pinned = await store.updateTask(parent, fields: ["pinned": true], silentToast: true, draftMode: .mergeExternalPatch)
        XCTAssertEqual(pinned?.pinned, true)
        XCTAssertEqual(store.externalTaskPatches[parent.id]?.changedFields, Set(["pinned"]))
        XCTAssertEqual(store.inspectedTodayTask?.pinned, true)

        // 3. Subtask loading works even when Todos `store.tasks` is empty
        await store.loadSubtasksForParent(afterPin, force: true, intoTodayInspector: true)
        XCTAssertEqual(store.todayInspectorTasks[sub.id]?.parentId, parent.id)

        // 4. Rescheduling past today removes from Today dashboard list yet keeps drawer hot and live
        let moved = await store.updateTask(afterPin, fields: ["dueAt": futureISO], silentToast: true, draftMode: .preserveEditorManaged, keepSelectedInPlace: false)
        XCTAssertEqual(moved?.dueAt, futureISO)
        XCTAssertFalse(store.todayDashboard?.tasks.contains(where: { $0.id == parent.id }) ?? true)
        XCTAssertEqual(store.inspectedTodayTask?.dueAt, futureISO)

        // 5. Deleting parent purges parent + subtask from hot cache and closes drawer
        await store.deleteTask(afterReschedule)
        XCTAssertNil(store.todayInspectorTaskId)
        XCTAssertNil(store.todayInspectorTasks[parent.id])
        XCTAssertNil(store.todayInspectorTasks[sub.id])
    }

    func testTaskDropAIProposalsAndHabitUndoTick() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-drop-ai-habit-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let now = Date()
        let todayKey = VitalDate.ymd(now, timeZone: store.userTimeZone)
        let todayISO = VitalDate.formatISOUTC(now)
        let t0 = "2027-01-01T08:00:00Z"
        let t1 = "2027-01-01T08:05:00Z"
        let t2 = "2027-01-01T08:10:00Z"
        let t3 = "2027-01-01T08:15:00Z"

        // --- Part 1 fixtures: handleTaskDrop ---
        let listInbox = VitalList(id: "list-inbox", kind: "inbox", name: "收集箱", color: nil, icon: nil, parentId: nil, sortOrder: 0, pinned: false, isArchived: false, createdAt: nil, updatedAt: nil)
        let listWork = VitalList(id: "list-work", kind: "user", name: "工作", color: nil, icon: nil, parentId: nil, sortOrder: 1, pinned: false, isArchived: false, createdAt: nil, updatedAt: nil)
        store.lists = [listInbox, listWork]

        let dropTask = makeTestTask(id: "t-drop", listId: "list-inbox", title: "可拖拽任务", dueAt: nil, isAllDay: true, updatedAt: t0)
        var movedToWork = dropTask
        movedToWork.listId = "list-work"
        movedToWork.updatedAt = t1
        var scheduledToday = movedToWork
        scheduledToday.dueAt = todayISO
        scheduledToday.isAllDay = true
        scheduledToday.updatedAt = t2
        var clearedDue = scheduledToday
        clearedDue.dueAt = nil
        clearedDue.updatedAt = t3

        // --- Part 2 fixtures: AI proposals & draft ---
        var aiTask = makeTestTask(id: "t-ai", listId: "list-work", title: "梳理季度路线图", dueAt: todayISO, updatedAt: t0)
        aiTask.delegable = true
        var refreshedAiTask = aiTask
        refreshedAiTask.notes = "AI 已拆分执行步骤"
        refreshedAiTask.updatedAt = t2
        let aiSub1 = makeTestTask(id: "t-ai-sub1", listId: "list-work", parentId: aiTask.id, title: "搭建数据结构", dueAt: nil, updatedAt: t2)
        let aiSub2 = makeTestTask(id: "t-ai-sub2", listId: "list-work", parentId: aiTask.id, title: "编写单测", dueAt: nil, updatedAt: t2)

        let draftPendingJSON = Data(#"""
        {
          "status": "pending",
          "action": {
            "id": "act-draft",
            "actionType": "task.draft",
            "targetType": "task",
            "targetId": "t-ai",
            "payload": {
              "draft": "1. 列出关键里程碑\n2. 对齐团队排期"
            },
            "feedback": "pending",
            "payloadSummary": "AI 起草执行计划",
            "createdAt": "2027-01-01T08:00:00Z"
          }
        }
        """#.utf8)
        let draftQueuedJSON = Data(#"{"status":"queued","action":null}"#.utf8)
        let agentActionsJSON = Data(#"""
        [
          {
            "id": "act-decomp",
            "actionType": "task.decompose",
            "targetType": "task",
            "targetId": "t-ai",
            "payload": {
              "subtasks": [
                { "title": "搭建数据结构", "estimateMinutes": 15 },
                { "title": "编写单测", "estimateMinutes": 20 }
              ],
              "deferCount": 2
            },
            "feedback": "pending",
            "payloadSummary": "建议拆分为 2 个子任务",
            "createdAt": "2027-01-01T08:01:00Z"
          }
        ]
        """#.utf8)

        // --- Part 3 fixtures: undoHabitTick ---
        let habitBefore = VitalHabit(
            id: "h-water", name: "喝水", kind: "count", targetCount: 8,
            windowStart: "07:00", windowEnd: "22:00", active: true,
            createdBy: "user", sortOrder: 0, outcomeId: nil,
            createdAt: t0, updatedAt: t0, todayDone: 2, todayTotal: 8
        )
        var habitAfter = habitBefore
        habitAfter.todayDone = 1

        var htOlder = makeTestTask(id: "ht-older", listId: "list-inbox", title: "喝水 #1", status: .done, dueAt: todayISO, updatedAt: "2027-01-01T08:00:00Z")
        htOlder.habitId = habitBefore.id
        htOlder.completedAt = "2027-01-01T08:00:00Z"
        htOlder.completionId = "comp-older"

        var htLatest = makeTestTask(id: "ht-latest", listId: "list-inbox", title: "喝水 #2", status: .done, dueAt: todayISO, updatedAt: "2027-01-01T10:30:00Z")
        htLatest.habitId = habitBefore.id
        htLatest.completedAt = "2027-01-01T10:30:00Z"
        htLatest.completionId = "comp-latest"

        var htOther = makeTestTask(id: "ht-other", listId: "list-inbox", title: "阅读", status: .done, dueAt: todayISO, updatedAt: "2027-01-01T11:00:00Z")
        htOther.habitId = "h-other"
        htOther.completedAt = "2027-01-01T11:00:00Z"
        htOther.completionId = "comp-other"

        var htLatestUndone = htLatest
        htLatestUndone.status = .todo
        htLatestUndone.completedAt = nil
        htLatestUndone.completionId = nil
        htLatestUndone.updatedAt = "2027-01-01T11:05:00Z"

        let movedToWorkData = try JSONEncoder().encode(movedToWork)
        let scheduledTodayData = try JSONEncoder().encode(scheduledToday)
        let clearedDueData = try JSONEncoder().encode(clearedDue)
        let refreshedAiData = try JSONEncoder().encode(refreshedAiTask)
        let workTasksWithSubsData = try JSONEncoder().encode(TaskCollection(items: [refreshedAiTask, aiSub1, aiSub2], nextCursor: nil))
        let doneTodayData = try JSONEncoder().encode(TaskCollection(items: [htOlder, htLatest, htOther], nextCursor: nil))
        let htUndoneData = try JSONEncoder().encode(htLatestUndone)
        let habitsAfterData = try JSONEncoder().encode([habitAfter])
        let habitCheckinsData = try JSONEncoder().encode(
            HabitCheckinsResponse(items: [HabitCheckin(habitId: habitBefore.id, days: [HabitCheckinDay(date: todayKey, done: 1)])])
        )
        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calendarData = try JSONEncoder().encode(CalendarResponse(instances: []))

        final class MockRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var dropPatchStep = 0
            private var _dropPatchBodies: [[String: Any]] = []
            private var _feedbackCalls: [(id: String, feedback: String)] = []
            private var _doneTodayQuerySeen = false
            private var _uncompletePath: String?
            private var _uncompleteCompletionId: String?

            func nextDropPatch(body: [String: Any]) -> Int {
                lock.lock()
                defer { lock.unlock() }
                dropPatchStep += 1
                _dropPatchBodies.append(body)
                return dropPatchStep
            }

            func recordFeedback(id: String, feedback: String) {
                lock.lock()
                defer { lock.unlock() }
                _feedbackCalls.append((id: id, feedback: feedback))
            }

            func recordDoneTodayQuery() {
                lock.lock()
                defer { lock.unlock() }
                _doneTodayQuerySeen = true
            }

            func recordUncomplete(path: String, completionId: String?) {
                lock.lock()
                defer { lock.unlock() }
                _uncompletePath = path
                _uncompleteCompletionId = completionId
            }

            var dropPatchBodies: [[String: Any]] {
                lock.lock(); defer { lock.unlock() }; return _dropPatchBodies
            }
            var feedbackCalls: [(id: String, feedback: String)] {
                lock.lock(); defer { lock.unlock() }; return _feedbackCalls
            }
            var doneTodayQuerySeen: Bool {
                lock.lock(); defer { lock.unlock() }; return _doneTodayQuerySeen
            }
            var uncompletePath: String? {
                lock.lock(); defer { lock.unlock() }; return _uncompletePath
            }
            var uncompleteCompletionId: String? {
                lock.lock(); defer { lock.unlock() }; return _uncompleteCompletionId
            }
        }
        let recorder = MockRecorder()

        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            let queryItems = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
            let queryMap = Dictionary(queryItems.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { _, latest in latest })

            if method == "PATCH" && path == "/api/v1/tasks/\(dropTask.id)" {
                let step = recorder.nextDropPatch(body: readRequestJSONBody(request))
                switch step {
                case 1: return (200, movedToWorkData)
                case 2: return (200, scheduledTodayData)
                default: return (200, clearedDueData)
                }
            }
            if method == "GET" && path == "/api/v1/tasks/\(aiTask.id)/draft" {
                return (200, draftPendingJSON)
            }
            if method == "POST" && path == "/api/v1/tasks/\(aiTask.id)/draft" {
                return (200, draftQueuedJSON)
            }
            if method == "GET" && path == "/api/v1/agent/actions" {
                return (200, agentActionsJSON)
            }
            if method == "POST" && path.hasPrefix("/api/v1/agent/actions/") && path.hasSuffix("/feedback") {
                let parts = path.split(separator: "/").map(String.init)
                let actionId = parts.count >= 5 ? parts[4] : ""
                let fb = readRequestJSONBody(request)["feedback"] as? String ?? ""
                recorder.recordFeedback(id: actionId, feedback: fb)
                return (204, Data())
            }
            if method == "GET" && path == "/api/v1/tasks/\(aiTask.id)" {
                return (200, refreshedAiData)
            }
            if method == "GET" && path == "/api/v1/tasks" {
                if queryMap["listId"] == SmartListId.done.rawValue && queryMap["scope"] == "completedToday" {
                    recorder.recordDoneTodayQuery()
                    return (200, doneTodayData)
                }
                if queryMap["listId"] == "list-work" {
                    return (200, workTasksWithSubsData)
                }
            }
            if method == "POST" && path == "/api/v1/tasks/\(htLatest.id)/uncomplete" {
                let cid = readRequestJSONBody(request)["completionId"] as? String
                recorder.recordUncomplete(path: path, completionId: cid)
                return (200, htUndoneData)
            }
            if method == "GET" && path == "/api/v1/habits" {
                return (200, habitsAfterData)
            }
            if method == "GET" && path == "/api/v1/habits/checkins" {
                return (200, habitCheckinsData)
            }
            if path == "/api/v1/tasks/counts" { return (200, countsData) }
            if path == "/api/v1/tasks/calendar" { return (200, calendarData) }
            return (404, Data())
        }

        // 1. Verify handleTaskDrop: move to user list -> schedule today -> clear due on someday
        store.selectedListId = "list-inbox"
        store.tasks = [dropTask]
        await store.handleTaskDrop(taskId: dropTask.id, ontoListId: "list-work")
        XCTAssertEqual(recorder.dropPatchBodies.count, 1)
        XCTAssertEqual(recorder.dropPatchBodies[0]["listId"] as? String, "list-work")
        XCTAssertFalse(store.tasks.contains(where: { $0.id == dropTask.id }))

        store.selectedListId = "list-work"
        store.tasks = [movedToWork]
        await store.handleTaskDrop(taskId: dropTask.id, ontoListId: SmartListId.today.rawValue)
        XCTAssertEqual(recorder.dropPatchBodies.count, 2)
        XCTAssertEqual(recorder.dropPatchBodies[1]["dueYmd"] as? String, todayKey)
        XCTAssertEqual(recorder.dropPatchBodies[1]["isAllDay"] as? Bool, true)
        XCTAssertEqual(store.tasks.first(where: { $0.id == dropTask.id })?.dueAt, todayISO)

        await store.handleTaskDrop(taskId: dropTask.id, ontoListId: SmartListId.someday.rawValue)
        XCTAssertEqual(recorder.dropPatchBodies.count, 3)
        XCTAssertTrue(recorder.dropPatchBodies[2]["dueAt"] is NSNull)
        XCTAssertNil(store.tasks.first(where: { $0.id == dropTask.id })?.dueAt)

        // 2. Verify fetchTaskAgentProposals, triggerTaskDraft, and settleAgentAction
        store.selectedListId = "list-work"
        store.tasks = [aiTask]

        let proposals = await store.fetchTaskAgentProposals(task: aiTask)
        XCTAssertEqual(proposals.draftStatus, "pending")
        XCTAssertEqual(proposals.draftAction?.id, "act-draft")
        XCTAssertEqual(proposals.draftAction?.payload?.draft, "1. 列出关键里程碑\n2. 对齐团队排期")
        XCTAssertEqual(proposals.decomposeAction?.id, "act-decomp")
        XCTAssertEqual(proposals.decomposeAction?.payload?.subtasks?.count, 2)
        XCTAssertEqual(proposals.decomposeAction?.payload?.deferCount, 2)

        let triggered = await store.triggerTaskDraft(taskId: aiTask.id)
        XCTAssertEqual(triggered?.status, "queued")
        XCTAssertNil(triggered?.action)

        let decomposeAction = try XCTUnwrap(proposals.decomposeAction)
        let acceptedTask = await store.settleAgentAction(decomposeAction, task: aiTask, feedback: "accepted")
        XCTAssertEqual(acceptedTask?.notes, "AI 已拆分执行步骤")
        XCTAssertEqual(store.tasks.first(where: { $0.id == aiTask.id })?.notes, "AI 已拆分执行步骤")
        XCTAssertTrue(store.tasks.contains(where: { $0.id == aiSub1.id }))
        XCTAssertTrue(store.tasks.contains(where: { $0.id == aiSub2.id }))

        let draftAction = try XCTUnwrap(proposals.draftAction)
        let dismissedResult = await store.settleAgentAction(draftAction, task: aiTask, feedback: "dismissed")
        XCTAssertNil(dismissedResult)
        XCTAssertEqual(recorder.feedbackCalls.count, 2)
        XCTAssertEqual(recorder.feedbackCalls[0].id, "act-decomp")
        XCTAssertEqual(recorder.feedbackCalls[0].feedback, "accepted")
        XCTAssertEqual(recorder.feedbackCalls[1].id, "act-draft")
        XCTAssertEqual(recorder.feedbackCalls[1].feedback, "dismissed")

        // 3. Verify undoHabitTick queries smart:done&scope=completedToday, uncompletes latest, and refreshes habits
        store.habits = [habitBefore]
        await store.undoHabitTick(habitBefore)
        XCTAssertTrue(recorder.doneTodayQuerySeen)
        XCTAssertEqual(recorder.uncompletePath, "/api/v1/tasks/\(htLatest.id)/uncomplete")
        XCTAssertEqual(recorder.uncompleteCompletionId, "comp-latest")
        XCTAssertEqual(store.habits.first(where: { $0.id == habitBefore.id })?.todayDone, 1)
        XCTAssertEqual(store.habitCheckins[habitBefore.id]?[todayKey], 1)
    }

    func testPerTaskConflictIsolationDetachedFlushAndListIdDropSync() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-v8-conflict-flush-drop-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = makeStubbedStore(tempDir: tempDir)
        store.activeSection = .todos

        // 1. Per-task conflict isolation: setting conflict for task-a must never leak to task-b
        store.selectedTaskId = "task-a"
        store.setTaskConflict("conflict-A", for: "task-a")
        XCTAssertTrue(store.hasTaskConflicts)
        XCTAssertEqual(store.taskConflict(for: "task-a"), "conflict-A")
        XCTAssertNil(store.taskConflict(for: "task-b"))
        XCTAssertEqual(store.taskConflictMessage, "conflict-A")

        store.selectedTaskId = "task-b"
        XCTAssertNil(store.taskConflictMessage)

        store.setTaskConflict(nil, for: "task-a")
        XCTAssertNil(store.taskConflict(for: "task-a"))
        XCTAssertFalse(store.hasTaskConflicts)

        // 2. Detached flush emits ExternalTaskPatchNotice with clearsDirtyIfMatchesSavedAt
        //    and advances draft baseUpdatedAt without losing newer edits when savedAt changed.
        let t0 = "2027-01-01T08:00:00Z"
        let t1 = "2027-01-01T08:05:00Z"
        let t2 = "2027-01-01T08:10:00Z"
        let flushTask = makeTestTask(id: "t-flush-v8", listId: "list-work", title: "初始标题", updatedAt: t0)
        var flushedT1 = flushTask
        flushedT1.title = "第一版草稿"
        flushedT1.updatedAt = t1
        var flushedT2 = flushedT1
        flushedT2.title = "第二版较新草稿"
        flushedT2.notes = "后续补充笔记"
        flushedT2.updatedAt = t2

        let listInbox = VitalList(id: "list-inbox", kind: "inbox", name: "收集清单", color: nil, icon: nil, parentId: nil, sortOrder: 0, pinned: false, isArchived: false, createdAt: nil, updatedAt: nil)
        let listWork = VitalList(id: "list-work", kind: "user", name: "产品工程", color: nil, icon: nil, parentId: nil, sortOrder: 1, pinned: false, isArchived: false, createdAt: nil, updatedAt: nil)
        store.lists = [listInbox, listWork]

        let dropTask = makeTestTask(id: "t-drop-v8", listId: "list-inbox", title: "跨清单任务", updatedAt: t0)
        var dropToWork = dropTask
        dropToWork.listId = "list-work"
        dropToWork.updatedAt = t1
        var dropToInbox = dropToWork
        dropToInbox.listId = "list-inbox"
        dropToInbox.updatedAt = t2

        let canceledTask = makeTestTask(id: "t-canceled-v8", listId: "list-work", title: "已取消任务", status: .canceled, updatedAt: t0)

        let flushedT1Data = try JSONEncoder().encode(flushedT1)
        let flushedT2Data = try JSONEncoder().encode(flushedT2)
        let dropToWorkData = try JSONEncoder().encode(dropToWork)
        let dropToInboxData = try JSONEncoder().encode(dropToInbox)
        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calData = try JSONEncoder().encode(CalendarResponse(instances: []))

        final class V8Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var flushStep = 0
            private var dropStep = 0
            private var _dropBodies: [[String: Any]] = []
            private var _canceledTouched = false

            func nextFlush() -> Int {
                lock.lock(); defer { lock.unlock() }
                flushStep += 1
                return flushStep
            }

            func nextDrop(body: [String: Any]) -> Int {
                lock.lock(); defer { lock.unlock() }
                dropStep += 1
                _dropBodies.append(body)
                return dropStep
            }

            func markCanceledTouched() {
                lock.lock(); defer { lock.unlock() }
                _canceledTouched = true
            }

            var dropBodies: [[String: Any]] {
                lock.lock(); defer { lock.unlock() }; return _dropBodies
            }

            var canceledTouched: Bool {
                lock.lock(); defer { lock.unlock() }; return _canceledTouched
            }
        }
        let recorder = V8Recorder()

        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            if method == "PATCH" && path == "/api/v1/tasks/\(flushTask.id)" {
                return (200, recorder.nextFlush() == 1 ? flushedT1Data : flushedT2Data)
            }
            if method == "PATCH" && path == "/api/v1/tasks/\(dropTask.id)" {
                let step = recorder.nextDrop(body: readRequestJSONBody(request))
                return (200, step == 1 ? dropToWorkData : dropToInboxData)
            }
            if path.contains(canceledTask.id) {
                recorder.markCanceledTouched()
                return (500, Data())
            }
            if path == "/api/v1/tasks/counts" { return (200, countsData) }
            if path == "/api/v1/tasks/calendar" { return (200, calData) }
            return (404, Data())
        }

        store.selectedListId = "list-work"
        store.tasks = [flushTask]
        store.selectedTaskId = flushTask.id

        let snapshot1 = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot2 = Date(timeIntervalSince1970: 1_800_000_005)
        // Newer draft exists with a newer `savedAt` (`snapshot2`) while detached flush sends `snapshot1`
        let newerDraft = TaskDraft(
            taskId: flushTask.id,
            title: "第二版较新草稿",
            notes: "后续补充笔记",
            baseUpdatedAt: t0,
            savedAt: snapshot2
        )
        store.saveTaskDraft(newerDraft, immediate: true)

        store.flushDetachedTaskEdit(
            taskId: flushTask.id,
            baseline: flushTask,
            fields: ["title": "第一版草稿"],
            expectedUpdatedAt: t0,
            snapshotSavedAt: snapshot1
        )
        let deadline1 = Date().addingTimeInterval(2.0)
        while Date() < deadline1 && store.externalTaskPatches[flushTask.id]?.updatedAt != t1 {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        let notice1 = try XCTUnwrap(store.externalTaskPatches[flushTask.id])
        XCTAssertEqual(notice1.previousUpdatedAt, t0)
        XCTAssertEqual(notice1.updatedAt, t1)
        XCTAssertEqual(notice1.clearsDirtyIfMatchesSavedAt, snapshot1)

        // Newer draft must NOT be cleared or overwritten; only its `baseUpdatedAt` advances to `t1`
        let rebasedDraft = try XCTUnwrap(store.latestTaskDraft(taskId: flushTask.id))
        XCTAssertEqual(rebasedDraft.title, "第二版较新草稿")
        XCTAssertEqual(rebasedDraft.notes, "后续补充笔记")
        XCTAssertEqual(rebasedDraft.baseUpdatedAt, t1)
        XCTAssertEqual(rebasedDraft.savedAt, snapshot2)

        // Second flush matching exact `snapshot2` clears the draft cleanly and emits matching notice
        store.consumeExternalTaskPatch(taskId: flushTask.id, nonce: notice1.nonce)
        store.flushDetachedTaskEdit(
            taskId: flushTask.id,
            baseline: flushedT1,
            fields: ["title": "第二版较新草稿", "notes": "后续补充笔记"],
            expectedUpdatedAt: t1,
            snapshotSavedAt: snapshot2
        )
        let deadline2 = Date().addingTimeInterval(2.0)
        while Date() < deadline2 && store.externalTaskPatches[flushTask.id]?.updatedAt != t2 {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        let notice2 = try XCTUnwrap(store.externalTaskPatches[flushTask.id])
        XCTAssertEqual(notice2.previousUpdatedAt, t1)
        XCTAssertEqual(notice2.updatedAt, t2)
        XCTAssertEqual(notice2.clearsDirtyIfMatchesSavedAt, snapshot2)
        XCTAssertNil(store.latestTaskDraft(taskId: flushTask.id))

        // 3. `handleTaskDrop` onto user list syncs `draft.listId` + `externalTaskPatches[id].changedFields`,
        //    supports `smart:inbox`, and refuses to reopen `.canceled` tasks dropped onto `smart:done`.
        store.selectedListId = "list-inbox"
        store.tasks = [dropTask, canceledTask]
        store.selectedTaskId = dropTask.id
        let dropDraft = TaskDraft(
            taskId: dropTask.id,
            title: "未保存编辑标题",
            notes: "草稿内容",
            baseUpdatedAt: t0,
            savedAt: Date(),
            listId: "list-inbox"
        )
        store.saveTaskDraft(dropDraft, immediate: true)

        await store.handleTaskDrop(taskId: dropTask.id, ontoListId: "list-work")
        XCTAssertEqual(recorder.dropBodies.count, 1)
        XCTAssertEqual(recorder.dropBodies[0]["listId"] as? String, "list-work")
        XCTAssertEqual(store.latestTaskDraft(taskId: dropTask.id)?.listId, "list-work")
        XCTAssertEqual(store.latestTaskDraft(taskId: dropTask.id)?.title, "未保存编辑标题")
        XCTAssertEqual(store.latestTaskDraft(taskId: dropTask.id)?.baseUpdatedAt, t1)
        XCTAssertTrue(store.externalTaskPatches[dropTask.id]?.changedFields.contains("listId") == true)

        // Drop onto `smart:inbox` resolves default inbox list UUID and updates `listId` back to `list-inbox`
        store.selectedListId = "list-work"
        store.tasks = [dropToWork, canceledTask]
        store.selectedTaskId = dropTask.id
        await store.handleTaskDrop(taskId: dropTask.id, ontoListId: SmartListId.inbox.rawValue)
        XCTAssertEqual(recorder.dropBodies.count, 2)
        XCTAssertEqual(recorder.dropBodies[1]["listId"] as? String, "list-inbox")
        XCTAssertEqual(store.latestTaskDraft(taskId: dropTask.id)?.listId, "list-inbox")

        // Dropping a `.canceled` task onto `smart:done` must be a safe no-op (never reopens it)
        await store.handleTaskDrop(taskId: canceledTask.id, ontoListId: SmartListId.done.rawValue)
        XCTAssertFalse(recorder.canceledTouched)
        XCTAssertEqual(store.tasks.first(where: { $0.id == canceledTask.id })?.status, .canceled)
    }

    func testResilientAgentActionDecodingAndOfflineHabitUndo() async throws {
        // 1. Resilient AgentAction decoding handles float estimateMinutes, free-form payload keys, and malformed subtasks
        let resilientJSON = Data(#"""
        [
          {
            "id": "act-decompose-resilient",
            "actionType": "task.decompose",
            "targetType": "task",
            "targetId": "task-99",
            "payload": {
              "subtasks": [
                { "title": "梳理接口契约", "estimateMinutes": 25.5 },
                { "unexpected": true, "estimateMinutes": "nan" },
                null,
                { "title": "补充回归单测", "estimateMinutes": 15 }
              ],
              "deferCount": 3.0
            },
            "feedback": "pending",
            "payloadSummary": "拆分建议",
            "createdAt": "2027-01-01T08:00:00Z"
          },
          {
            "id": "act-followup-freeform",
            "actionType": "task.followup",
            "targetType": "task",
            "targetId": "task-99",
            "payload": {
              "reason": "waiting_on_external_review",
              "nudgeAfterHours": 12.5,
              "meta": { "channel": "email", "attempts": [1, 2, 3] },
              "draft": 42
            },
            "feedback": "pending",
            "payloadSummary": "跟进提醒",
            "createdAt": "2027-01-01T08:05:00Z"
          }
        ]
        """#.utf8)

        let actions = try JSONDecoder().decode([AgentAction].self, from: resilientJSON)
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions[0].actionType, "task.decompose")
        XCTAssertEqual(actions[0].payload?.deferCount, 3)
        XCTAssertEqual(actions[0].payload?.subtasks?.count, 2)
        XCTAssertEqual(actions[0].payload?.subtasks?[0], AgentSubtaskProposal(title: "梳理接口契约", estimateMinutes: 26))
        XCTAssertEqual(actions[0].payload?.subtasks?[1], AgentSubtaskProposal(title: "补充回归单测", estimateMinutes: 15))

        XCTAssertEqual(actions[1].actionType, "task.followup")
        XCTAssertNil(actions[1].payload?.draft)
        XCTAssertNil(actions[1].payload?.subtasks)

        // Verify `VitalHabit.effectiveTarget` matches daily vs count contracts
        let dailyHabit = VitalHabit(
            id: "h-daily", name: "早起冥想", kind: "daily", targetCount: nil,
            windowStart: nil, windowEnd: nil, active: true, createdBy: "user",
            sortOrder: 0, outcomeId: nil, createdAt: nil, updatedAt: nil, todayDone: 0, todayTotal: 3
        )
        XCTAssertEqual(dailyHabit.effectiveTarget, 1)

        // 2. Offline habit undo pops queued `.tickHabit` and decrements optimistic `todayDone` without hitting network
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-v8-offline-undo-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        final class NetworkHitCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var _hits = 0
            func increment() { lock.lock(); _hits += 1; lock.unlock() }
            var hits: Int { lock.lock(); defer { lock.unlock() }; return _hits }
        }
        let counter = NetworkHitCounter()
        MockVitalStoreAPIProtocol.setHandler { _ in
            counter.increment()
            return (500, Data())
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let todayKey = VitalDate.ymd(Date(), timeZone: store.userTimeZone)
        let countHabit = VitalHabit(
            id: "h-pushups", name: "俯卧撑", kind: "count", targetCount: 3,
            windowStart: nil, windowEnd: nil, active: true, createdBy: "user",
            sortOrder: 0, outcomeId: nil, createdAt: nil, updatedAt: nil, todayDone: 2, todayTotal: 3
        )
        XCTAssertEqual(countHabit.effectiveTarget, 3)

        let unrelatedOp = OfflineOperation(kind: .createTask, payload: ["title": "离线任务"], label: "离线任务")
        let habitTickOp = OfflineOperation(kind: .tickHabit, targetId: countHabit.id, label: countHabit.name)
        store.habits = [countHabit]
        store.habitCheckins = [countHabit.id: [todayKey: 2]]
        XCTAssertTrue(store.offlineWrites.enqueue(unrelatedOp))
        XCTAssertTrue(store.offlineWrites.enqueue(habitTickOp))

        await store.undoHabitTick(countHabit)
        XCTAssertEqual(counter.hits, 0)
        XCTAssertEqual(store.offlineQueue.count, 1)
        XCTAssertEqual(store.offlineQueue.first?.id, unrelatedOp.id)
        XCTAssertEqual(store.habits.first(where: { $0.id == countHabit.id })?.todayDone, 1)
        XCTAssertEqual(store.habitCheckins[countHabit.id]?[todayKey], 1)
    }

    func testV10InboxDraftPersistenceTagEvictionAndDetachedReportFlush() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-v10-drafts-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // 1. AccountStore InboxDraft persistence & account isolation
        let accountStore = AccountStore(baseDirectory: tempDir)
        let draft = InboxDraft(
            itemId: "inb-1",
            title: "新标题",
            body: "草稿正文",
            baseTitle: "原标题",
            baseBody: "原正文",
            updatedAt: Date()
        )
        accountStore.saveInboxDraft(draft, origin: "https://a.test", userId: "u1", immediate: true)
        accountStore.flushAllSync()

        let reloaded = AccountStore(baseDirectory: tempDir)
        XCTAssertEqual(reloaded.loadInboxDrafts(origin: "https://a.test", userId: "u1")["inb-1"]?.title, "新标题")
        XCTAssertNil(reloaded.loadInboxDrafts(origin: "https://a.test", userId: "u2")["inb-1"])

        // 2. VitalStore: InboxDraft does NOT stall hasUnsavedWork; updateInboxItem evicts tag-filtered items and clears draft
        let nowISO = "2027-01-01T08:00:00Z"
        let inboxItem = InboxItem(
            id: "inb-1",
            title: "原标题",
            outcomeId: nil,
            originalUrl: nil,
            canonicalUrl: nil,
            extractedText: nil,
            excerpt: "原正文",
            byline: nil,
            siteName: nil,
            status: "unread",
            source: "manual",
            capturedAt: nowISO,
            readAt: nil,
            convertedTaskId: nil,
            tagIds: ["tag-a"],
            assets: nil,
            deletedAt: nil,
            createdAt: nowISO,
            updatedAt: nowISO
        )
        var markdownRequested = false
        var reportPatchHit = false
        MockVitalStoreAPIProtocol.setHandler { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            if method == "PATCH", path == "/api/v1/inbox/inb-1" {
                let body = readRequestJSONBody(req)
                let tags = (body["tagIds"] as? [String]) ?? ["tag-a"]
                let title = (body["title"] as? String) ?? "新标题"
                let tagsJSON = tags.map { "\"\($0)\"" }.joined(separator: ",")
                let json = """
                {
                  "id": "inb-1", "title": "\(title)", "source": "manual", "status": "unread",
                  "capturedAt": "\(nowISO)", "excerpt": "草稿正文", "tagIds": [\(tagsJSON)],
                  "createdAt": "\(nowISO)", "updatedAt": "2027-01-01T08:01:00Z"
                }
                """
                return (200, Data(json.utf8))
            }
            if method == "GET", path == "/api/v1/inbox/inb-1/markdown" {
                markdownRequested = true
                return (503, Data("{}".utf8))
            }
            if method == "PATCH", path == "/api/v1/reports/rep-1" {
                reportPatchHit = true
                let json = """
                {
                  "id": "rep-1", "type": "weekly", "periodStart": "2026-12-28", "periodEnd": "2027-01-04",
                  "title": "周报", "revision": 2, "bodyMd": "已自动保存内容",
                  "createdAt": "\(nowISO)", "updatedAt": "2027-01-01T08:05:00Z"
                }
                """
                return (200, Data(json.utf8))
            }
            return (404, Data("{}".utf8))
        }

        let store = makeStubbedStore(tempDir: tempDir)
        store.inboxItems = [inboxItem]
        store.selectedInboxId = "inb-1"
        store.selectedInboxDetail = inboxItem
        store.inboxTagFilter = "tag-a"

        store.saveLocalInboxDraft(draft)
        XCTAssertNotNil(store.loadInboxDraft(itemId: "inb-1"))
        XCTAssertFalse(store.hasUnsavedWork, "Manual-save inbox draft must not trigger 5s auto-save close stall")

        // 2a. Saving title/markdown while keeping active filter tag updates UI immediately (resilient to 503 GET /markdown) and clears local draft
        let updatedBodyOK = await store.updateInboxItem(inboxItem, fields: ["title": "新标题", "markdown": "草稿正文", "tagIds": ["tag-a"]])
        XCTAssertTrue(updatedBodyOK)
        XCTAssertNil(store.loadInboxDraft(itemId: "inb-1"), "Saving inbox title/markdown must clear local draft")
        XCTAssertEqual(store.selectedInboxMarkdown, "草稿正文", "Submitted markdown must update UI immediately without blocking on secondary GET")
        XCTAssertEqual(store.inboxItems.count, 1)

        // 2b. Removing active inboxTagFilter tag evicts item from filtered list and clears stale selection
        let evictedOK = await store.updateInboxItem(inboxItem, fields: ["tagIds": ["tag-b"]])
        XCTAssertTrue(evictedOK)
        XCTAssertTrue(store.inboxItems.isEmpty, "Removing active inboxTagFilter tag must evict item from filtered list")
        XCTAssertNil(store.selectedInboxId)
        XCTAssertEqual(store.selectedInboxMarkdown, "")
        _ = markdownRequested

        // 3. P1-9: flushDetachedReportEdit clears reportDrafts and fires onDraftsClearedWhileWindowHidden without clobbering another selectedReport
        let reportA = ReportListItem(
            id: "rep-1", type: .weekly, periodStart: "2026-12-28", periodEnd: "2027-01-04",
            title: "周报", revision: 1, snapshotAt: nil, createdAt: nowISO, updatedAt: nowISO
        )
        let reportB = VitalReport(
            id: "rep-2", type: .monthly, periodStart: "2027-01-01", periodEnd: "2027-02-01",
            title: "月报", revision: 1, snapshotAt: nil, createdAt: nowISO, updatedAt: nowISO, bodyMd: "月报正文", embeds: nil
        )
        store.reportList = [reportA]
        store.selectedReport = reportB
        store.windowVisible = false
        var draftsClearedCallbackCount = 0
        store.onDraftsClearedWhileWindowHidden = { draftsClearedCallbackCount += 1 }
        store.saveReportDraft(reportId: "rep-1", title: "周报", bodyMd: "已自动保存内容", baseRevision: 1, immediate: true)

        store.flushDetachedReportEdit(
            reportId: "rep-1",
            periodType: "weekly",
            periodKey: "2026-12-28",
            content: "已自动保存内容",
            baseUpdatedAt: nowISO
        )
        try? await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertTrue(reportPatchHit, "flushDetachedReportEdit must PATCH dirty report in background")
        XCTAssertNil(store.reportDrafts["rep-1"], "Successful detached report flush must clear reportDrafts")
        XCTAssertEqual(store.selectedReport?.id, "rep-2", "Background report flush must not clobber newly selected report")
        XCTAssertGreaterThanOrEqual(draftsClearedCallbackCount, 1, "Clearing last hidden draft must notify window close controller")
    }

    func testV10DeepLinkRaceGuardDrawerPreservationAndEntityHydration() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-v10-deeplink-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let nowISO = "2027-01-01T08:00:00Z"
        var todayHits = 0
        var task404Hits = 0
        MockVitalStoreAPIProtocol.setHandler { req in
            let path = req.url?.path ?? ""
            if path == "/api/v1/today" {
                todayHits += 1
                return (200, Data("{\"overdue\":[],\"dueToday\":[],\"completedToday\":[],\"habits\":[]}".utf8))
            }
            if path == "/api/v1/tasks/t-deleted" {
                task404Hits += 1
                return (404, Data("{\"error\":\"not found\"}".utf8))
            }
            if path == "/api/v1/tasks/t-remote" {
                let json = """
                {
                  "id": "t-remote", "listId": "l2", "title": "远端任务标题", "notes": "",
                  "status": "todo", "priority": 1, "pinned": false, "deferCount": 0,
                  "delegable": false, "agentScheduled": false, "isMilestone": false,
                  "reminderMode": "none", "isAllDay": false, "timezone": "Asia/Shanghai",
                  "sortOrder": 0, "tagIds": [],
                  "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                }
                """
                return (200, Data(json.utf8))
            }
            if path == "/api/v1/inbox/inb-remote" {
                let json = """
                {
                  "id": "inb-remote", "title": "远端收集标题", "source": "manual",
                  "status": "archived", "capturedAt": "\(nowISO)", "tagIds": [],
                  "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                }
                """
                return (200, Data(json.utf8))
            }
            return (200, Data("[]".utf8))
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let currentTask = VitalTask(
            id: "t-open", listId: "l1", parentId: nil, outcomeId: nil,
            title: "当前打开的任务", notes: "", status: .todo, priority: 1, pinned: false,
            estimateMinutes: nil, deferCount: 0, delegable: false, habitId: nil, habitSeq: nil,
            calendarKey: nil, agentScheduled: false, isMilestone: false,
            dueAt: nil, startAt: nil, reminderMode: "none", reminderOffsetMinutes: nil, reminderAt: nil,
            isAllDay: false, timezone: "Asia/Shanghai", recurrence: nil, recurrenceKind: nil, recurrenceDtstart: nil,
            completedAt: nil, completionId: nil, sortOrder: 0, tagIds: [], deletedAt: nil,
            createdAt: nowISO, updatedAt: nowISO
        )

        // 1. P2-19: Clicking deleted `[[task:...]]` preserves existing drawer task and shows toast
        store.openTaskInspector(task: currentTask, in: .today)
        XCTAssertEqual(store.todayInspectorTaskId, "t-open")

        await store.openTaskInspector(taskId: "t-deleted", in: .today)
        XCTAssertEqual(store.todayInspectorTaskId, "t-open", "Failed fetch for deleted task must preserve currently open drawer")
        XCTAssertTrue(store.toast?.message.contains("不存在") == true)

        // 2. UX-4: hydrateEntityTitles populates resolvedEntityTitles and negative-caches 404s
        store.hydrateEntityTitles(for: [
            (kind: "task", id: "t-remote"),
            (kind: "inbox", id: "inb-remote"),
            (kind: "task", id: "t-deleted"),
        ])
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(store.resolvedEntityTitles["task:t-remote"], "远端任务标题")
        XCTAssertEqual(store.resolvedEntityTitles["inbox:inb-remote"], "远端收集标题")
        let hitsAfterFirst = task404Hits
        store.hydrateEntityTitles(for: [(kind: "task", id: "t-deleted")])
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(task404Hits, hitsAfterFirst, "404 entity ID must be negative-cached and not re-fetched")

        // 3. P1-8 & P2-22: `.today` deep link triggers refreshToday(), and immediate refreshIfStaleOnWindowReopen() is suppressed
        store.openFromNotificationURL("vital://today")
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(todayHits, 1, ".today deep link must trigger refreshToday()")

        store.refreshIfStaleOnWindowReopen()
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(todayHits, 1, "refreshIfStaleOnWindowReopen right after deep link must be suppressed to avoid race")
    }

    func testV11InboxBodyGateConvertCleanupSyncProtectionAndTransientHydration() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-v11-inbox-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let nowISO = "2027-01-01T09:00:00Z"
        var inboxDetailShouldFail = true
        var flakyTaskAttempts = 0
        MockVitalStoreAPIProtocol.setHandler { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            if method == "GET", path == "/api/v1/inbox/inb-gate" {
                if inboxDetailShouldFail {
                    return (503, Data("{\"error\":\"unavailable\"}".utf8))
                }
                let json = """
                {
                  "id": "inb-gate", "title": "门禁测试", "source": "manual", "status": "unread",
                  "capturedAt": "\(nowISO)", "extractedText": "服务端正文", "tagIds": [],
                  "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                }
                """
                return (200, Data(json.utf8))
            }
            if method == "GET", path == "/api/v1/inbox/inb-gate/markdown" {
                if inboxDetailShouldFail {
                    return (503, Data("{\"error\":\"unavailable\"}".utf8))
                }
                return (200, Data("{\"markdown\":\"服务端正文\"}".utf8))
            }
            if method == "POST", path == "/api/v1/inbox/inb-gate/convert" {
                let json = """
                {
                  "inbox": {
                    "id": "inb-gate", "title": "门禁测试", "source": "manual", "status": "converted",
                    "capturedAt": "\(nowISO)", "convertedTaskId": "t-conv", "tagIds": [],
                    "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                  },
                  "task": {
                    "id": "t-conv", "listId": "l1", "title": "门禁测试", "notes": "",
                    "status": "todo", "priority": 1, "pinned": false, "deferCount": 0,
                    "delegable": false, "agentScheduled": false, "isMilestone": false,
                    "reminderMode": "none", "isAllDay": false, "timezone": "Asia/Shanghai",
                    "sortOrder": 0, "tagIds": [], "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                  }
                }
                """
                return (200, Data(json.utf8))
            }
            if method == "GET", path == "/api/v1/tasks/t-flaky" {
                flakyTaskAttempts += 1
                if flakyTaskAttempts == 1 {
                    return (503, Data("{\"error\":\"transient\"}".utf8))
                }
                let json = """
                {
                  "id": "t-flaky", "listId": "l1", "title": "重试恢复任务", "notes": "",
                  "status": "todo", "priority": 1, "pinned": false, "deferCount": 0,
                  "delegable": false, "agentScheduled": false, "isMilestone": false,
                  "reminderMode": "none", "isAllDay": false, "timezone": "Asia/Shanghai",
                  "sortOrder": 0, "tagIds": [], "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                }
                """
                return (200, Data(json.utf8))
            }
            if method == "GET", path == "/api/v1/tasks/counts" {
                return (200, Data("{\"counts\":{}}".utf8))
            }
            return (200, Data("{}".utf8))
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let item = InboxItem(
            id: "inb-gate", title: "门禁测试", outcomeId: nil, originalUrl: nil, canonicalUrl: nil,
            extractedText: nil, excerpt: nil, byline: nil, siteName: nil, status: "unread",
            source: "manual", capturedAt: nowISO, readAt: nil, convertedTaskId: nil,
            tagIds: [], assets: nil, deletedAt: nil, createdAt: nowISO, updatedAt: nowISO
        )
        store.inboxItems = [item]

        // 1. P1-3: Failed selectInboxItem must NOT mark loadedInboxBodyId
        await store.selectInboxItem("inb-gate")
        XCTAssertNil(store.loadedInboxBodyId, "Failed body load must leave loadedInboxBodyId nil")

        // Succeeding sets loadedInboxBodyId; trimMemoryForClosedMainWindow resets it
        inboxDetailShouldFail = false
        await store.selectInboxItem("inb-gate")
        XCTAssertEqual(store.loadedInboxBodyId, "inb-gate")
        XCTAssertEqual(store.selectedInboxMarkdown, "服务端正文")

        store.trimMemoryForClosedMainWindow()
        XCTAssertNil(store.loadedInboxBodyId, "trimMemoryForClosedMainWindow must reset loadedInboxBodyId")

        // 2. P1-10: convertInboxToTask clears preserved InboxDraft
        store.saveLocalInboxDraft(InboxDraft(
            itemId: "inb-gate", title: "改过标题", body: "改过正文",
            baseTitle: "门禁测试", baseBody: "服务端正文", updatedAt: Date()
        ))
        XCTAssertNotNil(store.loadInboxDraft(itemId: "inb-gate"))
        let converted = await store.convertInboxToTask(item)
        XCTAssertTrue(converted)
        XCTAssertNil(store.loadInboxDraft(itemId: "inb-gate"), "convertInboxToTask must clear stale InboxDraft")

        // 3. P2-13: Transient 503 must NOT poison entityTitleMissing; subsequent retry succeeds + cachedEntityTitle works
        store.hydrateEntityTitles(for: [(kind: "task", id: "t-flaky")])
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(store.resolvedEntityTitles["task:t-flaky"])
        XCTAssertEqual(flakyTaskAttempts, 1)

        store.hydrateEntityTitles(for: [(kind: "task", id: "t-flaky")])
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(flakyTaskAttempts, 2, "Transient 503 must stay retryable")
        XCTAssertEqual(store.cachedEntityTitle(kind: "task", id: "t-flaky"), "重试恢复任务")
    }

    func testV11ChainedDetachedReportFlushConflictIsolationAndColdDeepLink() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-mac-v11-report-\(UUID().uuidString)", isDirectory: true)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let nowISO = "2027-01-01T09:00:00Z"
        var serverRev = 1
        var patchRevisions: [Int] = []
        var patchBodies: [String] = []
        let force409ForRepConflict = true
        var loadTasksRequests = 0
        MockVitalStoreAPIProtocol.setHandler { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            if method == "PATCH", path == "/api/v1/reports/rep-chain" {
                let body = readRequestJSONBody(req)
                let base = (body["revision"] as? Int) ?? -1
                let md = (body["bodyMd"] as? String) ?? ""
                patchRevisions.append(base)
                patchBodies.append(md)
                if base == 1 {
                    // Simulate in-flight RTT on Flush #1 so Flush #2 arrives mid-flight and must chain (never cancel/self-409).
                    Thread.sleep(forTimeInterval: 0.08)
                }
                if base != serverRev {
                    return (409, Data("{\"error\":\"revision conflict\"}".utf8))
                }
                serverRev += 1
                let json = """
                {
                  "id": "rep-chain", "type": "weekly", "periodStart": "2026-12-28", "periodEnd": "2027-01-04",
                  "title": "周报", "revision": \(serverRev), "bodyMd": "\(md)",
                  "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                }
                """
                return (200, Data(json.utf8))
            }
            if method == "PATCH", path == "/api/v1/reports/rep-409" {
                if force409ForRepConflict {
                    return (409, Data("{\"error\":\"revision conflict\"}".utf8))
                }
                return (200, Data("{}".utf8))
            }
            if method == "GET", path == "/api/v1/tasks" {
                loadTasksRequests += 1
                return (200, Data("{\"items\":[],\"nextCursor\":null}".utf8))
            }
            if method == "GET", path == "/api/v1/tasks/t-cold" {
                let json = """
                {
                  "id": "t-cold", "listId": "l1", "title": "冷启动深链任务", "notes": "",
                  "status": "todo", "priority": 1, "pinned": false, "deferCount": 0,
                  "delegable": false, "agentScheduled": false, "isMilestone": false,
                  "reminderMode": "none", "isAllDay": false, "timezone": "Asia/Shanghai",
                  "sortOrder": 0, "tagIds": [], "createdAt": "\(nowISO)", "updatedAt": "\(nowISO)"
                }
                """
                return (200, Data(json.utf8))
            }
            return (200, Data("{}".utf8))
        }

        let store = makeStubbedStore(tempDir: tempDir)
        let repOther = VitalReport(
            id: "rep-other", type: .monthly, periodStart: "2027-01-01", periodEnd: "2027-02-01",
            title: "月报", revision: 1, snapshotAt: nil, createdAt: nowISO, updatedAt: nowISO, bodyMd: "月报", embeds: nil
        )
        store.selectedReport = repOther

        // 1. P1-8: Chained detached flushes serialize rev 1 -> 2 -> 3 with 0 self-409s when Flush #2 arrives mid-flight
        let t1 = Date()
        let t2 = t1.addingTimeInterval(0.1)
        store.flushDetachedReportEdit(
            reportId: "rep-chain", periodType: "weekly", periodKey: "2026-12-28",
            content: "第一版", title: "周报", baseRevision: 1, draftSavedAt: t1
        )
        // Yield briefly so Flush #1 starts its HTTP PATCH before Flush #2 arrives
        try? await Task.sleep(nanoseconds: 25_000_000)
        store.flushDetachedReportEdit(
            reportId: "rep-chain", periodType: "weekly", periodKey: "2026-12-28",
            content: "第二版", title: "周报", baseRevision: 1, draftSavedAt: t2
        )
        try? await Task.sleep(nanoseconds: 350_000_000)

        XCTAssertEqual(serverRev, 3, "Chained detached flushes must complete sequentially without self-409")
        XCTAssertEqual(patchRevisions, [1, 2])
        XCTAssertEqual(patchBodies, ["第一版", "第二版"])
        XCTAssertNil(store.reportDrafts["rep-chain"])
        XCTAssertEqual(store.reportLastFlushedSavedAt["rep-chain"], t2)

        // 2. P1-8: Detached 409 on non-selected rep-409 isolates per-ID conflict & immediately unblocks hidden window close
        store.windowVisible = false
        var hiddenClearedCount = 0
        store.onDraftsClearedWhileWindowHidden = { hiddenClearedCount += 1 }
        store.flushDetachedReportEdit(
            reportId: "rep-409", periodType: "daily", periodKey: "2027-01-01",
            content: "冲突内容", title: "日报", baseRevision: 1, draftSavedAt: Date()
        )
        try? await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertNotNil(store.reportConflict(for: "rep-409"), "Detached 409 must be recorded per report ID")
        XCTAssertNil(store.reportConflictMessage, "Conflict on rep-409 must not leak onto selected rep-other")
        XCTAssertFalse(store.hasFlushableUnsavedWork, "Only conflicted draft left => hasFlushableUnsavedWork must be false so ⌘W never stalls 5s")
        XCTAssertGreaterThanOrEqual(hiddenClearedCount, 1)
        _ = force409ForRepConflict

        // 3. P1-9: Cold-launch deep link sets selectedTaskId synchronously so bootstrapAll() preserves it
        store.openFromNotificationURL("vital://todos?task=t-cold")
        XCTAssertEqual(store.activeSection, .todos)
        XCTAssertEqual(store.selectedTaskId, "t-cold")
        let reqsBeforeBootstrap = loadTasksRequests
        await store.bootstrapAll()
        XCTAssertEqual(store.selectedTaskId, "t-cold", "bootstrapAll must preserve cold-launch deep-linked selectedTaskId")
        _ = reqsBeforeBootstrap
    }

    func testAutoSaveCancelsOnlyTheTimer() async throws {
        let timer = EditorAutoSave()
        var results: [Bool] = []
        timer.schedule(after: 1_000_000_000) { XCTFail("Superseded timer fired") }
        timer.schedule(after: 1_000_000) {
            // Both editors also call cancel() when entering save manually.
            timer.cancel()
            await Task.yield()
            results.append(Task.isCancelled)
        }
        let deadline = Date().addingTimeInterval(2)
        while results.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(results, [false])
    }

    func testDetachedTaskWritesUseOnlyLocallyRebasedVersions() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStubbedStore(tempDir: dir)
        let t0 = "2027-01-01T01:00:00.000Z"
        let t1 = "2027-01-01T01:00:01.000Z"
        let t2 = "2027-01-01T01:00:02.000Z"
        let base = makeTestTask(id: "chain", title: "original", updatedAt: t0)
        let first = try JSONEncoder().encode(makeTestTask(id: base.id, title: "first", updatedAt: t1))
        let second = try JSONEncoder().encode(makeTestTask(id: base.id, title: "second", updatedAt: t2))
        store.tasks = [base]
        MockVitalStoreAPIProtocol.setHandler { req in
            guard req.httpMethod == "PATCH" else { return (404, Data()) }
            let body = readRequestJSONBody(req)
            let version = body["expectedUpdatedAt"] as? String
            if body["title"] as? String == "first", version == t0 { return (200, first) }
            if body["title"] as? String == "second", version == t1 { return (200, second) }
            return (409, Data("{}".utf8))
        }
        // Queue both before yielding. The second edit still has the original base.
        let now = Date()
        for (index, title) in ["first", "second"].enumerated() {
            let stamp = now.addingTimeInterval(TimeInterval(index))
            store.saveTaskDraft(TaskDraft(taskId: base.id, title: title, notes: "", baseUpdatedAt: t0, savedAt: stamp))
            store.flushDetachedTaskEdit(
                taskId: base.id, baseline: base, fields: ["title": title],
                expectedUpdatedAt: t0, snapshotSavedAt: stamp
            )
        }
        let deadline = Date().addingTimeInterval(2)
        while store.latestTaskDraft(taskId: base.id) != nil, Date() < deadline, !store.hasTaskConflicts {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertNil(store.latestTaskDraft(taskId: base.id))
        XCTAssertEqual(store.cachedTask(id: base.id)?.updatedAt, t2)
        XCTAssertFalse(store.hasTaskConflicts)
    }

    func testInboxSaveKeepsNewerDraftAndFailedMarkdownIsReadOnly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStubbedStore(tempDir: dir)
        let stamp = "2027-01-01T01:00:00.000Z"
        let item = InboxItem(
            id: "article", title: "title", extractedText: "preview", status: "unread",
            source: "manual", capturedAt: stamp, tagIds: [], createdAt: stamp, updatedAt: stamp
        )
        let response = try JSONEncoder().encode(item)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        MockVitalStoreAPIProtocol.setHandler { req in
            if req.httpMethod == "PATCH", readRequestJSONBody(req)["markdown"] as? String == "first" {
                started.signal()
                _ = release.wait(timeout: .now() + 4)
            }
            return req.url?.path.hasSuffix("/markdown") == true ? (503, Data("{}".utf8)) : (200, response)
        }
        store.inboxItems = [item.listSummary]
        await store.selectInboxItem(item.id)
        XCTAssertNil(store.loadedInboxBodyId)
        XCTAssertEqual(store.selectedInboxMarkdown, "preview")
        XCTAssertNil(store.inboxItems.first?.extractedText)

        let firstDraftNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.inboxDraftIds
        } onChange: {
            firstDraftNotified.withLock { $0 = true }
        }
        let submitted = InboxDraft(
            itemId: item.id, title: item.title, body: "first", baseTitle: item.title,
            baseBody: "original", updatedAt: Date()
        )
        store.saveLocalInboxDraft(submitted)
        XCTAssertTrue(firstDraftNotified.withLock { $0 })
        let pending = Task {
            await store.updateInboxItem(item, fields: ["markdown": submitted.body], submittedDraft: submitted)
        }
        let deadline = Date().addingTimeInterval(2)
        func requestStarted() -> Bool { started.wait(timeout: .now()) == .success }
        while !requestStarted() {
            guard Date() < deadline else {
                release.signal()
                XCTFail("First PATCH did not start")
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let subsequentDraftNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.inboxDraftIds
            _ = store.tasks
        } onChange: {
            subsequentDraftNotified.withLock { $0 = true }
        }
        var latest = submitted
        for index in 1...100 {
            latest.body = "edit \(index)"
            latest.updatedAt = submitted.updatedAt.addingTimeInterval(TimeInterval(index))
            store.saveLocalInboxDraft(latest)
        }
        XCTAssertFalse(subsequentDraftNotified.withLock { $0 })
        // Reopening the same item creates a fresh view while the old PATCH is pending.
        let duplicate = await store.updateInboxItem(item, fields: ["markdown": latest.body], submittedDraft: latest)
        XCTAssertFalse(duplicate)
        XCTAssertTrue(store.toast?.message.contains("上一版") == true)
        release.signal()
        let success = await pending.value
        XCTAssertTrue(success)
        XCTAssertEqual(store.loadInboxDraft(itemId: item.id)?.body, "edit 100")
        XCTAssertEqual(store.loadInboxDraft(itemId: item.id)?.baseBody, "first")
        let retry = await store.updateInboxItem(item, fields: ["markdown": latest.body])
        XCTAssertTrue(retry)
        XCTAssertNil(store.loadInboxDraft(itemId: item.id))
        XCTAssertNil(store.inboxItems.first?.extractedText)
        store.accountStore.flushAllSync()
    }

    func testWidgetSubmissionPreservesSubsequentEdits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStubbedStore(tempDir: dir)
        store.widget.composeMode = true
        store.widget.captureTarget = .inbox
        store.widget.quickInputText = "first"
        let stamp = "2027-01-01T01:00:00.000Z"
        let item = InboxItem(
            id: "widget", title: "first", status: "unread", source: "manual", capturedAt: stamp,
            tagIds: [], createdAt: stamp, updatedAt: stamp
        )
        let response = try JSONEncoder().encode(item)
        let release = DispatchSemaphore(value: 0)
        MockVitalStoreAPIProtocol.setHandler { req in
            if req.httpMethod == "POST" { _ = release.wait(timeout: .now() + 3) }
            if req.url?.path.hasSuffix("/markdown") == true {
                return (200, Data(#"{"markdown":"first"}"#.utf8))
            }
            return (200, response)
        }
        let pending = Task { await store.submitWidgetQuickCapture() }
        let deadline = Date().addingTimeInterval(2)
        while !store.widget.saving, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        store.widget.quickInputText = "second"
        release.signal()
        await pending.value
        XCTAssertEqual(store.inboxItems.first?.title, "first")
        XCTAssertTrue(store.widget.composeMode)
        XCTAssertEqual(store.widget.quickInputText, "second")
    }

    func testInboxMediaRejectsChangedFileAndPreviousSessionDrop() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3]).write(to: url)
        let media = try XCTUnwrap(VitalStore.validatedLocalFile(at: url))
        let unchanged = try await media.loadData()
        XCTAssertEqual(unchanged, Data([1, 2, 3]))
        try Data([4, 5]).write(to: url)
        do {
            _ = try await media.loadData()
            XCTFail("Media must be validated again before upload")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(url.lastPathComponent))
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStubbedStore(tempDir: dir)
        await store.receiveInboxMedia([media], itemId: nil, generation: store.sessionGeneration - 1)
        XCTAssertTrue(store.quickCreatePendingMedia.isEmpty)
        XCTAssertFalse(store.showQuickCreateInbox)
    }

}

func readRequestJSONBody(_ request: URLRequest) -> [String: Any] {
    let data: Data
    if let body = request.httpBody {
        data = body
    } else if let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&chunk, maxLength: chunk.count)
            if count > 0 { buf.append(chunk, count: count) } else { break }
        }
        data = buf
    } else {
        return [:]
    }
    return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

final class MockVitalStoreAPIProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (Int, Data))?

    static func setHandler(_ newHandler: ((URLRequest) throws -> (Int, Data))?) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let current = Self.handler
        Self.lock.unlock()

        guard let current, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try current(request)
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
