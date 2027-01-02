import Foundation

// MARK: - Reports

enum ReportPeriodType: String, Codable, CaseIterable, Identifiable, Sendable {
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

struct ReportListItem: Codable, Equatable, Identifiable, Sendable {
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

struct ReportCollection: Codable, Equatable, Sendable {
    let items: [ReportListItem]
    let nextCursor: String?
}

struct ReportTaskEmbed: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let status: TaskStatus
    let deletedAt: String?
}

struct ReportInboxEmbed: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let status: String
    let deletedAt: String?
}

struct ReportEmbeds: Codable, Equatable, Sendable {
    let tasks: [String: ReportTaskEmbed]
    let inbox: [String: ReportInboxEmbed]
}

struct VitalReport: Codable, Equatable, Identifiable, Sendable {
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

struct ReportHeatCell: Codable, Equatable, Identifiable, Sendable {
    let date: String
    let completed: Int
    let wrote: Bool
    var id: String { date }
}

struct ReportOverviewTotals: Codable, Equatable, Sendable {
    let completed: Int
    let wrote: Int
    let carried: Int
    let captured: Int
    let completedDelta: Int
    let wroteDelta: Int
}

struct ReportPeriodRef: Codable, Equatable, Sendable {
    let start: String
    let end: String
    let label: String
}

struct ReportOverview: Codable, Equatable, Sendable {
    struct Streaks: Codable, Equatable, Sendable {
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

struct ReportGenerateTrigger: Codable, Equatable, Sendable {
    let status: String
    let jobId: String?
}

struct ReportReviewTask: Codable, Equatable, Identifiable, Sendable {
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

struct ReportCarriedTask: Codable, Equatable, Identifiable, Sendable {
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

struct ReportReviewInbox: Codable, Equatable, Identifiable, Sendable {
    let inboxId: String
    let title: String
    let status: String
    let capturedAt: String
    var id: String { inboxId }
}

struct ReviewHabitProgress: Codable, Equatable, Identifiable, Sendable {
    let habitId: String
    let title: String
    let done: Int
    let target: Int?
    var id: String { habitId }
}

struct ReportReview: Codable, Equatable, Sendable {
    let reportId: String
    let type: ReportPeriodType
    let periodStart: String
    let periodEnd: String
    let completed: [ReportReviewTask]
    let carried: [ReportCarriedTask]
    let captured: [ReportReviewInbox]
    let habitProgress: [ReviewHabitProgress]
}

// MARK: - Report Drafts

struct ReportDraft: Codable, Equatable, Sendable {
    let reportId: String
    var title: String
    var bodyMd: String
    var baseRevision: Int
    var savedAt: Date
}
