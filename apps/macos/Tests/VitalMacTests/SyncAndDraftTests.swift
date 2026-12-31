import Foundation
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
        let op = OfflineOperation(kind: .createTask, payload: ["title": "离线任务", "listId": "l1"])
        store.saveOfflineQueue([op], origin: "https://vital.aimo.plus", userId: "u1")
        store.saveSelectedCalendarIds(["cal-work", "cal-home"], origin: "https://vital.aimo.plus", userId: "u1")

        let loadedQueue = store.loadOfflineQueue(origin: "https://vital.aimo.plus", userId: "u1")
        XCTAssertEqual(loadedQueue.count, 1)
        XCTAssertEqual(loadedQueue.first?.payload["title"], "离线任务")

        let loadedCals = store.loadSelectedCalendarIds(origin: "https://vital.aimo.plus", userId: "u1")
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
}
