import Foundation
import os
import XCTest
@testable import VitalMac

extension SyncAndDraftTests {
    func testPatchSnapshotsPreserveExplicitNullAndStableAttachmentOrder() throws {
        var fields: [String: Any] = ["title": "snapshot", "markdown": "", "extractedText": NSNull()]
        let patch = try JSONPatch(fields)
        fields["title"] = "later edit"
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: patch.data) as? [String: Any])
        XCTAssertEqual(json["title"] as? String, "snapshot")
        XCTAssertTrue(json["extractedText"] is NSNull)
        let first = InboxAsset(id: "row", attachmentId: "A", mime: "image/png", url: nil, originalSrc: "a", sortOrder: 3)
        let payload = InboxAssetPatch(existing: [first], adding: [("A", "again"), ("B", "b")])
        XCTAssertEqual(payload.assets.map(\.attachmentId), ["A", "B"])
        XCTAssertEqual(payload.assets.map(\.originalSrc), ["a", "b"])
        XCTAssertEqual(payload.assets.map(\.sortOrder), [0, 1])
    }


    func testMixedDraftFileSurvivesReadOnlyFlushAndIsBackedUpBeforeEditing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let origin = "https://example.invalid"
        let writer = AccountStore(baseDirectory: folder)
        let draft = InboxDraft(itemId: "ok", title: "title", body: "original", baseTitle: "", baseBody: "", updatedAt: Date())
        writer.saveInboxDraft(draft, origin: origin, userId: "A")
        XCTAssertTrue(writer.flushAllSync())
        let dir = writer.accountDirectory(origin: origin, userId: "A")
        let file = dir.appendingPathComponent("inbox-drafts.json")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        rows["future"] = ["itemId": "future", "newField": "unrecognized version"]
        let original = try JSONSerialization.data(withJSONObject: rows)
        try original.write(to: file)

        let reopened = AccountStore(baseDirectory: folder)
        var restored = try XCTUnwrap(reopened.loadInboxDrafts(origin: origin, userId: "A")["ok"])
        XCTAssertEqual(restored.body, "original")
        XCTAssertTrue(reopened.flushAllSync())
        XCTAssertEqual(try Data(contentsOf: file), original)
        restored.body = "changed"
        reopened.saveInboxDraft(restored, origin: origin, userId: "A")
        XCTAssertTrue(reopened.flushAllSync())
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("inbox-drafts.json.recovery-") })
        XCTAssertEqual(try Data(contentsOf: backup), original)
        let reader = AccountStore(baseDirectory: folder)
        XCTAssertEqual(reader.loadInboxDrafts(origin: origin, userId: "A")["ok"]?.body, "changed")
    }

    func testFailedDraftWriteRemainsDirtyForRetryAndQueueNeverClaimsSuccess() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let origin = "https://example.invalid"
        let writer = AccountStore(baseDirectory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let blocked = folder.appendingPathComponent("accounts")
        try Data().write(to: blocked)
        let draft = ReportDraft(reportId: "id", title: "T", bodyMd: "new", baseRevision: 1, savedAt: Date())
        writer.saveReportDraft(draft, origin: origin, userId: "A")
        let operation = OfflineOperation(kind: .createInbox, payload: ["title": "keep"])
        XCTAssertFalse(writer.saveOfflineQueue([operation], origin: origin, userId: "A"))
        XCTAssertTrue(writer.loadOfflineQueue(origin: origin, userId: "A").isEmpty)
        XCTAssertFalse(writer.flushAllSync())
        XCTAssertEqual(writer.loadReportDrafts(origin: origin, userId: "A")["id"]?.bodyMd, "new")
        try FileManager.default.removeItem(at: blocked)
        XCTAssertTrue(writer.flushAllSync())
        let reader = AccountStore(baseDirectory: folder)
        XCTAssertEqual(reader.loadReportDrafts(origin: origin, userId: "A")["id"]?.bodyMd, "new")
    }

    func testSwitchWhileCountsArePendingDoesNotMergeOldInboxIntoNewSession() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let gate = DispatchSemaphore(value: 0)
        defer {
            gate.signal()
            MockVitalStoreAPIProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }
        let store = makeStubbedStore(tempDir: dir)
        let first = try XCTUnwrap(store.session)
        let stamp = "2026-12-29T01:00:00.000Z"
        store.accountStore.saveSyncCursor(stamp, origin: first.origin, userId: first.user.id)
        store.activeSection = .inbox
        func item(_ id: String) -> InboxItem {
            InboxItem(id: id, title: id, status: "unread", source: "manual", capturedAt: stamp, tagIds: [],
                      createdAt: stamp, updatedAt: stamp)
        }
        let delta = SyncChanges(
            serverTime: stamp, head: SyncHead(tasksMaxUpdatedAt: nil, inboxMaxUpdatedAt: nil, reportsMaxUpdatedAt: nil, revision: 1),
            tasks: [makeTestTask(id: "old-task", title: "A", updatedAt: stamp)], inbox: [item("A-only")],
            reports: [], truncated: false, nextSince: "advanced"
        )
        let started = OSAllocatedUnfairLock(initialState: false)
        MockVitalStoreAPIProtocol.setHandler { request in
            switch request.url?.lastPathComponent {
            case "changes": return (200, try JSONEncoder().encode(delta))
            case "counts":
                started.withLock { $0 = true }
                _ = gate.wait(timeout: .now() + 5)
            default: break
            }
            return (404, Data("{}".utf8))
        }
        let poll = Task { await store.pullIncrementalSync() }
        var suspended = false
        for _ in 0..<500 {
            if started.withLock({ $0 }) { suspended = true; break }
            try await Task.sleep(nanoseconds: 4_000_000)
        }
        XCTAssertTrue(suspended)
        store.widget.quickInputText = "private"
        store.activateSession(StoredSession(
            origin: first.origin, accessToken: "mock", refreshToken: "",
            user: UserProfile(id: "B", email: "b@example.invalid", displayName: "B", timezone: "Asia/Shanghai")
        ), persistToKeychain: false)
        XCTAssertTrue(store.inboxItems.isEmpty)
        XCTAssertTrue(store.widget.quickInputText.isEmpty)
        store.inboxItems = [item("B-only")]
        gate.signal()
        await poll.value
        XCTAssertEqual(store.inboxItems.map(\.id), ["B-only"])
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertNil(store.accountStore.loadSyncCursor(origin: first.origin, userId: "B"))
        XCTAssertEqual(store.accountStore.loadSyncCursor(origin: first.origin, userId: first.user.id), "advanced")
    }

    func testOfflineTickDeliversOnceAndAdvancesLocalDay() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = makeStubbedStore(tempDir: dir)
        store.systemNotificationsEnabled = false
        var t = makeTestTask(id: "t", title: "due", dueAt: VitalDate.formatISOUTC(Date(timeIntervalSinceNow: -15)),
                             isAllDay: false, updatedAt: "2026-12-29T01:00:00.000Z")
        t.reminderMode = "due"
        store.tasks = [t]
        var fired = 0
        store.onShowStickyAlert = { _ in fired += 1 }
        store.online = false
        store.tick()
        XCTAssertEqual(fired, 1)
        store.online = true
        store.wsState = .connected
        store.tick()
        XCTAssertEqual(fired, 1)
        store.online = false
        let tomorrow = Date(timeIntervalSinceNow: 86400)
        XCTAssertFalse(store.checkDayRolloverIfNeeded(now: tomorrow))
        XCTAssertEqual(store.currentDayKey, VitalDate.ymd(tomorrow, timeZone: store.userTimeZone))
        store.accountStore.flushAllSync()
    }
}
