import Foundation
import Observation
import os
import XCTest
@testable import VitalMac

@MainActor
final class ObservationAndCacheTests: XCTestCase {
    private func makeTask(
        id: String,
        title: String,
        status: TaskStatus = .todo,
        dueAt: String? = nil,
        isAllDay: Bool = false,
        completedAt: String? = nil,
        priority: Int = 3
    ) -> VitalTask {
        VitalTask(
            id: id,
            listId: "list-1",
            parentId: nil,
            title: title,
            notes: "",
            status: status,
            priority: priority,
            pinned: false,
            estimateMinutes: nil,
            dueAt: dueAt,
            startAt: nil,
            isAllDay: isAllDay,
            timezone: "Asia/Shanghai",
            completedAt: completedAt,
            sortOrder: 0,
            tagIds: [],
            deletedAt: nil,
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: "2027-01-01T00:00:00Z"
        )
    }

    func testUnrelatedStoreMutationsDoNotInvalidatePageObservations() {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = VitalStore(baseStorageDirectory: temp, persistPreferences: false)

        let todayInvalidated = OSAllocatedUnfairLock(initialState: false)
        let todosInvalidated = OSAllocatedUnfairLock(initialState: false)
        let scheduleInvalidated = OSAllocatedUnfairLock(initialState: false)
        let inboxInvalidated = OSAllocatedUnfairLock(initialState: false)
        let toastInvalidated = OSAllocatedUnfairLock(initialState: false)

        withObservationTracking {
            _ = store.todayDashboard
            _ = store.todayCompletedTasks
        } onChange: {
            todayInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.tasks
        } onChange: {
            todosInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.calendarInstances
        } onChange: {
            scheduleInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.selectedInboxMarkdown
        } onChange: {
            inboxInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.toast
        } onChange: {
            toastInvalidated.withLock { $0 = true }
        }

        // Unrelated mutations that previously triggered whole-app objectWillChange broadcasts.
        store.toast = ToastBanner(message: "已保存", isError: false, actionLabel: nil, onAction: nil)
        store.wsState = .connected
        store.loadingToday = true
        store.loadingTasks = true
        store.loadingHabits = true
        store.loadingCalendar = true
        store.calendarSyncStatus = "刚刚同步"
        store.calendarAuthState = .authorized
        store.visibleTodayTaskIds = ["a", "b"]
        store.visibleOrderedTaskIds = ["a", "b"]

        XCTAssertTrue(toastInvalidated.withLock { $0 })
        XCTAssertFalse(todayInvalidated.withLock { $0 })
        XCTAssertFalse(todosInvalidated.withLock { $0 })
        XCTAssertFalse(scheduleInvalidated.withLock { $0 })
        XCTAssertFalse(inboxInvalidated.withLock { $0 })

        // Widget per-property isolation.
        let widgetCountInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.widget.todayRemainingCount
        } onChange: {
            widgetCountInvalidated.withLock { $0 = true }
        }
        store.widget.quickInputText = "draft"
        XCTAssertFalse(widgetCountInvalidated.withLock { $0 })
    }

    func testRevisionCountersTrackMutationsAndIgnorePulseOnlyUpdates() {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = VitalStore(baseStorageDirectory: temp, persistPreferences: false)

        let t1 = makeTask(id: "t1", title: "Alpha")
        let pulseA = TodayPulse(inboxPending: 1, reportStreak: 3, todayReportId: nil, upcomingDay: nil)
        let pulseB = TodayPulse(inboxPending: 2, reportStreak: 3, todayReportId: nil, upcomingDay: nil)
        let nowBlock = TodayNow(continuousMinutes: 0, quiet: true, recommendations: [], reason: "")

        let rev0 = store.todayTasksRevision
        store.todayDashboard = TodayDashboard(
            outcomes: [], tasks: [t1], nextCursor: nil, taskTotal: 1, doneTodayCount: 0,
            pulse: pulseA, now: nowBlock, generatedAt: "2027-01-01T00:00:00Z"
        )
        let rev1 = store.todayTasksRevision
        XCTAssertNotEqual(rev0, rev1)

        // Updating only pulse does not bump todayTasksRevision.
        store.todayDashboard = TodayDashboard(
            outcomes: [], tasks: [t1], nextCursor: nil, taskTotal: 1, doneTodayCount: 0,
            pulse: pulseB, now: nowBlock, generatedAt: "2027-01-01T00:00:00Z"
        )
        XCTAssertEqual(store.todayTasksRevision, rev1)

        // In-place array mutations bump tasksRevision and calendarInstancesRevision.
        let tasksRev0 = store.tasksRevision
        store.tasks.append(t1)
        let tasksRev1 = store.tasksRevision
        XCTAssertNotEqual(tasksRev0, tasksRev1)
        // Reassigning an equal array does NOT bump tasksRevision.
        store.tasks = [t1]
        XCTAssertEqual(store.tasksRevision, tasksRev1)
        store.tasks[0] = makeTask(id: "t1", title: "Beta")
        XCTAssertNotEqual(store.tasksRevision, tasksRev1)

        let calRev0 = store.calendarInstancesRevision
        let inst = CalendarInstance(
            taskId: "t1", listId: "list-1", title: "Standup",
            occurrenceAt: "2027-01-01T09:00:00Z", endsAt: "2027-01-01T09:30:00Z",
            habitId: nil, calendarKey: nil, isAllDay: false, status: .todo, priority: 3, pinned: false
        )
        store.calendarInstances.append(inst)
        let calRev1 = store.calendarInstancesRevision
        XCTAssertNotEqual(calRev0, calRev1)
        store.calendarInstances = [inst]
        XCTAssertEqual(store.calendarInstancesRevision, calRev1)

        let todayCalRev0 = store.todayCalendarInstancesRevision
        store.todayCalendarInstances = [inst]
        let todayCalRev1 = store.todayCalendarInstancesRevision
        XCTAssertNotEqual(todayCalRev0, todayCalRev1)
        store.todayCalendarInstances = [inst]
        XCTAssertEqual(store.todayCalendarInstancesRevision, todayCalRev1)

        // Widget inboxPendingCount syncs independently via syncWidgetAndBadge.
        store.syncWidgetAndBadge()
        XCTAssertEqual(store.widget.inboxPendingCount, 2)
    }

    func testUserTimeZoneIgnoresTokenRefreshAndTracksTimezoneChange() {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = VitalStore(baseStorageDirectory: temp, persistPreferences: false)
        let sessionA = StoredSession(
            origin: "https://example.invalid",
            accessToken: "tok-1",
            refreshToken: "ref-1",
            user: UserProfile(id: "u1", email: "u@example.invalid", displayName: "U", timezone: "Asia/Shanghai")
        )
        store.session = sessionA
        XCTAssertEqual(store.userTimeZone.identifier, "Asia/Shanghai")

        // Silent JWT refresh keeping the same timezone must not invalidate userTimeZone observers.
        let tzChangedOnTokenRefresh = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.userTimeZone
        } onChange: {
            tzChangedOnTokenRefresh.withLock { $0 = true }
        }
        var refreshed = sessionA
        refreshed.accessToken = "tok-2"
        store.session = refreshed
        XCTAssertFalse(tzChangedOnTokenRefresh.withLock { $0 })

        // Changing timezone notifies userTimeZone observers.
        let tzChangedOnUpdate = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.userTimeZone
        } onChange: {
            tzChangedOnUpdate.withLock { $0 = true }
        }
        var nySession = refreshed
        nySession.user = UserProfile(id: "u1", email: "u@example.invalid", displayName: "U", timezone: "America/New_York")
        store.session = nySession
        XCTAssertTrue(tzChangedOnUpdate.withLock { $0 })
        XCTAssertEqual(store.userTimeZone.identifier, "America/New_York")
    }

    func testHydratedEntityChipRetainsObservationAfterInitialHydration() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: temp)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockVitalStoreAPIProtocol.self]
        let store = VitalStore(
            transport: URLSession(configuration: cfg),
            baseStorageDirectory: temp,
            persistPreferences: false
        )
        let session = StoredSession(
            origin: "https://example.invalid",
            accessToken: "mock",
            refreshToken: "mock-r",
            user: UserProfile(id: "u1", email: "u@example.invalid", displayName: "U", timezone: "Asia/Shanghai")
        )
        store.activateSession(session, persistToKeychain: false)

        let linkedId = "11111111-1111-1111-1111-111111111111"
        let remoteTask = makeTask(id: linkedId, title: "Remote Task", status: .todo)
        let encoded = try JSONEncoder().encode(remoteTask)
        MockVitalStoreAPIProtocol.setHandler { req in
            if req.url?.path.hasSuffix("/tasks/\(linkedId)") == true {
                return (200, encoded)
            }
            return (404, Data("{}".utf8))
        }

        // Render 1 (pre-hydration): misses cache and subscribes.
        let hydratedFired = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            XCTAssertNil(store.resolvedEntityChip(kind: "task", id: linkedId))
        } onChange: {
            hydratedFired.withLock { $0 = true }
        }
        store.hydrateEntityTitles(for: [(kind: "task", id: linkedId)])
        let deadline = Date().addingTimeInterval(2)
        while !hydratedFired.withLock({ $0 }), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(hydratedFired.withLock { $0 })
        XCTAssertEqual(store.resolvedEntityChip(kind: "task", id: linkedId)?.title, "Remote Task")
        XCTAssertEqual(store.resolvedEntityChip(kind: "task", id: linkedId)?.isDone, false)

        // Render 2 (post-hydration): hits resolvedTaskEmbeds and MUST stay subscribed to status-only updates!
        let statusChangedFired = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            let chip = store.resolvedEntityChip(kind: "task", id: linkedId)
            XCTAssertEqual(chip?.title, "Remote Task")
            XCTAssertEqual(chip?.isDone, false)
        } onChange: {
            statusChangedFired.withLock { $0 = true }
        }

        // Simulate completing the remote task (same title, status changed .todo -> .done) via incremental sync / local update.
        let doneRemote = makeTask(id: linkedId, title: "Remote Task", status: .done)
        let doneResp = try JSONEncoder().encode(doneRemote)
        MockVitalStoreAPIProtocol.setHandler { req in
            if req.httpMethod == "PATCH" {
                return (200, doneResp)
            }
            return (200, Data("{\"counts\":{},\"instances\":[]}".utf8))
        }
        _ = await store.updateTask(remoteTask, fields: ["status": "done"])
        XCTAssertTrue(statusChangedFired.withLock { $0 })
        XCTAssertEqual(store.resolvedEntityChip(kind: "task", id: linkedId)?.isDone, true)
    }

    func testTodayAndTodosCachesMemoizeAndPrecomputeDueLabels() throws {
        let tz = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(VitalDate.parseISO("2027-01-01T12:00:10+08:00"))
        let beforeBoundary = try XCTUnwrap(VitalDate.parseISO("2027-01-01T12:00:25+08:00"))
        let rightAfterBoundary = try XCTUnwrap(VitalDate.parseISO("2027-01-01T12:00:31+08:00"))
        let fiveMinutesLater = try XCTUnwrap(VitalDate.parseISO("2027-01-01T12:05:00+08:00"))

        let overdueTask = makeTask(id: "overdue", title: "Late", dueAt: "2027-01-01T10:00:00+08:00")
        let soonTask = makeTask(id: "soon", title: "Soon", dueAt: "2027-01-01T12:00:30+08:00")
        let doneTask = makeTask(
            id: "done", title: "Finished", status: .done,
            dueAt: "2027-01-01T09:00:00+08:00", completedAt: "2027-01-01T09:30:00+08:00"
        )

        let todayCache = TodayTaskBuckets.Cache()
        let first = todayCache.buckets(
            dashboardTasks: [overdueTask, soonTask],
            tasksRevision: 1,
            completedTasks: [doneTask],
            completedRevision: 1,
            timeZone: tz,
            dayKey: "2027-01-01",
            now: now
        )
        XCTAssertEqual(todayCache.recomputeCount, 1)
        XCTAssertEqual(first.overdue.map(\.id), ["overdue"])
        XCTAssertEqual(first.regular.map(\.id), ["soon"])
        XCTAssertEqual(first.done.map(\.id), ["done"])
        XCTAssertEqual(first.overdue.first?.dueLabel?.overdue, true)
        XCTAssertEqual(first.regular.first?.dueLabel?.overdue, false)

        // Before `soonTask`'s exact due timestamp (12:00:30), cache hits with zero recomputation.
        _ = todayCache.buckets(
            dashboardTasks: [overdueTask, soonTask],
            tasksRevision: 1,
            completedTasks: [doneTask],
            completedRevision: 1,
            timeZone: tz,
            dayKey: "2027-01-01",
            now: beforeBoundary
        )
        XCTAssertEqual(todayCache.recomputeCount, 1)

        // Crossing 12:00:30 within the same minute immediately recomputes and promotes `soon` to overdue.
        let rolled = todayCache.buckets(
            dashboardTasks: [overdueTask, soonTask],
            tasksRevision: 1,
            completedTasks: [doneTask],
            completedRevision: 1,
            timeZone: tz,
            dayKey: "2027-01-01",
            now: rightAfterBoundary
        )
        XCTAssertEqual(todayCache.recomputeCount, 2)
        XCTAssertEqual(rolled.overdue.map(\.id), ["overdue", "soon"])

        // Once no future timed task remains, advancing 5 minutes still hits cache with zero recomputation.
        _ = todayCache.buckets(
            dashboardTasks: [overdueTask, soonTask],
            tasksRevision: 1,
            completedTasks: [doneTask],
            completedRevision: 1,
            timeZone: tz,
            dayKey: "2027-01-01",
            now: fiveMinutesLater
        )
        XCTAssertEqual(todayCache.recomputeCount, 2)

        // TodosTaskGroups.Cache hits O(1) before boundary and promotes immediately after boundary.
        let todosCache = TodosTaskGroups.Cache()
        let g1 = todosCache.groups(
            tasks: [overdueTask, soonTask, doneTask],
            tasksRevision: 5,
            filterText: "",
            sortByPriority: false,
            timeZone: tz,
            dayKey: "2027-01-01",
            now: now
        )
        let g2 = todosCache.groups(
            tasks: [overdueTask, soonTask, doneTask],
            tasksRevision: 5,
            filterText: "",
            sortByPriority: false,
            timeZone: tz,
            dayKey: "2027-01-01",
            now: beforeBoundary
        )
        XCTAssertEqual(todosCache.recomputeCount, 1)
        XCTAssertEqual(g1, g2)
        XCTAssertEqual(g1.overdue.first?.dueLabel?.text, "今天 10:00")

        let g3 = todosCache.groups(
            tasks: [overdueTask, soonTask, doneTask],
            tasksRevision: 5,
            filterText: "",
            sortByPriority: false,
            timeZone: tz,
            dayKey: "2027-01-01",
            now: rightAfterBoundary
        )
        XCTAssertEqual(todosCache.recomputeCount, 2)
        XCTAssertEqual(g3.overdue.map(\.id), ["overdue", "soon"])
    }

    func testScheduleLayoutCacheUsesRevisionFastPathAndInvalidatesOnChange() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let day = try XCTUnwrap(VitalDate.parseISO("2027-01-01T00:00:00+08:00"))
        let e1 = CalendarInstance(
            taskId: "e1", listId: "list", title: "Review",
            occurrenceAt: "2027-01-01T09:00:00+08:00", endsAt: "2027-01-01T10:00:00+08:00",
            habitId: nil, calendarKey: nil, isAllDay: false, status: .todo, priority: 3, pinned: false
        )
        let e2 = CalendarInstance(
            taskId: "e1", listId: "list", title: "Review Updated",
            occurrenceAt: "2027-01-01T09:00:00+08:00", endsAt: "2027-01-01T10:00:00+08:00",
            habitId: nil, calendarKey: nil, isAllDay: false, status: .todo, priority: 3, pinned: false
        )

        let cache = ScheduleLayout.Cache()
        let first = cache.layout([e1], revision: 10, days: [day], calendar: cal)
        let second = cache.layout([e1], revision: 10, days: [day], calendar: cal)
        XCTAssertEqual(cache.recomputeCount, 1)
        XCTAssertEqual(first[0].placements, second[0].placements)

        let updated = cache.layout([e2], revision: 11, days: [day], calendar: cal)
        XCTAssertEqual(cache.recomputeCount, 2)
        XCTAssertEqual(updated[0].placements.first?.instance.title, "Review Updated")
    }

    func testMarkdownCacheReusesParsedBlocksWithoutCollisionOnInteriorDiff() {
        MarkdownDocumentView.clearCache()
        let prefix = String(repeating: "a", count: 200)
        let middle = String(repeating: "b", count: 200)
        let suffix = String(repeating: "c", count: 200)
        let docA = "# Title\n\n\(prefix)\n\nInterior A\n\n\(middle)\n\n\(suffix)"
        let docB = "# Title\n\n\(prefix)\n\nInterior B\n\n\(middle)\n\n\(suffix)"

        let before = MarkdownDocumentView.parseCountForTesting
        let countA1 = MarkdownDocumentView.cachedBlockCountForTesting(for: docA)
        let countA2 = MarkdownDocumentView.cachedBlockCountForTesting(for: docA)
        XCTAssertEqual(countA1, countA2)
        XCTAssertEqual(MarkdownDocumentView.parseCountForTesting, before + 1)

        // Equal length, identical head/middle/tail, differing interior must NOT falsely hit docA's cache entry.
        let countB = MarkdownDocumentView.cachedBlockCountForTesting(for: docB)
        XCTAssertEqual(countB, countA1)
        XCTAssertEqual(MarkdownDocumentView.parseCountForTesting, before + 2)

        // NFC vs NFD strings use consistent UTF-8 byte equality & hashing without contract mismatch.
        let nfc = "caf\u{00E9}"
        let nfd = "cafe\u{0301}"
        _ = MarkdownDocumentView.cachedBlockCountForTesting(for: nfc)
        _ = MarkdownDocumentView.cachedBlockCountForTesting(for: nfc)
        _ = MarkdownDocumentView.cachedBlockCountForTesting(for: nfd)
        _ = MarkdownDocumentView.cachedBlockCountForTesting(for: nfd)
        XCTAssertEqual(MarkdownDocumentView.parseCountForTesting, before + 4)

        // clearCache() invalidates cached entries.
        MarkdownDocumentView.clearCache()
        _ = MarkdownDocumentView.cachedBlockCountForTesting(for: docA)
        XCTAssertEqual(MarkdownDocumentView.parseCountForTesting, before + 5)
    }
}
