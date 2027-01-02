import Foundation
import os
import UserNotifications
import XCTest
@testable import VitalMac

private final class SecurityUpdateMockURLProtocol: URLProtocol {
    private static let state = OSAllocatedUnfairLock<((URLRequest) throws -> (Int, Data))?>(initialState: nil)

    static func setHandler(_ handler: ((URLRequest) throws -> (Int, Data))?) {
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

private func makeEmptyKeyedCoder() -> NSCoder {
    let archiver = NSKeyedArchiver(requiringSecureCoding: false)
    archiver.finishEncoding()
    let unarchiver = try! NSKeyedUnarchiver(forReadingFrom: archiver.encodedData)
    unarchiver.requiresSecureCoding = false
    return unarchiver
}

private final class StubUNNotification: UNNotification {
    private let stubRequest: UNNotificationRequest

    init(request: UNNotificationRequest) {
        self.stubRequest = request
        super.init(coder: makeEmptyKeyedCoder())!
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var request: UNNotificationRequest { stubRequest }
}

private final class StubUNNotificationResponse: UNNotificationResponse {
    private let stubNotification: UNNotification

    init(userInfo: [AnyHashable: Any]) {
        let content = UNMutableNotificationContent()
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        self.stubNotification = StubUNNotification(request: request)
        super.init(coder: makeEmptyKeyedCoder())!
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var notification: UNNotification { stubNotification }
}

@MainActor
final class SecurityAndSanitizationTests: XCTestCase {

    // MARK: - Helpers

    private func makeIsolatedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SecurityUpdateMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func extractLinks(from attributed: AttributedString) -> [URL] {
        attributed.runs.compactMap { $0[AttributeScopes.FoundationAttributes.LinkAttribute.self] }
    }

    private func posixPermissions(at url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let num = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        return num.intValue & 0o777
    }

    // MARK: - MarkdownDocumentView Link Policy & parseInline

    func testMarkdownDocumentViewLinkPolicyAndParseInline() throws {
        let blocked = [
            "file:///etc/passwd",
            "smb://10.0.0.1/share",
            "javascript:alert(1)",
            "shortcuts://run-shortcut",
            "ssh://host",
            "//evil.example/api/v1/uploads/123e4567-e89b-12d3-a456-426614174000",
            "/api/v1/uploads/../../etc/passwd",
        ]
        for raw in blocked {
            let url = try XCTUnwrap(URL(string: raw), "Expected parseable URL for \(raw)")
            XCTAssertFalse(MarkdownDocumentView.isAllowedMarkdownLink(url), "Must block unsafe URL: \(raw)")

            let parsed = MarkdownDocumentView.parseInline("[label](\(raw))")
            XCTAssertTrue(extractLinks(from: parsed).isEmpty, "parseInline must strip link attribute for \(raw)")
            XCTAssertEqual(String(parsed.characters), "label")
        }

        let uploadUUID = "123e4567-e89b-12d3-a456-426614174000"
        let allowed = [
            "https://example.com",
            "mailto:a@b.com",
            "vital://todos?task=123",
            "/api/v1/uploads/\(uploadUUID)",
        ]
        for raw in allowed {
            let url = try XCTUnwrap(URL(string: raw), "Expected parseable URL for \(raw)")
            XCTAssertTrue(MarkdownDocumentView.isAllowedMarkdownLink(url), "Must allow safe URL: \(raw)")

            let parsed = MarkdownDocumentView.parseInline("[safe](\(raw))")
            let links = extractLinks(from: parsed)
            XCTAssertEqual(links.map(\.absoluteString), [raw], "parseInline must retain safe link \(raw)")
        }
    }

    // MARK: - VitalProtocol.parseAppRoute

    func testVitalProtocolParseAppRouteRejectsTraversalAndInjection() {
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://todos?task=..%2F..%2Fadmin"),
            .todos(listId: nil, taskId: nil)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://todos/lists/..%2Fsecret?task=abc"),
            .todos(listId: nil, taskId: "abc")
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://inbox/foo%2Fbar"),
            .inbox(itemId: nil)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://reports/bad?x=1"),
            .reports(reportId: "bad")
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://reports/bad%3Fx%3D1"),
            .reports(reportId: nil)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://reports/..%2Fsecret"),
            .reports(reportId: nil)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://today/threads/.."),
            .today
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://todos/lists/smart:../bad"),
            .todos(listId: nil, taskId: nil)
        )

        let uuid = "123e4567-e89b-12d3-a456-426614174000"
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://todos/lists/smart:today?task=\(uuid)"),
            .todos(listId: "smart:today", taskId: uuid)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://todos/lists/\(uuid)?task=\(uuid)"),
            .todos(listId: uuid, taskId: uuid)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://inbox/\(uuid)"),
            .inbox(itemId: uuid)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://reports/\(uuid)"),
            .reports(reportId: uuid)
        )
        XCTAssertEqual(
            VitalProtocol.parseAppRoute(from: "vital://today/threads/\(uuid)"),
            .outcome(id: uuid)
        )
    }

    // MARK: - VitalProtocol.normalizedOrigin

    func testVitalProtocolNormalizedOriginHardening() throws {
        XCTAssertEqual(
            try VitalProtocol.normalizedOrigin("https://alice:secret@vital.aimo.plus/today?foo=1#bar"),
            "https://vital.aimo.plus"
        )
        XCTAssertEqual(
            try VitalProtocol.normalizedOrigin("http://user:pass@localhost:3000/api"),
            "http://localhost:3000"
        )
        XCTAssertEqual(
            try VitalProtocol.normalizedOrigin("https://vital.aimo.plus"),
            "https://vital.aimo.plus"
        )
        XCTAssertEqual(
            try VitalProtocol.normalizedOrigin("http://localhost:3000"),
            "http://localhost:3000"
        )
        XCTAssertEqual(
            try VitalProtocol.normalizedOrigin("http://127.0.0.1:8080"),
            "http://127.0.0.1:8080"
        )
        XCTAssertEqual(
            try VitalProtocol.normalizedOrigin("http://[::1]:8080"),
            "http://[::1]:8080"
        )

        for rejected in [
            "http://example.com",
            "http://192.168.1.10",
            "http://192.168.1.10:3000",
            "file:///etc/passwd",
            "javascript:alert(1)",
        ] {
            XCTAssertThrowsError(try VitalProtocol.normalizedOrigin(rejected), "Must reject \(rejected)") { error in
                XCTAssertEqual(error as? VitalError, .invalidURL)
            }
        }
    }

    // MARK: - UpdateChecker Host Allowlist

    func testUpdateCheckerValidatesGitHubHTTPSAllowlist() async throws {
        let session = makeIsolatedSession()
        defer { SecurityUpdateMockURLProtocol.setHandler(nil) }

        let fallbackReleasesURL = URL(string: "https://github.com/\(VitalProtocol.githubRepo)/releases")!

        func releaseJSON(htmlURL: String, downloadURL: String) throws -> Data {
            let payload: [String: Any] = [
                "tag_name": "v99.0.0",
                "html_url": htmlURL,
                "body": "Release notes",
                "draft": false,
                "prerelease": false,
                "assets": [
                    [
                        "name": "Vital-Native-99.0.0.dmg",
                        "browser_download_url": downloadURL,
                    ]
                ],
            ]
            return try JSONSerialization.data(withJSONObject: payload)
        }

        // 1. Valid GitHub HTTPS release + release-assets download URL
        let validHTML = "https://github.com/ximing/vital/releases/tag/v99.0.0"
        let validDL = "https://release-assets.githubusercontent.com/assets/Vital-Native-99.0.0.dmg"
        SecurityUpdateMockURLProtocol.setHandler { _ in
            (200, try releaseJSON(htmlURL: validHTML, downloadURL: validDL))
        }
        let validInfo = try await UpdateChecker.checkForUpdates(transport: session)
        XCTAssertEqual(validInfo?.version, "99.0.0")
        XCTAssertEqual(validInfo?.htmlURL.absoluteString, validHTML)
        XCTAssertEqual(validInfo?.downloadURL?.absoluteString, validDL)

        // 2. Valid objects.githubusercontent.com host
        let objectsDL = "https://objects.githubusercontent.com/github-production-release-asset/Vital-Native-99.0.0.dmg"
        SecurityUpdateMockURLProtocol.setHandler { _ in
            (200, try releaseJSON(htmlURL: validHTML, downloadURL: objectsDL))
        }
        let objectsInfo = try await UpdateChecker.checkForUpdates(transport: session)
        XCTAssertEqual(objectsInfo?.downloadURL?.absoluteString, objectsDL)

        // 3. Disallowed hosts / schemes / embedded credentials must be rejected cleanly
        let unsafeCases: [(html: String, download: String)] = [
            ("https://evil.example/releases", "https://evil.example/Vital-Native-99.0.0.dmg"),
            ("https://github.com.evil.example/releases", "https://release-assets.githubusercontent.com.evil.example/a.dmg"),
            ("http://github.com/ximing/vital/releases/tag/v99.0.0", "http://github.com/ximing/vital/Vital-Native-99.0.0.dmg"),
            ("file:///etc/passwd", "file:///tmp/Vital-Native-99.0.0.dmg"),
            ("https://user:pass@github.com/ximing/vital/releases/tag/v99.0.0", "https://user:pass@objects.githubusercontent.com/a.dmg"),
        ]
        for pair in unsafeCases {
            SecurityUpdateMockURLProtocol.setHandler { _ in
                (200, try releaseJSON(htmlURL: pair.html, downloadURL: pair.download))
            }
            let info = try await UpdateChecker.checkForUpdates(transport: session)
            XCTAssertEqual(info?.htmlURL, fallbackReleasesURL, "Unsafe html_url must fall back: \(pair.html)")
            XCTAssertNil(info?.downloadURL, "Unsafe download URL must be rejected: \(pair.download)")
        }
    }

    // MARK: - BoundedImageDownloader URL Policy

    func testBoundedImageDownloaderURLPolicyAndSSRFProtection() throws {
        // Public HTTPS allowed
        XCTAssertTrue(BoundedImageDownloader.isAllowedImageURL(try XCTUnwrap(URL(string: "https://cdn.example.com/photo.png"))))

        // Cleartext external HTTP & non-HTTP schemes always blocked
        for blocked in [
            "http://cdn.example.com/photo.png",
            "file:///etc/passwd",
            "smb://10.0.0.1/share/a.png",
            "data:image/png;base64,AAAA",
            "javascript:alert(1)",
        ] {
            let url = try XCTUnwrap(URL(string: blocked))
            XCTAssertFalse(BoundedImageDownloader.isAllowedImageURL(url), "Must block \(blocked)")
            XCTAssertFalse(
                BoundedImageDownloader.isAllowedImageURL(url, allowPrivateNetwork: true, allowLoopbackHTTP: true),
                "Must still block \(blocked) even with first-party flags"
            )
        }

        // RFC1918, loopback, link-local, .local, IPv6 ULA, IPv4-mapped IPv6 blocked by default
        let privateHTTPS = [
            "https://10.0.0.5/img.png",
            "https://172.16.4.2/img.png",
            "https://192.168.1.10/img.png",
            "https://127.0.0.1/img.png",
            "https://localhost/img.png",
            "https://169.254.169.254/latest/meta-data",
            "https://nas.local/img.png",
            "https://[::1]/img.png",
            "https://[fe80::1]/img.png",
            "https://[fd00::1]/img.png",
            "https://[::ffff:192.168.1.10]/img.png",
        ]
        for raw in privateHTTPS {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(
                BoundedImageDownloader.isAllowedImageURL(url, allowPrivateNetwork: false),
                "Must block private/local URL by default: \(raw)"
            )
            XCTAssertTrue(
                BoundedImageDownloader.isAllowedImageURL(url, allowPrivateNetwork: true),
                "Must allow private HTTPS when explicitly flagged for first-party upload: \(raw)"
            )
        }

        // Loopback HTTP allowed ONLY when allowLoopbackHTTP == true and disallowHTTPDowngrade == false
        let loopbackHTTP = try XCTUnwrap(URL(string: "http://127.0.0.1:3000/uploads/a.png"))
        let localhostHTTP = try XCTUnwrap(URL(string: "http://localhost:3000/uploads/a.png"))
        let lanHTTP = try XCTUnwrap(URL(string: "http://192.168.1.10:3000/uploads/a.png"))

        XCTAssertFalse(BoundedImageDownloader.isAllowedImageURL(loopbackHTTP))
        XCTAssertFalse(BoundedImageDownloader.isAllowedImageURL(loopbackHTTP, allowPrivateNetwork: true, allowLoopbackHTTP: false))
        XCTAssertTrue(BoundedImageDownloader.isAllowedImageURL(loopbackHTTP, allowPrivateNetwork: true, allowLoopbackHTTP: true))
        XCTAssertTrue(BoundedImageDownloader.isAllowedImageURL(localhostHTTP, allowPrivateNetwork: false, allowLoopbackHTTP: true))
        XCTAssertFalse(
            BoundedImageDownloader.isAllowedImageURL(lanHTTP, allowPrivateNetwork: true, allowLoopbackHTTP: true),
            "Non-loopback cleartext HTTP must remain blocked even with allowPrivateNetwork & allowLoopbackHTTP"
        )

        // HTTPS -> HTTP downgrade prevention
        XCTAssertFalse(
            BoundedImageDownloader.isAllowedImageURL(
                loopbackHTTP,
                allowPrivateNetwork: true,
                allowLoopbackHTTP: true,
                disallowHTTPDowngrade: true
            ),
            "Must reject HTTPS->HTTP redirect downgrade even on loopback"
        )
        XCTAssertFalse(
            BoundedImageDownloader.isAllowedImageURL(
                localhostHTTP,
                allowPrivateNetwork: true,
                allowLoopbackHTTP: true,
                disallowHTTPDowngrade: true
            )
        )
        XCTAssertTrue(
            BoundedImageDownloader.isAllowedImageURL(
                try XCTUnwrap(URL(string: "https://127.0.0.1:3000/uploads/a.png")),
                allowPrivateNetwork: true,
                allowLoopbackHTTP: true,
                disallowHTTPDowngrade: true
            )
        )
    }

    // MARK: - AccountStore Permissions, Cache Clear, Calendar Hits & Async Offline Queue

    func testAccountStorePermissionsCacheClearingCalendarHitsAndAsyncQueue() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vital-sec-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let origin = "https://vital.aimo.plus"
        let userId = "user-sec-1"
        let store = AccountStore(baseDirectory: tempDir)

        let taskDraft = TaskDraft(
            taskId: "task-1",
            title: "Draft Title",
            notes: "Secret notes",
            baseUpdatedAt: "2027-01-01T00:00:00Z",
            savedAt: Date()
        )
        let inboxDraft = InboxDraft(
            itemId: "inb-1",
            title: "Inbox Title",
            body: "Inbox Body",
            baseTitle: "Inbox Title",
            baseBody: "",
            updatedAt: Date()
        )
        let list = VitalList(
            id: "list-1",
            kind: "custom",
            name: "Work",
            color: nil,
            icon: nil,
            parentId: nil,
            sortOrder: 0,
            pinned: false,
            isArchived: false,
            createdAt: nil,
            updatedAt: nil
        )
        let op = OfflineOperation(kind: .createTask, payload: ["title": "Async queued"], label: "Async queued")

        store.saveTaskDraft(taskDraft, origin: origin, userId: userId, immediate: true)
        store.saveInboxDraft(inboxDraft, origin: origin, userId: userId, immediate: true)
        store.saveCachedLists([list], origin: origin, userId: userId)
        store.saveSyncCursor("cursor-1", origin: origin, userId: userId)

        let asyncSaved = await store.saveOfflineQueueAsync([op], origin: origin, userId: userId)
        XCTAssertTrue(asyncSaved)
        XCTAssertTrue(store.flushAllSync())

        // Verify directory 0o700 and file 0o600 permissions
        let accountsDir = tempDir.appendingPathComponent("accounts", isDirectory: true)
        let accountDir = store.accountDirectory(origin: origin, userId: userId)
        XCTAssertEqual(try posixPermissions(at: tempDir), 0o700)
        XCTAssertEqual(try posixPermissions(at: accountsDir), 0o700)
        XCTAssertEqual(try posixPermissions(at: accountDir), 0o700)

        let taskDraftsFile = accountDir.appendingPathComponent("task-drafts.json")
        let offlineQueueFile = accountDir.appendingPathComponent("offline-queue.json")
        let cachedListsFile = accountDir.appendingPathComponent("cached-lists.json")
        XCTAssertEqual(try posixPermissions(at: taskDraftsFile), 0o600)
        XCTAssertEqual(try posixPermissions(at: offlineQueueFile), 0o600)
        XCTAssertEqual(try posixPermissions(at: cachedListsFile), 0o600)

        // Fresh reader verifies async offline queue persisted to disk
        let freshReader = AccountStore(baseDirectory: tempDir)
        XCTAssertEqual(freshReader.loadOfflineQueue(origin: origin, userId: userId).map(\.id), [op.id])

        // Calendar selection caching + cache hit + invalidation on clearInMemoryCaches
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: userId), .unrestricted)
        let calSaved: Bool = await withCheckedContinuation { continuation in
            store.saveSelectedCalendarIds(["cal-work", "cal-home"], origin: origin, userId: userId) { ok in
                continuation.resume(returning: ok)
            }
        }
        XCTAssertTrue(calSaved)
        let calFile = accountDir.appendingPathComponent("selected-calendars.json")
        let inboxDraftsFile = accountDir.appendingPathComponent("inbox-drafts.json")
        XCTAssertEqual(try posixPermissions(at: calFile), 0o600)
        XCTAssertEqual(try posixPermissions(at: inboxDraftsFile), 0o600)
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: userId), .restricted(["cal-work", "cal-home"]))

        // Removing on-disk files while caches are warm still serves cached values
        try FileManager.default.removeItem(at: calFile)
        try FileManager.default.removeItem(at: taskDraftsFile)
        try FileManager.default.removeItem(at: inboxDraftsFile)
        try FileManager.default.removeItem(at: cachedListsFile)
        try FileManager.default.removeItem(at: offlineQueueFile)

        XCTAssertEqual(store.calendarSelection(origin: origin, userId: userId), .restricted(["cal-work", "cal-home"]))
        XCTAssertEqual(store.loadTaskDrafts(origin: origin, userId: userId)["task-1"]?.title, "Draft Title")
        XCTAssertEqual(store.loadInboxDrafts(origin: origin, userId: userId)["inb-1"]?.title, "Inbox Title")
        XCTAssertEqual(store.loadCachedLists(origin: origin, userId: userId).map(\.id), ["list-1"])
        XCTAssertEqual(store.loadOfflineQueue(origin: origin, userId: userId).map(\.id), [op.id])

        // clearInMemoryCaches() clears RAM caches so reloads reflect disk state
        store.clearInMemoryCaches()
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: userId), .unrestricted)
        XCTAssertTrue(store.loadTaskDrafts(origin: origin, userId: userId).isEmpty)
        XCTAssertTrue(store.loadInboxDrafts(origin: origin, userId: userId).isEmpty)
        XCTAssertTrue(store.loadCachedLists(origin: origin, userId: userId).isEmpty)
        XCTAssertTrue(store.loadOfflineQueue(origin: origin, userId: userId).isEmpty)

        // Externally corrupted selection file when cached .unrestricted must not stay unrestricted
        try Data("not-json".utf8).write(to: calFile)
        XCTAssertEqual(store.calendarSelection(origin: origin, userId: userId), .unavailable)
    }

    // MARK: - NotificationEngine Account Scope & Reset

    func testNotificationEngineAccountScopeAndReset() async {
        let engine = NotificationEngine()
        var openedURLs: [String] = []
        var stickyAlerts: [StickyAlertItem] = []
        engine.onOpenURL = { openedURLs.append($0) }
        engine.onTriggerStickyAlert = { stickyAlerts.append($0) }

        engine.activeAccountScope = "https://vital.aimo.plus|user-a"

        let dummyObj = NSObject()
        let fakeCenter = Unmanaged<UNUserNotificationCenter>
            .fromOpaque(Unmanaged.passUnretained(dummyObj).toOpaque())
            .takeUnretainedValue()
        defer { withExtendedLifetime(dummyObj) {} }

        // Cross-account tap must be dropped
        let foreignTap = StubUNNotificationResponse(userInfo: [
            "url": "/todos?task=task-foreign",
            "accountScope": "https://vital.aimo.plus|user-b",
        ])
        await engine.userNotificationCenter(fakeCenter, didReceive: foreignTap)
        XCTAssertTrue(openedURLs.isEmpty, "Cross-account notification tap must be dropped")

        // Matching account scope must open URL
        let ownTap = StubUNNotificationResponse(userInfo: [
            "url": "/todos?task=task-own",
            "accountScope": "https://vital.aimo.plus|user-a",
        ])
        await engine.userNotificationCenter(fakeCenter, didReceive: ownTap)
        XCTAssertEqual(openedURLs, ["/todos?task=task-own"])

        // Deliver alert & confirm dedup suppresses repeats
        let now = Date()
        let alert = StickyAlertItem(
            id: "local:due:task-1:2027-01-01T09:00:00Z:",
            title: "任务到期",
            body: "任务已到期",
            url: "/todos/lists/list-1?task=task-1"
        )
        XCTAssertTrue(engine.deliver(alert: alert, stickyEnabled: true, systemNotificationsEnabled: false, now: now))
        XCTAssertFalse(engine.deliver(alert: alert, stickyEnabled: true, systemNotificationsEnabled: false, now: now))
        // Also verify cross-channel dedup for same task + stage within 10 minutes
        let wsDuplicate = StickyAlertItem(
            id: "ws:notif-1",
            title: "任务到期",
            body: "任务已到期",
            url: "/todos/lists/list-1?task=task-1"
        )
        XCTAssertFalse(engine.deliver(alert: wsDuplicate, stickyEnabled: true, systemNotificationsEnabled: false, now: now))
        XCTAssertEqual(stickyAlerts.count, 1)
        XCTAssertFalse(engine.exportShownKeys().isEmpty)

        // reset() clears activeAccountScope and all dedup state
        engine.reset()
        XCTAssertNil(engine.activeAccountScope)
        XCTAssertTrue(engine.exportShownKeys().isEmpty)

        // After reset(), scoped notification taps are dropped
        await engine.userNotificationCenter(fakeCenter, didReceive: ownTap)
        XCTAssertEqual(openedURLs, ["/todos?task=task-own"])

        // After reset(), previously seen alert ID and task+stage can fire again
        XCTAssertTrue(engine.deliver(alert: alert, stickyEnabled: true, systemNotificationsEnabled: false, now: now))
        XCTAssertEqual(stickyAlerts.count, 2)
    }
}
