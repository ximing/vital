import Foundation

// MARK: - App Sections

enum AppSection: String, CaseIterable, Identifiable, Sendable {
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
