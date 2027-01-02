import Foundation

// MARK: - Today, Outcomes, Lists, Tags, Tasks & Calendar

extension VitalAPI {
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

    // MARK: - Calendar & Device Calendar Sync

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
}
