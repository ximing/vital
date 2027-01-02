import Foundation

// MARK: - Calendar & Device Calendar Sync

struct CalendarInstance: Codable, Equatable, Identifiable, Sendable {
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

struct CalendarResponse: Codable, Equatable, Sendable {
    let instances: [CalendarInstance]
}

struct DeviceCalendarEventPayload: Codable, Equatable, Sendable {
    let key: String
    let title: String
    let start: String
    let end: String?
    let allDay: Bool
}

struct DeviceCalendarSyncPayload: Codable, Equatable, Sendable {
    let source: String
    let installationId: String
    let windowStart: String
    let windowEnd: String
    let events: [DeviceCalendarEventPayload]
}

struct DeviceCalendarSyncResult: Codable, Equatable, Sendable {
    let created: Int
    let updated: Int
    let removed: Int
}

// MARK: - Calendar Source Filter

struct CalendarSourceInfo: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let sourceTitle: String
    let isSubscribed: Bool
}

// MARK: - Today Dashboard

struct UpcomingDaySummary: Codable, Equatable, Sendable {
    let id: String?
    let title: String?
    let name: String?
    let date: String?
    let daysUntil: Int?
}

struct TodayPulse: Codable, Equatable, Sendable {
    var inboxPending: Int
    let reportStreak: Int
    let todayReportId: String?
    let upcomingDay: UpcomingDaySummary?
}

struct NowRecommendation: Codable, Equatable, Identifiable, Sendable {
    let taskId: String
    let title: String
    let estimateMinutes: Int?
    let outcomeId: String?
    let dueAt: String?
    let dueSoon: Bool

    var id: String { taskId }
}

struct TodayNow: Codable, Equatable, Sendable {
    let continuousMinutes: Int
    let quiet: Bool
    let recommendations: [NowRecommendation]
    let reason: String
}

struct TodayDashboard: Codable, Equatable, Sendable {
    let outcomes: [VitalOutcome]
    let tasks: [VitalTask]
    let nextCursor: String?
    let taskTotal: Int?
    let doneTodayCount: Int?
    let pulse: TodayPulse
    let now: TodayNow
    let generatedAt: String
}

// MARK: - Energy

struct EnergyLog: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let energy: Int
    let mood: String?
    let note: String?
    let loggedAt: String
    let createdAt: String
}

struct EnergyLogList: Codable, Equatable, Sendable {
    let items: [EnergyLog]
}
