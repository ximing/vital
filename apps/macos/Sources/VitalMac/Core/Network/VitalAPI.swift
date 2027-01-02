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

    static func pathSegment(_ raw: String) throws -> String {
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
    let transport: URLSession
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

    func makeURL(path: String, query: [URLQueryItem] = []) throws -> URL {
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

    func encodeJSONObject(_ dict: [String: Any]) throws -> Data {
        try JSONPatch(dict).data
    }

    func performWithRefresh(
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

    func requestData(
        method: String = "GET",
        path: String,
        query: [URLQueryItem] = [],
        bodyData: Data? = nil,
        auth: Bool = true,
        allowRefresh: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> Data {
        let (data, http) = try await performWithRefresh(
            method: method,
            path: path,
            query: query,
            body: bodyData,
            auth: auth,
            allowRefresh: allowRefresh,
            extraHeaders: extraHeaders
        )
        guard (200..<300).contains(http.statusCode) else {
            throw decodeError(status: http.statusCode, data: data)
        }
        return data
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

    func requestRawBody<T: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        bodyData: Data? = nil,
        auth: Bool = true,
        extraHeaders: [String: String] = [:]
    ) async throws -> T {
        let data = try await requestData(
            method: method,
            path: path,
            query: query,
            bodyData: bodyData,
            auth: auth,
            extraHeaders: extraHeaders
        )
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw VitalError.decoding(error.localizedDescription)
        }
    }

    func requestVoid(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        bodyDict: [String: Any]? = nil,
        auth: Bool = true,
        allowRefresh: Bool = true
    ) async throws {
        let bodyData = try bodyDict.map { try encodeJSONObject($0) }
        _ = try await requestData(
            method: method,
            path: path,
            query: query,
            bodyData: bodyData,
            auth: auth,
            allowRefresh: allowRefresh
        )
    }
}
