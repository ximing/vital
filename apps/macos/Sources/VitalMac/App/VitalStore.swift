import AppKit
import Combine
import Foundation
import ServiceManagement
import SwiftUI

/// Lightweight snapshot for the low-memory Desktop Widget panel.
@MainActor
final class VitalWidgetState: ObservableObject {
    enum CaptureTarget: String, CaseIterable, Identifiable {
        case task = "待办"
        case inbox = "收集"
        var id: String { rawValue }
    }

    @Published var isAuthenticated: Bool = false
    @Published var todayTasks: [VitalTask] = []
    @Published var nextEvent: CalendarInstance?
    @Published var todayRemainingCount: Int = 0
    @Published var composeMode: Bool = false
    @Published var captureTarget: CaptureTarget = .task
    @Published var quickInputText: String = ""
    @Published var saving: Bool = false
    @Published var statusMessage: String?
}

@MainActor
final class VitalStore: ObservableObject {
    // MARK: - Auth & Connection
    @Published var session: StoredSession?
    @Published var serverOriginInput: String = VitalProtocol.defaultOrigin
    @Published var oidcAvailable: Bool = true
    @Published var authLoading: Bool = false
    @Published var authError: String?
    @Published var online: Bool = true
    @Published var wsState: SyncSocketClient.ConnectionState = .disconnected

    var isAuthenticated: Bool { session != nil }

    // MARK: - Navigation & Layout
    @Published var activeSection: AppSection = .today
    @Published var sidebarCollapsed: Bool = false
    @Published var showCommandPalette: Bool = false
    @Published var showQuickCreateTask: Bool = false
    @Published var showQuickCreateInbox: Bool = false
    @Published var quickCreateInitialText: String = ""
    @Published var quickCreatePendingMedia: (data: Data, mime: String, filename: String)?
    @Published var toast: ToastBanner?
    @Published var selectedOutcomeDetail: OutcomeDetail?

    // MARK: - Preferences (persisted in UserDefaults unless disabled for tests)
    @Published var appearance: AppearanceMode {
        didSet {
            if persistPreferences { UserDefaults.standard.set(appearance.rawValue, forKey: "vital.appearance") }
            onAppearanceChanged?(appearance)
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet {
            if persistPreferences { UserDefaults.standard.set(showMenuBarIcon, forKey: "vital.menubar") }
            onMenuBarVisibilityChanged?(showMenuBarIcon)
        }
    }
    @Published var showDesktopWidget: Bool {
        didSet {
            if persistPreferences { UserDefaults.standard.set(showDesktopWidget, forKey: "vital.widget") }
            onWidgetVisibilityChanged?(showDesktopWidget)
        }
    }
    @Published var globalHotKeyEnabled: Bool {
        didSet {
            if persistPreferences { UserDefaults.standard.set(globalHotKeyEnabled, forKey: "vital.hotkey.enabled") }
            onGlobalHotKeyChanged?(globalHotKeyEnabled)
        }
    }
    @Published var systemNotificationsEnabled: Bool {
        didSet {
            if persistPreferences { UserDefaults.standard.set(systemNotificationsEnabled, forKey: "vital.notify.system") }
        }
    }
    @Published var stickyAlertsEnabled: Bool {
        didSet {
            if persistPreferences { UserDefaults.standard.set(stickyAlertsEnabled, forKey: "vital.notify.sticky") }
        }
    }
    @Published var calendarSyncEnabled: Bool {
        didSet {
            if persistPreferences { UserDefaults.standard.set(calendarSyncEnabled, forKey: "vital.calendar.sync") }
            if calendarSyncEnabled {
                Task { await syncMacCalendarNow(requestPermissionIfNeeded: true) }
            }
        }
    }
    @Published var launchAtLogin: Bool = false
    @Published var calendarSyncStatus: String = "未同步"
    @Published var calendarLastSyncAt: Date?
    @Published var availableCalendars: [CalendarSourceInfo] = []
    @Published var selectedCalendarIds: Set<String>? = nil

    // MARK: - Offline Queue
    @Published var offlineQueue: [OfflineOperation] = []
    @Published var flushingOfflineQueue: Bool = false

    // MARK: - Today
    @Published var todayDashboard: TodayDashboard?
    @Published var todayEnergyLogs: [EnergyLog] = []
    @Published var loadingToday: Bool = false

    // MARK: - Todos
    @Published var lists: [VitalList] = []
    @Published var tags: [VitalTag] = []
    @Published var outcomes: [VitalOutcome] = []
    @Published var taskCounts: [String: Int] = [:]
    @Published var selectedListId: String = SmartListId.today.rawValue
    @Published var tasks: [VitalTask] = []
    @Published var tasksNextCursor: String?
    @Published var loadingTasks: Bool = false
    @Published var selectedTaskId: String?
    @Published var taskDrafts: [String: TaskDraft] = [:]
    @Published var taskConflictMessage: String?

    // MARK: - Schedule
    enum ScheduleMode: String, CaseIterable, Identifiable {
        case day = "日"
        case week = "周"
        var id: String { rawValue }
    }
    @Published var scheduleMode: ScheduleMode = .week
    @Published var scheduleAnchorDate: Date = Date()
    @Published var calendarInstances: [CalendarInstance] = []
    @Published var loadingCalendar: Bool = false

    // MARK: - Inbox
    @Published var inboxFilter: InboxFilterStatus = .unread
    @Published var inboxTagFilter: String? = nil
    @Published var inboxItems: [InboxItem] = []
    @Published var inboxNextCursor: String?
    @Published var loadingInbox: Bool = false
    @Published var selectedInboxId: String?
    @Published var selectedInboxDetail: InboxItem?
    @Published var selectedInboxMarkdown: String = ""
    @Published var loadingInboxBody: Bool = false
    @Published var uploadingInboxAsset: Bool = false

    // MARK: - Habits
    @Published var habits: [VitalHabit] = []
    @Published var habitCheckins: [String: [String: Int]] = [:]
    @Published var loadingHabits: Bool = false

    // MARK: - Reports
    @Published var reportPeriodType: ReportPeriodType = .daily
    @Published var reportAnchorDate: Date = Date()
    @Published var reportList: [ReportListItem] = []
    @Published var selectedReport: VitalReport?
    @Published var selectedReportReview: ReportReview?
    @Published var reportOverview: ReportOverview?
    @Published var reportDrafts: [String: ReportDraft] = [:]
    @Published var reportConflictMessage: String?
    @Published var loadingReports: Bool = false

    // MARK: - Search & Updates
    @Published var quickSearchResults: SearchResults = SearchResults(tasks: [], outcomes: [], inbox: [])
    @Published var fullSearchHits: [SearchHit] = []
    @Published var searching: Bool = false
    @Published var updateInfo: ReleaseUpdateInfo?
    @Published var checkingUpdate: Bool = false
    @Published var updateStatusMessage: String?

    // MARK: - Services & Callbacks
    let widget = VitalWidgetState()
    let oidcAuthenticator = OIDCAuthenticator()
    let accountStore: AccountStore
    let calendarService = CalendarSyncService()
    let notificationEngine = NotificationEngine()
    let syncSocket = SyncSocketClient()

    var onAppearanceChanged: ((AppearanceMode) -> Void)?
    var onWidgetVisibilityChanged: ((Bool) -> Void)?
    var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    var onGlobalHotKeyChanged: ((Bool) -> Void)?
    var onOpenMainWindow: ((AppSection) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onShowStickyAlert: ((StickyAlertItem) -> Void)?
    var onBadgeChanged: ((Int) -> Void)?

    var windowVisible: Bool = false
    var asleep: Bool = false

    // MARK: - Generation Guards & Deduplication
    private(set) var sessionGeneration: Int = 0
    private var tasksGeneration: Int = 0
    private var inboxListGeneration: Int = 0
    private var inboxDetailGeneration: Int = 0
    private var reportGeneration: Int = 0
    private var scheduleGeneration: Int = 0
    private var lastLocalMutationAt: Date?

    private let transport: URLSession
    private let persistPreferences: Bool
    private var api: VitalAPI?
    private var lastUndo: (taskId: String, completionId: String, title: String)?
    private var lastFullRefreshAt: Date?
    private var lastCalendarSyncAttemptAt: Date?
    private var toastDismissTask: Task<Void, Never>?
    private var syncDebounceTask: Task<Void, Never>?

    init(
        transport: URLSession = VitalAPI.defaultSession,
        baseStorageDirectory: URL? = nil,
        persistPreferences: Bool = true
    ) {
        self.transport = transport
        self.persistPreferences = persistPreferences
        self.accountStore = AccountStore(baseDirectory: baseStorageDirectory)

        if persistPreferences {
            let defaults = UserDefaults.standard
            self.appearance = AppearanceMode(rawValue: defaults.string(forKey: "vital.appearance") ?? "") ?? .system
            self.showMenuBarIcon = defaults.object(forKey: "vital.menubar") as? Bool ?? true
            self.showDesktopWidget = defaults.object(forKey: "vital.widget") as? Bool ?? false
            self.globalHotKeyEnabled = defaults.object(forKey: "vital.hotkey.enabled") as? Bool ?? true
            self.systemNotificationsEnabled = defaults.object(forKey: "vital.notify.system") as? Bool ?? true
            self.stickyAlertsEnabled = defaults.object(forKey: "vital.notify.sticky") as? Bool ?? true
            self.calendarSyncEnabled = defaults.object(forKey: "vital.calendar.sync") as? Bool ?? false
            self.serverOriginInput = defaults.string(forKey: "vital.origin") ?? VitalProtocol.defaultOrigin
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } else {
            self.appearance = .system
            self.showMenuBarIcon = true
            self.showDesktopWidget = false
            self.globalHotKeyEnabled = true
            self.systemNotificationsEnabled = true
            self.stickyAlertsEnabled = true
            self.calendarSyncEnabled = false
        }

        notificationEngine.onTriggerStickyAlert = { [weak self] item in
            self?.onShowStickyAlert?(item)
        }
        notificationEngine.onOpenURL = { [weak self] url in
            self?.openFromNotificationURL(url)
        }

        syncSocket.onStateChanged = { [weak self] state in
            self?.wsState = state
        }
        syncSocket.onInvalidate = { [weak self] in
            self?.handleRemoteInvalidate()
        }
        syncSocket.onNotify = { [weak self] alert in
            guard let self else { return }
            _ = self.notificationEngine.deliver(
                alert: alert,
                stickyEnabled: self.stickyAlertsEnabled,
                systemNotificationsEnabled: self.systemNotificationsEnabled
            )
            self.persistShownNotifications()
        }
    }

    var hasUnsavedWork: Bool {
        !taskDrafts.isEmpty || !reportDrafts.isEmpty
    }

    var weekStartsOnMonday: Bool {
        (session?.user.weekStartsOn ?? 1) == 1
    }

    func flushDraftsSync() {
        accountStore.flushAllSync()
    }

    private func markLocalMutation() {
        lastLocalMutationAt = Date()
    }

    // MARK: - Session Lifecycle

    func restoreSessionOnLaunch() {
        Task { await probeOidcAvailability() }
        guard let stored = try? KeychainStore.readSession() else { return }
        activateSession(stored, persistToKeychain: false)
    }

    func activateSession(_ newSession: StoredSession, persistToKeychain: Bool = true) {
        accountStore.flushAllSync()
        sessionGeneration += 1
        let gen = sessionGeneration

        self.session = newSession
        self.serverOriginInput = newSession.origin
        if persistPreferences {
            UserDefaults.standard.set(newSession.origin, forKey: "vital.origin")
        }
        if persistToKeychain {
            try? KeychainStore.saveSession(newSession)
        }
        let client = VitalAPI(
            origin: newSession.origin,
            accessToken: newSession.accessToken,
            refreshToken: newSession.refreshToken,
            transport: transport,
            onSessionRefreshed: { [weak self] auth in
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen, var current = self.session else { return }
                    current.accessToken = auth.tokens.accessToken
                    if let rt = auth.tokens.refreshToken, !rt.isEmpty {
                        current.refreshToken = rt
                    }
                    current.user = auth.user
                    self.session = current
                    if persistToKeychain {
                        try? KeychainStore.saveSession(current)
                    }
                }
            },
            onAuthInvalidated: { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.handleSessionExpired()
                }
            }
        )
        self.api = client
        self.widget.isAuthenticated = true

        // Load isolated account drafts, offline queue, calendar filter, and notification dedupe keys
        self.taskDrafts = accountStore.loadTaskDrafts(origin: newSession.origin, userId: newSession.user.id)
        self.reportDrafts = accountStore.loadReportDrafts(origin: newSession.origin, userId: newSession.user.id)
        self.offlineQueue = accountStore.loadOfflineQueue(origin: newSession.origin, userId: newSession.user.id)
        self.selectedCalendarIds = accountStore.loadSelectedCalendarIds(origin: newSession.origin, userId: newSession.user.id)
        self.notificationEngine.loadShownKeys(accountStore.loadShownNotificationKeys(origin: newSession.origin, userId: newSession.user.id))

        if persistToKeychain {
            syncSocket.start(
                origin: newSession.origin,
                tokenProvider: { [weak client] in client?.accessToken ?? "" },
                tokenRefresher: { [weak client] in
                    guard let client else { return nil }
                    return try? await client.forceRefreshSession().tokens.accessToken
                }
            )
            Task {
                await bootstrapAll()
            }
        }
    }

    func probeOidcAvailability() async {
        guard let origin = try? VitalProtocol.normalizedOrigin(serverOriginInput) else { return }
        let anon = VitalAPI(origin: origin, transport: transport)
        if let status = try? await anon.getOidcStatus() {
            oidcAvailable = status.enabled
        }
    }

    func signInWithOIDC() async {
        authLoading = true
        authError = nil
        defer { authLoading = false }
        do {
            let origin = try VitalProtocol.normalizedOrigin(serverOriginInput)
            let response = try await oidcAuthenticator.signIn(origin: origin, transport: transport)
            let stored = StoredSession(
                origin: origin,
                accessToken: response.tokens.accessToken,
                refreshToken: response.tokens.refreshToken ?? "",
                user: response.user
            )
            activateSession(stored)
        } catch VitalError.cancelled {
            authError = nil
        } catch {
            authError = error.localizedDescription
        }
    }

    func redeemManualOIDCCode(_ code: String) async {
        authLoading = true
        authError = nil
        defer { authLoading = false }
        do {
            let origin = try VitalProtocol.normalizedOrigin(serverOriginInput)
            let response = try await oidcAuthenticator.redeemManualCode(code, transport: transport)
            let stored = StoredSession(
                origin: origin,
                accessToken: response.tokens.accessToken,
                refreshToken: response.tokens.refreshToken ?? "",
                user: response.user
            )
            activateSession(stored)
        } catch {
            authError = error.localizedDescription
        }
    }

    func handleIncomingOidcURL(_ url: URL) {
        guard let code = VitalProtocol.extractOidcCode(from: url) else { return }
        Task { await redeemManualOIDCCode(code) }
    }

    func signInWithPassword(email: String, password: String) async {
        authLoading = true
        authError = nil
        defer { authLoading = false }
        do {
            let origin = try VitalProtocol.normalizedOrigin(serverOriginInput)
            let anon = VitalAPI(origin: origin, transport: transport)
            let response = try await anon.login(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
            let stored = StoredSession(
                origin: origin,
                accessToken: response.tokens.accessToken,
                refreshToken: response.tokens.refreshToken ?? "",
                user: response.user
            )
            activateSession(stored)
        } catch {
            authError = error.localizedDescription
        }
    }

    func createQrLoginTicket() async throws -> QrLoginTicket {
        let origin = try VitalProtocol.normalizedOrigin(serverOriginInput)
        let anon = VitalAPI(origin: origin, transport: transport)
        return try await anon.createQrLogin()
    }

    func pollQrLoginTicket(_ ticket: QrLoginTicket) async throws -> String {
        let origin = try VitalProtocol.normalizedOrigin(serverOriginInput)
        let anon = VitalAPI(origin: origin, transport: transport)
        let resp = try await anon.pollQrLogin(id: ticket.id, secret: ticket.secret)
        if resp.status == "confirmed", let user = resp.user, let tokens = resp.tokens {
            let stored = StoredSession(
                origin: origin,
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken ?? "",
                user: user
            )
            activateSession(stored)
        }
        return resp.status
    }

    func updateUserPreferences(displayName: String? = nil, weekStartsOn: Int? = nil, timezone: String? = nil) async {
        guard let api, var current = session else { return }
        let gen = sessionGeneration
        var body: [String: Any] = [:]
        if let displayName, !displayName.trimmingCharacters(in: .whitespaces).isEmpty {
            body["displayName"] = displayName.trimmingCharacters(in: .whitespaces)
        }
        if let weekStartsOn { body["weekStartsOn"] = weekStartsOn }
        if let timezone, !timezone.isEmpty { body["timezone"] = timezone }
        guard !body.isEmpty else { return }

        do {
            let updated = try await api.updateMe(body: body)
            guard sessionGeneration == gen else { return }
            current.user = updated
            session = current
            try? KeychainStore.saveSession(current)
            if activeSection == .schedule {
                await refreshSchedule()
            }
            showToast("已保存账号偏好设置")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func signOut() async {
        accountStore.flushAllSync()
        sessionGeneration += 1
        let currentSession = session
        let client = api
        syncSocket.stop()
        clearInMemoryUserData()
        try? KeychainStore.saveSession(nil)
        if let rt = currentSession?.refreshToken, !rt.isEmpty {
            try? await client?.logout(refreshToken: rt)
        }
    }

    private func handleSessionExpired() {
        accountStore.flushAllSync()
        sessionGeneration += 1
        syncSocket.stop()
        clearInMemoryUserData()
        try? KeychainStore.saveSession(nil)
        authError = "登录会话已失效，请重新登录。"
    }

    private func clearInMemoryUserData() {
        session = nil
        api = nil
        todayDashboard = nil
        todayEnergyLogs = []
        lists = []
        tags = []
        outcomes = []
        taskCounts = [:]
        tasks = []
        tasksNextCursor = nil
        selectedTaskId = nil
        calendarInstances = []
        inboxItems = []
        inboxNextCursor = nil
        selectedInboxId = nil
        selectedInboxDetail = nil
        selectedInboxMarkdown = ""
        habits = []
        habitCheckins = [:]
        reportList = []
        selectedReport = nil
        selectedReportReview = nil
        reportOverview = nil
        taskDrafts = [:]
        reportDrafts = [:]
        offlineQueue = []
        selectedOutcomeDetail = nil
        widget.isAuthenticated = false
        widget.todayTasks = []
        widget.nextEvent = nil
        widget.todayRemainingCount = 0
        onBadgeChanged?(0)
    }

    // MARK: - Bootstrap & Incremental Sync

    func bootstrapAll() async {
        guard api != nil else { return }
        lastFullRefreshAt = Date()
        if !offlineQueue.isEmpty {
            await flushOfflineQueue()
        }
        async let todayLoad: Void = refreshToday()
        async let metaLoad: Void = refreshListsTagsOutcomes()
        async let countsLoad: Void = refreshTaskCounts()
        async let habitsLoad: Void = refreshHabits()
        async let tasksLoad: Void = loadTasks(listId: selectedListId, reset: true)
        async let calLoad: Void = refreshSchedule()
        async let calListLoad: Void = refreshAvailableCalendars()
        _ = await (todayLoad, metaLoad, countsLoad, habitsLoad, tasksLoad, calLoad, calListLoad)

        if calendarSyncEnabled {
            await syncMacCalendarNow(requestPermissionIfNeeded: false)
        }
        scanLocalDueNotifications()
    }

    func refreshActiveSection() async {
        guard api != nil else { return }
        lastFullRefreshAt = Date()
        switch activeSection {
        case .today:
            await refreshToday()
            await refreshHabits()
        case .todos:
            await refreshListsTagsOutcomes()
            await refreshTaskCounts()
            await loadTasks(listId: selectedListId, reset: true)
        case .schedule:
            await refreshSchedule()
        case .inbox:
            await loadInbox(reset: true)
        case .habits:
            await refreshHabits()
        case .reports:
            await refreshReports()
        }
        scanLocalDueNotifications()
    }

    func tick() {
        guard isAuthenticated, !asleep, online else { return }
        scanLocalDueNotifications()
        if !offlineQueue.isEmpty && !flushingOfflineQueue {
            Task { await flushOfflineQueue() }
        }
        if wsState == .disconnected {
            syncSocket.reconnectIfNeeded()
        }
        if calendarSyncEnabled {
            let elapsed = Date().timeIntervalSince(lastCalendarSyncAttemptAt ?? .distantPast)
            if elapsed >= 60 {
                Task { await syncMacCalendarNow(requestPermissionIfNeeded: false) }
            }
        }
        if windowVisible {
            let sinceRefresh = Date().timeIntervalSince(lastFullRefreshAt ?? .distantPast)
            if sinceRefresh >= 120 {
                Task { await pullIncrementalSync() }
            }
        }
    }

    func handleWakeOrReconnect() {
        guard isAuthenticated else { return }
        syncSocket.reconnectIfNeeded(force: true)
        Task {
            if !offlineQueue.isEmpty {
                await flushOfflineQueue()
            }
            await pullIncrementalSync()
            if calendarSyncEnabled {
                await syncMacCalendarNow(requestPermissionIfNeeded: false)
            }
        }
    }

    func refreshIfStaleOnWindowReopen() {
        guard isAuthenticated else { return }
        let stale = Date().timeIntervalSince(lastFullRefreshAt ?? .distantPast) > 30
        if stale || (activeSection == .reports && selectedReport == nil) || (activeSection == .todos && tasks.isEmpty) {
            Task { await refreshActiveSection() }
        }
    }

    /// Releases heavy secondary caches when the main window closes so background resident footprint stays low.
    func trimMemoryForClosedMainWindow() {
        selectedInboxMarkdown = ""
        selectedInboxDetail = nil
        selectedOutcomeDetail = nil
        fullSearchHits = []
        if !hasUnsavedWork {
            reportList = []
            selectedReport = nil
            selectedReportReview = nil
            reportOverview = nil
            habitCheckins = [:]
            if selectedListId != SmartListId.today.rawValue {
                tasks = []
                tasksNextCursor = nil
            }
        }
        if inboxItems.count > 20 {
            inboxItems = Array(inboxItems.prefix(20))
            inboxNextCursor = nil
        }
    }

    private func handleRemoteInvalidate() {
        // Suppress immediate self-echo full reloads triggered by our own local mutations (< 1.2s ago).
        let isSelfEcho = Date().timeIntervalSince(lastLocalMutationAt ?? .distantPast) < 1.2
        syncDebounceTask?.cancel()
        let delayNs: UInt64 = isSelfEcho ? 1_200_000_000 : 250_000_000
        syncDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            await self?.pullIncrementalSync(isSelfEcho: isSelfEcho)
        }
    }

    func pullIncrementalSync(isSelfEcho: Bool = false) async {
        guard let api, let session else { return }
        let gen = sessionGeneration
        let savedCursor = accountStore.loadSyncCursor(origin: session.origin, userId: session.user.id)
        let since = savedCursor ?? VitalDate.formatISOUTC(Date().addingTimeInterval(-300))

        var cursor = since
        var changedTasks: [VitalTask] = []
        var changedInbox: [InboxItem] = []
        var changedReports: [ReportListItem] = []
        var pages = 0

        do {
            while pages < 12 {
                pages += 1
                let batch = try await api.getSyncChanges(since: cursor, limit: 200)
                guard sessionGeneration == gen else { return }
                changedTasks.append(contentsOf: batch.tasks)
                changedInbox.append(contentsOf: batch.inbox)
                changedReports.append(contentsOf: batch.reports)
                cursor = batch.nextSince
                accountStore.saveSyncCursor(cursor, origin: session.origin, userId: session.user.id)
                if !batch.truncated { break }
            }
        } catch {
            return
        }

        guard sessionGeneration == gen else { return }

        if !changedTasks.isEmpty {
            mergeTasks(changedTasks)
            mergeTodayTasksInPlace(changedTasks)
            // Only refetch aggregates when changes came from another device or window is open on today/schedule.
            if !isSelfEcho {
                await refreshTaskCounts()
                if windowVisible && activeSection == .schedule {
                    await refreshSchedule()
                }
            }
        }
        if !changedInbox.isEmpty && (activeSection == .inbox || !inboxItems.isEmpty) {
            mergeInbox(changedInbox)
        }
        if !changedReports.isEmpty && activeSection == .reports && !isSelfEcho {
            await refreshReports()
        }
        lastFullRefreshAt = Date()
        scanLocalDueNotifications()
    }

    private func mergeTasks(_ incoming: [VitalTask]) {
        var map = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        for item in incoming {
            if item.deletedAt != nil {
                map.removeValue(forKey: item.id)
            } else if map[item.id] != nil || item.listId == selectedListId {
                map[item.id] = item
            }
        }
        tasks = map.values.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.createdAt > rhs.createdAt
        }
    }

    private func mergeTodayTasksInPlace(_ incoming: [VitalTask]) {
        guard let dash = todayDashboard else { return }
        var map = Dictionary(uniqueKeysWithValues: dash.tasks.map { ($0.id, $0) })
        let todayKey = VitalDate.ymd()
        for item in incoming {
            if item.deletedAt != nil {
                map.removeValue(forKey: item.id)
            } else if map[item.id] != nil {
                map[item.id] = item
            } else if let due = VitalDate.parseISO(item.dueAt), VitalDate.ymd(due) <= todayKey, item.status != .canceled {
                map[item.id] = item
            }
        }
        let merged = Array(map.values).sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.createdAt > rhs.createdAt
        }
        todayDashboard = TodayDashboard(
            outcomes: dash.outcomes,
            tasks: merged,
            nextCursor: dash.nextCursor,
            taskTotal: merged.filter { $0.status == .todo || $0.status == .doing }.count,
            doneTodayCount: merged.filter { $0.status == .done }.count,
            pulse: dash.pulse,
            now: dash.now,
            generatedAt: dash.generatedAt
        )
        syncWidgetAndBadge()
    }

    private func mergeInbox(_ incoming: [InboxItem]) {
        var map = Dictionary(uniqueKeysWithValues: inboxItems.map { ($0.id, $0) })
        for item in incoming {
            if item.deletedAt != nil {
                map.removeValue(forKey: item.id)
            } else if inboxFilter == .all || inboxFilter.rawValue == item.status {
                map[item.id] = item
            } else {
                map.removeValue(forKey: item.id)
            }
        }
        inboxItems = map.values.sorted { $0.capturedAt > $1.capturedAt }
    }

    // MARK: - Offline Queue

    private func enqueueOffline(_ op: OfflineOperation) {
        guard let session else { return }
        offlineQueue.append(op)
        accountStore.saveOfflineQueue(offlineQueue, origin: session.origin, userId: session.user.id)
    }

    func flushOfflineQueue() async {
        guard let api, let session, !offlineQueue.isEmpty, !flushingOfflineQueue else { return }
        let gen = sessionGeneration
        flushingOfflineQueue = true
        defer { flushingOfflineQueue = false }

        var remaining: [OfflineOperation] = []
        var succeeded = 0

        for var op in offlineQueue {
            guard sessionGeneration == gen else { return }
            do {
                switch op.kind {
                case .createTask:
                    guard let title = op.payload["title"], let listId = op.payload["listId"] else { continue }
                    var body: [String: Any] = [
                        "title": title,
                        "listId": listId,
                        "priority": Int(op.payload["priority"] ?? "0") ?? 0,
                        "isAllDay": (op.payload["isAllDay"] ?? "true") == "true",
                        "timezone": session.user.timezone,
                    ]
                    if let dueYmd = op.payload["dueYmd"], !dueYmd.isEmpty { body["dueYmd"] = dueYmd }
                    if let notes = op.payload["notes"], !notes.isEmpty { body["notes"] = notes }
                    _ = try await api.createTask(body: body)
                case .completeTask:
                    guard let tid = op.targetId else { continue }
                    _ = try await api.completeTask(id: tid)
                case .uncompleteTask:
                    guard let tid = op.targetId else { continue }
                    if let cid = op.payload["completionId"], !cid.isEmpty {
                        _ = try await api.uncompleteTask(id: tid, completionId: cid)
                    } else {
                        _ = try await api.patchTask(id: tid, body: ["status": "todo"])
                    }
                case .tickHabit:
                    guard let hid = op.targetId else { continue }
                    _ = try await api.tickHabit(id: hid)
                case .createInbox:
                    var body: [String: Any] = [
                        "title": op.payload["title"] ?? "离线收集",
                        "source": "manual",
                    ]
                    if let url = op.payload["url"], !url.isEmpty { body["originalUrl"] = url }
                    if let md = op.payload["markdown"], !md.isEmpty { body["markdown"] = md }
                    _ = try await api.createInbox(body: body)
                }
                succeeded += 1
            } catch VitalError.network(let msg) {
                op.attempts += 1
                op.lastError = msg
                remaining.append(op)
            } catch {
                // Drop permanent 4xx errors after recording so one bad item doesn't block the queue
                if op.attempts < 2 {
                    op.attempts += 1
                    op.lastError = error.localizedDescription
                    remaining.append(op)
                }
            }
        }

        guard sessionGeneration == gen else { return }
        offlineQueue = remaining
        accountStore.saveOfflineQueue(remaining, origin: session.origin, userId: session.user.id)
        if succeeded > 0 {
            markLocalMutation()
            showToast("已补传 \(succeeded) 条离线操作")
            await refreshActiveSection()
        }
    }

    // MARK: - Today & Energy

    func refreshToday() async {
        guard let api else { return }
        let gen = sessionGeneration
        loadingToday = true
        defer { loadingToday = false }
        do {
            let dashboard = try await api.getToday()
            guard sessionGeneration == gen else { return }
            var allTasks = dashboard.tasks
            var cursor = dashboard.nextCursor
            var guardPages = 0
            while let next = cursor, !next.isEmpty, guardPages < 6 {
                guardPages += 1
                let page = try await api.listTasks(listId: SmartListId.today.rawValue, cursor: next, limit: 100)
                guard sessionGeneration == gen else { return }
                let existing = Set(allTasks.map(\.id))
                allTasks.append(contentsOf: page.items.filter { !existing.contains($0.id) })
                cursor = page.nextCursor
            }
            self.todayDashboard = TodayDashboard(
                outcomes: dashboard.outcomes,
                tasks: allTasks,
                nextCursor: nil,
                taskTotal: dashboard.taskTotal ?? allTasks.count,
                doneTodayCount: dashboard.doneTodayCount ?? 0,
                pulse: dashboard.pulse,
                now: dashboard.now,
                generatedAt: dashboard.generatedAt
            )
            self.outcomes = dashboard.outcomes
            if let logs = try? await api.listEnergyLogs(date: VitalDate.ymd()), sessionGeneration == gen {
                self.todayEnergyLogs = logs.items
            }
            syncWidgetAndBadge()
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func logEnergy(level: Int, mood: String?, note: String?) async {
        guard let api else { return }
        do {
            let created = try await api.createEnergyLog(energy: level, mood: mood, note: note)
            todayEnergyLogs.insert(created, at: 0)
            showToast("已记录当前精力（\(level)/5）")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func openOutcomeDetail(_ outcomeId: String) async {
        guard let api else { return }
        let gen = sessionGeneration
        do {
            let detail = try await api.getOutcomeDetail(id: outcomeId)
            guard sessionGeneration == gen else { return }
            selectedOutcomeDetail = detail
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Lists, Tags & Tasks

    func refreshListsTagsOutcomes() async {
        guard let api else { return }
        let gen = sessionGeneration
        if let listCol = try? await api.listLists(), sessionGeneration == gen {
            lists = listCol.items.filter { !$0.isArchived }.sorted { $0.sortOrder < $1.sortOrder }
        }
        if let tagCol = try? await api.listTags(), sessionGeneration == gen {
            tags = tagCol.items
        }
        if let outs = try? await api.listOutcomes(status: "open"), sessionGeneration == gen {
            outcomes = outs
        }
    }

    func refreshTaskCounts() async {
        guard let api else { return }
        let gen = sessionGeneration
        if let counts = try? await api.taskCounts(), sessionGeneration == gen {
            taskCounts = counts.counts
            syncWidgetAndBadge()
        }
    }

    func defaultInboxListUUID() -> String? {
        lists.first(where: { $0.kind == "inbox" })?.id ?? lists.first?.id
    }

    func loadTasks(listId: String, reset: Bool) async {
        guard let api else { return }
        let sGen = sessionGeneration
        tasksGeneration += 1
        let tGen = tasksGeneration
        if reset {
            selectedListId = listId
            tasksNextCursor = nil
        }
        loadingTasks = true
        defer {
            if tasksGeneration == tGen { loadingTasks = false }
        }
        do {
            let col = try await api.listTasks(listId: listId, cursor: reset ? nil : tasksNextCursor, limit: 50)
            guard sessionGeneration == sGen, tasksGeneration == tGen else { return }
            if reset {
                tasks = col.items
            } else {
                let existing = Set(tasks.map(\.id))
                tasks.append(contentsOf: col.items.filter { !existing.contains($0.id) })
            }
            tasksNextCursor = col.nextCursor
            if let currentId = selectedTaskId, !tasks.contains(where: { $0.id == currentId }) {
                selectedTaskId = tasks.first?.id
            } else if selectedTaskId == nil {
                selectedTaskId = tasks.first?.id
            }
        } catch {
            if sessionGeneration == sGen && tasksGeneration == tGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func selectAdjacentTask(delta: Int) {
        let ordered = tasks.filter { $0.parentId == nil }
        guard !ordered.isEmpty else { return }
        guard let current = selectedTaskId,
              let idx = ordered.firstIndex(where: { $0.id == current }) else {
            selectedTaskId = ordered.first?.id
            return
        }
        let next = max(0, min(ordered.count - 1, idx + delta))
        selectedTaskId = ordered[next].id
        taskConflictMessage = nil
    }

    func createList(name: String, parentId: String? = nil) async {
        guard let api else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try await api.createList(name: trimmed, parentId: parentId)
            lists.append(created)
            selectedListId = created.id
            await loadTasks(listId: created.id, reset: true)
            showToast("已创建清单「\(created.name)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func renameList(id: String, name: String) async {
        guard let api else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await api.patchList(id: id, name: trimmed)
            if let idx = lists.firstIndex(where: { $0.id == id }) {
                lists[idx] = updated
            }
            showToast("已重命名清单")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func deleteList(id: String) async {
        guard let api else { return }
        do {
            try await api.deleteList(id: id)
            lists.removeAll { $0.id == id }
            if selectedListId == id {
                await loadTasks(listId: SmartListId.today.rawValue, reset: true)
            }
            showToast("已删除清单")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func createTag(name: String) async -> VitalTag? {
        guard let api else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = tags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        do {
            let created = try await api.createTag(name: trimmed)
            tags.append(created)
            return created
        } catch {
            showToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    func createTaskQuick(
        title: String,
        useAI: Bool = false,
        listId: String? = nil,
        dueYmd: String? = nil,
        dueAt: Date? = nil,
        startAt: Date? = nil,
        isAllDay: Bool = true,
        priority: Int = 0,
        notes: String = "",
        parentId: String? = nil
    ) async -> VitalTask? {
        guard let api else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let resolvedList = (listId?.hasPrefix("smart:") == false ? listId : nil) ?? defaultInboxListUUID()

        do {
            let created: VitalTask
            if useAI {
                let targetList = (listId?.hasPrefix("smart:") == false) ? listId : nil
                let smartList = (listId?.hasPrefix("smart:") == true) ? listId : nil
                created = try await api.createTaskFromText(
                    text: trimmed,
                    listId: targetList,
                    smartListId: smartList
                )
            } else {
                guard let resolvedList else {
                    showToast("请先同步清单后再新建任务", isError: true)
                    return nil
                }
                var body: [String: Any] = [
                    "title": trimmed,
                    "listId": resolvedList,
                    "priority": priority,
                    "isAllDay": isAllDay,
                    "timezone": session?.user.timezone ?? TimeZone.current.identifier,
                ]
                if !notes.isEmpty { body["notes"] = notes }
                if let parentId { body["parentId"] = parentId }
                if let startAt { body["startAt"] = VitalDate.formatISO(startAt) }
                if let dueAt {
                    body["dueAt"] = VitalDate.formatISO(dueAt)
                } else if let dueYmd {
                    body["dueYmd"] = dueYmd
                }
                created = try await api.createTask(body: body)
            }
            markLocalMutation()
            tasks.insert(created, at: 0)
            mergeTodayTasksInPlace([created])
            if parentId == nil { selectedTaskId = created.id }
            await refreshTaskCounts()
            if activeSection == .schedule {
                await refreshSchedule()
            }
            showToast("已创建任务「\(created.title)」")
            return created
        } catch VitalError.network {
            if !useAI, let resolvedList {
                var payload: [String: String] = [
                    "title": trimmed,
                    "listId": resolvedList,
                    "priority": "\(priority)",
                    "isAllDay": isAllDay ? "true" : "false",
                ]
                if let dueYmd { payload["dueYmd"] = dueYmd }
                if !notes.isEmpty { payload["notes"] = notes }
                enqueueOffline(OfflineOperation(kind: .createTask, payload: payload))
                showToast("当前离线，任务已入队，联网后自动提交")
            } else {
                showToast("当前网络不可用，无法使用 AI 解析新建", isError: true)
            }
            return nil
        } catch {
            showToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    /// Optimistically flips completion state immediately and rolls back on failure (queues on network outage).
    func toggleTaskCompletion(_ task: VitalTask) async {
        guard let api else { return }
        let wasDone = (task.status == .done)
        var optimistic = task
        optimistic.status = wasDone ? .todo : .done
        optimistic.completedAt = wasDone ? nil : VitalDate.formatISOUTC(Date())

        // Instant UI update
        replaceTaskLocally(optimistic)
        adjustTodayCountOptimistically(delta: wasDone ? 1 : -1, task: task)

        do {
            if wasDone {
                let restored: VitalTask
                if let completionId = task.completionId {
                    restored = try await api.uncompleteTask(id: task.id, completionId: completionId)
                } else {
                    restored = try await api.patchTask(id: task.id, body: ["status": "todo"])
                }
                markLocalMutation()
                replaceTaskLocally(restored)
                showToast("已重新打开任务")
            } else {
                let res = try await api.completeTask(id: task.id)
                markLocalMutation()
                replaceTaskLocally(res.task)
                lastUndo = (taskId: task.id, completionId: res.undo.completionId, title: task.title)
                showToast("已完成「\(task.title)」", actionLabel: "撤销") { [weak self] in
                    Task { _ = await self?.undoLastCompletion() }
                }
            }
            await refreshTaskCounts()
        } catch VitalError.network {
            if wasDone {
                enqueueOffline(OfflineOperation(kind: .uncompleteTask, targetId: task.id, payload: ["completionId": task.completionId ?? ""]))
            } else {
                enqueueOffline(OfflineOperation(kind: .completeTask, targetId: task.id))
            }
            showToast("网络离线，状态已暂存，联网后自动同步")
        } catch {
            // Rollback optimistic change on server rejection
            replaceTaskLocally(task)
            adjustTodayCountOptimistically(delta: wasDone ? -1 : 1, task: task)
            showToast(error.localizedDescription, isError: true)
        }
    }

    private func adjustTodayCountOptimistically(delta: Int, task: VitalTask) {
        let current = taskCounts[SmartListId.today.rawValue] ?? widget.todayRemainingCount
        let next = max(0, current + delta)
        taskCounts[SmartListId.today.rawValue] = next
        syncWidgetAndBadge()
    }

    func undoLastCompletion() async -> Bool {
        guard let api, let undo = lastUndo else { return false }
        lastUndo = nil
        do {
            let restored = try await api.uncompleteTask(id: undo.taskId, completionId: undo.completionId)
            markLocalMutation()
            replaceTaskLocally(restored)
            await refreshTaskCounts()
            showToast("已撤销完成「\(undo.title)」")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func updateTask(
        _ task: VitalTask,
        fields: [String: Any],
        enforceVersion: Bool = true,
        silentToast: Bool = false
    ) async -> VitalTask? {
        guard let api else { return nil }
        guard !fields.isEmpty else { return task }
        var body = fields
        if enforceVersion {
            body["expectedUpdatedAt"] = task.updatedAt
        }
        taskConflictMessage = nil
        do {
            let updated = try await api.patchTask(id: task.id, body: body)
            markLocalMutation()
            replaceTaskLocally(updated)
            clearTaskDraft(taskId: task.id)
            if activeSection == .schedule {
                await refreshSchedule()
            }
            if !silentToast {
                showToast("任务已保存")
            }
            return updated
        } catch VitalError.conflict(let msg) {
            taskConflictMessage = msg
            showToast("任务已在其他设备更新，请刷新或覆盖保存", isError: true)
            return nil
        } catch {
            if !silentToast {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func reloadSingleTask(id: String) async -> VitalTask? {
        guard let api else { return nil }
        do {
            let fresh = try await api.getTask(id: id)
            replaceTaskLocally(fresh)
            taskConflictMessage = nil
            clearTaskDraft(taskId: id)
            return fresh
        } catch {
            showToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    func deleteTask(_ task: VitalTask) async {
        guard let api else { return }
        do {
            try await api.deleteTask(id: task.id)
            markLocalMutation()
            tasks.removeAll { $0.id == task.id }
            if selectedTaskId == task.id {
                selectedTaskId = tasks.first?.id
            }
            clearTaskDraft(taskId: task.id)
            if let dash = todayDashboard {
                let remaining = dash.tasks.filter { $0.id != task.id }
                todayDashboard = TodayDashboard(
                    outcomes: dash.outcomes,
                    tasks: remaining,
                    nextCursor: dash.nextCursor,
                    taskTotal: remaining.filter { $0.status == .todo || $0.status == .doing }.count,
                    doneTodayCount: dash.doneTodayCount,
                    pulse: dash.pulse,
                    now: dash.now,
                    generatedAt: dash.generatedAt
                )
            }
            await refreshTaskCounts()
            showToast("已删除任务")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func saveTaskDraft(_ draft: TaskDraft, immediate: Bool = false) {
        guard let session else { return }
        taskDrafts[draft.taskId] = draft
        accountStore.saveTaskDraft(draft, origin: session.origin, userId: session.user.id, immediate: immediate)
    }

    func clearTaskDraft(taskId: String) {
        taskDrafts.removeValue(forKey: taskId)
        guard let session else { return }
        accountStore.removeTaskDraft(taskId: taskId, origin: session.origin, userId: session.user.id)
    }

    private func replaceTaskLocally(_ updated: VitalTask) {
        if let idx = tasks.firstIndex(where: { $0.id == updated.id }) {
            tasks[idx] = updated
        }
        if let dash = todayDashboard {
            var copy = dash.tasks
            if let idx = copy.firstIndex(where: { $0.id == updated.id }) {
                copy[idx] = updated
            }
            todayDashboard = TodayDashboard(
                outcomes: dash.outcomes,
                tasks: copy,
                nextCursor: dash.nextCursor,
                taskTotal: copy.filter { $0.status == .todo || $0.status == .doing }.count,
                doneTodayCount: copy.filter { $0.status == .done }.count,
                pulse: dash.pulse,
                now: dash.now,
                generatedAt: dash.generatedAt
            )
            syncWidgetAndBadge()
        }
    }

    // MARK: - Schedule & Native EventKit Calendar Sync

    func refreshSchedule() async {
        guard let api else { return }
        let sGen = sessionGeneration
        scheduleGeneration += 1
        let cGen = scheduleGeneration
        loadingCalendar = true
        defer {
            if scheduleGeneration == cGen { loadingCalendar = false }
        }
        let cal = Calendar.current
        let startDay: Date
        let daysSpan: Int
        if scheduleMode == .day {
            startDay = cal.startOfDay(for: scheduleAnchorDate)
            daysSpan = 1
        } else {
            let weekday = cal.component(.weekday, from: scheduleAnchorDate) // 1=Sun, 2=Mon...
            let offset = weekStartsOnMonday ? ((weekday + 5) % 7) : (weekday - 1)
            startDay = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: scheduleAnchorDate)) ?? cal.startOfDay(for: scheduleAnchorDate)
            daysSpan = 7
        }
        guard let endDay = cal.date(byAdding: .day, value: daysSpan, to: startDay) else { return }
        do {
            let res = try await api.calendar(from: VitalDate.formatISOUTC(startDay), to: VitalDate.formatISOUTC(endDay))
            guard sessionGeneration == sGen, scheduleGeneration == cGen else { return }
            calendarInstances = res.instances
            syncWidgetAndBadge()
        } catch {
            if sessionGeneration == sGen && scheduleGeneration == cGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func refreshAvailableCalendars() async {
        availableCalendars = await calendarService.fetchAvailableCalendars()
    }

    func toggleCalendarSelection(_ calendarId: String) {
        guard let session else { return }
        var set: Set<String>
        if let existing = selectedCalendarIds {
            set = existing
        } else {
            set = Set(availableCalendars.filter { !$0.isSubscribed }.map(\.id))
        }
        if set.contains(calendarId) {
            set.remove(calendarId)
        } else {
            set.insert(calendarId)
        }
        selectedCalendarIds = set
        accountStore.saveSelectedCalendarIds(set, origin: session.origin, userId: session.user.id)
        if calendarSyncEnabled {
            Task { await syncMacCalendarNow(requestPermissionIfNeeded: false) }
        }
    }

    func syncMacCalendarNow(requestPermissionIfNeeded: Bool) async {
        guard let api else { return }
        let gen = sessionGeneration
        lastCalendarSyncAttemptAt = Date()
        if requestPermissionIfNeeded && calendarService.authorizationState == .notDetermined {
            let granted = await calendarService.requestFullAccess()
            if !granted {
                calendarSyncStatus = "日历权限未开启"
                calendarSyncEnabled = false
                return
            }
        }
        guard calendarService.authorizationState == .authorized else {
            calendarSyncStatus = calendarService.authorizationState.displayText
            return
        }
        await refreshAvailableCalendars()
        do {
            guard let payload = try await calendarService.readSyncPayload(selectedCalendarIds: selectedCalendarIds) else {
                calendarSyncStatus = "8 天内日程超过 200 条，请在设置中勾选需要同步的日历源"
                return
            }
            guard sessionGeneration == gen else { return }
            let result = try await api.syncDeviceCalendar(payload: payload)
            guard sessionGeneration == gen else { return }
            calendarLastSyncAt = Date()
            calendarSyncStatus = "已同步：新增 \(result.created) / 更新 \(result.updated) / 移除 \(result.removed)"
            if result.created > 0 || result.updated > 0 || result.removed > 0 {
                await refreshToday()
                await refreshSchedule()
            }
        } catch {
            calendarSyncStatus = "同步失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Inbox & Uploads

    func loadInbox(reset: Bool) async {
        guard let api else { return }
        let sGen = sessionGeneration
        inboxListGeneration += 1
        let lGen = inboxListGeneration
        if reset { inboxNextCursor = nil }
        loadingInbox = true
        defer {
            if inboxListGeneration == lGen { loadingInbox = false }
        }
        do {
            let col = try await api.listInbox(
                status: inboxFilter.queryValue,
                tagId: inboxTagFilter,
                cursor: reset ? nil : inboxNextCursor,
                limit: 50
            )
            guard sessionGeneration == sGen, inboxListGeneration == lGen else { return }
            if reset {
                inboxItems = col.items
            } else {
                let existing = Set(inboxItems.map(\.id))
                inboxItems.append(contentsOf: col.items.filter { !existing.contains($0.id) })
            }
            inboxNextCursor = col.nextCursor
            if selectedInboxId == nil || !inboxItems.contains(where: { $0.id == selectedInboxId }) {
                if let first = inboxItems.first {
                    await selectInboxItem(first.id)
                } else {
                    selectedInboxId = nil
                    selectedInboxDetail = nil
                    selectedInboxMarkdown = ""
                }
            }
        } catch {
            if sessionGeneration == sGen && inboxListGeneration == lGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func selectInboxItem(_ id: String) async {
        selectedInboxId = id
        selectedInboxDetail = inboxItems.first(where: { $0.id == id })
        selectedInboxMarkdown = ""
        guard let api else { return }
        let sGen = sessionGeneration
        inboxDetailGeneration += 1
        let dGen = inboxDetailGeneration
        loadingInboxBody = true
        defer {
            if inboxDetailGeneration == dGen { loadingInboxBody = false }
        }
        async let detailFetch = try? api.getInbox(id: id)
        async let mdFetch = try? api.getInboxMarkdown(id: id)
        let (detail, md) = await (detailFetch, mdFetch)
        guard sessionGeneration == sGen, inboxDetailGeneration == dGen, selectedInboxId == id else { return }
        if let detail {
            selectedInboxDetail = detail
            if let idx = inboxItems.firstIndex(where: { $0.id == id }) {
                inboxItems[idx] = detail
            }
        }
        if let md, !md.markdown.isEmpty {
            selectedInboxMarkdown = md.markdown
        } else {
            selectedInboxMarkdown = detail?.extractedText ?? selectedInboxDetail?.extractedText ?? ""
        }
    }

    func captureInbox(
        title: String,
        url: String?,
        markdown: String?,
        attachment: (data: Data, mime: String, filename: String)? = nil
    ) async {
        guard let api else { return }
        var body: [String: Any] = ["source": "manual"]
        let trimmedURL = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMd = markdown?.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            if let u = trimmedURL, !u.isEmpty, trimmedTitle.isEmpty {
                if let preview = try? await api.extractInbox(url: u) {
                    body["title"] = preview.title
                    body["originalUrl"] = preview.originalUrl ?? u
                    if let text = preview.extractedText { body["extractedText"] = text }
                    if let excerpt = preview.excerpt { body["excerpt"] = excerpt }
                    if let byline = preview.byline { body["byline"] = byline }
                    if let site = preview.siteName { body["siteName"] = site }
                } else {
                    body["title"] = u
                    body["originalUrl"] = u
                }
            } else {
                body["title"] = trimmedTitle.isEmpty ? (attachment?.filename ?? trimmedURL ?? "未命名收集") : trimmedTitle
                if let u = trimmedURL, !u.isEmpty { body["originalUrl"] = u }
            }
            if let md = trimmedMd, !md.isEmpty {
                body["markdown"] = md
            }
            var created = try await api.createInbox(body: body)
            if let attachment {
                created = try await uploadAndAttach(data: attachment.data, mime: attachment.mime, filename: attachment.filename, to: created)
            }
            markLocalMutation()
            inboxItems.insert(created, at: 0)
            await selectInboxItem(created.id)
            showToast("已保存到收集箱")
        } catch VitalError.network {
            if attachment == nil {
                var payload: [String: String] = ["title": trimmedTitle.isEmpty ? (trimmedURL ?? "离线收集") : trimmedTitle]
                if let u = trimmedURL, !u.isEmpty { payload["url"] = u }
                if let md = trimmedMd, !md.isEmpty { payload["markdown"] = md }
                enqueueOffline(OfflineOperation(kind: .createInbox, payload: payload))
                showToast("网络离线，收集已暂存，联网后自动同步")
            } else {
                showToast("离线状态下无法上传附件，请联网后重试", isError: true)
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func uploadAssetToSelectedInbox(data: Data, mime: String, filename: String) async {
        guard let item = selectedInboxDetail ?? inboxItems.first(where: { $0.id == selectedInboxId }) else { return }
        uploadingInboxAsset = true
        defer { uploadingInboxAsset = false }
        do {
            let updated = try await uploadAndAttach(data: data, mime: mime, filename: filename, to: item)
            markLocalMutation()
            selectedInboxDetail = updated
            if let idx = inboxItems.firstIndex(where: { $0.id == updated.id }) {
                inboxItems[idx] = updated
            }
            showToast("已附加「\(filename)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    private func uploadAndAttach(data: Data, mime: String, filename: String, to item: InboxItem) async throws -> InboxItem {
        guard let api else { throw VitalError.unauthorized }
        let uploaded = try await api.uploadFile(data: data, mime: mime, filename: filename)
        try await api.bindUpload(id: uploaded.id, ownerType: "inbox", ownerId: item.id)
        var assetsPayload: [[String: Any]] = (item.assets ?? []).enumerated().map { idx, a in
            ["attachmentId": a.attachmentId, "originalSrc": a.originalSrc, "sortOrder": idx]
        }
        assetsPayload.append([
            "attachmentId": uploaded.id,
            "originalSrc": filename,
            "sortOrder": assetsPayload.count,
        ])
        return try await api.patchInboxAssets(id: item.id, assets: assetsPayload)
    }

    func updateInboxItem(_ item: InboxItem, fields: [String: Any]) async {
        guard let api else { return }
        do {
            let updated = try await api.patchInbox(id: item.id, body: fields)
            markLocalMutation()
            if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                inboxItems[idx] = updated
            }
            if selectedInboxId == item.id {
                selectedInboxDetail = updated
                if let md = fields["markdown"] as? String {
                    selectedInboxMarkdown = md
                }
            }
            showToast("已更新收集条目")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func updateInboxStatus(_ item: InboxItem, status: String) async {
        await updateInboxItem(item, fields: ["status": status])
    }

    func convertInboxToTask(_ item: InboxItem) async {
        guard let api else { return }
        do {
            let res = try await api.convertInbox(id: item.id, listId: defaultInboxListUUID())
            markLocalMutation()
            if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                inboxItems[idx] = res.inbox
            }
            if selectedInboxId == item.id {
                selectedInboxDetail = res.inbox
            }
            mergeTodayTasksInPlace([res.task])
            await refreshTaskCounts()
            showToast("已转为待办「\(res.task.title)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func deleteInboxItem(_ item: InboxItem) async {
        guard let api else { return }
        do {
            try await api.deleteInbox(id: item.id)
            markLocalMutation()
            inboxItems.removeAll { $0.id == item.id }
            if selectedInboxId == item.id {
                selectedInboxId = inboxItems.first?.id
                if let next = selectedInboxId {
                    await selectInboxItem(next)
                } else {
                    selectedInboxDetail = nil
                    selectedInboxMarkdown = ""
                }
            }
            showToast("已删除收集条目")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func handleSystemServiceCapture(text: String?, fileURLs: [URL], imageData: (Data, String, String)? = nil) {
        quickCreatePendingMedia = nil
        if let imageData {
            quickCreatePendingMedia = imageData
            quickCreateInitialText = text ?? ""
            showQuickCreateInbox = true
            return
        }
        if let first = fileURLs.first {
            let mime = Self.mimeType(for: first)
            if let mime, let data = try? Data(contentsOf: first), data.count <= 25 * 1024 * 1024 {
                if mime.hasPrefix("text/") {
                    let content = String(data: data, encoding: .utf8) ?? ""
                    quickCreateInitialText = content.isEmpty ? first.lastPathComponent : "\(first.lastPathComponent)\n\n\(content.prefix(8000))"
                } else {
                    quickCreatePendingMedia = (data, mime, first.lastPathComponent)
                    quickCreateInitialText = first.lastPathComponent
                }
            } else {
                quickCreateInitialText = first.lastPathComponent
            }
            showQuickCreateInbox = true
            return
        }
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            quickCreateInitialText = trimmed
            showQuickCreateInbox = true
        }
    }

    static func mimeType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        case "md", "markdown": return "text/markdown"
        case "txt": return "text/plain"
        default: return nil
        }
    }

    // MARK: - Habits

    func refreshHabits() async {
        guard let api else { return }
        let gen = sessionGeneration
        loadingHabits = true
        defer { loadingHabits = false }
        do {
            let list = try await api.listHabits()
            guard sessionGeneration == gen else { return }
            habits = list
            let cal = Calendar.current
            let today = Date()
            let fromDate = cal.date(byAdding: .day, value: -34, to: today) ?? today
            let checkins = try await api.listHabitCheckins(from: VitalDate.ymd(fromDate), to: VitalDate.ymd(today))
            guard sessionGeneration == gen else { return }
            var mapped: [String: [String: Int]] = [:]
            for item in checkins.items {
                var dayMap: [String: Int] = [:]
                for d in item.days { dayMap[d.date] = d.done }
                mapped[item.habitId] = dayMap
            }
            habitCheckins = mapped
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func tickHabit(_ habit: VitalHabit) async {
        guard let api else { return }
        let original = habit
        let todayKey = VitalDate.ymd()
        let prevDayCount = habitCheckins[habit.id]?[todayKey] ?? habit.todayDone

        // Optimistic increment
        var optimistic = habit
        optimistic.todayDone += 1
        if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
            habits[idx] = optimistic
        }
        var map = habitCheckins[habit.id] ?? [:]
        map[todayKey] = optimistic.todayDone
        habitCheckins[habit.id] = map

        do {
            let updated = try await api.tickHabit(id: habit.id)
            markLocalMutation()
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = updated
            }
            var synced = habitCheckins[habit.id] ?? [:]
            synced[todayKey] = updated.todayDone
            habitCheckins[habit.id] = synced
            showToast("已打卡「\(habit.name)」")
        } catch VitalError.network {
            enqueueOffline(OfflineOperation(kind: .tickHabit, targetId: habit.id))
            showToast("当前离线，打卡已暂存，联网后自动同步")
        } catch {
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = original
            }
            var rollback = habitCheckins[habit.id] ?? [:]
            rollback[todayKey] = prevDayCount
            habitCheckins[habit.id] = rollback
            showToast(error.localizedDescription, isError: true)
        }
    }

    func createHabit(name: String, kind: String, targetCount: Int?, windowStart: String? = nil, windowEnd: String? = nil, outcomeId: String? = nil) async {
        guard let api else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            var created = try await api.createHabit(name: trimmed, kind: kind, targetCount: targetCount, outcomeId: outcomeId)
            if (windowStart != nil && !windowStart!.isEmpty) || (windowEnd != nil && !windowEnd!.isEmpty) {
                var patch: [String: Any] = [:]
                if let ws = windowStart, !ws.isEmpty { patch["windowStart"] = ws }
                if let we = windowEnd, !we.isEmpty { patch["windowEnd"] = we }
                if !patch.isEmpty {
                    created = try await api.patchHabit(id: created.id, body: patch)
                }
            }
            markLocalMutation()
            habits.append(created)
            showToast("已新建习惯「\(created.name)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func updateHabit(
        _ habit: VitalHabit,
        name: String,
        targetCount: Int?,
        windowStart: String?,
        windowEnd: String?,
        active: Bool,
        outcomeId: String?
    ) async {
        guard let api else { return }
        var body: [String: Any] = [
            "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "active": active,
            "windowStart": (windowStart?.isEmpty == false) ? windowStart! : NSNull(),
            "windowEnd": (windowEnd?.isEmpty == false) ? windowEnd! : NSNull(),
            "outcomeId": (outcomeId?.isEmpty == false) ? outcomeId! : NSNull(),
        ]
        if habit.kind == "count", let targetCount {
            body["targetCount"] = targetCount
        }
        do {
            let updated = try await api.patchHabit(id: habit.id, body: body)
            markLocalMutation()
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = updated
            }
            showToast("已更新习惯「\(updated.name)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func deleteHabit(_ habit: VitalHabit) async {
        guard let api else { return }
        do {
            try await api.deleteHabit(id: habit.id)
            markLocalMutation()
            habits.removeAll { $0.id == habit.id }
            showToast("已删除习惯")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Reports & Review

    func refreshReports() async {
        guard let api else { return }
        let sGen = sessionGeneration
        reportGeneration += 1
        let rGen = reportGeneration
        loadingReports = true
        defer {
            if reportGeneration == rGen { loadingReports = false }
        }
        let anchorYmd = VitalDate.ymd(reportAnchorDate)
        do {
            async let listTask = api.listReports(type: reportPeriodType, limit: 50)
            async let currentTask = api.getCurrentReport(type: reportPeriodType, at: anchorYmd)
            async let overviewTask = api.getReportOverview(type: reportPeriodType, at: anchorYmd)
            let (col, current, overview) = try await (listTask, currentTask, overviewTask)
            guard sessionGeneration == sGen, reportGeneration == rGen else { return }
            reportList = col.items
            selectedReport = current
            reportOverview = overview
            reportConflictMessage = nil
            await loadReportReview(reportId: current.id)
        } catch {
            if sessionGeneration == sGen && reportGeneration == rGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func shiftReportPeriod(_ delta: Int) {
        let cal = Calendar.current
        let next: Date?
        switch reportPeriodType {
        case .daily:
            next = cal.date(byAdding: .day, value: delta, to: reportAnchorDate)
        case .weekly:
            next = cal.date(byAdding: .day, value: delta * 7, to: reportAnchorDate)
        case .monthly:
            next = cal.date(byAdding: .month, value: delta, to: reportAnchorDate)
        case .yearly:
            next = cal.date(byAdding: .year, value: delta, to: reportAnchorDate)
        }
        if let next {
            reportAnchorDate = next
            Task { await refreshReports() }
        }
    }

    func openReport(id: String) async {
        guard let api else { return }
        let sGen = sessionGeneration
        reportGeneration += 1
        let rGen = reportGeneration
        loadingReports = true
        defer {
            if reportGeneration == rGen { loadingReports = false }
        }
        do {
            let rep = try await api.getReport(id: id)
            guard sessionGeneration == sGen, reportGeneration == rGen else { return }
            selectedReport = rep
            reportConflictMessage = nil
            await loadReportReview(reportId: rep.id)
        } catch {
            if sessionGeneration == sGen && reportGeneration == rGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func loadReportReview(reportId: String) async {
        guard let api else { return }
        let sGen = sessionGeneration
        if let review = try? await api.getReportReview(id: reportId), sessionGeneration == sGen, selectedReport?.id == reportId {
            selectedReportReview = review
        }
    }

    func saveReport(_ report: VitalReport, title: String, bodyMd: String, silentToast: Bool = false) async -> VitalReport? {
        guard let api else { return nil }
        reportConflictMessage = nil
        do {
            let saved = try await api.patchReport(id: report.id, revision: report.revision, title: title, bodyMd: bodyMd)
            markLocalMutation()
            selectedReport = saved
            clearReportDraft(reportId: report.id)
            if !silentToast {
                showToast("复盘已保存（v\(saved.revision)）")
            }
            return saved
        } catch VitalError.conflict(let msg) {
            reportConflictMessage = msg
            showToast("复盘已在其他设备修改，可复制本机内容或刷新合并", isError: true)
            return nil
        } catch {
            if !silentToast {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func fillCurrentReport(_ report: VitalReport) async {
        guard let api else { return }
        do {
            let updated = try await api.fillReport(id: report.id, revision: report.revision)
            markLocalMutation()
            selectedReport = updated
            clearReportDraft(reportId: report.id)
            showToast("已填充本期任务与收集汇总")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func generateCurrentReportAI(_ report: VitalReport) async {
        guard let api else { return }
        do {
            let result = try await api.generateReport(id: report.id)
            if result.status == "queued" {
                showToast("已加入 AI 复盘生成队列，稍后自动同步")
            } else {
                showToast("当前服务端未开启 AI 复盘生成", isError: true)
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func saveReportDraft(reportId: String, title: String, bodyMd: String, baseRevision: Int, immediate: Bool = false) {
        guard let session else { return }
        let draft = ReportDraft(reportId: reportId, title: title, bodyMd: bodyMd, baseRevision: baseRevision, savedAt: Date())
        reportDrafts[reportId] = draft
        accountStore.saveReportDraft(draft, origin: session.origin, userId: session.user.id, immediate: immediate)
    }

    func clearReportDraft(reportId: String) {
        reportDrafts.removeValue(forKey: reportId)
        guard let session else { return }
        accountStore.removeReportDraft(reportId: reportId, origin: session.origin, userId: session.user.id)
    }

    // MARK: - Search

    func performSearch(query: String) async {
        guard let api else { return }
        let gen = sessionGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            quickSearchResults = SearchResults(tasks: [], outcomes: [], inbox: [])
            fullSearchHits = []
            return
        }
        searching = true
        defer { searching = false }
        async let fast = try? api.searchAll(query: trimmed, limit: 8)
        async let deep = try? api.search(query: trimmed, limit: 25)
        let (fastRes, deepRes) = await (fast, deep)
        guard sessionGeneration == gen else { return }
        if let fastRes { quickSearchResults = fastRes }
        if let deepRes { fullSearchHits = deepRes.items }
    }

    // MARK: - Widget, Notifications, Routing, Updates

    func syncWidgetAndBadge() {
        let openToday = (todayDashboard?.tasks ?? []).filter { $0.status == .todo || $0.status == .doing }
        widget.todayTasks = Array(openToday.prefix(8))
        let count = taskCounts[SmartListId.today.rawValue] ?? openToday.count
        widget.todayRemainingCount = count
        let now = Date()
        widget.nextEvent = calendarInstances
            .filter { instance in
                guard !instance.isAllDay, instance.status == .todo || instance.status == .doing else { return false }
                guard let start = VitalDate.parseISO(instance.occurrenceAt) else { return false }
                return start >= now.addingTimeInterval(-300)
            }
            .sorted { $0.occurrenceAt < $1.occurrenceAt }
            .first
        onBadgeChanged?(count)
    }

    func submitWidgetQuickCapture() async {
        let text = widget.quickInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        widget.saving = true
        widget.statusMessage = nil
        defer { widget.saving = false }

        switch widget.captureTarget {
        case .task:
            if await createTaskQuick(title: text, dueYmd: VitalDate.ymd()) != nil || !online {
                widget.quickInputText = ""
                widget.composeMode = false
                widget.statusMessage = online ? "已添加到今天" : "已离线暂存"
            } else {
                widget.statusMessage = "保存失败"
            }
        case .inbox:
            let isURL = text.hasPrefix("http://") || text.hasPrefix("https://")
            await captureInbox(
                title: isURL ? "" : String(text.prefix(80)),
                url: isURL ? text : nil,
                markdown: isURL ? nil : text
            )
            widget.quickInputText = ""
            widget.composeMode = false
            widget.statusMessage = "已存入收集箱"
        }
    }

    func openFromNotificationURL(_ raw: String) {
        let route = VitalProtocol.parseAppRoute(from: raw)
        switch route {
        case .today:
            onOpenMainWindow?(.today)
        case .todos(let listId, let taskId):
            onOpenMainWindow?(.todos)
            let targetList = listId ?? SmartListId.today.rawValue
            selectedTaskId = taskId
            Task { await loadTasks(listId: targetList, reset: true) }
        case .schedule:
            onOpenMainWindow?(.schedule)
            Task { await refreshSchedule() }
        case .inbox(let itemId):
            onOpenMainWindow?(.inbox)
            Task {
                await loadInbox(reset: true)
                if let itemId { await selectInboxItem(itemId) }
            }
        case .habits:
            onOpenMainWindow?(.habits)
            Task { await refreshHabits() }
        case .reports(let reportId):
            onOpenMainWindow?(.reports)
            Task {
                if let reportId {
                    await openReport(id: reportId)
                } else {
                    await refreshReports()
                }
            }
        }
    }

    func openWebInBrowser() {
        let base = session?.origin ?? serverOriginInput
        if let clean = try? VitalProtocol.normalizedOrigin(base), let url = URL(string: clean) {
            NSWorkspace.shared.open(url)
        }
    }

    private func scanLocalDueNotifications() {
        let candidates = (todayDashboard?.tasks ?? []) + tasks
        var unique: [String: VitalTask] = [:]
        for t in candidates { unique[t.id] = t }
        let fired = notificationEngine.scanDueTasks(
            Array(unique.values),
            stickyEnabled: stickyAlertsEnabled,
            systemNotificationsEnabled: systemNotificationsEnabled
        )
        if !fired.isEmpty {
            persistShownNotifications()
        }
    }

    private func persistShownNotifications() {
        guard let session else { return }
        accountStore.saveShownNotificationKeys(
            notificationEngine.exportShownKeys(),
            origin: session.origin,
            userId: session.user.id
        )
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
            showToast("登录启动设置失败：\(error.localizedDescription)", isError: true)
        }
    }

    func checkForUpdates() async {
        checkingUpdate = true
        updateStatusMessage = nil
        defer { checkingUpdate = false }
        do {
            if let info = try await UpdateChecker.checkForUpdates(transport: transport) {
                updateInfo = info
                updateStatusMessage = "发现新版本 \(info.version)"
            } else {
                updateInfo = nil
                updateStatusMessage = "当前已是最新版本（\(UpdateChecker.currentVersion)）"
            }
        } catch {
            updateStatusMessage = error.localizedDescription
        }
    }

    func showToast(_ message: String, isError: Bool = false, actionLabel: String? = nil, onAction: (() -> Void)? = nil) {
        toastDismissTask?.cancel()
        toast = ToastBanner(message: message, isError: isError, actionLabel: actionLabel, onAction: onAction)
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
