import Foundation

// MARK: - Habits

struct VitalHabit: Codable, Equatable, Identifiable, Sendable {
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

struct HabitCheckinDay: Codable, Equatable, Sendable {
    let date: String
    let done: Int
}

struct HabitCheckin: Codable, Equatable, Identifiable, Sendable {
    let habitId: String
    let days: [HabitCheckinDay]
    var id: String { habitId }
}

struct HabitCheckinsResponse: Codable, Equatable, Sendable {
    let items: [HabitCheckin]
}
