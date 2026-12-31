import Foundation
import UserNotifications

/// Delivers native macOS system notifications and deduplicates due/reminder task alerts
/// received via WebSocket or local due-time scanning.
@MainActor
final class NotificationEngine: NSObject, UNUserNotificationCenterDelegate {
    var onOpenURL: ((String) -> Void)?
    var onTriggerStickyAlert: ((StickyAlertItem) -> Void)?

    private var shownOrder: [String] = []
    private var shownSet = Set<String>()
    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    override init() {
        super.init()
        if isBundledApp {
            UNUserNotificationCenter.current().delegate = self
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
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    func deliver(alert: StickyAlertItem, stickyEnabled: Bool, systemNotificationsEnabled: Bool) -> Bool {
        guard !shownSet.contains(alert.id) else { return false }
        recordShown(alert.id)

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

    /// Scans locally cached open tasks for reminders/due instants within the last 10 minutes.
    func scanDueTasks(
        _ tasks: [VitalTask],
        now: Date = Date(),
        stickyEnabled: Bool,
        systemNotificationsEnabled: Bool
    ) -> [StickyAlertItem] {
        guard stickyEnabled || systemNotificationsEnabled else { return [] }
        var fired: [StickyAlertItem] = []
        let lookback: TimeInterval = 10 * 60

        for task in tasks where task.status == .todo || task.status == .doing {
            if task.deletedAt != nil { continue }
            if let remindAt = VitalDate.parseISO(task.reminderAt) {
                let delta = now.timeIntervalSince(remindAt)
                if delta >= 0 && delta <= lookback {
                    let key = "local:remind:\(task.id):\(task.reminderAt ?? "")"
                    let item = StickyAlertItem(
                        id: key,
                        title: task.title,
                        body: "任务提醒时间到了",
                        url: "/todos/lists/\(task.listId)?task=\(task.id)"
                    )
                    if deliver(alert: item, stickyEnabled: stickyEnabled, systemNotificationsEnabled: systemNotificationsEnabled) {
                        fired.append(item)
                    }
                    continue
                }
            }
            if !task.isAllDay, let due = VitalDate.parseISO(task.dueAt) {
                let delta = now.timeIntervalSince(due)
                if delta >= 0 && delta <= lookback {
                    let key = "local:due:\(task.id):\(task.dueAt ?? "")"
                    let item = StickyAlertItem(
                        id: key,
                        title: task.title,
                        body: "任务已到期",
                        url: "/todos/lists/\(task.listId)?task=\(task.id)"
                    )
                    if deliver(alert: item, stickyEnabled: stickyEnabled, systemNotificationsEnabled: systemNotificationsEnabled) {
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
