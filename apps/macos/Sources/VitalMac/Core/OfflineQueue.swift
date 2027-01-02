import Foundation

/// Both the first POST and every replay are built from the same durable intent.
/// Keep the flat payload format so pre-existing queues (and downgrades) still work.
struct TaskCreateRequest: Encodable, Equatable {
    let title: String
    let listId: String
    let priority: Int
    let isAllDay: Bool
    let timezone: String
    let dueAt: String?
    let dueYmd: String?
    let startAt: String?
    let parentId: String?
    let notes: String?
    let reminderMode: String?
    let reminderOffsetMinutes: Int?
    let reminderAt: String?
    let recurrenceKind: String?

    init(payload: [String: String], fallbackTimeZone: String) throws {
        func value(_ key: String) -> String? {
            guard let text = payload[key], !text.isEmpty else { return nil }
            return text
        }
        guard let title = value("title"), let listId = value("listId") else {
            throw OfflineOperation.invalidPayload
        }
        self.title = title
        self.listId = listId
        priority = value("priority").flatMap(Int.init) ?? TaskSchedule.defaultTaskPriority
        isAllDay = value("isAllDay") != "false"
        timezone = value("timezone") ?? fallbackTimeZone
        dueAt = value("dueAt")
        dueYmd = dueAt == nil ? value("dueYmd") : nil
        startAt = value("startAt")
        parentId = value("parentId")
        notes = value("notes")
        reminderMode = value("reminderMode")
        reminderOffsetMinutes = value("reminderOffsetMinutes").flatMap(Int.init)
        reminderAt = value("reminderAt")
        recurrenceKind = value("recurrenceKind")
    }
}

extension OfflineOperation {
    static let invalidPayload = VitalError.conflict(message: "暂存内容不完整，请检查后重试")

    /// The server reserves custom keys for captures without a URL. Other
    /// captures are deduplicated by canonical URL instead.
    var idempotencyKey: String { PKCEHelper.sha256Hex(id) }
    var inboxIdempotencyKey: String? { payload["url"] == nil ? idempotencyKey : nil }

    static func newTask(
        title: String, listId: String, timezone: String, priority: Int,
        isAllDay: Bool, notes: String, parentId: String?, startAt: Date?,
        dueAt: Date?, dueYmd: String?, reminderMode: String?,
        reminderOffsetMinutes: Int?, reminderAt: Date?, recurrenceKind: String?
    ) -> OfflineOperation {
        var fields = [
            "title": title, "listId": listId, "timezone": timezone,
            "priority": String(priority), "isAllDay": String(isAllDay)
        ]
        if !notes.isEmpty { fields["notes"] = notes }
        fields["parentId"] = parentId
        if let startAt { fields["startAt"] = VitalDate.formatISO(startAt) }
        if let dueAt { fields["dueAt"] = VitalDate.formatISO(dueAt) }
        else { fields["dueYmd"] = dueYmd }
        if dueAt != nil || dueYmd != nil {
            if let mode = reminderMode, !mode.isEmpty, mode != "none" {
                fields["reminderMode"] = mode
                if mode == "offset", let minutes = reminderOffsetMinutes {
                    fields["reminderOffsetMinutes"] = String(minutes)
                } else if mode == "custom", let reminderAt {
                    fields["reminderAt"] = VitalDate.formatISO(reminderAt)
                }
            }
            if let recurrenceKind, !recurrenceKind.isEmpty,
               recurrenceKind != TaskScheduleState.customRecurrenceSentinel {
                fields["recurrenceKind"] = recurrenceKind
            }
        }
        return OfflineOperation(kind: .createTask, payload: fields, label: title)
    }

    func createTask(using api: VitalAPI, fallbackTimeZone: String) async throws -> VitalTask {
        let request = try TaskCreateRequest(payload: payload, fallbackTimeZone: fallbackTimeZone)
        return try await api.createTask(request, idempotencyKey: idempotencyKey)
    }

    func habitDay(in timeZone: TimeZone) -> String {
        let originalZone = payload["timezone"].flatMap(TimeZone.init(identifier:)) ?? timeZone
        return payload["day"] ?? VitalDate.ymd(createdAt, timeZone: originalZone)
    }

    func isTickForToday(in timeZone: TimeZone, now: Date = Date()) -> Bool {
        let originalZone = payload["timezone"].flatMap(TimeZone.init(identifier:)) ?? timeZone
        let day = habitDay(in: timeZone)
        return day == VitalDate.ymd(now, timeZone: originalZone)
            && day == VitalDate.ymd(now, timeZone: timeZone)
    }

    func tick(using api: VitalAPI, timeZone: TimeZone) async throws -> VitalHabit {
        guard let targetId else { throw Self.invalidPayload }
        let day = habitDay(in: timeZone)
        guard isTickForToday(in: timeZone) else {
            throw VitalError.conflict(message: "\(day) 的打卡已跨日，已暂停以免记入今天")
        }
        return try await api.tickHabit(id: targetId, day: day, idempotencyKey: idempotencyKey)
    }

    @MainActor
    func replay(using api: VitalAPI, timeZone: TimeZone) async throws {
        switch kind {
        case .createTask:
            _ = try await createTask(using: api, fallbackTimeZone: timeZone.identifier)
        case .completeTask:
            guard let targetId else { throw Self.invalidPayload }
            _ = try await api.completeTask(id: targetId, idempotencyKey: idempotencyKey)
        case .uncompleteTask:
            guard let targetId else { throw Self.invalidPayload }
            if let cid = payload["completionId"], !cid.isEmpty {
                _ = try await api.uncompleteTask(id: targetId, completionId: cid)
            } else {
                // A failed lookup must not turn into an unconditional status patch.
                let latest = try await api.getTask(id: targetId)
                if let cid = latest.completionId, !cid.isEmpty {
                    _ = try await api.uncompleteTask(id: targetId, completionId: cid)
                } else if latest.status == .done {
                    _ = try await api.patchTask(id: targetId, body: JSONPatch(["status": "todo"]))
                }
            }
        case .tickHabit:
            _ = try await tick(using: api, timeZone: timeZone)
        case .createInbox:
            guard let title = payload["title"], !title.isEmpty else { throw Self.invalidPayload }
            var body: [String: Any] = ["title": title, "source": "manual"]
            if let url = payload["url"] {
                guard let clean = VitalProtocol.normalizedWebURL(url) else { throw Self.invalidPayload }
                body["originalUrl"] = clean
            }
            if let md = payload["markdown"], !md.isEmpty { body["markdown"] = md }
            _ = try await api.createInbox(body: body, idempotencyKey: inboxIdempotencyKey)
        }
    }
}
