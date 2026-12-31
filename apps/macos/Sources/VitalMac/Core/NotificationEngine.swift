import Foundation
import UserNotifications

/// Delivers native macOS system notifications and deduplicates due/reminder task alerts
/// received via WebSocket or local due-time scanning (supporting `custom`, `offset`, and `due` reminders).
@MainActor
final class NotificationEngine: NSObject, UNUserNotificationCenterDelegate {
    var onOpenURL: ((String) -> Void)?
    var onTriggerStickyAlert: ((StickyAlertItem) -> Void)?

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
        }
    }

    func reset() {
        shownOrder.removeAll()
        shownSet.removeAll()
        recentTaskAlertAt.removeAll()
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
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    func deliver(alert: StickyAlertItem, stickyEnabled: Bool, systemNotificationsEnabled: Bool, now: Date = Date()) -> Bool {
        guard !shownSet.contains(alert.id) else { return false }

        // Deduplicate WS `notify` vs local `scanDueTasks` for the same task within a 10-minute window.
        let taskId = extractTaskId(from: alert.url)
        if let taskId, let lastFired = recentTaskAlertAt[taskId], now.timeIntervalSince(lastFired) < 600 {
            recordShown(alert.id)
            return false
        }

        recordShown(alert.id)
        if let taskId {
            recentTaskAlertAt[taskId] = now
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
            content.userInfo = ["url": alert.url]
            let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
        return true
    }

    private func extractTaskId(from rawURL: String) -> String? {
        if case let .todos(_, taskId) = VitalProtocol.parseAppRoute(from: rawURL) {
            return taskId
        }
        return nil
    }

    /// Returns true if `now` falls inside the configured `[quietHoursStart, quietHoursEnd)` HH:mm window
    /// (supporting overnight ranges such as `22:00` – `07:00`).
    static func isInQuietHours(prefs: NotificationPrefs?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let startStr = prefs?.quietHoursStart,
              let endStr = prefs?.quietHoursEnd,
              let startMins = parseHHMMToMinutes(startStr),
              let endMins = parseHHMMToMinutes(endStr),
              startMins != endMins else {
            return false
        }
        let comps = calendar.dateComponents([.hour, .minute], from: now)
        let cur = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if startMins < endMins {
            return cur >= startMins && cur < endMins
        }
        // Overnight window (e.g., 22:00 -> 07:00)
        return cur >= startMins || cur < endMins
    }

    private static func parseHHMMToMinutes(_ raw: String) -> Int? {
        let parts = raw.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    /// Scans locally cached open tasks for `custom`, `offset`, and `due` reminders within the last 10 minutes,
    /// honoring server `NotificationPrefs` quiet hours and `taskRemind`/`taskDue` toggles.
    func scanDueTasks(
        _ tasks: [VitalTask],
        now: Date = Date(),
        stickyEnabled: Bool,
        systemNotificationsEnabled: Bool,
        prefs: NotificationPrefs? = nil
    ) -> [StickyAlertItem] {
        guard stickyEnabled || systemNotificationsEnabled else { return [] }
        guard !Self.isInQuietHours(prefs: prefs, now: now) else { return [] }
        let allowRemind = prefs?.taskRemind ?? true
        let allowDue = prefs?.taskDue ?? true
        var fired: [StickyAlertItem] = []
        let lookback: TimeInterval = 10 * 60

        for task in tasks where task.status == .todo || task.status == .doing {
            if task.deletedAt != nil { continue }
            let url = "/todos/lists/\(task.listId)?task=\(task.id)"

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

            // 2. Offset reminder (server keeps `reminderAt == nil` and stores `reminderMode == "offset"` + `reminderOffsetMinutes`)
            if allowRemind,
               !task.isAllDay,
               task.reminderMode == "offset",
               let offsetMins = task.reminderOffsetMinutes, offsetMins > 0,
               let due = VitalDate.parseISO(task.dueAt) {
                let triggerAt = due.addingTimeInterval(-TimeInterval(offsetMins * 60))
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

            // 3. Due instant reminder (ONLY when reminderMode is unset or "due" — never for "none", "offset", or "custom")
            if allowDue,
               !task.isAllDay,
               (task.reminderMode == nil || task.reminderMode == "due"),
               let due = VitalDate.parseISO(task.dueAt) {
                let delta = now.timeIntervalSince(due)
                if delta >= 0 && delta <= lookback {
                    let key = "local:due:\(task.id):\(task.dueAt ?? "")"
                    let item = StickyAlertItem(id: key, title: task.title, body: "任务已到期", url: url)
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

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let url = (response.notification.request.content.userInfo["url"] as? String) ?? "/today"
        Task { @MainActor in
            self.onOpenURL?(url)
            completionHandler()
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
