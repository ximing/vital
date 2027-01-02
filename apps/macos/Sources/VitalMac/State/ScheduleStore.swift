import Foundation
import Observation

enum VitalScheduleMode: String, CaseIterable, Identifiable, Sendable {
    case day = "日"
    case week = "周"

    var id: String { rawValue }
}

/// Independently-observable schedule timeline and native EventKit calendar sync store.
@MainActor
@Observable
final class ScheduleStore {
    typealias ScheduleMode = VitalScheduleMode

    @ObservationIgnored private let context: SessionContext

    // MARK: - Schedule State

    var scheduleMode: ScheduleMode = .week
    var scheduleAnchorDate: Date = Date()
    var calendarInstances: [CalendarInstance] = [] {
        didSet { if oldValue != calendarInstances { calendarInstancesRevision &+= 1 } }
    }
    @ObservationIgnored private(set) var calendarInstancesRevision: Int = 0
    /// Dedicated today schedule snapshot so browsing other weeks in Schedule never wipes Today/Widget.
    var todayCalendarInstances: [CalendarInstance] = [] {
        didSet { if oldValue != todayCalendarInstances { todayCalendarInstancesRevision &+= 1 } }
    }
    @ObservationIgnored private(set) var todayCalendarInstancesRevision: Int = 0
    var loadingCalendar: Bool = false

    // MARK: - EventKit Calendar Sync State

    private(set) var calendarSyncEnabled: Bool = false
    var calendarAuthState: CalendarSyncService.AuthState = .notDetermined
    var calendarSyncStatus: String = "未同步"
    var calendarLastSyncAt: Date? = nil
    var availableCalendars: [CalendarSourceInfo] = []
    var selectedCalendarIds: Set<String>? = nil
    private(set) var calendarSelectionUnavailable: Bool = false

    // MARK: - Convenience Aliases

    var loadingSchedule: Bool {
        get { loadingCalendar }
        set { loadingCalendar = newValue }
    }

    var calendarSources: [CalendarSourceInfo] {
        get { availableCalendars }
        set { availableCalendars = newValue }
    }

    var calendarSyncInProgress: Bool { syncingCalendar }

    var lastCalendarSyncAt: Date? {
        get { calendarLastSyncAt }
        set { calendarLastSyncAt = newValue }
    }

    var lastCalendarSyncError: String? {
        calendarSyncStatus.hasPrefix("同步失败") ? calendarSyncStatus : nil
    }

    // MARK: - Non-Observed Guards & Tasks

    @ObservationIgnored private var scheduleGeneration: Int = 0
    @ObservationIgnored private var calendarPreferences: CalendarSyncPreferences? = nil
    @ObservationIgnored private var calendarConfigurationGeneration: Int = 0
    @ObservationIgnored private var syncingCalendar: Bool = false
    @ObservationIgnored private var syncingCalendarGen: Int? = nil
    @ObservationIgnored private var pendingCalendarSync: Bool = false
    @ObservationIgnored private var pendingCalendarForceUpload: Bool = false
    @ObservationIgnored private var pendingCalendarRequestPermission: Bool = false
    @ObservationIgnored private(set) var lastCalendarSyncAttemptAt: Date? = nil
    @ObservationIgnored private var calendarChangeDebounceTask: Task<Void, Never>? = nil

    // MARK: - Cross-Store Callbacks

    @ObservationIgnored var onSyncWidgetAndBadge: (() -> Void)?
    @ObservationIgnored var onRefreshToday: (() async -> Void)?

    init(context: SessionContext) {
        self.context = context
        context.calendarService.onCalendarStoreChanged = { [weak self] in
            guard let self, self.context.isAuthenticated, self.calendarSyncEnabled else { return }
            self.calendarChangeDebounceTask?.cancel()
            self.calendarChangeDebounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                self?.calendarChangeDebounceTask = nil
                await self?.syncMacCalendarNow(requestPermissionIfNeeded: false)
            }
        }
    }

    // MARK: - Schedule Queries & Navigation

    func refreshTodaySchedule() async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = context.userTimeZone
        let todayStart = cal.startOfDay(for: Date())
        guard let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) else { return }
        if let res = try? await api.calendar(from: VitalDate.formatISOUTC(todayStart), to: VitalDate.formatISOUTC(todayEnd)),
           context.isCurrentSession(gen) {
            if todayCalendarInstances != res.instances {
                todayCalendarInstances = res.instances
            }
            onSyncWidgetAndBadge?()
        }
    }

    func refreshSchedule(silentError: Bool = false) async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
        scheduleGeneration += 1
        let cGen = scheduleGeneration
        loadingCalendar = true
        defer {
            if scheduleGeneration == cGen { loadingCalendar = false }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = context.userTimeZone
        let startDay: Date
        let daysSpan: Int
        if scheduleMode == .day {
            startDay = cal.startOfDay(for: scheduleAnchorDate)
            daysSpan = 1
        } else {
            let weekday = cal.component(.weekday, from: scheduleAnchorDate) // 1=Sun, 2=Mon...
            let offset = context.weekStartsOnMonday ? ((weekday + 5) % 7) : (weekday - 1)
            startDay = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: scheduleAnchorDate)) ?? cal.startOfDay(for: scheduleAnchorDate)
            daysSpan = 7
        }
        guard let endDay = cal.date(byAdding: .day, value: daysSpan, to: startDay) else { return }
        do {
            let res = try await api.calendar(from: VitalDate.formatISOUTC(startDay), to: VitalDate.formatISOUTC(endDay))
            guard context.isCurrentSession(sGen), scheduleGeneration == cGen else { return }
            if calendarInstances != res.instances {
                calendarInstances = res.instances
            }
            // Update dedicated today snapshot using interval overlap so overnight events continuing into today are preserved
            let todayStart = cal.startOfDay(for: Date())
            if startDay <= todayStart && endDay > todayStart {
                let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) ?? endDay
                let nextToday = res.instances.filter { inst in
                    guard let s = VitalDate.parseISO(inst.occurrenceAt) else { return false }
                    let e = VitalDate.parseISO(inst.endsAt) ?? s
                    return s < todayEnd && (e > todayStart || s >= todayStart)
                }
                if todayCalendarInstances != nextToday {
                    todayCalendarInstances = nextToday
                }
                onSyncWidgetAndBadge?()
            }
        } catch {
            if !silentError && context.isCurrentSession(sGen) && scheduleGeneration == cGen {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func shiftSchedule(_ delta: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = context.userTimeZone
        let step = scheduleMode == .day ? delta : delta * 7
        if let next = cal.date(byAdding: .day, value: step, to: scheduleAnchorDate) {
            scheduleAnchorDate = next
            Task { await refreshSchedule() }
        }
    }

    func jumpScheduleToToday() {
        scheduleAnchorDate = Date()
        Task { await refreshSchedule() }
    }

    // MARK: - EventKit Calendar Sync

    func resetCalendarContext(for account: StoredSession?) {
        calendarConfigurationGeneration += 1
        calendarChangeDebounceTask?.cancel()
        syncingCalendar = false
        syncingCalendarGen = nil
        pendingCalendarSync = false
        pendingCalendarForceUpload = false
        pendingCalendarRequestPermission = false
        availableCalendars = []
        calendarSyncStatus = "未同步"
        calendarLastSyncAt = nil
        lastCalendarSyncAttemptAt = nil
        calendarSyncEnabled = false
        calendarPreferences = nil
        selectedCalendarIds = nil
        calendarSelectionUnavailable = false
        guard let account else { return }
        let preferences = CalendarSyncPreferences(
            origin: account.origin,
            userId: account.user.id,
            defaults: context.persistPreferences ? .standard : nil
        )
        calendarPreferences = preferences
        switch context.accountStore.calendarSelection(origin: account.origin, userId: account.user.id) {
        case .restricted(let ids):
            selectedCalendarIds = ids
            preferences.hasSavedSelection = true
        case .unrestricted:
            calendarSelectionUnavailable = preferences.hasSavedSelection
        case .unavailable:
            calendarSelectionUnavailable = true
        }
        if calendarSelectionUnavailable {
            // The first click after a failed read must select only that one calendar.
            selectedCalendarIds = []
            preferences.enabled = false
            calendarSyncStatus = "未能恢复日历源，请重新选择并开启同步"
        }
        calendarSyncEnabled = preferences.enabled
    }

    func refreshCalendarAuthState() {
        let next = context.calendarService.authorizationState
        if calendarAuthState != next {
            calendarAuthState = next
        }
        if next == .authorized && availableCalendars.isEmpty && context.isAuthenticated {
            Task { await refreshAvailableCalendars() }
        }
    }

    func refreshCalendarSelectionState() {
        resetCalendarContext(for: context.session)
    }

    func setCalendarSyncEnabled(_ enabled: Bool) {
        guard calendarPreferences != nil, calendarSyncEnabled != enabled else { return }
        if enabled && calendarSelectionUnavailable {
            context.showToast("请先重新选择日历源", isError: true)
            return
        }
        calendarConfigurationGeneration += 1
        calendarSyncEnabled = enabled
        calendarPreferences?.enabled = enabled
        context.calendarService.resetSyncDigest()
        if enabled {
            requestCalendarSync()
        } else {
            calendarChangeDebounceTask?.cancel()
            pendingCalendarSync = false
            pendingCalendarForceUpload = false
            pendingCalendarRequestPermission = false
        }
    }

    /// Bind user-initiated work to the account and settings visible at the click.
    func requestCalendarSync() {
        let revision = calendarConfigurationGeneration
        Task { [weak self] in
            guard let self, self.calendarConfigurationGeneration == revision else { return }
            await self.syncMacCalendarNow(requestPermissionIfNeeded: true, forceUpload: true)
        }
    }

    func refreshAvailableCalendars() async {
        let gen = context.sessionGeneration
        let sources = await context.calendarService.fetchAvailableCalendars()
        guard context.isCurrentSession(gen) else { return }
        if availableCalendars != sources { availableCalendars = sources }
    }

    func refreshCalendarSources() async {
        await refreshAvailableCalendars()
    }

    func toggleCalendarSelection(_ calendarId: String) {
        var set = selectedCalendarIds ?? Set(availableCalendars.filter { !$0.isSubscribed }.map(\.id))
        if !set.insert(calendarId).inserted { set.remove(calendarId) }
        setCalendarSelection(set)
    }

    func toggleCalendarSource(_ calendarId: String) {
        toggleCalendarSelection(calendarId)
    }

    func setCalendarSelection(_ ids: Set<String>) {
        guard let session = context.session else { return }
        calendarConfigurationGeneration += 1
        calendarSelectionUnavailable = false
        context.calendarService.resetSyncDigest()
        persistCalendarSelection(ids, for: session)
        if calendarSyncEnabled { requestCalendarSync() }
    }

    private func persistCalendarSelection(_ ids: Set<String>, for session: StoredSession) {
        selectedCalendarIds = ids
        let gen = context.sessionGeneration
        // A crash during a write must not restore auto-sync with a wider, stale filter.
        calendarPreferences?.enabled = false
        calendarPreferences?.hasSavedSelection = true
        context.accountStore.saveSelectedCalendarIds(ids, origin: session.origin, userId: session.user.id) { [weak self] saved in
            guard let self, self.context.isCurrentSession(gen), self.selectedCalendarIds == ids else { return }
            if saved {
                self.calendarPreferences?.enabled = self.calendarSyncEnabled
            } else {
                self.setCalendarSyncEnabled(false)
                self.calendarConfigurationGeneration += 1
                self.calendarSelectionUnavailable = true
                self.selectedCalendarIds = []
                self.calendarSyncStatus = "未能保存日历源，请重新选择后开启同步"
            }
        }
    }

    func syncMacCalendarNow(requestPermissionIfNeeded: Bool, forceUpload: Bool = false) async {
        guard let api = context.api,
              let session = context.session,
              let calendarPreferences,
              !calendarSelectionUnavailable,
              calendarSyncEnabled || requestPermissionIfNeeded else { return }
        let gen = context.sessionGeneration
        let revision = calendarConfigurationGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && context.isCurrentSession(gen) && calendarConfigurationGeneration == revision
        }
        if syncingCalendar && syncingCalendarGen == gen {
            pendingCalendarSync = true
            pendingCalendarForceUpload = pendingCalendarForceUpload || forceUpload
            pendingCalendarRequestPermission = pendingCalendarRequestPermission || requestPermissionIfNeeded
            return
        }
        syncingCalendar = true
        syncingCalendarGen = gen
        defer {
            if syncingCalendarGen == gen {
                syncingCalendar = false
                syncingCalendarGen = nil
                if pendingCalendarSync && context.isCurrentSession(gen) {
                    let nextForce = pendingCalendarForceUpload
                    let nextReq = pendingCalendarRequestPermission
                    pendingCalendarSync = false
                    pendingCalendarForceUpload = false
                    pendingCalendarRequestPermission = false
                    let nextRevision = calendarConfigurationGeneration
                    Task { [weak self] in
                        guard let self, self.calendarConfigurationGeneration == nextRevision else { return }
                        await self.syncMacCalendarNow(requestPermissionIfNeeded: nextReq, forceUpload: nextForce)
                    }
                }
            }
        }
        lastCalendarSyncAttemptAt = Date()
        let initialAuthState = context.calendarService.authorizationState
        if calendarAuthState != initialAuthState {
            calendarAuthState = initialAuthState
        }
        if requestPermissionIfNeeded && calendarAuthState == .notDetermined {
            let granted = await context.calendarService.requestFullAccess()
            guard isCurrent() else { return }
            let updatedAuthState = context.calendarService.authorizationState
            if calendarAuthState != updatedAuthState {
                calendarAuthState = updatedAuthState
            }
            if !granted {
                calendarSyncStatus = "日历权限未开启"
                setCalendarSyncEnabled(false)
                return
            }
        }
        guard calendarAuthState == .authorized else {
            calendarSyncStatus = calendarAuthState.displayText
            return
        }
        await refreshAvailableCalendars()
        guard isCurrent() else { return }
        do {
            let ids = try CalendarSelection.resolve(selectedCalendarIds, from: availableCalendars)
            if selectedCalendarIds == nil {
                // Freeze the original default selection so a missing source cannot
                // silently shrink the next snapshot, even across app restarts.
                persistCalendarSelection(ids, for: session)
            }
            let payload = try await context.calendarService.readSyncPayload(
                selectedCalendarIds: ids,
                installationId: calendarPreferences.installationId
            )
            guard isCurrent() else { return }
            if !forceUpload && context.calendarService.isPayloadUnchanged(payload) {
                calendarSyncStatus = "已同步，日程无变化"
                calendarLastSyncAt = Date()
                return
            }
            let result = try await api.syncDeviceCalendar(payload: payload)
            guard isCurrent() else { return }
            context.markLocalMutation()
            context.calendarService.markPayloadSynced(payload)
            calendarLastSyncAt = Date()
            calendarSyncStatus = "已同步：新增 \(result.created) / 更新 \(result.updated) / 移除 \(result.removed)"
            if result.created > 0 || result.updated > 0 || result.removed > 0 {
                await onRefreshToday?()
                guard isCurrent() else { return }
                await refreshTodaySchedule()
                guard isCurrent() else { return }
                await refreshSchedule()
            }
        } catch {
            if isCurrent() {
                calendarSyncStatus = "同步失败：\(error.localizedDescription)"
            }
        }
    }

    func shouldRunPeriodicCalendarSync(now: Date) -> Bool {
        calendarSyncEnabled && now.timeIntervalSince(lastCalendarSyncAttemptAt ?? .distantPast) >= 600
    }

    // MARK: - Lifecycle Cleanup

    func trimMemory() {
        // Preserve `todayCalendarInstances` so the Desktop Widget stays live while the main window is closed.
    }

    func clearForSignOut() {
        scheduleGeneration += 1
        calendarChangeDebounceTask?.cancel()
        calendarChangeDebounceTask = nil
        resetCalendarContext(for: nil)
        context.calendarService.resetSyncDigest()
        loadingCalendar = false
        calendarInstances = []
        todayCalendarInstances = []
    }
}
