import Foundation

// MARK: - Lists & Tags

enum SmartListId: String, CaseIterable, Identifiable, Sendable {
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

struct VitalList: Codable, Equatable, Identifiable, Sendable {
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

struct ListCollection: Codable, Equatable, Sendable {
    let items: [VitalList]
}

struct VitalTag: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var color: String?
    var createdAt: String?
}

struct TagCollection: Codable, Equatable, Sendable {
    let items: [VitalTag]
}

// MARK: - Tasks

enum TaskStatus: String, Codable, CaseIterable, Identifiable, Sendable {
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

struct VitalTask: Codable, Equatable, Identifiable, Sendable {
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

struct TaskCollection: Codable, Equatable, Sendable {
    let items: [VitalTask]
    let nextCursor: String?
}

struct TaskCounts: Codable, Equatable, Sendable {
    let counts: [String: Int]
}

struct CompleteTaskResponse: Codable, Equatable, Sendable {
    struct UndoInfo: Codable, Equatable, Sendable {
        let completionId: String
    }
    let task: VitalTask
    let undo: UndoInfo
}

enum QuickTaskCreateResult: Sendable {
    case created(VitalTask)
    case queuedOffline
    case failed
}

// MARK: - Outcomes (Threads)

struct VitalOutcome: Codable, Equatable, Identifiable, Sendable {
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

struct OutcomeMaterial: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let excerpt: String?
    let siteName: String?
    let source: String
    let status: String
    let capturedAt: String
}

struct OutcomeDetail: Codable, Equatable, Sendable {
    let outcome: VitalOutcome
    let tasks: [VitalTask]
    let habits: [VitalHabit]
    let materials: [OutcomeMaterial]
}

// MARK: - Task Drafts

struct TaskDraft: Codable, Equatable, Sendable {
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
