import AppKit
import Combine
import Foundation
import ServiceManagement
import SwiftUI

/// Lightweight snapshot for the low-memory Desktop Widget panel.
@MainActor
final class VitalWidgetState: ObservableObject {
    @Published var isAuthenticated: Bool = false
    @Published var todayTasks: [VitalTask] = []
    @Published var nextEvent: CalendarInstance?
    @Published var todayRemainingCount: Int = 0
    @Published var composeMode: Bool = false
    @Published var quickTaskTitle: String = ""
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
    @Published var inboxItems: [InboxItem] = []
    @Published var inboxNextCursor: String?
    @Published var loadingInbox: Bool = false
    @Published var selectedInboxId: String?
    @Published var selectedInboxMarkdown: String = ""
    @Published var loadingInboxBody: Bool = false

    // MARK: - Habits
    @Published var habits: [VitalHabit] = []
    @Published var habitCheckins: [String: [String: Int]] = [:]
    @Published var loadingHabits: Bool = false

    // MARK: - Reports
    @Published var reportPeriodType: ReportPeriodType = .daily
    @Published var reportList: [ReportListItem] = []
    @Published var selectedReport: VitalReport?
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
    var onOpenMainWindow: ((AppSection) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onShowStickyAlert: ((StickyAlertItem) -> Void)?
    var onBadgeChanged: ((Int) -> Void)?

    var windowVisible: Bool = false
    var asleep: Bool = false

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
            self.systemNotificationsEnabled = defaults.object(forKey: "vital.notify.system") as? Bool ?? true
            self.stickyAlertsEnabled = defaults.object(forKey: "vital.notify.sticky") as? Bool ?? true
            self.calendarSyncEnabled = defaults.object(forKey: "vital.calendar.sync") as? Bool ?? false
            self.serverOriginInput = defaults.string(forKey: "vital.origin") ?? VitalProtocol.defaultOrigin
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } else {
            self.appearance = .system
            self.showMenuBarIcon = true
            self.showDesktopWidget = false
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
            self?.scheduleIncrementalSync()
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

    // MARK: - Session Lifecycle

    func restoreSessionOnLaunch() {
        Task { await probeOidcAvailability() }
        guard let stored = try? KeychainStore.readSession() else { return }
        activateSession(stored, persistToKeychain: false)
    }

    func activateSession(_ newSession: StoredSession, persistToKeychain: Bool = true) {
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
                    guard let self, var current = self.session else { return }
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
                    self?.handleSessionExpired()
                }
            }
        )
        self.api = client
        self.widget.isAuthenticated = true

        // Load isolated account drafts and notification dedupe keys
        self.taskDrafts = accountStore.loadTaskDrafts(origin: newSession.origin, userId: newSession.user.id)
        self.reportDrafts = accountStore.loadReportDrafts(origin: newSession.origin, userId: newSession.user.id)
        self.notificationEngine.loadShownKeys(accountStore.loadShownNotificationKeys(origin: newSession.origin, userId: newSession.user.id))

        if persistToKeychain {
            syncSocket.start(origin: newSession.origin) { [weak client] in
                client?.accessToken ?? ""
            }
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

    func signOut() async {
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
        selectedInboxMarkdown = ""
        habits = []
        habitCheckins = [:]
        reportList = []
        selectedReport = nil
        reportOverview = nil
        taskDrafts = [:]
        reportDrafts = [:]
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
        async let todayLoad: Void = refreshToday()
        async let metaLoad: Void = refreshListsTagsOutcomes()
        async let countsLoad: Void = refreshTaskCounts()
        async let habitsLoad: Void = refreshHabits()
        async let tasksLoad: Void = loadTasks(listId: selectedListId, reset: true)
        async let calLoad: Void = refreshSchedule()
        _ = await (todayLoad, metaLoad, countsLoad, habitsLoad, tasksLoad, calLoad)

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
        syncSocket.reconnectIfNeeded()
        Task {
            await pullIncrementalSync()
            if calendarSyncEnabled {
                await syncMacCalendarNow(requestPermissionIfNeeded: false)
            }
        }
    }

    func refreshIfStaleOnWindowReopen() {
        guard isAuthenticated else { return }
        let stale = Date().timeIntervalSince(lastFullRefreshAt ?? .distantPast) > 30
        if stale {
            Task { await refreshActiveSection() }
        }
    }

    /// Releases heavy secondary lists when the main window closes so background resident footprint stays low.
    func trimMemoryForClosedMainWindow() {
        selectedInboxMarkdown = ""
        selectedOutcomeDetail = nil
        fullSearchHits = []
        if inboxItems.count > 40 {
            inboxItems = Array(inboxItems.prefix(40))
            inboxNextCursor = nil
        }
    }

    private func scheduleIncrementalSync() {
        syncDebounceTask?.cancel()
        syncDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await self?.pullIncrementalSync()
        }
    }

    func pullIncrementalSync() async {
        guard let api, let session else { return }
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

        if !changedTasks.isEmpty {
            mergeTasks(changedTasks)
            await refreshToday()
            await refreshTaskCounts()
            if activeSection == .schedule {
                await refreshSchedule()
            }
        }
        if !changedInbox.isEmpty && activeSection == .inbox {
            mergeInbox(changedInbox)
        }
        if !changedReports.isEmpty && activeSection == .reports {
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
            } else if map[item.id] != nil {
                map[item.id] = item
            } else if item.listId == selectedListId {
                map[item.id] = item
            }
        }
        tasks = map.values.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.createdAt > rhs.createdAt
        }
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

    // MARK: - Today & Energy

    func refreshToday() async {
        guard let api else { return }
        loadingToday = true
        defer { loadingToday = false }
        do {
            let dashboard = try await api.getToday()
            var allTasks = dashboard.tasks
            var cursor = dashboard.nextCursor
            var guardPages = 0
            while let next = cursor, !next.isEmpty, guardPages < 6 {
                guardPages += 1
                let page = try await api.listTasks(listId: SmartListId.today.rawValue, cursor: next, limit: 100)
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
            if let logs = try? await api.listEnergyLogs(date: VitalDate.ymd()) {
                self.todayEnergyLogs = logs.items
            }
            syncWidgetAndBadge()
        } catch {
            showToast(error.localizedDescription, isError: true)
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
        do {
            selectedOutcomeDetail = try await api.getOutcomeDetail(id: outcomeId)
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Lists, Tags & Tasks

    func refreshListsTagsOutcomes() async {
        guard let api else { return }
        if let listCol = try? await api.listLists() {
            lists = listCol.items.filter { !$0.isArchived }.sorted { $0.sortOrder < $1.sortOrder }
        }
        if let tagCol = try? await api.listTags() {
            tags = tagCol.items
        }
        if let outs = try? await api.listOutcomes(status: "open") {
            outcomes = outs
        }
    }

    func refreshTaskCounts() async {
        guard let api else { return }
        if let counts = try? await api.taskCounts() {
            taskCounts = counts.counts
            syncWidgetAndBadge()
        }
    }

    func defaultInboxListUUID() -> String? {
        lists.first(where: { $0.kind == "inbox" })?.id ?? lists.first?.id
    }

    func loadTasks(listId: String, reset: Bool) async {
        guard let api else { return }
        if reset {
            selectedListId = listId
            tasksNextCursor = nil
        }
        loadingTasks = true
        defer { loadingTasks = false }
        do {
            let col = try await api.listTasks(listId: listId, cursor: reset ? nil : tasksNextCursor, limit: 50)
            if reset {
                tasks = col.items
            } else {
                let existing = Set(tasks.map(\.id))
                tasks.append(contentsOf: col.items.filter { !existing.contains($0.id) })
            }
            tasksNextCursor = col.nextCursor
            if let currentId = selectedTaskId, !tasks.contains(where: { $0.id == currentId }) {
                selectedTaskId = tasks.first?.id
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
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

    func createTaskQuick(
        title: String,
        useAI: Bool = false,
        listId: String? = nil,
        dueYmd: String? = nil,
        dueAt: Date? = nil,
        isAllDay: Bool = true,
        priority: Int = 0,
        notes: String = "",
        parentId: String? = nil
    ) async -> VitalTask? {
        guard let api else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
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
                guard let resolvedList = (listId?.hasPrefix("smart:") == false ? listId : nil) ?? defaultInboxListUUID() else {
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
                if let dueAt {
                    body["dueAt"] = VitalDate.formatISO(dueAt)
                } else if let dueYmd {
                    body["dueYmd"] = dueYmd
                }
                created = try await api.createTask(body: body)
            }
            tasks.insert(created, at: 0)
            selectedTaskId = created.id
            await refreshToday()
            await refreshTaskCounts()
            if activeSection == .schedule {
                await refreshSchedule()
            }
            showToast("已创建任务「\(created.title)」")
            return created
        } catch {
            showToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    func toggleTaskCompletion(_ task: VitalTask) async {
        guard let api else { return }
        do {
            if task.status == .done {
                if let completionId = task.completionId {
                    let restored = try await api.uncompleteTask(id: task.id, completionId: completionId)
                    replaceTaskLocally(restored)
                } else {
                    let restored = try await api.patchTask(id: task.id, body: ["status": "todo"])
                    replaceTaskLocally(restored)
                }
                showToast("已重新打开任务")
            } else {
                let res = try await api.completeTask(id: task.id)
                replaceTaskLocally(res.task)
                lastUndo = (taskId: task.id, completionId: res.undo.completionId, title: task.title)
                showToast("已完成「\(task.title)」", actionLabel: "撤销") { [weak self] in
                    Task { await self?.undoLastCompletion() }
                }
            }
            await refreshToday()
            await refreshTaskCounts()
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func undoLastCompletion() async -> Bool {
        guard let api, let undo = lastUndo else { return false }
        lastUndo = nil
        do {
            let restored = try await api.uncompleteTask(id: undo.taskId, completionId: undo.completionId)
            replaceTaskLocally(restored)
            await refreshToday()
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
        enforceVersion: Bool = true
    ) async -> VitalTask? {
        guard let api else { return nil }
        var body = fields
        if enforceVersion {
            body["expectedUpdatedAt"] = task.updatedAt
        }
        taskConflictMessage = nil
        do {
            let updated = try await api.patchTask(id: task.id, body: body)
            replaceTaskLocally(updated)
            clearTaskDraft(taskId: task.id)
            await refreshToday()
            await refreshTaskCounts()
            if activeSection == .schedule {
                await refreshSchedule()
            }
            return updated
        } catch VitalError.conflict(let msg) {
            taskConflictMessage = msg
            showToast("任务已在其他设备更新，请刷新或强制覆盖", isError: true)
            return nil
        } catch {
            showToast(error.localizedDescription, isError: true)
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
            tasks.removeAll { $0.id == task.id }
            if selectedTaskId == task.id {
                selectedTaskId = tasks.first?.id
            }
            clearTaskDraft(taskId: task.id)
            await refreshToday()
            await refreshTaskCounts()
            showToast("已删除任务")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func saveTaskDraft(taskId: String, title: String, notes: String, baseUpdatedAt: String) {
        guard let session else { return }
        let draft = TaskDraft(taskId: taskId, title: title, notes: notes, baseUpdatedAt: baseUpdatedAt, savedAt: Date())
        taskDrafts[taskId] = draft
        accountStore.saveTaskDraft(draft, origin: session.origin, userId: session.user.id)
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
        if let dash = todayDashboard, let idx = dash.tasks.firstIndex(where: { $0.id == updated.id }) {
            var copy = dash.tasks
            copy[idx] = updated
            todayDashboard = TodayDashboard(
                outcomes: dash.outcomes,
                tasks: copy,
                nextCursor: dash.nextCursor,
                taskTotal: dash.taskTotal,
                doneTodayCount: dash.doneTodayCount,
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
        loadingCalendar = true
        defer { loadingCalendar = false }
        let cal = Calendar.current
        let startDay: Date
        let daysSpan: Int
        if scheduleMode == .day {
            startDay = cal.startOfDay(for: scheduleAnchorDate)
            daysSpan = 1
        } else {
            let weekday = cal.component(.weekday, from: scheduleAnchorDate)
            let mondayOffset = (weekday + 5) % 7
            startDay = cal.date(byAdding: .day, value: -mondayOffset, to: cal.startOfDay(for: scheduleAnchorDate)) ?? cal.startOfDay(for: scheduleAnchorDate)
            daysSpan = 7
        }
        guard let endDay = cal.date(byAdding: .day, value: daysSpan, to: startDay) else { return }
        do {
            let res = try await api.calendar(from: VitalDate.formatISOUTC(startDay), to: VitalDate.formatISOUTC(endDay))
            calendarInstances = res.instances
            syncWidgetAndBadge()
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func syncMacCalendarNow(requestPermissionIfNeeded: Bool) async {
        guard let api else { return }
        lastCalendarSyncAttemptAt = Date()
        if requestPermissionIfNeeded && calendarService.authorizationState == .notDetermined {
            let granted = await calendarService.requestFullAccess()
            if !granted {
                calendarSyncStatus = "日历权限未开启"
                return
            }
        }
        guard calendarService.authorizationState == .authorized else {
            calendarSyncStatus = calendarService.authorizationState.displayText
            return
        }
        do {
            guard let payload = try calendarService.readSyncPayload() else {
                calendarSyncStatus = "8 天内日程超过 200 条，已跳过本轮同步以保护数据"
                return
            }
            let result = try await api.syncDeviceCalendar(payload: payload)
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

    // MARK: - Inbox

    func loadInbox(reset: Bool) async {
        guard let api else { return }
        if reset { inboxNextCursor = nil }
        loadingInbox = true
        defer { loadingInbox = false }
        do {
            let col = try await api.listInbox(
                status: inboxFilter.queryValue,
                cursor: reset ? nil : inboxNextCursor,
                limit: 50
            )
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
                    selectedInboxMarkdown = ""
                }
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func selectInboxItem(_ id: String) async {
        selectedInboxId = id
        selectedInboxMarkdown = ""
        guard let api else { return }
        loadingInboxBody = true
        defer { loadingInboxBody = false }
        do {
            let md = try await api.getInboxMarkdown(id: id)
            if selectedInboxId == id {
                selectedInboxMarkdown = md.markdown
            }
        } catch {
            if let fallback = inboxItems.first(where: { $0.id == id })?.extractedText {
                selectedInboxMarkdown = fallback
            }
        }
    }

    func captureInbox(title: String, url: String?, markdown: String?) async {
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
                body["title"] = trimmedTitle.isEmpty ? (trimmedURL ?? "未命名收集") : trimmedTitle
                if let u = trimmedURL, !u.isEmpty { body["originalUrl"] = u }
            }
            if let md = trimmedMd, !md.isEmpty {
                body["markdown"] = md
            }
            let created = try await api.createInbox(body: body)
            inboxItems.insert(created, at: 0)
            await selectInboxItem(created.id)
            showToast("已保存到收集箱")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func updateInboxStatus(_ item: InboxItem, status: String) async {
        guard let api else { return }
        do {
            let updated = try await api.patchInbox(id: item.id, body: ["status": status])
            if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                inboxItems[idx] = updated
            }
            showToast("已更新收集状态")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func convertInboxToTask(_ item: InboxItem) async {
        guard let api else { return }
        do {
            let res = try await api.convertInbox(id: item.id, listId: defaultInboxListUUID())
            if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                inboxItems[idx] = res.inbox
            }
            await refreshToday()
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
            inboxItems.removeAll { $0.id == item.id }
            if selectedInboxId == item.id {
                selectedInboxId = inboxItems.first?.id
                if let next = selectedInboxId {
                    await selectInboxItem(next)
                } else {
                    selectedInboxMarkdown = ""
                }
            }
            showToast("已删除收集条目")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func handleSystemServiceCapture(text: String?, fileURLs: [URL]) {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = fileURLs.first {
            let content = (try? String(contentsOf: first, encoding: .utf8)) ?? ""
            quickCreateInitialText = content.isEmpty ? first.lastPathComponent : "\(first.lastPathComponent)\n\n\(content.prefix(4000))"
        } else {
            quickCreateInitialText = trimmed
        }
        if !quickCreateInitialText.isEmpty {
            showQuickCreateInbox = true
        }
    }

    // MARK: - Habits

    func refreshHabits() async {
        guard let api else { return }
        loadingHabits = true
        defer { loadingHabits = false }
        do {
            habits = try await api.listHabits()
            let cal = Calendar.current
            let today = Date()
            let fromDate = cal.date(byAdding: .day, value: -34, to: today) ?? today
            let checkins = try await api.listHabitCheckins(from: VitalDate.ymd(fromDate), to: VitalDate.ymd(today))
            var mapped: [String: [String: Int]] = [:]
            for item in checkins.items {
                var dayMap: [String: Int] = [:]
                for d in item.days { dayMap[d.date] = d.done }
                mapped[item.habitId] = dayMap
            }
            habitCheckins = mapped
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func tickHabit(_ habit: VitalHabit) async {
        guard let api else { return }
        do {
            let updated = try await api.tickHabit(id: habit.id)
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = updated
            }
            let todayKey = VitalDate.ymd()
            var map = habitCheckins[habit.id] ?? [:]
            map[todayKey] = updated.todayDone
            habitCheckins[habit.id] = map
            showToast("已打卡「\(habit.name)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func createHabit(name: String, kind: String, targetCount: Int?) async {
        guard let api else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try await api.createHabit(name: trimmed, kind: kind, targetCount: targetCount, outcomeId: nil)
            habits.append(created)
            showToast("已新建习惯「\(created.name)」")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func deleteHabit(_ habit: VitalHabit) async {
        guard let api else { return }
        do {
            try await api.deleteHabit(id: habit.id)
            habits.removeAll { $0.id == habit.id }
            showToast("已删除习惯")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Reports

    func refreshReports() async {
        guard let api else { return }
        loadingReports = true
        defer { loadingReports = false }
        do {
            async let listTask = api.listReports(type: reportPeriodType, limit: 50)
            async let currentTask = api.getCurrentReport(type: reportPeriodType)
            async let overviewTask = api.getReportOverview(type: reportPeriodType)
            let (col, current, overview) = try await (listTask, currentTask, overviewTask)
            reportList = col.items
            selectedReport = current
            reportOverview = overview
            reportConflictMessage = nil
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func openReport(id: String) async {
        guard let api else { return }
        loadingReports = true
        defer { loadingReports = false }
        do {
            selectedReport = try await api.getReport(id: id)
            reportConflictMessage = nil
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func saveReport(_ report: VitalReport, title: String, bodyMd: String) async -> VitalReport? {
        guard let api else { return nil }
        reportConflictMessage = nil
        do {
            let saved = try await api.patchReport(id: report.id, revision: report.revision, title: title, bodyMd: bodyMd)
            selectedReport = saved
            clearReportDraft(reportId: report.id)
            showToast("复盘已保存（v\(saved.revision)）")
            return saved
        } catch VitalError.conflict(let msg) {
            reportConflictMessage = msg
            showToast("复盘已在其他设备修改，请先刷新再合并", isError: true)
            return nil
        } catch {
            showToast(error.localizedDescription, isError: true)
            return nil
        }
    }

    func fillCurrentReport(_ report: VitalReport) async {
        guard let api else { return }
        do {
            let updated = try await api.fillReport(id: report.id, revision: report.revision)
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

    func saveReportDraft(reportId: String, title: String, bodyMd: String, baseRevision: Int) {
        guard let session else { return }
        let draft = ReportDraft(reportId: reportId, title: title, bodyMd: bodyMd, baseRevision: baseRevision, savedAt: Date())
        reportDrafts[reportId] = draft
        accountStore.saveReportDraft(draft, origin: session.origin, userId: session.user.id)
    }

    func clearReportDraft(reportId: String) {
        reportDrafts.removeValue(forKey: reportId)
        guard let session else { return }
        accountStore.removeReportDraft(reportId: reportId, origin: session.origin, userId: session.user.id)
    }

    // MARK: - Search

    func performSearch(query: String) async {
        guard let api else { return }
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
            .sorted { ($0.occurrenceAt) < ($1.occurrenceAt) }
            .first
        onBadgeChanged?(count)
    }

    func submitWidgetQuickTask() async {
        let title = widget.quickTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        widget.saving = true
        widget.statusMessage = nil
        defer { widget.saving = false }
        if await createTaskQuick(title: title, dueYmd: VitalDate.ymd()) != nil {
            widget.quickTaskTitle = ""
            widget.composeMode = false
            widget.statusMessage = "已添加到今天"
        } else {
            widget.statusMessage = "保存失败"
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
