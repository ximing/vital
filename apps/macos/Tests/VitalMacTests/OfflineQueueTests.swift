import Foundation
import Observation
import os
import XCTest
@testable import VitalMac

extension SyncAndDraftTests {
    func testQueuePublishesOnlyToReadersAndResetsOnAccountChange() {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = makeStubbedStore(tempDir: temp)
        let unrelatedInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.tasks.count
            _ = store.todayDashboard?.taskTotal
            _ = store.selectedInboxMarkdown
        } onChange: {
            unrelatedInvalidated.withLock { $0 = true }
        }
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.offlineQueue.count
        } onChange: {
            changed.withLock { $0 = true }
        }
        XCTAssertTrue(store.offlineWrites.enqueue(OfflineOperation(kind: .createTask, payload: ["title": "A"])))
        XCTAssertTrue(changed.withLock { $0 })
        XCTAssertFalse(unrelatedInvalidated.withLock { $0 })
        store.activateSession(StoredSession(
            origin: "https://example.invalid", accessToken: "mock", refreshToken: "",
            user: UserProfile(id: "B", email: "b@example.invalid", displayName: "B", timezone: "Asia/Shanghai")
        ), persistToKeychain: false)
        XCTAssertTrue(store.offlineQueue.isEmpty)
        XCTAssertFalse(store.flushingOfflineQueue)
    }

    func testOfflineRetryReusesTaskAndManualInboxIntent() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: temp)
        }
        let store = makeStubbedStore(tempDir: temp)
        store.activeSection = .schedule
        let stamp = "2026-12-31T01:00:00Z"
        let task = makeTestTask(id: "test", title: "test", updatedAt: stamp)
        let inbox = InboxItem(
            id: "row", title: "note", extractedText: nil, status: "unread", source: "manual",
            capturedAt: stamp, tagIds: [], createdAt: stamp, updatedAt: stamp
        )
        var keys: [String: [String]] = [:]
        var bodies: [[String: Any]] = []
        MockVitalStoreAPIProtocol.setHandler { request in
            let path = request.url?.lastPathComponent ?? ""
            guard request.httpMethod == "POST" else {
                return (200, try JSONEncoder().encode(CalendarResponse(instances: [])))
            }
            keys[path, default: []].append(request.value(forHTTPHeaderField: "Idempotency-Key") ?? "")
            if path == "tasks" { bodies.append(readRequestJSONBody(request)) }
            if keys[path]?.count == 1 { throw URLError(.networkConnectionLost) }
            if path == "tasks" { return (201, try JSONEncoder().encode(task)) }
            return (201, try JSONEncoder().encode(inbox))
        }

        let result = await store.createTaskQuickWithResult(
            title: "test", listId: "list-work", dueYmd: "2027-01-02",
            notes: "保留备注", reminderMode: "offset", reminderOffsetMinutes: 15, recurrenceKind: "daily"
        )
        guard case .queuedOffline = result else { return XCTFail("task should queue") }
        let captured = await store.captureInbox(title: "note", url: nil, markdown: "body")
        XCTAssertTrue(captured)
        let restarted = makeStubbedStore(tempDir: temp)
        restarted.activeSection = .schedule
        XCTAssertEqual(restarted.offlineQueue.count, 2)
        let replay = try XCTUnwrap(restarted.offlineQueue.first)
        let typed = try TaskCreateRequest(payload: replay.payload, fallbackTimeZone: "Europe/London")
        XCTAssertEqual(typed.timezone, "Asia/Shanghai")
        XCTAssertEqual(typed.reminderOffsetMinutes, 15)
        XCTAssertEqual(typed.recurrenceKind, "daily")
        await restarted.flushOfflineQueue(force: true)
        XCTAssertTrue(restarted.offlineQueue.isEmpty)
        for path in ["tasks", "inbox"] {
            let sent = try XCTUnwrap(keys[path])
            XCTAssertEqual(sent.count, 2)
            XCTAssertEqual(sent.first, sent.last)
            XCTAssertEqual(sent.first?.count, 64)
        }
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(bodies.first as NSDictionary?, bodies.last as NSDictionary?)
        let url = OfflineOperation(kind: .createInbox, payload: ["url": "https://example.org"])
        XCTAssertNil(url.inboxIdempotencyKey)
    }

    func testRejectedWritesRemainRepairableAcrossRestartWithoutBlockingOtherWrites() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: temp)
        }
        let store = makeStubbedStore(tempDir: temp)
        store.activeSection = .schedule
        let operations = [
            OfflineOperation(kind: .createTask, payload: ["title": "bad", "listId": "missing", "notes": "内容"]),
            OfflineOperation(kind: .tickHabit, targetId: "habit", createdAt: Date(timeIntervalSinceNow: -172800)),
            OfflineOperation(kind: .createTask, payload: ["title": "good", "listId": "work"]),
        ]
        for op in operations { XCTAssertTrue(store.offlineWrites.enqueue(op)) }
        let task = makeTestTask(id: "good", title: "good", updatedAt: "2027-01-01T00:00:00Z")
        var posts = 0
        MockVitalStoreAPIProtocol.setHandler { request in
            guard request.httpMethod == "POST" else {
                return (200, try JSONEncoder().encode(CalendarResponse(instances: [])))
            }
            posts += 1
            XCTAssertEqual(request.url?.path, "/api/v1/tasks")
            if readRequestJSONBody(request)["listId"] as? String == "missing" {
                return (404, Data("{}".utf8))
            }
            return (201, try JSONEncoder().encode(task))
        }
        await store.flushOfflineQueue(force: true)
        XCTAssertTrue(store.toast?.message.contains("2 条失败") == true)
        let restarted = makeStubbedStore(tempDir: temp)
        XCTAssertEqual(restarted.offlineQueue.count, 2)
        XCTAssertTrue(restarted.offlineQueue.allSatisfy { $0.requiresReview == true })
        XCTAssertEqual(restarted.offlineQueue.first?.payload["notes"], "内容")
        XCTAssertTrue(restarted.offlineQueue.last?.lastError?.contains("跨日") == true)
        await restarted.flushOfflineQueue(force: true)
        XCTAssertEqual(posts, 2)
    }

    func testUnwritableOfflineQueueDoesNotAcknowledgeCapture() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: temp)
        }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try Data().write(to: temp.appendingPathComponent("accounts"))
        let store = makeStubbedStore(tempDir: temp)
        MockVitalStoreAPIProtocol.setHandler { _ in throw URLError(.notConnectedToInternet) }
        let result = await store.createTaskQuickWithResult(title: "test", listId: "work")
        guard case .failed = result else { return XCTFail("queue was not written") }
        let captured = await store.captureInbox(title: "note", url: nil, markdown: "body")
        XCTAssertFalse(captured)
        XCTAssertTrue(store.offlineQueue.isEmpty)
        XCTAssertTrue(store.toast?.isError == true)
    }
}
