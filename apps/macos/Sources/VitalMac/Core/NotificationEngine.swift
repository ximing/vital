import Foundation
import UserNotifications

/// Delivers native macOS system notifications and deduplicates due/reminder task alerts
/// received via WebSocket or local due-time scanning (supporting `custom`, `offset`, and `due` reminders).
@MainActor
final class NotificationEngine: NSObject, UNUserNotificationCenterDelegate {
    static let reminderCategoryId = "vital.reminder"

    var activeAccountScope: String?
    var launchRestorePending: Bool = false
    var onOpenURL: ((String) -> Void)?
    var onTriggerStickyAlert: ((StickyAlertItem) -> Void)?

    private var pendingLaunchTap: (url: String, scope: String?)? = nil
    private var shownOrder: [String] = []
    private var shownSet = Set<String>()
    private var recentTaskAlertAt: [String: Date] = [:]
    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    override init() {
        super.init()
        if isBundledApp {
            UNUserNotificationCenter.current().delegate = self
            registerNotificationCategories()
        }
    }

    private func registerNotificationCategories() {
        guard isBundledApp else { return }
        let category = UNNotificationCategory(
            identifier: Self.reminderCategoryId,
            actions: [],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: "Vital 提醒",
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func reset() {
        activeAccountScope = nil
        launchRestorePending = false
        pendingLaunchTap = nil
        shownOrder.removeAll()
        shownSet.removeAll()
        recentTaskAlertAt.removeAll()
        if isBundledApp {
            let center = UNUserNotificationCenter.current()
            center.removeAllDeliveredNotifications()
            center.removeAllPendingNotificationRequests()
        }
    }

    func loadShownKeys(_ keys: [String]) {
        shownOrder = keys
        shownSet = Set(keys)
    }

    func exportShownKeys() -> [String] {
        shownOrder
    }

    func requestPermission() async -> Bool {
        guard isBundledApp else { return false }
        registerNotificationCategories()
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    func deliver(alert: StickyAlertItem, stickyEnabled: Bool, systemNotificationsEnabled: Bool, now: Date = Date()) -> Bool {
        guard !shownSet.contains(alert.id) else { return false }

        // Deduplicate WS `notify` vs local `scanDueTasks` for the same task + alert stage within 10 minutes,
        // without letting an "offset" reminder (e.g. 5 min before) suppress the subsequent "due" alert.
        let dedupKey = crossChannelDedupKey(for: alert)
        if let dedupKey, let lastFired = recentTaskAlertAt[dedupKey], now.timeIntervalSince(lastFired) < 600 {
            recordShown(alert.id)
            return false
        }

        recordShown(alert.id)
        if let dedupKey {
            recentTaskAlertAt[dedupKey] = now
            if recentTaskAlertAt.count > 200 {
                let cutoff = now.addingTimeInterval(-3600)
                recentTaskAlertAt = recentTaskAlertAt.filter { $0.value > cutoff }
            }
        }

        if stickyEnabled {
            onTriggerStickyAlert?(alert)
        }
        if systemNotificationsEnabled && isBundledApp {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.categoryIdentifier = Self.reminderCategoryId
            var userInfo: [AnyHashable: Any] = ["url": alert.url]
            if let scope = activeAccountScope {
                userInfo["accountScope"] = scope
            }
            content.userInfo = userInfo
            let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
        return true
    }

    private func crossChannelDedupKey(for alert: StickyAlertItem) -> String? {
        guard let taskId = extractTaskId(from: alert.url) else { return nil }
        let stage: String
        if alert.id.hasPrefix("local:due:") || (!alert.id.hasPrefix("local:") && alert.title == "任务到期") {
            stage = "due"
        } else {
            stage = "remind"
        }
        return "\(taskId)|\(stage)"
    }

    private func extractTaskId(from rawURL: String) -> String? {
        if case let .todos(_, taskId) = VitalProtocol.parseAppRoute(from: rawURL) {
            return taskId
        }
        return nil
    }

    /// Returns true if `now` falls inside the configured `[quietHoursStart, quietHoursEnd)` HH:mm window
    /// (supporting overnight ranges such as `22:00` – `07:00`).
    static func isInQuietHours(
        prefs: NotificationPrefs?,
        now: Date = Date(),
        calendar: Calendar? = nil,
        timeZone: TimeZone = .current
    ) -> Bool {
        guard let startStr = prefs?.quietHoursStart,
              let endStr = prefs?.quietHoursEnd,
              let startMins = parseHHMMToMinutes(startStr),
              let endMins = parseHHMMToMinutes(endStr),
              startMins != endMins else {
            return false
        }
        let cal = calendar ?? VitalDate.gregorianCalendar(in: timeZone)
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let cur = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if startMins < endMins {
            return cur >= startMins && cur < endMins
        }
        // Overnight window (e.g., 22:00 -> 07:00)
        return cur >= startMins || cur < endMins
    }

    private static func parseHHMMToMinutes(_ raw: String) -> Int? {
        let normalized = VitalDate.normalizeHHMM(raw)
        let parts = normalized.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    private static func dueAnchorDate(for task: VitalTask, allDayNotifyTime: String, fallbackTimeZone: TimeZone) -> Date? {
        guard let due = VitalDate.parseISO(task.dueAt) else { return nil }
        if !task.isAllDay { return due }
        let tz = TimeZone(identifier: task.timezone) ?? fallbackTimeZone
        let cal = VitalDate.gregorianCalendar(in: tz)
        let mins = parseHHMMToMinutes(allDayNotifyTime) ?? (9 * 60)
        var comps = cal.dateComponents([.year, .month, .day], from: due)
        comps.hour = mins / 60
        comps.minute = mins % 60
        comps.second = 0
        return cal.date(from: comps)
    }

    /// Scans locally cached open tasks for `custom`, `offset`, `due`, and all-day reminders within the last 10 minutes,
    /// honoring server `NotificationPrefs` quiet hours, `allDayNotifyTime`, and `taskRemind`/`taskDue` toggles.
    func scanDueTasks(
        _ tasks: [VitalTask],
        now: Date = Date(),
        stickyEnabled: Bool,
        systemNotificationsEnabled: Bool,
        prefs: NotificationPrefs? = nil,
        timeZone: TimeZone = .current
    ) -> [StickyAlertItem] {
        guard stickyEnabled || systemNotificationsEnabled else { return [] }
        guard !Self.isInQuietHours(prefs: prefs, now: now, timeZone: timeZone) else { return [] }
        let allowRemind = prefs?.taskRemind ?? true
        let allowDue = prefs?.taskDue ?? true
        let allDayTime = prefs?.allDayNotifyTime ?? "09:00"
        var fired: [StickyAlertItem] = []
        let lookback: TimeInterval = 10 * 60

        for task in tasks where task.status == .todo || task.status == .doing {
            if task.deletedAt != nil { continue }
            let url = "/todos/lists/\(task.listId)?task=\(task.id)"

            // Count-habit custom reminder with nil reminderAt stays quiet (never falls through to all-day due)
            if task.habitId != nil && task.reminderMode == "custom" {
                if allowRemind, let remindAt = VitalDate.parseISO(task.reminderAt) {
                    let delta = now.timeIntervalSince(remindAt)
                    if delta >= 0 && delta <= lookback {
                        let key = "local:remind:\(task.id):\(task.reminderAt ?? "")"
                        let item = StickyAlertItem(id: key, title: task.title, body: "习惯提醒时间到了", url: url)
                        if deliver(alert: item, stickyEnabled: stickyEnabled, systemNotificationsEnabled: systemNotificationsEnabled, now: now) {
                            fired.append(item)
                        }
                    }
                }
                continue
            }

            // 1. Explicit custom reminder timestamp
            if allowRemind, let remindAt = VitalDate.parseISO(task.reminderAt) {
                let delta = now.timeIntervalSince(remindAt)
                if delta >= 0 && delta <= lookback {
                    let key = "local:remind:\(task.id):\(task.reminderAt ?? "")"
                    let item = StickyAlertItem(id: key, title: task.title, body: "任务提醒时间到了", url: url)
                    if deliver(alert: item, stickyEnabled: stickyEnabled, systemNotificationsEnabled: systemNotificationsEnabled, now: now) {
                        fired.append(item)
                    }
                    continue
                }
            }

            // 2. Offset reminder (supports both timed tasks and all-day tasks anchored to `allDayNotifyTime`)
            if allowRemind,
               task.reminderMode == "offset",
               let offsetMins = task.reminderOffsetMinutes, offsetMins > 0,
               let anchor = Self.dueAnchorDate(for: task, allDayNotifyTime: allDayTime, fallbackTimeZone: timeZone) {
                let triggerAt = anchor.addingTimeInterval(-TimeInterval(offsetMins * 60))
                let delta = now.timeIntervalSince(triggerAt)
                if delta >= 0 && delta <= lookback {
                    let key = "local:offset:\(task.id):\(task.dueAt ?? ""):\(offsetMins)"
                    let bodyText = offsetMins >= 60 ? "距离任务到期还有 \(offsetMins / 60) 小时" : "距离任务到期还有 \(offsetMins) 分钟"
                    let item = StickyAlertItem(id: key, title: task.title, body: bodyText, url: url)
                    if deliver(alert: item, stickyEnabled: stickyEnabled, systemNotificationsEnabled: systemNotificationsEnabled, now: now) {
                        fired.append(item)
                    }
                    continue
                }
            }

            // 3. Explicit "due" reminder or unset reminderMode (honoring `allDayNotifyTime` for all-day tasks)
            let isExplicitDue = (task.reminderMode == "due")
            let shouldCheckDue = isExplicitDue ? (allowRemind || allowDue) : (task.reminderMode == nil && allowDue)
            if shouldCheckDue,
               let anchor = Self.dueAnchorDate(for: task, allDayNotifyTime: allDayTime, fallbackTimeZone: timeZone) {
                if task.isAllDay, let created = VitalDate.parseISO(task.createdAt), created > anchor {
                    continue
                }
                let delta = now.timeIntervalSince(anchor)
                if delta >= 0 && delta <= lookback {
                    let keyPrefix = (isExplicitDue && allowRemind) ? "local:remind:due" : "local:due"
                    let key = "\(keyPrefix):\(task.id):\(task.dueAt ?? ""):\(task.isAllDay ? allDayTime : "")"
                    let bodyText = task.isAllDay ? "今日任务提醒" : "任务已到期"
                    let item = StickyAlertItem(id: key, title: task.title, body: bodyText, url: url)
                    if deliver(alert: item, stickyEnabled: stickyEnabled, systemNotificationsEnabled: systemNotificationsEnabled, now: now) {
                        fired.append(item)
                    }
                }
            }
        }
        return fired
    }

    private func recordShown(_ key: String) {
        shownSet.insert(key)
        shownOrder.append(key)
        if shownOrder.count > 250 {
            let overflow = shownOrder.count - 250
            let removed = shownOrder.prefix(overflow)
            shownOrder.removeFirst(overflow)
            for r in removed { shownSet.remove(r) }
        }
    }

    func handleReceivedNotificationTap(url: String, scope: String?) {
        if launchRestorePending && activeAccountScope == nil {
            pendingLaunchTap = (url: url, scope: scope)
            return
        }
        if let scope, scope != activeAccountScope {
            return
        }
        onOpenURL?(url)
    }

    func flushPendingNotificationTap() -> String? {
        launchRestorePending = false
        guard let pending = pendingLaunchTap else { return nil }
        pendingLaunchTap = nil
        if let scope = pending.scope, scope != activeAccountScope {
            return nil
        }
        return pending.url
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let url = (userInfo["url"] as? String) ?? "/today"
        let notifScope = userInfo["accountScope"] as? String
        await MainActor.run {
            self.handleReceivedNotificationTap(url: url, scope: notifScope)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
