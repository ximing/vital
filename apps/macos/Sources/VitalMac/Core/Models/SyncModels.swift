import Foundation

// MARK: - Offline Write Queue

struct OfflineOperation: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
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

// MARK: - Search

struct SearchResultTask: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let listId: String
    let title: String
    let status: String
}

struct SearchResultOutcome: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let status: String
}

struct SearchResultInbox: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let excerpt: String?
}

struct SearchResults: Codable, Equatable, Sendable {
    let tasks: [SearchResultTask]
    let outcomes: [SearchResultOutcome]
    let inbox: [SearchResultInbox]
}

struct SearchHit: Codable, Equatable, Identifiable, Sendable {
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

struct SearchResponse: Codable, Equatable, Sendable {
    let items: [SearchHit]
    let nextCursor: String?
}

// MARK: - Sync & Notifications

struct SyncHead: Codable, Equatable, Sendable {
    let tasksMaxUpdatedAt: String?
    let inboxMaxUpdatedAt: String?
    let reportsMaxUpdatedAt: String?
    let revision: Int
}

struct SyncChanges: Codable, Equatable, Sendable {
    let serverTime: String
    let head: SyncHead
    let tasks: [VitalTask]
    let inbox: [InboxItem]
    let reports: [ReportListItem]
    let truncated: Bool
    let nextSince: String
}

struct StickyAlertItem: Codable, Equatable, Identifiable, Sendable {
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

// MARK: - Update Check

struct ReleaseUpdateInfo: Equatable, Sendable {
    let version: String
    let tagName: String
    let htmlURL: URL
    let downloadURL: URL?
    let notes: String
}
