import Foundation

// MARK: - Auth & User

struct StoredSession: Codable, Equatable {
    var origin: String
    var accessToken: String
    var refreshToken: String
    var user: UserProfile
}

struct AuthTokens: Codable, Equatable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int
}

struct AuthResponse: Codable, Equatable {
    let user: UserProfile
    let tokens: AuthTokens
}

struct OidcStatusResponse: Codable, Equatable {
    let enabled: Bool
}

struct QrLoginTicket: Codable, Equatable {
    let id: String
    let secret: String
    let expiresAt: String

    var qrPayload: String {
        "vital-login:1:\(id):\(secret)"
    }
}

struct QrLoginPollResponse: Codable, Equatable {
    let status: String
    let user: UserProfile?
    let tokens: AuthTokens?
}

/// Matches `packages/dto/src/notifications.ts` (`notificationPrefsSchema`).
struct NotificationPrefs: Codable, Equatable {
    var taskRemind: Bool?
    var taskDue: Bool?
    var agentInsights: Bool?
    var dayRemind: Bool?
    var morningBrief: Bool?
    var morningBriefTime: String?
    var meetingPrep: Bool?
    var weeklyObserve: Bool?
    var agentErrand: Bool?
    var scheduleSuggest: Bool?
    var workHoursStart: String?
    var workHoursEnd: String?
    var scheduleDayCapMinutes: Int?
    var quietHoursStart: String?
    var quietHoursEnd: String?
    var allDayNotifyTime: String?
}

struct UserProfile: Codable, Equatable, Identifiable {
    let id: String
    let email: String
    var displayName: String
    var avatarUrl: String?
    var timezone: String
    var locale: String
    var themePreference: String
    var weekStartsOn: Int
    var convertArchiveOnComplete: Bool?
    var notifications: NotificationPrefs?
    var createdAt: String?
    var updatedAt: String?

    init(
        id: String,
        email: String,
        displayName: String,
        avatarUrl: String? = nil,
        timezone: String = TimeZone.current.identifier,
        locale: String = "zh-CN",
        themePreference: String = "system",
        weekStartsOn: Int = 1,
        convertArchiveOnComplete: Bool? = nil,
        notifications: NotificationPrefs? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.email = email
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.timezone = timezone
        self.locale = locale
        self.themePreference = themePreference
        self.weekStartsOn = weekStartsOn
        self.convertArchiveOnComplete = convertArchiveOnComplete
        self.notifications = notifications
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Lists & Tags

enum SmartListId: String, CaseIterable, Identifiable {
    case today = "smart:today"
    case inbox = "smart:inbox"
    case upcoming = "smart:upcoming"
    case someday = "smart:someday"
    case done = "smart:done"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今天"
        case .inbox: return "收集清单"
        case .upcoming: return "最近 7 天"
        case .someday: return "无日期"
        case .done: return "已完成"
        }
    }

    var systemImage: String {
        switch self {
        case .today: return "sun.max"
        case .inbox: return "tray"
        case .upcoming: return "calendar"
        case .someday: return "clock"
        case .done: return "checkmark.circle"
        }
    }
}

struct VitalList: Codable, Equatable, Identifiable {
    let id: String
    let kind: String
    var name: String
    var color: String?
    var icon: String?
    var parentId: String?
    var sortOrder: Int
    var pinned: Bool
    var isArchived: Bool
    var createdAt: String?
    var updatedAt: String?
}

struct ListCollection: Codable, Equatable {
    let items: [VitalList]
}

struct VitalTag: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var color: String?
    var createdAt: String?
}

struct TagCollection: Codable, Equatable {
    let items: [VitalTag]
}

// MARK: - Tasks

enum TaskStatus: String, Codable, CaseIterable, Identifiable {
    case todo
    case doing
    case done
    case canceled

    var id: String { rawValue }

    var label: String {
        switch self {
        case .todo: return "待办"
        case .doing: return "进行中"
        case .done: return "已完成"
        case .canceled: return "已取消"
        }
    }
}

struct VitalTask: Codable, Equatable, Identifiable {
    let id: String
    var listId: String
    var parentId: String?
    var outcomeId: String?
    var title: String
    var notes: String
    var status: TaskStatus
    var priority: Int
    var pinned: Bool
    var estimateMinutes: Int?
    var deferCount: Int?
    var delegable: Bool?
    var habitId: String?
    var habitSeq: Int?
    var calendarKey: String?
    var agentScheduled: Bool?
    var isMilestone: Bool?
    var dueAt: String?
    var startAt: String?
    var reminderMode: String?
    var reminderOffsetMinutes: Int?
    var reminderAt: String?
    var isAllDay: Bool
    var timezone: String
    var recurrence: String?
    var recurrenceKind: String?
    var recurrenceDtstart: String?
    var completedAt: String?
    var completionId: String?
    var sortOrder: Int
    var tagIds: [String]
    var deletedAt: String?
    var createdAt: String
    var updatedAt: String
}

struct TaskCollection: Codable, Equatable {
    let items: [VitalTask]
    let nextCursor: String?
}

struct TaskCounts: Codable, Equatable {
    let counts: [String: Int]
}

struct CompleteTaskResponse: Codable, Equatable {
    struct UndoInfo: Codable, Equatable {
        let completionId: String
    }
    let task: VitalTask
    let undo: UndoInfo
}

// MARK: - Calendar & Device Calendar Sync

struct CalendarInstance: Codable, Equatable, Identifiable {
    let taskId: String
    let listId: String
    let title: String
    let occurrenceAt: String
    let endsAt: String?
    let habitId: String?
    let calendarKey: String?
    let isAllDay: Bool
    let status: TaskStatus
    let priority: Int
    let pinned: Bool

    var id: String { "\(taskId)|\(occurrenceAt)" }
}

struct CalendarResponse: Codable, Equatable {
    let instances: [CalendarInstance]
}

struct DeviceCalendarEventPayload: Codable, Equatable {
    let key: String
    let title: String
    let start: String
    let end: String?
    let allDay: Bool
}

struct DeviceCalendarSyncPayload: Codable, Equatable {
    let source: String
    let installationId: String
    let windowStart: String
    let windowEnd: String
    let events: [DeviceCalendarEventPayload]
}

struct DeviceCalendarSyncResult: Codable, Equatable {
    let created: Int
    let updated: Int
    let removed: Int
}

// MARK: - Today & Outcomes (Threads)

struct UpcomingDaySummary: Codable, Equatable {
    let id: String?
    let title: String?
    let name: String?
    let date: String?
    let daysUntil: Int?
}

struct TodayPulse: Codable, Equatable {
    var inboxPending: Int
    let reportStreak: Int
    let todayReportId: String?
    let upcomingDay: UpcomingDaySummary?
}

struct NowRecommendation: Codable, Equatable, Identifiable {
    let taskId: String
    let title: String
    let estimateMinutes: Int?
    let outcomeId: String?
    let dueAt: String?
    let dueSoon: Bool

    var id: String { taskId }
}

struct TodayNow: Codable, Equatable {
    let continuousMinutes: Int
    let quiet: Bool
    let recommendations: [NowRecommendation]
    let reason: String
}

struct VitalOutcome: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var status: String
    var createdBy: String?
    var ruleSignal: String?
    var ruleNextStep: String?
    var agentHeadline: String?
    var agentSuggestion: String?
    var agentState: String?
    var agentUpdatedAt: String?
    var lastActivityAt: String?
    var sortOrder: Int?
    var openTaskCount: Int
    var completedLast7d: Int
    var materialCount: Int
    var milestoneDone: Int?
    var milestoneTotal: Int?
}

struct OutcomeMaterial: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let excerpt: String?
    let siteName: String?
    let source: String
    let status: String
    let capturedAt: String
}

struct OutcomeDetail: Codable, Equatable {
    let outcome: VitalOutcome
    let tasks: [VitalTask]
    let habits: [VitalHabit]
    let materials: [OutcomeMaterial]
}

struct TodayDashboard: Codable, Equatable {
    let outcomes: [VitalOutcome]
    let tasks: [VitalTask]
    let nextCursor: String?
    let taskTotal: Int?
    let doneTodayCount: Int?
    let pulse: TodayPulse
    let now: TodayNow
    let generatedAt: String
}

// MARK: - Inbox

enum InboxFilterStatus: String, CaseIterable, Identifiable {
    case all
    case unread
    case later
    case archived
    case converted

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .unread: return "未读"
        case .later: return "稍后读"
        case .archived: return "已归档"
        case .converted: return "已转待办"
        }
    }

    var queryValue: String? {
        self == .all ? nil : rawValue
    }
}

struct InboxAsset: Codable, Equatable, Identifiable {
    let id: String
    let attachmentId: String
    let mime: String
    let url: String?
    let originalSrc: String
    let sortOrder: Int
}

struct InboxItem: Codable, Equatable, Identifiable {
    let id: String
    var title: String
    var outcomeId: String?
    var originalUrl: String?
    var canonicalUrl: String?
    var extractedText: String?
    var excerpt: String?
    var byline: String?
    var siteName: String?
    var status: String
    var source: String
    var capturedAt: String
    var readAt: String?
    var convertedTaskId: String?
    var tagIds: [String]
    var assets: [InboxAsset]?
    var deletedAt: String?
    var createdAt: String
    var updatedAt: String

    /// Never retain a full article in the sidebar after visiting a row.
    var listSummary: InboxItem {
        var summary = self
        summary.extractedText = nil
        return summary
    }
}

struct InboxCollection: Codable, Equatable {
    let items: [InboxItem]
    let nextCursor: String?
}

struct InboxMarkdownResponse: Codable, Equatable {
    let markdown: String
}

struct InboxExtractPreview: Codable, Equatable {
    let title: String
    let originalUrl: String?
    let extractedText: String?
    let excerpt: String?
    let byline: String?
    let siteName: String?
}

struct ConvertInboxResponse: Codable, Equatable {
    let inbox: InboxItem
    let task: VitalTask
}

// MARK: - Habits

struct VitalHabit: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var kind: String // "daily" | "count"
    var targetCount: Int?
    var windowStart: String?
    var windowEnd: String?
    var active: Bool
    var createdBy: String?
    var sortOrder: Int
    var outcomeId: String?
    var createdAt: String?
    var updatedAt: String?
    var todayDone: Int
    var todayTotal: Int

    var effectiveTarget: Int {
        kind == "count" ? max(1, targetCount ?? 1) : 1
    }
}

struct HabitCheckinDay: Codable, Equatable {
    let date: String
    let done: Int
}

struct HabitCheckin: Codable, Equatable, Identifiable {
    let habitId: String
    let days: [HabitCheckinDay]
    var id: String { habitId }
}

struct HabitCheckinsResponse: Codable, Equatable {
    let items: [HabitCheckin]
}

// MARK: - Energy

struct EnergyLog: Codable, Equatable, Identifiable {
    let id: String
    let energy: Int
    let mood: String?
    let note: String?
    let loggedAt: String
    let createdAt: String
}

struct EnergyLogList: Codable, Equatable {
    let items: [EnergyLog]
}

// MARK: - Reports

enum ReportPeriodType: String, Codable, CaseIterable, Identifiable {
    case daily
    case weekly
    case monthly
    case yearly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .daily: return "日复盘"
        case .weekly: return "周复盘"
        case .monthly: return "月复盘"
        case .yearly: return "年复盘"
        }
    }
}

struct ReportListItem: Codable, Equatable, Identifiable {
    let id: String
    let type: ReportPeriodType
    let periodStart: String
    let periodEnd: String
    var title: String
    var revision: Int
    var snapshotAt: String?
    var createdAt: String
    var updatedAt: String
}

struct ReportCollection: Codable, Equatable {
    let items: [ReportListItem]
    let nextCursor: String?
}

struct ReportTaskEmbed: Codable, Equatable {
    let id: String
    let title: String
    let status: TaskStatus
    let deletedAt: String?
}

struct ReportInboxEmbed: Codable, Equatable {
    let id: String
    let title: String
    let status: String
    let deletedAt: String?
}

struct ReportEmbeds: Codable, Equatable {
    let tasks: [String: ReportTaskEmbed]
    let inbox: [String: ReportInboxEmbed]
}

struct VitalReport: Codable, Equatable, Identifiable {
    let id: String
    let type: ReportPeriodType
    let periodStart: String
    let periodEnd: String
    var title: String
    var revision: Int
    var snapshotAt: String?
    var createdAt: String
    var updatedAt: String
    var bodyMd: String
    var embeds: ReportEmbeds?
}

struct ReportHeatCell: Codable, Equatable, Identifiable {
    let date: String
    let completed: Int
    let wrote: Bool
    var id: String { date }
}

struct ReportOverviewTotals: Codable, Equatable {
    let completed: Int
    let wrote: Int
    let carried: Int
    let captured: Int
    let completedDelta: Int
    let wroteDelta: Int
}

struct ReportPeriodRef: Codable, Equatable {
    let start: String
    let end: String
    let label: String
}

struct ReportOverview: Codable, Equatable {
    struct Streaks: Codable, Equatable {
        let completedDays: Int
        let wroteDays: Int
    }
    let type: ReportPeriodType
    let period: ReportPeriodRef
    let totals: ReportOverviewTotals
    let streaks: Streaks
    let heatmap: [ReportHeatCell]
    let heatmapGrain: String
}

struct ReportGenerateTrigger: Codable, Equatable {
    let status: String
    let jobId: String?
}

struct ReportReviewTask: Codable, Equatable, Identifiable {
    let taskId: String
    let title: String
    let priority: Int
    let status: TaskStatus
    let dueAt: String?
    let completedAt: String?
    let completionId: String?
    let listId: String
    var id: String { completionId ?? taskId }
}

struct ReportCarriedTask: Codable, Equatable, Identifiable {
    let taskId: String
    let title: String
    let priority: Int
    let dueAt: String?
    let listId: String
    let status: TaskStatus
    let completedAt: String?
    let completionId: String?
    let deleted: Bool
    var id: String { taskId }
}

struct ReportReviewInbox: Codable, Equatable, Identifiable {
    let inboxId: String
    let title: String
    let status: String
    let capturedAt: String
    var id: String { inboxId }
}

struct ReviewHabitProgress: Codable, Equatable, Identifiable {
    let habitId: String
    let title: String
    let done: Int
    let target: Int?
    var id: String { habitId }
}

struct ReportReview: Codable, Equatable {
    let reportId: String
    let type: ReportPeriodType
    let periodStart: String
    let periodEnd: String
    let completed: [ReportReviewTask]
    let carried: [ReportCarriedTask]
    let captured: [ReportReviewInbox]
    let habitProgress: [ReviewHabitProgress]
}

// MARK: - Uploads

struct UploadedPartInfo: Codable, Equatable {
    let partNumber: Int
    let size: Int
    let etag: String
}

struct UploadInitResponse: Codable, Equatable {
    let id: String
    let uploadId: String
    let partSize: Int
    let totalParts: Int
    let parts: [UploadedPartInfo]
}

struct PartPresignResponse: Codable, Equatable {
    let url: String
    let expiresIn: Int
}

struct UploadCompleteResponse: Codable, Equatable {
    let id: String
    let status: String
    let mime: String
    let size: Int
    let ownerType: String
}

struct UploadUrlResponse: Codable, Equatable {
    let url: String
    let expiresIn: Int
}

// MARK: - Calendar Source Filter

struct CalendarSourceInfo: Equatable, Identifiable {
    let id: String
    let title: String
    let sourceTitle: String
    let isSubscribed: Bool
}

// MARK: - Offline Write Queue

struct OfflineOperation: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case createTask
        case completeTask
        case uncompleteTask
        case tickHabit
        case createInbox
    }
    let id: String
    let kind: Kind
    let targetId: String?
    var payload: [String: String]
    let createdAt: Date
    var attempts: Int
    var lastError: String?
    var label: String?

    // Optional for queues persisted before permanent failures were retained.
    var requiresReview: Bool?

    var displayKindLabel: String {
        switch kind {
        case .createTask: return "新建任务"
        case .completeTask: return "完成任务"
        case .uncompleteTask: return "撤销完成"
        case .tickHabit: return "习惯打卡"
        case .createInbox: return "快速收集"
        }
    }

    var displaySummary: String {
        let detail = label
            ?? payload["title"]
            ?? payload["url"]
            ?? payload["body"]
            ?? targetId.map { "#\($0.prefix(8))" }
            ?? ""
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? displayKindLabel : "\(displayKindLabel)：\(trimmed)"
    }

    init(
        id: String = UUID().uuidString,
        kind: Kind,
        targetId: String? = nil,
        payload: [String: String] = [:],
        createdAt: Date = Date(),
        attempts: Int = 0,
        lastError: String? = nil,
        label: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.targetId = targetId
        self.payload = payload
        self.createdAt = createdAt
        self.attempts = attempts
        self.lastError = lastError
        self.label = label
    }
}

enum QuickTaskCreateResult {
    case created(VitalTask)
    case queuedOffline
    case failed
}

// MARK: - Search

struct SearchResultTask: Codable, Equatable, Identifiable {
    let id: String
    let listId: String
    let title: String
    let status: String
}

struct SearchResultOutcome: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let status: String
}

struct SearchResultInbox: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let excerpt: String?
}

struct SearchResults: Codable, Equatable {
    let tasks: [SearchResultTask]
    let outcomes: [SearchResultOutcome]
    let inbox: [SearchResultInbox]
}

struct SearchHit: Codable, Equatable, Identifiable {
    let type: String // "task" | "inbox" | "report"
    let task: VitalTask?
    let inbox: InboxItem?
    let report: ReportListItem?

    var id: String {
        if let t = task { return "task:\(t.id)" }
        if let i = inbox { return "inbox:\(i.id)" }
        if let r = report { return "report:\(r.id)" }
        return UUID().uuidString
    }
}

struct SearchResponse: Codable, Equatable {
    let items: [SearchHit]
    let nextCursor: String?
}

// MARK: - Sync & Notifications

struct SyncHead: Codable, Equatable {
    let tasksMaxUpdatedAt: String?
    let inboxMaxUpdatedAt: String?
    let reportsMaxUpdatedAt: String?
    let revision: Int
}

struct SyncChanges: Codable, Equatable {
    let serverTime: String
    let head: SyncHead
    let tasks: [VitalTask]
    let inbox: [InboxItem]
    let reports: [ReportListItem]
    let truncated: Bool
    let nextSince: String
}

struct StickyAlertItem: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let body: String
    let url: String
    let receivedAt: Date

    init(id: String, title: String, body: String, url: String, receivedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.body = body
        self.url = url
        self.receivedAt = receivedAt
    }
}

// MARK: - Drafts

struct TaskDraft: Codable, Equatable {
    let taskId: String
    var title: String
    var notes: String
    var baseUpdatedAt: String
    var savedAt: Date
    var status: TaskStatus?
    var priority: Int?
    var pinned: Bool?
    var delegable: Bool?
    var isMilestone: Bool?
    var estimateMinutes: Int?
    var listId: String?
    var outcomeId: String?
    var tagIds: [String]?
    var dueAtISO: String?
    var startAtISO: String?
    var isAllDay: Bool?
    var reminderMode: String?
    var reminderOffsetMinutes: Int?
    var reminderAtISO: String?
    var recurrenceKind: String?
}

struct ReportDraft: Codable, Equatable {
    let reportId: String
    var title: String
    var bodyMd: String
    var baseRevision: Int
    var savedAt: Date
}

// MARK: - AI Agent Actions & Task Draft Proposals

private struct AnyJSONSkip: Decodable {
    init(from decoder: Decoder) throws {}
}

struct AgentSubtaskProposal: Codable, Equatable, Identifiable {
    let title: String
    let estimateMinutes: Int?

    var id: String { "\(title)|\(estimateMinutes ?? -1)" }

    enum CodingKeys: String, CodingKey {
        case title
        case estimateMinutes
    }

    init(title: String, estimateMinutes: Int? = nil) {
        self.title = title
        self.estimateMinutes = estimateMinutes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        if let intVal = try? container.decode(Int.self, forKey: .estimateMinutes) {
            self.estimateMinutes = intVal
        } else if let dblVal = try? container.decode(Double.self, forKey: .estimateMinutes), dblVal.isFinite {
            self.estimateMinutes = Int(dblVal.rounded())
        } else {
            self.estimateMinutes = nil
        }
    }
}

struct AgentActionPayload: Codable, Equatable {
    let draft: String?
    let subtasks: [AgentSubtaskProposal]?
    let deferCount: Int?

    enum CodingKeys: String, CodingKey {
        case draft
        case subtasks
        case deferCount
    }

    init(draft: String? = nil, subtasks: [AgentSubtaskProposal]? = nil, deferCount: Int? = nil) {
        self.draft = draft
        self.subtasks = subtasks
        self.deferCount = deferCount
    }

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            self.draft = nil
            self.subtasks = nil
            self.deferCount = nil
            return
        }
        self.draft = (try? container.decodeIfPresent(String.self, forKey: .draft)) ?? nil
        if var unkeyed = try? container.nestedUnkeyedContainer(forKey: .subtasks) {
            var parsed: [AgentSubtaskProposal] = []
            while !unkeyed.isAtEnd {
                let before = unkeyed.currentIndex
                if (try? unkeyed.decodeNil()) == true {
                    continue
                }
                if let item = try? unkeyed.decode(AgentSubtaskProposal.self) {
                    parsed.append(item)
                } else if unkeyed.currentIndex == before {
                    _ = try? unkeyed.decode(AnyJSONSkip.self)
                    if unkeyed.currentIndex == before {
                        break
                    }
                }
            }
            self.subtasks = parsed
        } else {
            self.subtasks = nil
        }
        if let intVal = try? container.decode(Int.self, forKey: .deferCount) {
            self.deferCount = intVal
        } else if let dblVal = try? container.decode(Double.self, forKey: .deferCount), dblVal.isFinite {
            self.deferCount = Int(dblVal.rounded())
        } else {
            self.deferCount = nil
        }
    }
}

struct AgentAction: Codable, Equatable, Identifiable {
    let id: String
    let actionType: String
    let targetType: String
    let targetId: String
    let payload: AgentActionPayload?
    let feedback: String
    let payloadSummary: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case actionType
        case targetType
        case targetId
        case payload
        case feedback
        case payloadSummary
        case createdAt
    }

    init(
        id: String,
        actionType: String,
        targetType: String,
        targetId: String,
        payload: AgentActionPayload? = nil,
        feedback: String,
        payloadSummary: String? = nil,
        createdAt: String? = nil
    ) {
        self.id = id
        self.actionType = actionType
        self.targetType = targetType
        self.targetId = targetId
        self.payload = payload
        self.feedback = feedback
        self.payloadSummary = payloadSummary
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.actionType = try container.decode(String.self, forKey: .actionType)
        self.targetType = try container.decode(String.self, forKey: .targetType)
        self.targetId = try container.decode(String.self, forKey: .targetId)
        self.payload = (try? container.decodeIfPresent(AgentActionPayload.self, forKey: .payload)) ?? nil
        self.feedback = try container.decode(String.self, forKey: .feedback)
        self.payloadSummary = try container.decodeIfPresent(String.self, forKey: .payloadSummary)
        self.createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

struct TaskDraftTrigger: Codable, Equatable {
    let status: String // "idle" | "queued" | "pending" | "failed"
    let action: AgentAction?
}

// MARK: - Update Check

struct ReleaseUpdateInfo: Equatable {
    let version: String
    let tagName: String
    let htmlURL: URL
    let downloadURL: URL?
    let notes: String
}

// MARK: - App Sections

enum AppSection: String, CaseIterable, Identifiable {
    case today
    case todos
    case schedule
    case inbox
    case habits
    case reports

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今天"
        case .todos: return "待办"
        case .schedule: return "日程"
        case .inbox: return "收集"
        case .habits: return "习惯"
        case .reports: return "回顾"
        }
    }

    var systemImage: String {
        switch self {
        case .today: return "sun.max"
        case .todos: return "checklist"
        case .schedule: return "calendar.day.timeline.left"
        case .inbox: return "tray.full"
        case .habits: return "repeat"
        case .reports: return "book.pages"
        }
    }

    var shortcutDigit: String {
        switch self {
        case .today: return "1"
        case .todos: return "2"
        case .schedule: return "3"
        case .inbox: return "4"
        case .habits: return "5"
        case .reports: return "6"
        }
    }
}
