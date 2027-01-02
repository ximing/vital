import Foundation

// MARK: - Habits, Energy, Reports, AI Agent, Search & Sync

extension VitalAPI {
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
