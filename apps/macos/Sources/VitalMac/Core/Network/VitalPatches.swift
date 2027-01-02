import Foundation

// MARK: - Three-State Patch Field

/// Tri-state field wrapper for JSON PATCH payloads:
/// - `.unchanged`: omitted from encoded JSON
/// - `.null`: encoded as explicit JSON `null`
/// - `.value(T)`: encoded as `T`
enum PatchField<T: Encodable & Sendable>: Sendable {
    case unchanged
    case null
    case value(T)

    var isChanged: Bool {
        if case .unchanged = self { return false }
        return true
    }

    static func setOrNull(_ value: T?) -> PatchField<T> {
        if let value { return .value(value) }
        return .null
    }

    func encode<Key: CodingKey>(into container: inout KeyedEncodingContainer<Key>, forKey key: Key) throws {
        switch self {
        case .unchanged:
            break
        case .null:
            try container.encodeNil(forKey: key)
        case .value(let wrapped):
            try container.encode(wrapped, forKey: key)
        }
    }

    func toJSONObject(_ transform: (T) -> Any = { $0 }) -> Any? {
        switch self {
        case .unchanged:
            return nil
        case .null:
            return NSNull()
        case .value(let wrapped):
            return transform(wrapped)
        }
    }
}

extension PatchField: Equatable where T: Equatable {}
extension PatchField: Hashable where T: Hashable {}

extension KeyedEncodingContainer {
    mutating func encodePatch<T: Encodable & Sendable>(_ field: PatchField<T>, forKey key: Key) throws {
        try field.encode(into: &self, forKey: key)
    }
}

// MARK: - Dictionary Parsing Helpers

private enum PatchDictionaryBridge {
    static func string(_ raw: Any?) -> PatchField<String> {
        guard let raw else { return .unchanged }
        if raw is NSNull { return .null }
        if let value = raw as? String { return .value(value) }
        return .unchanged
    }

    static func bool(_ raw: Any?) -> PatchField<Bool> {
        guard let raw else { return .unchanged }
        if raw is NSNull { return .null }
        if type(of: raw) == Bool.self, let value = raw as? Bool { return .value(value) }
        if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            return .value(num.boolValue)
        }
        return .unchanged
    }

    static func int(_ raw: Any?) -> PatchField<Int> {
        guard let raw else { return .unchanged }
        if raw is NSNull { return .null }
        if type(of: raw) == Bool.self { return .unchanged }
        if let value = raw as? Int { return .value(value) }
        if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            return .value(num.intValue)
        }
        return .unchanged
    }

    static func stringArray(_ raw: Any?) -> PatchField<[String]> {
        guard let raw else { return .unchanged }
        if raw is NSNull { return .null }
        if let value = raw as? [String] { return .value(value) }
        return .unchanged
    }

    static func taskStatus(_ raw: Any?) -> PatchField<TaskStatus> {
        guard let raw else { return .unchanged }
        if raw is NSNull { return .null }
        if let status = raw as? TaskStatus { return .value(status) }
        if let str = raw as? String, let status = TaskStatus(rawValue: str) {
            return .value(status)
        }
        return .unchanged
    }
}

// MARK: - TaskPatch

struct TaskPatch: Encodable, Equatable, Sendable {
    var title: PatchField<String>
    var notes: PatchField<String>
    var listId: PatchField<String>
    var parentId: PatchField<String>
    var status: PatchField<TaskStatus>
    var priority: PatchField<Int>
    var pinned: PatchField<Bool>
    var estimateMinutes: PatchField<Int>
    var dueAt: PatchField<String>
    var dueYmd: PatchField<String>
    var startAt: PatchField<String>
    var isAllDay: PatchField<Bool>
    var timezone: PatchField<String>
    var recurrence: PatchField<String>
    var recurrenceKind: PatchField<String>
    var reminderMode: PatchField<String>
    var reminderOffsetMinutes: PatchField<Int>
    var reminderAt: PatchField<String>
    var delegable: PatchField<Bool>
    var agentScheduled: PatchField<Bool>
    var isMilestone: PatchField<Bool>
    var tagIds: PatchField<[String]>
    var outcomeId: PatchField<String>
    var sortOrder: PatchField<Int>
    var expectedUpdatedAt: String?

    init(
        title: PatchField<String> = .unchanged,
        notes: PatchField<String> = .unchanged,
        listId: PatchField<String> = .unchanged,
        parentId: PatchField<String> = .unchanged,
        status: PatchField<TaskStatus> = .unchanged,
        priority: PatchField<Int> = .unchanged,
        pinned: PatchField<Bool> = .unchanged,
        estimateMinutes: PatchField<Int> = .unchanged,
        dueAt: PatchField<String> = .unchanged,
        dueYmd: PatchField<String> = .unchanged,
        startAt: PatchField<String> = .unchanged,
        isAllDay: PatchField<Bool> = .unchanged,
        timezone: PatchField<String> = .unchanged,
        recurrence: PatchField<String> = .unchanged,
        recurrenceKind: PatchField<String> = .unchanged,
        reminderMode: PatchField<String> = .unchanged,
        reminderOffsetMinutes: PatchField<Int> = .unchanged,
        reminderAt: PatchField<String> = .unchanged,
        delegable: PatchField<Bool> = .unchanged,
        agentScheduled: PatchField<Bool> = .unchanged,
        isMilestone: PatchField<Bool> = .unchanged,
        tagIds: PatchField<[String]> = .unchanged,
        outcomeId: PatchField<String> = .unchanged,
        sortOrder: PatchField<Int> = .unchanged,
        expectedUpdatedAt: String? = nil
    ) {
        self.title = title
        self.notes = notes
        self.listId = listId
        self.parentId = parentId
        self.status = status
        self.priority = priority
        self.pinned = pinned
        self.estimateMinutes = estimateMinutes
        self.dueAt = dueAt
        self.dueYmd = dueYmd
        self.startAt = startAt
        self.isAllDay = isAllDay
        self.timezone = timezone
        self.recurrence = recurrence
        self.recurrenceKind = recurrenceKind
        self.reminderMode = reminderMode
        self.reminderOffsetMinutes = reminderOffsetMinutes
        self.reminderAt = reminderAt
        self.delegable = delegable
        self.agentScheduled = agentScheduled
        self.isMilestone = isMilestone
        self.tagIds = tagIds
        self.outcomeId = outcomeId
        self.sortOrder = sortOrder
        self.expectedUpdatedAt = expectedUpdatedAt
    }

    init(from dictionary: [String: Any]) {
        self.title = PatchDictionaryBridge.string(dictionary["title"])
        self.notes = PatchDictionaryBridge.string(dictionary["notes"])
        self.listId = PatchDictionaryBridge.string(dictionary["listId"])
        self.parentId = PatchDictionaryBridge.string(dictionary["parentId"])
        self.status = PatchDictionaryBridge.taskStatus(dictionary["status"])
        self.priority = PatchDictionaryBridge.int(dictionary["priority"])
        self.pinned = PatchDictionaryBridge.bool(dictionary["pinned"])
        self.estimateMinutes = PatchDictionaryBridge.int(dictionary["estimateMinutes"])
        self.dueAt = PatchDictionaryBridge.string(dictionary["dueAt"])
        self.dueYmd = PatchDictionaryBridge.string(dictionary["dueYmd"])
        self.startAt = PatchDictionaryBridge.string(dictionary["startAt"])
        self.isAllDay = PatchDictionaryBridge.bool(dictionary["isAllDay"])
        self.timezone = PatchDictionaryBridge.string(dictionary["timezone"])
        self.recurrence = PatchDictionaryBridge.string(dictionary["recurrence"])
        self.recurrenceKind = PatchDictionaryBridge.string(dictionary["recurrenceKind"])
        self.reminderMode = PatchDictionaryBridge.string(dictionary["reminderMode"])
        self.reminderOffsetMinutes = PatchDictionaryBridge.int(dictionary["reminderOffsetMinutes"])
        self.reminderAt = PatchDictionaryBridge.string(dictionary["reminderAt"])
        self.delegable = PatchDictionaryBridge.bool(dictionary["delegable"])
        self.agentScheduled = PatchDictionaryBridge.bool(dictionary["agentScheduled"])
        self.isMilestone = PatchDictionaryBridge.bool(dictionary["isMilestone"])
        self.tagIds = PatchDictionaryBridge.stringArray(dictionary["tagIds"])
        self.outcomeId = PatchDictionaryBridge.string(dictionary["outcomeId"])
        self.sortOrder = PatchDictionaryBridge.int(dictionary["sortOrder"])
        self.expectedUpdatedAt = dictionary["expectedUpdatedAt"] as? String
    }

    var isEmpty: Bool {
        !title.isChanged
            && !notes.isChanged
            && !listId.isChanged
            && !parentId.isChanged
            && !status.isChanged
            && !priority.isChanged
            && !pinned.isChanged
            && !estimateMinutes.isChanged
            && !dueAt.isChanged
            && !dueYmd.isChanged
            && !startAt.isChanged
            && !isAllDay.isChanged
            && !timezone.isChanged
            && !recurrence.isChanged
            && !recurrenceKind.isChanged
            && !reminderMode.isChanged
            && !reminderOffsetMinutes.isChanged
            && !reminderAt.isChanged
            && !delegable.isChanged
            && !agentScheduled.isChanged
            && !isMilestone.isChanged
            && !tagIds.isChanged
            && !outcomeId.isChanged
            && !sortOrder.isChanged
    }

    var jsonDictionary: [String: Any] {
        var dict: [String: Any] = [:]
        if let v = expectedUpdatedAt { dict["expectedUpdatedAt"] = v }
        if let v = title.toJSONObject() { dict["title"] = v }
        if let v = notes.toJSONObject() { dict["notes"] = v }
        if let v = listId.toJSONObject() { dict["listId"] = v }
        if let v = parentId.toJSONObject() { dict["parentId"] = v }
        if let v = status.toJSONObject({ $0.rawValue }) { dict["status"] = v }
        if let v = priority.toJSONObject() { dict["priority"] = v }
        if let v = pinned.toJSONObject() { dict["pinned"] = v }
        if let v = estimateMinutes.toJSONObject() { dict["estimateMinutes"] = v }
        if let v = dueAt.toJSONObject() { dict["dueAt"] = v }
        if let v = dueYmd.toJSONObject() { dict["dueYmd"] = v }
        if let v = startAt.toJSONObject() { dict["startAt"] = v }
        if let v = isAllDay.toJSONObject() { dict["isAllDay"] = v }
        if let v = timezone.toJSONObject() { dict["timezone"] = v }
        if let v = recurrence.toJSONObject() { dict["recurrence"] = v }
        if let v = recurrenceKind.toJSONObject() { dict["recurrenceKind"] = v }
        if let v = reminderMode.toJSONObject() { dict["reminderMode"] = v }
        if let v = reminderOffsetMinutes.toJSONObject() { dict["reminderOffsetMinutes"] = v }
        if let v = reminderAt.toJSONObject() { dict["reminderAt"] = v }
        if let v = delegable.toJSONObject() { dict["delegable"] = v }
        if let v = agentScheduled.toJSONObject() { dict["agentScheduled"] = v }
        if let v = isMilestone.toJSONObject() { dict["isMilestone"] = v }
        if let v = tagIds.toJSONObject() { dict["tagIds"] = v }
        if let v = outcomeId.toJSONObject() { dict["outcomeId"] = v }
        if let v = sortOrder.toJSONObject() { dict["sortOrder"] = v }
        return dict
    }

    private enum CodingKeys: String, CodingKey {
        case expectedUpdatedAt
        case title
        case notes
        case listId
        case parentId
        case status
        case priority
        case pinned
        case estimateMinutes
        case dueAt
        case dueYmd
        case startAt
        case isAllDay
        case timezone
        case recurrence
        case recurrenceKind
        case reminderMode
        case reminderOffsetMinutes
        case reminderAt
        case delegable
        case agentScheduled
        case isMilestone
        case tagIds
        case outcomeId
        case sortOrder
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(expectedUpdatedAt, forKey: .expectedUpdatedAt)
        try container.encodePatch(title, forKey: .title)
        try container.encodePatch(notes, forKey: .notes)
        try container.encodePatch(listId, forKey: .listId)
        try container.encodePatch(parentId, forKey: .parentId)
        try container.encodePatch(status, forKey: .status)
        try container.encodePatch(priority, forKey: .priority)
        try container.encodePatch(pinned, forKey: .pinned)
        try container.encodePatch(estimateMinutes, forKey: .estimateMinutes)
        try container.encodePatch(dueAt, forKey: .dueAt)
        try container.encodePatch(dueYmd, forKey: .dueYmd)
        try container.encodePatch(startAt, forKey: .startAt)
        try container.encodePatch(isAllDay, forKey: .isAllDay)
        try container.encodePatch(timezone, forKey: .timezone)
        try container.encodePatch(recurrence, forKey: .recurrence)
        try container.encodePatch(recurrenceKind, forKey: .recurrenceKind)
        try container.encodePatch(reminderMode, forKey: .reminderMode)
        try container.encodePatch(reminderOffsetMinutes, forKey: .reminderOffsetMinutes)
        try container.encodePatch(reminderAt, forKey: .reminderAt)
        try container.encodePatch(delegable, forKey: .delegable)
        try container.encodePatch(agentScheduled, forKey: .agentScheduled)
        try container.encodePatch(isMilestone, forKey: .isMilestone)
        try container.encodePatch(tagIds, forKey: .tagIds)
        try container.encodePatch(outcomeId, forKey: .outcomeId)
        try container.encodePatch(sortOrder, forKey: .sortOrder)
    }
}

// MARK: - InboxPatch

struct InboxPatch: Encodable, Equatable, Sendable {
    var title: PatchField<String>
    var status: PatchField<String>
    var markdown: PatchField<String>
    var extractedText: PatchField<String>
    var extractedHtml: PatchField<String>
    var excerpt: PatchField<String>
    var byline: PatchField<String>
    var siteName: PatchField<String>
    var note: PatchField<String>
    var readAt: PatchField<String>
    var archivedAt: PatchField<String>
    var tagIds: PatchField<[String]>
    var outcomeId: PatchField<String>
    var clearContentJson: Bool

    init(
        title: PatchField<String> = .unchanged,
        status: PatchField<String> = .unchanged,
        markdown: PatchField<String> = .unchanged,
        extractedText: PatchField<String> = .unchanged,
        extractedHtml: PatchField<String> = .unchanged,
        excerpt: PatchField<String> = .unchanged,
        byline: PatchField<String> = .unchanged,
        siteName: PatchField<String> = .unchanged,
        note: PatchField<String> = .unchanged,
        readAt: PatchField<String> = .unchanged,
        archivedAt: PatchField<String> = .unchanged,
        tagIds: PatchField<[String]> = .unchanged,
        outcomeId: PatchField<String> = .unchanged,
        clearContentJson: Bool = false
    ) {
        self.title = title
        self.status = status
        self.markdown = markdown
        self.extractedText = extractedText
        self.extractedHtml = extractedHtml
        self.excerpt = excerpt
        self.byline = byline
        self.siteName = siteName
        self.note = note
        self.readAt = readAt
        self.archivedAt = archivedAt
        self.tagIds = tagIds
        self.outcomeId = outcomeId
        self.clearContentJson = clearContentJson
    }

    init(from dictionary: [String: Any]) {
        self.title = PatchDictionaryBridge.string(dictionary["title"])
        self.status = PatchDictionaryBridge.string(dictionary["status"])
        self.markdown = PatchDictionaryBridge.string(dictionary["markdown"])
        self.extractedText = PatchDictionaryBridge.string(dictionary["extractedText"])
        self.extractedHtml = PatchDictionaryBridge.string(dictionary["extractedHtml"])
        self.excerpt = PatchDictionaryBridge.string(dictionary["excerpt"])
        self.byline = PatchDictionaryBridge.string(dictionary["byline"])
        self.siteName = PatchDictionaryBridge.string(dictionary["siteName"])
        self.note = PatchDictionaryBridge.string(dictionary["note"])
        self.readAt = PatchDictionaryBridge.string(dictionary["readAt"])
        self.archivedAt = PatchDictionaryBridge.string(dictionary["archivedAt"])
        self.tagIds = PatchDictionaryBridge.stringArray(dictionary["tagIds"])
        self.outcomeId = PatchDictionaryBridge.string(dictionary["outcomeId"])
        self.clearContentJson = dictionary["contentJson"] is NSNull
    }

    var isEmpty: Bool {
        !title.isChanged
            && !status.isChanged
            && !markdown.isChanged
            && !extractedText.isChanged
            && !extractedHtml.isChanged
            && !excerpt.isChanged
            && !byline.isChanged
            && !siteName.isChanged
            && !note.isChanged
            && !readAt.isChanged
            && !archivedAt.isChanged
            && !tagIds.isChanged
            && !outcomeId.isChanged
            && !clearContentJson
    }

    var jsonDictionary: [String: Any] {
        var dict: [String: Any] = [:]
        if let v = title.toJSONObject() { dict["title"] = v }
        if let v = status.toJSONObject() { dict["status"] = v }
        if let v = markdown.toJSONObject() { dict["markdown"] = v }
        if let v = extractedText.toJSONObject() { dict["extractedText"] = v }
        if let v = extractedHtml.toJSONObject() { dict["extractedHtml"] = v }
        if let v = excerpt.toJSONObject() { dict["excerpt"] = v }
        if let v = byline.toJSONObject() { dict["byline"] = v }
        if let v = siteName.toJSONObject() { dict["siteName"] = v }
        if let v = note.toJSONObject() { dict["note"] = v }
        if let v = readAt.toJSONObject() { dict["readAt"] = v }
        if let v = archivedAt.toJSONObject() { dict["archivedAt"] = v }
        if let v = tagIds.toJSONObject() { dict["tagIds"] = v }
        if let v = outcomeId.toJSONObject() { dict["outcomeId"] = v }
        if clearContentJson { dict["contentJson"] = NSNull() }
        return dict
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case status
        case markdown
        case extractedText
        case extractedHtml
        case contentJson
        case excerpt
        case byline
        case siteName
        case note
        case readAt
        case archivedAt
        case tagIds
        case outcomeId
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePatch(title, forKey: .title)
        try container.encodePatch(status, forKey: .status)
        try container.encodePatch(markdown, forKey: .markdown)
        try container.encodePatch(extractedText, forKey: .extractedText)
        try container.encodePatch(extractedHtml, forKey: .extractedHtml)
        if clearContentJson {
            try container.encodeNil(forKey: .contentJson)
        }
        try container.encodePatch(excerpt, forKey: .excerpt)
        try container.encodePatch(byline, forKey: .byline)
        try container.encodePatch(siteName, forKey: .siteName)
        try container.encodePatch(note, forKey: .note)
        try container.encodePatch(readAt, forKey: .readAt)
        try container.encodePatch(archivedAt, forKey: .archivedAt)
        try container.encodePatch(tagIds, forKey: .tagIds)
        try container.encodePatch(outcomeId, forKey: .outcomeId)
    }
}

// MARK: - NotificationPrefsPatch

/// Strongly typed `PATCH /api/v1/auth/me` payload matching `updateMeInputSchema`
/// and nested `patchNotificationPrefsSchema` in `packages/dto`.
struct NotificationPrefsPatch: Encodable, Equatable, Sendable {
    // Top-level user profile preferences
    var displayName: PatchField<String>
    var avatarAttachmentId: PatchField<String>
    var timezone: PatchField<String>
    var locale: PatchField<String>
    var themePreference: PatchField<String>
    var weekStartsOn: PatchField<Int>
    var dailyModelCallLimit: PatchField<Int>
    var convertArchiveOnComplete: PatchField<Bool>

    // Nested `notifications` preferences
    var taskRemind: PatchField<Bool>
    var taskDue: PatchField<Bool>
    var agentInsights: PatchField<Bool>
    var dayRemind: PatchField<Bool>
    var morningBrief: PatchField<Bool>
    var morningBriefTime: PatchField<String>
    var meetingPrep: PatchField<Bool>
    var weeklyObserve: PatchField<Bool>
    var agentErrand: PatchField<Bool>
    var scheduleSuggest: PatchField<Bool>
    var workHoursStart: PatchField<String>
    var workHoursEnd: PatchField<String>
    var scheduleDayCapMinutes: PatchField<Int>
    var quietHoursStart: PatchField<String>
    var quietHoursEnd: PatchField<String>
    var allDayNotifyTime: PatchField<String>

    init(
        displayName: PatchField<String> = .unchanged,
        avatarAttachmentId: PatchField<String> = .unchanged,
        timezone: PatchField<String> = .unchanged,
        locale: PatchField<String> = .unchanged,
        themePreference: PatchField<String> = .unchanged,
        weekStartsOn: PatchField<Int> = .unchanged,
        dailyModelCallLimit: PatchField<Int> = .unchanged,
        convertArchiveOnComplete: PatchField<Bool> = .unchanged,
        taskRemind: PatchField<Bool> = .unchanged,
        taskDue: PatchField<Bool> = .unchanged,
        agentInsights: PatchField<Bool> = .unchanged,
        dayRemind: PatchField<Bool> = .unchanged,
        morningBrief: PatchField<Bool> = .unchanged,
        morningBriefTime: PatchField<String> = .unchanged,
        meetingPrep: PatchField<Bool> = .unchanged,
        weeklyObserve: PatchField<Bool> = .unchanged,
        agentErrand: PatchField<Bool> = .unchanged,
        scheduleSuggest: PatchField<Bool> = .unchanged,
        workHoursStart: PatchField<String> = .unchanged,
        workHoursEnd: PatchField<String> = .unchanged,
        scheduleDayCapMinutes: PatchField<Int> = .unchanged,
        quietHoursStart: PatchField<String> = .unchanged,
        quietHoursEnd: PatchField<String> = .unchanged,
        allDayNotifyTime: PatchField<String> = .unchanged
    ) {
        self.displayName = displayName
        self.avatarAttachmentId = avatarAttachmentId
        self.timezone = timezone
        self.locale = locale
        self.themePreference = themePreference
        self.weekStartsOn = weekStartsOn
        self.dailyModelCallLimit = dailyModelCallLimit
        self.convertArchiveOnComplete = convertArchiveOnComplete
        self.taskRemind = taskRemind
        self.taskDue = taskDue
        self.agentInsights = agentInsights
        self.dayRemind = dayRemind
        self.morningBrief = morningBrief
        self.morningBriefTime = morningBriefTime
        self.meetingPrep = meetingPrep
        self.weeklyObserve = weeklyObserve
        self.agentErrand = agentErrand
        self.scheduleSuggest = scheduleSuggest
        self.workHoursStart = workHoursStart
        self.workHoursEnd = workHoursEnd
        self.scheduleDayCapMinutes = scheduleDayCapMinutes
        self.quietHoursStart = quietHoursStart
        self.quietHoursEnd = quietHoursEnd
        self.allDayNotifyTime = allDayNotifyTime
    }

    init(from dictionary: [String: Any]) {
        let notif = (dictionary["notifications"] as? [String: Any]) ?? dictionary
        self.displayName = PatchDictionaryBridge.string(dictionary["displayName"])
        self.avatarAttachmentId = PatchDictionaryBridge.string(dictionary["avatarAttachmentId"])
        self.timezone = PatchDictionaryBridge.string(dictionary["timezone"])
        self.locale = PatchDictionaryBridge.string(dictionary["locale"])
        self.themePreference = PatchDictionaryBridge.string(dictionary["themePreference"])
        self.weekStartsOn = PatchDictionaryBridge.int(dictionary["weekStartsOn"])
        self.dailyModelCallLimit = PatchDictionaryBridge.int(dictionary["dailyModelCallLimit"])
        self.convertArchiveOnComplete = PatchDictionaryBridge.bool(dictionary["convertArchiveOnComplete"])

        self.taskRemind = PatchDictionaryBridge.bool(notif["taskRemind"])
        self.taskDue = PatchDictionaryBridge.bool(notif["taskDue"])
        self.agentInsights = PatchDictionaryBridge.bool(notif["agentInsights"])
        self.dayRemind = PatchDictionaryBridge.bool(notif["dayRemind"])
        self.morningBrief = PatchDictionaryBridge.bool(notif["morningBrief"])
        self.morningBriefTime = PatchDictionaryBridge.string(notif["morningBriefTime"])
        self.meetingPrep = PatchDictionaryBridge.bool(notif["meetingPrep"])
        self.weeklyObserve = PatchDictionaryBridge.bool(notif["weeklyObserve"])
        self.agentErrand = PatchDictionaryBridge.bool(notif["agentErrand"])
        self.scheduleSuggest = PatchDictionaryBridge.bool(notif["scheduleSuggest"])
        self.workHoursStart = PatchDictionaryBridge.string(notif["workHoursStart"])
        self.workHoursEnd = PatchDictionaryBridge.string(notif["workHoursEnd"])
        self.scheduleDayCapMinutes = PatchDictionaryBridge.int(notif["scheduleDayCapMinutes"])
        self.quietHoursStart = PatchDictionaryBridge.string(notif["quietHoursStart"])
        self.quietHoursEnd = PatchDictionaryBridge.string(notif["quietHoursEnd"])
        self.allDayNotifyTime = PatchDictionaryBridge.string(notif["allDayNotifyTime"])
    }

    var hasNotificationChanges: Bool {
        taskRemind.isChanged
            || taskDue.isChanged
            || agentInsights.isChanged
            || dayRemind.isChanged
            || morningBrief.isChanged
            || morningBriefTime.isChanged
            || meetingPrep.isChanged
            || weeklyObserve.isChanged
            || agentErrand.isChanged
            || scheduleSuggest.isChanged
            || workHoursStart.isChanged
            || workHoursEnd.isChanged
            || scheduleDayCapMinutes.isChanged
            || quietHoursStart.isChanged
            || quietHoursEnd.isChanged
            || allDayNotifyTime.isChanged
    }

    var isEmpty: Bool {
        !displayName.isChanged
            && !avatarAttachmentId.isChanged
            && !timezone.isChanged
            && !locale.isChanged
            && !themePreference.isChanged
            && !weekStartsOn.isChanged
            && !dailyModelCallLimit.isChanged
            && !convertArchiveOnComplete.isChanged
            && !hasNotificationChanges
    }

    var notificationsJSONDictionary: [String: Any] {
        var dict: [String: Any] = [:]
        if let v = taskRemind.toJSONObject() { dict["taskRemind"] = v }
        if let v = taskDue.toJSONObject() { dict["taskDue"] = v }
        if let v = agentInsights.toJSONObject() { dict["agentInsights"] = v }
        if let v = dayRemind.toJSONObject() { dict["dayRemind"] = v }
        if let v = morningBrief.toJSONObject() { dict["morningBrief"] = v }
        if let v = morningBriefTime.toJSONObject() { dict["morningBriefTime"] = v }
        if let v = meetingPrep.toJSONObject() { dict["meetingPrep"] = v }
        if let v = weeklyObserve.toJSONObject() { dict["weeklyObserve"] = v }
        if let v = agentErrand.toJSONObject() { dict["agentErrand"] = v }
        if let v = scheduleSuggest.toJSONObject() { dict["scheduleSuggest"] = v }
        if let v = workHoursStart.toJSONObject() { dict["workHoursStart"] = v }
        if let v = workHoursEnd.toJSONObject() { dict["workHoursEnd"] = v }
        if let v = scheduleDayCapMinutes.toJSONObject() { dict["scheduleDayCapMinutes"] = v }
        if let v = quietHoursStart.toJSONObject() { dict["quietHoursStart"] = v }
        if let v = quietHoursEnd.toJSONObject() { dict["quietHoursEnd"] = v }
        if let v = allDayNotifyTime.toJSONObject() { dict["allDayNotifyTime"] = v }
        return dict
    }

    var jsonDictionary: [String: Any] {
        var dict: [String: Any] = [:]
        if let v = displayName.toJSONObject() { dict["displayName"] = v }
        if let v = avatarAttachmentId.toJSONObject() { dict["avatarAttachmentId"] = v }
        if let v = timezone.toJSONObject() { dict["timezone"] = v }
        if let v = locale.toJSONObject() { dict["locale"] = v }
        if let v = themePreference.toJSONObject() { dict["themePreference"] = v }
        if let v = weekStartsOn.toJSONObject() { dict["weekStartsOn"] = v }
        if let v = dailyModelCallLimit.toJSONObject() { dict["dailyModelCallLimit"] = v }
        if let v = convertArchiveOnComplete.toJSONObject() { dict["convertArchiveOnComplete"] = v }
        let notif = notificationsJSONDictionary
        if !notif.isEmpty {
            dict["notifications"] = notif
        }
        return dict
    }

    private enum CodingKeys: String, CodingKey {
        case displayName
        case avatarAttachmentId
        case timezone
        case locale
        case themePreference
        case weekStartsOn
        case dailyModelCallLimit
        case convertArchiveOnComplete
        case notifications
    }

    private enum NotificationCodingKeys: String, CodingKey {
        case taskRemind
        case taskDue
        case agentInsights
        case dayRemind
        case morningBrief
        case morningBriefTime
        case meetingPrep
        case weeklyObserve
        case agentErrand
        case scheduleSuggest
        case workHoursStart
        case workHoursEnd
        case scheduleDayCapMinutes
        case quietHoursStart
        case quietHoursEnd
        case allDayNotifyTime
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodePatch(displayName, forKey: .displayName)
        try container.encodePatch(avatarAttachmentId, forKey: .avatarAttachmentId)
        try container.encodePatch(timezone, forKey: .timezone)
        try container.encodePatch(locale, forKey: .locale)
        try container.encodePatch(themePreference, forKey: .themePreference)
        try container.encodePatch(weekStartsOn, forKey: .weekStartsOn)
        try container.encodePatch(dailyModelCallLimit, forKey: .dailyModelCallLimit)
        try container.encodePatch(convertArchiveOnComplete, forKey: .convertArchiveOnComplete)
        if hasNotificationChanges {
            var notif = container.nestedContainer(keyedBy: NotificationCodingKeys.self, forKey: .notifications)
            try notif.encodePatch(taskRemind, forKey: .taskRemind)
            try notif.encodePatch(taskDue, forKey: .taskDue)
            try notif.encodePatch(agentInsights, forKey: .agentInsights)
            try notif.encodePatch(dayRemind, forKey: .dayRemind)
            try notif.encodePatch(morningBrief, forKey: .morningBrief)
            try notif.encodePatch(morningBriefTime, forKey: .morningBriefTime)
            try notif.encodePatch(meetingPrep, forKey: .meetingPrep)
            try notif.encodePatch(weeklyObserve, forKey: .weeklyObserve)
            try notif.encodePatch(agentErrand, forKey: .agentErrand)
            try notif.encodePatch(scheduleSuggest, forKey: .scheduleSuggest)
            try notif.encodePatch(workHoursStart, forKey: .workHoursStart)
            try notif.encodePatch(workHoursEnd, forKey: .workHoursEnd)
            try notif.encodePatch(scheduleDayCapMinutes, forKey: .scheduleDayCapMinutes)
            try notif.encodePatch(quietHoursStart, forKey: .quietHoursStart)
            try notif.encodePatch(quietHoursEnd, forKey: .quietHoursEnd)
            try notif.encodePatch(allDayNotifyTime, forKey: .allDayNotifyTime)
        }
    }
}

// MARK: - Typed VitalAPI Overloads

extension VitalAPI {
    func updateTask(
        id: String,
        patch: TaskPatch,
        expectedUpdatedAt: String? = nil
    ) async throws -> VitalTask {
        var payload = patch
        if let expectedUpdatedAt {
            payload.expectedUpdatedAt = expectedUpdatedAt
        }
        return try await requestEncodable(
            method: "PATCH",
            path: "/api/v1/tasks/\(try Self.pathSegment(id))",
            body: payload
        )
    }

    func updateInboxItem(
        id: String,
        patch: InboxPatch
    ) async throws -> InboxItem {
        try await requestEncodable(
            method: "PATCH",
            path: "/api/v1/inbox/\(try Self.pathSegment(id))",
            body: patch
        )
    }

    func updateUserPreferences(
        _ patch: NotificationPrefsPatch
    ) async throws -> UserProfile {
        try await requestEncodable(
            method: "PATCH",
            path: "/api/v1/auth/me",
            body: patch
        )
    }
}
