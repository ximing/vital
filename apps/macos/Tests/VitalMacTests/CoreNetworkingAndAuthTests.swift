import Foundation
import os
import XCTest
@testable import VitalMac

private final class CoreNetMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, [String: String], Data)
    private static let state = OSAllocatedUnfairLock<Handler?>(initialState: nil)

    static func setHandler(_ handler: Handler?) {
        state.withLock { $0 = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.state.withLock { $0 }
        let req = self.request
        guard let handler, let url = req.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (status, headers, data) = try handler(req)
                var mergedHeaders = ["Content-Type": "application/json"]
                for (k, v) in headers { mergedHeaders[k] = v }
                guard let response = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: mergedHeaders
                ) else {
                    self.client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
                    return
                }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}
}

final class CoreNetworkingAndAuthTests: XCTestCase {

    // MARK: - Helpers

    private func makeIsolatedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoreNetMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeTestUser(id: String = "user-1") -> UserProfile {
        UserProfile(
            id: id,
            email: "test@example.invalid",
            displayName: "Tester",
            timezone: "Asia/Shanghai"
        )
    }

    // MARK: - VitalAPI Path Segment Validation

    func testVitalAPIPathSegmentValidationBlocksBeforeNetwork() async throws {
        let session = makeIsolatedSession()
        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        CoreNetMockURLProtocol.setHandler { _ in
            requestCount.withLock { $0 += 1 }
            return (200, [:], Data("{}".utf8))
        }
        defer { CoreNetMockURLProtocol.setHandler(nil) }

        let api = VitalAPI(origin: "https://api.vital.test", accessToken: "tok", transport: session)

        let invalidIDs = [
            "../secret",
            "foo/bar",
            "a?b=c",
            "a#frag",
            "",
            ".",
            "..",
            "back\\slash",
            "has space",
            "line\nbreak",
        ]

        for bad in invalidIDs {
            do {
                _ = try await api.getTask(id: bad)
                XCTFail("getTask(id:) must reject invalid segment: \(bad)")
            } catch let error as VitalError {
                XCTAssertEqual(error, .invalidURL)
            }

            do {
                _ = try await api.getInbox(id: bad)
                XCTFail("getInbox(id:) must reject invalid segment: \(bad)")
            } catch let error as VitalError {
                XCTAssertEqual(error, .invalidURL)
            }

            do {
                _ = try await api.getReport(id: bad)
                XCTFail("getReport(id:) must reject invalid segment: \(bad)")
            } catch let error as VitalError {
                XCTAssertEqual(error, .invalidURL)
            }
        }

        XCTAssertEqual(requestCount.withLock { $0 }, 0, "Invalid path segments must fail before touching network")

        // Valid IDs pass pathSegment cleanly
        XCTAssertEqual(try VitalAPI.pathSegment("123e4567-e89b-12d3-a456-426614174000"), "123e4567-e89b-12d3-a456-426614174000")
        XCTAssertEqual(try VitalAPI.pathSegment("task_42"), "task_42")
    }

    // MARK: - VitalAPI.uploadFile Presigned URL Guard

    func testVitalAPIUploadFileRejectsNonHTTPSNonLoopbackPresignedURL() async throws {
        let session = makeIsolatedSession()
        defer { CoreNetMockURLProtocol.setHandler(nil) }

        let api = VitalAPI(origin: "https://api.vital.test", accessToken: "tok", transport: session)
        let initResp = UploadInitResponse(id: "up-1", uploadId: "multipart-1", partSize: 1024, totalParts: 1, parts: [])
        let initData = try JSONEncoder().encode(initResp)
        let completeResp = UploadCompleteResponse(id: "up-1", status: "ready", mime: "text/plain", size: 5, ownerType: "task")
        let completeData = try JSONEncoder().encode(completeResp)

        for disallowedURL in [
            "http://storage.evil.example/bucket/part1",
            "http://192.168.1.50:9000/bucket/part1",
            "file:///tmp/part1",
            "ftp://storage.example.com/bucket/part1",
        ] {
            let sawDisallowedPut = OSAllocatedUnfairLock(initialState: false)
            let sawAbort = OSAllocatedUnfairLock(initialState: false)
            let presignData = try JSONEncoder().encode(PartPresignResponse(url: disallowedURL, expiresIn: 300))

            CoreNetMockURLProtocol.setHandler { req in
                let path = req.url?.path ?? ""
                if req.httpMethod == "PUT" {
                    sawDisallowedPut.withLock { $0 = true }
                    return (200, ["ETag": "\"bad\""], Data())
                }
                if path == "/api/v1/uploads" {
                    return (200, [:], initData)
                }
                if path == "/api/v1/uploads/up-1/parts/1" {
                    return (200, [:], presignData)
                }
                if path == "/api/v1/uploads/up-1/abort" {
                    sawAbort.withLock { $0 = true }
                    return (200, [:], Data("{}".utf8))
                }
                return (404, [:], Data("{}".utf8))
            }

            do {
                _ = try await api.uploadFile(data: Data("hello".utf8), mime: "text/plain", filename: "a.txt")
                XCTFail("uploadFile must reject disallowed presigned URL: \(disallowedURL)")
            } catch let error as VitalError {
                XCTAssertEqual(error, .invalidURL)
            }

            XCTAssertFalse(sawDisallowedPut.withLock { $0 }, "Must never PUT bytes to \(disallowedURL)")
            XCTAssertTrue(sawAbort.withLock { $0 }, "Rejected upload must trigger multipart abort cleanup")
        }

        // Positive control: HTTPS and loopback HTTP presigned URLs are allowed
        for allowedURL in [
            "https://storage.example.com/bucket/part1",
            "http://127.0.0.1:9000/bucket/part1",
        ] {
            let presignData = try JSONEncoder().encode(PartPresignResponse(url: allowedURL, expiresIn: 300))
            CoreNetMockURLProtocol.setHandler { req in
                let path = req.url?.path ?? ""
                if req.httpMethod == "PUT" && req.url?.absoluteString == allowedURL {
                    return (200, ["ETag": "\"etag-1\""], Data())
                }
                if path == "/api/v1/uploads" {
                    return (200, [:], initData)
                }
                if path == "/api/v1/uploads/up-1/parts/1" {
                    return (200, [:], presignData)
                }
                if path == "/api/v1/uploads/up-1/complete" {
                    return (200, [:], completeData)
                }
                return (404, [:], Data("{}".utf8))
            }

            let uploaded = try await api.uploadFile(data: Data("hello".utf8), mime: "text/plain", filename: "a.txt")
            XCTAssertEqual(uploaded.id, "up-1")
        }
    }

    // MARK: - TokenRefresher Single-Flight Deduplication

    func testVitalAPITokenRefresherSingleFlightDeduplicatesConcurrent401s() async throws {
        let session = makeIsolatedSession()
        defer { CoreNetMockURLProtocol.setHandler(nil) }

        let refreshCalls = OSAllocatedUnfairLock(initialState: 0)
        let unauthorizedHits = OSAllocatedUnfairLock(initialState: 0)
        let retrySuccesses = OSAllocatedUnfairLock(initialState: 0)
        let refreshedCallbacks = OSAllocatedUnfairLock(initialState: 0)

        let refreshedAuth = AuthResponse(
            user: makeTestUser(),
            tokens: AuthTokens(accessToken: "fresh-token", refreshToken: "refresh-token-2", expiresIn: 3600)
        )
        let refreshPayload = try JSONEncoder().encode(refreshedAuth)
        let countsPayload = try JSONEncoder().encode(TaskCounts(counts: ["smart:today": 7]))

        CoreNetMockURLProtocol.setHandler { req in
            let path = req.url?.path ?? ""
            if path == "/api/v1/auth/refresh" {
                refreshCalls.withLock { $0 += 1 }
                // Hold briefly so all concurrent 401 callers coalesce on the single in-flight Task
                Thread.sleep(forTimeInterval: 0.08)
                return (200, [:], refreshPayload)
            }
            if path == "/api/v1/tasks/counts" {
                let auth = req.value(forHTTPHeaderField: "Authorization")
                if auth == "Bearer expired-token" {
                    unauthorizedHits.withLock { $0 += 1 }
                    return (401, [:], Data(#"{"message":"expired"}"#.utf8))
                }
                if auth == "Bearer fresh-token" {
                    retrySuccesses.withLock { $0 += 1 }
                    return (200, [:], countsPayload)
                }
            }
            return (500, [:], Data("{}".utf8))
        }

        let api = VitalAPI(
            origin: "https://api.vital.test",
            accessToken: "expired-token",
            refreshToken: "refresh-token-1",
            transport: session,
            onSessionRefreshed: { _ in
                refreshedCallbacks.withLock { $0 += 1 }
            }
        )

        let concurrency = 8
        let results = try await withThrowingTaskGroup(of: TaskCounts.self) { group in
            for _ in 0..<concurrency {
                group.addTask {
                    try await api.taskCounts()
                }
            }
            var collected: [TaskCounts] = []
            for try await item in group {
                collected.append(item)
            }
            return collected
        }

        XCTAssertEqual(results.count, concurrency)
        for item in results {
            XCTAssertEqual(item.counts["smart:today"], 7)
        }
        XCTAssertEqual(unauthorizedHits.withLock { $0 }, concurrency)
        XCTAssertEqual(refreshCalls.withLock { $0 }, 1, "Concurrent 401s must trigger strictly ONE /auth/refresh call")
        XCTAssertEqual(refreshedCallbacks.withLock { $0 }, 1)
        XCTAssertEqual(retrySuccesses.withLock { $0 }, concurrency)
        XCTAssertEqual(api.accessToken, "fresh-token")
        XCTAssertEqual(api.refreshToken, "refresh-token-2")

        // Direct TokenRefresher post-rotation check: late 401 carrying old token skips duplicate work
        let refresher = TokenRefresher()
        let lateWorkCalls = OSAllocatedUnfairLock(initialState: 0)
        let lateResult = try await refresher.refresh(
            sentToken: "expired-token",
            currentToken: { "fresh-token" },
            using: {
                lateWorkCalls.withLock { $0 += 1 }
                return refreshedAuth
            }
        )
        XCTAssertNil(lateResult)
        XCTAssertEqual(lateWorkCalls.withLock { $0 }, 0)
    }

    // MARK: - OIDCAuthenticator

    func testOIDCAuthenticatorRejectsMissingVerifierAndClearsPendingAttempt() async {
        let session = makeIsolatedSession()
        let networkHits = OSAllocatedUnfairLock(initialState: 0)
        CoreNetMockURLProtocol.setHandler { _ in
            networkHits.withLock { $0 += 1 }
            return (200, [:], Data("{}".utf8))
        }
        defer { CoreNetMockURLProtocol.setHandler(nil) }

        let auth = await MainActor.run { OIDCAuthenticator() }

        let initialActive = await MainActor.run { auth.hasActiveWebAuthSession }
        let initialVerifier = await MainActor.run { auth.lastVerifier }
        let initialOrigin = await MainActor.run { auth.lastOrigin }
        XCTAssertFalse(initialActive)
        XCTAssertNil(initialVerifier)
        XCTAssertNil(initialOrigin)

        // Malformed manual codes fail validation cleanly with 400
        for badCode in ["", "1234", "abcdefgh", "123456789"] {
            do {
                _ = try await auth.redeemManualCode(badCode, transport: session)
                XCTFail("redeemManualCode must reject malformed code: \(badCode)")
            } catch let VitalError.server(status, _, _) {
                XCTAssertEqual(status, 400)
            } catch {
                XCTFail("Unexpected error for malformed code \(badCode): \(error)")
            }
        }

        // Valid 8-digit code with missing verifier/origin fails cleanly with 401
        do {
            _ = try await auth.redeemManualCode(" 12345678 ", transport: session)
            XCTFail("redeemManualCode must reject when no pending verifier exists")
        } catch let VitalError.server(status, _, _) {
            XCTAssertEqual(status, 401)
        } catch {
            XCTFail("Unexpected error for missing verifier: \(error)")
        }

        // Cleartext non-loopback origin rejected before starting ASWebAuthenticationSession
        do {
            _ = try await auth.signIn(origin: "http://example.com", transport: session)
            XCTFail("signIn must reject cleartext non-loopback origin")
        } catch let error as VitalError {
            XCTAssertEqual(error, .invalidURL)
        } catch {
            XCTFail("Unexpected error for cleartext origin: \(error)")
        }

        // clearPendingAttempt() resets pending state cleanly
        await MainActor.run {
            auth.clearPendingAttempt()
            XCTAssertFalse(auth.hasActiveWebAuthSession)
            XCTAssertNil(auth.lastVerifier)
            XCTAssertNil(auth.lastOrigin)
        }

        // Subsequent redeem still fails cleanly with 401 and zero network calls
        do {
            _ = try await auth.redeemManualCode("87654321", transport: session)
            XCTFail("redeemManualCode must reject after clearPendingAttempt()")
        } catch let VitalError.server(status, _, _) {
            XCTAssertEqual(status, 401)
        } catch {
            XCTFail("Unexpected error after clearPendingAttempt: \(error)")
        }

        XCTAssertEqual(networkHits.withLock { $0 }, 0)
    }

    // MARK: - VitalPatches Tri-State Encoding & Round-Trips

    func testVitalPatchesTriStateEncodingAndDictionaryRoundTrips() throws {
        // 1. PatchField tri-state semantics
        let unchanged: PatchField<String> = .unchanged
        let explicitNull: PatchField<String> = .null
        let explicitVal: PatchField<String> = .value("hello")

        XCTAssertFalse(unchanged.isChanged)
        XCTAssertNil(unchanged.toJSONObject())
        XCTAssertTrue(explicitNull.isChanged)
        XCTAssertTrue(explicitNull.toJSONObject() is NSNull)
        XCTAssertTrue(explicitVal.isChanged)
        XCTAssertEqual(explicitVal.toJSONObject() as? String, "hello")
        XCTAssertEqual(PatchField<String>.setOrNull(nil), .null)
        XCTAssertEqual(PatchField<String>.setOrNull("v"), .value("v"))

        // 2. TaskPatch encoding & jsonDictionary round-trip
        let emptyTaskPatch = TaskPatch()
        XCTAssertTrue(emptyTaskPatch.isEmpty)
        XCTAssertTrue(emptyTaskPatch.jsonDictionary.isEmpty)
        let emptyTaskJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(emptyTaskPatch)) as? [String: Any]
        )
        XCTAssertTrue(emptyTaskJSON.isEmpty)

        let taskPatch = TaskPatch(
            title: .value("Ship tests"),
            notes: .null,
            status: .value(.doing),
            priority: .value(2),
            pinned: .value(true),
            dueAt: .null,
            tagIds: .value(["t1", "t2"]),
            outcomeId: .null,
            expectedUpdatedAt: "2027-01-01T00:00:00Z"
        )
        XCTAssertFalse(taskPatch.isEmpty)
        let taskJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(taskPatch)) as? [String: Any]
        )
        XCTAssertEqual(taskJSON["title"] as? String, "Ship tests")
        XCTAssertTrue(taskJSON["notes"] is NSNull)
        XCTAssertEqual(taskJSON["status"] as? String, "doing")
        XCTAssertEqual(taskJSON["priority"] as? Int, 2)
        XCTAssertEqual(taskJSON["pinned"] as? Bool, true)
        XCTAssertTrue(taskJSON["dueAt"] is NSNull)
        XCTAssertEqual(taskJSON["tagIds"] as? [String], ["t1", "t2"])
        XCTAssertTrue(taskJSON["outcomeId"] is NSNull)
        XCTAssertEqual(taskJSON["expectedUpdatedAt"] as? String, "2027-01-01T00:00:00Z")
        // Unchanged fields must be omitted
        XCTAssertNil(taskJSON["listId"])
        XCTAssertNil(taskJSON["startAt"])
        XCTAssertNil(taskJSON["recurrence"])
        XCTAssertNil(taskJSON["sortOrder"])

        XCTAssertEqual(TaskPatch(from: taskPatch.jsonDictionary), taskPatch)

        // Strict Bool vs Int disambiguation in dictionary decoding
        let typedDisambiguation = TaskPatch(from: ["priority": true, "pinned": 1])
        XCTAssertEqual(typedDisambiguation.priority, .unchanged)
        XCTAssertEqual(typedDisambiguation.pinned, .unchanged)

        // 3. InboxPatch encoding (including clearContentJson) & round-trip
        let emptyInboxPatch = InboxPatch()
        XCTAssertTrue(emptyInboxPatch.isEmpty)
        XCTAssertTrue(emptyInboxPatch.jsonDictionary.isEmpty)

        let clearOnlyPatch = InboxPatch(clearContentJson: true)
        XCTAssertFalse(clearOnlyPatch.isEmpty)
        let clearOnlyJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(clearOnlyPatch)) as? [String: Any]
        )
        XCTAssertEqual(clearOnlyJSON.count, 1)
        XCTAssertTrue(clearOnlyJSON["contentJson"] is NSNull)
        XCTAssertEqual(InboxPatch(from: clearOnlyPatch.jsonDictionary), clearOnlyPatch)

        let inboxPatch = InboxPatch(
            title: .value("Saved Article"),
            status: .value("archived"),
            markdown: .value("# Clean"),
            extractedText: .null,
            excerpt: .null,
            tagIds: .value(["tag-a"]),
            outcomeId: .null,
            clearContentJson: true
        )
        let inboxJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(inboxPatch)) as? [String: Any]
        )
        XCTAssertEqual(inboxJSON["title"] as? String, "Saved Article")
        XCTAssertEqual(inboxJSON["status"] as? String, "archived")
        XCTAssertEqual(inboxJSON["markdown"] as? String, "# Clean")
        XCTAssertTrue(inboxJSON["extractedText"] is NSNull)
        XCTAssertTrue(inboxJSON["excerpt"] is NSNull)
        XCTAssertEqual(inboxJSON["tagIds"] as? [String], ["tag-a"])
        XCTAssertTrue(inboxJSON["outcomeId"] is NSNull)
        XCTAssertTrue(inboxJSON["contentJson"] is NSNull)
        XCTAssertNil(inboxJSON["note"])
        XCTAssertNil(inboxJSON["siteName"])
        XCTAssertEqual(InboxPatch(from: inboxPatch.jsonDictionary), inboxPatch)

        // 4. NotificationPrefsPatch encoding & round-trip
        let emptyPrefsPatch = NotificationPrefsPatch()
        XCTAssertTrue(emptyPrefsPatch.isEmpty)
        XCTAssertFalse(emptyPrefsPatch.hasNotificationChanges)
        let emptyPrefsJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(emptyPrefsPatch)) as? [String: Any]
        )
        XCTAssertTrue(emptyPrefsJSON.isEmpty)

        let profileOnlyPatch = NotificationPrefsPatch(
            displayName: .value("Ximing"),
            avatarAttachmentId: .null,
            weekStartsOn: .value(1),
            convertArchiveOnComplete: .value(true)
        )
        XCTAssertFalse(profileOnlyPatch.hasNotificationChanges)
        let profileOnlyJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(profileOnlyPatch)) as? [String: Any]
        )
        XCTAssertEqual(profileOnlyJSON["displayName"] as? String, "Ximing")
        XCTAssertTrue(profileOnlyJSON["avatarAttachmentId"] is NSNull)
        XCTAssertEqual(profileOnlyJSON["weekStartsOn"] as? Int, 1)
        XCTAssertEqual(profileOnlyJSON["convertArchiveOnComplete"] as? Bool, true)
        XCTAssertNil(profileOnlyJSON["notifications"])
        XCTAssertEqual(NotificationPrefsPatch(from: profileOnlyPatch.jsonDictionary), profileOnlyPatch)

        let mixedPrefsPatch = NotificationPrefsPatch(
            timezone: .value("Asia/Shanghai"),
            taskRemind: .value(true),
            taskDue: .value(false),
            scheduleDayCapMinutes: .value(360),
            quietHoursStart: .value("22:00"),
            quietHoursEnd: .null,
            allDayNotifyTime: .value("09:00")
        )
        XCTAssertTrue(mixedPrefsPatch.hasNotificationChanges)
        let mixedPrefsJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(mixedPrefsPatch)) as? [String: Any]
        )
        XCTAssertEqual(mixedPrefsJSON["timezone"] as? String, "Asia/Shanghai")
        XCTAssertNil(mixedPrefsJSON["displayName"])
        let notifDict = try XCTUnwrap(mixedPrefsJSON["notifications"] as? [String: Any])
        XCTAssertEqual(notifDict["taskRemind"] as? Bool, true)
        XCTAssertEqual(notifDict["taskDue"] as? Bool, false)
        XCTAssertEqual(notifDict["scheduleDayCapMinutes"] as? Int, 360)
        XCTAssertEqual(notifDict["quietHoursStart"] as? String, "22:00")
        XCTAssertTrue(notifDict["quietHoursEnd"] is NSNull)
        XCTAssertEqual(notifDict["allDayNotifyTime"] as? String, "09:00")
        XCTAssertNil(notifDict["morningBrief"])
        XCTAssertEqual(NotificationPrefsPatch(from: mixedPrefsPatch.jsonDictionary), mixedPrefsPatch)

        // Flat dictionary fallback in NotificationPrefsPatch(from:)
        let flatPatch = NotificationPrefsPatch(from: ["taskRemind": false, "quietHoursEnd": NSNull()])
        XCTAssertEqual(flatPatch.taskRemind, .value(false))
        XCTAssertEqual(flatPatch.quietHoursEnd, .null)
    }
}
