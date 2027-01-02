import Foundation

// MARK: - Auth & User

struct StoredSession: Codable, Equatable, Sendable {
    var origin: String
    var accessToken: String
    var refreshToken: String
    var user: UserProfile
}

struct AuthTokens: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int
}

struct AuthResponse: Codable, Equatable, Sendable {
    let user: UserProfile
    let tokens: AuthTokens
}

struct OidcStatusResponse: Codable, Equatable, Sendable {
    let enabled: Bool
}

struct QrLoginTicket: Codable, Equatable, Sendable {
    let id: String
    let secret: String
    let expiresAt: String

    var qrPayload: String {
        "vital-login:1:\(id):\(secret)"
    }
}

struct QrLoginPollResponse: Codable, Equatable, Sendable {
    let status: String
    let user: UserProfile?
    let tokens: AuthTokens?
}

/// Matches `packages/dto/src/notifications.ts` (`notificationPrefsSchema`).
struct NotificationPrefs: Codable, Equatable, Sendable {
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

struct UserProfile: Codable, Equatable, Identifiable, Sendable {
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
