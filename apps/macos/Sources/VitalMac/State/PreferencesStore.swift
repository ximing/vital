import Foundation
import Observation
import ServiceManagement

/// Independently-observable local app preferences (UserDefaults / SMAppService) and server user preference sync.
@MainActor
@Observable
final class PreferencesStore {
    @ObservationIgnored private let context: SessionContext

    var appearance: AppearanceMode {
        didSet {
            guard oldValue != appearance else { return }
            if context.persistPreferences {
                UserDefaults.standard.set(appearance.rawValue, forKey: "vital.appearance")
            }
            onAppearanceChanged?(appearance)
        }
    }

    var showMenuBarIcon: Bool {
        didSet {
            guard oldValue != showMenuBarIcon else { return }
            if context.persistPreferences {
                UserDefaults.standard.set(showMenuBarIcon, forKey: "vital.menubar")
            }
            onMenuBarVisibilityChanged?(showMenuBarIcon)
        }
    }

    var showDesktopWidget: Bool {
        didSet {
            guard oldValue != showDesktopWidget else { return }
            if context.persistPreferences {
                UserDefaults.standard.set(showDesktopWidget, forKey: "vital.widget")
            }
            onWidgetVisibilityChanged?(showDesktopWidget)
        }
    }

    var globalHotKeyEnabled: Bool {
        didSet {
            guard oldValue != globalHotKeyEnabled else { return }
            if context.persistPreferences {
                UserDefaults.standard.set(globalHotKeyEnabled, forKey: "vital.hotkey.enabled")
            }
            onGlobalHotKeyChanged?(globalHotKeyEnabled)
        }
    }

    var systemNotificationsEnabled: Bool {
        didSet {
            guard oldValue != systemNotificationsEnabled else { return }
            onNotificationPreferenceChanged?()
            if context.persistPreferences {
                UserDefaults.standard.set(systemNotificationsEnabled, forKey: "vital.notify.system")
            }
        }
    }

    var stickyAlertsEnabled: Bool {
        didSet {
            guard oldValue != stickyAlertsEnabled else { return }
            onNotificationPreferenceChanged?()
            if context.persistPreferences {
                UserDefaults.standard.set(stickyAlertsEnabled, forKey: "vital.notify.sticky")
            }
        }
    }

    var liveMarkdownEditorEnabled: Bool {
        didSet {
            guard oldValue != liveMarkdownEditorEnabled else { return }
            if context.persistPreferences {
                UserDefaults.standard.set(liveMarkdownEditorEnabled, forKey: "vital.editor.liveMarkdown")
            }
        }
    }

    var launchAtLogin: Bool = false

    // MARK: - Convenience Accessors & Server Profile Readouts

    var desktopWidgetEnabled: Bool {
        get { showDesktopWidget }
        set { showDesktopWidget = newValue }
    }

    var notifyOnDueTasks: Bool {
        get { systemNotificationsEnabled }
        set { systemNotificationsEnabled = newValue }
    }

    var userProfile: UserProfile? { context.session?.user }

    var quietHoursEnabled: Bool {
        let start = quietHoursStart
        let end = quietHoursEnd
        return !start.isEmpty && !end.isEmpty && start != end
    }

    var quietHoursStart: String {
        context.session?.user.notifications?.quietHoursStart ?? ""
    }

    var quietHoursEnd: String {
        context.session?.user.notifications?.quietHoursEnd ?? ""
    }

    var dailyDigestEnabled: Bool {
        context.session?.user.notifications?.morningBrief ?? false
    }

    var dailyDigestTime: String {
        context.session?.user.notifications?.morningBriefTime ?? ""
    }

    var weeklyDigestEnabled: Bool {
        context.session?.user.notifications?.weeklyObserve ?? false
    }

    // MARK: - Callbacks

    @ObservationIgnored var onAppearanceChanged: ((AppearanceMode) -> Void)?
    @ObservationIgnored var onWidgetVisibilityChanged: ((Bool) -> Void)?
    @ObservationIgnored var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    @ObservationIgnored var onGlobalHotKeyChanged: ((Bool) -> Void)?
    @ObservationIgnored var onNotificationPreferenceChanged: (() -> Void)?
    @ObservationIgnored var onRefreshScheduleIfActive: (() async -> Void)?

    init(context: SessionContext) {
        self.context = context
        if context.persistPreferences {
            let defaults = UserDefaults.standard
            self.appearance = AppearanceMode(rawValue: defaults.string(forKey: "vital.appearance") ?? "") ?? .system
            self.showMenuBarIcon = defaults.object(forKey: "vital.menubar") as? Bool ?? true
            self.showDesktopWidget = defaults.object(forKey: "vital.widget") as? Bool ?? false
            self.globalHotKeyEnabled = defaults.object(forKey: "vital.hotkey.enabled") as? Bool ?? true
            self.systemNotificationsEnabled = defaults.object(forKey: "vital.notify.system") as? Bool ?? true
            self.stickyAlertsEnabled = defaults.object(forKey: "vital.notify.sticky") as? Bool ?? true
            self.liveMarkdownEditorEnabled = defaults.object(forKey: "vital.editor.liveMarkdown") as? Bool ?? true
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } else {
            self.appearance = .system
            self.showMenuBarIcon = true
            self.showDesktopWidget = false
            self.globalHotKeyEnabled = true
            self.systemNotificationsEnabled = true
            self.stickyAlertsEnabled = true
            self.liveMarkdownEditorEnabled = true
            self.launchAtLogin = false
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            context.showToast("登录启动设置失败：\(error.localizedDescription)", isError: true)
        }
    }

    @discardableResult
    func updateUserPreferences(_ patch: NotificationPrefsPatch) async -> Bool {
        guard let api = context.api, context.session != nil, !patch.isEmpty else { return false }
        let gen = context.sessionGeneration
        do {
            let updated = try await api.updateUserPreferences(patch)
            guard context.isCurrentSession(gen), context.session != nil else { return false }
            context.applyUpdatedUserProfile(updated)
            await onRefreshScheduleIfActive?()
            guard context.isCurrentSession(gen) else { return false }
            context.showToast("已保存账号偏好设置")
            return true
        } catch {
            guard context.isCurrentSession(gen) else { return false }
            context.showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func updateUserPreferences(
        displayName: String? = nil,
        weekStartsOn: Int? = nil,
        timezone: String? = nil,
        convertArchiveOnComplete: Bool? = nil,
        notifications: [String: Any]? = nil
    ) async -> Bool {
        var patch = notifications.flatMap { dict in
            dict.isEmpty ? nil : NotificationPrefsPatch(from: ["notifications": dict])
        } ?? NotificationPrefsPatch()

        if let displayName {
            let trimmed = String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
            if !trimmed.isEmpty {
                patch.displayName = .value(trimmed)
            }
        }
        if let weekStartsOn { patch.weekStartsOn = .value(weekStartsOn) }
        if let timezone, !timezone.isEmpty { patch.timezone = .value(timezone) }
        if let convertArchiveOnComplete { patch.convertArchiveOnComplete = .value(convertArchiveOnComplete) }

        return await updateUserPreferences(patch)
    }
}
