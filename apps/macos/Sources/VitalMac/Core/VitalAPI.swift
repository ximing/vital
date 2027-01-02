import Foundation

/// Single-flight token refresher so concurrent 401s never stampede `/api/v1/auth/refresh`,
/// including requests whose 401 arrived just after a prior refresh finished.
actor TokenRefresher {
    private var inFlight: Task<AuthResponse, Error>?

    func refresh(
        sentToken: String? = nil,
        currentToken: @Sendable () -> String = { "" },
        using work: @Sendable @escaping () async throws -> AuthResponse
    ) async throws -> AuthResponse? {
        if let existing = inFlight {
            return try await existing.value
        }
        if let sentToken, !sentToken.isEmpty {
            let latest = currentToken()
            if !latest.isEmpty && latest != sentToken {
                return nil
            }
        }
        let task = Task { try await work() }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }
}

/// Snapshot dynamic PATCH fields in the caller's isolation domain. Only
/// immutable bytes cross to URLSession, preserving explicit JSON nulls.
struct JSONPatch: Sendable {
    let data: Data

    init(_ fields: [String: Any]) throws {
        guard JSONSerialization.isValidJSONObject(fields) else {
            throw VitalError.decoding("请求参数包含无效的 JSON 数据")
        }
        data = try JSONSerialization.data(withJSONObject: fields)
    }
}

/// Refuses HTTP redirects so 307/308 responses cannot leak Bearer tokens, passwords,
/// refresh tokens, or request payloads to third-party origins.
final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class VitalAPI: @unchecked Sendable {
    private static let defaultSessionDelegate = NoRedirectSessionDelegate()

    private static let pathSegmentAllowed = CharacterSet.urlPathAllowed
        .subtracting(CharacterSet(charactersIn: "/?#%"))

    private static func pathSegment(_ raw: String) throws -> String {
        guard !raw.isEmpty, raw != ".", raw != ".." else {
            throw VitalError.invalidURL
        }
        for scalar in raw.unicodeScalars {
            if scalar == "/" || scalar == "\\" || scalar == "?" || scalar == "#" {
                throw VitalError.invalidURL
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar) {
                throw VitalError.invalidURL
            }
        }
        guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed),
              !encoded.isEmpty else {
            throw VitalError.invalidURL
        }
        return encoded
    }

    static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 60
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        return URLSession(configuration: cfg, delegate: defaultSessionDelegate, delegateQueue: nil)
    }()

    let origin: String
    private let lock = NSLock()
    private var _accessToken: String
    private var _refreshToken: String
    private let transport: URLSession
    private let refresher = TokenRefresher()
    private let onSessionRefreshed: (@Sendable (AuthResponse) -> Void)?
    private let onAuthInvalidated: (@Sendable () -> Void)?

    init(
        origin: String,
        accessToken: String = "",
        refreshToken: String = "",
        transport: URLSession = VitalAPI.defaultSession,
        onSessionRefreshed: (@Sendable (AuthResponse) -> Void)? = nil,
        onAuthInvalidated: (@Sendable () -> Void)? = nil
    ) {
        self.origin = origin.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self._accessToken = accessToken
        self._refreshToken = refreshToken
        self.transport = transport
        self.onSessionRefreshed = onSessionRefreshed
        self.onAuthInvalidated = onAuthInvalidated
    }

    var accessToken: String {
        lock.lock()
        defer { lock.unlock() }
        return _accessToken
    }

    var refreshToken: String {
        lock.lock()
        defer { lock.unlock() }
        return _refreshToken
    }

    private func updateTokens(access: String, refresh: String?) {
        lock.lock()
        _accessToken = access
        if let refresh, !refresh.isEmpty {
            _refreshToken = refresh
        }
        lock.unlock()
    }

    func invalidateRefreshToken() {
        lock.lock()
        _refreshToken = ""
        lock.unlock()
    }

    // MARK: - Low-level HTTP

    private struct ServerErrorEnvelope: Decodable {
        struct Inner: Decodable {
            let code: String?
            let message: String?
        }
        let error: Inner?
        let message: String?
    }

    private func makeURL(path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var comp = URLComponents(string: "\(origin)\(path)") else {
            throw VitalError.invalidURL
        }
        if !query.isEmpty {
            comp.queryItems = query
        }
        guard let url = comp.url else { throw VitalError.invalidURL }
        return url
    }

    private func rawRequest(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        auth: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> (Data, HTTPURLResponse) {
        let url = try makeURL(path: path, query: query)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("VitalMac/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if body != nil {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        if auth {
            let token = accessToken
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
        }
        for (k, v) in extraHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await transport.data(for: req)
        } catch is CancellationError {
            throw VitalError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw VitalError.cancelled
        } catch {
            throw VitalError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw VitalError.network("无效的服务器响应")
        }
        return (data, http)
    }

    private func decodeError(status: Int, data: Data) -> VitalError {
        let parsed = try? JSONDecoder().decode(ServerErrorEnvelope.self, from: data)
        let code = parsed?.error?.code
        let msg = parsed?.error?.message ?? parsed?.message ?? "请求失败（HTTP \(status)）"
        if status == 401 {
            return .unauthorized
        }
        if status == 409 {
            return .conflict(message: msg)
        }
        return .server(status: status, code: code, message: msg)
    }

    /// Proactively refreshes the access token using the same single-flight lock (used by WS 4401 recovery).
    /// Only invalidates the stored session on explicit auth rejection (401/403/400), never on transient network or 5xx errors.
    @discardableResult
    private func forceRefreshSession(ifMatching sentToken: String? = nil) async throws -> AuthResponse? {
        guard !refreshToken.isEmpty else {
            onAuthInvalidated?()
            throw VitalError.unauthorized
        }
        do {
            return try await refresher.refresh(
                sentToken: sentToken,
                currentToken: { [self] in self.accessToken }
            ) { [self] in
                let rt = self.refreshToken
                guard !rt.isEmpty else { throw VitalError.unauthorized }
                let payload = try self.encodeJSONObject(["refreshToken": rt])
                let (rData, rHttp) = try await self.rawRequest(
                    method: "POST",
                    path: "/api/v1/auth/refresh",
                    body: payload,
                    auth: false
                )
                guard (200..<300).contains(rHttp.statusCode) else {
                    throw self.decodeError(status: rHttp.statusCode, data: rData)
                }
                let decoded = try JSONDecoder().decode(AuthResponse.self, from: rData)
                self.updateTokens(access: decoded.tokens.accessToken, refresh: decoded.tokens.refreshToken)
                self.onSessionRefreshed?(decoded)
                return decoded
            }
        } catch VitalError.unauthorized {
            onAuthInvalidated?()
            throw VitalError.unauthorized
        } catch let VitalError.server(status, code, message) where status == 400 || status == 401 || status == 403 {
            onAuthInvalidated?()
            throw VitalError.server(status: status, code: code, message: message)
        } catch {
            // Transient network error, timeout, cancellation, or 5xx — keep Keychain session intact.
            throw error
        }
    }

    private func encodeJSONObject(_ dict: [String: Any]) throws -> Data {
        try JSONPatch(dict).data
    }

    private func performWithRefresh(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        auth: Bool = true,
        allowRefresh: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> (Data, HTTPURLResponse) {
        let sentToken = auth ? accessToken : ""
        let (data, http) = try await rawRequest(
            method: method,
            path: path,
            query: query,
            body: body,
            auth: auth,
            extraHeaders: extraHeaders
        )
        if http.statusCode == 401 && auth && allowRefresh {
            if refreshToken.isEmpty {
                onAuthInvalidated?()
                return (data, http)
            }
            // Actor-serialized check ensures concurrent 401s never trigger duplicate `/auth/refresh`.
            _ = try await forceRefreshSession(ifMatching: sentToken)
            return try await rawRequest(
                method: method,
                path: path,
                query: query,
                body: body,
                auth: true,
                extraHeaders: extraHeaders
            )
        }
        return (data, http)
    }

    func request<T: Decodable>(
        method: String = "GET",
        path: String,
        query: [URLQueryItem] = [],
        bodyDict: [String: Any]? = nil,
        auth: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> T {
        let bodyData = try bodyDict.map { try encodeJSONObject($0) }
        return try await requestRawBody(
            method: method,
            path: path,
            query: query,
            bodyData: bodyData,
            auth: auth,
            extraHeaders: extraHeaders
        )
    }

    func requestEncodable<T: Decodable, B: Encodable>(
        method: String = "POST",
        path: String,
        query: [URLQueryItem] = [],
        body: B,
        auth: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> T {
        let bodyData = try JSONEncoder().encode(body)
        return try await requestRawBody(
            method: method,
            path: path,
            query: query,
            bodyData: bodyData,
            auth: auth,
            extraHeaders: extraHeaders
        )
    }

    private func requestRawBody<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        bodyData: Data? = nil,
        auth: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> T {
        let (data, http) = try await performWithRefresh(
            method: method,
            path: path,
            query: query,
            body: bodyData,
            auth: auth,
            extraHeaders: extraHeaders
        )
        guard (200..<300).contains(http.statusCode) else {
            throw decodeError(status: http.statusCode, data: data)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw VitalError.decoding(error.localizedDescription)
        }
    }

    private func requestVoid(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        bodyDict: [String: Any]? = nil,
        auth: Bool = true,
        allowRefresh: Bool = true
    ) async throws {
        let bodyData = try bodyDict.map { try encodeJSONObject($0) }
        let (data, http) = try await performWithRefresh(
            method: method,
            path: path,
            query: query,
            body: bodyData,
            auth: auth,
            allowRefresh: allowRefresh
        )
        guard (200..<300).contains(http.statusCode) else {
            throw decodeError(status: http.statusCode, data: data)
        }
    }

    // MARK: - Auth & OIDC & QR

    func getOidcStatus() async throws -> OidcStatusResponse {
        try await request(path: "/api/auth/oidc/status", auth: false)
    }

    func exchangeOidcMobile(code: String, verifier: String) async throws -> AuthResponse {
        try await request(
            method: "POST",
            path: "/api/v1/auth/oidc/mobile-exchange",
            bodyDict: ["code": code, "verifier": verifier],
            auth: false
        )
    }

    func login(email: String, password: String) async throws -> AuthResponse {
        try await request(
            method: "POST",
            path: "/api/v1/auth/login",
            bodyDict: ["email": email, "password": password],
            auth: false
        )
    }

    func createQrLogin() async throws -> QrLoginTicket {
        try await request(method: "POST", path: "/api/v1/auth/qr", bodyDict: [:], auth: false)
    }

    func pollQrLogin(id: String, secret: String) async throws -> QrLoginPollResponse {
        try await request(
            method: "POST",
            path: "/api/v1/auth/qr/poll",
            bodyDict: ["id": id, "secret": secret],
            auth: false
        )
    }

    func me() async throws -> UserProfile {
        try await request(path: "/api/v1/auth/me")
    }

    func updateMe(body: JSONPatch) async throws -> UserProfile {
        try await requestRawBody(method: "PATCH", path: "/api/v1/auth/me", bodyData: body.data)
    }

    func logout(refreshToken: String) async throws {
        try await requestVoid(
            method: "POST",
            path: "/api/v1/auth/logout",
            bodyDict: ["refreshToken": refreshToken],
            auth: false
        )
    }

    // MARK: - Today & Outcomes

    func getToday() async throws -> TodayDashboard {
        try await request(path: "/api/v1/today")
    }

    func listOutcomes(status: String? = "open") async throws -> [VitalOutcome] {
        var q: [URLQueryItem] = []
        if let status { q.append(URLQueryItem(name: "status", value: status)) }
        return try await request(path: "/api/v1/outcomes", query: q)
    }

    func getOutcomeDetail(id: String) async throws -> OutcomeDetail {
        try await request(path: "/api/v1/outcomes/\(try Self.pathSegment(id))/detail")
    }

    /// Returns the latest valid access token after ensuring a refresh if `failedToken` is still active.
    func refreshAccessTokenIfNeeded(failedToken: String) async throws -> String? {
        if !failedToken.isEmpty {
            let current = accessToken
            if !current.isEmpty && current != failedToken {
                return current
            }
        }
        if let resp = try await forceRefreshSession(ifMatching: failedToken.isEmpty ? nil : failedToken) {
            return resp.tokens.accessToken
        }
        let latest = accessToken
        return latest.isEmpty ? nil : latest
    }

    func createOutcome(name: String) async throws -> VitalOutcome {
        try await request(method: "POST", path: "/api/v1/outcomes", bodyDict: ["name": name])
    }

    func patchOutcome(id: String, name: String) async throws -> VitalOutcome {
        try await request(method: "PATCH", path: "/api/v1/outcomes/\(try Self.pathSegment(id))", bodyDict: ["name": name])
    }

    func closeOutcome(id: String) async throws -> VitalOutcome {
        try await request(method: "POST", path: "/api/v1/outcomes/\(try Self.pathSegment(id))/close", bodyDict: [:])
    }

    func reopenOutcome(id: String) async throws -> VitalOutcome {
        try await request(method: "POST", path: "/api/v1/outcomes/\(try Self.pathSegment(id))/reopen", bodyDict: [:])
    }

    // MARK: - Lists & Tags

    func listLists() async throws -> ListCollection {
        try await request(path: "/api/v1/lists")
    }

    func createList(name: String, parentId: String? = nil) async throws -> VitalList {
        var body: [String: Any] = ["name": name]
        if let parentId { body["parentId"] = parentId }
        return try await request(method: "POST", path: "/api/v1/lists", bodyDict: body)
    }

    func patchList(id: String, name: String) async throws -> VitalList {
        try await request(method: "PATCH", path: "/api/v1/lists/\(try Self.pathSegment(id))", bodyDict: ["name": name])
    }

    func deleteList(id: String) async throws {
        try await requestVoid(method: "DELETE", path: "/api/v1/lists/\(try Self.pathSegment(id))")
    }

    func listTags() async throws -> TagCollection {
        try await request(path: "/api/v1/tags")
    }

    func createTag(name: String) async throws -> VitalTag {
        try await request(method: "POST", path: "/api/v1/tags", bodyDict: ["name": name])
    }

    // MARK: - Tasks

    func listTasks(
        listId: String,
        scope: String? = nil,
        cursor: String? = nil,
        limit: Int = 50
    ) async throws -> TaskCollection {
        var q = [
            URLQueryItem(name: "listId", value: listId),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let scope { q.append(URLQueryItem(name: "scope", value: scope)) }
        if let cursor { q.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(path: "/api/v1/tasks", query: q)
    }

    func taskCounts() async throws -> TaskCounts {
        try await request(path: "/api/v1/tasks/counts")
    }

    func getTask(id: String) async throws -> VitalTask {
        try await request(path: "/api/v1/tasks/\(try Self.pathSegment(id))")
    }

    func createTask(_ body: TaskCreateRequest, idempotencyKey: String) async throws -> VitalTask {
        try await requestEncodable(path: "/api/v1/tasks", body: body, extraHeaders: ["Idempotency-Key": idempotencyKey])
    }

    func createTaskFromText(
        text: String,
        listId: String? = nil,
        smartListId: String? = nil,
        timezone: String = TimeZone.current.identifier
    ) async throws -> VitalTask {
        var body: [String: Any] = ["text": text, "timezone": timezone]
        if let listId { body["listId"] = listId }
        if let smartListId { body["smartListId"] = smartListId }
        return try await request(method: "POST", path: "/api/v1/tasks/from-text", bodyDict: body)
    }

    func patchTask(id: String, body: JSONPatch) async throws -> VitalTask {
        try await requestRawBody(method: "PATCH", path: "/api/v1/tasks/\(try Self.pathSegment(id))", bodyData: body.data)
    }

    func deleteTask(id: String) async throws {
        try await requestVoid(method: "DELETE", path: "/api/v1/tasks/\(try Self.pathSegment(id))")
    }

    func restoreTask(id: String) async throws -> VitalTask {
        try await request(method: "POST", path: "/api/v1/tasks/\(try Self.pathSegment(id))/restore", bodyDict: [:])
    }

    func completeTask(id: String, idempotencyKey: String) async throws -> CompleteTaskResponse {
        try await request(
            method: "POST", path: "/api/v1/tasks/\(try Self.pathSegment(id))/complete", bodyDict: [:],
            extraHeaders: ["Idempotency-Key": idempotencyKey]
        )
    }

    func uncompleteTask(id: String, completionId: String) async throws -> VitalTask {
        try await request(
            method: "POST",
            path: "/api/v1/tasks/\(try Self.pathSegment(id))/uncomplete",
            bodyDict: ["completionId": completionId]
        )
    }

    func calendar(from: String, to: String) async throws -> CalendarResponse {
        try await request(
            path: "/api/v1/tasks/calendar",
            query: [
                URLQueryItem(name: "from", value: from),
                URLQueryItem(name: "to", value: to),
            ]
        )
    }

    func syncDeviceCalendar(payload: DeviceCalendarSyncPayload) async throws -> DeviceCalendarSyncResult {
        try await requestEncodable(method: "POST", path: "/api/v1/tasks/device-calendar", body: payload)
    }

    // MARK: - Inbox

    func listInbox(
        status: String? = nil,
        tagId: String? = nil,
        cursor: String? = nil,
        limit: Int = 50
    ) async throws -> InboxCollection {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let status { q.append(URLQueryItem(name: "status", value: status)) }
        if let tagId { q.append(URLQueryItem(name: "tagId", value: tagId)) }
        if let cursor { q.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(path: "/api/v1/inbox", query: q)
    }

    func getInbox(id: String) async throws -> InboxItem {
        try await request(path: "/api/v1/inbox/\(try Self.pathSegment(id))")
    }

    func getInboxMarkdown(id: String) async throws -> InboxMarkdownResponse {
        try await request(path: "/api/v1/inbox/\(try Self.pathSegment(id))/markdown")
    }

    /// Uses async `/api/v1/inbox/extract-jobs` so slow articles don't hit 20s timeout and preserves raw `contentJson`.
    func extractInboxPreviewRaw(url: String) async throws -> sending [String: Any]? {
        let bodyData = try encodeJSONObject(["url": url])
        let (startData, startHttp) = try await performWithRefresh(
            method: "POST",
            path: "/api/v1/inbox/extract-jobs",
            body: bodyData
        )
        guard (200..<300).contains(startHttp.statusCode),
              var job = try? JSONSerialization.jsonObject(with: startData) as? [String: Any],
              let jobId = job["id"] as? String else {
            return nil
        }
        let safeJobId = try Self.pathSegment(jobId)
        for _ in 0..<20 {
            let status = (job["status"] as? String) ?? ""
            if status == "succeeded" {
                return job["preview"] as? [String: Any]
            }
            if status == "failed" {
                return nil
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if Task.isCancelled { throw VitalError.cancelled }
            let (pollData, pollHttp) = try await performWithRefresh(
                method: "GET",
                path: "/api/v1/inbox/extract-jobs/\(safeJobId)"
            )
            guard (200..<300).contains(pollHttp.statusCode),
                  let updated = try? JSONSerialization.jsonObject(with: pollData) as? [String: Any] else {
                break
            }
            job = updated
        }
        return job["preview"] as? [String: Any]
    }

    func createInbox(body: [String: Any], idempotencyKey: String? = nil) async throws -> InboxItem {
        var headers: [String: String] = [:]
        if let idempotencyKey { headers["Idempotency-Key"] = idempotencyKey }
        return try await request(method: "POST", path: "/api/v1/inbox", bodyDict: body, extraHeaders: headers)
    }

    func patchInbox(id: String, body: JSONPatch) async throws -> InboxItem {
        try await requestRawBody(method: "PATCH", path: "/api/v1/inbox/\(try Self.pathSegment(id))", bodyData: body.data)
    }

    func patchInboxAssets(id: String, assets: InboxAssetPatch) async throws -> InboxItem {
        try await requestEncodable(method: "PATCH", path: "/api/v1/inbox/\(try Self.pathSegment(id))/assets", body: assets)
    }

    // MARK: - Uploads (Multipart Presign)

    func abortUpload(id: String) async {
        guard let safeId = try? Self.pathSegment(id) else { return }
        if Task.isCancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "POST", path: "/api/v1/uploads/\(safeId)/abort", bodyDict: [:], allowRefresh: false)
            }
            return
        }
        do {
            try await requestVoid(method: "POST", path: "/api/v1/uploads/\(safeId)/abort", bodyDict: [:], allowRefresh: false)
        } catch VitalError.cancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "POST", path: "/api/v1/uploads/\(safeId)/abort", bodyDict: [:], allowRefresh: false)
            }
        } catch {
            // Best-effort multipart abort cleanup
        }
    }

    func discardUpload(id: String) async {
        guard let safeId = try? Self.pathSegment(id) else { return }
        if Task.isCancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "DELETE", path: "/api/v1/uploads/\(safeId)", allowRefresh: false)
            }
            return
        }
        do {
            try await requestVoid(method: "DELETE", path: "/api/v1/uploads/\(safeId)", allowRefresh: false)
        } catch VitalError.cancelled {
            Task.detached(priority: .utility) { [self] in
                try? await self.requestVoid(method: "DELETE", path: "/api/v1/uploads/\(safeId)", allowRefresh: false)
            }
        } catch {
            // Best-effort orphan upload cleanup
        }
    }

    func uploadFile(data: Data, mime: String, filename: String) async throws -> UploadCompleteResponse {
        guard !data.isEmpty else {
            throw VitalError.server(status: 400, code: nil, message: "附件内容为空")
        }
        let initResp: UploadInitResponse = try await request(
            method: "POST",
            path: "/api/v1/uploads",
            bodyDict: ["mime": mime, "size": data.count, "filename": filename]
        )
        let safeUploadId = try Self.pathSegment(initResp.id)
        guard initResp.partSize > 0, initResp.totalParts > 0 else {
            await abortUpload(id: initResp.id)
            throw VitalError.network("服务端返回的分片参数无效")
        }
        do {
            var completedParts: [[String: Any]] = []
            for partNumber in 1...initResp.totalParts {
                let start = (partNumber - 1) * initResp.partSize
                let end = min(partNumber * initResp.partSize, data.count)
                guard start < end else { break }
                let chunk = data.subdata(in: start..<end)
                let presigned: PartPresignResponse = try await request(
                    method: "POST",
                    path: "/api/v1/uploads/\(safeUploadId)/parts/\(partNumber)",
                    bodyDict: [:]
                )
                guard let putURL = URL(string: presigned.url),
                      let putScheme = putURL.scheme?.lowercased(),
                      let putHost = putURL.host, !putHost.isEmpty,
                      putScheme == "https" || (putScheme == "http" && VitalProtocol.isLoopbackHost(putHost)) else {
                    throw VitalError.invalidURL
                }
                var putReq = URLRequest(url: putURL)
                putReq.httpMethod = "PUT"
                putReq.setValue(mime, forHTTPHeaderField: "Content-Type")
                putReq.httpBody = chunk
                let resp: URLResponse
                do {
                    (_, resp) = try await transport.data(for: putReq)
                } catch is CancellationError {
                    throw VitalError.cancelled
                } catch let urlErr as URLError where urlErr.code == .cancelled {
                    throw VitalError.cancelled
                } catch {
                    throw VitalError.network(error.localizedDescription)
                }
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw VitalError.network("附件上传失败")
                }
                let etag = http.value(forHTTPHeaderField: "ETag") ?? http.value(forHTTPHeaderField: "Etag") ?? ""
                guard !etag.isEmpty else {
                    throw VitalError.network("对象存储未返回 ETag")
                }
                completedParts.append(["partNumber": partNumber, "etag": etag])
            }
            guard !completedParts.isEmpty else {
                throw VitalError.network("附件分片为空")
            }
            return try await request(
                method: "POST",
                path: "/api/v1/uploads/\(safeUploadId)/complete",
                bodyDict: ["parts": completedParts]
            )
        } catch {
            await abortUpload(id: initResp.id)
            throw error
        }
    }

    func bindUpload(id: String, ownerType: String, ownerId: String) async throws {
        try await requestVoid(
            method: "POST",
            path: "/api/v1/uploads/\(try Self.pathSegment(id))/bind",
            bodyDict: ["ownerType": ownerType, "ownerId": ownerId]
        )
    }

    func getUploadUrl(id: String) async throws -> UploadUrlResponse {
        try await request(path: "/api/v1/uploads/\(try Self.pathSegment(id))/url")
    }

    func deleteInbox(id: String) async throws {
        try await requestVoid(method: "DELETE", path: "/api/v1/inbox/\(try Self.pathSegment(id))")
    }

    func convertInbox(id: String, listId: String? = nil, title: String? = nil) async throws -> ConvertInboxResponse {
        var body: [String: Any] = [:]
        if let listId { body["listId"] = listId }
        if let title { body["title"] = title }
        return try await request(method: "POST", path: "/api/v1/inbox/\(try Self.pathSegment(id))/convert", bodyDict: body)
    }

    // MARK: - Habits & Energy

    func listHabits() async throws -> [VitalHabit] {
        try await request(path: "/api/v1/habits")
    }

    func listHabitCheckins(from: String, to: String) async throws -> HabitCheckinsResponse {
        try await request(
            path: "/api/v1/habits/checkins",
            query: [URLQueryItem(name: "from", value: from), URLQueryItem(name: "to", value: to)]
        )
    }

    func createHabit(
        name: String,
        kind: String,
        targetCount: Int?,
        windowStart: String? = nil,
        windowEnd: String? = nil,
        outcomeId: String?
    ) async throws -> VitalHabit {
        var body: [String: Any] = ["name": name, "kind": kind]
        if kind == "count", let targetCount { body["targetCount"] = targetCount }
        if let windowStart, !windowStart.isEmpty { body["windowStart"] = windowStart }
        if let windowEnd, !windowEnd.isEmpty { body["windowEnd"] = windowEnd }
        if let outcomeId { body["outcomeId"] = outcomeId }
        return try await request(method: "POST", path: "/api/v1/habits", bodyDict: body)
    }

    func patchHabit(id: String, body: JSONPatch) async throws -> VitalHabit {
        try await requestRawBody(method: "PATCH", path: "/api/v1/habits/\(try Self.pathSegment(id))", bodyData: body.data)
    }

    func tickHabit(id: String, day: String, idempotencyKey: String) async throws -> VitalHabit {
        try await requestEncodable(
            path: "/api/v1/habits/\(try Self.pathSegment(id))/tick", body: ["day": day],
            extraHeaders: ["Idempotency-Key": idempotencyKey]
        )
    }

    func deleteHabit(id: String) async throws {
        try await requestVoid(method: "DELETE", path: "/api/v1/habits/\(try Self.pathSegment(id))")
    }

    func listEnergyLogs(date: String) async throws -> EnergyLogList {
        try await request(path: "/api/v1/energy-logs", query: [URLQueryItem(name: "date", value: date)])
    }

    func createEnergyLog(energy: Int, mood: String?, note: String?) async throws -> EnergyLog {
        var body: [String: Any] = ["energy": energy]
        if let mood, !mood.isEmpty { body["mood"] = mood }
        if let note, !note.isEmpty { body["note"] = note }
        return try await request(method: "POST", path: "/api/v1/energy-logs", bodyDict: body)
    }

    // MARK: - Reports

    func listReports(type: ReportPeriodType? = nil, cursor: String? = nil, limit: Int = 50) async throws -> ReportCollection {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let type { q.append(URLQueryItem(name: "type", value: type.rawValue)) }
        if let cursor { q.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await request(path: "/api/v1/reports", query: q)
    }

    func getCurrentReport(type: ReportPeriodType, at: String? = nil) async throws -> VitalReport {
        var q = [URLQueryItem(name: "type", value: type.rawValue)]
        if let at { q.append(URLQueryItem(name: "at", value: at)) }
        return try await request(path: "/api/v1/reports/current", query: q)
    }

    func getReportOverview(type: ReportPeriodType, at: String? = nil) async throws -> ReportOverview {
        var q = [URLQueryItem(name: "type", value: type.rawValue)]
        if let at { q.append(URLQueryItem(name: "at", value: at)) }
        return try await request(path: "/api/v1/reports/overview", query: q)
    }

    func getReport(id: String) async throws -> VitalReport {
        try await request(path: "/api/v1/reports/\(try Self.pathSegment(id))")
    }

    func getReportReview(id: String) async throws -> ReportReview {
        try await request(path: "/api/v1/reports/\(try Self.pathSegment(id))/review")
    }

    func patchReport(id: String, revision: Int, title: String?, bodyMd: String?) async throws -> VitalReport {
        var body: [String: Any] = ["revision": revision]
        if let title { body["title"] = title }
        if let bodyMd { body["bodyMd"] = bodyMd }
        return try await request(method: "PATCH", path: "/api/v1/reports/\(try Self.pathSegment(id))", bodyDict: body)
    }

    func fillReport(id: String, revision: Int) async throws -> VitalReport {
        try await request(method: "POST", path: "/api/v1/reports/\(try Self.pathSegment(id))/fill", bodyDict: ["revision": revision])
    }

    func generateReport(id: String) async throws -> ReportGenerateTrigger {
        try await request(method: "POST", path: "/api/v1/reports/\(try Self.pathSegment(id))/generate", bodyDict: [:])
    }

    // MARK: - AI Task Draft & Agent Actions

    func getTaskDraft(id: String) async throws -> TaskDraftTrigger {
        try await request(path: "/api/v1/tasks/\(try Self.pathSegment(id))/draft")
    }

    func requestTaskDraft(id: String) async throws -> TaskDraftTrigger {
        try await request(method: "POST", path: "/api/v1/tasks/\(try Self.pathSegment(id))/draft", bodyDict: [:])
    }

    func listAgentActions(
        targetType: String,
        targetId: String,
        feedback: String? = "pending"
    ) async throws -> [AgentAction] {
        var query = [
            URLQueryItem(name: "targetType", value: targetType),
            URLQueryItem(name: "targetId", value: targetId),
        ]
        if let feedback, !feedback.isEmpty {
            query.append(URLQueryItem(name: "feedback", value: feedback))
        }
        return try await request(path: "/api/v1/agent/actions", query: query)
    }

    func sendAgentActionFeedback(id: String, feedback: String) async throws {
        try await requestVoid(
            method: "POST",
            path: "/api/v1/agent/actions/\(try Self.pathSegment(id))/feedback",
            bodyDict: ["feedback": feedback]
        )
    }

    // MARK: - Search & Sync

    func searchAll(query: String, limit: Int = 8) async throws -> SearchResults {
        let clamped = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        return try await request(
            path: "/api/v1/search",
            query: [URLQueryItem(name: "q", value: clamped), URLQueryItem(name: "limit", value: String(limit))]
        )
    }

    func search(query: String, types: [String]? = nil, limit: Int = 30) async throws -> SearchResponse {
        let clamped = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        var body: [String: Any] = ["q": clamped, "limit": limit]
        if let types { body["types"] = types }
        return try await request(method: "POST", path: "/api/v1/search", bodyDict: body)
    }

    func getSyncChanges(since: String, limit: Int = 200) async throws -> SyncChanges {
        try await request(
            path: "/api/v1/sync/changes",
            query: [URLQueryItem(name: "since", value: since), URLQueryItem(name: "limit", value: String(limit))]
        )
    }
}
