import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Observation
import os
import UniformTypeIdentifiers
import XCTest
@testable import VitalMac

private final class PostRefactorMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    private static let state = OSAllocatedUnfairLock<Handler?>(initialState: nil)

    static func setHandler(_ handler: Handler?) {
        state.withLock { $0 = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.state.withLock { $0 }
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try handler(request)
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
final class PostRefactorRegressionTests: XCTestCase {
    // MARK: - Helpers

    private func makeTempDir(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-post-refactor-\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    private func makeIsolatedSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [PostRefactorMockURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    private func makeSession(
        origin: String = "https://example.invalid",
        userId: String = "user-r1",
        timezone: String = "Asia/Shanghai"
    ) -> StoredSession {
        StoredSession(
            origin: origin,
            accessToken: "mock-token-r1",
            refreshToken: "mock-refresh-r1",
            user: UserProfile(
                id: userId,
                email: "\(userId)@example.invalid",
                displayName: "Tester",
                timezone: timezone
            )
        )
    }

    private func makeStore(
        tempDir: URL,
        timezone: String = "Asia/Shanghai",
        activate: Bool = true
    ) -> VitalStore {
        let store = VitalStore(
            transport: makeIsolatedSession(),
            baseStorageDirectory: tempDir,
            persistPreferences: false
        )
        if activate {
            store.activateSession(makeSession(timezone: timezone), persistToKeychain: false)
        }
        return store
    }

    private func makeTask(
        id: String,
        listId: String = "list-1",
        title: String = "Task",
        status: TaskStatus = .todo,
        dueAt: String? = nil,
        isAllDay: Bool = false,
        completedAt: String? = nil,
        completionId: String? = nil,
        updatedAt: String = "2027-01-01T00:00:00Z"
    ) -> VitalTask {
        VitalTask(
            id: id,
            listId: listId,
            parentId: nil,
            outcomeId: nil,
            title: title,
            notes: "",
            status: status,
            priority: 3,
            pinned: false,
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
            reminderMode: nil,
            reminderOffsetMinutes: nil,
            reminderAt: nil,
            isAllDay: isAllDay,
            timezone: "Asia/Shanghai",
            recurrence: nil,
            recurrenceKind: nil,
            recurrenceDtstart: nil,
            completedAt: completedAt,
            completionId: completionId,
            sortOrder: 0,
            tagIds: [],
            deletedAt: nil,
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: updatedAt
        )
    }

    private func makePNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            throw XCTSkip("Unable to create CGContext")
        }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = ctx.makeImage() else {
            throw XCTSkip("Unable to render CGImage")
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw XCTSkip("Unable to create PNG CGImageDestination")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return mutableData as Data
    }

    /// Creates a real 1-byte/pixel grayscale PNG with arbitrary dimensions so ImageIO parses valid
    /// header properties without needing multi-hundred-megabyte RGBA buffers.
    private func makeGrayscalePNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            throw XCTSkip("Unable to create grayscale CGContext")
        }
        guard let cgImage = ctx.makeImage() else {
            throw XCTSkip("Unable to render grayscale CGImage")
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            "public.png" as CFString,
            1,
            nil
        ) else {
            throw XCTSkip("Unable to create PNG CGImageDestination")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return mutableData as Data
    }

    // MARK: - A1: Cold-Launch Notification Center Buffering

    func testNotificationEngineBuffersColdLaunchTapAndFiltersAccountScope() {
        let engine = NotificationEngine()
        var openedURLs: [String] = []
        engine.onOpenURL = { openedURLs.append($0) }

        // 1. Tap arriving during cold-launch restore is buffered instead of dropped.
        engine.launchRestorePending = true
        engine.handleReceivedNotificationTap(
            url: "/todos/lists/list-1?task=cold-1",
            scope: "https://vital.aimo.plus|user-a"
        )
        XCTAssertTrue(openedURLs.isEmpty)

        // Matching account scope flushes buffered URL once and clears launchRestorePending.
        engine.activeAccountScope = "https://vital.aimo.plus|user-a"
        let flushed = engine.flushPendingNotificationTap()
        XCTAssertEqual(flushed, "/todos/lists/list-1?task=cold-1")
        XCTAssertFalse(engine.launchRestorePending)
        XCTAssertNil(engine.flushPendingNotificationTap())

        // 2. Mismatched account scope drops buffered tap cleanly.
        engine.reset()
        engine.launchRestorePending = true
        engine.handleReceivedNotificationTap(
            url: "/todos/lists/list-1?task=foreign",
            scope: "https://vital.aimo.plus|user-a"
        )
        engine.activeAccountScope = "https://vital.aimo.plus|user-b"
        XCTAssertNil(engine.flushPendingNotificationTap())
        XCTAssertFalse(engine.launchRestorePending)

        // 3. Unscoped buffered tap flushes regardless of restored account scope.
        engine.reset()
        engine.launchRestorePending = true
        engine.handleReceivedNotificationTap(url: "/inbox/item-42", scope: nil)
        engine.activeAccountScope = "https://vital.aimo.plus|user-b"
        XCTAssertEqual(engine.flushPendingNotificationTap(), "/inbox/item-42")

        // 4. reset() clears both launchRestorePending and any buffered tap.
        engine.reset()
        engine.launchRestorePending = true
        engine.handleReceivedNotificationTap(url: "/reports/rep-1", scope: "https://vital.aimo.plus|user-b")
        engine.reset()
        engine.activeAccountScope = "https://vital.aimo.plus|user-b"
        XCTAssertFalse(engine.launchRestorePending)
        XCTAssertNil(engine.flushPendingNotificationTap())
    }

    // MARK: - C1: Cold-Launch System Service ("发送到 Vital")

    func testMenuBarControllerBuffersColdLaunchServiceCaptureAndReplaysAfterAuth() throws {
        let dir = makeTempDir("c1")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = makeStore(tempDir: dir, activate: false)
        var openedSections: [AppSection] = []
        var launchFinished = false
        var bufferedPayload: ServiceCapturePayload?

        let controller = MenuBarController(
            store: store,
            onOpenMainWindow: { openedSections.append($0) },
            onOpenSettings: {},
            onNewTask: {},
            onNewInbox: {}
        )
        controller.isLaunchFinished = { launchFinished }
        controller.onColdLaunchServiceCapture = { bufferedPayload = $0 }

        // 1. Text capture arriving during cold launch must buffer without opening unauthenticated UI.
        let textBoard = NSPasteboard.withUniqueName()
        defer { textBoard.releaseGlobally() }
        textBoard.clearContents()
        textBoard.setString("Cold launch clipped text", forType: .string)

        controller.sendSelectionToVital(textBoard, userData: nil, error: nil)
        XCTAssertTrue(openedSections.isEmpty)
        XCTAssertNil(store.activeRootSheet)
        let capturedTextPayload = try XCTUnwrap(bufferedPayload)
        XCTAssertEqual(capturedTextPayload.text, "Cold launch clipped text")
        XCTAssertTrue(capturedTextPayload.fileURLs.isEmpty)
        XCTAssertNil(capturedTextPayload.pngData)

        // Restore session and finish launch -> replay opens .inbox and populates quick-create sheet.
        store.activateSession(makeSession(), persistToKeychain: false)
        launchFinished = true
        controller.executeServiceCapture(capturedTextPayload)

        XCTAssertEqual(openedSections, [.inbox])
        XCTAssertEqual(store.quickCreateInitialText, "Cold launch clipped text")
        XCTAssertEqual(store.activeRootSheet, .quickCreateInbox)

        // 2. PNG capture arriving while !isLaunchFinished() preserves bytes and replays cleanly.
        let pngBytes = try makePNGData(width: 4, height: 4)
        let pngBoard = NSPasteboard.withUniqueName()
        defer { pngBoard.releaseGlobally() }
        pngBoard.clearContents()
        pngBoard.setData(pngBytes, forType: .png)

        launchFinished = false
        bufferedPayload = nil
        store.presentRootSheet(nil)
        controller.sendSelectionToVital(pngBoard, userData: nil, error: nil)
        XCTAssertEqual(openedSections, [.inbox])
        let capturedPNGPayload = try XCTUnwrap(bufferedPayload)
        XCTAssertEqual(capturedPNGPayload.pngData, pngBytes)

        launchFinished = true
        controller.executeServiceCapture(capturedPNGPayload)
        XCTAssertEqual(openedSections, [.inbox, .inbox])
        XCTAssertEqual(store.activeRootSheet, .quickCreateInbox)
        XCTAssertEqual(store.quickCreatePendingMedia.count, 1)
        XCTAssertEqual(store.quickCreatePendingMedia.first?.mime, "image/png")
    }

    // MARK: - A2: OIDCAuthenticator.verifierTTL

    func testOIDCAuthenticatorVerifierTTLAcceptsBeyond95SecondsUpTo695Seconds() async throws {
        let session = makeIsolatedSession()
        defer { PostRefactorMockURLProtocol.setHandler(nil) }

        XCTAssertEqual(OIDCAuthenticator.verifierTTL, 695)

        let exchangeHits = OSAllocatedUnfairLock(initialState: 0)
        let authResponse = AuthResponse(
            user: makeSession().user,
            tokens: AuthTokens(accessToken: "oidc-access-tok", refreshToken: "oidc-refresh-tok", expiresIn: 3600)
        )
        let responseData = try JSONEncoder().encode(authResponse)
        PostRefactorMockURLProtocol.setHandler { req in
            if req.url?.path == "/api/v1/auth/oidc/mobile-exchange" {
                exchangeHits.withLock { $0 += 1 }
                return (200, responseData)
            }
            return (404, Data("{}".utf8))
        }

        let auth = OIDCAuthenticator()

        // 300s old (well past old 95s limit, within 695s) must succeed.
        auth.seedPendingAttemptForTesting(
            verifier: "verifier-300s",
            origin: "https://example.invalid",
            startedAt: Date().addingTimeInterval(-300)
        )
        let res300 = try await auth.redeemManualCode("12345678", transport: session)
        XCTAssertEqual(res300.tokens.accessToken, "oidc-access-tok")
        XCTAssertEqual(exchangeHits.withLock { $0 }, 1)
        XCTAssertNil(auth.lastVerifier)

        // 690s old (<= 695s) must also succeed.
        auth.seedPendingAttemptForTesting(
            verifier: "verifier-690s",
            origin: "https://example.invalid",
            startedAt: Date().addingTimeInterval(-690)
        )
        let res690 = try await auth.redeemManualCode("87654321", transport: session)
        XCTAssertEqual(res690.tokens.accessToken, "oidc-access-tok")
        XCTAssertEqual(exchangeHits.withLock { $0 }, 2)

        // 700s old (> 695s) must expire locally with 401 without touching network.
        auth.seedPendingAttemptForTesting(
            verifier: "verifier-700s",
            origin: "https://example.invalid",
            startedAt: Date().addingTimeInterval(-700)
        )
        do {
            _ = try await auth.redeemManualCode("11223344", transport: session)
            XCTFail("Expected verifier older than 695s to expire")
        } catch let VitalError.server(status, _, _) {
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(exchangeHits.withLock { $0 }, 2)
        XCTAssertNil(auth.lastVerifier)
        XCTAssertNil(auth.lastOrigin)
    }

    // MARK: - A3: BoundedImageDownloader Tall Screenshots & Decompression Bomb Bounds

    func testBoundedImageDownloaderDownsamplesTallScrollingImageAndRejectsExtremeDimensions() throws {
        XCTAssertEqual(BoundedImageDownloader.maxDecodedDimension, 8192)
        XCTAssertEqual(BoundedImageDownloader.maxDecodedPixels, 33_554_432)
        XCTAssertEqual(BoundedImageDownloader.maxThumbnailDimension, 32_768)
        XCTAssertEqual(BoundedImageDownloader.maxThumbnailPixels, 67_108_864)

        // 100 x 9000 exceeds old 8192 maxDecodedDimension but is valid for thumbnail downsampling.
        let tallPNG = try makePNGData(width: 100, height: 9000)
        let decoded = try XCTUnwrap(BoundedImageDownloader.decodeCGImage(data: tallPNG, maxPixelSize: 1600))
        XCTAssertGreaterThan(decoded.height, 0)
        XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 1600)

        // Extreme dimension (> 32_768) must be rejected before decoding.
        let extremeDimPNG = try makeGrayscalePNGData(width: 2, height: 33_000)
        let extremeSrc = try XCTUnwrap(CGImageSourceCreateWithData(extremeDimPNG as CFData, nil))
        let extremeProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(extremeSrc, 0, nil) as? [CFString: Any])
        XCTAssertEqual((extremeProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, 33_000)
        XCTAssertNil(BoundedImageDownloader.decodeCGImage(data: extremeDimPNG, maxPixelSize: 1600))

        // Total pixel bomb (> 64MP = 67_108_864, even when both sides <= 32_768) must also be rejected.
        let pixelBombPNG = try makeGrayscalePNGData(width: 8_200, height: 8_200)
        let bombSrc = try XCTUnwrap(CGImageSourceCreateWithData(pixelBombPNG as CFData, nil))
        let bombProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(bombSrc, 0, nil) as? [CFString: Any])
        XCTAssertEqual((bombProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 8_200)
        XCTAssertEqual((bombProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, 8_200)
        XCTAssertNil(BoundedImageDownloader.decodeCGImage(data: pixelBombPNG, maxPixelSize: 1600))
    }

    // MARK: - A4: SessionContext.sessionGeneration Reactivity

    func testSessionGenerationTriggersObservationTrackingThroughVitalStore() {
        let dir = makeTempDir("a4")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = makeStore(tempDir: dir, activate: false)

        let directIncrementObserved = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.sessionGeneration
        } onChange: {
            directIncrementObserved.withLock { $0 = true }
        }
        store.sessionContext.sessionGeneration += 1
        XCTAssertTrue(directIncrementObserved.withLock { $0 })

        let activateObserved = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.sessionGeneration
        } onChange: {
            activateObserved.withLock { $0 = true }
        }
        store.activateSession(makeSession(), persistToKeychain: false)
        XCTAssertTrue(activateObserved.withLock { $0 })
    }

    // MARK: - A5: TaskStore.undoLastAction() Identity & Re-Entrancy

    func testTaskStoreUndoRemovesOnlyCompletedEntryByIDAndPreventsConcurrentDoubleUndo() async throws {
        let dir = makeTempDir("a5")
        let gate = DispatchSemaphore(value: 0)
        defer {
            gate.signal()
            PostRefactorMockURLProtocol.setHandler(nil)
            try? FileManager.default.removeItem(at: dir)
        }

        let store = makeStore(tempDir: dir)
        let restoredA = makeTask(id: "task-a", title: "Task A", status: .todo, updatedAt: "2027-01-01T01:00:00Z")
        let restoredB = makeTask(id: "task-b", title: "Task B", status: .todo, updatedAt: "2027-01-01T01:00:00Z")
        let restoredAData = try JSONEncoder().encode(restoredA)
        let restoredBData = try JSONEncoder().encode(restoredB)
        let countsData = try JSONEncoder().encode(TaskCounts(counts: [:]))
        let calData = try JSONEncoder().encode(CalendarResponse(instances: []))

        let startedA = OSAllocatedUnfairLock(initialState: false)
        let uncompleteCalls = OSAllocatedUnfairLock<[String]>(initialState: [])

        PostRefactorMockURLProtocol.setHandler { req in
            switch req.url?.path {
            case "/api/v1/tasks/task-a/uncomplete":
                uncompleteCalls.withLock { $0.append("task-a") }
                startedA.withLock { $0 = true }
                _ = gate.wait(timeout: .now() + 5)
                return (200, restoredAData)
            case "/api/v1/tasks/task-b/uncomplete":
                uncompleteCalls.withLock { $0.append("task-b") }
                return (200, restoredBData)
            case "/api/v1/tasks/counts":
                return (200, countsData)
            case "/api/v1/tasks/calendar":
                return (200, calData)
            default:
                return (200, Data("{}".utf8))
            }
        }

        store.taskStore.lastUndo = .completeTask(
            taskId: "task-a",
            completionId: "comp-a",
            title: "Task A",
            completedUpdatedAt: "2027-01-01T00:00:00Z"
        )
        XCTAssertEqual(store.taskStore.undoStack.count, 1)

        let firstUndoTask = Task { await store.undoLastAction() }

        let deadline = Date().addingTimeInterval(2.0)
        while !startedA.withLock({ $0 }), Date() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(startedA.withLock { $0 })

        // Re-entrant concurrent undo must be ignored while the first undo is awaiting.
        let concurrentUndoResult = await store.undoLastAction()
        XCTAssertFalse(concurrentUndoResult)
        XCTAssertEqual(uncompleteCalls.withLock { $0 }, ["task-a"])

        // Interleave a new undo entry while firstUndoTask is still suspended.
        store.taskStore.lastUndo = .completeTask(
            taskId: "task-b",
            completionId: "comp-b",
            title: "Task B",
            completedUpdatedAt: "2027-01-01T00:00:00Z"
        )
        XCTAssertEqual(store.taskStore.undoStack.count, 2)

        // Release first undo: it must remove ONLY task-a by ID and preserve task-b.
        gate.signal()
        let firstUndoResult = await firstUndoTask.value
        XCTAssertTrue(firstUndoResult)
        XCTAssertEqual(store.taskStore.undoStack.count, 1)
        if case let .completeTask(remainingId, _, _, _) = store.taskStore.lastUndo {
            XCTAssertEqual(remainingId, "task-b")
        } else {
            XCTFail("Expected task-b to remain at the top of undoStack")
        }

        // Subsequent undo pops task-b cleanly once isUndoing resets.
        let secondUndoResult = await store.undoLastAction()
        XCTAssertTrue(secondUndoResult)
        XCTAssertTrue(store.taskStore.undoStack.isEmpty)
        XCTAssertEqual(uncompleteCalls.withLock { $0 }, ["task-a", "task-b"])
    }

    // MARK: - A6: Overdue Boundary Off-By-One Alignment

    func testOverdueBoundaryDoesNotPrematurelyFireAtExactDueTimestampAndFiresStrictlyAfter() throws {
        let dir = makeTempDir("a6")
        defer { try? FileManager.default.removeItem(at: dir) }

        let tz = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let dueISO = "2027-01-01T10:15:00+08:00"
        let exactDue = try XCTUnwrap(VitalDate.parseISO(dueISO))
        let timedTask = makeTask(id: "timed-exact", title: "Exact Boundary", dueAt: dueISO, isAllDay: false)

        // earliestOverdueBoundary retains dueDate == now so it matches relativeDueLabel (`date < now`).
        XCTAssertEqual(
            TodayTaskBuckets.earliestOverdueBoundary(in: [timedTask], now: exactDue, timeZone: tz),
            exactDue
        )
        XCTAssertNil(
            TodayTaskBuckets.earliestOverdueBoundary(
                in: [timedTask],
                now: exactDue.addingTimeInterval(0.001),
                timeZone: tz
            )
        )
        XCTAssertEqual(
            VitalDate.relativeDueLabel(dueAt: dueISO, isAllDay: false, now: exactDue, timeZone: tz)?.overdue,
            false
        )
        XCTAssertEqual(
            VitalDate.relativeDueLabel(
                dueAt: dueISO,
                isAllDay: false,
                now: exactDue.addingTimeInterval(1),
                timeZone: tz
            )?.overdue,
            true
        )

        let store = makeStore(tempDir: dir, timezone: "Asia/Shanghai")
        store.online = false
        store.tasks = [timedTask]
        store.syncCoordinator.recomputeTrackedOverdueBoundary(now: exactDue.addingTimeInterval(-10))

        let tick0 = store.overdueBoundaryTick
        // At exact `now == dueDate`: must NOT bump and must NOT drop the tracked boundary.
        store.syncCoordinator.advanceOverdueBoundaryIfNeeded(now: exactDue)
        XCTAssertEqual(store.overdueBoundaryTick, tick0)

        // Repeating at exact `now == dueDate` still must NOT bump.
        store.syncCoordinator.advanceOverdueBoundaryIfNeeded(now: exactDue)
        XCTAssertEqual(store.overdueBoundaryTick, tick0)

        // Strictly after `now > dueDate`: MUST bump once and then clear the boundary.
        store.syncCoordinator.advanceOverdueBoundaryIfNeeded(now: exactDue.addingTimeInterval(1))
        XCTAssertEqual(store.overdueBoundaryTick, tick0 + 1)

        store.syncCoordinator.advanceOverdueBoundaryIfNeeded(now: exactDue.addingTimeInterval(10))
        XCTAssertEqual(store.overdueBoundaryTick, tick0 + 1)
    }

    // MARK: - A7: AccountStore.calendarSelection Recovery From .unavailable

    func testAccountStoreCalendarSelectionRecoversFromUnavailableAfterRepairOrRemoval() async throws {
        let dir = makeTempDir("a7")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AccountStore(baseDirectory: dir)
        let origin = "https://example.invalid"

        // Path 1: Corrupt file repaired in place recovers to .restricted and clears needsBackup.
        let accountDirA = store.accountDirectory(origin: origin, userId: "user-repair")
        try FileManager.default.createDirectory(at: accountDirA, withIntermediateDirectories: true)
        let calFileA = accountDirA.appendingPathComponent("selected-calendars.json")

        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "user-repair"), .unrestricted)
        try Data("not-valid-json".utf8).write(to: calFileA)
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "user-repair"), .unavailable)

        let repairedJSON = try JSONEncoder().encode(["cal-work", "cal-personal"])
        try repairedJSON.write(to: calFileA)
        XCTAssertEqual(
            store.calendarSelection(origin: origin, userId: "user-repair"),
            .restricted(["cal-work", "cal-personal"])
        )

        // Saving after clean repair must NOT emit a spurious recovery backup of the already-clean file.
        let saved: Bool = await withCheckedContinuation { continuation in
            store.saveSelectedCalendarIds(["cal-work"], origin: origin, userId: "user-repair") { ok in
                continuation.resume(returning: ok)
            }
        }
        XCTAssertTrue(saved)
        let filesAfterSave = try FileManager.default.contentsOfDirectory(at: accountDirA, includingPropertiesForKeys: nil)
        XCTAssertFalse(
            filesAfterSave.contains { $0.lastPathComponent.hasPrefix("selected-calendars.json.recovery-") }
        )

        // Path 2: Corrupt file deleted on disk recovers to .unrestricted.
        let accountDirB = store.accountDirectory(origin: origin, userId: "user-remove")
        try FileManager.default.createDirectory(at: accountDirB, withIntermediateDirectories: true)
        let calFileB = accountDirB.appendingPathComponent("selected-calendars.json")

        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "user-remove"), .unrestricted)
        try Data("{broken".utf8).write(to: calFileB)
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "user-remove"), .unavailable)

        try FileManager.default.removeItem(at: calFileB)
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: "user-remove"), .unrestricted)
    }

    // MARK: - Store Revision Counters (R2 Coordination)

    func testDomainStoreRevisionCountersTrackInboxReportsAndOutcomesChanges() {
        let dir = makeTempDir("revisions")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = makeStore(tempDir: dir, activate: false)

        let inboxRev0 = store.inboxStore.inboxItemsRevision
        let item = InboxItem(
            id: "inb-1",
            title: "Note",
            status: "unread",
            source: "manual",
            capturedAt: "2027-01-01T00:00:00Z",
            tagIds: [],
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: "2027-01-01T00:00:00Z"
        )
        store.inboxStore.inboxItems = [item]
        XCTAssertEqual(store.inboxStore.inboxItemsRevision, inboxRev0 + 1)
        store.inboxStore.inboxItems = [item]
        XCTAssertEqual(store.inboxStore.inboxItemsRevision, inboxRev0 + 1)

        let reportRev0 = store.reportsStore.reportListRevision
        let rep = ReportListItem(
            id: "rep-1",
            type: .daily,
            periodStart: "2027-01-01",
            periodEnd: "2027-01-02",
            title: "日复盘",
            revision: 1,
            snapshotAt: nil,
            createdAt: "2027-01-01T00:00:00Z",
            updatedAt: "2027-01-01T00:00:00Z"
        )
        store.reportsStore.reportList = [rep]
        XCTAssertEqual(store.reportsStore.reportListRevision, reportRev0 + 1)
        store.reportsStore.reportList = [rep]
        XCTAssertEqual(store.reportsStore.reportListRevision, reportRev0 + 1)

        let outcomeRev0 = store.taskStore.outcomesRevision
        let outcome = VitalOutcome(
            id: "out-1",
            name: "Ship v1",
            status: "open",
            openTaskCount: 2,
            completedLast7d: 1,
            materialCount: 0
        )
        store.taskStore.outcomes = [outcome]
        XCTAssertEqual(store.taskStore.outcomesRevision, outcomeRev0 + 1)
        store.taskStore.outcomes = [outcome]
        XCTAssertEqual(store.taskStore.outcomesRevision, outcomeRev0 + 1)
    }
}
