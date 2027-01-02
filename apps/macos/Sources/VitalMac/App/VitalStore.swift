import AppKit
import Foundation
import MarkdownEngine
import Observation
import ServiceManagement
import SwiftUI

/// Lightweight snapshot for the low-memory Desktop Widget panel.
@MainActor
@Observable
final class VitalWidgetState {
    enum CaptureTarget: String, CaseIterable, Identifiable {
        case task = "待办"
        case inbox = "收集"
        var id: String { rawValue }
    }

    var isAuthenticated: Bool = false
    var todayTasks: [VitalTask] = []
    var nextEvent: CalendarInstance?
    var todayRemainingCount: Int = 0
    var inboxPendingCount: Int = 0
    var composeMode: Bool = false
    @ObservationIgnored private(set) var editVersion = 0
    var captureTarget: CaptureTarget = .task {
        didSet { if oldValue != captureTarget { editVersion += 1 } }
    }
    var quickInputText: String = "" {
        didSet { if oldValue != quickInputText { editVersion += 1 } }
    }
    var saving: Bool = false
    var statusMessage: String?
    var composeFocusNonce: Int = 0
}

@MainActor
@Observable
final class VitalStore {
    // MARK: - Auth & Connection
    var session: StoredSession? {
        didSet {
            let next: TimeZone
            if let tzId = session?.user.timezone, let tz = TimeZone(identifier: tzId) {
                next = tz
            } else {
                next = .current
            }
            if userTimeZone != next {
                userTimeZone = next
                recomputeTrackedOverdueBoundary(now: Date())
                lastDueScanKey = nil
            } else if oldValue?.user.notifications != session?.user.notifications {
                lastDueScanKey = nil
            }
        }
    }
    private(set) var userTimeZone: TimeZone = .current
    var serverOriginInput: String = VitalProtocol.defaultOrigin
    var oidcAvailable: Bool = true
    var authLoading: Bool = false
    var authError: String?
    var online: Bool = true
    var wsState: SyncSocketClient.ConnectionState = .disconnected

    var isAuthenticated: Bool { session != nil }
    var hasActiveWebAuthSession: Bool { oidcAuthenticator.hasActiveWebAuthSession }

    // MARK: - Navigation & Layout
    enum RootSheet: String, Identifiable {
        case commandPalette
        case quickCreateTask
        case quickCreateInbox
        var id: String { rawValue }
    }

    var activeSection: AppSection = .today
    var sidebarCollapsed: Bool = false
    var activeRootSheet: RootSheet? = nil
    @ObservationIgnored private var pendingRootSheetTask: Task<Void, Never>?

    func presentRootSheet(_ sheet: RootSheet?) {
        pendingRootSheetTask?.cancel()
        pendingRootSheetTask = nil
        guard let sheet else {
            if activeRootSheet != nil {
                activeRootSheet = nil
            }
            return
        }
        if activeRootSheet == sheet {
            return
        }
        if activeRootSheet != nil {
            let gen = sessionGeneration
            activeRootSheet = nil
            pendingRootSheetTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled, let self, self.sessionGeneration == gen else { return }
                self.pendingRootSheetTask = nil
                self.activeRootSheet = sheet
            }
        } else {
            activeRootSheet = sheet
        }
    }

    var showCommandPalette: Bool {
        get { activeRootSheet == .commandPalette }
        set {
            if newValue {
                presentRootSheet(.commandPalette)
            } else if activeRootSheet == .commandPalette {
                presentRootSheet(nil)
            }
        }
    }

    var showQuickCreateTask: Bool {
        get { activeRootSheet == .quickCreateTask }
        set {
            if newValue {
                presentRootSheet(.quickCreateTask)
            } else if activeRootSheet == .quickCreateTask {
                presentRootSheet(nil)
            }
        }
    }

    var showQuickCreateInbox: Bool {
        get { activeRootSheet == .quickCreateInbox }
        set {
            if newValue {
                presentRootSheet(.quickCreateInbox)
            } else if activeRootSheet == .quickCreateInbox {
                presentRootSheet(nil)
            }
        }
    }
    var quickCreateInitialText: String = ""
    var quickCreatePendingMedia: [InboxMedia] = []
    var toast: ToastBanner?
    var selectedOutcomeDetail: OutcomeDetail?

    // MARK: - Preferences (persisted in UserDefaults unless disabled for tests)
    var appearance: AppearanceMode {
        didSet {
            guard oldValue != appearance else { return }
            if persistPreferences { UserDefaults.standard.set(appearance.rawValue, forKey: "vital.appearance") }
            onAppearanceChanged?(appearance)
        }
    }
    var showMenuBarIcon: Bool {
        didSet {
            guard oldValue != showMenuBarIcon else { return }
            if persistPreferences { UserDefaults.standard.set(showMenuBarIcon, forKey: "vital.menubar") }
            onMenuBarVisibilityChanged?(showMenuBarIcon)
        }
    }
    var showDesktopWidget: Bool {
        didSet {
            guard oldValue != showDesktopWidget else { return }
            if persistPreferences { UserDefaults.standard.set(showDesktopWidget, forKey: "vital.widget") }
            onWidgetVisibilityChanged?(showDesktopWidget)
        }
    }
    var globalHotKeyEnabled: Bool {
        didSet {
            guard oldValue != globalHotKeyEnabled else { return }
            if persistPreferences { UserDefaults.standard.set(globalHotKeyEnabled, forKey: "vital.hotkey.enabled") }
            onGlobalHotKeyChanged?(globalHotKeyEnabled)
        }
    }
    var systemNotificationsEnabled: Bool {
        didSet {
            guard oldValue != systemNotificationsEnabled else { return }
            lastDueScanKey = nil
            if persistPreferences { UserDefaults.standard.set(systemNotificationsEnabled, forKey: "vital.notify.system") }
        }
    }
    var stickyAlertsEnabled: Bool {
        didSet {
            guard oldValue != stickyAlertsEnabled else { return }
            lastDueScanKey = nil
            if persistPreferences { UserDefaults.standard.set(stickyAlertsEnabled, forKey: "vital.notify.sticky") }
        }
    }
    private(set) var calendarSyncEnabled = false
    @ObservationIgnored private var calendarPreferences: CalendarSyncPreferences?
    @ObservationIgnored private var calendarConfigurationGeneration = 0
    var liveMarkdownEditorEnabled: Bool {
        didSet {
            guard oldValue != liveMarkdownEditorEnabled else { return }
            if persistPreferences { UserDefaults.standard.set(liveMarkdownEditorEnabled, forKey: "vital.editor.liveMarkdown") }
        }
    }
    var launchAtLogin: Bool = false
    var calendarAuthState: CalendarSyncService.AuthState = .notDetermined
    var calendarSyncStatus: String = "未同步"
    var calendarLastSyncAt: Date?
    var availableCalendars: [CalendarSourceInfo] = []
    var selectedCalendarIds: Set<String>? = nil
    private(set) var calendarSelectionUnavailable = false

    // MARK: - Offline Queue
    @ObservationIgnored let offlineWrites: OfflineWriteQueue
    var offlineQueue: [OfflineOperation] { offlineWrites.items }
    var flushingOfflineQueue: Bool { offlineWrites.isFlushing }

    // MARK: - Today
    var todayDashboard: TodayDashboard? {
        didSet {
            if oldValue?.tasks != todayDashboard?.tasks {
                todayTasksRevision &+= 1
                recomputeTrackedOverdueBoundary(now: Date())
            }
        }
    }
    @ObservationIgnored private(set) var todayTasksRevision: Int = 0
    var overdueBoundaryTick: Int = 0
    @ObservationIgnored private var nextTrackedOverdueBoundary: Date?
    @ObservationIgnored private var trackedBoundaryRevisions: (Int, Int, String) = (-1, -1, "")
    @ObservationIgnored private var lastDueScanKey: (Int, Int, Int)? = nil
    var todayCompletedTasks: [VitalTask] = [] {
        didSet { if oldValue != todayCompletedTasks { todayCompletedTasksRevision &+= 1 } }
    }
    @ObservationIgnored private(set) var todayCompletedTasksRevision: Int = 0
    var todayEnergyLogs: [EnergyLog] = []
    var loadingToday: Bool = false
    /// Hot in-place floating inspector drawer state shared across Today, Schedule, and Inbox (zero page switching).
    var todayInspectorTaskId: String?
    var inspectorSection: AppSection?
    var todayInspectorTasks: [String: VitalTask] = [:]
    var loadingTodayInspectorTask: Bool = false

    /// Mirrors visible task order on `TodayView` (overdue -> regular -> done) for ↑/↓ keyboard stepping while drawer is open.
    @ObservationIgnored var visibleTodayTaskIds: [String] = []

    // MARK: - Todos
    enum TaskDraftSyncMode {
        case clear
        case preserveEditorManaged
        case mergeExternalPatch
    }

    struct ExternalTaskPatchNotice: Equatable {
        let nonce = UUID()
        let taskId: String
        let previousUpdatedAt: String
        let updatedAt: String
        let changedFields: Set<String>
        var clearsDirtyIfMatchesSavedAt: Date? = nil
    }

    var lists: [VitalList] = []
    var tags: [VitalTag] = []
    var outcomes: [VitalOutcome] = []
    var taskCounts: [String: Int] = [:]
    var selectedListId: String = SmartListId.today.rawValue
    var tasks: [VitalTask] = [] {
        didSet {
            if oldValue != tasks {
                tasksRevision &+= 1
                recomputeTrackedOverdueBoundary(now: Date())
            }
        }
    }
    @ObservationIgnored private(set) var tasksRevision: Int = 0
    var tasksNextCursor: String?
    var loadingTasks: Bool = false
    var selectedTaskId: String?
    var taskDrafts: [String: TaskDraft] = [:]
    var taskConflictByTaskId: [String: String] = [:]
    var currentDayKey: String = VitalDate.ymd()
    var externalTaskPatches: [String: ExternalTaskPatchNotice] = [:]

    var hasTaskConflicts: Bool { !taskConflictByTaskId.isEmpty }

    func taskConflict(for taskId: String) -> String? {
        taskConflictByTaskId[taskId]
    }

    func setTaskConflict(_ message: String?, for taskId: String) {
        if let message, !message.isEmpty {
            taskConflictByTaskId[taskId] = message
        } else {
            taskConflictByTaskId.removeValue(forKey: taskId)
        }
    }

    /// Compatibility accessor scoped strictly to the foreground actively edited task.
    var taskConflictMessage: String? {
        get { activeEditedTaskId.flatMap { taskConflictByTaskId[$0] } }
        set {
            if let active = activeEditedTaskId {
                setTaskConflict(newValue, for: active)
            } else if newValue == nil {
                taskConflictByTaskId = [:]
            }
        }
    }

    /// Mirrors the currently visible grouped/filtered/sorted top-level task order from `TodosView`.
    @ObservationIgnored var visibleOrderedTaskIds: [String] = []

    // MARK: - Schedule
    enum ScheduleMode: String, CaseIterable, Identifiable {
        case day = "日"
        case week = "周"
        var id: String { rawValue }
    }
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

    // MARK: - Inbox
    var inboxFilter: InboxFilterStatus = .unread
    var inboxTagFilter: String? = nil
    var inboxItems: [InboxItem] = []
    var inboxNextCursor: String?
    var loadingInbox: Bool = false
    var selectedInboxId: String?
    var selectedInboxDetail: InboxItem?
    var selectedInboxMarkdown: String = ""
    var loadedInboxBodyId: String? = nil
    var activeEditedInboxId: String? = nil
    var inboxRemoteUpdatedIds: Set<String> = []
    var loadingInboxBody: Bool = false
    var uploadingInboxAsset: Bool = false
    private(set) var inboxDraftIds: Set<String> = []

    // MARK: - Habits
    var habits: [VitalHabit] = []
    var habitCheckins: [String: [String: Int]] = [:]
    var loadingHabits: Bool = false

    // MARK: - Reports
    var reportPeriodType: ReportPeriodType = .daily
    var reportAnchorDate: Date = Date()
    var reportList: [ReportListItem] = []
    var reportsNextCursor: String?
    var loadingMoreReports: Bool = false
    var selectedReport: VitalReport?
    var selectedReportReview: ReportReview?
    var reportReviewError: String? = nil
    var reportOverview: ReportOverview?
    var reportDrafts: [String: ReportDraft] = [:]
    var reportConflictByReportId: [String: String] = [:]
    var reportLastFlushedSavedAt: [String: Date] = [:]
    var loadingReports: Bool = false

    func reportConflict(for reportId: String) -> String? {
        reportConflictByReportId[reportId]
    }

    func setReportConflict(_ message: String?, for reportId: String) {
        if let message, !message.isEmpty {
            reportConflictByReportId[reportId] = message
        } else {
            reportConflictByReportId.removeValue(forKey: reportId)
        }
    }

    /// Compatibility accessor scoped to `selectedReport?.id`.
    var reportConflictMessage: String? {
        get { selectedReport.flatMap { reportConflictByReportId[$0.id] } }
        set {
            if let currentId = selectedReport?.id {
                setReportConflict(newValue, for: currentId)
            } else if newValue == nil {
                if !reportConflictByReportId.isEmpty {
                    reportConflictByReportId = [:]
                }
            }
        }
    }

    // MARK: - Lazy Entity Title Hydration
    /// Bounded cache mapping `"\(kind):\(id)"` (e.g. `"task:<uuid>"`, `"inbox:<uuid>"`) to resolved display titles.
    var resolvedEntityTitles: [String: String] = [:]

    // MARK: - Search & Updates
    var quickSearchResults: SearchResults = SearchResults(tasks: [], outcomes: [], inbox: [])
    var fullSearchHits: [SearchHit] = []
    var searching: Bool = false
    var updateInfo: ReleaseUpdateInfo?
    var checkingUpdate: Bool = false
    var updateStatusMessage: String?

    // MARK: - Services & Callbacks
    @ObservationIgnored let widget = VitalWidgetState()
    @ObservationIgnored let oidcAuthenticator = OIDCAuthenticator()
    @ObservationIgnored let accountStore: AccountStore
    @ObservationIgnored let calendarService = CalendarSyncService()
    @ObservationIgnored let notificationEngine = NotificationEngine()
    @ObservationIgnored let syncSocket = SyncSocketClient()

    @ObservationIgnored var onAppearanceChanged: ((AppearanceMode) -> Void)?
    @ObservationIgnored var onWidgetVisibilityChanged: ((Bool) -> Void)?
    @ObservationIgnored var onMenuBarVisibilityChanged: ((Bool) -> Void)?
    @ObservationIgnored var onGlobalHotKeyChanged: ((Bool) -> Void)?
    @ObservationIgnored var onOpenMainWindow: ((AppSection) -> Void)?
    @ObservationIgnored var onOpenSettings: (() -> Void)?
    @ObservationIgnored var onShowStickyAlert: ((StickyAlertItem) -> Void)?
    @ObservationIgnored var onClearStickyAlerts: (() -> Void)?
    @ObservationIgnored var onBadgeChanged: ((Int) -> Void)?
    @ObservationIgnored var onDraftsClearedWhileWindowHidden: (() -> Void)?

    @ObservationIgnored var windowVisible: Bool = false
    @ObservationIgnored var asleep: Bool = false

    // MARK: - Generation Guards & Deduplication
    private(set) var sessionGeneration: Int = 0
    @ObservationIgnored private var todayGeneration: Int = 0
    @ObservationIgnored private var tasksGeneration: Int = 0
    @ObservationIgnored private var inboxListGeneration: Int = 0
    @ObservationIgnored private var inboxDetailGeneration: Int = 0
    @ObservationIgnored private var habitsGeneration: Int = 0
    @ObservationIgnored private var reportGeneration: Int = 0
    @ObservationIgnored private var scheduleGeneration: Int = 0
    @ObservationIgnored private var searchGeneration: Int = 0
    @ObservationIgnored private var deepLinkGeneration: Int = 0
    @ObservationIgnored private var outcomeDetailGeneration: Int = 0
    @ObservationIgnored private var inspectorLoadGeneration: Int = 0
    @ObservationIgnored private var lastDeepLinkNavigationAt: Date?
    @ObservationIgnored private var inFlightTaskIds = Set<String>()
    @ObservationIgnored private var inFlightScheduleShiftIds = Set<String>()
    @ObservationIgnored private var inFlightHabitIds = Set<String>()
    @ObservationIgnored private var inFlightDetachedFlushes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var resolvedEntityTitleOrder: [String] = []
    private var resolvedTaskEmbeds: [String: ReportTaskEmbed] = [:]
    private var resolvedInboxEmbeds: [String: ReportInboxEmbed] = [:]
    @ObservationIgnored private var entityTitleInFlight = Set<String>()
    @ObservationIgnored private var entityTitleMissing = Set<String>()
    @ObservationIgnored private var entityTitlePendingQueue: [(kind: String, id: String, key: String)] = []
    @ObservationIgnored private var entityTitleActiveTasks: [String: Task<Void, Never>] = [:]
    private static let maxResolvedEntityTitles = 200
    private static let maxConcurrentEntityTitleFetches = 4
    private static let maxPendingEntityTitleQueue = 64
    @ObservationIgnored private var pinnedInPlaceTaskId: String?
    @ObservationIgnored private var hasConnectedWebSocketOnce: Bool = false
    @ObservationIgnored private let incrementalSync = IncrementalSync()
    @ObservationIgnored private var syncingCalendar: Bool = false
    @ObservationIgnored private var syncingCalendarGen: Int?
    @ObservationIgnored private var pendingCalendarSync: Bool = false
    @ObservationIgnored private var pendingCalendarForceUpload: Bool = false
    @ObservationIgnored private var pendingCalendarRequestPermission: Bool = false
    @ObservationIgnored private var uploadingInboxAssetGen: Int?
    @ObservationIgnored private var loadingMoreReportsGen: Int?
    @ObservationIgnored private var inboxTrimmedOnClose: Bool = false
    @ObservationIgnored private var pendingDayRollover: Bool = false

    private struct PendingInboxUpload {
        let itemId: String
        let media: InboxMedia
    }
    @ObservationIgnored private var pendingInboxUploadQueue: [PendingInboxUpload] = []
    @ObservationIgnored private var savingInboxEdits: Set<String> = []
    @ObservationIgnored private var lastKnownYMD: String = VitalDate.ymd()
    @ObservationIgnored private var lastLocalMutationAt: Date?

    enum UndoAction {
        case completeTask(taskId: String, completionId: String, title: String, completedUpdatedAt: String? = nil)
        case deleteTask(taskId: String, title: String)
    }

    @ObservationIgnored private let transport: URLSession
    @ObservationIgnored private let persistPreferences: Bool
    @ObservationIgnored private var sessionPersistedToKeychain: Bool = false
    @ObservationIgnored private var api: VitalAPI?
    @ObservationIgnored private var lastUndo: UndoAction?
    @ObservationIgnored private var lastFullRefreshAt: Date?
    @ObservationIgnored private var lastCalendarSyncAttemptAt: Date?
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var widgetStatusDismissTask: Task<Void, Never>?
    @ObservationIgnored private var calendarChangeDebounceTask: Task<Void, Never>?

    init(
        transport: URLSession = VitalAPI.defaultSession,
        baseStorageDirectory: URL? = nil,
        persistPreferences: Bool = true
    ) {
        self.transport = transport
        self.persistPreferences = persistPreferences
        self.accountStore = AccountStore(baseDirectory: baseStorageDirectory)
        self.offlineWrites = OfflineWriteQueue(storage: accountStore)

        if persistPreferences {
            let defaults = UserDefaults.standard
            self.appearance = AppearanceMode(rawValue: defaults.string(forKey: "vital.appearance") ?? "") ?? .system
            self.showMenuBarIcon = defaults.object(forKey: "vital.menubar") as? Bool ?? true
            self.showDesktopWidget = defaults.object(forKey: "vital.widget") as? Bool ?? false
            self.globalHotKeyEnabled = defaults.object(forKey: "vital.hotkey.enabled") as? Bool ?? true
            self.systemNotificationsEnabled = defaults.object(forKey: "vital.notify.system") as? Bool ?? true
            self.stickyAlertsEnabled = defaults.object(forKey: "vital.notify.sticky") as? Bool ?? true
            self.liveMarkdownEditorEnabled = defaults.object(forKey: "vital.editor.liveMarkdown") as? Bool ?? true
            self.serverOriginInput = defaults.string(forKey: "vital.origin") ?? VitalProtocol.defaultOrigin
            self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } else {
            self.appearance = .system
            self.showMenuBarIcon = true
            self.showDesktopWidget = false
            self.globalHotKeyEnabled = true
            self.systemNotificationsEnabled = true
            self.stickyAlertsEnabled = true
            self.liveMarkdownEditorEnabled = true
        }

        offlineWrites.onError = { [weak self] message in self?.showToast(message, isError: true) }
        accountStore.setIssueHandler { [weak self] url, issue in
            guard let self, let session = self.session else { return }
            let directory = self.accountStore.accountDirectory(origin: session.origin, userId: session.user.id)
            guard directory.path == url.deletingLastPathComponent().path else { return }
            let message: String
            switch issue {
            case .unreadable: message = "无法读取本机数据，已保护原文件。请检查磁盘权限。"
            case .incompatible: message = "部分本机数据无法解析。已恢复可读记录并保留原件。"
            case .writeFailed: message = "本机数据写入失败，请检查磁盘空间和权限后重试。"
            }
            self.showToast(message, isError: true, actionLabel: "打开目录") { [weak self] in
                guard self?.session?.origin == session.origin, self?.session?.user.id == session.user.id else { return }
                NSWorkspace.shared.open(directory)
            }
        }

        notificationEngine.onTriggerStickyAlert = { [weak self] item in
            self?.onShowStickyAlert?(item)
        }
        notificationEngine.onOpenURL = { [weak self] url in
            self?.openFromNotificationURL(url)
        }

        syncSocket.onStateChanged = { [weak self] state in
            guard let self else { return }
            if self.wsState != state {
                self.wsState = state
            }
            if state == .connected {
                if self.hasConnectedWebSocketOnce {
                    let gen = self.sessionGeneration
                    Task { [weak self] in
                        guard let self, self.sessionGeneration == gen else { return }
                        await self.pullIncrementalSync()
                        if self.sessionGeneration == gen && !self.offlineQueue.isEmpty {
                            await self.flushOfflineQueue()
                        }
                    }
                }
                self.hasConnectedWebSocketOnce = true
            }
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

        calendarService.onCalendarStoreChanged = { [weak self] in
            guard let self, self.isAuthenticated, self.calendarSyncEnabled else { return }
            self.calendarChangeDebounceTask?.cancel()
            self.calendarChangeDebounceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                self?.calendarChangeDebounceTask = nil
                await self?.syncMacCalendarNow(requestPermissionIfNeeded: false)
            }
        }
    }

    /// Tracks auto-saving drafts only (`taskDrafts` / `reportDrafts`); manual-save inbox drafts persist
    /// immediately on close via `flushDraftsSync()` and must not stall window close waiting for auto-save.
    var hasUnsavedWork: Bool {
        !taskDrafts.isEmpty || !reportDrafts.isEmpty
    }

    var hasFlushableUnsavedWork: Bool {
        let hasFlushableTasks = taskDrafts.keys.contains { taskConflictByTaskId[$0] == nil }
        let hasFlushableReports = reportDrafts.keys.contains { reportConflictByReportId[$0] == nil }
        return hasFlushableTasks || hasFlushableReports
    }

    var weekStartsOnMonday: Bool {
        (session?.user.weekStartsOn ?? 1) == 1
    }

    @discardableResult
    func flushDraftsSync() -> Bool {
        let saved = accountStore.flushAllSync()
        if persistPreferences {
            KeychainStore.flushSync()
        }
        return saved
    }

    private func markLocalMutation() {
        lastLocalMutationAt = Date()
    }

    private func recomputeTrackedOverdueBoundary(now: Date) {
        let todayTasks = (todayDashboard?.tasks ?? []).filter { $0.habitId == nil }
        let todayBoundary = TodayTaskBuckets.earliestOverdueBoundary(
            in: todayTasks,
            now: now,
            timeZone: userTimeZone
        )
        let todosBoundary = TodayTaskBuckets.earliestOverdueBoundary(
            in: tasks,
            now: now,
            timeZone: userTimeZone
        )
        switch (todayBoundary, todosBoundary) {
        case let (a?, b?): nextTrackedOverdueBoundary = min(a, b)
        case let (a?, nil): nextTrackedOverdueBoundary = a
        case let (nil, b?): nextTrackedOverdueBoundary = b
        case (nil, nil): nextTrackedOverdueBoundary = nil
        }
        trackedBoundaryRevisions = (todayTasksRevision, tasksRevision, userTimeZone.identifier)
    }

    private func advanceOverdueBoundaryIfNeeded(now: Date = Date()) {
        let currentRevisions = (todayTasksRevision, tasksRevision, userTimeZone.identifier)
        if trackedBoundaryRevisions != currentRevisions {
            recomputeTrackedOverdueBoundary(now: now)
            return
        }
        if let boundary = nextTrackedOverdueBoundary, now >= boundary {
            overdueBoundaryTick &+= 1
            recomputeTrackedOverdueBoundary(now: now)
        }
    }

    // MARK: - Session Lifecycle

    func restoreSessionOnLaunch() async {
        let gen = sessionGeneration
        Task { await probeOidcAvailability() }
        guard let stored = await KeychainStore.readSessionAsync() else { return }
        guard sessionGeneration == gen, session == nil else { return }
        // Start WebSocket, bootstrap data, and keep persisting future refreshed tokens — only skip redundant initial Keychain write.
        activateSession(stored, persistToKeychain: true, writeInitialKeychain: false)
    }

    func activateSession(
        _ newSession: StoredSession,
        persistToKeychain: Bool = true,
        writeInitialKeychain: Bool = true
    ) {
        accountStore.flushAllSync()
        oidcAuthenticator.clearPendingAttempt()
        sessionGeneration += 1
        let gen = sessionGeneration
        if session != nil {
            syncSocket.stop()
            api?.invalidateRefreshToken()
            clearInMemoryUserData()
        }

        let shouldPersistKeychain = persistToKeychain && persistPreferences
        self.sessionPersistedToKeychain = shouldPersistKeychain
        self.session = newSession
        self.lastDueScanKey = nil
        let todayKey = VitalDate.ymd(Date(), timeZone: userTimeZone)
        self.lastKnownYMD = todayKey
        if self.currentDayKey != todayKey {
            self.currentDayKey = todayKey
        }
        self.serverOriginInput = newSession.origin
        if persistPreferences {
            UserDefaults.standard.set(newSession.origin, forKey: "vital.origin")
        }
        if shouldPersistKeychain && writeInitialKeychain {
            KeychainStore.saveSessionAsync(newSession)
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
                    if shouldPersistKeychain {
                        KeychainStore.saveSessionAsync(current)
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

        // Load isolated account drafts, offline queue, cached lists, calendar filter, and notification dedupe keys
        self.taskDrafts = accountStore.loadTaskDrafts(origin: newSession.origin, userId: newSession.user.id)
        self.reportDrafts = accountStore.loadReportDrafts(origin: newSession.origin, userId: newSession.user.id)
        self.inboxDraftIds = Set(accountStore.loadInboxDrafts(origin: newSession.origin, userId: newSession.user.id).keys)
        offlineWrites.bind(to: newSession)
        self.lists = accountStore.loadCachedLists(origin: newSession.origin, userId: newSession.user.id)
        resetCalendarContext(for: newSession)
        let authState = calendarService.authorizationState
        if self.calendarAuthState != authState {
            self.calendarAuthState = authState
        }
        self.notificationEngine.activeAccountScope = "\(newSession.origin.lowercased())|\(newSession.user.id)"
        self.notificationEngine.loadShownKeys(accountStore.loadShownNotificationKeys(origin: newSession.origin, userId: newSession.user.id))

        if persistToKeychain {
            syncSocket.start(
                origin: newSession.origin,
                tokenProvider: { [weak client] in client?.accessToken ?? "" },
                tokenRefresher: { [weak client] failedToken in
                    guard let client else { return nil }
                    return try? await client.refreshAccessTokenIfNeeded(failedToken: failedToken)
                }
            )
            Task {
                guard sessionGeneration == gen else { return }
                await bootstrapAll()
            }
        }
    }

    func refreshUserProfile() async {
        guard let api, session != nil else { return }
        let gen = sessionGeneration
        if let profile = try? await api.me(), sessionGeneration == gen, var current = session {
            if current.user != profile {
                current.user = profile
                session = current
                if sessionPersistedToKeychain {
                    KeychainStore.saveSessionAsync(current)
                }
            }
            let todayKey = VitalDate.ymd(Date(), timeZone: userTimeZone)
            lastKnownYMD = todayKey
            if currentDayKey != todayKey {
                currentDayKey = todayKey
            }
        }
    }

    func refreshCalendarAuthState() {
        let next = calendarService.authorizationState
        if calendarAuthState != next {
            calendarAuthState = next
        }
        if next == .authorized && availableCalendars.isEmpty && isAuthenticated {
            Task { await refreshAvailableCalendars() }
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
            let fallbackOrigin = try VitalProtocol.normalizedOrigin(serverOriginInput)
            let targetOrigin = oidcAuthenticator.lastOrigin ?? fallbackOrigin
            let response = try await oidcAuthenticator.redeemManualCode(code, transport: transport)
            let stored = StoredSession(
                origin: targetOrigin,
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
        guard !isAuthenticated, !oidcAuthenticator.hasActiveWebAuthSession else { return }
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

    @discardableResult
    func updateUserPreferences(
        displayName: String? = nil,
        weekStartsOn: Int? = nil,
        timezone: String? = nil,
        convertArchiveOnComplete: Bool? = nil,
        notifications: [String: Any]? = nil
    ) async -> Bool {
        guard let api, session != nil else { return false }
        let gen = sessionGeneration
        var body: [String: Any] = [:]
        if let displayName {
            let trimmed = String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50))
            if !trimmed.isEmpty {
                body["displayName"] = trimmed
            }
        }
        if let weekStartsOn { body["weekStartsOn"] = weekStartsOn }
        if let timezone, !timezone.isEmpty { body["timezone"] = timezone }
        if let convertArchiveOnComplete { body["convertArchiveOnComplete"] = convertArchiveOnComplete }
        if let notifications, !notifications.isEmpty { body["notifications"] = notifications }
        guard !body.isEmpty else { return false }

        do {
            let updated = try await api.updateMe(body: JSONPatch(body))
            guard sessionGeneration == gen, var latestSession = session else { return false }
            if latestSession.user != updated {
                latestSession.user = updated
                session = latestSession
                if sessionPersistedToKeychain {
                    KeychainStore.saveSessionAsync(latestSession)
                }
            }
            let updatedDayKey = VitalDate.ymd(Date(), timeZone: userTimeZone)
            lastKnownYMD = updatedDayKey
            if currentDayKey != updatedDayKey {
                currentDayKey = updatedDayKey
            }
            if activeSection == .schedule {
                await refreshSchedule()
            }
            guard sessionGeneration == gen else { return false }
            showToast("已保存账号偏好设置")
            return true
        } catch {
            guard sessionGeneration == gen else { return false }
            showToast(error.localizedDescription, isError: true)
            return false
        }
    }

    func signOut() async {
        accountStore.flushAllSync()
        oidcAuthenticator.clearPendingAttempt()
        let shouldClearKeychain = sessionPersistedToKeychain
        sessionGeneration += 1
        let currentSession = session
        let client = api
        syncSocket.stop()
        client?.invalidateRefreshToken()
        clearInMemoryUserData()
        if shouldClearKeychain {
            do {
                try KeychainStore.saveSession(nil)
            } catch {
                showToast("清除钥匙串登录态失败：\(error.localizedDescription)", isError: true)
            }
        }
        if let rt = currentSession?.refreshToken, !rt.isEmpty {
            try? await client?.logout(refreshToken: rt)
        }
    }

    private func handleSessionExpired() {
        accountStore.flushAllSync()
        oidcAuthenticator.clearPendingAttempt()
        let shouldClearKeychain = sessionPersistedToKeychain
        sessionGeneration += 1
        let client = api
        syncSocket.stop()
        client?.invalidateRefreshToken()
        clearInMemoryUserData()
        if shouldClearKeychain {
            do {
                try KeychainStore.saveSession(nil)
            } catch {
                showToast("清除钥匙串登录态失败：\(error.localizedDescription)", isError: true)
            }
        }
        authError = "登录会话已失效，请重新登录。"
    }

    private func clearInMemoryUserData() {
        incrementalSync.reset()
        sessionPersistedToKeychain = false
        lastLocalMutationAt = nil
        lastFullRefreshAt = nil
        nextTrackedOverdueBoundary = nil
        trackedBoundaryRevisions = (-1, -1, "")
        lastDueScanKey = nil
        calendarChangeDebounceTask?.cancel()
        calendarChangeDebounceTask = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toast = nil
        widgetStatusDismissTask?.cancel()
        widgetStatusDismissTask = nil
        lastUndo = nil
        resetCalendarContext(for: nil)
        visibleOrderedTaskIds = []
        inFlightTaskIds.removeAll()
        inFlightScheduleShiftIds.removeAll()
        inFlightHabitIds.removeAll()
        for work in inFlightDetachedFlushes.values { work.cancel() }
        inFlightDetachedFlushes.removeAll()
        resetEntityTitleHydrationCache()
        lastDeepLinkNavigationAt = nil
        inspectorLoadGeneration += 1
        pinnedInPlaceTaskId = nil
        hasConnectedWebSocketOnce = false
        uploadingInboxAssetGen = nil
        if uploadingInboxAsset { uploadingInboxAsset = false }
        loadingMoreReportsGen = nil
        if loadingMoreReports { loadingMoreReports = false }
        inboxTrimmedOnClose = false
        pendingInboxUploadQueue.removeAll()
        savingInboxEdits.removeAll()
        pendingDayRollover = false
        notificationEngine.reset()
        calendarService.resetSyncDigest()
        RemoteImageCache.shared.clear()
        MarkdownDocumentView.clearCache()
        MarkdownEngineCaches.clearAll()
        URLCache.shared.removeAllCachedResponses()
        accountStore.clearInMemoryCaches()
        onClearStickyAlerts?()

        presentRootSheet(nil)
        quickCreateInitialText = ""
        quickCreatePendingMedia = []
        if !taskConflictByTaskId.isEmpty { taskConflictByTaskId = [:] }
        if !externalTaskPatches.isEmpty { externalTaskPatches = [:] }
        if !reportConflictByReportId.isEmpty { reportConflictByReportId = [:] }
        if !reportLastFlushedSavedAt.isEmpty { reportLastFlushedSavedAt = [:] }
        session = nil
        api = nil
        selectedListId = SmartListId.today.rawValue
        inboxTagFilter = nil
        inboxFilter = .unread
        loadingToday = false
        loadingTasks = false
        loadingInbox = false
        loadingInboxBody = false
        loadingCalendar = false
        loadingHabits = false
        loadingReports = false
        searching = false
        widget.saving = false
        todayDashboard = nil
        todayCompletedTasks = []
        todayEnergyLogs = []
        todayInspectorTaskId = nil
        inspectorSection = nil
        todayInspectorTasks = [:]
        loadingTodayInspectorTask = false
        visibleTodayTaskIds = []
        lists = []
        tags = []
        outcomes = []
        taskCounts = [:]
        tasks = []
        tasksNextCursor = nil
        selectedTaskId = nil
        calendarInstances = []
        todayCalendarInstances = []
        inboxItems = []
        inboxNextCursor = nil
        selectedInboxId = nil
        selectedInboxDetail = nil
        selectedInboxMarkdown = ""
        loadedInboxBodyId = nil
        activeEditedInboxId = nil
        if !inboxRemoteUpdatedIds.isEmpty { inboxRemoteUpdatedIds = [] }
        habits = []
        habitCheckins = [:]
        reportList = []
        reportsNextCursor = nil
        selectedReport = nil
        selectedReportReview = nil
        if reportReviewError != nil { reportReviewError = nil }
        reportOverview = nil
        taskDrafts = [:]
        reportDrafts = [:]
        inboxDraftIds = []
        offlineWrites.bind(to: nil)
        selectedOutcomeDetail = nil
        let emptyQuick = SearchResults(tasks: [], outcomes: [], inbox: [])
        if quickSearchResults != emptyQuick { quickSearchResults = emptyQuick }
        if !fullSearchHits.isEmpty { fullSearchHits = [] }
        widget.isAuthenticated = false
        widget.todayTasks = []
        widget.nextEvent = nil
        widget.todayRemainingCount = 0
        widget.inboxPendingCount = 0
        widget.composeMode = false
        widget.quickInputText = ""
        widget.statusMessage = nil
        onBadgeChanged?(0)
        if !windowVisible {
            onDraftsClearedWhileWindowHidden?()
        }
    }

    // MARK: - Bootstrap & Incremental Sync

    func bootstrapAll() async {
        guard let api, let session else { return }
        let gen = sessionGeneration
        lastFullRefreshAt = Date()
        let authState = calendarService.authorizationState
        if calendarAuthState != authState {
            calendarAuthState = authState
        }
        if !offlineQueue.isEmpty {
            await flushOfflineQueue(force: true)
        }
        guard sessionGeneration == gen else { return }
        // Initialize sync cursor before full bootstrap so a later >5m sleep never skips remote changes permanently.
        if accountStore.loadSyncCursor(origin: session.origin, userId: session.user.id) == nil {
            if let headBatch = try? await api.getSyncChanges(since: VitalDate.formatISOUTC(Date()), limit: 1),
               sessionGeneration == gen {
                accountStore.saveSyncCursor(headBatch.nextSince, origin: session.origin, userId: session.user.id)
            }
        }
        guard sessionGeneration == gen else { return }
        async let profileLoad: Void = refreshUserProfile()
        async let todayLoad: Void = refreshToday()
        async let metaLoad: Void = refreshListsTagsOutcomes(includeOutcomes: false)
        async let countsLoad: Void = refreshTaskCounts()
        async let habitsLoad: Void = refreshHabits()
        async let tasksLoad: Void = loadBootstrapTasks()
        // `refreshSchedule()` on launch covers today and updates `todayCalendarInstances` — no duplicate `/tasks/calendar`.
        async let calLoad: Void = refreshSchedule()
        async let calListLoad: Void = refreshAvailableCalendars()
        _ = await (profileLoad, todayLoad, metaLoad, countsLoad, habitsLoad, tasksLoad, calLoad, calListLoad)

        guard sessionGeneration == gen else { return }
        if calendarSyncEnabled {
            await syncMacCalendarNow(requestPermissionIfNeeded: false)
        }
        guard sessionGeneration == gen else { return }
        scanLocalDueNotifications()
    }

    private func loadBootstrapTasks() async {
        let recentTodosDeepLink = activeSection == .todos
            && lastDeepLinkNavigationAt.map { Date().timeIntervalSince($0) < 5.0 } == true
        if recentTodosDeepLink {
            if selectedTaskId != nil {
                // `openTaskDeepLink` already owns loading the target list & task; avoid cancelling or wiping it.
                return
            }
            await loadTasks(listId: selectedListId, reset: true, preserveTaskId: selectedTaskId)
            return
        }
        await loadTasks(listId: selectedListId, reset: true)
    }

    func refreshActiveSection() async {
        guard api != nil else { return }
        let gen = sessionGeneration
        lastFullRefreshAt = Date()
        switch activeSection {
        case .today:
            await refreshToday()
            guard sessionGeneration == gen else { return }
            await refreshTodaySchedule()
            guard sessionGeneration == gen else { return }
            await refreshHabits()
        case .todos:
            await refreshListsTagsOutcomes()
            guard sessionGeneration == gen else { return }
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return }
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
        guard sessionGeneration == gen else { return }
        scanLocalDueNotifications()
    }

    func tick(now: Date = Date()) {
        guard isAuthenticated, !asleep else { return }
        // Delivery and time-dependent UI use cached data even without a network.
        let rolled = checkDayRolloverIfNeeded(now: now)
        advanceOverdueBoundaryIfNeeded(now: now)
        scanLocalDueNotifications(now: now, force: false)
        syncWidgetAndBadge()
        guard online, !rolled else { return }
        if offlineWrites.readyToFlush {
            let gen = sessionGeneration
            Task {
                guard sessionGeneration == gen else { return }
                await flushOfflineQueue()
            }
        }
        if wsState == .disconnected {
            syncSocket.reconnectIfNeeded()
        }
        // EventKit `.EKEventStoreChanged` triggers immediate sync; fallback interval is 10m to minimize XPC/battery wakeups.
        if calendarSyncEnabled {
            let elapsed = now.timeIntervalSince(lastCalendarSyncAttemptAt ?? .distantPast)
            if elapsed >= 600 {
                Task { await syncMacCalendarNow(requestPermissionIfNeeded: false) }
            }
        }
        if windowVisible && wsState != .connected {
            let sinceRefresh = now.timeIntervalSince(lastFullRefreshAt ?? .distantPast)
            if sinceRefresh >= 120 {
                Task { await pullIncrementalSync() }
            }
        }
    }

    @discardableResult
    func checkDayRolloverIfNeeded(now: Date = Date()) -> Bool {
        let nowYMD = VitalDate.ymd(now, timeZone: userTimeZone)
        if nowYMD != lastKnownYMD {
            let previousYMD = lastKnownYMD
            lastKnownYMD = nowYMD
            currentDayKey = nowYMD
            if !todayCompletedTasks.isEmpty { todayCompletedTasks = [] }
            if VitalDate.ymd(scheduleAnchorDate, timeZone: userTimeZone) == previousYMD {
                scheduleAnchorDate = now
            }
            if activeSection == .reports, let rep = selectedReport, reportDrafts[rep.id] != nil {
                showToast("新的一天已开始，可点击 > 切换至今日复盘")
            } else if VitalDate.ymd(reportAnchorDate, timeZone: userTimeZone) == previousYMD {
                VitalMarkdownEditorRegistry.commitActiveIME()
                reportAnchorDate = now
            }
            pendingDayRollover = true
        }

        guard pendingDayRollover, isAuthenticated, online, !asleep else { return false }
        pendingDayRollover = false
        let gen = sessionGeneration
        Task {
            guard sessionGeneration == gen else { return }
            await refreshToday()
            guard sessionGeneration == gen else { return }
            await refreshHabits()
            guard sessionGeneration == gen else { return }
            await refreshTodaySchedule()
            guard sessionGeneration == gen else { return }
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return }
            if activeSection == .schedule {
                await refreshSchedule()
            } else if activeSection == .todos && selectedListId.hasPrefix("smart:") {
                await loadTasks(listId: selectedListId, reset: true)
            } else if activeSection == .reports {
                if let rep = selectedReport, reportDrafts[rep.id] != nil {
                    await refreshReportListOnly()
                } else {
                    await refreshReports()
                }
            }
            if sessionGeneration == gen && calendarSyncEnabled {
                await syncMacCalendarNow(requestPermissionIfNeeded: false, forceUpload: true)
            }
        }
        return true
    }

    private func refreshReportListOnly() async {
        guard let api else { return }
        let sGen = sessionGeneration
        let rGen = reportGeneration
        let periodType = reportPeriodType
        if let col = try? await api.listReports(type: periodType, limit: 50),
           sessionGeneration == sGen, reportGeneration == rGen, reportPeriodType == periodType {
            reportList = col.items
            reportsNextCursor = col.nextCursor
            if let current = selectedReport, current.type == periodType {
                upsertReportListItem(from: current)
            }
        }
    }

    func handleWillSleep() {
        asleep = true
        syncSocket.pauseForSleep()
    }

    func handleWakeOrReconnect() {
        asleep = false
        entityTitleMissing.removeAll()
        // Update online flag without auto-reconnecting so `resumeFromWake()` triggers a single clean WebSocket connect.
        syncSocket.setOnline(online, autoReconnect: false)
        guard isAuthenticated else { return }
        guard online else {
            tick()
            return
        }
        syncSocket.resumeFromWake()
        let gen = sessionGeneration
        let rolled = checkDayRolloverIfNeeded()
        advanceOverdueBoundaryIfNeeded()
        scanLocalDueNotifications()
        syncWidgetAndBadge()
        Task {
            guard sessionGeneration == gen else { return }
            if !offlineQueue.isEmpty { await flushOfflineQueue(force: true) }
            // The rollover already scheduled a full refresh and a forced calendar sync.
            guard !rolled, sessionGeneration == gen else { return }
            await pullIncrementalSync()
            if sessionGeneration == gen && calendarSyncEnabled {
                await syncMacCalendarNow(requestPermissionIfNeeded: false)
            }
        }
    }

    func refreshIfStaleOnWindowReopen() {
        guard isAuthenticated else { return }
        refreshCalendarAuthState()
        advanceOverdueBoundaryIfNeeded()
        if let deepLinkAt = lastDeepLinkNavigationAt, Date().timeIntervalSince(deepLinkAt) < 3.0 {
            // A deep-link / notification navigation just opened the window and owns its targeted fetch;
            // skip spawning a concurrent stale refresh that would bump generation counters and clobber selection.
            return
        }
        if checkDayRolloverIfNeeded() { return }
        let stale = Date().timeIntervalSince(lastFullRefreshAt ?? .distantPast) > 30
        if stale || (activeSection == .reports && selectedReport == nil) || (activeSection == .todos && tasks.isEmpty) {
            Task { await refreshActiveSection() }
            return
        }
        // Restore trimmed secondary details & pagination on quick reopen (< 30s) so views never lose cursors or render blank.
        if activeSection == .inbox {
            if inboxTrimmedOnClose {
                inboxTrimmedOnClose = false
                Task { await loadInbox(reset: true) }
            } else if let id = selectedInboxId,
                      (selectedInboxDetail == nil || loadedInboxBodyId != id),
                      activeEditedInboxId != id {
                Task { await selectInboxItem(id) }
            }
        } else if activeSection == .habits && !habits.isEmpty && habitCheckins.isEmpty {
            Task { await refreshHabits() }
        }
    }

    /// Releases heavy secondary caches when the main window closes so background resident footprint stays low.
    func trimMemoryForClosedMainWindow() {
        inboxDetailGeneration += 1
        outcomeDetailGeneration += 1
        loadingInboxBody = false
        selectedInboxMarkdown = ""
        selectedInboxDetail = nil
        loadedInboxBodyId = nil
        selectedOutcomeDetail = nil
        visibleTodayTaskIds = []
        visibleOrderedTaskIds = []
        if !fullSearchHits.isEmpty { fullSearchHits = [] }
        let emptyQuick = SearchResults(tasks: [], outcomes: [], inbox: [])
        if quickSearchResults != emptyQuick { quickSearchResults = emptyQuick }
        RemoteImageCache.shared.clear()
        MarkdownDocumentView.clearCache()
        MarkdownEngineCaches.clearAll()
        URLCache.shared.removeAllCachedResponses()
        if let insp = todayInspectorTaskId, taskDrafts[insp] == nil {
            todayInspectorTaskId = nil
            inspectorSection = nil
            loadingTodayInspectorTask = false
        }
        if !hasUnsavedWork {
            todayInspectorTasks = [:]
            reportList = []
            reportsNextCursor = nil
            selectedReport = nil
            selectedReportReview = nil
            if reportReviewError != nil { reportReviewError = nil }
            reportOverview = nil
            if !reportLastFlushedSavedAt.isEmpty { reportLastFlushedSavedAt.removeAll() }
            habitCheckins = [:]
            if selectedListId != SmartListId.today.rawValue {
                tasks = []
                tasksNextCursor = nil
            }
        } else if !todayInspectorTasks.isEmpty {
            todayInspectorTasks = todayInspectorTasks.filter { taskDrafts[$0.key] != nil }
        }
        if inboxItems.count > 20 {
            inboxItems = Array(inboxItems.prefix(20))
            inboxNextCursor = nil
            inboxTrimmedOnClose = true
        }
    }

    private func handleRemoteInvalidate() {
        // Suppress immediate self-echo full reloads triggered by our own local mutations (< 1.2s ago).
        let isSelfEcho = Date().timeIntervalSince(lastLocalMutationAt ?? .distantPast) < 1.2
        let gen = sessionGeneration
        incrementalSync.schedule(isSelfEcho: isSelfEcho) { [weak self] in
            guard let self, self.sessionGeneration == gen else { return }
            await self.pullIncrementalSync(isSelfEcho: isSelfEcho)
        }
    }

    func pullIncrementalSync(isSelfEcho: Bool = false) async {
        guard let api, let session else { return }
        let gen = sessionGeneration
        guard incrementalSync.begin(session: gen) else { return }
        defer {
            if incrementalSync.finish(session: gen) && sessionGeneration == gen {
                Task { [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    await self.pullIncrementalSync()
                }
            }
        }

        guard let since = accountStore.loadSyncCursor(origin: session.origin, userId: session.user.id) else {
            // No baseline cursor yet (e.g. first launch failed offline) — run a full refresh instead of
            // advancing past >5m old remote changes with a `-300s` fallback window.
            let initialBatch = try? await api.getSyncChanges(since: VitalDate.formatISOUTC(Date()), limit: 1)
            guard sessionGeneration == gen else { return }
            await refreshActiveSection()
            guard sessionGeneration == gen else { return }
            if activeSection != .today {
                await refreshToday()
            }
            if let initialBatch, sessionGeneration == gen {
                accountStore.saveSyncCursor(initialBatch.nextSince, origin: session.origin, userId: session.user.id)
            }
            return
        }
        guard let batch = try? await incrementalSync.fetch(api: api, since: since, session: gen),
              sessionGeneration == gen else { return }
        let changedTasks = batch.tasks
        let changedInbox = batch.inbox
        let changedReports = batch.reports
        // Commit both lists and their cursor in the same MainActor turn. No suspension
        // may split the identity check from applying a delta for this account.
        let refreshTasks = !changedTasks.isEmpty && (!isSelfEcho || changedTasks.contains { incoming in
            cachedTask(id: incoming.id)?.updatedAt != incoming.updatedAt
        })
        if !changedTasks.isEmpty {
            mergeTasks(changedTasks)
            mergeTodayTasksInPlace(changedTasks)
        }
        var preMergeInboxUnread: [String: Bool] = [:]
        let preMergeInboxWasEmpty = inboxItems.isEmpty
        if !changedInbox.isEmpty && !isSelfEcho {
            let existingById = Dictionary(inboxItems.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            for item in changedInbox where preMergeInboxUnread[item.id] == nil {
                if let existing = existingById[item.id] {
                    preMergeInboxUnread[item.id] = (existing.deletedAt == nil && existing.status == "unread")
                } else if let det = selectedInboxDetail, det.id == item.id {
                    preMergeInboxUnread[item.id] = (det.deletedAt == nil && det.status == "unread")
                }
            }
        }
        let reloadInboxId = applyInboxChanges(changedInbox, isSelfEcho: isSelfEcho)
        var needsTodayRefreshForInbox = false
        if !changedInbox.isEmpty && !isSelfEcho {
            var latestInboxById: [String: InboxItem] = [:]
            for item in changedInbox {
                latestInboxById[item.id] = item
            }
            let canAdjustLocally = (inboxFilter == .all && inboxTagFilter == nil && inboxNextCursor == nil && !inboxTrimmedOnClose)
            var unreadDelta = 0
            var allAccountedFor = canAdjustLocally
            if allAccountedFor {
                for (id, item) in latestInboxById {
                    let isNowUnread = (item.deletedAt == nil && item.status == "unread")
                    if let wasUnread = preMergeInboxUnread[id] {
                        if !wasUnread && isNowUnread { unreadDelta += 1 }
                        else if wasUnread && !isNowUnread { unreadDelta -= 1 }
                    } else if isNowUnread && (item.createdAt == item.updatedAt || !preMergeInboxWasEmpty || activeSection == .inbox) {
                        unreadDelta += 1
                    } else {
                        allAccountedFor = false
                        break
                    }
                }
            }
            if allAccountedFor {
                adjustInboxPending(delta: unreadDelta)
            } else {
                needsTodayRefreshForInbox = true
            }
        }
        accountStore.saveSyncCursor(batch.cursor, origin: session.origin, userId: session.user.id)

        if let reloadInboxId {
            await selectInboxItem(reloadInboxId)
            guard sessionGeneration == gen else { return }
        }
        if refreshTasks {
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return }
            await refreshTodaySchedule()
            guard sessionGeneration == gen else { return }
            if windowVisible && activeSection == .schedule {
                await refreshSchedule()
                guard sessionGeneration == gen else { return }
            }
            if windowVisible && (activeSection == .today || activeSection == .habits)
                && changedTasks.contains(where: { $0.habitId != nil }) {
                await refreshHabits()
                guard sessionGeneration == gen else { return }
            }
        }
        if needsTodayRefreshForInbox {
            await refreshToday(silentError: activeSection != .today)
            guard sessionGeneration == gen else { return }
        }
        if !changedReports.isEmpty && activeSection == .reports {
            let relevantReports = changedReports.filter { $0.type == reportPeriodType || $0.id == selectedReport?.id }
            if !relevantReports.isEmpty {
                let hadExternalReportChange = relevantReports.contains { r in
                    if r.id == selectedReport?.id {
                        return r.revision != selectedReport?.revision
                    }
                    return reportList.first(where: { $0.id == r.id })?.revision != r.revision
                }
                if !isSelfEcho || hadExternalReportChange {
                    if let current = selectedReport, relevantReports.contains(where: { $0.id == current.id && $0.revision != current.revision }) {
                        _ = await openReport(id: current.id)
                    } else {
                        await refreshReports()
                    }
                }
            }
        }
        guard sessionGeneration == gen else { return }
        // Entities not included in `/sync/changes` (lists/tags/outcomes/habits) refresh on remote invalidation when active.
        if !isSelfEcho && changedTasks.isEmpty && changedInbox.isEmpty && changedReports.isEmpty {
            if windowVisible {
                switch activeSection {
                case .habits: await refreshHabits()
                case .today:
                    await refreshHabits()
                    guard sessionGeneration == gen else { return }
                    await refreshToday()
                case .todos: await refreshListsTagsOutcomes()
                default: break
                }
            }
        } else if !isSelfEcho && windowVisible && activeSection == .habits {
            await refreshHabits()
        }
        guard sessionGeneration == gen else { return }
        lastFullRefreshAt = Date()
        scanLocalDueNotifications()
    }

    private func applyInboxChanges(_ changes: [InboxItem], isSelfEcho: Bool) -> String? {
        guard !changes.isEmpty, activeSection == .inbox || !inboxItems.isEmpty else { return nil }
        mergeInbox(changes)
        guard let openId = selectedInboxId, let match = changes.last(where: { $0.id == openId }) else { return nil }
        if match.deletedAt != nil {
            inboxRemoteUpdatedIds.remove(openId)
            selectedInboxId = inboxItems.first?.id
            selectedInboxDetail = nil
            selectedInboxMarkdown = ""
            loadedInboxBodyId = nil
            return selectedInboxId
        }
        guard !isSelfEcho || match.updatedAt != selectedInboxDetail?.updatedAt else { return nil }
        if inboxDraftIds.contains(openId) || activeEditedInboxId == openId {
            inboxRemoteUpdatedIds.insert(openId)
            return nil
        }
        return openId
    }

    private func descendantListIds(of rootId: String) -> Set<String> {
        var result: Set<String> = [rootId]
        var frontier: [String] = [rootId]
        while let current = frontier.popLast() {
            for child in lists where child.parentId == current && !result.contains(child.id) {
                result.insert(child.id)
                frontier.append(child.id)
            }
        }
        return result
    }

    private func belongsToSelectedList(_ item: VitalTask, allowedListIds: Set<String>? = nil) -> Bool {
        if !selectedListId.hasPrefix("smart:") {
            let allowed = allowedListIds ?? descendantListIds(of: selectedListId)
            return allowed.contains(item.listId)
        }
        let tz = userTimeZone
        let todayKey = VitalDate.ymd(Date(), timeZone: tz)
        switch selectedListId {
        case SmartListId.today.rawValue:
            guard item.status == .todo || item.status == .doing else { return false }
            if let due = VitalDate.parseISO(item.dueAt), VitalDate.ymd(due, timeZone: tz) <= todayKey { return true }
            if let start = VitalDate.parseISO(item.startAt), VitalDate.ymd(start, timeZone: tz) == todayKey { return true }
            return false
        case SmartListId.inbox.rawValue:
            return (item.status == .todo || item.status == .doing) && (item.listId == defaultInboxListUUID() || (item.dueAt == nil && item.startAt == nil))
        case SmartListId.upcoming.rawValue:
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            guard item.status == .todo || item.status == .doing,
                  let horizon = cal.date(byAdding: .day, value: 7, to: cal.startOfDay(for: Date())) else {
                return false
            }
            let horizonKey = VitalDate.ymd(horizon, timeZone: tz)
            if let due = VitalDate.parseISO(item.dueAt) {
                let k = VitalDate.ymd(due, timeZone: tz)
                if k >= todayKey && k <= horizonKey { return true }
            }
            if let start = VitalDate.parseISO(item.startAt) {
                let k = VitalDate.ymd(start, timeZone: tz)
                if k >= todayKey && k <= horizonKey { return true }
            }
            return false
        case SmartListId.someday.rawValue:
            return (item.status == .todo || item.status == .doing) && item.dueAt == nil && item.startAt == nil
        case SmartListId.done.rawValue:
            return item.status == .done
        default:
            return false
        }
    }

    private func mergeTasks(_ incoming: [VitalTask]) {
        var map = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let allowedListIds: Set<String>? = selectedListId.hasPrefix("smart:") ? nil : descendantListIds(of: selectedListId)
        var evictedIds: Set<String> = []
        var deletedIds: Set<String> = []
        for item in incoming {
            if item.deletedAt != nil {
                map.removeValue(forKey: item.id)
                if pinnedInPlaceTaskId == item.id { pinnedInPlaceTaskId = nil }
                clearTaskDraft(taskId: item.id)
                externalTaskPatches.removeValue(forKey: item.id)
                taskConflictByTaskId.removeValue(forKey: item.id)
                inFlightDetachedFlushes.removeValue(forKey: item.id)?.cancel()
                removeResolvedEntityTitle(kind: "task", id: item.id, markMissing: true)
                deletedIds.insert(item.id)
                evictedIds.insert(item.id)
                continue
            }
            syncResolvedEntityTitle(
                kind: "task",
                id: item.id,
                title: item.title,
                taskEmbed: ReportTaskEmbed(id: item.id, title: item.title, status: item.status, deletedAt: nil)
            )
            if belongsToSelectedList(item, allowedListIds: allowedListIds) {
                if pinnedInPlaceTaskId == item.id { pinnedInPlaceTaskId = nil }
                map[item.id] = item
                evictedIds.remove(item.id)
                deletedIds.remove(item.id)
            } else if item.id == pinnedInPlaceTaskId || (item.id == selectedTaskId && taskDrafts[item.id] != nil) {
                // Keep the actively edited/pinned task in place so a WS 1.2s self-echo never kicks it out of the editor.
                if item.id != pinnedInPlaceTaskId && !(item.parentId != nil && pinnedInPlaceTaskId == item.parentId) {
                    if let pid = item.parentId, let parent = map[pid], !belongsToSelectedList(parent, allowedListIds: allowedListIds) {
                        pinnedInPlaceTaskId = pid
                    } else {
                        pinnedInPlaceTaskId = item.id
                    }
                }
                map[item.id] = item
            } else if let pid = item.parentId, map[pid] != nil {
                // Keep subtasks of visible parent tasks
                map[item.id] = item
            } else if let allowedListIds, !allowedListIds.contains(item.listId) {
                map.removeValue(forKey: item.id)
                evictedIds.insert(item.id)
            } else if selectedListId == SmartListId.today.rawValue {
                if item.status == .done && map[item.id] != nil {
                    map[item.id] = item
                } else {
                    map.removeValue(forKey: item.id)
                    evictedIds.insert(item.id)
                }
            } else if selectedListId.hasPrefix("smart:") {
                if item.status == .done && map[item.id] != nil && selectedListId != SmartListId.done.rawValue {
                    map[item.id] = item
                } else {
                    map.removeValue(forKey: item.id)
                    evictedIds.insert(item.id)
                }
            } else if map[item.id] != nil {
                map[item.id] = item
            }
        }
        if !evictedIds.isEmpty {
            var changed = true
            while changed {
                changed = false
                for child in Array(map.values) {
                    guard let pid = child.parentId, evictedIds.contains(pid) else { continue }
                    if deletedIds.contains(pid) {
                        map.removeValue(forKey: child.id)
                        if pinnedInPlaceTaskId == child.id { pinnedInPlaceTaskId = nil }
                        clearTaskDraft(taskId: child.id)
                        externalTaskPatches.removeValue(forKey: child.id)
                        taskConflictByTaskId.removeValue(forKey: child.id)
                        inFlightDetachedFlushes.removeValue(forKey: child.id)?.cancel()
                        removeResolvedEntityTitle(kind: "task", id: child.id, markMissing: true)
                        deletedIds.insert(child.id)
                        evictedIds.insert(child.id)
                        changed = true
                    } else if !belongsToSelectedList(child, allowedListIds: allowedListIds) {
                        if child.id == selectedTaskId && taskDrafts[child.id] != nil {
                            if pinnedInPlaceTaskId != child.id {
                                pinnedInPlaceTaskId = child.id
                            }
                        } else {
                            map.removeValue(forKey: child.id)
                            if pinnedInPlaceTaskId == child.id { pinnedInPlaceTaskId = nil }
                            evictedIds.insert(child.id)
                            changed = true
                        }
                    }
                }
            }
        }
        let nextTasks = map.values.sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id < rhs.id
        }
        if tasks != nextTasks {
            tasks = nextTasks
        }
        if let sel = selectedTaskId, !tasks.contains(where: { $0.id == sel }) {
            if pinnedInPlaceTaskId == sel { pinnedInPlaceTaskId = nil }
            selectTask(tasks.first?.id)
        }
    }

    private func isTaskForToday(_ item: VitalTask, todayKey: String) -> Bool {
        if item.status == .canceled || item.deletedAt != nil { return false }
        let tz = userTimeZone
        if let due = VitalDate.parseISO(item.dueAt), VitalDate.ymd(due, timeZone: tz) <= todayKey { return true }
        if let start = VitalDate.parseISO(item.startAt), VitalDate.ymd(start, timeZone: tz) == todayKey { return true }
        return false
    }

    private func mergeTodayTasksInPlace(_ incoming: [VitalTask]) {
        let todayKey = VitalDate.ymd(Date(), timeZone: userTimeZone)

        // Keep dedicated "completed today" list in sync without overwriting real server `doneTodayCount` with 0,
        // and drop any stale entries whose `completedAt` no longer matches `todayKey`.
        let freshCompleted = todayCompletedTasks.filter { existing in
            guard existing.deletedAt == nil, existing.status == .done, existing.habitId == nil,
                  let compAt = VitalDate.parseISO(existing.completedAt) else {
                return false
            }
            return VitalDate.ymd(compAt, timeZone: userTimeZone) == todayKey
        }
        var completedMap = Dictionary(freshCompleted.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for item in incoming {
            if item.deletedAt != nil || item.status != .done || item.habitId != nil {
                completedMap.removeValue(forKey: item.id)
            } else if let compAt = VitalDate.parseISO(item.completedAt),
                      VitalDate.ymd(compAt, timeZone: userTimeZone) == todayKey {
                completedMap[item.id] = item
            } else {
                completedMap.removeValue(forKey: item.id)
            }
        }
        let nextCompleted = completedMap.values.sorted {
            let lhsKey = $0.completedAt ?? $0.updatedAt
            let rhsKey = $1.completedAt ?? $1.updatedAt
            if lhsKey != rhsKey { return lhsKey > rhsKey }
            return $0.id < $1.id
        }
        if todayCompletedTasks != nextCompleted {
            todayCompletedTasks = nextCompleted
        }

        // Keep hot Today inspector cache synchronized across sync/WS updates, reschedules, completions, and soft-deletes.
        if !todayInspectorTasks.isEmpty || todayInspectorTaskId != nil {
            var deletedInspectorIds: Set<String> = []
            for item in incoming {
                if item.deletedAt != nil {
                    if todayInspectorTasks[item.id] != nil {
                        todayInspectorTasks.removeValue(forKey: item.id)
                    }
                    deletedInspectorIds.insert(item.id)
                } else if todayInspectorTasks[item.id] != nil
                            || item.id == todayInspectorTaskId
                            || (item.parentId != nil && (item.parentId == todayInspectorTaskId || todayInspectorTasks[item.parentId!] != nil)) {
                    cacheInspectorTask(item, forceReplace: true)
                }
            }
            if !deletedInspectorIds.isEmpty {
                let orphanedChildren = todayInspectorTasks.values.filter {
                    if let pid = $0.parentId { return deletedInspectorIds.contains(pid) }
                    return false
                }.map(\.id)
                for cid in orphanedChildren {
                    todayInspectorTasks.removeValue(forKey: cid)
                    deletedInspectorIds.insert(cid)
                }
                if let insp = todayInspectorTaskId, deletedInspectorIds.contains(insp) {
                    todayInspectorTaskId = nil
                    loadingTodayInspectorTask = false
                }
            }
        }

        guard let dash = todayDashboard else { return }
        var map = Dictionary(dash.tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var closedOrDeletedIds: Set<String> = []
        var deletedParentIds: Set<String> = []
        for item in incoming {
            if item.deletedAt != nil || item.status == .canceled || item.status == .done {
                map.removeValue(forKey: item.id)
                closedOrDeletedIds.insert(item.id)
                if item.deletedAt != nil {
                    deletedParentIds.insert(item.id)
                }
            } else if isTaskForToday(item, todayKey: todayKey) {
                map[item.id] = item
            } else {
                // Task was rescheduled past today (including recurring task rolled forward on completion)
                map.removeValue(forKey: item.id)
            }
        }
        if !deletedParentIds.isEmpty {
            var expanded = true
            while expanded {
                expanded = false
                for candidate in Array(map.values) {
                    if let pid = candidate.parentId, deletedParentIds.contains(pid), deletedParentIds.insert(candidate.id).inserted {
                        map.removeValue(forKey: candidate.id)
                        closedOrDeletedIds.insert(candidate.id)
                        expanded = true
                    }
                }
            }
        }
        let merged = Array(map.values).sorted { lhs, rhs in
            if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id < rhs.id
        }
        let filteredRecs = closedOrDeletedIds.isEmpty
            ? dash.now.recommendations
            : dash.now.recommendations.filter { !closedOrDeletedIds.contains($0.taskId) }
        let nextNow = TodayNow(
            continuousMinutes: dash.now.continuousMinutes,
            quiet: dash.now.quiet,
            recommendations: filteredRecs,
            reason: dash.now.reason
        )
        let nextDash = TodayDashboard(
            outcomes: dash.outcomes,
            tasks: merged,
            nextCursor: dash.nextCursor,
            taskTotal: merged.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count,
            doneTodayCount: max(todayCompletedTasks.count, dash.doneTodayCount ?? 0),
            pulse: dash.pulse,
            now: nextNow,
            generatedAt: dash.generatedAt
        )
        if dash != nextDash {
            todayDashboard = nextDash
            syncWidgetAndBadge()
        }
    }

    private func mergeInbox(_ incoming: [InboxItem]) {
        var map = Dictionary(inboxItems.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for item in incoming {
            let statusMatches = (inboxFilter == .all || inboxFilter.rawValue == item.status)
            let tagMatches = (inboxTagFilter == nil || item.tagIds.contains(inboxTagFilter!))
            if item.deletedAt != nil {
                map.removeValue(forKey: item.id)
                clearLocalInboxDraft(itemId: item.id)
                inboxRemoteUpdatedIds.remove(item.id)
                removeResolvedEntityTitle(kind: "inbox", id: item.id, markMissing: true)
            } else if statusMatches && tagMatches {
                map[item.id] = item.listSummary
                syncResolvedEntityTitle(
                    kind: "inbox",
                    id: item.id,
                    title: item.title,
                    inboxEmbed: ReportInboxEmbed(id: item.id, title: item.title, status: item.status, deletedAt: nil)
                )
            } else {
                map.removeValue(forKey: item.id)
            }
        }
        inboxItems = map.values.sorted { $0.capturedAt > $1.capturedAt }
    }

    // MARK: - Offline Queue

    private struct OfflineImpactDomains {
        var tasks = false
        var today = false
        var habits = false
        var inbox = false

        mutating func include(_ kind: OfflineOperation.Kind) {
            switch kind {
            case .createTask, .completeTask, .uncompleteTask:
                tasks = true
                today = true
            case .tickHabit:
                habits = true
                today = true
                tasks = true
            case .createInbox:
                inbox = true
                today = true
            }
        }

        var isEmpty: Bool { !tasks && !today && !habits && !inbox }
    }

    private func refreshImpactedOfflineDomains(_ domains: OfflineImpactDomains, gen: Int) async {
        guard sessionGeneration == gen else { return }
        await refreshActiveSection()
        guard sessionGeneration == gen else { return }
        if domains.today && activeSection != .today {
            await refreshToday(silentError: true)
            guard sessionGeneration == gen else { return }
        }
        if domains.tasks && activeSection != .todos {
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return }
            if !tasks.isEmpty {
                await loadTasks(listId: selectedListId, reset: true, silentError: true)
                guard sessionGeneration == gen else { return }
            }
        }
        if domains.habits && activeSection != .habits && activeSection != .today {
            await refreshHabits(silentError: true)
            guard sessionGeneration == gen else { return }
        }
        if domains.inbox && activeSection != .inbox {
            await loadInbox(reset: true, silentError: true)
            guard sessionGeneration == gen else { return }
        }
        if (domains.tasks || domains.habits) && activeSection != .today && activeSection != .schedule {
            await refreshTodaySchedule()
        }
    }

    @discardableResult
    func discardOfflineOperation(id: String) -> Bool {
        let discardedKind = offlineQueue.first(where: { $0.id == id })?.kind
        guard offlineWrites.discard(id: id) else { return false }
        if online, isAuthenticated, let kind = discardedKind {
            var domains = OfflineImpactDomains()
            domains.include(kind)
            let gen = sessionGeneration
            Task { @MainActor [weak self] in
                await self?.refreshImpactedOfflineDomains(domains, gen: gen)
            }
        }
        return true
    }

    @discardableResult
    func retryOfflineOperation(_ edited: OfflineOperation) -> Bool {
        guard offlineWrites.prepareRetry(edited) else { return false }
        let gen = sessionGeneration
        Task {
            guard sessionGeneration == gen else { return }
            await flushOfflineQueue(force: true)
        }
        return true
    }

    func flushOfflineQueue(force: Bool = false) async {
        let gen = sessionGeneration
        let beforeById = Dictionary(offlineQueue.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        guard let api,
              let result = await offlineWrites.flush(using: api, timeZone: userTimeZone, force: force),
              sessionGeneration == gen else { return }
        let afterById = Dictionary(offlineQueue.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var impacted = OfflineImpactDomains()
        for (id, prev) in beforeById {
            if let after = afterById[id] {
                if after.attempts != prev.attempts || after.requiresReview != prev.requiresReview {
                    impacted.include(prev.kind)
                }
            } else {
                impacted.include(prev.kind)
            }
        }
        if result.failed > 0 {
            showToast("已补传 \(result.succeeded) 条，\(result.failed) 条失败并保留，请在设置中查看", isError: true)
        } else if result.succeeded > 0 {
            showToast("已补传 \(result.succeeded) 条离线操作")
        }
        if result.succeeded > 0 {
            markLocalMutation()
        }
        if result.succeeded > 0 || result.failed > 0 {
            await refreshImpactedOfflineDomains(impacted, gen: gen)
        }
    }

    // MARK: - Today & Energy

    func refreshToday(silentError: Bool = false) async {
        guard let api else { return }
        let gen = sessionGeneration
        todayGeneration += 1
        let tGen = todayGeneration
        loadingToday = true
        defer {
            if todayGeneration == tGen { loadingToday = false }
        }
        do {
            async let dashFetch = api.getToday()
            async let doneFetch = try? api.listTasks(listId: SmartListId.done.rawValue, scope: "completedToday", limit: 100)
            let (dashboard, doneCol) = (try await dashFetch, await doneFetch)
            guard sessionGeneration == gen, todayGeneration == tGen else { return }
            var allTasks = dashboard.tasks
            var cursor = dashboard.nextCursor
            var guardPages = 0
            while let next = cursor, !next.isEmpty, guardPages < 6 {
                guardPages += 1
                let page = try await api.listTasks(listId: SmartListId.today.rawValue, cursor: next, limit: 100)
                guard sessionGeneration == gen, todayGeneration == tGen else { return }
                let existing = Set(allTasks.map(\.id))
                allTasks.append(contentsOf: page.items.filter { !existing.contains($0.id) })
                cursor = page.nextCursor
            }
            if let doneCol {
                let nextCompleted = doneCol.items
                    .filter { $0.habitId == nil && $0.deletedAt == nil }
                    .sorted {
                        let lhsKey = $0.completedAt ?? $0.updatedAt
                        let rhsKey = $1.completedAt ?? $1.updatedAt
                        if lhsKey != rhsKey { return lhsKey > rhsKey }
                        return $0.id < $1.id
                    }
                if self.todayCompletedTasks != nextCompleted {
                    self.todayCompletedTasks = nextCompleted
                }
            }
            let nextDashboard = TodayDashboard(
                outcomes: dashboard.outcomes,
                tasks: allTasks,
                nextCursor: nil,
                taskTotal: dashboard.taskTotal ?? allTasks.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count,
                doneTodayCount: dashboard.doneTodayCount ?? self.todayCompletedTasks.count,
                pulse: dashboard.pulse,
                now: dashboard.now,
                generatedAt: dashboard.generatedAt
            )
            if self.todayDashboard != nextDashboard {
                self.todayDashboard = nextDashboard
            }
            if self.outcomes != dashboard.outcomes {
                self.outcomes = dashboard.outcomes
            }
            if let logs = try? await api.listEnergyLogs(date: VitalDate.ymd(Date(), timeZone: userTimeZone)),
               sessionGeneration == gen, todayGeneration == tGen {
                if self.todayEnergyLogs != logs.items {
                    self.todayEnergyLogs = logs.items
                }
            }
            syncWidgetAndBadge()
        } catch {
            if !silentError && sessionGeneration == gen && todayGeneration == tGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    @discardableResult
    func createOutcome(name: String) async -> VitalOutcome? {
        guard let api else { return nil }
        let gen = sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let created = try await api.createOutcome(name: trimmed)
            guard sessionGeneration == gen else { return nil }
            markLocalMutation()
            outcomes.append(created)
            showToast("已新建线程「\(created.name)」")
            return created
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func logEnergy(level: Int, mood: String?, note: String?) async {
        guard let api else { return }
        let gen = sessionGeneration
        do {
            let created = try await api.createEnergyLog(energy: level, mood: mood, note: note)
            guard sessionGeneration == gen else { return }
            todayEnergyLogs.insert(created, at: 0)
            showToast("已记录当前精力（\(level)/5）")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func openOutcomeDetail(_ outcomeId: String, onlyIfOpen: Bool = false) async {
        guard let api else { return }
        if onlyIfOpen && selectedOutcomeDetail?.outcome.id != outcomeId {
            return
        }
        let gen = sessionGeneration
        outcomeDetailGeneration += 1
        let oGen = outcomeDetailGeneration
        do {
            let detail = try await api.getOutcomeDetail(id: outcomeId)
            guard sessionGeneration == gen, outcomeDetailGeneration == oGen else { return }
            if onlyIfOpen && selectedOutcomeDetail?.outcome.id != outcomeId {
                return
            }
            selectedOutcomeDetail = detail
        } catch {
            if sessionGeneration == gen && outcomeDetailGeneration == oGen {
                if !onlyIfOpen || selectedOutcomeDetail?.outcome.id == outcomeId {
                    showToast(error.localizedDescription, isError: true)
                }
            }
        }
    }

    @discardableResult
    func renameOutcome(id: String, name: String) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            let updated = try await api.patchOutcome(id: id, name: trimmed)
            guard sessionGeneration == gen else { return false }
            markLocalMutation()
            if let idx = outcomes.firstIndex(where: { $0.id == id }) {
                outcomes[idx] = updated
            }
            if let cur = selectedOutcomeDetail, cur.outcome.id == id {
                selectedOutcomeDetail = OutcomeDetail(outcome: updated, tasks: cur.tasks, habits: cur.habits, materials: cur.materials)
            }
            await refreshToday()
            showToast("已重命名线程")
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    @discardableResult
    func closeOutcome(id: String) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        do {
            let updated = try await api.closeOutcome(id: id)
            guard sessionGeneration == gen else { return false }
            markLocalMutation()
            outcomes.removeAll { $0.id == id }
            if let cur = selectedOutcomeDetail, cur.outcome.id == id {
                selectedOutcomeDetail = OutcomeDetail(outcome: updated, tasks: cur.tasks, habits: cur.habits, materials: cur.materials)
            }
            await refreshToday()
            showToast("已关闭线程「\(updated.name)」")
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    @discardableResult
    func reopenOutcome(id: String) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        do {
            let updated = try await api.reopenOutcome(id: id)
            guard sessionGeneration == gen else { return false }
            markLocalMutation()
            if !outcomes.contains(where: { $0.id == id }) {
                outcomes.append(updated)
            }
            if let cur = selectedOutcomeDetail, cur.outcome.id == id {
                selectedOutcomeDetail = OutcomeDetail(outcome: updated, tasks: cur.tasks, habits: cur.habits, materials: cur.materials)
            }
            await refreshToday()
            showToast("已重新打开线程「\(updated.name)」")
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    // MARK: - Lists, Tags & Tasks

    func refreshListsTagsOutcomes(includeOutcomes: Bool = true) async {
        guard let api else { return }
        let gen = sessionGeneration
        if let listCol = try? await api.listLists(), sessionGeneration == gen {
            // Server `/api/v1/lists` prepends 5 `kind == "smart"` rows (`smart:*`); exclude them from user lists.
            let nextLists = listCol.items
                .filter { !$0.isArchived && $0.kind != "smart" }
                .sorted { $0.sortOrder < $1.sortOrder }
            if lists != nextLists {
                lists = nextLists
            }
            if let session {
                accountStore.saveCachedLists(lists, origin: session.origin, userId: session.user.id)
            }
        }
        if let tagCol = try? await api.listTags(), sessionGeneration == gen {
            if tags != tagCol.items {
                tags = tagCol.items
            }
        }
        if includeOutcomes, let outs = try? await api.listOutcomes(status: "open"), sessionGeneration == gen {
            if outcomes != outs {
                outcomes = outs
            }
        }
    }

    /// Task currently open in the foreground section's `TaskDetailEditor`.
    var activeEditedTaskId: String? {
        if activeSection == .todos { return selectedTaskId }
        if inspectorSection == activeSection { return todayInspectorTaskId }
        return nil
    }

    /// True when `id` is tracked by either the foreground floating drawer or `TodosView`'s active detail editor.
    func isActivelyEditedTask(_ id: String) -> Bool {
        (activeSection == .todos && selectedTaskId == id)
            || (inspectorSection == activeSection && todayInspectorTaskId == id)
    }

    /// Returns the freshest in-memory snapshot of a task across Todos, Today, Completed-Today, and Inspector hot cache.
    func cachedTask(id: String) -> VitalTask? {
        var best: VitalTask?
        let candidates: [VitalTask?] = [
            todayInspectorTasks[id],
            tasks.first(where: { $0.id == id }),
            todayDashboard?.tasks.first(where: { $0.id == id }),
            todayCompletedTasks.first(where: { $0.id == id }),
        ]
        for candidate in candidates.compactMap({ $0 }) {
            if let current = best {
                if candidate.updatedAt > current.updatedAt {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    func isInspectorOpen(in section: AppSection) -> Bool {
        todayInspectorTaskId != nil && inspectorSection == section
    }

    func inspectedTask(in section: AppSection) -> VitalTask? {
        guard inspectorSection == section else { return nil }
        return todayInspectorTaskId.flatMap { cachedTask(id: $0) }
    }

    var inspectedTodayTask: VitalTask? {
        inspectedTask(in: .today)
    }

    private func cacheInspectorTask(_ task: VitalTask, forceReplace: Bool = false) {
        if let existing = todayInspectorTasks[task.id] {
            if existing == task || (!forceReplace && task.updatedAt < existing.updatedAt) {
                return
            }
        }
        todayInspectorTasks[task.id] = task
        if todayInspectorTasks.count > 60 {
            let keepId = todayInspectorTaskId
            let keepParentId = keepId.flatMap { todayInspectorTasks[$0]?.parentId } ?? task.parentId
            todayInspectorTasks = todayInspectorTasks.filter { key, value in
                key == keepId
                    || key == task.id
                    || (keepParentId != nil && key == keepParentId)
                    || (keepId != nil && value.parentId == keepId)
                    || taskDrafts[key] != nil
            }
        }
    }

    func openTaskInspector(task: VitalTask, in section: AppSection) {
        inspectorLoadGeneration += 1
        let freshest = cachedTask(id: task.id)
        let resolved = (freshest != nil && freshest!.updatedAt > task.updatedAt) ? freshest! : task
        inspectorSection = section
        if todayInspectorTaskId != resolved.id {
            todayInspectorTaskId = resolved.id
        }
        cacheInspectorTask(resolved)
        loadingTodayInspectorTask = false
    }

    func openTaskInspector(taskId: String, in section: AppSection) async {
        if let cached = cachedTask(id: taskId), cached.deletedAt == nil {
            openTaskInspector(task: cached, in: section)
            return
        }
        guard let api else { return }
        let gen = sessionGeneration
        inspectorLoadGeneration += 1
        let loadGen = inspectorLoadGeneration
        let hadExistingDrawer = isInspectorOpen(in: section)
        let previousTaskId = todayInspectorTaskId
        let previousSection = inspectorSection

        if !hadExistingDrawer {
            inspectorSection = section
            todayInspectorTaskId = taskId
        }
        loadingTodayInspectorTask = true
        defer {
            if inspectorLoadGeneration == loadGen {
                loadingTodayInspectorTask = false
            }
        }
        do {
            let fresh = try await api.getTask(id: taskId)
            guard sessionGeneration == gen, inspectorLoadGeneration == loadGen else { return }
            if fresh.deletedAt != nil {
                if !hadExistingDrawer {
                    todayInspectorTaskId = previousTaskId
                    inspectorSection = previousSection
                }
                removeResolvedEntityTitle(kind: "task", id: taskId, markMissing: true)
                showToast("任务不存在或已被删除", isError: true)
                return
            }
            cacheInspectorTask(fresh)
            inspectorSection = section
            todayInspectorTaskId = fresh.id
        } catch {
            guard sessionGeneration == gen, inspectorLoadGeneration == loadGen else { return }
            if !hadExistingDrawer {
                todayInspectorTaskId = previousTaskId
                inspectorSection = previousSection
            }
            if case VitalError.network = error {
                showToast(error.localizedDescription, isError: true)
            } else {
                if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                    removeResolvedEntityTitle(kind: "task", id: taskId, markMissing: true)
                }
                showToast("任务不存在或已被删除", isError: true)
            }
        }
    }

    func closeTaskInspector() {
        inspectorLoadGeneration += 1
        todayInspectorTaskId = nil
        inspectorSection = nil
        loadingTodayInspectorTask = false
    }

    func openTodayInspector(task: VitalTask) {
        openTaskInspector(task: task, in: .today)
    }

    func openTodayInspector(taskId: String) async {
        await openTaskInspector(taskId: taskId, in: .today)
    }

    func selectAdjacentTodayTask(delta: Int) {
        guard !visibleTodayTaskIds.isEmpty else { return }
        guard let current = todayInspectorTaskId,
              let idx = visibleTodayTaskIds.firstIndex(of: current) else {
            if let first = visibleTodayTaskIds.first {
                Task { await openTaskInspector(taskId: first, in: .today) }
            }
            return
        }
        let next = max(0, min(visibleTodayTaskIds.count - 1, idx + delta))
        let targetId = visibleTodayTaskIds[next]
        guard targetId != current else { return }
        if let cached = cachedTask(id: targetId) {
            openTaskInspector(task: cached, in: .today)
        } else {
            Task { await openTaskInspector(taskId: targetId, in: .today) }
        }
    }

    // MARK: - Task Drag-and-Drop & AI Proposals

    /// Shared drop handler for dragging a task row onto any sidebar list or smart list in `TodosView`.
    func handleTaskDrop(taskId: String, ontoListId targetListId: String) async {
        guard let task = cachedTask(id: taskId) else { return }
        let isDateSmartList = targetListId == SmartListId.today.rawValue
            || targetListId == SmartListId.upcoming.rawValue
            || targetListId == SmartListId.someday.rawValue
        let isListMoveTarget = !targetListId.hasPrefix("smart:") || targetListId == SmartListId.inbox.rawValue

        if task.habitId != nil && (isDateSmartList || isListMoveTarget) {
            showToast("习惯实例请前往习惯页管理", isError: true)
            return
        }
        if task.calendarKey != nil && isDateSmartList {
            showToast("系统日历镜像的时间由系统日历同步，无法在此改期", isError: true)
            return
        }
        if task.parentId != nil && isListMoveTarget {
            showToast("子任务需随所属父任务移动清单", isError: true)
            return
        }
        if isDateSmartList && (task.status == .done || task.status == .canceled) {
            showToast("已完成或已取消的任务请先重新打开再排期", isError: true)
            return
        }

        switch targetListId {
        case SmartListId.today.rawValue:
            let fields = TaskSchedule.rescheduleFields(for: task, targetDay: Date(), timeZone: userTimeZone)
            if await updateTask(task, fields: fields, silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                showToast("已将「\(task.title)」安排到今天")
            }
        case SmartListId.inbox.rawValue:
            guard let inboxId = defaultInboxListUUID(), task.listId != inboxId else { return }
            if await updateTask(task, fields: ["listId": inboxId], silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                showToast("已将「\(task.title)」移至「收集清单」")
            }
        case SmartListId.someday.rawValue:
            let clearFields = TaskSchedule.clearDueFields(for: task)
            if await updateTask(task, fields: clearFields, silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                showToast("已清除「\(task.title)」的日期")
            }
        case SmartListId.done.rawValue:
            guard task.status == .todo || task.status == .doing else { return }
            await toggleTaskCompletion(task)
        case SmartListId.upcoming.rawValue:
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = userTimeZone
            let tmr = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
            let fields = TaskSchedule.rescheduleFields(for: task, targetDay: tmr, timeZone: userTimeZone)
            if await updateTask(task, fields: fields, silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                showToast("已将「\(task.title)」安排到明天")
            }
        default:
            guard !targetListId.hasPrefix("smart:"), task.listId != targetListId else { return }
            let listName = lists.first(where: { $0.id == targetListId })?.name ?? "目标清单"
            if await updateTask(task, fields: ["listId": targetListId], silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                showToast("已将「\(task.title)」移至「\(listName)」")
            }
        }
    }

    struct TaskAgentProposals: Equatable {
        var draftStatus: String = "idle" // "idle" | "queued" | "pending" | "failed"
        var draftAction: AgentAction? = nil
        var decomposeAction: AgentAction? = nil
    }

    func fetchTaskAgentProposals(task: VitalTask) async -> TaskAgentProposals {
        guard let api else { return TaskAgentProposals() }
        let gen = sessionGeneration
        let canDraft = (task.delegable == true) && (task.status == .todo || task.status == .doing)
        async let draftResp: TaskDraftTrigger? = canDraft ? (try? await api.getTaskDraft(id: task.id)) : nil
        async let actionsResp: [AgentAction] = (try? await api.listAgentActions(targetType: "task", targetId: task.id, feedback: "pending")) ?? []
        let (draftTrigger, actions) = await (draftResp, actionsResp)
        guard sessionGeneration == gen else { return TaskAgentProposals() }
        let decompose = (task.parentId == nil) ? actions.first(where: { $0.actionType == "task.decompose" }) : nil
        let draftAction = canDraft ? (draftTrigger?.action ?? actions.first(where: { $0.actionType == "task.draft" })) : nil
        let status = draftTrigger?.status ?? (draftAction != nil ? "pending" : "idle")
        return TaskAgentProposals(draftStatus: status, draftAction: draftAction, decomposeAction: decompose)
    }

    func triggerTaskDraft(taskId: String) async -> TaskDraftTrigger? {
        guard let api else { return nil }
        let gen = sessionGeneration
        do {
            let result = try await api.requestTaskDraft(id: taskId)
            guard sessionGeneration == gen else { return nil }
            if result.status == "queued" {
                showToast("已交由 AI 起草执行计划…")
            }
            return result
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func settleAgentAction(_ action: AgentAction, task: VitalTask, feedback: String) async -> VitalTask? {
        guard let api else { return nil }
        let gen = sessionGeneration
        do {
            try await api.sendAgentActionFeedback(id: action.id, feedback: feedback)
            guard sessionGeneration == gen else { return nil }
            if feedback == "accepted" {
                markLocalMutation()
                let fresh = try? await api.getTask(id: task.id)
                guard sessionGeneration == gen else { return nil }
                if let fresh {
                    replaceTaskLocally(fresh)
                    mergeTodayTasksInPlace([fresh])
                    await loadSubtasksForParent(fresh, force: true, intoTodayInspector: todayInspectorTaskId == fresh.id)
                }
                await refreshTaskCounts()
                showToast(action.actionType == "task.decompose" ? "已采纳并生成子任务" : "已将 AI 计划采纳到任务")
                return fresh
            } else {
                showToast("已忽略 AI 建议")
                return nil
            }
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    /// Loads dateless/unlisted subtasks of a parent task (works in smart lists, after parent restore, and inside Today's drawer).
    func loadSubtasksForParent(_ parent: VitalTask, force: Bool = false, intoTodayInspector: Bool = false) async {
        guard let api, parent.parentId == nil, (intoTodayInspector || force || selectedListId.hasPrefix("smart:")) else { return }
        let gen = sessionGeneration
        let tGen = tasksGeneration
        let listSnapshot = selectedListId

        var fetchedChildren: [VitalTask] = []
        var allChildIds = Set<String>()
        var cursor: String? = nil
        var pages = 0
        var fetchedAnyPage = false
        var completedFullScan = false

        while pages < 3 {
            pages += 1
            guard let col = try? await api.listTasks(listId: parent.listId, cursor: cursor, limit: 100),
                  sessionGeneration == gen else {
                if !fetchedAnyPage { return }
                break
            }
            fetchedAnyPage = true
            for item in col.items where item.parentId == parent.id && item.deletedAt == nil {
                if allChildIds.insert(item.id).inserted {
                    fetchedChildren.append(item)
                }
            }
            if let next = col.nextCursor, !next.isEmpty {
                cursor = next
            } else {
                cursor = nil
                completedFullScan = true
                break
            }
        }
        guard sessionGeneration == gen, fetchedAnyPage else { return }

        if intoTodayInspector {
            if todayInspectorTaskId == parent.id || todayInspectorTasks[parent.id] != nil {
                if completedFullScan {
                    let staleIds = todayInspectorTasks.values
                        .filter { $0.parentId == parent.id && !allChildIds.contains($0.id) }
                        .map(\.id)
                    for staleId in staleIds {
                        todayInspectorTasks.removeValue(forKey: staleId)
                    }
                }
                for child in fetchedChildren {
                    cacheInspectorTask(child, forceReplace: true)
                }
            }
        }
        if tasksGeneration == tGen,
           selectedListId == listSnapshot,
           tasks.contains(where: { $0.id == parent.id }) {
            for child in fetchedChildren {
                if let idx = tasks.firstIndex(where: { $0.id == child.id }) {
                    if tasks[idx] != child {
                        tasks[idx] = child
                    }
                } else {
                    tasks.append(child)
                }
            }
        }
    }

    func refreshTaskCounts() async {
        guard let api else { return }
        let gen = sessionGeneration
        if let counts = try? await api.taskCounts(), sessionGeneration == gen {
            if taskCounts != counts.counts {
                taskCounts = counts.counts
            }
            syncWidgetAndBadge()
        }
    }

    func defaultInboxListUUID() -> String? {
        lists.first(where: { $0.kind == "inbox" })?.id ?? lists.first(where: { !$0.id.hasPrefix("smart:") })?.id
    }

    /// Deep-links reliably to any task (even completed, subtask, or beyond page 1).
    func openTaskDeepLink(listId: String?, taskId: String) async {
        guard let api else { return }
        let gen = sessionGeneration
        deepLinkGeneration += 1
        let dGen = deepLinkGeneration
        var targetList = listId
        var fetchedTask: VitalTask?
        var fetchError: Error?
        if targetList == nil || targetList?.hasPrefix("smart:") == true {
            do {
                let fresh = try await api.getTask(id: taskId)
                guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
                fetchedTask = fresh
                if fresh.deletedAt != nil {
                    removeResolvedEntityTitle(kind: "task", id: taskId, markMissing: true)
                    showToast("任务不存在或已被删除", isError: true)
                    return
                }
                if targetList == nil || (targetList == SmartListId.today.rawValue && !isTaskForToday(fresh, todayKey: VitalDate.ymd(Date(), timeZone: userTimeZone))) {
                    targetList = fresh.listId
                }
            } catch {
                guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
                fetchError = error
                if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                    removeResolvedEntityTitle(kind: "task", id: taskId, markMissing: true)
                    showToast("任务不存在或已被删除", isError: true)
                    return
                }
            }
        }
        guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
        let resolvedList = targetList ?? SmartListId.today.rawValue
        selectedTaskId = taskId
        await loadTasks(listId: resolvedList, reset: true, preserveTaskId: taskId)
        guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
        if !tasks.contains(where: { $0.id == taskId }) {
            let ensureTask: VitalTask?
            if let fetchedTask {
                ensureTask = fetchedTask
            } else if fetchError == nil {
                do {
                    ensureTask = try await api.getTask(id: taskId)
                } catch {
                    guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
                    if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                        removeResolvedEntityTitle(kind: "task", id: taskId, markMissing: true)
                        showToast("任务不存在或已被删除", isError: true)
                    } else if case VitalError.network = error {
                        showToast(error.localizedDescription, isError: true)
                    } else {
                        showToast("任务不存在或已被删除", isError: true)
                    }
                    return
                }
            } else {
                ensureTask = nil
            }
            guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
            guard let ensureTask else {
                if let fetchError {
                    if case VitalError.network = fetchError {
                        showToast(fetchError.localizedDescription, isError: true)
                    } else {
                        showToast("任务不存在或已被删除", isError: true)
                    }
                }
                return
            }
            if ensureTask.deletedAt != nil {
                removeResolvedEntityTitle(kind: "task", id: taskId, markMissing: true)
                showToast("任务不存在或已被删除", isError: true)
                return
            }
            tasks.removeAll { $0.id == ensureTask.id }
            tasks.insert(ensureTask, at: 0)
            selectedTaskId = ensureTask.id
        }
    }

    func loadTasks(listId: String, reset: Bool, preserveTaskId: String? = nil, silentError: Bool = false) async {
        guard let api else { return }
        let sGen = sessionGeneration
        tasksGeneration += 1
        let tGen = tasksGeneration
        if reset {
            if selectedListId != listId {
                selectedListId = listId
            }
            if tasksNextCursor != nil {
                tasksNextCursor = nil
            }
            pinnedInPlaceTaskId = nil
        }
        loadingTasks = true
        defer {
            if tasksGeneration == tGen { loadingTasks = false }
        }
        do {
            let col = try await api.listTasks(listId: listId, cursor: reset ? nil : tasksNextCursor, limit: 50)
            guard sessionGeneration == sGen, tasksGeneration == tGen else { return }
            if reset {
                if tasks != col.items {
                    tasks = col.items
                }
            } else {
                let existing = Set(tasks.map(\.id))
                let additions = col.items.filter { !existing.contains($0.id) }
                if !additions.isEmpty {
                    tasks.append(contentsOf: additions)
                }
            }
            if tasksNextCursor != col.nextCursor {
                tasksNextCursor = col.nextCursor
            }
            if let keep = preserveTaskId, tasks.contains(where: { $0.id == keep }) {
                if selectedTaskId != keep { selectedTaskId = keep }
            } else if let currentId = selectedTaskId, !tasks.contains(where: { $0.id == currentId }) {
                let nextSel = tasks.first?.id
                if selectedTaskId != nextSel { selectedTaskId = nextSel }
            } else if selectedTaskId == nil {
                let nextSel = tasks.first?.id
                if selectedTaskId != nextSel { selectedTaskId = nextSel }
            }
        } catch {
            if !silentError && sessionGeneration == sGen && tasksGeneration == tGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func selectTask(_ id: String?) {
        if let pinnedId = pinnedInPlaceTaskId, pinnedId != id {
            let targetIsChild = id.flatMap { tid in
                tasks.first(where: { $0.id == tid })?.parentId == pinnedId
            } ?? false
            if !targetIsChild {
                pinnedInPlaceTaskId = nil
                if let oldTask = tasks.first(where: { $0.id == pinnedId }),
                   !belongsToSelectedList(oldTask) {
                    tasks.removeAll { $0.id == pinnedId || ($0.parentId == pinnedId && !belongsToSelectedList($0)) }
                }
            }
        }
        if selectedTaskId != id {
            selectedTaskId = id
        }
    }

    func selectAdjacentTask(delta: Int) {
        let orderedIds = visibleOrderedTaskIds.isEmpty
            ? tasks.filter { $0.parentId == nil }.map(\.id)
            : visibleOrderedTaskIds
        guard !orderedIds.isEmpty else { return }
        guard let current = selectedTaskId,
              let idx = orderedIds.firstIndex(of: current) else {
            selectTask(orderedIds.first)
            return
        }
        let next = max(0, min(orderedIds.count - 1, idx + delta))
        selectTask(orderedIds[next])
    }

    func createList(name: String, parentId: String? = nil) async {
        guard let api else { return }
        let gen = sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try await api.createList(name: trimmed, parentId: parentId)
            guard sessionGeneration == gen else { return }
            lists.append(created)
            selectedListId = created.id
            await loadTasks(listId: created.id, reset: true)
            showToast("已创建清单「\(created.name)」")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func renameList(id: String, name: String) async {
        guard let api else { return }
        let gen = sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await api.patchList(id: id, name: trimmed)
            guard sessionGeneration == gen else { return }
            if let idx = lists.firstIndex(where: { $0.id == id }) {
                lists[idx] = updated
            }
            showToast("已重命名清单")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func deleteList(id: String) async {
        guard let api else { return }
        let gen = sessionGeneration
        let removedIds = descendantListIds(of: id)
        do {
            try await api.deleteList(id: id)
            guard sessionGeneration == gen else { return }
            markLocalMutation()
            lists.removeAll { removedIds.contains($0.id) }
            await refreshListsTagsOutcomes()
            guard sessionGeneration == gen else { return }
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return }
            if !selectedListId.hasPrefix("smart:") && !lists.contains(where: { $0.id == selectedListId }) {
                selectedListId = SmartListId.today.rawValue
                await loadTasks(listId: SmartListId.today.rawValue, reset: true)
            }
            guard sessionGeneration == gen else { return }
            showToast("已删除清单")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func createTag(name: String) async -> VitalTag? {
        guard let api else { return nil }
        let gen = sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = tags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        do {
            let created = try await api.createTag(name: trimmed)
            guard sessionGeneration == gen else { return nil }
            tags.append(created)
            return created
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    @discardableResult
    func createTaskQuick(
        title: String,
        useAI: Bool = false,
        listId: String? = nil,
        dueYmd: String? = nil,
        dueAt: Date? = nil,
        startAt: Date? = nil,
        isAllDay: Bool = true,
        priority: Int = TaskSchedule.defaultTaskPriority,
        notes: String = "",
        parentId: String? = nil,
        reminderMode: String? = nil,
        reminderOffsetMinutes: Int? = nil,
        reminderAt: Date? = nil,
        recurrenceKind: String? = nil
    ) async -> VitalTask? {
        let res = await createTaskQuickWithResult(
            title: title,
            useAI: useAI,
            listId: listId,
            dueYmd: dueYmd,
            dueAt: dueAt,
            startAt: startAt,
            isAllDay: isAllDay,
            priority: priority,
            notes: notes,
            parentId: parentId,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            reminderAt: reminderAt,
            recurrenceKind: recurrenceKind
        )
        if case let .created(task) = res { return task }
        return nil
    }

    func createTaskQuickWithResult(
        title: String,
        useAI: Bool = false,
        listId: String? = nil,
        dueYmd: String? = nil,
        dueAt: Date? = nil,
        startAt: Date? = nil,
        isAllDay: Bool = true,
        priority: Int = TaskSchedule.defaultTaskPriority,
        notes: String = "",
        parentId: String? = nil,
        reminderMode: String? = nil,
        reminderOffsetMinutes: Int? = nil,
        reminderAt: Date? = nil,
        recurrenceKind: String? = nil
    ) async -> QuickTaskCreateResult {
        guard let api else { return .failed }
        let gen = sessionGeneration
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failed }
        var resolvedList = (listId?.hasPrefix("smart:") == false ? listId : nil) ?? defaultInboxListUUID()
        if resolvedList == nil && !useAI && online {
            await refreshListsTagsOutcomes()
            guard sessionGeneration == gen else { return .failed }
            resolvedList = defaultInboxListUUID()
        }

        let timezone = session?.user.timezone ?? TimeZone.current.identifier
        let intent = useAI ? nil : resolvedList.map {
            OfflineOperation.newTask(
                title: trimmed, listId: $0, timezone: timezone, priority: priority,
                isAllDay: isAllDay, notes: notes, parentId: parentId, startAt: startAt,
                dueAt: dueAt, dueYmd: dueYmd, reminderMode: reminderMode,
                reminderOffsetMinutes: reminderOffsetMinutes, reminderAt: reminderAt,
                recurrenceKind: recurrenceKind
            )
        }
        do {
            let created: VitalTask
            if useAI {
                let targetList = (listId?.hasPrefix("smart:") == false) ? listId : nil
                let smartList = (listId?.hasPrefix("smart:") == true) ? listId : nil
                created = try await api.createTaskFromText(
                    text: trimmed, listId: targetList, smartListId: smartList, timezone: timezone
                )
            } else if let intent {
                created = try await intent.createTask(using: api, fallbackTimeZone: timezone)
            } else {
                showToast("请先同步清单后再新建任务", isError: true)
                return .failed
            }
            guard sessionGeneration == gen else { return .failed }
            markLocalMutation()
            let belongs = belongsToSelectedList(created)
            let isChildOfVisibleParent = (parentId != nil && tasks.contains(where: { $0.id == parentId }))
            if belongs || isChildOfVisibleParent {
                tasks.removeAll { $0.id == created.id }
                tasks.insert(created, at: 0)
            }
            if let parentId, todayInspectorTaskId == parentId || todayInspectorTasks[parentId] != nil {
                cacheInspectorTask(created, forceReplace: true)
            }
            mergeTodayTasksInPlace([created])
            if parentId == nil && belongsToSelectedList(created) { selectTask(created.id) }
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return .failed }
            if activeSection == .schedule {
                await refreshSchedule()
                guard sessionGeneration == gen else { return .failed }
            }
            if isTaskForToday(created, todayKey: VitalDate.ymd(Date(), timeZone: userTimeZone)) {
                await refreshTodaySchedule()
                guard sessionGeneration == gen else { return .failed }
            }
            showToast("已创建任务「\(created.title)」")
            return .created(created)
        } catch VitalError.network {
            guard sessionGeneration == gen else { return .failed }
            if let intent {
                guard offlineWrites.enqueue(intent) else { return .failed }
                showToast("当前离线，任务已入队，联网后自动提交")
                return .queuedOffline
            } else {
                showToast("当前网络不可用，无法使用 AI 解析新建", isError: true)
                return .failed
            }
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return .failed
        }
    }

    /// Optimistically flips completion state immediately and rolls back on failure (queues on network outage).
    func toggleTaskCompletion(_ task: VitalTask) async {
        guard let api else { return }
        guard !inFlightTaskIds.contains(task.id) else { return }
        let gen = sessionGeneration
        inFlightTaskIds.insert(task.id)
        defer { if sessionGeneration == gen { inFlightTaskIds.remove(task.id) } }

        if task.status == .canceled {
            let reopened = await updateTask(
                task,
                fields: ["status": "todo"],
                enforceVersion: true,
                silentToast: true,
                showErrorToast: true,
                draftMode: .mergeExternalPatch
            )
            if reopened != nil {
                if task.habitId != nil {
                    await refreshHabits()
                }
                showToast("已重新打开任务")
            }
            return
        }

        let wasDone = (task.status == .done)
        let operation = wasDone
            ? OfflineOperation(kind: .uncompleteTask, targetId: task.id, payload: ["completionId": task.completionId ?? ""], label: task.title)
            : OfflineOperation(kind: .completeTask, targetId: task.id, label: task.title)
        var optimistic = task
        optimistic.status = wasDone ? .todo : .done
        optimistic.completedAt = wasDone ? nil : VitalDate.formatISOUTC(Date())

        // Instant UI update
        replaceTaskLocally(optimistic)
        mergeTodayTasksInPlace([optimistic])
        adjustTodayCountOptimistically(delta: wasDone ? 1 : -1, task: task)

        do {
            if wasDone {
                let restored: VitalTask
                if let completionId = task.completionId {
                    restored = try await api.uncompleteTask(id: task.id, completionId: completionId)
                } else {
                    restored = try await api.patchTask(id: task.id, body: JSONPatch(["status": "todo"]))
                }
                guard sessionGeneration == gen else { return }
                markLocalMutation()
                syncDraftWithExternalMutation(
                    previousUpdatedAt: task.updatedAt,
                    updated: restored,
                    changedFields: Self.externalChangedFields(before: task, after: restored, explicit: ["status"])
                )
                mergeTasks([restored])
                if todayInspectorTasks[restored.id] != nil
                    || restored.id == todayInspectorTaskId
                    || (restored.parentId != nil && (restored.parentId == todayInspectorTaskId || todayInspectorTasks[restored.parentId!] != nil)) {
                    cacheInspectorTask(restored, forceReplace: true)
                }
                mergeTodayTasksInPlace([restored])
                showToast("已重新打开任务")
            } else {
                let res = try await api.completeTask(id: task.id, idempotencyKey: operation.idempotencyKey)
                guard sessionGeneration == gen else { return }
                markLocalMutation()
                syncDraftWithExternalMutation(
                    previousUpdatedAt: task.updatedAt,
                    updated: res.task,
                    changedFields: Self.externalChangedFields(before: task, after: res.task, explicit: ["status"])
                )
                // Recurring tasks roll forward (`status: .todo` with future `dueAt`) — evict from Today / smart:today cleanly.
                let todayKey = VitalDate.ymd(Date(), timeZone: userTimeZone)
                if res.task.status == .todo && !isTaskForToday(res.task, todayKey: todayKey) {
                    evictRolledForwardTask(res.task)
                } else {
                    replaceTaskLocally(res.task)
                    mergeTodayTasksInPlace([res.task])
                }
                lastUndo = .completeTask(
                    taskId: task.id,
                    completionId: res.undo.completionId,
                    title: task.title,
                    completedUpdatedAt: res.task.updatedAt
                )
                showToast("已完成「\(task.title)」", actionLabel: "撤销") { [weak self] in
                    Task { _ = await self?.undoLastAction() }
                }
            }
            await refreshTaskCounts()
            if task.habitId != nil {
                await refreshHabits()
            }
            if activeSection == .schedule {
                await refreshSchedule()
            } else {
                await refreshTodaySchedule()
            }
        } catch VitalError.network {
            guard sessionGeneration == gen else { return }
            guard offlineWrites.enqueue(operation) else {
                replaceTaskLocally(task)
                mergeTodayTasksInPlace([task])
                adjustTodayCountOptimistically(delta: wasDone ? -1 : 1, task: task)
                return
            }
            showToast("网络离线，状态已暂存，联网后自动同步")
        } catch {
            guard sessionGeneration == gen else { return }
            // Rollback optimistic change on server rejection
            replaceTaskLocally(task)
            mergeTodayTasksInPlace([task])
            adjustTodayCountOptimistically(delta: wasDone ? -1 : 1, task: task)
            showToast(error.localizedDescription, isError: true)
        }
    }

    private func evictRolledForwardTask(_ rolled: VitalTask) {
        if rolled.id == selectedTaskId && taskDrafts[rolled.id] != nil {
            pinnedInPlaceTaskId = rolled.id
            if let idx = tasks.firstIndex(where: { $0.id == rolled.id }) {
                tasks[idx] = rolled
            }
            if todayInspectorTasks[rolled.id] != nil || rolled.id == todayInspectorTaskId {
                cacheInspectorTask(rolled, forceReplace: true)
            }
            mergeTodayTasksInPlace([rolled])
            return
        }
        if selectedListId == SmartListId.today.rawValue
            || (selectedListId == SmartListId.upcoming.rawValue && !belongsToSelectedList(rolled)) {
            let removedIds = Set(
                tasks.filter { $0.id == rolled.id || ($0.parentId == rolled.id && !belongsToSelectedList($0)) }.map(\.id)
            ).union([rolled.id])
            if let pinned = pinnedInPlaceTaskId, removedIds.contains(pinned) {
                pinnedInPlaceTaskId = nil
            }
            tasks.removeAll { removedIds.contains($0.id) }
            if let sel = selectedTaskId, removedIds.contains(sel) {
                selectTask(tasks.first?.id)
            }
        } else if let idx = tasks.firstIndex(where: { $0.id == rolled.id }) {
            tasks[idx] = rolled
        }
        mergeTodayTasksInPlace([rolled])
    }

    private func adjustTodayCountOptimistically(delta: Int, task: VitalTask) {
        guard isTaskForToday(task, todayKey: VitalDate.ymd(Date(), timeZone: userTimeZone)) else { return }
        let current = taskCounts[SmartListId.today.rawValue] ?? widget.todayRemainingCount
        let next = max(0, current + delta)
        taskCounts[SmartListId.today.rawValue] = next
        syncWidgetAndBadge()
    }

    func undoLastAction() async -> Bool {
        guard let api, let undo = lastUndo else { return false }
        let gen = sessionGeneration
        switch undo {
        case .completeTask(let taskId, let completionId, let title, let completedUpdatedAt):
            let before = tasks.first(where: { $0.id == taskId })
                ?? todayDashboard?.tasks.first(where: { $0.id == taskId })
                ?? todayCompletedTasks.first(where: { $0.id == taskId })
            do {
                let restored = try await api.uncompleteTask(id: taskId, completionId: completionId)
                guard sessionGeneration == gen else { return false }
                lastUndo = nil
                markLocalMutation()
                syncDraftWithExternalMutation(
                    previousUpdatedAt: before?.updatedAt ?? completedUpdatedAt,
                    updated: restored,
                    changedFields: Self.externalChangedFields(before: before, after: restored, explicit: ["status"])
                )
                replaceTaskLocally(restored)
                mergeTodayTasksInPlace([restored])
                if belongsToSelectedList(restored) && !tasks.contains(where: { $0.id == restored.id }) {
                    tasks.insert(restored, at: 0)
                }
                await refreshTaskCounts()
                if restored.habitId != nil {
                    await refreshHabits()
                }
                if activeSection == .schedule {
                    await refreshSchedule()
                } else {
                    await refreshTodaySchedule()
                }
                showToast("已撤销完成「\(title)」")
                return true
            } catch {
                if sessionGeneration == gen {
                    showToast(error.localizedDescription, isError: true)
                }
                return false
            }
        case .deleteTask(let taskId, _):
            let ok = await restoreDeletedTask(id: taskId)
            if ok { lastUndo = nil }
            return ok
        }
    }

    /// Serialized reschedule helper for Schedule drag-and-drop / context actions to prevent double-drag 409s
    /// and redundant calendar fetches.
    func shiftCalendarTask(id: String, fields: [String: Any], expectedUpdatedAt: String? = nil) async -> Bool {
        guard !inFlightScheduleShiftIds.contains(id) else { return false }
        inFlightScheduleShiftIds.insert(id)
        defer { inFlightScheduleShiftIds.remove(id) }
        var target = cachedTask(id: id)
        if target == nil {
            target = await fetchTaskReadOnly(id: id)
        }
        guard let task = target else { return false }
        let updated = await updateTask(
            task,
            fields: fields,
            enforceVersion: true,
            expectedUpdatedAt: expectedUpdatedAt ?? task.updatedAt,
            silentToast: true,
            showErrorToast: true,
            draftMode: .mergeExternalPatch
        )
        return updated != nil
    }

    func updateTask(
        _ task: VitalTask,
        fields: [String: Any],
        enforceVersion: Bool = true,
        expectedUpdatedAt: String? = nil,
        silentToast: Bool = false,
        showErrorToast: Bool? = nil,
        draftMode: TaskDraftSyncMode = .clear,
        keepSelectedInPlace: Bool = false
    ) async -> VitalTask? {
        guard let api else { return nil }
        let gen = sessionGeneration
        guard !fields.isEmpty else { return task }
        var body = fields
        if enforceVersion {
            body["expectedUpdatedAt"] = expectedUpdatedAt ?? task.updatedAt
        }
        if draftMode != .mergeExternalPatch && taskConflictByTaskId[task.id] != nil {
            taskConflictByTaskId.removeValue(forKey: task.id)
        }
        do {
            let updated = try await api.patchTask(id: task.id, body: JSONPatch(body))
            guard sessionGeneration == gen else { return nil }
            markLocalMutation()
            switch draftMode {
            case .clear:
                clearTaskDraft(taskId: task.id)
            case .preserveEditorManaged:
                break
            case .mergeExternalPatch:
                syncDraftWithExternalMutation(
                    previousUpdatedAt: expectedUpdatedAt ?? task.updatedAt,
                    updated: updated,
                    changedFields: Self.externalChangedFields(before: task, after: updated, explicit: Set(fields.keys))
                )
            }
            // Re-evaluate list membership when listId or schedule fields change.
            // During active auto-save (`keepSelectedInPlace == true`), keep the currently edited task
            // in place and pin it against WS self-echo eviction until the user switches away.
            let membershipAffected = fields["listId"] != nil || fields["dueAt"] != nil || fields["dueYmd"] != nil || fields["startAt"] != nil || fields["status"] != nil
            if keepSelectedInPlace && updated.id == selectedTaskId && membershipAffected {
                if !belongsToSelectedList(updated) {
                    if let pid = updated.parentId, pinnedInPlaceTaskId == pid {
                        // Keep pin on parent so parent + subtasks stay visible together until switching away.
                    } else {
                        let desiredPinId = (updated.parentId != nil && tasks.contains(where: { $0.id == updated.parentId && !belongsToSelectedList($0) }))
                            ? updated.parentId!
                            : updated.id
                        if let oldPinned = pinnedInPlaceTaskId, oldPinned != desiredPinId, oldPinned != updated.id {
                            if let oldTask = tasks.first(where: { $0.id == oldPinned }),
                               !belongsToSelectedList(oldTask) {
                                tasks.removeAll { $0.id == oldPinned || ($0.parentId == oldPinned && !belongsToSelectedList($0)) }
                            }
                        }
                        pinnedInPlaceTaskId = desiredPinId
                    }
                } else if pinnedInPlaceTaskId == updated.id {
                    pinnedInPlaceTaskId = nil
                }
                replaceTaskLocally(updated)
            } else {
                if !keepSelectedInPlace && membershipAffected && pinnedInPlaceTaskId == updated.id {
                    pinnedInPlaceTaskId = nil
                }
                if membershipAffected {
                    mergeTasks([updated])
                } else {
                    replaceTaskLocally(updated)
                }
            }
            mergeTodayTasksInPlace([updated])
            if membershipAffected {
                await refreshTaskCounts()
            }
            if activeSection == .schedule {
                await refreshSchedule()
            } else if membershipAffected {
                await refreshTodaySchedule()
            }
            guard sessionGeneration == gen else { return nil }
            if !silentToast {
                showToast("任务已保存")
            }
            return updated
        } catch VitalError.conflict(let msg) {
            if sessionGeneration == gen {
                taskConflictByTaskId[task.id] = msg
                showToast("任务已在其他设备更新，请刷新或覆盖保存", isError: true)
                if !windowVisible && !hasFlushableUnsavedWork {
                    onDraftsClearedWhileWindowHidden?()
                }
            }
            return nil
        } catch {
            if sessionGeneration == gen {
                // Always surface real validation/server errors even on auto-save so user isn't left with silent 400s
                if showErrorToast ?? (!silentToast || isValidationError(error)) {
                    showToast(error.localizedDescription, isError: true)
                }
            }
            return nil
        }
    }

    func flushDetachedTaskEdit(
        taskId: String,
        baseline: VitalTask,
        fields: [String: Any],
        expectedUpdatedAt: String,
        snapshotSavedAt: Date
    ) {
        guard !fields.isEmpty else { return }
        let previous = inFlightDetachedFlushes[taskId]
        let gen = sessionGeneration
        let work = Task<Void, Never> { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.sessionGeneration == gen else { return }
            // The preceding local PATCH may have rebased this exact draft while
            // we waited. Never adopt a newer version from a GET or sync response.
            var sendVersion = expectedUpdatedAt
            if previous != nil {
                guard self.taskConflict(for: taskId) == nil,
                      let queued = self.latestTaskDraft(taskId: taskId),
                      queued.savedAt == snapshotSavedAt else { return }
                sendVersion = queued.baseUpdatedAt
            }
            let effectiveBaseline = self.cachedTask(id: taskId) ?? baseline
            let updated = await self.updateTask(
                effectiveBaseline,
                fields: fields,
                enforceVersion: true,
                expectedUpdatedAt: sendVersion,
                silentToast: true,
                showErrorToast: false,
                draftMode: .preserveEditorManaged,
                keepSelectedInPlace: false
            )
            guard self.sessionGeneration == gen else { return }
            if let updated {
                if let existingDraft = self.latestTaskDraft(taskId: taskId) {
                    if existingDraft.savedAt == snapshotSavedAt {
                        self.clearTaskDraft(taskId: taskId)
                    } else if existingDraft.baseUpdatedAt == sendVersion {
                        var rebased = existingDraft
                        rebased.baseUpdatedAt = updated.updatedAt
                        if let session = self.session {
                            self.accountStore.saveTaskDraft(rebased, origin: session.origin, userId: session.user.id, immediate: true)
                        }
                        self.taskDrafts[taskId] = rebased
                    }
                }
                if self.isActivelyEditedTask(taskId) {
                    let existing = self.externalTaskPatches[taskId]
                    let mergedFields = existing?.changedFields ?? []
                    let chainedPrevious: String
                    if let existing, !sendVersion.isEmpty, existing.updatedAt == sendVersion {
                        chainedPrevious = existing.previousUpdatedAt
                    } else {
                        chainedPrevious = sendVersion
                    }
                    self.externalTaskPatches[taskId] = ExternalTaskPatchNotice(
                        taskId: taskId,
                        previousUpdatedAt: chainedPrevious,
                        updatedAt: updated.updatedAt,
                        changedFields: mergedFields,
                        clearsDirtyIfMatchesSavedAt: snapshotSavedAt
                    )
                }
            }
        }
        inFlightDetachedFlushes[taskId] = work
        Task { @MainActor [weak self] in
            await work.value
            if self?.inFlightDetachedFlushes[taskId] == work {
                self?.inFlightDetachedFlushes.removeValue(forKey: taskId)
            }
        }
    }

    func consumeExternalTaskPatch(taskId: String, nonce: UUID? = nil) {
        guard let current = externalTaskPatches[taskId] else { return }
        if let nonce, current.nonce != nonce { return }
        externalTaskPatches.removeValue(forKey: taskId)
    }

    static func externalChangedFields(before: VitalTask?, after: VitalTask, explicit: Set<String> = []) -> Set<String> {
        var changed = explicit
        guard let before else {
            return changed.union(["status", "dueAt", "startAt", "reminderAt", "isAllDay"])
        }
        if before.listId != after.listId { changed.insert("listId") }
        if before.status != after.status { changed.insert("status") }
        if before.pinned != after.pinned { changed.insert("pinned") }
        if before.priority != after.priority { changed.insert("priority") }
        if before.dueAt != after.dueAt { changed.insert("dueAt") }
        if before.startAt != after.startAt { changed.insert("startAt") }
        if before.isAllDay != after.isAllDay { changed.insert("isAllDay") }
        if before.reminderMode != after.reminderMode { changed.insert("reminderMode") }
        if before.reminderOffsetMinutes != after.reminderOffsetMinutes { changed.insert("reminderOffsetMinutes") }
        if before.reminderAt != after.reminderAt { changed.insert("reminderAt") }
        if before.recurrenceKind != after.recurrenceKind { changed.insert("recurrenceKind") }
        if before.recurrence != after.recurrence { changed.insert("recurrence") }
        return changed
    }

    private func syncDraftWithExternalMutation(
        previousUpdatedAt: String?,
        updated: VitalTask,
        changedFields: Set<String>
    ) {
        if var draft = latestTaskDraft(taskId: updated.id) {
            if let prev = previousUpdatedAt, !prev.isEmpty, draft.baseUpdatedAt == prev {
                draft.baseUpdatedAt = updated.updatedAt
            }
            draft.savedAt = Date()
            if changedFields.contains("listId") { draft.listId = updated.listId }
            if changedFields.contains("pinned") { draft.pinned = updated.pinned }
            if changedFields.contains("priority") { draft.priority = updated.priority }
            if changedFields.contains("status") {
                draft.status = (updated.status == .done) ? .todo : updated.status
            }
            if changedFields.contains("dueAt") || changedFields.contains("dueYmd") {
                if let due = updated.dueAt {
                    if updated.isAllDay, let parsed = VitalDate.parseISO(due) {
                        draft.dueAtISO = VitalDate.ymd(parsed, timeZone: userTimeZone)
                    } else {
                        draft.dueAtISO = due
                    }
                } else {
                    draft.dueAtISO = ""
                }
            }
            if changedFields.contains("startAt") {
                draft.startAtISO = updated.startAt ?? ""
            }
            if changedFields.contains("isAllDay") { draft.isAllDay = updated.isAllDay }
            if changedFields.contains("reminderMode") {
                draft.reminderMode = updated.reminderMode ?? "none"
            }
            if changedFields.contains("reminderOffsetMinutes") {
                draft.reminderOffsetMinutes = updated.reminderOffsetMinutes ?? 15
            }
            if changedFields.contains("reminderAt") {
                draft.reminderAtISO = updated.reminderAt
            } else if changedFields.contains("reminderMode") && updated.reminderMode != "custom" {
                draft.reminderAtISO = updated.reminderAt
            }
            if changedFields.contains("recurrenceKind") || changedFields.contains("recurrence") {
                draft.recurrenceKind = updated.recurrenceKind ?? (updated.recurrence != nil ? "__custom__" : "")
            }
            if let session {
                accountStore.saveTaskDraft(draft, origin: session.origin, userId: session.user.id, immediate: true)
            }
            taskDrafts[updated.id] = draft
        }
        if isActivelyEditedTask(updated.id) {
            let prevStr = previousUpdatedAt ?? ""
            let existing = externalTaskPatches[updated.id]
            let mergedFields = (existing?.changedFields ?? []).union(changedFields)
            let chainedPrevious: String
            if let existing, !prevStr.isEmpty, existing.updatedAt == prevStr {
                chainedPrevious = existing.previousUpdatedAt
            } else {
                chainedPrevious = prevStr
            }
            externalTaskPatches[updated.id] = ExternalTaskPatchNotice(
                taskId: updated.id,
                previousUpdatedAt: chainedPrevious,
                updatedAt: updated.updatedAt,
                changedFields: mergedFields,
                clearsDirtyIfMatchesSavedAt: existing?.clearsDirtyIfMatchesSavedAt
            )
        }
    }

    private func isValidationError(_ error: Error) -> Bool {
        if case let VitalError.server(status, _, _) = error, (400..<500).contains(status) {
            return true
        }
        return false
    }

    enum TaskPresence: Equatable {
        case open
        case closedOrDeleted
        case unavailable
    }

    func checkTaskPresence(id: String) async -> TaskPresence {
        if let local = cachedTask(id: id) {
            return (local.deletedAt == nil && (local.status == .todo || local.status == .doing))
                ? .open
                : .closedOrDeleted
        }
        guard let api else { return .unavailable }
        let gen = sessionGeneration
        do {
            let fresh = try await api.getTask(id: id)
            guard sessionGeneration == gen else { return .unavailable }
            return (fresh.deletedAt == nil && (fresh.status == .todo || fresh.status == .doing))
                ? .open
                : .closedOrDeleted
        } catch let VitalError.server(status, _, _) where status == 404 || status == 410 {
            return .closedOrDeleted
        } catch {
            return .unavailable
        }
    }

    func completeTaskFromAlert(taskId: String) async {
        guard isAuthenticated else { return }
        let gen = sessionGeneration
        if let local = cachedTask(id: taskId) {
            if local.deletedAt == nil && (local.status == .todo || local.status == .doing) {
                await toggleTaskCompletion(local)
            }
            return
        }
        if !online {
            let op = OfflineOperation(kind: .completeTask, targetId: taskId, label: nil)
            if offlineWrites.enqueue(op) {
                showToast("网络离线，完成操作已暂存，联网后自动同步")
            }
            return
        }
        guard let api else { return }
        do {
            let fetched = try await api.getTask(id: taskId)
            guard sessionGeneration == gen else { return }
            if fetched.deletedAt == nil && (fetched.status == .todo || fetched.status == .doing) {
                await toggleTaskCompletion(fetched)
            }
        } catch VitalError.network {
            guard sessionGeneration == gen else { return }
            let op = OfflineOperation(kind: .completeTask, targetId: taskId, label: nil)
            if offlineWrites.enqueue(op) {
                showToast("网络离线，完成操作已暂存，联网后自动同步")
            }
        } catch {
            if sessionGeneration == gen {
                showToast("无法完成该任务：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func fetchTaskReadOnly(id: String) async -> VitalTask? {
        guard let api else { return nil }
        let gen = sessionGeneration
        guard let fresh = try? await api.getTask(id: id), sessionGeneration == gen else { return nil }
        return fresh
    }

    func reloadSingleTask(id: String) async -> VitalTask? {
        guard let api else { return nil }
        let gen = sessionGeneration
        do {
            let fresh = try await api.getTask(id: id)
            guard sessionGeneration == gen else { return nil }
            replaceTaskLocally(fresh)
            mergeTodayTasksInPlace([fresh])
            taskConflictByTaskId.removeValue(forKey: id)
            clearTaskDraft(taskId: id)
            externalTaskPatches.removeValue(forKey: id)
            return fresh
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func deleteTask(_ task: VitalTask) async {
        guard let api else { return }
        let gen = sessionGeneration
        do {
            try await api.deleteTask(id: task.id)
            guard sessionGeneration == gen else { return }
            markLocalMutation()
            // Server cascades soft-delete to all subtasks (`parentId == task.id`); purge them locally across all caches so they never resurrect as ghost items.
            let allKnownTasks: [VitalTask] = tasks
                + Array(todayInspectorTasks.values)
                + (todayDashboard?.tasks ?? [])
                + todayCompletedTasks
            var removedIds: Set<String> = [task.id]
            var expanded = true
            while expanded {
                expanded = false
                for candidate in allKnownTasks {
                    if let pid = candidate.parentId, removedIds.contains(pid), removedIds.insert(candidate.id).inserted {
                        expanded = true
                    }
                }
            }
            if let pinned = pinnedInPlaceTaskId, removedIds.contains(pinned) {
                pinnedInPlaceTaskId = nil
            }
            if tasks.contains(where: { removedIds.contains($0.id) }) {
                tasks.removeAll { removedIds.contains($0.id) }
            }
            if todayCompletedTasks.contains(where: { removedIds.contains($0.id) }) {
                todayCompletedTasks.removeAll { removedIds.contains($0.id) }
            }
            for rid in removedIds {
                if todayInspectorTasks[rid] != nil {
                    todayInspectorTasks.removeValue(forKey: rid)
                }
            }
            if let insp = todayInspectorTaskId, removedIds.contains(insp) {
                if let pid = task.parentId, cachedTask(id: pid) != nil {
                    todayInspectorTaskId = pid
                } else {
                    todayInspectorTaskId = nil
                }
            }
            if let sel = selectedTaskId, removedIds.contains(sel) {
                if let pid = task.parentId, tasks.contains(where: { $0.id == pid }) {
                    selectTask(pid)
                } else {
                    selectTask(tasks.first?.id)
                }
            }
            for rid in removedIds {
                clearTaskDraft(taskId: rid)
                if externalTaskPatches[rid] != nil {
                    externalTaskPatches.removeValue(forKey: rid)
                }
                if taskConflictByTaskId[rid] != nil {
                    taskConflictByTaskId.removeValue(forKey: rid)
                }
                inFlightDetachedFlushes.removeValue(forKey: rid)?.cancel()
                removeResolvedEntityTitle(kind: "task", id: rid, markMissing: true)
            }
            if let dash = todayDashboard {
                let remaining = dash.tasks.filter { !removedIds.contains($0.id) }
                let filteredRecs = dash.now.recommendations.filter { !removedIds.contains($0.taskId) }
                let nextNow = TodayNow(
                    continuousMinutes: dash.now.continuousMinutes,
                    quiet: dash.now.quiet,
                    recommendations: filteredRecs,
                    reason: dash.now.reason
                )
                let nextDash = TodayDashboard(
                    outcomes: dash.outcomes,
                    tasks: remaining,
                    nextCursor: dash.nextCursor,
                    taskTotal: remaining.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count,
                    doneTodayCount: todayCompletedTasks.count,
                    pulse: dash.pulse,
                    now: nextNow,
                    generatedAt: dash.generatedAt
                )
                if nextDash != dash {
                    todayDashboard = nextDash
                    syncWidgetAndBadge()
                }
            }
            await refreshTaskCounts()
            if task.habitId != nil {
                await refreshHabits()
            }
            if activeSection == .schedule {
                await refreshSchedule()
            } else {
                await refreshTodaySchedule()
            }
            lastUndo = .deleteTask(taskId: task.id, title: task.title)
            showToast("已删除「\(task.title)」", actionLabel: "撤销") { [weak self] in
                Task { _ = await self?.undoLastAction() }
            }
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    @discardableResult
    func restoreDeletedTask(id: String) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        do {
            let restored = try await api.restoreTask(id: id)
            guard sessionGeneration == gen else { return false }
            markLocalMutation()
            entityTitleMissing.remove("task:\(restored.id)")
            let belongs = belongsToSelectedList(restored)
            let isChildOfVisibleParent = (restored.parentId != nil && tasks.contains(where: { $0.id == restored.parentId }))
            if belongs || isChildOfVisibleParent {
                tasks.removeAll { $0.id == restored.id }
                tasks.insert(restored, at: 0)
                if restored.parentId == nil {
                    selectTask(restored.id)
                }
            }
            if belongs && restored.parentId == nil {
                await loadSubtasksForParent(restored, force: true)
            }
            mergeTodayTasksInPlace([restored])
            await refreshTaskCounts()
            if restored.habitId != nil {
                await refreshHabits()
            }
            if activeSection == .schedule {
                await refreshSchedule()
            } else {
                await refreshTodaySchedule()
            }
            showToast("已恢复任务「\(restored.title)」")
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    func latestTaskDraft(taskId: String) -> TaskDraft? {
        guard let session else { return taskDrafts[taskId] }
        return accountStore.loadTaskDrafts(origin: session.origin, userId: session.user.id)[taskId] ?? taskDrafts[taskId]
    }

    func saveTaskDraft(_ draft: TaskDraft, immediate: Bool = false) {
        guard let session else { return }
        accountStore.saveTaskDraft(draft, origin: session.origin, userId: session.user.id, immediate: immediate)
        // Only publish to SwiftUI when transitioning clean -> dirty (avoids full-tree re-renders on every keystroke).
        if taskDrafts[draft.taskId] == nil {
            taskDrafts[draft.taskId] = draft
        }
    }

    func clearTaskDraft(taskId: String) {
        if taskDrafts[taskId] != nil {
            taskDrafts.removeValue(forKey: taskId)
        }
        if let session {
            accountStore.removeTaskDraft(taskId: taskId, origin: session.origin, userId: session.user.id)
        }
        if !windowVisible && !hasFlushableUnsavedWork {
            onDraftsClearedWhileWindowHidden?()
        }
    }

    private func replaceTaskLocally(_ updated: VitalTask) {
        syncResolvedEntityTitle(
            kind: "task",
            id: updated.id,
            title: updated.title,
            taskEmbed: ReportTaskEmbed(id: updated.id, title: updated.title, status: updated.status, deletedAt: updated.deletedAt)
        )
        if let idx = tasks.firstIndex(where: { $0.id == updated.id }), tasks[idx] != updated {
            tasks[idx] = updated
        }
        if todayInspectorTasks[updated.id] != nil
            || updated.id == todayInspectorTaskId
            || (updated.parentId != nil && (updated.parentId == todayInspectorTaskId || todayInspectorTasks[updated.parentId!] != nil)) {
            cacheInspectorTask(updated, forceReplace: true)
        }
        if let dash = todayDashboard,
           let idx = dash.tasks.firstIndex(where: { $0.id == updated.id }) {
            var copy = dash.tasks
            copy[idx] = updated
            let nextDash = TodayDashboard(
                outcomes: dash.outcomes,
                tasks: copy,
                nextCursor: dash.nextCursor,
                taskTotal: copy.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count,
                doneTodayCount: max(todayCompletedTasks.count, dash.doneTodayCount ?? 0),
                pulse: dash.pulse,
                now: dash.now,
                generatedAt: dash.generatedAt
            )
            if nextDash != dash {
                todayDashboard = nextDash
                syncWidgetAndBadge()
            }
        }
    }

    // MARK: - Schedule & Native EventKit Calendar Sync

    func refreshTodaySchedule() async {
        guard let api else { return }
        let gen = sessionGeneration
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = userTimeZone
        let todayStart = cal.startOfDay(for: Date())
        guard let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) else { return }
        if let res = try? await api.calendar(from: VitalDate.formatISOUTC(todayStart), to: VitalDate.formatISOUTC(todayEnd)),
           sessionGeneration == gen {
            if todayCalendarInstances != res.instances {
                todayCalendarInstances = res.instances
            }
            syncWidgetAndBadge()
        }
    }

    func refreshSchedule(silentError: Bool = false) async {
        guard let api else { return }
        let sGen = sessionGeneration
        scheduleGeneration += 1
        let cGen = scheduleGeneration
        loadingCalendar = true
        defer {
            if scheduleGeneration == cGen { loadingCalendar = false }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = userTimeZone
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
                syncWidgetAndBadge()
            }
        } catch {
            if !silentError && sessionGeneration == sGen && scheduleGeneration == cGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func resetCalendarContext(for account: StoredSession?) {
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
            origin: account.origin, userId: account.user.id, defaults: persistPreferences ? .standard : nil
        )
        calendarPreferences = preferences
        switch accountStore.calendarSelection(origin: account.origin, userId: account.user.id) {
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

    func setCalendarSyncEnabled(_ enabled: Bool) {
        guard calendarPreferences != nil, calendarSyncEnabled != enabled else { return }
        if enabled && calendarSelectionUnavailable {
            showToast("请先重新选择日历源", isError: true)
            return
        }
        calendarConfigurationGeneration += 1
        calendarSyncEnabled = enabled
        calendarPreferences?.enabled = enabled
        calendarService.resetSyncDigest()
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
        let gen = sessionGeneration
        let sources = await calendarService.fetchAvailableCalendars()
        guard sessionGeneration == gen else { return }
        if availableCalendars != sources { availableCalendars = sources }
    }

    func toggleCalendarSelection(_ calendarId: String) {
        var set = selectedCalendarIds ?? Set(availableCalendars.filter { !$0.isSubscribed }.map(\.id))
        if !set.insert(calendarId).inserted { set.remove(calendarId) }
        setCalendarSelection(set)
    }

    func setCalendarSelection(_ ids: Set<String>) {
        guard let session else { return }
        calendarConfigurationGeneration += 1
        calendarSelectionUnavailable = false
        calendarService.resetSyncDigest()
        persistCalendarSelection(ids, for: session)
        if calendarSyncEnabled { requestCalendarSync() }
    }

    private func persistCalendarSelection(_ ids: Set<String>, for session: StoredSession) {
        selectedCalendarIds = ids
        let gen = sessionGeneration
        // A crash during a write must not restore auto-sync with a wider, stale filter.
        calendarPreferences?.enabled = false
        calendarPreferences?.hasSavedSelection = true
        accountStore.saveSelectedCalendarIds(ids, origin: session.origin, userId: session.user.id) { [weak self] saved in
            guard let self, self.sessionGeneration == gen, self.selectedCalendarIds == ids else { return }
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
        guard let api, let session, let calendarPreferences, !calendarSelectionUnavailable,
              calendarSyncEnabled || requestPermissionIfNeeded else { return }
        let gen = sessionGeneration
        let revision = calendarConfigurationGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && sessionGeneration == gen && calendarConfigurationGeneration == revision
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
                if pendingCalendarSync && sessionGeneration == gen {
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
        let initialAuthState = calendarService.authorizationState
        if calendarAuthState != initialAuthState {
            calendarAuthState = initialAuthState
        }
        if requestPermissionIfNeeded && calendarAuthState == .notDetermined {
            let granted = await calendarService.requestFullAccess()
            guard isCurrent() else { return }
            let updatedAuthState = calendarService.authorizationState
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
            let payload = try await calendarService.readSyncPayload(
                selectedCalendarIds: ids, installationId: calendarPreferences.installationId
            )
            guard isCurrent() else { return }
            if !forceUpload && calendarService.isPayloadUnchanged(payload) {
                calendarSyncStatus = "已同步，日程无变化"
                calendarLastSyncAt = Date()
                return
            }
            let result = try await api.syncDeviceCalendar(payload: payload)
            guard isCurrent() else { return }
            markLocalMutation()
            calendarService.markPayloadSynced(payload)
            calendarLastSyncAt = Date()
            calendarSyncStatus = "已同步：新增 \(result.created) / 更新 \(result.updated) / 移除 \(result.removed)"
            if result.created > 0 || result.updated > 0 || result.removed > 0 {
                await refreshToday()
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

    // MARK: - Inbox & Uploads

    func loadInbox(reset: Bool, silentError: Bool = false) async {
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
                inboxItems = col.items.map(\.listSummary)
                inboxTrimmedOnClose = false
            } else {
                let existing = Set(inboxItems.map(\.id))
                inboxItems.append(contentsOf: col.items.filter { !existing.contains($0.id) }.map(\.listSummary))
            }
            inboxNextCursor = col.nextCursor
            if selectedInboxId == nil || !inboxItems.contains(where: { $0.id == selectedInboxId }) {
                if let first = inboxItems.first {
                    await selectInboxItem(first.id)
                } else {
                    selectedInboxId = nil
                    selectedInboxDetail = nil
                    selectedInboxMarkdown = ""
                    loadedInboxBodyId = nil
                }
            } else if let currentId = selectedInboxId,
                      (selectedInboxDetail == nil || loadedInboxBodyId != currentId),
                      activeEditedInboxId != currentId {
                // Restore body if trimmed while window was closed
                await selectInboxItem(currentId)
            }
        } catch {
            if !silentError && sessionGeneration == sGen && inboxListGeneration == lGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func selectInboxItem(_ id: String, notifyIfMissing: Bool = false) async {
        let previousId = selectedInboxId
        let previousDetail = selectedInboxDetail
        let previousMarkdown = selectedInboxMarkdown
        let previousLoadedId = loadedInboxBodyId
        selectedInboxId = id
        selectedInboxDetail = inboxItems.first(where: { $0.id == id })
        selectedInboxMarkdown = ""
        loadedInboxBodyId = nil
        guard let api else { return }
        let sGen = sessionGeneration
        inboxDetailGeneration += 1
        let dGen = inboxDetailGeneration
        loadingInboxBody = true
        defer {
            if inboxDetailGeneration == dGen { loadingInboxBody = false }
        }
        async let detailResult: Result<InboxItem, Error> = {
            do { return .success(try await api.getInbox(id: id)) }
            catch { return .failure(error) }
        }()
        async let mdFetch = try? api.getInboxMarkdown(id: id)
        let (res, md) = await (detailResult, mdFetch)
        guard sessionGeneration == sGen, inboxDetailGeneration == dGen, selectedInboxId == id else { return }
        switch res {
        case .success(let detail):
            if detail.deletedAt != nil {
                inboxItems.removeAll { $0.id == id }
                removeResolvedEntityTitle(kind: "inbox", id: id, markMissing: true)
                if notifyIfMissing {
                    if let prev = previousId, prev != id, inboxItems.contains(where: { $0.id == prev }) {
                        selectedInboxId = prev
                        selectedInboxDetail = previousDetail
                        selectedInboxMarkdown = previousMarkdown
                        loadedInboxBodyId = previousLoadedId
                    } else {
                        selectedInboxId = inboxItems.first?.id
                        selectedInboxDetail = selectedInboxId.flatMap { sid in inboxItems.first(where: { $0.id == sid }) }
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                    showToast("收集条目不存在或已被删除", isError: true)
                }
                return
            }
            selectedInboxDetail = detail
            if let idx = inboxItems.firstIndex(where: { $0.id == id }) {
                inboxItems[idx] = detail.listSummary
            }
            if let md, !md.markdown.isEmpty {
                selectedInboxMarkdown = md.markdown
            } else {
                selectedInboxMarkdown = detail.extractedText ?? ""
            }
            // A plain-text preview after a failed Markdown fetch is read-only.
            // Both responses must succeed before exposing a writable document.
            if md != nil {
                loadedInboxBodyId = id
                if !inboxDraftIds.contains(id) && activeEditedInboxId != id {
                    inboxRemoteUpdatedIds.remove(id)
                }
            }
        case .failure(let error):
            if notifyIfMissing {
                if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                    inboxItems.removeAll { $0.id == id }
                    removeResolvedEntityTitle(kind: "inbox", id: id, markMissing: true)
                    if let prev = previousId, prev != id, inboxItems.contains(where: { $0.id == prev }) {
                        selectedInboxId = prev
                        selectedInboxDetail = previousDetail
                        selectedInboxMarkdown = previousMarkdown
                        loadedInboxBodyId = previousLoadedId
                    } else {
                        selectedInboxId = inboxItems.first?.id
                        selectedInboxDetail = selectedInboxId.flatMap { sid in inboxItems.first(where: { $0.id == sid }) }
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                    showToast("收集条目不存在或已被删除", isError: true)
                    return
                }
            }
            if let md, !md.markdown.isEmpty {
                selectedInboxMarkdown = md.markdown
            } else {
                selectedInboxMarkdown = selectedInboxDetail?.extractedText ?? ""
            }
        }
    }

    static var supportedInboxAssetMimes: Set<String> { InboxMedia.supportedInboxAssetMimes }

    func resolveUploadURL(attachmentId: String) async -> URL? {
        guard let api else { return nil }
        if let resp = try? await api.getUploadUrl(id: attachmentId) {
            return VitalProtocol.externalSafeURL(resp.url)
        }
        return nil
    }

    /// Uploads a dropped or pasted image/file to Vital S3 and binds it to the owning entity.
    /// Returns the server-relative `/api/v1/uploads/<id>` path + filename + isImage flag, or nil on failure.
    func uploadEditorAttachment(
        data: Data,
        mime: String,
        filename: String,
        ownerType: String,
        ownerId: String
    ) async -> (url: String, name: String, isImage: Bool)? {
        guard let api else {
            showToast("请先登录后再上传附件", isError: true)
            return nil
        }
        let maxBytes = 25 * 1024 * 1024
        guard !data.isEmpty else {
            showToast("附件内容为空", isError: true)
            return nil
        }
        guard data.count <= maxBytes else {
            showToast("附件超过 25MB 大小限制", isError: true)
            return nil
        }
        let normalizedMime = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = filename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "attachment" : filename
        guard InboxMedia.supportedEditorAttachmentMimes.contains(normalizedMime) else {
            showToast("不支持上传该文件类型（\(cleanName)）", isError: true)
            return nil
        }

        let gen = sessionGeneration
        var uploadedId: String? = nil
        do {
            let uploaded = try await api.uploadFile(data: data, mime: normalizedMime, filename: cleanName)
            uploadedId = uploaded.id
            guard !Task.isCancelled, sessionGeneration == gen else {
                await discardOrphanUploads([uploaded.id], using: api)
                return nil
            }
            try await api.bindUpload(id: uploaded.id, ownerType: ownerType, ownerId: ownerId)
            uploadedId = nil
            guard !Task.isCancelled, sessionGeneration == gen else { return nil }
            markLocalMutation()
            return (
                url: "/api/v1/uploads/\(uploaded.id)",
                name: cleanName,
                isImage: normalizedMime.hasPrefix("image/")
            )
        } catch {
            if let orphanId = uploadedId {
                await discardOrphanUploads([orphanId], using: api)
            }
            if sessionGeneration == gen, (error as? VitalError) != .cancelled, !(error is CancellationError) {
                showToast("附件上传失败：\(error.localizedDescription)", isError: true)
            }
            return nil
        }
    }

    static func normalizedWebURL(_ raw: String?) -> String? {
        VitalProtocol.normalizedWebURL(raw)
    }

    /// Resolves symlinks and validates that a local file is a regular file within `maxBytes` and has a known MIME.
    static func validatedLocalFile(at url: URL, maxBytes: Int = InboxMedia.maxFileBytes) -> InboxMedia? {
        InboxMedia.validatedLocalFile(url, allowedMimes: InboxMedia.supportedInboxFileMimes, maxBytes: maxBytes)
    }

    private func adjustInboxPending(delta: Int) {
        guard delta != 0 else { return }
        if let dash = todayDashboard {
            var p = dash.pulse
            let nextPending = max(0, p.inboxPending + delta)
            if p.inboxPending != nextPending {
                p.inboxPending = nextPending
                todayDashboard = TodayDashboard(
                    outcomes: dash.outcomes,
                    tasks: dash.tasks,
                    nextCursor: dash.nextCursor,
                    taskTotal: dash.taskTotal,
                    doneTodayCount: dash.doneTodayCount,
                    pulse: p,
                    now: dash.now,
                    generatedAt: dash.generatedAt
                )
            }
            if widget.inboxPendingCount != nextPending {
                widget.inboxPendingCount = nextPending
            }
        } else {
            let nextPending = max(0, widget.inboxPendingCount + delta)
            if widget.inboxPendingCount != nextPending {
                widget.inboxPendingCount = nextPending
            }
        }
    }

    private func discardOrphanUploads(_ ids: [String], using api: VitalAPI) async {
        guard !ids.isEmpty else { return }
        if Task.isCancelled {
            // Detached cleanup ensures DELETE requests still reach the server even when the parent Task is cancelled.
            Task.detached(priority: .utility) {
                for id in ids {
                    await api.discardUpload(id: id)
                }
            }
        } else {
            for id in ids {
                await api.discardUpload(id: id)
            }
        }
    }

    @discardableResult
    func captureInbox(
        title: String,
        url: String?,
        markdown: String?,
        attachments: [InboxMedia] = []
    ) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        for att in attachments {
            if !InboxMedia.supportedInboxAssetMimes.contains(att.mime.lowercased()) {
                showToast("收集箱附件仅支持图片或视频（不支持 \(att.filename)）", isError: true)
                return false
            }
        }

        var body: [String: Any] = ["source": "manual"]
        let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedURL = VitalProtocol.normalizedWebURL(rawURL)
        if let rawURL, !rawURL.isEmpty, normalizedURL == nil {
            showToast("请输入有效的 http:// 或 https:// 网页链接", isError: true)
            return false
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMd = markdown?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasUserNote = (trimmedMd?.isEmpty == false)

        // Reserve the intent ID before the first POST. Losing its response
        // must not create a second manual capture when the queue replays it.
        let offlineTitle = String((trimmedTitle.isEmpty ? (normalizedURL ?? "未命名收集") : trimmedTitle).prefix(500))
        var captureFields = ["title": offlineTitle]
        captureFields["url"] = normalizedURL
        if let md = trimmedMd, !md.isEmpty { captureFields["markdown"] = md }
        let intent = OfflineOperation(kind: .createInbox, payload: captureFields, label: offlineTitle)

        var unboundUploadIds: [String] = []
        do {
            // Upload temporary media files FIRST so a transient upload error never leaves duplicate inbox records.
            var uploadedAssets: [(id: String, filename: String)] = []
            for att in attachments {
                if Task.isCancelled || sessionGeneration != gen {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                }
                let data = try await att.loadData()
                guard !Task.isCancelled, sessionGeneration == gen else { throw VitalError.cancelled }
                let uploaded = try await api.uploadFile(data: data, mime: att.mime, filename: att.filename)
                unboundUploadIds.append(uploaded.id)
                guard !Task.isCancelled, sessionGeneration == gen else {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                }
                uploadedAssets.append((id: uploaded.id, filename: att.filename))
            }

            if let u = normalizedURL {
                let fallbackURLTitle = String(u.prefix(500))
                let preview: [String: Any]?
                do {
                    preview = try await api.extractInboxPreviewRaw(url: u)
                } catch VitalError.cancelled {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                } catch {
                    preview = nil
                }
                if Task.isCancelled || sessionGeneration != gen {
                    await discardOrphanUploads(unboundUploadIds, using: api)
                    unboundUploadIds.removeAll()
                    return false
                }
                if let preview {
                    let extractedTitle = (preview["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawFinal = !trimmedTitle.isEmpty ? trimmedTitle : (extractedTitle?.isEmpty == false ? extractedTitle! : fallbackURLTitle)
                    body["title"] = String(rawFinal.prefix(500))
                    body["originalUrl"] = (preview["originalUrl"] as? String) ?? u
                    if let canonical = preview["canonicalUrl"] as? String, !canonical.isEmpty { body["canonicalUrl"] = canonical }
                    // Server `docOnWrite` ignores `markdown` if `contentJson` is sent; preserve user note if typed!
                    if !hasUserNote, let contentJson = preview["contentJson"], !(contentJson is NSNull) {
                        body["contentJson"] = contentJson
                    }
                    if let text = preview["extractedText"] as? String, !text.isEmpty { body["extractedText"] = text }
                    if let excerpt = preview["excerpt"] as? String, !excerpt.isEmpty { body["excerpt"] = excerpt }
                    if let byline = preview["byline"] as? String, !byline.isEmpty { body["byline"] = byline }
                    if let site = preview["siteName"] as? String, !site.isEmpty { body["siteName"] = site }
                    if hasUserNote, let md = trimmedMd {
                        let extractedBody = (preview["extractedText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        body["markdown"] = extractedBody.isEmpty ? md : "\(md)\n\n---\n\n\(extractedBody)"
                    }
                } else {
                    body["title"] = String((trimmedTitle.isEmpty ? fallbackURLTitle : trimmedTitle).prefix(500))
                    body["originalUrl"] = u
                    if let md = trimmedMd, !md.isEmpty { body["markdown"] = md }
                }
            } else {
                body["title"] = String((trimmedTitle.isEmpty ? (attachments.first?.filename ?? "未命名收集") : trimmedTitle).prefix(500))
                if let md = trimmedMd, !md.isEmpty { body["markdown"] = md }
            }
            if Task.isCancelled || sessionGeneration != gen {
                await discardOrphanUploads(unboundUploadIds, using: api)
                unboundUploadIds.removeAll()
                return false
            }
            var created = try await api.createInbox(body: body, idempotencyKey: intent.inboxIdempotencyKey)
            guard !Task.isCancelled, sessionGeneration == gen else {
                await discardOrphanUploads(unboundUploadIds, using: api)
                unboundUploadIds.removeAll()
                return false
            }
            markLocalMutation()
            if !uploadedAssets.isEmpty {
                var existingAssets: [InboxAsset] = []
                if normalizedURL != nil {
                    // Server may idempotently reuse an existing inbox item for the same URL;
                    // fetch its current assets first so newly uploaded files are appended instead of wiping old ones.
                    let existingDetail = try await api.getInbox(id: created.id)
                    existingAssets = existingDetail.assets ?? []
                    guard !Task.isCancelled, sessionGeneration == gen else {
                        await discardOrphanUploads(unboundUploadIds, using: api)
                        unboundUploadIds.removeAll()
                        return false
                    }
                }
                let payload = InboxAssetPatch(existing: existingAssets, adding: uploadedAssets)
                created = try await api.patchInboxAssets(id: created.id, assets: payload)
                unboundUploadIds.removeAll()
                guard sessionGeneration == gen else { return false }
                markLocalMutation()
            }
            let existingItem = inboxItems.first(where: { $0.id == created.id })
                ?? (selectedInboxDetail?.id == created.id ? selectedInboxDetail : nil)
            let alreadyUnread = (existingItem?.deletedAt == nil && existingItem?.status == "unread")
            if created.status == "unread" && !alreadyUnread {
                adjustInboxPending(delta: 1)
            }
            let statusMatches = (inboxFilter == .all || inboxFilter.rawValue == created.status)
            let tagMatches = (inboxTagFilter == nil || created.tagIds.contains(inboxTagFilter!))
            inboxItems.removeAll { $0.id == created.id }
            if statusMatches && tagMatches {
                inboxItems.insert(created.listSummary, at: 0)
            }
            let canAutoSelect = activeSection == .inbox
                && statusMatches && tagMatches
                && (selectedInboxId.map { !inboxDraftIds.contains($0) } ?? true)
            if canAutoSelect {
                await selectInboxItem(created.id)
                guard sessionGeneration == gen else { return false }
            }
            showToast("已保存到收集箱")
            return true
        } catch VitalError.cancelled {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            return false
        } catch VitalError.network {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            guard sessionGeneration == gen else { return false }
            if attachments.isEmpty {
                guard offlineWrites.enqueue(intent) else { return false }
                showToast("网络离线，收集已暂存，联网后自动同步")
                return true
            } else {
                showToast("离线状态下无法上传附件，请联网后重试", isError: true)
                return false
            }
        } catch {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    /// The drop handler captures both values synchronously. Never resolve the
    /// destination from the selection after the provider returns its data.
    func receiveInboxMedia(_ media: [InboxMedia], itemId: String?, generation: Int) async {
        guard generation == sessionGeneration, isAuthenticated else { return }
        var accepted = itemId == nil ? quickCreatePendingMedia : pendingInboxUploadQueue.map(\.media)
        var rejected = 0
        for entry in media {
            guard InboxMedia.supportedInboxAssetMimes.contains(entry.mime.lowercased()),
                  InboxMedia.canAppend(entry, to: accepted) else {
                rejected += 1
                continue
            }
            accepted.append(entry)
            if let itemId {
                pendingInboxUploadQueue.append(PendingInboxUpload(itemId: itemId, media: entry))
            }
        }
        if rejected > 0 {
            showToast("已跳过 \(rejected) 个超限或不支持的附件", isError: true)
        }
        if itemId != nil {
            await drainPendingInboxUploads()
        } else if !accepted.isEmpty {
            quickCreatePendingMedia = accepted
            presentRootSheet(.quickCreateInbox)
        }
    }

    private func drainPendingInboxUploads() async {
        guard let api else { return }
        let gen = sessionGeneration
        guard !(uploadingInboxAsset && uploadingInboxAssetGen == gen) else { return }
        uploadingInboxAsset = true
        uploadingInboxAssetGen = gen
        defer {
            if uploadingInboxAssetGen == gen {
                uploadingInboxAsset = false
                uploadingInboxAssetGen = nil
            }
        }

        while !pendingInboxUploadQueue.isEmpty {
            guard sessionGeneration == gen else { return }
            let job = pendingInboxUploadQueue.removeFirst()
            do {
                let data = try await job.media.loadData()
                guard sessionGeneration == gen else { return }
                // Always read fresh server detail if local item hasn't loaded its `assets` yet so existing attachments are never overwritten.
                let latestItem: InboxItem
                if selectedInboxDetail?.id == job.itemId, let det = selectedInboxDetail, det.assets != nil, !loadingInboxBody {
                    latestItem = det
                } else {
                    latestItem = try await api.getInbox(id: job.itemId)
                    guard sessionGeneration == gen else { return }
                }
                let updated = try await uploadAndAttach(data: data, mime: job.media.mime, filename: job.media.filename, to: latestItem)
                guard sessionGeneration == gen else { return }
                markLocalMutation()
                if selectedInboxId == updated.id {
                    selectedInboxDetail = updated
                }
                if let idx = inboxItems.firstIndex(where: { $0.id == updated.id }) {
                    inboxItems[idx] = updated.listSummary
                }
                showToast("已附加「\(job.media.filename)」")
            } catch VitalError.cancelled {
                continue
            } catch {
                if sessionGeneration == gen {
                    showToast("上传「\(job.media.filename)」失败：\(error.localizedDescription)", isError: true)
                }
            }
        }
    }

    func deleteInboxAsset(item: InboxItem, attachmentId: String) async {
        guard let api else { return }
        let gen = sessionGeneration
        let remaining = (item.assets ?? []).filter { $0.attachmentId != attachmentId }
        let payload = InboxAssetPatch(existing: remaining)
        do {
            let updated = try await api.patchInboxAssets(id: item.id, assets: payload)
            guard sessionGeneration == gen else { return }
            markLocalMutation()
            if selectedInboxId == updated.id {
                selectedInboxDetail = updated
            }
            if let idx = inboxItems.firstIndex(where: { $0.id == updated.id }) {
                inboxItems[idx] = updated.listSummary
            }
            showToast("已移除附件")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func uploadAndAttach(data: Data, mime: String, filename: String, to item: InboxItem) async throws -> InboxItem {
        guard let api else { throw VitalError.unauthorized }
        let gen = sessionGeneration
        // Server `PATCH /api/v1/inbox/:id/assets` validates `INBOX_ASSET_MIME_TYPES` and auto-binds `tmp` attachments;
        // if anything fails or is cancelled before binding completes, discard the temporary upload to avoid orphan objects.
        var unboundUploadIds: [String] = []
        do {
            let uploaded = try await api.uploadFile(data: data, mime: mime, filename: filename)
            unboundUploadIds.append(uploaded.id)
            guard !Task.isCancelled, sessionGeneration == gen else {
                await discardOrphanUploads(unboundUploadIds, using: api)
                unboundUploadIds.removeAll()
                throw VitalError.cancelled
            }
            let assetsPayload = InboxAssetPatch(existing: item.assets ?? [], adding: [(uploaded.id, filename)])
            let updated = try await api.patchInboxAssets(id: item.id, assets: assetsPayload)
            unboundUploadIds.removeAll()
            return updated
        } catch {
            await discardOrphanUploads(unboundUploadIds, using: api)
            unboundUploadIds.removeAll()
            throw error
        }
    }

    func loadInboxDraft(itemId: String) -> InboxDraft? {
        guard let session else { return nil }
        return accountStore.loadInboxDrafts(origin: session.origin, userId: session.user.id)[itemId]
    }

    func saveLocalInboxDraft(_ draft: InboxDraft) {
        guard let session else { return }
        accountStore.saveInboxDraft(draft, origin: session.origin, userId: session.user.id)
        // Only publish changes to the sidebar indicator. Keep the body in a single cache.
        if !inboxDraftIds.contains(draft.itemId) {
            inboxDraftIds.insert(draft.itemId)
        }
    }

    func clearLocalInboxDraft(itemId: String) {
        if inboxDraftIds.contains(itemId) {
            inboxDraftIds.remove(itemId)
        }
        if let session {
            accountStore.removeInboxDraft(itemId: itemId, origin: session.origin, userId: session.user.id)
        }
    }

    @discardableResult
    func updateInboxItem(_ item: InboxItem, fields: [String: Any], submittedDraft: InboxDraft? = nil) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        // A deep link can recreate the editor while the original view's
        // request is in flight. Serialize content edits across view lifetimes.
        let editsContent = fields["title"] != nil || fields["markdown"] != nil
        if editsContent && !savingInboxEdits.insert(item.id).inserted {
            showToast("上一版仍在保存，请稍后再保存当前草稿", isError: true)
            return false
        }
        defer {
            if editsContent && sessionGeneration == gen { savingInboxEdits.remove(item.id) }
        }
        let snapshot = editsContent ? (submittedDraft ?? loadInboxDraft(itemId: item.id)) : nil
        var body = fields
        // When clearing markdown body explicitly, also clear extractedText/contentJson so server `docOnWrite` doesn't resurrect old text.
        if let md = body["markdown"] as? String, md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["markdown"] = ""
            body["extractedText"] = NSNull()
            body["contentJson"] = NSNull()
        }
        do {
            let wasUnread = (item.status == "unread")
            let updated = try await api.patchInbox(id: item.id, body: JSONPatch(body))
            guard sessionGeneration == gen else { return false }
            markLocalMutation()
            if editsContent, let latest = loadInboxDraft(itemId: item.id) {
                if latest == snapshot {
                    clearLocalInboxDraft(itemId: item.id)
                } else {
                    // Preserve edits made while the PATCH was in flight, even
                    // if the user has already navigated to another item.
                    saveLocalInboxDraft(InboxDraft(
                        itemId: item.id, title: latest.title, body: latest.body,
                        baseTitle: updated.title,
                        baseBody: (body["markdown"] as? String) ?? latest.baseBody,
                        updatedAt: latest.updatedAt
                    ))
                }
            }
            syncResolvedEntityTitle(
                kind: "inbox",
                id: updated.id,
                title: updated.title,
                inboxEmbed: ReportInboxEmbed(id: updated.id, title: updated.title, status: updated.status, deletedAt: updated.deletedAt)
            )
            let nowUnread = (updated.status == "unread")
            if wasUnread && !nowUnread {
                adjustInboxPending(delta: -1)
            } else if !wasUnread && nowUnread {
                adjustInboxPending(delta: 1)
            }
            let statusMatches = (inboxFilter == .all || inboxFilter.rawValue == updated.status)
            let tagMatches = (inboxTagFilter == nil || updated.tagIds.contains(inboxTagFilter!))
            if statusMatches && tagMatches {
                if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                    inboxItems[idx] = updated.listSummary
                }
                if selectedInboxId == item.id {
                    selectedInboxDetail = updated
                    if let submittedMarkdown = body["markdown"] as? String {
                        // Update UI immediately so saving completes cleanly without blocking on a secondary GET
                        // (and stays resilient if network drops right after PATCH), then refresh canonical server
                        // markdown asynchronously in the background.
                        selectedInboxMarkdown = submittedMarkdown
                        loadedInboxBodyId = item.id
                        inboxRemoteUpdatedIds.remove(item.id)
                        inboxDetailGeneration += 1
                        loadingInboxBody = false
                        let dGen = inboxDetailGeneration
                        let itemId = item.id
                        let fallbackExtracted = updated.extractedText ?? ""
                        Task { [weak self] in
                            guard let self else { return }
                            guard let serverMd = try? await api.getInboxMarkdown(id: itemId) else { return }
                            guard self.sessionGeneration == gen,
                                  self.inboxDetailGeneration == dGen,
                                  self.selectedInboxId == itemId,
                                  !self.inboxDraftIds.contains(itemId),
                                  self.activeEditedInboxId != itemId else { return }
                            self.selectedInboxMarkdown = !serverMd.markdown.isEmpty
                                ? serverMd.markdown
                                : fallbackExtracted
                            self.loadedInboxBodyId = itemId
                        }
                    }
                }
            } else {
                // Item moved out of current status or tag filter (e.g., archived from "unread" or active tag removed)
                inboxItems.removeAll { $0.id == item.id }
                if selectedInboxId == item.id {
                    selectedInboxId = inboxItems.first?.id
                    if let next = selectedInboxId {
                        await selectInboxItem(next)
                    } else {
                        inboxDetailGeneration += 1
                        selectedInboxDetail = nil
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                }
            }
            if sessionGeneration == gen {
                showToast("已更新收集条目")
            }
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    func updateInboxStatus(_ item: InboxItem, status: String) async {
        await updateInboxItem(item, fields: ["status": status])
    }

    @discardableResult
    func convertInboxToTask(_ item: InboxItem, listId: String? = nil, title: String? = nil) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        let wasUnread = (item.status == "unread")
        let targetListId = (listId?.hasPrefix("smart:") == false ? listId : nil) ?? defaultInboxListUUID()
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try await api.convertInbox(
                id: item.id,
                listId: targetListId,
                title: (cleanTitle?.isEmpty == false) ? cleanTitle : nil
            )
            guard sessionGeneration == gen else { return false }
            markLocalMutation()
            clearLocalInboxDraft(itemId: item.id)
            inboxRemoteUpdatedIds.remove(item.id)
            if inboxFilter == .all || inboxFilter == .converted {
                if let idx = inboxItems.firstIndex(where: { $0.id == item.id }) {
                    inboxItems[idx] = res.inbox.listSummary
                }
                if selectedInboxId == item.id {
                    selectedInboxDetail = res.inbox
                }
            } else {
                inboxItems.removeAll { $0.id == item.id }
                if selectedInboxId == item.id {
                    selectedInboxId = inboxItems.first?.id
                    if let next = selectedInboxId {
                        await selectInboxItem(next)
                    } else {
                        selectedInboxDetail = nil
                        selectedInboxMarkdown = ""
                        loadedInboxBodyId = nil
                    }
                }
            }
            if wasUnread {
                adjustInboxPending(delta: -1)
            }
            mergeTodayTasksInPlace([res.task])
            await refreshTaskCounts()
            showToast("已转为待办「\(res.task.title)」")
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    func deleteInboxItem(_ item: InboxItem) async {
        guard let api else { return }
        let gen = sessionGeneration
        let wasUnread = (item.status == "unread")
        do {
            try await api.deleteInbox(id: item.id)
            guard sessionGeneration == gen else { return }
            markLocalMutation()
            clearLocalInboxDraft(itemId: item.id)
            inboxRemoteUpdatedIds.remove(item.id)
            removeResolvedEntityTitle(kind: "inbox", id: item.id, markMissing: true)
            if wasUnread { adjustInboxPending(delta: -1) }
            inboxItems.removeAll { $0.id == item.id }
            if selectedInboxId == item.id {
                selectedInboxId = inboxItems.first?.id
                if let next = selectedInboxId {
                    await selectInboxItem(next)
                } else {
                    selectedInboxDetail = nil
                    selectedInboxMarkdown = ""
                    loadedInboxBodyId = nil
                }
            }
            showToast("已删除收集条目")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func handleSystemServiceCapture(text: String?, fileURLs: [URL], imageData: (Data, String, String)? = nil) {
        let gen = sessionGeneration
        quickCreatePendingMedia = []
        if let imageData {
            quickCreatePendingMedia = [InboxMedia(data: imageData.0, mime: imageData.1, filename: imageData.2)]
            quickCreateInitialText = text ?? ""
            presentRootSheet(.quickCreateInbox)
            return
        }
        if !fileURLs.isEmpty {
            Task {
                var mediaList: [InboxMedia] = []
                var textSnippets: [String] = []
                var rejectedCount = 0

                for rawURL in fileURLs {
                    guard mediaList.count + textSnippets.count < InboxMedia.maxItems,
                          let valid = InboxMedia.validatedLocalFile(rawURL, allowedMimes: InboxMedia.supportedInboxFileMimes) else {
                        rejectedCount += 1
                        continue
                    }
                    if valid.mime.hasPrefix("text/") {
                        let data = try? await valid.loadData()
                        guard self.sessionGeneration == gen else { return }
                        guard let data else {
                            rejectedCount += 1
                            continue
                        }
                        let content = String(data: data, encoding: .utf8) ?? ""
                        textSnippets.append(content.isEmpty ? valid.filename : "\(valid.filename)\n\n\(content.prefix(8000))")
                    } else if InboxMedia.supportedInboxAssetMimes.contains(valid.mime.lowercased()) {
                        mediaList.append(valid)
                    } else {
                        rejectedCount += 1
                    }
                }
                guard self.sessionGeneration == gen else { return }
                if mediaList.isEmpty && textSnippets.isEmpty {
                    if rejectedCount > 0 {
                        self.showToast("已跳过 \(rejectedCount) 个超限或不支持的文件", isError: true)
                    } else {
                        self.showToast("所选文件不支持收集或为空", isError: true)
                    }
                    return
                }
                self.quickCreatePendingMedia = mediaList
                if !textSnippets.isEmpty {
                    self.quickCreateInitialText = textSnippets.joined(separator: "\n\n---\n\n")
                } else {
                    self.quickCreateInitialText = ""
                }
                if rejectedCount > 0 {
                    self.showToast("已跳过 \(rejectedCount) 个超限或不支持的文件", isError: true)
                }
                self.presentRootSheet(.quickCreateInbox)
            }
            return
        }
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            quickCreateInitialText = trimmed
            presentRootSheet(.quickCreateInbox)
        }
    }

    // MARK: - Habits

    func refreshHabits(silentError: Bool = false) async {
        guard let api else { return }
        let gen = sessionGeneration
        habitsGeneration += 1
        let hGen = habitsGeneration
        loadingHabits = true
        defer {
            if habitsGeneration == hGen { loadingHabits = false }
        }
        do {
            let list = try await api.listHabits()
            guard sessionGeneration == gen, habitsGeneration == hGen else { return }
            if habits != list {
                habits = list
            }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = userTimeZone
            let today = Date()
            let fromDate = cal.date(byAdding: .day, value: -34, to: today) ?? today
            let checkins = try await api.listHabitCheckins(
                from: VitalDate.ymd(fromDate, timeZone: userTimeZone),
                to: VitalDate.ymd(today, timeZone: userTimeZone)
            )
            guard sessionGeneration == gen, habitsGeneration == hGen else { return }
            var mapped: [String: [String: Int]] = [:]
            for item in checkins.items {
                var dayMap: [String: Int] = [:]
                for d in item.days { dayMap[d.date] = d.done }
                mapped[item.habitId] = dayMap
            }
            if habitCheckins != mapped {
                habitCheckins = mapped
            }
        } catch {
            if !silentError && sessionGeneration == gen && habitsGeneration == hGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func tickHabit(_ habit: VitalHabit) async {
        guard let api else { return }
        guard !inFlightHabitIds.contains(habit.id) else { return }
        let target = habit.effectiveTarget
        guard habit.todayDone < target else {
            showToast("「\(habit.name)」今日已达标")
            return
        }
        let gen = sessionGeneration
        inFlightHabitIds.insert(habit.id)
        defer { if sessionGeneration == gen { inFlightHabitIds.remove(habit.id) } }

        let original = habit
        let todayKey = VitalDate.ymd(Date(), timeZone: userTimeZone)
        let prevDayCount = habitCheckins[habit.id]?[todayKey] ?? habit.todayDone

        let intent = OfflineOperation(
            kind: .tickHabit, targetId: habit.id,
            payload: ["day": todayKey, "timezone": userTimeZone.identifier], label: habit.name
        )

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
            let updated = try await intent.tick(using: api, timeZone: userTimeZone)
            guard sessionGeneration == gen else { return }
            markLocalMutation()
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = updated
            }
            var synced = habitCheckins[habit.id] ?? [:]
            synced[todayKey] = updated.todayDone
            habitCheckins[habit.id] = synced
            await refreshTaskCounts()
            if activeSection == .schedule {
                await refreshSchedule()
            } else {
                await refreshTodaySchedule()
            }
            guard sessionGeneration == gen else { return }
            showToast("已打卡「\(habit.name)」", actionLabel: "撤销") { [weak self] in
                Task {
                    guard let self, self.sessionGeneration == gen, intent.isTickForToday(in: self.userTimeZone) else { return }
                    await self.undoHabitTick(updated)
                }
            }
        } catch {
            guard sessionGeneration == gen else { return }
            if case VitalError.network = error {
                if offlineWrites.enqueue(intent) {
                    showToast("当前离线，打卡已暂存，联网后自动同步")
                    return
                }
            } else {
                showToast(error.localizedDescription, isError: true)
            }
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = original
            }
            var rollback = habitCheckins[habit.id] ?? [:]
            rollback[todayKey] = prevDayCount
            habitCheckins[habit.id] = rollback
        }
    }

    /// Reverses the latest check-in today for a habit using offline queue cancellation or the server's `uncompleteTask` contract.
    func undoHabitTick(_ habit: VitalHabit) async {
        guard let api else { return }
        guard habit.todayDone > 0 else { return }
        guard !inFlightHabitIds.contains(habit.id) else { return }
        let gen = sessionGeneration
        inFlightHabitIds.insert(habit.id)
        defer { if sessionGeneration == gen { inFlightHabitIds.remove(habit.id) } }

        if let pending = offlineQueue.last(where: {
            $0.kind == .tickHabit && $0.targetId == habit.id && $0.isTickForToday(in: userTimeZone)
        }) {
            guard discardOfflineOperation(id: pending.id) else { return }
            let todayKey = VitalDate.ymd(Date(), timeZone: userTimeZone)
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx].todayDone = max(0, habits[idx].todayDone - 1)
                var dayMap = habitCheckins[habit.id] ?? [:]
                dayMap[todayKey] = habits[idx].todayDone
                habitCheckins[habit.id] = dayMap
            } else if var dayMap = habitCheckins[habit.id], let cur = dayMap[todayKey] {
                dayMap[todayKey] = max(0, cur - 1)
                habitCheckins[habit.id] = dayMap
            }
            showToast("已撤销暂存的「\(habit.name)」打卡")
            return
        }

        do {
            var candidates: [VitalTask] = []
            var cursor: String? = nil
            var pages = 0
            while pages < 3 {
                pages += 1
                let completed = try await api.listTasks(
                    listId: SmartListId.done.rawValue,
                    scope: "completedToday",
                    cursor: cursor,
                    limit: 100
                )
                guard sessionGeneration == gen else { return }
                candidates.append(contentsOf: completed.items.filter {
                    $0.habitId == habit.id && $0.status == .done && $0.completionId != nil
                })
                if let next = completed.nextCursor, !next.isEmpty {
                    cursor = next
                } else {
                    break
                }
            }
            let latest = candidates
                .sorted { ($0.completedAt ?? $0.updatedAt) > ($1.completedAt ?? $1.updatedAt) }
                .first
            guard let target = latest, let completionId = target.completionId else {
                await refreshHabits()
                guard sessionGeneration == gen else { return }
                showToast("未找到今日可撤销的打卡记录", isError: true)
                return
            }
            _ = try await api.uncompleteTask(id: target.id, completionId: completionId)
            guard sessionGeneration == gen else { return }
            markLocalMutation()
            await refreshHabits()
            await refreshTaskCounts()
            if activeSection == .schedule {
                await refreshSchedule()
            } else {
                await refreshTodaySchedule()
            }
            guard sessionGeneration == gen else { return }
            showToast("已撤销今日「\(habit.name)」的最近一次打卡")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    static func normalizedHHMM(_ raw: String?) -> String? {
        VitalProtocol.normalizedHHMM(raw)
    }

    @discardableResult
    func createHabit(name: String, kind: String, targetCount: Int?, windowStart: String? = nil, windowEnd: String? = nil, outcomeId: String? = nil) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let cleanStart: String?
        if let ws = windowStart, !ws.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(ws) else {
                showToast("开始时间请使用 HH:mm 格式（例如 07:00）", isError: true)
                return false
            }
            cleanStart = norm
        } else {
            cleanStart = nil
        }
        let cleanEnd: String?
        if let we = windowEnd, !we.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(we) else {
                showToast("结束时间请使用 HH:mm 格式（例如 22:00）", isError: true)
                return false
            }
            cleanEnd = norm
        } else {
            cleanEnd = nil
        }
        if (cleanStart == nil) != (cleanEnd == nil) {
            showToast("时间窗需同时填写开始和结束时间，或两者都留空", isError: true)
            return false
        }
        if let s = cleanStart, let e = cleanEnd, s >= e {
            showToast("结束时间窗必须晚于开始时间窗", isError: true)
            return false
        }

        do {
            let created = try await api.createHabit(
                name: trimmed,
                kind: kind,
                targetCount: targetCount,
                windowStart: cleanStart,
                windowEnd: cleanEnd,
                outcomeId: outcomeId
            )
            guard sessionGeneration == gen else { return false }
            markLocalMutation()
            habits.append(created)
            showToast("已新建习惯「\(created.name)」")
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    @discardableResult
    func updateHabit(
        _ habit: VitalHabit,
        name: String,
        targetCount: Int?,
        windowStart: String?,
        windowEnd: String?,
        active: Bool,
        outcomeId: String?
    ) async -> Bool {
        guard let api else { return false }
        let gen = sessionGeneration

        let cleanStartStr: String?
        if let ws = windowStart, !ws.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(ws) else {
                showToast("开始时间请使用 HH:mm 格式（例如 07:00）", isError: true)
                return false
            }
            cleanStartStr = norm
        } else {
            cleanStartStr = nil
        }
        let cleanEndStr: String?
        if let we = windowEnd, !we.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(we) else {
                showToast("结束时间请使用 HH:mm 格式（例如 22:00）", isError: true)
                return false
            }
            cleanEndStr = norm
        } else {
            cleanEndStr = nil
        }
        if (cleanStartStr == nil) != (cleanEndStr == nil) {
            showToast("时间窗需同时填写开始和结束时间，或两者都留空", isError: true)
            return false
        }
        if let s = cleanStartStr, let e = cleanEndStr, s >= e {
            showToast("结束时间窗必须晚于开始时间窗", isError: true)
            return false
        }
        let cleanStart: Any = cleanStartStr ?? NSNull()
        let cleanEnd: Any = cleanEndStr ?? NSNull()

        var body: [String: Any] = [
            "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "active": active,
            "windowStart": cleanStart,
            "windowEnd": cleanEnd,
            "outcomeId": (outcomeId?.isEmpty == false) ? outcomeId! : NSNull(),
        ]
        if habit.kind == "count", let targetCount {
            body["targetCount"] = targetCount
        }
        do {
            var updated = try await api.patchHabit(id: habit.id, body: JSONPatch(body))
            guard sessionGeneration == gen else { return false }
            // Server `PATCH /api/v1/habits/:id` omits today's live check-in counts (`0, 0`) — preserve local progress!
            if updated.todayDone == 0 && updated.todayTotal == 0 {
                updated.todayDone = habit.todayDone
                updated.todayTotal = updated.kind == "count" ? (updated.targetCount ?? habit.todayTotal) : 1
            }
            markLocalMutation()
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = updated
            }
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return true }
            if activeSection == .schedule || !calendarInstances.isEmpty {
                await refreshSchedule(silentError: activeSection != .schedule)
                guard sessionGeneration == gen else { return true }
            }
            await refreshTodaySchedule()
            guard sessionGeneration == gen else { return true }
            showToast("已更新习惯「\(updated.name)」")
            return true
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    func deleteHabit(_ habit: VitalHabit) async {
        guard let api else { return }
        let gen = sessionGeneration
        do {
            try await api.deleteHabit(id: habit.id)
            guard sessionGeneration == gen else { return }
            markLocalMutation()
            habits.removeAll { $0.id == habit.id }
            habitCheckins.removeValue(forKey: habit.id)
            await refreshTaskCounts()
            guard sessionGeneration == gen else { return }
            if activeSection == .schedule || !calendarInstances.isEmpty {
                await refreshSchedule(silentError: activeSection != .schedule)
                guard sessionGeneration == gen else { return }
            }
            await refreshTodaySchedule()
            guard sessionGeneration == gen else { return }
            showToast("已删除习惯")
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: - Reports & Review

    /// Whether `reportAnchorDate` falls inside the user's current period (in `userTimeZone`),
    /// so we omit `at` (letting the server compute today cleanly even when local TZ is ahead of `user.timezone`)
    /// and accurately disable the forward `>` button.
    var isViewingCurrentReportPeriod: Bool {
        let _ = currentDayKey
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = userTimeZone
        let now = Date()
        switch reportPeriodType {
        case .daily:
            return VitalDate.ymd(reportAnchorDate, timeZone: userTimeZone) >= VitalDate.ymd(now, timeZone: userTimeZone)
        case .weekly:
            let weekStart = weekStartsOnMonday ? 1 : 0
            return VitalDate.startOfWeekYMD(for: reportAnchorDate, weekStartsOn: weekStart, timeZone: userTimeZone)
                >= VitalDate.startOfWeekYMD(for: now, weekStartsOn: weekStart, timeZone: userTimeZone)
        case .monthly:
            return cal.isDate(reportAnchorDate, equalTo: now, toGranularity: .month)
                || reportAnchorDate > now
        case .yearly:
            return cal.isDate(reportAnchorDate, equalTo: now, toGranularity: .year)
                || reportAnchorDate > now
        }
    }

    var canShiftReportForward: Bool {
        !isViewingCurrentReportPeriod
    }

    private func upsertReportListItem(from report: VitalReport) {
        let summary = ReportListItem(
            id: report.id,
            type: report.type,
            periodStart: report.periodStart,
            periodEnd: report.periodEnd,
            title: report.title,
            revision: report.revision,
            snapshotAt: report.snapshotAt,
            createdAt: report.createdAt,
            updatedAt: report.updatedAt
        )
        if let idx = reportList.firstIndex(where: { $0.id == report.id }) {
            reportList[idx] = summary
        } else {
            reportList.insert(summary, at: 0)
            reportList.sort { $0.periodStart > $1.periodStart }
        }
    }

    func refreshReports() async {
        guard let api else { return }
        let sGen = sessionGeneration
        reportGeneration += 1
        let rGen = reportGeneration
        loadingReports = true
        defer {
            if reportGeneration == rGen { loadingReports = false }
        }
        // Omit `at` for current period so a local timezone ahead of `user.timezone` never triggers 400.
        let anchorYmd: String? = isViewingCurrentReportPeriod
            ? nil
            : VitalDate.ymd(reportAnchorDate, timeZone: userTimeZone)
        do {
            async let listTask = api.listReports(type: reportPeriodType, limit: 50)
            async let currentTask = api.getCurrentReport(type: reportPeriodType, at: anchorYmd)
            async let overviewTask = api.getReportOverview(type: reportPeriodType, at: anchorYmd)
            let (col, current, overview) = try await (listTask, currentTask, overviewTask)
            guard sessionGeneration == sGen, reportGeneration == rGen else { return }
            reportList = col.items
            reportsNextCursor = col.nextCursor
            // `getCurrentReport` lazily inserts a brand-new period row; ensure it appears in the left list even if `listReports` raced ahead.
            upsertReportListItem(from: current)
            if selectedReportReview != nil && selectedReportReview?.reportId != current.id {
                selectedReportReview = nil
            }
            selectedReport = current
            reportOverview = overview
            if latestReportDraft(reportId: current.id) == nil {
                setReportConflict(nil, for: current.id)
            }
            await loadReportReview(reportId: current.id)
        } catch {
            if sessionGeneration == sGen && reportGeneration == rGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func loadMoreReports() async {
        guard let api, let cursor = reportsNextCursor else { return }
        let sGen = sessionGeneration
        guard !(loadingMoreReports && loadingMoreReportsGen == sGen) else { return }
        let rGen = reportGeneration
        loadingMoreReports = true
        loadingMoreReportsGen = sGen
        defer {
            if loadingMoreReportsGen == sGen {
                loadingMoreReports = false
                loadingMoreReportsGen = nil
            }
        }
        do {
            let col = try await api.listReports(type: reportPeriodType, cursor: cursor, limit: 50)
            guard sessionGeneration == sGen, reportGeneration == rGen else { return }
            let existing = Set(reportList.map(\.id))
            reportList.append(contentsOf: col.items.filter { !existing.contains($0.id) })
            reportsNextCursor = col.nextCursor
        } catch {
            if sessionGeneration == sGen {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func shiftReportPeriod(_ delta: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = userTimeZone
        let today = Date()
        if delta > 0 && !canShiftReportForward { return }
        let candidate: Date?
        switch reportPeriodType {
        case .daily:
            candidate = cal.date(byAdding: .day, value: delta, to: reportAnchorDate)
        case .weekly:
            candidate = cal.date(byAdding: .day, value: delta * 7, to: reportAnchorDate)
        case .monthly:
            candidate = cal.date(byAdding: .month, value: delta, to: reportAnchorDate)
        case .yearly:
            candidate = cal.date(byAdding: .year, value: delta, to: reportAnchorDate)
        }
        guard let candidate else { return }
        reportAnchorDate = min(candidate, today)
        Task { await refreshReports() }
    }

    @discardableResult
    func openReport(id: String) async -> VitalReport? {
        guard let api else { return nil }
        let sGen = sessionGeneration
        reportGeneration += 1
        let rGen = reportGeneration
        if selectedReportReview != nil && selectedReportReview?.reportId != id {
            selectedReportReview = nil
        }
        if reportReviewError != nil {
            reportReviewError = nil
        }
        loadingReports = true
        defer {
            if reportGeneration == rGen { loadingReports = false }
        }
        do {
            let rep = try await api.getReport(id: id)
            guard !Task.isCancelled, sessionGeneration == sGen, reportGeneration == rGen else { return nil }
            let typeChanged = (reportPeriodType != rep.type)
            reportPeriodType = rep.type
            if selectedReportReview != nil && selectedReportReview?.reportId != rep.id {
                selectedReportReview = nil
            }
            selectedReport = rep
            if latestReportDraft(reportId: rep.id) == nil {
                setReportConflict(nil, for: rep.id)
            }
            if let anchor = VitalDate.parseYMD(rep.periodStart, timeZone: userTimeZone) {
                reportAnchorDate = min(anchor, Date())
                let ovAt = isViewingCurrentReportPeriod ? nil : rep.periodStart
                if let ov = try? await api.getReportOverview(type: rep.type, at: ovAt),
                   sessionGeneration == sGen, reportGeneration == rGen {
                    reportOverview = ov
                }
            }
            guard !Task.isCancelled, sessionGeneration == sGen, reportGeneration == rGen else { return nil }
            if typeChanged || reportList.isEmpty {
                if let col = try? await api.listReports(type: rep.type, limit: 50),
                   sessionGeneration == sGen, reportGeneration == rGen {
                    reportList = col.items
                    reportsNextCursor = col.nextCursor
                }
            }
            guard !Task.isCancelled, sessionGeneration == sGen, reportGeneration == rGen else { return nil }
            await loadReportReview(reportId: rep.id)
            guard !Task.isCancelled, sessionGeneration == sGen, reportGeneration == rGen else { return nil }
            return rep
        } catch {
            if sessionGeneration == sGen && reportGeneration == rGen {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    /// Lightweight O(1)/small lookup for `[[task:<id>]]` and `[[inbox:<id>]]` display titles
    /// without allocating a full `ReportEmbeds` dictionary on every SwiftUI body evaluation.
    func cachedEntityTitle(kind: String, id: String) -> String? {
        resolvedEntityChip(kind: kind, id: id)?.title
            ?? (kind.lowercased() == "task"
                ? selectedReport?.embeds?.tasks[id]?.title
                : (kind.lowercased() == "inbox" ? selectedReport?.embeds?.inbox[id]?.title : nil))
    }

    /// Lightweight per-chip lookup for `MarkdownDocumentView` so articles without entity links
    /// never read task/inbox arrays or allocate a full `ReportEmbeds` map during `body`.
    func resolvedEntityChip(kind: String, id: String) -> (title: String, isDone: Bool)? {
        switch kind.lowercased() {
        case "task":
            if let task = cachedTask(id: id) {
                return (task.title, task.status == .done)
            }
            if let embed = resolvedTaskEmbeds[id] {
                return (embed.title, embed.status == .done)
            }
            if let title = resolvedEntityTitles["task:\(id)"] {
                return (title, false)
            }
            return nil
        case "inbox":
            if let det = selectedInboxDetail, det.id == id {
                return (det.title, false)
            }
            if let item = inboxItems.first(where: { $0.id == id }) {
                return (item.title, false)
            }
            if let embed = resolvedInboxEmbeds[id] {
                return (embed.title, false)
            }
            if let title = resolvedEntityTitles["inbox:\(id)"] {
                return (title, false)
            }
            return nil
        default:
            return nil
        }
    }

    /// Lazily resolves display titles for `[[task:<id>]]` and `[[inbox:<id>]]` links not yet present in
    /// local caches, under a bounded concurrency cap (max 4 in-flight) and negative cache for missing IDs.
    func hydrateEntityTitles(for entities: [(kind: String, id: String)]) {
        guard api != nil, isAuthenticated, online, !entities.isEmpty else { return }
        var enqueued = false
        for entity in entities {
            guard entityTitlePendingQueue.count < Self.maxPendingEntityTitleQueue else { break }
            let kind = entity.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let id = entity.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (kind == "task" || kind == "inbox"), !id.isEmpty else { continue }
            let key = "\(kind):\(id)"
            if cachedEntityTitle(kind: kind, id: id) != nil { continue }
            if entityTitleInFlight.contains(key)
                || entityTitleMissing.contains(key)
                || entityTitlePendingQueue.contains(where: { $0.key == key }) {
                continue
            }
            entityTitlePendingQueue.append((kind: kind, id: id, key: key))
            enqueued = true
        }
        if enqueued {
            pumpEntityTitleHydrationQueue()
        }
    }

    private func pumpEntityTitleHydrationQueue() {
        guard let api, isAuthenticated, online else { return }
        let gen = sessionGeneration
        while entityTitleInFlight.count < Self.maxConcurrentEntityTitleFetches,
              !entityTitlePendingQueue.isEmpty {
            let next = entityTitlePendingQueue.removeFirst()
            guard resolvedEntityTitles[next.key] == nil,
                  !entityTitleInFlight.contains(next.key),
                  !entityTitleMissing.contains(next.key) else {
                continue
            }
            entityTitleInFlight.insert(next.key)
            let work = Task<Void, Never> { [weak self] in
                guard let self else { return }
                defer {
                    if self.sessionGeneration == gen {
                        self.entityTitleInFlight.remove(next.key)
                        self.entityTitleActiveTasks.removeValue(forKey: next.key)
                        self.pumpEntityTitleHydrationQueue()
                    }
                }
                do {
                    if next.kind == "task" {
                        let task = try await api.getTask(id: next.id)
                        guard !Task.isCancelled, self.sessionGeneration == gen else { return }
                        if task.deletedAt != nil {
                            self.recordMissingEntityTitle(next.key)
                        } else {
                            self.storeResolvedEntityTitle(
                                key: next.key,
                                title: task.title,
                                taskEmbed: ReportTaskEmbed(id: task.id, title: task.title, status: task.status, deletedAt: nil),
                                inboxEmbed: nil
                            )
                        }
                    } else if next.kind == "inbox" {
                        let item = try await api.getInbox(id: next.id)
                        guard !Task.isCancelled, self.sessionGeneration == gen else { return }
                        if item.deletedAt != nil {
                            self.recordMissingEntityTitle(next.key)
                        } else {
                            self.storeResolvedEntityTitle(
                                key: next.key,
                                title: item.title,
                                taskEmbed: nil,
                                inboxEmbed: ReportInboxEmbed(id: item.id, title: item.title, status: item.status, deletedAt: nil)
                            )
                        }
                    }
                } catch let VitalError.server(status, _, _) where status == 404 || status == 410 {
                    guard !Task.isCancelled, self.sessionGeneration == gen else { return }
                    self.recordMissingEntityTitle(next.key)
                } catch {
                    // Transient timeouts, 5xx, rate-limits, cancellations, or offline errors must NOT poison `entityTitleMissing`.
                    return
                }
            }
            entityTitleActiveTasks[next.key] = work
        }
    }

    private func storeResolvedEntityTitle(
        key: String,
        title: String,
        taskEmbed: ReportTaskEmbed?,
        inboxEmbed: ReportInboxEmbed?
    ) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            recordMissingEntityTitle(key)
            return
        }
        if resolvedEntityTitles[key] == nil {
            resolvedEntityTitleOrder.append(key)
        }
        if resolvedEntityTitles[key] != trimmed {
            resolvedEntityTitles[key] = trimmed
        }
        if let taskEmbed, resolvedTaskEmbeds[taskEmbed.id] != taskEmbed {
            resolvedTaskEmbeds[taskEmbed.id] = taskEmbed
        }
        if let inboxEmbed, resolvedInboxEmbeds[inboxEmbed.id] != inboxEmbed {
            resolvedInboxEmbeds[inboxEmbed.id] = inboxEmbed
        }
        while resolvedEntityTitleOrder.count > Self.maxResolvedEntityTitles {
            let evicted = resolvedEntityTitleOrder.removeFirst()
            if resolvedEntityTitles[evicted] != nil {
                resolvedEntityTitles.removeValue(forKey: evicted)
            }
            if evicted.hasPrefix("task:") {
                let id = String(evicted.dropFirst(5))
                if resolvedTaskEmbeds[id] != nil {
                    resolvedTaskEmbeds.removeValue(forKey: id)
                }
            } else if evicted.hasPrefix("inbox:") {
                let id = String(evicted.dropFirst(6))
                if resolvedInboxEmbeds[id] != nil {
                    resolvedInboxEmbeds.removeValue(forKey: id)
                }
            }
        }
    }

    private func syncResolvedEntityTitle(
        kind: String,
        id: String,
        title: String,
        taskEmbed: ReportTaskEmbed? = nil,
        inboxEmbed: ReportInboxEmbed? = nil
    ) {
        let key = "\(kind):\(id)"
        guard resolvedEntityTitles[key] != nil else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if resolvedEntityTitles[key] != trimmed {
            resolvedEntityTitles[key] = trimmed
        }
        if let taskEmbed, resolvedTaskEmbeds[id] != taskEmbed {
            resolvedTaskEmbeds[id] = taskEmbed
        }
        if let inboxEmbed, resolvedInboxEmbeds[id] != inboxEmbed {
            resolvedInboxEmbeds[id] = inboxEmbed
        }
    }

    private func removeResolvedEntityTitle(kind: String, id: String, markMissing: Bool = false) {
        let key = "\(kind):\(id)"
        if resolvedEntityTitles[key] != nil {
            resolvedEntityTitles.removeValue(forKey: key)
            resolvedEntityTitleOrder.removeAll { $0 == key }
        }
        if kind == "task" {
            if resolvedTaskEmbeds[id] != nil {
                resolvedTaskEmbeds.removeValue(forKey: id)
            }
        } else if kind == "inbox" {
            if resolvedInboxEmbeds[id] != nil {
                resolvedInboxEmbeds.removeValue(forKey: id)
            }
        }
        if markMissing {
            recordMissingEntityTitle(key)
        }
    }

    private func recordMissingEntityTitle(_ key: String) {
        entityTitleMissing.insert(key)
        if entityTitleMissing.count > 400 {
            entityTitleMissing.removeAll()
            entityTitleMissing.insert(key)
        }
    }

    private func resetEntityTitleHydrationCache() {
        for work in entityTitleActiveTasks.values { work.cancel() }
        entityTitleActiveTasks.removeAll()
        entityTitlePendingQueue.removeAll()
        entityTitleInFlight.removeAll()
        entityTitleMissing.removeAll()
        resolvedEntityTitleOrder.removeAll()
        if !resolvedTaskEmbeds.isEmpty {
            resolvedTaskEmbeds = [:]
        }
        if !resolvedInboxEmbeds.isEmpty {
            resolvedInboxEmbeds = [:]
        }
        if !resolvedEntityTitles.isEmpty {
            resolvedEntityTitles = [:]
        }
    }

    func loadReportReview(reportId: String) async {
        guard let api else { return }
        let sGen = sessionGeneration
        if reportReviewError != nil {
            reportReviewError = nil
        }
        do {
            let review = try await api.getReportReview(id: reportId)
            guard sessionGeneration == sGen, selectedReport?.id == reportId else { return }
            selectedReportReview = review
            if reportReviewError != nil {
                reportReviewError = nil
            }
        } catch VitalError.cancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            if sessionGeneration == sGen && selectedReport?.id == reportId {
                reportReviewError = error.localizedDescription
            }
        }
    }

    func saveReport(
        _ report: VitalReport,
        title: String,
        bodyMd: String,
        baseRevision: Int? = nil,
        silentToast: Bool = false,
        showErrorToast: Bool? = nil,
        clearDraft: Bool = true
    ) async -> VitalReport? {
        guard let api else { return nil }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            if showErrorToast ?? !silentToast { showToast("复盘标题不能为空", isError: true) }
            return nil
        }
        let gen = sessionGeneration
        do {
            let saved = try await api.patchReport(
                id: report.id,
                revision: baseRevision ?? report.revision,
                title: cleanTitle,
                bodyMd: bodyMd
            )
            guard sessionGeneration == gen else { return nil }
            markLocalMutation()
            setReportConflict(nil, for: report.id)
            if selectedReport?.id == saved.id {
                selectedReport = saved
            }
            if let idx = reportList.firstIndex(where: { $0.id == saved.id }) {
                reportList[idx].title = saved.title
                reportList[idx].revision = saved.revision
                reportList[idx].updatedAt = saved.updatedAt
            }
            if clearDraft {
                clearReportDraft(reportId: report.id)
            }
            if !silentToast {
                showToast("复盘已保存（v\(saved.revision)）")
            }
            return saved
        } catch VitalError.conflict(let msg) {
            if sessionGeneration == gen {
                setReportConflict(msg, for: report.id)
                showToast("复盘已在其他设备修改，可复制本机内容或刷新合并", isError: true)
                if !windowVisible && !hasFlushableUnsavedWork {
                    onDraftsClearedWhileWindowHidden?()
                }
            }
            return nil
        } catch {
            if sessionGeneration == gen && (showErrorToast ?? (!silentToast || isValidationError(error))) {
                showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    @discardableResult
    func fillCurrentReport(
        _ report: VitalReport,
        dirtyTitle: String? = nil,
        dirtyBody: String? = nil,
        baseRevision: Int? = nil
    ) async -> (report: VitalReport?, didFill: Bool) {
        guard let api else { return (nil, false) }
        let gen = sessionGeneration
        var target = report
        var savedPreEdit: VitalReport? = nil
        // Save local edits first so `fillReport` appends cleanly instead of discarding unsaved changes.
        if let dirtyTitle, let dirtyBody {
            guard let saved = await saveReport(
                report,
                title: dirtyTitle,
                bodyMd: dirtyBody,
                baseRevision: baseRevision,
                silentToast: true,
                showErrorToast: true
            ) else {
                return (nil, false)
            }
            target = saved
            savedPreEdit = saved
        }
        do {
            let updated = try await api.fillReport(id: target.id, revision: target.revision)
            guard sessionGeneration == gen else { return (savedPreEdit, false) }
            markLocalMutation()
            selectedReport = updated
            upsertReportListItem(from: updated)
            clearReportDraft(reportId: updated.id)
            showToast("已填充本期任务与收集汇总")
            return (updated, true)
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return (savedPreEdit, false)
        }
    }

    @discardableResult
    func generateCurrentReportAI(_ report: VitalReport, dirtyTitle: String? = nil, dirtyBody: String? = nil, baseRevision: Int? = nil) async -> VitalReport? {
        guard let api else { return nil }
        guard report.type == .daily else {
            showToast("服务端目前仅支持日复盘 AI 生成", isError: true)
            return nil
        }
        let gen = sessionGeneration
        var target = report
        // Flush unsaved local edits first so async worker generation never collides with dirty client state.
        if let dirtyTitle, let dirtyBody {
            guard let saved = await saveReport(
                report,
                title: dirtyTitle,
                bodyMd: dirtyBody,
                baseRevision: baseRevision,
                silentToast: true,
                showErrorToast: true
            ) else {
                return nil
            }
            target = saved
        }
        do {
            let result = try await api.generateReport(id: target.id)
            guard sessionGeneration == gen else { return nil }
            if result.status == "queued" {
                showToast("已加入 AI 复盘生成队列，稍后自动同步")
                return target
            } else {
                showToast("当前服务端未开启 AI 复盘生成", isError: true)
                return target
            }
        } catch {
            if sessionGeneration == gen {
                showToast(error.localizedDescription, isError: true)
            }
            return target
        }
    }

    func latestReportDraft(reportId: String) -> ReportDraft? {
        guard let session else { return reportDrafts[reportId] }
        return accountStore.loadReportDrafts(origin: session.origin, userId: session.user.id)[reportId] ?? reportDrafts[reportId]
    }

    func saveReportDraft(
        reportId: String,
        title: String,
        bodyMd: String,
        baseRevision: Int,
        immediate: Bool = false,
        savedAt: Date = Date()
    ) {
        guard let session else { return }
        let draft = ReportDraft(reportId: reportId, title: title, bodyMd: bodyMd, baseRevision: baseRevision, savedAt: savedAt)
        accountStore.saveReportDraft(draft, origin: session.origin, userId: session.user.id, immediate: immediate)
        // Only publish clean -> dirty transition to avoid tree-wide SwiftUI invalidation on every keystroke,
        // unless saving an immediate snapshot (e.g., on disappear / detached flush).
        if reportDrafts[reportId] == nil || immediate {
            reportDrafts[reportId] = draft
        }
    }

    func flushDetachedReportEdit(
        reportId: String,
        periodType: String,
        periodKey: String,
        content: String,
        baseUpdatedAt: String? = nil,
        title: String? = nil,
        baseRevision: Int? = nil,
        draftSavedAt: Date? = nil
    ) {
        let flushKey = "report:\(reportId)"
        let previous = inFlightDetachedFlushes[flushKey]

        let existingDraft = latestReportDraft(reportId: reportId)
        let cachedSelected = (selectedReport?.id == reportId) ? selectedReport : nil
        let cachedListItem = reportList.first(where: { $0.id == reportId })

        let effectiveTitle: String = {
            if let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            if let raw = existingDraft?.title.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            if let raw = cachedSelected?.title.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            if let raw = cachedListItem?.title.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            let fallbackKey = periodKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !fallbackKey.isEmpty { return fallbackKey }
            return ReportPeriodType(rawValue: periodType)?.label ?? "复盘"
        }()

        let effectiveBaseRevision: Int = {
            if let rev = baseRevision { return rev }
            if let rev = existingDraft?.baseRevision { return rev }
            if let raw = baseUpdatedAt?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsedRev = Int(raw) {
                return parsedRev
            }
            if let rev = cachedSelected?.revision { return rev }
            if let rev = cachedListItem?.revision { return rev }
            return 0
        }()

        let effectiveSavedAt: Date = {
            if let draftSavedAt { return draftSavedAt }
            if let existingDraft,
               existingDraft.bodyMd == content,
               existingDraft.title == effectiveTitle {
                return existingDraft.savedAt
            }
            let now = Date()
            if let existing = existingDraft?.savedAt, now <= existing {
                return existing.addingTimeInterval(0.000_001)
            }
            return now
        }()

        saveReportDraft(
            reportId: reportId,
            title: effectiveTitle,
            bodyMd: content,
            baseRevision: effectiveBaseRevision,
            immediate: true,
            savedAt: effectiveSavedAt
        )

        guard api != nil, online, isAuthenticated else { return }
        let gen = sessionGeneration
        let baselineReport = cachedSelected ?? VitalReport(
            id: reportId,
            type: cachedListItem?.type ?? ReportPeriodType(rawValue: periodType) ?? reportPeriodType,
            periodStart: cachedListItem?.periodStart ?? periodKey,
            periodEnd: cachedListItem?.periodEnd ?? periodKey,
            title: effectiveTitle,
            revision: effectiveBaseRevision,
            snapshotAt: cachedListItem?.snapshotAt,
            createdAt: cachedListItem?.createdAt ?? "",
            updatedAt: cachedListItem?.updatedAt ?? baseUpdatedAt ?? "",
            bodyMd: content,
            embeds: nil
        )

        let work = Task<Void, Never> { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.sessionGeneration == gen else { return }
            guard let latestDraft = self.latestReportDraft(reportId: reportId) else { return }
            // Skip if superseded by a newer edit/flush snapshot or already in conflict.
            if latestDraft.savedAt > effectiveSavedAt { return }
            guard self.reportConflict(for: reportId) == nil else { return }

            let sendRevision = latestDraft.baseRevision
            var targetReport = (self.selectedReport?.id == reportId ? self.selectedReport : nil) ?? baselineReport
            targetReport.revision = sendRevision

            let saved = await self.saveReport(
                targetReport,
                title: effectiveTitle,
                bodyMd: content,
                baseRevision: sendRevision,
                silentToast: true,
                clearDraft: false
            )
            guard self.sessionGeneration == gen else { return }
            if let saved {
                if let prevFlushed = self.reportLastFlushedSavedAt[reportId] {
                    if effectiveSavedAt > prevFlushed {
                        self.reportLastFlushedSavedAt[reportId] = effectiveSavedAt
                    }
                } else {
                    self.reportLastFlushedSavedAt[reportId] = effectiveSavedAt
                }
                if let currentDraft = self.latestReportDraft(reportId: reportId) {
                    if currentDraft.savedAt <= effectiveSavedAt {
                        self.clearReportDraft(reportId: reportId)
                    } else if currentDraft.baseRevision == sendRevision {
                        self.saveReportDraft(
                            reportId: reportId,
                            title: currentDraft.title,
                            bodyMd: currentDraft.bodyMd,
                            baseRevision: saved.revision,
                            immediate: true,
                            savedAt: currentDraft.savedAt
                        )
                    }
                } else {
                    self.clearReportDraft(reportId: reportId)
                }
            }
        }
        inFlightDetachedFlushes[flushKey] = work
        Task { @MainActor [weak self] in
            await work.value
            if self?.inFlightDetachedFlushes[flushKey] == work {
                self?.inFlightDetachedFlushes.removeValue(forKey: flushKey)
            }
        }
    }

    func clearReportDraft(reportId: String) {
        if reportDrafts[reportId] != nil {
            reportDrafts.removeValue(forKey: reportId)
        }
        if let session {
            accountStore.removeReportDraft(reportId: reportId, origin: session.origin, userId: session.user.id)
        }
        if !windowVisible && !hasFlushableUnsavedWork {
            onDraftsClearedWhileWindowHidden?()
        }
    }

    // MARK: - Search

    func performSearch(query: String) async {
        guard let api else { return }
        let sGen = sessionGeneration
        searchGeneration += 1
        let qGen = searchGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, online else {
            let emptyQuick = SearchResults(tasks: [], outcomes: [], inbox: [])
            if quickSearchResults != emptyQuick { quickSearchResults = emptyQuick }
            if !fullSearchHits.isEmpty { fullSearchHits = [] }
            if searching { searching = false }
            return
        }
        searching = true
        defer {
            if searchGeneration == qGen && searching { searching = false }
        }
        async let fast = try? api.searchAll(query: trimmed, limit: 8)
        async let deep = try? api.search(query: trimmed, limit: 25)
        let (fastRes, deepRes) = await (fast, deep)
        guard sessionGeneration == sGen, searchGeneration == qGen else { return }
        if let fastRes, quickSearchResults != fastRes { quickSearchResults = fastRes }
        if let deepRes, fullSearchHits != deepRes.items { fullSearchHits = deepRes.items }
    }

    // MARK: - Widget, Notifications, Routing, Updates

    func syncWidgetAndBadge() {
        let openToday = (todayDashboard?.tasks ?? []).filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }
        let nextWidgetTasks = Array(openToday.prefix(8))
        if widget.todayTasks != nextWidgetTasks {
            widget.todayTasks = nextWidgetTasks
        }
        // Unify remaining count on non-habit open today tasks (`todayDashboard.taskTotal` excludes habits;
        // `/tasks/counts["smart:today"]` includes habit instances which caused "剩余 N" + "已全部完成" contradictions).
        let count = todayDashboard?.taskTotal ?? openToday.count
        if widget.todayRemainingCount != count {
            widget.todayRemainingCount = count
        }
        let pending = todayDashboard?.pulse.inboxPending ?? 0
        if widget.inboxPendingCount != pending {
            widget.inboxPendingCount = pending
        }
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = userTimeZone
        let tomorrowStart = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        // Strictly use dedicated `todayCalendarInstances`; keep in-progress (`end > now`) & upcoming events today.
        let nextEvent = todayCalendarInstances
            .compactMap { instance -> (CalendarInstance, Date)? in
                guard !instance.isAllDay, instance.status == .todo || instance.status == .doing else { return nil }
                guard let start = VitalDate.parseISO(instance.occurrenceAt) else { return nil }
                let end = VitalDate.parseISO(instance.endsAt) ?? start.addingTimeInterval(1800)
                guard start < tomorrowStart && (end > now || start >= now.addingTimeInterval(-300)) else { return nil }
                return (instance, start)
            }
            .sorted { $0.1 < $1.1 }
            .first?.0
        if widget.nextEvent != nextEvent {
            widget.nextEvent = nextEvent
        }
        onBadgeChanged?(count)
    }

    func refreshWidgetAll() async {
        async let t: Void = refreshToday()
        async let c: Void = refreshTaskCounts()
        async let s: Void = refreshTodaySchedule()
        _ = await (t, c, s)
    }

    func openInboxItemDeepLink(itemId: String) async {
        let gen = sessionGeneration
        deepLinkGeneration += 1
        let dGen = deepLinkGeneration
        activeSection = .inbox
        if !inboxItems.contains(where: { $0.id == itemId }) {
            inboxFilter = .all
            inboxTagFilter = nil
            await loadInbox(reset: true)
            guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
        }
        await selectInboxItem(itemId, notifyIfMissing: true)
        guard sessionGeneration == gen, deepLinkGeneration == dGen else { return }
        // If item lies beyond page 1 (50 items), prepend its fetched detail so sidebar selection stays visible.
        if let detail = selectedInboxDetail, detail.id == itemId, !inboxItems.contains(where: { $0.id == itemId }) {
            inboxItems.insert(detail.listSummary, at: 0)
        }
    }

    private func showWidgetStatusBriefly(_ message: String) {
        widgetStatusDismissTask?.cancel()
        widget.statusMessage = message
        widgetStatusDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.widget.statusMessage = nil
        }
    }

    func submitWidgetQuickCapture() async {
        guard !widget.saving else { return }
        let text = widget.quickInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let generation = sessionGeneration
        let version = widget.editVersion
        widget.saving = true
        widget.statusMessage = nil
        defer {
            if sessionGeneration == generation { widget.saving = false }
        }

        let message: String?
        switch widget.captureTarget {
        case .task:
            let res = await createTaskQuickWithResult(title: text, dueYmd: VitalDate.ymd(Date(), timeZone: userTimeZone))
            switch res {
            case .created: message = "已添加到今天"
            case .queuedOffline: message = "已离线暂存"
            case .failed: message = nil
            }
        case .inbox:
            let isURL = VitalProtocol.normalizedWebURL(text) != nil && !text.contains("\n") && !text.contains(" ")
            let ok = await captureInbox(
                title: isURL ? "" : String(text.prefix(80)),
                url: isURL ? text : nil,
                markdown: isURL ? nil : text
            )
            message = ok ? (online ? "已存入收集箱" : "已离线暂存") : nil
        }
        guard generation == sessionGeneration else { return }
        guard let message else {
            widget.statusMessage = "保存失败"
            return
        }
        if widget.editVersion == version {
            widget.quickInputText = ""
            widget.composeMode = false
        }
        showWidgetStatusBriefly(message)
    }

    func openFromNotificationURL(_ raw: String) {
        lastDeepLinkNavigationAt = Date()
        let route = VitalProtocol.parseAppRoute(from: raw)
        switch route {
        case .today:
            activeSection = .today
            onOpenMainWindow?(.today)
            if isAuthenticated {
                Task { await refreshToday() }
            }
        case .outcome(let id):
            activeSection = .today
            onOpenMainWindow?(.today)
            if isAuthenticated {
                Task { await openOutcomeDetail(id) }
            }
        case .todos(let listId, let taskId):
            activeSection = .todos
            onOpenMainWindow?(.todos)
            guard isAuthenticated else { return }
            if let taskId {
                selectedTaskId = taskId
                Task { await openTaskDeepLink(listId: listId, taskId: taskId) }
            } else {
                let targetList = listId ?? SmartListId.today.rawValue
                selectedListId = targetList
                Task { await loadTasks(listId: targetList, reset: true) }
            }
        case .schedule:
            activeSection = .schedule
            onOpenMainWindow?(.schedule)
            if isAuthenticated {
                Task { await refreshSchedule() }
            }
        case .inbox(let itemId):
            activeSection = .inbox
            onOpenMainWindow?(.inbox)
            guard isAuthenticated else { return }
            Task {
                if let itemId {
                    await openInboxItemDeepLink(itemId: itemId)
                } else {
                    await loadInbox(reset: true)
                }
            }
        case .habits:
            activeSection = .habits
            onOpenMainWindow?(.habits)
            if isAuthenticated {
                Task { await refreshHabits() }
            }
        case .reports(let reportId):
            activeSection = .reports
            onOpenMainWindow?(.reports)
            guard isAuthenticated else { return }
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

    private func scanLocalDueNotifications(now: Date = Date(), force: Bool = true) {
        let minuteBucket = Int(now.timeIntervalSince1970 / 60)
        let scanKey = (todayTasksRevision, tasksRevision, minuteBucket)
        if !force, let last = lastDueScanKey, last == scanKey {
            return
        }
        lastDueScanKey = scanKey

        let candidates = (todayDashboard?.tasks ?? []) + tasks
        var unique: [String: VitalTask] = [:]
        unique.reserveCapacity(candidates.count)
        for t in candidates {
            if let existing = unique[t.id] {
                if t.updatedAt > existing.updatedAt {
                    unique[t.id] = t
                }
            } else {
                unique[t.id] = t
            }
        }
        let fired = notificationEngine.scanDueTasks(
            Array(unique.values),
            now: now,
            stickyEnabled: stickyAlertsEnabled,
            systemNotificationsEnabled: systemNotificationsEnabled,
            prefs: session?.user.notifications,
            timeZone: userTimeZone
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
