import Foundation

// MARK: - Inbox

extension VitalAPI {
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

    func deleteInbox(id: String) async throws {
        try await requestVoid(method: "DELETE", path: "/api/v1/inbox/\(try Self.pathSegment(id))")
    }

    func convertInbox(id: String, listId: String? = nil, title: String? = nil) async throws -> ConvertInboxResponse {
        var body: [String: Any] = [:]
        if let listId { body["listId"] = listId }
        if let title { body["title"] = title }
        return try await request(method: "POST", path: "/api/v1/inbox/\(try Self.pathSegment(id))/convert", bodyDict: body)
    }
}
