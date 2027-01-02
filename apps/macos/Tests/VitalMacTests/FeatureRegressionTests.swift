import AppKit
import Foundation
import Observation
import os
import XCTest
@testable import VitalMac

private final class FeatureRegressionMockAPIProtocol: URLProtocol {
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

@MainActor
final class FeatureRegressionTests: XCTestCase {
    // MARK: - Helpers

    private func makeTempDir(_ label: String = "feat") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-5b-\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeStore(
        tempDir: URL,
        timezone: String = "Asia/Shanghai",
        activate: Bool = true
    ) -> VitalStore {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FeatureRegressionMockAPIProtocol.self]
        let store = VitalStore(
            transport: URLSession(configuration: cfg),
            baseStorageDirectory: tempDir,
            persistPreferences: false
        )
        if activate {
            let session = StoredSession(
                origin: "https://example.invalid",
                accessToken: "mock-token-5b",
                refreshToken: "mock-refresh-5b",
                user: UserProfile(
                    id: "user-5b",
                    email: "tester@example.invalid",
                    displayName: "Tester",
                    timezone: timezone
                )
            )
            store.activateSession(session, persistToKeychain: false)
        }
        return store
    }

    private func makeTask(
        id: String,
        listId: String = "list-1",
        parentId: String? = nil,
        title: String = "Task",
        notes: String = "",
        status: TaskStatus = .todo,
        priority: Int = 3,
        pinned: Bool = false,
        dueAt: String? = nil,
        startAt: String? = nil,
        isAllDay: Bool = false,
        recurrenceKind: String? = nil,
        completedAt: String? = nil,
        completionId: String? = nil,
        deletedAt: String? = nil,
        createdAt: String = "2027-01-01T00:00:00Z",
        updatedAt: String = "2027-01-01T00:00:00Z"
    ) -> VitalTask {
        VitalTask(
            id: id,
            listId: listId,
            parentId: parentId,
            outcomeId: nil,
            title: title,
            notes: notes,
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
            startAt: startAt,
            reminderMode: nil,
            reminderOffsetMinutes: nil,
            reminderAt: nil,
            isAllDay: isAllDay,
            timezone: "Asia/Shanghai",
            recurrence: nil,
            recurrenceKind: recurrenceKind,
            recurrenceDtstart: nil,
            completedAt: completedAt,
            completionId: completionId,
            sortOrder: 0,
            tagIds: [],
            deletedAt: deletedAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func makeReport(
        id: String,
        type: ReportPeriodType = .daily,
        periodStart: String = "2027-01-01",
        periodEnd: String = "2027-01-02",
        title: String = "2027-01-01 日复盘",
        revision: Int = 1,
        bodyMd: String = "原始内容"
    ) -> VitalReport {
        VitalReport(
            id: id,
            type: type,
            periodStart: periodStart,
            periodEnd: periodEnd,
            title: title,
            revision: revision,
            snapshotAt: nil,
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: "2027-01-01T00:00:00Z",
            bodyMd: bodyMd,
            embeds: nil
        )
    }

    private func makeInboxItem(
        id: String,
        title: String = "Inbox Entry",
        status: String = "unread",
        originalUrl: String? = nil,
        createdAt: String = "2027-01-01T08:00:00Z",
        updatedAt: String = "2027-01-01T08:00:00Z"
    ) -> InboxItem {
        InboxItem(
            id: id,
            title: title,
            outcomeId: nil,
            originalUrl: originalUrl,
            canonicalUrl: nil,
            extractedText: nil,
            excerpt: nil,
            byline: nil,
            siteName: nil,
            status: status,
            source: "manual",
            capturedAt: createdAt,
            readAt: nil,
            convertedTaskId: nil,
            tagIds: [],
            assets: nil,
            deletedAt: nil,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func makeTodayDashboard(
        tasks: [VitalTask] = [],
        inboxPending: Int = 0,
        recommendations: [NowRecommendation] = []
    ) -> TodayDashboard {
        TodayDashboard(
            outcomes: [],
            tasks: tasks,
            nextCursor: nil,
            taskTotal: tasks.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count,
            doneTodayCount: 0,
            pulse: TodayPulse(inboxPending: inboxPending, reportStreak: 1, todayReportId: nil, upcomingDay: nil),
            now: TodayNow(continuousMinutes: 60, quiet: false, recommendations: recommendations, reason: ""),
            generatedAt: "2027-01-01T00:00:00Z"
        )
    }

    /// Picks a timezone whose current wall-clock hour is well away from midnight so `+120s` never rolls the day.
    private func safeMiddayTimeZoneId() -> String {
        for id in ["UTC", "Asia/Shanghai", "America/New_York", "Pacific/Honolulu"] {
            guard let tz = TimeZone(identifier: id) else { continue }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            let hour = cal.component(.hour, from: Date())
            if hour < 22 { return id }
        }
        return "UTC"
    }

    // MARK: - P0-1: openReport failure preserves draft & selection

    func testOpenReportFailurePreservesDraftAndSuccessReturnsFreshReport() async throws {
        let dir = makeTempDir("p0-1")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir)
        let original = makeReport(id: "rep-1", title: "原复盘", revision: 2, bodyMd: "旧内容")
        store.selectedReport = original
        store.saveReportDraft(
            reportId: original.id,
            title: "未保存标题",
            bodyMd: "未保存草稿正文",
            baseRevision: 2,
            immediate: true
        )

        // HTTP 500 on GET /api/v1/reports/rep-1 must return nil and preserve both selectedReport and draft.
        FeatureRegressionMockAPIProtocol.setHandler { req in
            if req.url?.path == "/api/v1/reports/rep-1" {
                return (500, Data(#"{"message":"internal error"}"#.utf8))
            }
            return (404, Data("{}".utf8))
        }

        let failedResult = await store.openReport(id: "rep-1")
        XCTAssertNil(failedResult)
        XCTAssertEqual(store.selectedReport, original)
        XCTAssertEqual(store.reportDrafts["rep-1"]?.title, "未保存标题")
        XCTAssertEqual(store.reportDrafts["rep-1"]?.bodyMd, "未保存草稿正文")
        XCTAssertEqual(store.toast?.isError, true)

        // HTTP 200 returns fresh VitalReport and updates selectedReport cleanly.
        let fresh = makeReport(id: "rep-1", title: "服务端新复盘", revision: 3, bodyMd: "服务端最新内容")
        let freshData = try JSONEncoder().encode(fresh)
        let review = ReportReview(
            reportId: fresh.id,
            type: .daily,
            periodStart: fresh.periodStart,
            periodEnd: fresh.periodEnd,
            completed: [],
            carried: [],
            captured: [],
            habitProgress: []
        )
        let reviewData = try JSONEncoder().encode(review)
        let listData = try JSONEncoder().encode(ReportCollection(items: [], nextCursor: nil))
        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/reports/rep-1":
                return (200, freshData)
            case "/api/v1/reports/rep-1/review":
                return (200, reviewData)
            case "/api/v1/reports":
                return (200, listData)
            default:
                return (404, Data("{}".utf8))
            }
        }

        let loaded = await store.openReport(id: "rep-1")
        XCTAssertEqual(loaded, fresh)
        XCTAssertEqual(store.selectedReport, fresh)
        XCTAssertEqual(store.reportDrafts["rep-1"]?.bodyMd, "未保存草稿正文")
    }

    // MARK: - P1-1: nextOverdueBoundary & overdueBoundaryTick

    func testNextOverdueBoundaryAndTickBumpsOverdueBoundaryTick() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(VitalDate.parseISO("2027-01-01T10:00:00+08:00"))
        let earlierDue = try XCTUnwrap(VitalDate.parseISO("2027-01-01T10:15:00+08:00"))
        let laterDue = try XCTUnwrap(VitalDate.parseISO("2027-01-01T11:30:00+08:00"))

        let alreadyOverdue = makeTask(id: "t-old", title: "Old", dueAt: "2027-01-01T09:00:00+08:00")
        let allDayTask = makeTask(id: "t-allday", title: "AllDay", dueAt: "2027-01-01T10:05:00+08:00", isAllDay: true)
        let doneTask = makeTask(id: "t-done", title: "Done", status: .done, dueAt: "2027-01-01T10:02:00+08:00", completedAt: "2027-01-01T09:30:00+08:00")
        let nextTimed = makeTask(id: "t-next", title: "Next", dueAt: "2027-01-01T10:15:00+08:00")
        let laterTimed = makeTask(id: "t-later", title: "Later", dueAt: "2027-01-01T11:30:00+08:00")

        let todayBuckets = TodayTaskBuckets.compute(
            dashboardTasks: [alreadyOverdue, allDayTask, doneTask, laterTimed, nextTimed],
            completedTasks: [doneTask],
            timeZone: tz,
            now: now
        )
        XCTAssertEqual(todayBuckets.nextOverdueBoundary, earlierDue)

        let todosGroups = TodosTaskGroups.compute(
            tasks: [alreadyOverdue, allDayTask, doneTask, laterTimed, nextTimed],
            filterText: "",
            sortByPriority: false,
            timeZone: tz,
            now: now
        )
        XCTAssertEqual(todosGroups.nextOverdueBoundary, earlierDue)

        // Verify VitalStore.tick(now:) bumps overdueBoundaryTick only once timed task passes dueAt.
        let dir = makeTempDir("p1-1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let safeTZ = safeMiddayTimeZoneId()
        let store = makeStore(tempDir: dir, timezone: safeTZ)
        store.online = false // Keeps tick() purely local without spawning network/WS refreshes.

        let baseNow = Date()
        let boundary1 = baseNow.addingTimeInterval(60)
        let boundary2 = baseNow.addingTimeInterval(120)
        let t1 = makeTask(id: "live-1", title: "Timed 1", dueAt: VitalDate.formatISOUTC(boundary1), isAllDay: false)
        let t2 = makeTask(id: "live-2", title: "Timed 2", dueAt: VitalDate.formatISOUTC(boundary2), isAllDay: false)
        store.tasks = [t2, t1]

        let initialTick = store.overdueBoundaryTick
        // Before boundary1 -> must NOT bump.
        store.tick(now: boundary1.addingTimeInterval(-5))
        XCTAssertEqual(store.overdueBoundaryTick, initialTick)

        // Passing boundary1 -> MUST bump once.
        store.tick(now: boundary1.addingTimeInterval(1))
        XCTAssertEqual(store.overdueBoundaryTick, initialTick + 1)

        // Still before boundary2 -> must NOT bump again.
        store.tick(now: boundary2.addingTimeInterval(-5))
        XCTAssertEqual(store.overdueBoundaryTick, initialTick + 1)

        // Passing boundary2 -> MUST bump a second time.
        store.tick(now: boundary2.addingTimeInterval(1))
        XCTAssertEqual(store.overdueBoundaryTick, initialTick + 2)

        // No future timed tasks left -> further ticks do NOT bump.
        store.tick(now: boundary2.addingTimeInterval(30))
        XCTAssertEqual(store.overdueBoundaryTick, initialTick + 2)
        XCTAssertEqual(laterDue.timeIntervalSince(earlierDue), 4500, accuracy: 0.1)
    }

    // MARK: - P1-2 & P2-10: Midnight rollover & active daily-report protection

    func testMidnightRolloverTracksCurrentDayKeyAndProtectsActiveReportDraft() async throws {
        let dir = makeTempDir("p1-2-p2-10")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir, timezone: "Asia/Shanghai")

        // 1. Verify isViewingCurrentReportPeriod reacts to currentDayKey via Observation tracking.
        let periodInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.isViewingCurrentReportPeriod
        } onChange: {
            periodInvalidated.withLock { $0 = true }
        }
        store.currentDayKey = "2099-01-01"
        XCTAssertTrue(periodInvalidated.withLock { $0 })

        // Reset day key to today and verify rollover with an active unsaved daily report draft.
        let tz = store.userTimeZone
        let now = Date()
        let todayYMD = VitalDate.ymd(now, timeZone: tz)
        store.sessionContext.syncCurrentDayKey(now: now)
        store.activeSection = .reports
        store.reportPeriodType = .daily
        store.reportAnchorDate = now
        let originalAnchor = store.reportAnchorDate

        let activeReport = makeReport(id: "rep-today", periodStart: todayYMD, periodEnd: todayYMD, title: "今日复盘", revision: 1)
        store.selectedReport = activeReport
        store.saveReportDraft(
            reportId: activeReport.id,
            title: "写了一半的复盘",
            bodyMd: "还在输入的内容",
            baseRevision: 1,
            immediate: true
        )

        let calledCurrentReport = OSAllocatedUnfairLock(initialState: false)
        let calledListReports = OSAllocatedUnfairLock(initialState: false)
        let emptyToday = try JSONEncoder().encode(makeTodayDashboard())
        let emptyTasks = try JSONEncoder().encode(TaskCollection(items: [], nextCursor: nil))
        let emptyHabits = try JSONEncoder().encode([VitalHabit]())
        let emptyCheckins = try JSONEncoder().encode(HabitCheckinsResponse(items: []))
        let emptyCalendar = try JSONEncoder().encode(CalendarResponse(instances: []))
        let emptyCounts = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let emptyReports = try JSONEncoder().encode(ReportCollection(items: [], nextCursor: nil))
        let emptyEnergy = try JSONEncoder().encode(EnergyLogList(items: []))

        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/today":
                return (200, emptyToday)
            case "/api/v1/tasks":
                return (200, emptyTasks)
            case "/api/v1/energy-logs":
                return (200, emptyEnergy)
            case "/api/v1/habits":
                return (200, emptyHabits)
            case "/api/v1/habits/checkins":
                return (200, emptyCheckins)
            case "/api/v1/tasks/calendar":
                return (200, emptyCalendar)
            case "/api/v1/tasks/counts":
                return (200, emptyCounts)
            case "/api/v1/reports/current":
                calledCurrentReport.withLock { $0 = true }
                return (200, try JSONEncoder().encode(activeReport))
            case "/api/v1/reports":
                calledListReports.withLock { $0 = true }
                return (200, emptyReports)
            default:
                return (200, Data("{}".utf8))
            }
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: now))
        let tomorrowYMD = VitalDate.ymd(tomorrow, timeZone: tz)

        let rolled = store.checkDayRolloverIfNeeded(now: tomorrow)
        XCTAssertTrue(rolled)
        XCTAssertEqual(store.currentDayKey, tomorrowYMD)
        XCTAssertEqual(store.reportAnchorDate, originalAnchor)
        XCTAssertEqual(store.selectedReport?.id, activeReport.id)
        XCTAssertNotNil(store.reportDrafts[activeReport.id])
        XCTAssertEqual(store.toast?.isError, false)
        XCTAssertTrue(store.toast?.message.contains("新的一天已开始") == true)

        // Wait for rollover background refresh to finish so we confirm `/reports/current` was never called.
        let deadline = Date().addingTimeInterval(2.0)
        while !calledListReports.withLock({ $0 }), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await Task.sleep(nanoseconds: 25_000_000)
        XCTAssertTrue(calledListReports.withLock { $0 })
        XCTAssertFalse(calledCurrentReport.withLock { $0 })
        XCTAssertEqual(store.reportAnchorDate, originalAnchor)
        XCTAssertEqual(store.selectedReport?.id, activeReport.id)
    }

    // MARK: - P1-3: Recurring task edit pin on completion

    func testRecurringTaskCompletionPinsInPlaceWhenActivelyEditedWithDraft() async throws {
        let dir = makeTempDir("p1-3")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir, timezone: "Asia/Shanghai")
        let tz = store.userTimeZone
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let tomorrow = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: now))

        let recurring = makeTask(
            id: "rec-1",
            title: "每日站会",
            status: .todo,
            dueAt: VitalDate.formatISOUTC(now),
            isAllDay: true,
            recurrenceKind: "daily",
            updatedAt: "2027-01-01T08:00:00Z"
        )
        let rolledForward = makeTask(
            id: "rec-1",
            title: "每日站会",
            status: .todo,
            dueAt: VitalDate.formatISOUTC(tomorrow),
            isAllDay: true,
            recurrenceKind: "daily",
            updatedAt: "2027-01-01T09:00:00Z"
        )

        store.activeSection = .todos
        store.selectedListId = SmartListId.today.rawValue
        store.tasks = [recurring]
        store.selectedTaskId = recurring.id
        store.saveTaskDraft(
            TaskDraft(
                taskId: recurring.id,
                title: "每日站会（编辑中）",
                notes: "正在补充议题",
                baseUpdatedAt: recurring.updatedAt,
                savedAt: Date()
            ),
            immediate: true
        )

        let completeResp = try JSONEncoder().encode(
            CompleteTaskResponse(task: rolledForward, undo: .init(completionId: "comp-rec-1"))
        )
        let countsResp = try JSONEncoder().encode(TaskCounts(counts: [SmartListId.today.rawValue: 0]))
        let calResp = try JSONEncoder().encode(CalendarResponse(instances: []))
        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/tasks/rec-1/complete":
                return (200, completeResp)
            case "/api/v1/tasks/counts":
                return (200, countsResp)
            case "/api/v1/tasks/calendar":
                return (200, calResp)
            default:
                return (200, Data("{}".utf8))
            }
        }

        await store.toggleTaskCompletion(recurring)

        XCTAssertEqual(store.taskStore.pinnedInPlaceTaskId, recurring.id)
        XCTAssertTrue(store.tasks.contains(where: { $0.id == recurring.id }))
        XCTAssertEqual(store.tasks.first(where: { $0.id == recurring.id })?.dueAt, rolledForward.dueAt)
        XCTAssertEqual(store.selectedTaskId, recurring.id)
        XCTAssertNotNil(store.taskDrafts[recurring.id])

        // Once the user navigates away, the pin releases and the rolled-forward task is evicted from smart:today.
        store.selectTask(nil)
        XCTAssertNil(store.taskStore.pinnedInPlaceTaskId)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == recurring.id }))
    }

    // MARK: - P1-5b: ScheduleBlockPlacement overnight unique IDs

    func testOvernightScheduleBlockPlacementsHaveDistinctIDs() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let dayD = try XCTUnwrap(VitalDate.parseISO("2027-01-01T00:00:00+08:00"))
        let dayDPlus1 = try XCTUnwrap(VitalDate.parseISO("2027-01-02T00:00:00+08:00"))

        let overnight = CalendarInstance(
            taskId: "overnight-1",
            listId: "list-1",
            title: "跨午夜发布窗口",
            occurrenceAt: "2027-01-01T23:00:00+08:00",
            endsAt: "2027-01-02T02:00:00+08:00",
            habitId: nil,
            calendarKey: nil,
            isAllDay: false,
            status: .todo,
            priority: 1,
            pinned: false
        )

        let columns = ScheduleLayout.layout([overnight], days: [dayD, dayDPlus1], calendar: cal)
        XCTAssertEqual(columns.count, 2)
        XCTAssertEqual(columns[0].placements.count, 1)
        XCTAssertEqual(columns[1].placements.count, 1)

        let placementDayD = columns[0].placements[0]
        let placementDayDPlus1 = columns[1].placements[0]
        XCTAssertEqual(placementDayD.instance.id, placementDayDPlus1.instance.id)
        XCTAssertNotEqual(placementDayD.id, placementDayDPlus1.id)
        XCTAssertEqual(placementDayD.topMinutes, 23 * 60, accuracy: 0.01)
        XCTAssertEqual(placementDayD.endMinutes, 24 * 60, accuracy: 0.01)
        XCTAssertEqual(placementDayDPlus1.topMinutes, 0, accuracy: 0.01)
        XCTAssertEqual(placementDayDPlus1.endMinutes, 2 * 60, accuracy: 0.01)
    }

    // MARK: - P1-7: Remote Inbox WS incremental sync updates unread count

    func testRemoteInboxIncrementalSyncUpdatesTodayPulseAndWidgetUnreadCount() async throws {
        let dir = makeTempDir("p1-7")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir)
        let session = try XCTUnwrap(store.session)

        // Path A: exact local adjustment when inboxFilter == .all.
        store.todayDashboard = makeTodayDashboard(inboxPending: 3)
        store.syncWidgetAndBadge()
        XCTAssertEqual(store.todayStore.todayPulse?.inboxPending, 3)
        XCTAssertEqual(store.widget.inboxPendingCount, 3)

        store.inboxFilter = .all
        store.inboxTagFilter = nil
        store.accountStore.saveSyncCursor("cursor-1", origin: session.origin, userId: session.user.id)

        let stamp = "2027-01-01T10:00:00Z"
        let remoteUnread1 = makeInboxItem(id: "inb-remote-1", title: "远端收集 1", status: "unread", createdAt: stamp, updatedAt: stamp)
        let syncBatch1 = SyncChanges(
            serverTime: stamp,
            head: SyncHead(tasksMaxUpdatedAt: nil, inboxMaxUpdatedAt: stamp, reportsMaxUpdatedAt: nil, revision: 10),
            tasks: [],
            inbox: [remoteUnread1],
            reports: [],
            truncated: false,
            nextSince: "cursor-2"
        )
        let batch1Data = try JSONEncoder().encode(syncBatch1)
        FeatureRegressionMockAPIProtocol.setHandler { req in
            if req.url?.path == "/api/v1/sync/changes" {
                return (200, batch1Data)
            }
            return (200, Data("{}".utf8))
        }

        await store.pullIncrementalSync(isSelfEcho: false)
        XCTAssertEqual(store.todayStore.todayPulse?.inboxPending, 4)
        XCTAssertEqual(store.widget.inboxPendingCount, 4)

        // Path B: filtered view (inboxFilter == .unread) falls back to refreshing Today so pulse + widget stay accurate.
        store.inboxFilter = .unread
        let stamp2 = "2027-01-01T10:05:00Z"
        let remoteUnread2 = makeInboxItem(id: "inb-remote-2", title: "远端收集 2", status: "unread", createdAt: stamp2, updatedAt: stamp2)
        let syncBatch2 = SyncChanges(
            serverTime: stamp2,
            head: SyncHead(tasksMaxUpdatedAt: nil, inboxMaxUpdatedAt: stamp2, reportsMaxUpdatedAt: nil, revision: 11),
            tasks: [],
            inbox: [remoteUnread2],
            reports: [],
            truncated: false,
            nextSince: "cursor-3"
        )
        let batch2Data = try JSONEncoder().encode(syncBatch2)
        let updatedTodayData = try JSONEncoder().encode(makeTodayDashboard(inboxPending: 5))
        let emptyTasksData = try JSONEncoder().encode(TaskCollection(items: [], nextCursor: nil))
        let emptyEnergyData = try JSONEncoder().encode(EnergyLogList(items: []))
        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/sync/changes":
                return (200, batch2Data)
            case "/api/v1/today":
                return (200, updatedTodayData)
            case "/api/v1/tasks":
                return (200, emptyTasksData)
            case "/api/v1/energy-logs":
                return (200, emptyEnergyData)
            default:
                return (200, Data("{}".utf8))
            }
        }

        await store.pullIncrementalSync(isSelfEcho: false)
        XCTAssertEqual(store.todayStore.todayPulse?.inboxPending, 5)
        XCTAssertEqual(store.widget.inboxPendingCount, 5)
    }

    // MARK: - P2-1: smart:done reopen eviction

    func testUncompletingTaskInSmartDoneListEvictsItCleanly() async throws {
        let dir = makeTempDir("p2-1")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir)
        let doneTask = makeTask(
            id: "done-1",
            title: "已完成任务",
            status: .done,
            completedAt: "2027-01-01T08:00:00Z",
            completionId: "comp-1",
            updatedAt: "2027-01-01T08:00:00Z"
        )
        let reopenedTask = makeTask(
            id: "done-1",
            title: "已完成任务",
            status: .todo,
            completedAt: nil,
            completionId: nil,
            updatedAt: "2027-01-01T09:00:00Z"
        )

        store.selectedListId = SmartListId.done.rawValue
        store.tasks = [doneTask]
        store.selectedTaskId = doneTask.id

        let reopenedData = try JSONEncoder().encode(reopenedTask)
        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calData = try JSONEncoder().encode(CalendarResponse(instances: []))
        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/tasks/done-1/uncomplete":
                return (200, reopenedData)
            case "/api/v1/tasks/counts":
                return (200, countsData)
            case "/api/v1/tasks/calendar":
                return (200, calData)
            default:
                return (200, Data("{}".utf8))
            }
        }

        await store.toggleTaskCompletion(doneTask)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == doneTask.id }))
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertNil(store.selectedTaskId)
    }

    // MARK: - P2-3: Calendar disambiguated key

    func testDisambiguatedCalendarKeyIsDeterministicBoundedAndDistinct() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let day = try XCTUnwrap(VitalDate.parseISO("2027-01-01T09:00:00+08:00"))

        let longExtId = String(repeating: "x", count: 240)
        let baseKey = try XCTUnwrap(
            VitalProtocol.makeCalendarKey(
                externalIdentifier: longExtId,
                eventIdentifier: nil,
                isRecurring: true,
                occurrenceDate: day,
                calendar: cal
            )
        )
        XCTAssertLessThanOrEqual(baseKey.count, 200)

        let keyA1 = VitalProtocol.disambiguatedCalendarKey(baseKey, disambiguator: "090000")
        let keyA2 = VitalProtocol.disambiguatedCalendarKey(baseKey, disambiguator: "090000")
        let keyB = VitalProtocol.disambiguatedCalendarKey(baseKey, disambiguator: "143000")

        XCTAssertEqual(keyA1, keyA2)
        XCTAssertNotEqual(keyA1, keyB)
        XCTAssertLessThanOrEqual(keyA1.count, 200)
        XCTAssertLessThanOrEqual(keyB.count, 200)
        XCTAssertTrue(keyA1.hasSuffix(":090000"))
        XCTAssertTrue(keyB.hasSuffix(":143000"))
    }

    // MARK: - P2-4: StickyAlertController & checkTaskPresence

    func testStickyAlertDismissVisibleAllKeepsSnoozesWhileClearAllCancelsSnoozes() async throws {
        let visibleItem = StickyAlertItem(id: "alert-visible", title: "当前提醒", body: "现在", url: "/today")
        let snoozedItem = StickyAlertItem(id: "alert-snoozed", title: "稍后提醒", body: "10 分钟后", url: "/today")

        // 1. dismissVisibleAll() clears visible items without cancelling pending snoozed items.
        let snoozeFiredAfterDismissVisible = OSAllocatedUnfairLock(initialState: false)
        let controllerA = StickyAlertController(
            onOpenURL: { _ in },
            shouldStillPresent: { item in
                if item.id == snoozedItem.id {
                    snoozeFiredAfterDismissVisible.withLock { $0 = true }
                }
                return false // Avoid presenting an AppKit NSPanel in tests while proving snooze task ran.
            }
        )
        controllerA.state.push(visibleItem)
        controllerA.state.push(snoozedItem)
        controllerA.snooze(snoozedItem, minutes: 0)
        XCTAssertEqual(controllerA.state.items.map(\.id), [visibleItem.id])

        controllerA.dismissVisibleAll()
        XCTAssertTrue(controllerA.state.items.isEmpty)

        let deadline = Date().addingTimeInterval(1.0)
        while !snoozeFiredAfterDismissVisible.withLock({ $0 }), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(snoozeFiredAfterDismissVisible.withLock { $0 })

        // 2. clearAll() clears visible items AND cancels pending snoozes.
        let snoozeFiredAfterClearAll = OSAllocatedUnfairLock(initialState: false)
        let controllerB = StickyAlertController(
            onOpenURL: { _ in },
            shouldStillPresent: { _ in
                snoozeFiredAfterClearAll.withLock { $0 = true }
                return false
            }
        )
        controllerB.state.push(visibleItem)
        controllerB.state.push(snoozedItem)
        controllerB.snooze(snoozedItem, minutes: 0)
        controllerB.clearAll()
        XCTAssertTrue(controllerB.state.items.isEmpty)

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(snoozeFiredAfterClearAll.withLock { $0 })
    }

    func testCheckTaskPresenceFindsCompletedTodayTaskLocally() async {
        let dir = makeTempDir("p2-4-presence")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir)
        let completedToday = makeTask(
            id: "done-today-1",
            title: "今日已完成",
            status: .done,
            completedAt: "2027-01-01T10:00:00Z"
        )
        let openToday = makeTask(id: "open-today-1", title: "今日待办", status: .todo)
        store.todayCompletedTasks = [completedToday]
        store.todayStore.todayTasks = [openToday]

        let networkHitCount = OSAllocatedUnfairLock(initialState: 0)
        FeatureRegressionMockAPIProtocol.setHandler { _ in
            networkHitCount.withLock { $0 += 1 }
            throw URLError(.notConnectedToInternet)
        }

        let completedPresence = await store.checkTaskPresence(id: completedToday.id)
        XCTAssertEqual(completedPresence, .closedOrDeleted)

        let openPresence = await store.checkTaskPresence(id: openToday.id)
        XCTAssertEqual(openPresence, .open)
        XCTAssertEqual(networkHitCount.withLock { $0 }, 0)

        let unknownPresence = await store.checkTaskPresence(id: "missing-network-task")
        XCTAssertEqual(unknownPresence, .unavailable)
        XCTAssertEqual(networkHitCount.withLock { $0 }, 1)
    }

    // MARK: - P2-5: RootSheet switching

    func testPresentRootSheetSwitchesCleanly() async throws {
        let dir = makeTempDir("p2-5")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore(tempDir: dir)

        store.presentRootSheet(.commandPalette)
        XCTAssertEqual(store.activeRootSheet, .commandPalette)

        // Switching sheets clears immediately and transitions on the next turn so SwiftUI dismisses cleanly first.
        store.presentRootSheet(.quickCreateTask)
        XCTAssertNil(store.activeRootSheet)

        let deadline = Date().addingTimeInterval(1.0)
        while store.activeRootSheet != .quickCreateTask, Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(store.activeRootSheet, .quickCreateTask)

        // Cancelling mid-switch keeps activeRootSheet nil.
        store.presentRootSheet(.quickCreateInbox)
        store.presentRootSheet(nil)
        try await Task.sleep(nanoseconds: 25_000_000)
        XCTAssertNil(store.activeRootSheet)
    }

    // MARK: - P2-7: deleteTask cascaded subtasks & now.recommendations

    func testDeleteTaskCascadesToTodaySubtasksAndStripsRecommendations() async throws {
        let dir = makeTempDir("p2-7")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir)

        let parent = makeTask(id: "parent-1", title: "父任务", status: .todo)
        let childOpen = makeTask(id: "child-open", parentId: parent.id, title: "进行中子任务", status: .todo)
        let childDone = makeTask(
            id: "child-done",
            parentId: parent.id,
            title: "已完成子任务",
            status: .done,
            completedAt: "2027-01-01T09:00:00Z"
        )
        let unrelated = makeTask(id: "other-1", title: "其他任务", status: .todo)

        store.todayDashboard = makeTodayDashboard(
            tasks: [parent, childOpen, unrelated],
            recommendations: [
                NowRecommendation(taskId: parent.id, title: parent.title, estimateMinutes: 30, outcomeId: nil, dueAt: nil, dueSoon: false),
                NowRecommendation(taskId: childOpen.id, title: childOpen.title, estimateMinutes: 15, outcomeId: nil, dueAt: nil, dueSoon: false),
                NowRecommendation(taskId: unrelated.id, title: unrelated.title, estimateMinutes: 20, outcomeId: nil, dueAt: nil, dueSoon: false),
            ]
        )
        store.todayCompletedTasks = [childDone]
        store.tasks = [parent, unrelated]

        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calData = try JSONEncoder().encode(CalendarResponse(instances: []))
        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/tasks/parent-1":
                return (204, Data())
            case "/api/v1/tasks/counts":
                return (200, countsData)
            case "/api/v1/tasks/calendar":
                return (200, calData)
            default:
                return (200, Data("{}".utf8))
            }
        }

        await store.deleteTask(parent)

        XCTAssertEqual(store.todayStore.todayTasks.map(\.id), [unrelated.id])
        XCTAssertTrue(store.todayStore.todayCompletedTasks.isEmpty)
        XCTAssertEqual(store.todayStore.todayNow?.recommendations.map(\.taskId), [unrelated.id])
        XCTAssertEqual(store.tasks.map(\.id), [unrelated.id])
    }

    // MARK: - P2-8: TodosTaskGroups subtask filter

    func testTodosTaskGroupsFilterMatchingSubtaskKeepsParentVisible() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(VitalDate.parseISO("2027-01-01T10:00:00+08:00"))

        let parentA = makeTask(id: "p-a", title: "季度规划", notes: "高层目标")
        let childA = makeTask(id: "c-a", parentId: parentA.id, title: "补齐数据库索引", notes: "PostgreSQL 优化")
        let parentB = makeTask(id: "p-b", title: "设计评审", notes: "视觉稿")
        let childB = makeTask(id: "c-b", parentId: parentB.id, title: "整理配色", notes: "")

        let byChildTitle = TodosTaskGroups.compute(
            tasks: [parentA, childA, parentB, childB],
            filterText: "数据库索引",
            sortByPriority: false,
            timeZone: tz,
            now: now
        )
        XCTAssertEqual(byChildTitle.regular.map(\.id), [parentA.id])
        XCTAssertFalse(byChildTitle.isEmpty)

        let byChildNotes = TodosTaskGroups.compute(
            tasks: [parentA, childA, parentB, childB],
            filterText: "postgresql",
            sortByPriority: false,
            timeZone: tz,
            now: now
        )
        XCTAssertEqual(byChildNotes.regular.map(\.id), [parentA.id])

        let noMatch = TodosTaskGroups.compute(
            tasks: [parentA, childA, parentB, childB],
            filterText: "完全不匹配关键词",
            sortByPriority: false,
            timeZone: tz,
            now: now
        )
        XCTAssertTrue(noMatch.isEmpty)
    }

    // MARK: - P2-9: captureInbox filter & unread dedupe

    func testCaptureInboxDeduplicatesUnreadCountAndRespectsArchivedFilter() async throws {
        let dir = makeTempDir("p2-9")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir)
        store.todayDashboard = makeTodayDashboard(inboxPending: 2)
        store.syncWidgetAndBadge()

        // 1. Capturing a deduped already-unread URL must NOT double-increment inboxPending.
        let existingUnread = makeInboxItem(
            id: "inb-dup",
            title: "已存在文章",
            status: "unread",
            originalUrl: "https://example.com/dup"
        )
        store.inboxFilter = .unread
        store.inboxItems = [existingUnread]

        let dupData = try JSONEncoder().encode(existingUnread)
        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/inbox/extract-jobs":
                return (404, Data("{}".utf8))
            case "/api/v1/inbox":
                return (200, dupData)
            default:
                return (200, Data("{}".utf8))
            }
        }

        let dupOk = await store.captureInbox(title: "已存在文章", url: "https://example.com/dup", markdown: nil)
        XCTAssertTrue(dupOk)
        XCTAssertEqual(store.todayStore.todayPulse?.inboxPending, 2)
        XCTAssertEqual(store.widget.inboxPendingCount, 2)
        XCTAssertEqual(store.inboxItems.filter { $0.id == "inb-dup" }.count, 1)

        // 2. Capturing while inboxFilter == .archived must NOT pollute archived inboxItems,
        //    while still incrementing unread count for a genuinely new unread item.
        let archivedItem = makeInboxItem(id: "inb-arch", title: "历史归档", status: "archived")
        let brandNewUnread = makeInboxItem(id: "inb-new", title: "全新笔记", status: "unread")
        store.inboxFilter = .archived
        store.inboxItems = [archivedItem]

        let newData = try JSONEncoder().encode(brandNewUnread)
        FeatureRegressionMockAPIProtocol.setHandler { req in
            if req.url?.path == "/api/v1/inbox" {
                return (200, newData)
            }
            return (200, Data("{}".utf8))
        }

        let newOk = await store.captureInbox(title: "全新笔记", url: nil, markdown: "正文")
        XCTAssertTrue(newOk)
        XCTAssertEqual(store.inboxItems.map(\.id), [archivedItem.id])
        XCTAssertEqual(store.todayStore.todayPulse?.inboxPending, 3)
        XCTAssertEqual(store.widget.inboxPendingCount, 3)
    }

    // MARK: - P2-11: isActivelyEditedTask section scoping

    func testIsActivelyEditedTaskScopesToActiveSection() {
        let dir = makeTempDir("p2-11")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore(tempDir: dir)

        let todoTask = makeTask(id: "t-todo", title: "Todo Task")
        let todayTask = makeTask(id: "t-today", title: "Today Task")
        let scheduleTask = makeTask(id: "t-sched", title: "Schedule Task")

        store.selectedTaskId = todoTask.id
        store.activeSection = .todos
        XCTAssertTrue(store.isActivelyEditedTask(todoTask.id))
        XCTAssertEqual(store.activeEditedTaskId, todoTask.id)

        // Leaving .todos clears active-edit status for selectedTaskId.
        store.activeSection = .today
        XCTAssertFalse(store.isActivelyEditedTask(todoTask.id))
        XCTAssertNil(store.activeEditedTaskId)

        // Opening inspector in .today activates todayInspectorTaskId only while activeSection == .today.
        store.openTaskInspector(task: todayTask, in: .today)
        XCTAssertTrue(store.isActivelyEditedTask(todayTask.id))
        XCTAssertFalse(store.isActivelyEditedTask(todoTask.id))
        XCTAssertEqual(store.activeEditedTaskId, todayTask.id)

        // Switching to .schedule while inspectorSection is still .today disables it.
        store.activeSection = .schedule
        XCTAssertFalse(store.isActivelyEditedTask(todayTask.id))
        XCTAssertNil(store.activeEditedTaskId)

        // Opening inspector in .schedule matches activeSection == .schedule.
        store.openTaskInspector(task: scheduleTask, in: .schedule)
        XCTAssertTrue(store.isActivelyEditedTask(scheduleTask.id))
        XCTAssertFalse(store.isActivelyEditedTask(todayTask.id))

        // Switching back to .todos restores selectedTaskId and disables .schedule inspector.
        store.activeSection = .todos
        XCTAssertTrue(store.isActivelyEditedTask(todoTask.id))
        XCTAssertFalse(store.isActivelyEditedTask(scheduleTask.id))
    }

    // MARK: - P2-13: openTaskDeepLink deleted task rejection

    func testOpenTaskDeepLinkRejectsDeletedTaskAndShowsErrorToast() async throws {
        let dir = makeTempDir("p2-13")
        defer {
            FeatureRegressionMockAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStore(tempDir: dir)
        let deletedTask = makeTask(
            id: "t-deleted",
            listId: "list-work",
            title: "已删除任务",
            deletedAt: "2027-01-01T07:00:00Z"
        )
        let deletedData = try JSONEncoder().encode(deletedTask)
        let emptyListData = try JSONEncoder().encode(TaskCollection(items: [], nextCursor: nil))

        FeatureRegressionMockAPIProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/tasks/t-deleted":
                return (200, deletedData)
            case "/api/v1/tasks":
                return (200, emptyListData)
            default:
                return (404, Data("{}".utf8))
            }
        }

        // Case 1: listId == nil (early GET check).
        await store.openTaskDeepLink(listId: nil, taskId: deletedTask.id)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == deletedTask.id }))
        XCTAssertEqual(store.toast?.isError, true)
        XCTAssertTrue(store.toast?.message.contains("不存在或已被删除") == true)

        // Case 2: explicit custom listId (fallback GET check after list load).
        store.toast = nil
        await store.openTaskDeepLink(listId: "list-work", taskId: deletedTask.id)
        XCTAssertFalse(store.tasks.contains(where: { $0.id == deletedTask.id }))
        XCTAssertEqual(store.toast?.isError, true)
        XCTAssertTrue(store.toast?.message.contains("不存在或已被删除") == true)
    }

    // MARK: - Wave 4B: Fine-Grained Observation Isolation

    func testWave4BFineGrainedObservationIsolationAcrossTodayAndDomainStores() {
        let dir = makeTempDir("wave4b")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStore(tempDir: dir)

        // 1. Mutating todayPulse or todayOutcomes must NOT invalidate an observer reading todayTasks.
        let todayTasksInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.todayStore.todayTasks
        } onChange: {
            todayTasksInvalidated.withLock { $0 = true }
        }

        store.todayStore.todayPulse = TodayPulse(inboxPending: 7, reportStreak: 4, todayReportId: "r1", upcomingDay: nil)
        store.todayStore.todayOutcomes = [
            VitalOutcome(
                id: "out-1", name: "线程 1", status: "open", createdBy: "user",
                ruleSignal: nil, ruleNextStep: nil, agentHeadline: nil, agentSuggestion: nil,
                agentState: nil, agentUpdatedAt: nil, lastActivityAt: nil, sortOrder: 0,
                openTaskCount: 1, completedLast7d: 0, materialCount: 0, milestoneDone: 0, milestoneTotal: 0
            )
        ]
        XCTAssertFalse(todayTasksInvalidated.withLock { $0 })

        // Directly mutating todayTasks MUST invalidate the observer.
        store.todayStore.todayTasks = [makeTask(id: "t-today-1", title: "Alpha")]
        XCTAssertTrue(todayTasksInvalidated.withLock { $0 })

        // 2. Mutating habitsStore.habits must NOT invalidate taskStore.tasks or inboxStore.inboxItems observers.
        let tasksInvalidated = OSAllocatedUnfairLock(initialState: false)
        let inboxInvalidated = OSAllocatedUnfairLock(initialState: false)
        let habitsInvalidated = OSAllocatedUnfairLock(initialState: false)

        withObservationTracking {
            _ = store.taskStore.tasks
        } onChange: {
            tasksInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.inboxStore.inboxItems
        } onChange: {
            inboxInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.habitsStore.habits
        } onChange: {
            habitsInvalidated.withLock { $0 = true }
        }

        store.habitsStore.habits = [
            VitalHabit(
                id: "h-1", name: "喝水", kind: "count", targetCount: 8,
                windowStart: "08:00", windowEnd: "22:00", active: true,
                createdBy: "user", sortOrder: 0, outcomeId: nil,
                todayDone: 2, todayTotal: 8
            )
        ]

        XCTAssertTrue(habitsInvalidated.withLock { $0 })
        XCTAssertFalse(tasksInvalidated.withLock { $0 })
        XCTAssertFalse(inboxInvalidated.withLock { $0 })
    }
}
