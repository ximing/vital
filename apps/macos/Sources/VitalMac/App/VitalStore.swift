import AppKit
import Foundation
import Observation

/// Composition Root & Compatibility Facade for Vital macOS.
///
/// Holds `@ObservationIgnored` references to 13 independently-observable `@MainActor @Observable`
/// domain stores. Views and tests may either observe child stores directly (e.g.
/// `store.todayStore.todayTasks`) or use forwarded properties/methods on `VitalStore` with
/// identical fine-grained Swift `Observation` tracking.
@MainActor
@Observable
final class VitalStore {
    typealias RootSheet = VitalRootSheet
    typealias ScheduleMode = VitalScheduleMode
    typealias TaskDraftSyncMode = VitalTaskDraftSyncMode
    typealias ExternalTaskPatchNotice = VitalExternalTaskPatchNotice
    typealias TaskAgentProposals = VitalTaskAgentProposals
    typealias TaskPresence = VitalTaskPresence
    typealias UndoAction = VitalUndoAction
    typealias PendingInboxUpload = VitalMac.PendingInboxUpload

    // MARK: - Domain Stores

    @ObservationIgnored let sessionContext: SessionContext
    @ObservationIgnored let nav: NavigationStore
    @ObservationIgnored let prefs: PreferencesStore
    @ObservationIgnored let entityTitleIndex: EntityTitleIndex
    @ObservationIgnored let habitsStore: HabitsStore
    @ObservationIgnored let searchStore: SearchStore
    @ObservationIgnored let reportsStore: ReportsStore
    @ObservationIgnored let scheduleStore: ScheduleStore
    @ObservationIgnored let inboxStore: InboxStore
    @ObservationIgnored let inspectorStore: TaskInspectorStore
    @ObservationIgnored let todayStore: TodayStore
    @ObservationIgnored let taskStore: TaskStore
    @ObservationIgnored let syncCoordinator: SyncCoordinator

    // MARK: - Services & App-Shell Callbacks

    var widget: VitalWidgetState { sessionContext.widget }
    var offlineWrites: OfflineWriteQueue { sessionContext.offlineWrites }
    var offlineQueue: [OfflineOperation] { offlineWrites.items }
    var flushingOfflineQueue: Bool { offlineWrites.isFlushing }
    var oidcAuthenticator: OIDCAuthenticator { sessionContext.oidcAuthenticator }
    var accountStore: AccountStore { sessionContext.accountStore }
    var calendarService: CalendarSyncService { sessionContext.calendarService }
    var notificationEngine: NotificationEngine { sessionContext.notificationEngine }
    var syncSocket: SyncSocketClient { sessionContext.syncSocket }

    var onAppearanceChanged: ((AppearanceMode) -> Void)? { get { prefs.onAppearanceChanged } set { prefs.onAppearanceChanged = newValue } }
    var onWidgetVisibilityChanged: ((Bool) -> Void)? { get { prefs.onWidgetVisibilityChanged } set { prefs.onWidgetVisibilityChanged = newValue } }
    var onMenuBarVisibilityChanged: ((Bool) -> Void)? { get { prefs.onMenuBarVisibilityChanged } set { prefs.onMenuBarVisibilityChanged = newValue } }
    var onGlobalHotKeyChanged: ((Bool) -> Void)? { get { prefs.onGlobalHotKeyChanged } set { prefs.onGlobalHotKeyChanged = newValue } }
    var onOpenMainWindow: ((AppSection) -> Void)? { get { syncCoordinator.onOpenMainWindow } set { syncCoordinator.onOpenMainWindow = newValue } }
    @ObservationIgnored var onOpenSettings: (() -> Void)?
    var onShowStickyAlert: ((StickyAlertItem) -> Void)? { get { syncCoordinator.onShowStickyAlert } set { syncCoordinator.onShowStickyAlert = newValue } }
    var onClearStickyAlerts: (() -> Void)? { get { syncCoordinator.onClearStickyAlerts } set { syncCoordinator.onClearStickyAlerts = newValue } }
    var onBadgeChanged: ((Int) -> Void)? { get { syncCoordinator.onBadgeChanged } set { syncCoordinator.onBadgeChanged = newValue } }
    var onDraftsClearedWhileWindowHidden: (() -> Void)? {
        get { sessionContext.onDraftsClearedWhileWindowHidden }
        set { sessionContext.onDraftsClearedWhileWindowHidden = newValue }
    }

    // MARK: - Initialization

    init(
        transport: URLSession = VitalAPI.defaultSession,
        baseStorageDirectory: URL? = nil,
        persistPreferences: Bool = true
    ) {
        let ctx = SessionContext(
            transport: transport,
            baseStorageDirectory: baseStorageDirectory,
            persistPreferences: persistPreferences
        )
        let nav = NavigationStore(context: ctx)
        let prefs = PreferencesStore(context: ctx)
        let entityTitleIndex = EntityTitleIndex(context: ctx)
        let habitsStore = HabitsStore(context: ctx)
        let searchStore = SearchStore(context: ctx)
        let reportsStore = ReportsStore(context: ctx)
        let scheduleStore = ScheduleStore(context: ctx)
        let inboxStore = InboxStore(context: ctx)
        let inspectorStore = TaskInspectorStore(context: ctx)
        let todayStore = TodayStore(context: ctx)
        let taskStore = TaskStore(context: ctx)

        self.sessionContext = ctx
        self.nav = nav
        self.prefs = prefs
        self.entityTitleIndex = entityTitleIndex
        self.habitsStore = habitsStore
        self.searchStore = searchStore
        self.reportsStore = reportsStore
        self.scheduleStore = scheduleStore
        self.inboxStore = inboxStore
        self.inspectorStore = inspectorStore
        self.todayStore = todayStore
        self.taskStore = taskStore
        self.syncCoordinator = SyncCoordinator(
            context: ctx,
            nav: nav,
            prefs: prefs,
            entityTitleIndex: entityTitleIndex,
            habitsStore: habitsStore,
            searchStore: searchStore,
            reportsStore: reportsStore,
            scheduleStore: scheduleStore,
            inboxStore: inboxStore,
            inspectorStore: inspectorStore,
            todayStore: todayStore,
            taskStore: taskStore
        )
    }

    // MARK: - Auth & Connection (SessionContext)

    var session: StoredSession? { get { sessionContext.session } set { sessionContext.session = newValue } }
    var userTimeZone: TimeZone { sessionContext.userTimeZone }
    var serverOriginInput: String { get { sessionContext.originInput } set { sessionContext.originInput = newValue } }
    var oidcAvailable: Bool { get { sessionContext.oidcAvailable } set { sessionContext.oidcAvailable = newValue } }
    var authLoading: Bool { get { sessionContext.authLoading } set { sessionContext.authLoading = newValue } }
    var authError: String? { get { sessionContext.authError } set { sessionContext.authError = newValue } }
    var online: Bool { get { sessionContext.online } set { sessionContext.online = newValue } }
    var wsState: SyncSocketState { get { sessionContext.wsState } set { sessionContext.wsState = newValue } }
    var currentDayKey: String { get { sessionContext.currentDayKey } set { sessionContext.currentDayKey = newValue } }
    var overdueBoundaryTick: Int { get { sessionContext.overdueBoundaryTick } set { sessionContext.overdueBoundaryTick = newValue } }
    var sessionGeneration: Int { sessionContext.sessionGeneration }
    var isAuthenticated: Bool { sessionContext.isAuthenticated }
    var hasActiveWebAuthSession: Bool { sessionContext.hasActiveWebAuthSession }
    var weekStartsOnMonday: Bool { sessionContext.weekStartsOnMonday }
    var windowVisible: Bool { get { sessionContext.windowVisible } set { sessionContext.windowVisible = newValue } }
    var asleep: Bool { get { sessionContext.asleep } set { sessionContext.asleep = newValue } }

    func restoreSessionOnLaunch() async { await sessionContext.restoreSessionOnLaunch() }
    func refreshUserProfile() async { await sessionContext.refreshUserProfile() }
    func probeOidcAvailability() async { await sessionContext.probeOidcAvailability() }
    func signInWithOIDC() async { await sessionContext.signInWithOIDC() }
    func redeemManualOIDCCode(_ code: String) async { await sessionContext.redeemManualOIDCCode(code) }
    func handleIncomingOidcURL(_ url: URL) { sessionContext.handleIncomingOidcURL(url) }
    func signInWithPassword(email: String, password: String) async { await sessionContext.signInWithPassword(email: email, password: password) }
    func createQrLoginTicket() async throws -> QrLoginTicket { try await sessionContext.createQrLoginTicket() }
    func pollQrLoginTicket(_ ticket: QrLoginTicket) async throws -> String { try await sessionContext.pollQrLoginTicket(ticket) }
    func signOut() async { await sessionContext.signOut() }
    func openWebInBrowser() { sessionContext.openWebInBrowser() }
    @discardableResult func flushDraftsSync() -> Bool { sessionContext.flushDraftsSync() }

    // MARK: - Navigation & Updates (NavigationStore)

    var activeSection: AppSection { get { nav.activeSection } set { nav.activeSection = newValue } }
    var sidebarCollapsed: Bool { get { nav.sidebarCollapsed } set { nav.sidebarCollapsed = newValue } }
    var activeRootSheet: RootSheet? { get { nav.activeRootSheet } set { nav.activeRootSheet = newValue } }
    var showCommandPalette: Bool { get { nav.showCommandPalette } set { nav.showCommandPalette = newValue } }
    var showQuickCreateTask: Bool { get { nav.showQuickCreateTask } set { nav.showQuickCreateTask = newValue } }
    var showQuickCreateInbox: Bool { get { nav.showQuickCreateInbox } set { nav.showQuickCreateInbox = newValue } }
    var quickCreateInitialText: String { get { nav.quickCreateInitialText } set { nav.quickCreateInitialText = newValue } }
    var quickCreatePendingMedia: [InboxMedia] { get { nav.quickCreatePendingMedia } set { nav.quickCreatePendingMedia = newValue } }
    var toast: ToastBanner? { get { nav.toast } set { nav.toast = newValue } }
    var updateInfo: ReleaseUpdateInfo? { get { nav.updateInfo } set { nav.updateInfo = newValue } }
    var checkingUpdate: Bool { get { nav.checkingUpdate } set { nav.checkingUpdate = newValue } }
    var updateStatusMessage: String? { get { nav.updateStatusMessage } set { nav.updateStatusMessage = newValue } }

    func presentRootSheet(_ sheet: RootSheet?) { nav.presentRootSheet(sheet) }
    func checkForUpdates() async { await nav.checkForUpdates() }
    func showToast(_ message: String, isError: Bool = false, actionLabel: String? = nil, onAction: (() -> Void)? = nil) {
        nav.showToast(message, isError: isError, actionLabel: actionLabel, onAction: onAction)
    }

    // MARK: - Preferences (PreferencesStore)

    var appearance: AppearanceMode { get { prefs.appearance } set { prefs.appearance = newValue } }
    var showMenuBarIcon: Bool { get { prefs.showMenuBarIcon } set { prefs.showMenuBarIcon = newValue } }
    var showDesktopWidget: Bool { get { prefs.showDesktopWidget } set { prefs.showDesktopWidget = newValue } }
    var globalHotKeyEnabled: Bool { get { prefs.globalHotKeyEnabled } set { prefs.globalHotKeyEnabled = newValue } }
    var systemNotificationsEnabled: Bool { get { prefs.systemNotificationsEnabled } set { prefs.systemNotificationsEnabled = newValue } }
    var stickyAlertsEnabled: Bool { get { prefs.stickyAlertsEnabled } set { prefs.stickyAlertsEnabled = newValue } }
    var liveMarkdownEditorEnabled: Bool { get { prefs.liveMarkdownEditorEnabled } set { prefs.liveMarkdownEditorEnabled = newValue } }
    var launchAtLogin: Bool { get { prefs.launchAtLogin } set { prefs.launchAtLogin = newValue } }

    func setLaunchAtLogin(_ enabled: Bool) { prefs.setLaunchAtLogin(enabled) }
    @discardableResult
    func updateUserPreferences(
        displayName: String? = nil,
        weekStartsOn: Int? = nil,
        timezone: String? = nil,
        convertArchiveOnComplete: Bool? = nil,
        notifications: [String: Any]? = nil
    ) async -> Bool {
        await prefs.updateUserPreferences(
            displayName: displayName, weekStartsOn: weekStartsOn, timezone: timezone,
            convertArchiveOnComplete: convertArchiveOnComplete, notifications: notifications
        )
    }

    // MARK: - Today & Outcomes (TodayStore)

    var todayDashboard: TodayDashboard? { get { todayStore.todayDashboard } set { todayStore.todayDashboard = newValue } }
    var todayTasksRevision: Int { todayStore.todayTasksRevision }
    var todayCompletedTasks: [VitalTask] { get { todayStore.todayCompletedTasks } set { todayStore.todayCompletedTasks = newValue } }
    var todayCompletedTasksRevision: Int { todayStore.todayCompletedTasksRevision }
    var todayEnergyLogs: [EnergyLog] { get { todayStore.todayEnergyLogs } set { todayStore.todayEnergyLogs = newValue } }
    var loadingToday: Bool { get { todayStore.loadingToday } set { todayStore.loadingToday = newValue } }
    var selectedOutcomeDetail: OutcomeDetail? { get { todayStore.selectedOutcomeDetail } set { todayStore.selectedOutcomeDetail = newValue } }

    func refreshToday(silentError: Bool = false) async { await todayStore.refreshToday(silentError: silentError) }
    @discardableResult func createOutcome(name: String) async -> VitalOutcome? { await todayStore.createOutcome(name: name) }
    func logEnergy(level: Int, mood: String?, note: String?) async { await todayStore.logEnergy(level: level, mood: mood, note: note) }
    func openOutcomeDetail(_ outcomeId: String, onlyIfOpen: Bool = false) async { await todayStore.openOutcomeDetail(outcomeId, onlyIfOpen: onlyIfOpen) }
    @discardableResult func renameOutcome(id: String, name: String) async -> Bool { await todayStore.renameOutcome(id: id, name: name) }
    @discardableResult func closeOutcome(id: String) async -> Bool { await todayStore.closeOutcome(id: id) }
    @discardableResult func reopenOutcome(id: String) async -> Bool { await todayStore.reopenOutcome(id: id) }

    // MARK: - Task Inspector (TaskInspectorStore)

    var todayInspectorTaskId: String? { get { inspectorStore.todayInspectorTaskId } set { inspectorStore.todayInspectorTaskId = newValue } }
    var inspectorSection: AppSection? { get { inspectorStore.inspectorSection } set { inspectorStore.inspectorSection = newValue } }
    var todayInspectorTasks: [String: VitalTask] { get { inspectorStore.todayInspectorTasks } set { inspectorStore.todayInspectorTasks = newValue } }
    var loadingTodayInspectorTask: Bool { get { inspectorStore.loadingTodayInspectorTask } set { inspectorStore.loadingTodayInspectorTask = newValue } }
    var visibleTodayTaskIds: [String] { get { inspectorStore.visibleTodayTaskIds } set { inspectorStore.visibleTodayTaskIds = newValue } }
    var inspectedTodayTask: VitalTask? { inspectorStore.inspectedTodayTask }

    func isInspectorOpen(in section: AppSection) -> Bool { inspectorStore.isInspectorOpen(in: section) }
    func inspectedTask(in section: AppSection) -> VitalTask? { inspectorStore.inspectedTask(in: section) }
    func openTaskInspector(task: VitalTask, in section: AppSection) { inspectorStore.openTaskInspector(task: task, in: section) }
    func openTaskInspector(taskId: String, in section: AppSection) async { await inspectorStore.openTaskInspector(taskId: taskId, in: section) }
    func closeTaskInspector() { inspectorStore.closeTaskInspector() }
    func openTodayInspector(task: VitalTask) { inspectorStore.openTodayInspector(task: task) }
    func openTodayInspector(taskId: String) async { await inspectorStore.openTodayInspector(taskId: taskId) }
    func selectAdjacentTodayTask(delta: Int) { inspectorStore.selectAdjacentTodayTask(delta: delta) }

    // MARK: - Todos, Lists & Tags (TaskStore)

    var lists: [VitalList] { get { taskStore.lists } set { taskStore.lists = newValue } }
    var tags: [VitalTag] { get { taskStore.tags } set { taskStore.tags = newValue } }
    var outcomes: [VitalOutcome] {
        get { taskStore.outcomes }
        set {
            taskStore.outcomes = newValue
            if todayStore.todayOutcomes != newValue { todayStore.todayOutcomes = newValue }
        }
    }
    var taskCounts: [String: Int] { get { taskStore.taskCounts } set { taskStore.taskCounts = newValue } }
    var selectedListId: String { get { taskStore.selectedListId } set { taskStore.selectedListId = newValue } }
    var selectedTagId: String? { get { taskStore.selectedTagId } set { taskStore.selectedTagId = newValue } }
    var tasks: [VitalTask] { get { taskStore.tasks } set { taskStore.tasks = newValue } }
    var tasksRevision: Int { taskStore.tasksRevision }
    var tasksNextCursor: String? { get { taskStore.tasksNextCursor } set { taskStore.tasksNextCursor = newValue } }
    var loadingTasks: Bool { get { taskStore.loadingTasks } set { taskStore.loadingTasks = newValue } }
    var selectedTaskId: String? { get { taskStore.selectedTaskId } set { taskStore.selectedTaskId = newValue } }
    var taskDrafts: [String: TaskDraft] { get { taskStore.taskDrafts } set { taskStore.taskDrafts = newValue } }
    var taskConflictByTaskId: [String: String] { get { taskStore.taskConflictByTaskId } set { taskStore.taskConflictByTaskId = newValue } }
    var externalTaskPatches: [String: ExternalTaskPatchNotice] { get { taskStore.externalTaskPatches } set { taskStore.externalTaskPatches = newValue } }
    var hasTaskConflicts: Bool { taskStore.hasTaskConflicts }
    var taskConflictMessage: String? { get { taskStore.taskConflictMessage } set { taskStore.taskConflictMessage = newValue } }
    var visibleOrderedTaskIds: [String] {
        get { taskStore.visibleOrderedTaskIds }
        set {
            taskStore.visibleOrderedTaskIds = newValue
            inspectorStore.visibleTodoTaskIds = newValue
        }
    }
    var activeEditedTaskId: String? { syncCoordinator.activeEditedTaskId }

    func isActivelyEditedTask(_ id: String) -> Bool { syncCoordinator.isActivelyEditedTask(id) }
    func taskConflict(for taskId: String) -> String? { taskStore.taskConflict(for: taskId) }
    func setTaskConflict(_ message: String?, for taskId: String) { taskStore.setTaskConflict(message, for: taskId) }
    func cachedTask(id: String) -> VitalTask? { taskStore.cachedTask(id: id) }
    func refreshListsTagsOutcomes(includeOutcomes: Bool = true) async { await taskStore.refreshListsTagsOutcomes(includeOutcomes: includeOutcomes) }
    func handleTaskDrop(taskId: String, ontoListId targetListId: String) async { await taskStore.handleTaskDrop(taskId: taskId, ontoListId: targetListId) }
    func fetchTaskAgentProposals(task: VitalTask) async -> TaskAgentProposals { await taskStore.fetchTaskAgentProposals(task: task) }
    func triggerTaskDraft(taskId: String) async -> TaskDraftTrigger? { await taskStore.triggerTaskDraft(taskId: taskId) }
    func settleAgentAction(_ action: AgentAction, task: VitalTask, feedback: String) async -> VitalTask? {
        await taskStore.settleAgentAction(action, task: task, feedback: feedback)
    }
    func loadSubtasksForParent(_ parent: VitalTask, force: Bool = false, intoTodayInspector: Bool = false) async {
        await taskStore.loadSubtasksForParent(parent, force: force, intoTodayInspector: intoTodayInspector)
    }
    func refreshTaskCounts() async { await taskStore.refreshTaskCounts() }
    func defaultInboxListUUID() -> String? { taskStore.defaultInboxListUUID() }
    func openTaskDeepLink(listId: String?, taskId: String) async { await taskStore.openTaskDeepLink(listId: listId, taskId: taskId) }
    func loadTasks(listId: String, reset: Bool, preserveTaskId: String? = nil, silentError: Bool = false) async {
        await taskStore.loadTasks(listId: listId, reset: reset, preserveTaskId: preserveTaskId, silentError: silentError)
    }
    func selectTask(_ id: String?) { taskStore.selectTask(id) }
    func selectAdjacentTask(delta: Int) { taskStore.selectAdjacentTask(delta: delta) }
    func createList(name: String, parentId: String? = nil) async { await taskStore.createList(name: name, parentId: parentId) }
    func renameList(id: String, name: String) async { await taskStore.renameList(id: id, name: name) }
    func deleteList(id: String) async { await taskStore.deleteList(id: id) }
    func createTag(name: String) async -> VitalTag? { await taskStore.createTag(name: name) }

    @discardableResult
    func createTaskQuick(
        title: String, useAI: Bool = false, listId: String? = nil, dueYmd: String? = nil,
        dueAt: Date? = nil, startAt: Date? = nil, isAllDay: Bool = true,
        priority: Int = TaskSchedule.defaultTaskPriority, notes: String = "", parentId: String? = nil,
        reminderMode: String? = nil, reminderOffsetMinutes: Int? = nil, reminderAt: Date? = nil,
        recurrenceKind: String? = nil
    ) async -> VitalTask? {
        await taskStore.createTaskQuick(
            title: title, useAI: useAI, listId: listId, dueYmd: dueYmd, dueAt: dueAt, startAt: startAt,
            isAllDay: isAllDay, priority: priority, notes: notes, parentId: parentId,
            reminderMode: reminderMode, reminderOffsetMinutes: reminderOffsetMinutes,
            reminderAt: reminderAt, recurrenceKind: recurrenceKind
        )
    }

    func createTaskQuickWithResult(
        title: String, useAI: Bool = false, listId: String? = nil, dueYmd: String? = nil,
        dueAt: Date? = nil, startAt: Date? = nil, isAllDay: Bool = true,
        priority: Int = TaskSchedule.defaultTaskPriority, notes: String = "", parentId: String? = nil,
        reminderMode: String? = nil, reminderOffsetMinutes: Int? = nil, reminderAt: Date? = nil,
        recurrenceKind: String? = nil
    ) async -> QuickTaskCreateResult {
        await taskStore.createTaskQuickWithResult(
            title: title, useAI: useAI, listId: listId, dueYmd: dueYmd, dueAt: dueAt, startAt: startAt,
            isAllDay: isAllDay, priority: priority, notes: notes, parentId: parentId,
            reminderMode: reminderMode, reminderOffsetMinutes: reminderOffsetMinutes,
            reminderAt: reminderAt, recurrenceKind: recurrenceKind
        )
    }

    func toggleTaskCompletion(_ task: VitalTask) async { await taskStore.toggleTaskCompletion(task) }
    func undoLastAction() async -> Bool { await taskStore.undoLastAction() }
    func shiftCalendarTask(id: String, fields: [String: Any], expectedUpdatedAt: String? = nil) async -> Bool {
        await taskStore.shiftCalendarTask(id: id, fields: fields, expectedUpdatedAt: expectedUpdatedAt)
    }
    func updateTask(
        _ task: VitalTask, fields: [String: Any], enforceVersion: Bool = true,
        expectedUpdatedAt: String? = nil, silentToast: Bool = false, showErrorToast: Bool? = nil,
        draftMode: TaskDraftSyncMode = .clear, keepSelectedInPlace: Bool = false
    ) async -> VitalTask? {
        await taskStore.updateTask(
            task, fields: fields, enforceVersion: enforceVersion, expectedUpdatedAt: expectedUpdatedAt,
            silentToast: silentToast, showErrorToast: showErrorToast, draftMode: draftMode,
            keepSelectedInPlace: keepSelectedInPlace
        )
    }
    func updateTask(
        _ task: VitalTask, patch: TaskPatch, enforceVersion: Bool = true,
        expectedUpdatedAt: String? = nil, silentToast: Bool = false, showErrorToast: Bool? = nil,
        draftMode: TaskDraftSyncMode = .clear, keepSelectedInPlace: Bool = false
    ) async -> VitalTask? {
        await taskStore.updateTask(
            task, patch: patch, enforceVersion: enforceVersion, expectedUpdatedAt: expectedUpdatedAt,
            silentToast: silentToast, showErrorToast: showErrorToast, draftMode: draftMode,
            keepSelectedInPlace: keepSelectedInPlace
        )
    }
    func flushDetachedTaskEdit(taskId: String, baseline: VitalTask, fields: [String: Any], expectedUpdatedAt: String, snapshotSavedAt: Date) {
        taskStore.flushDetachedTaskEdit(taskId: taskId, baseline: baseline, fields: fields, expectedUpdatedAt: expectedUpdatedAt, snapshotSavedAt: snapshotSavedAt)
    }
    func consumeExternalTaskPatch(taskId: String, nonce: UUID? = nil) { taskStore.consumeExternalTaskPatch(taskId: taskId, nonce: nonce) }
    static func externalChangedFields(before: VitalTask?, after: VitalTask, explicit: Set<String> = []) -> Set<String> {
        TaskStore.externalChangedFields(before: before, after: after, explicit: explicit)
    }
    func checkTaskPresence(id: String) async -> TaskPresence { await taskStore.checkTaskPresence(id: id) }
    func completeTaskFromAlert(taskId: String) async { await taskStore.completeTaskFromAlert(taskId: taskId) }
    func fetchTaskReadOnly(id: String) async -> VitalTask? { await taskStore.fetchTaskReadOnly(id: id) }
    func reloadSingleTask(id: String) async -> VitalTask? { await taskStore.reloadSingleTask(id: id) }
    func deleteTask(_ task: VitalTask) async { await taskStore.deleteTask(task) }
    @discardableResult func restoreDeletedTask(id: String) async -> Bool { await taskStore.restoreDeletedTask(id: id) }
    func latestTaskDraft(taskId: String) -> TaskDraft? { taskStore.latestTaskDraft(taskId: taskId) }
    func saveTaskDraft(_ draft: TaskDraft, immediate: Bool = false) { taskStore.saveTaskDraft(draft, immediate: immediate) }
    func clearTaskDraft(taskId: String) { taskStore.clearTaskDraft(taskId: taskId) }

    // MARK: - Schedule & Calendar (ScheduleStore)

    var scheduleMode: ScheduleMode { get { scheduleStore.scheduleMode } set { scheduleStore.scheduleMode = newValue } }
    var scheduleAnchorDate: Date { get { scheduleStore.scheduleAnchorDate } set { scheduleStore.scheduleAnchorDate = newValue } }
    var calendarInstances: [CalendarInstance] { get { scheduleStore.calendarInstances } set { scheduleStore.calendarInstances = newValue } }
    var calendarInstancesRevision: Int { scheduleStore.calendarInstancesRevision }
    var todayCalendarInstances: [CalendarInstance] { get { scheduleStore.todayCalendarInstances } set { scheduleStore.todayCalendarInstances = newValue } }
    var todayCalendarInstancesRevision: Int { scheduleStore.todayCalendarInstancesRevision }
    var loadingCalendar: Bool { get { scheduleStore.loadingCalendar } set { scheduleStore.loadingCalendar = newValue } }
    var calendarSyncEnabled: Bool { scheduleStore.calendarSyncEnabled }
    var calendarAuthState: CalendarSyncService.AuthState { get { scheduleStore.calendarAuthState } set { scheduleStore.calendarAuthState = newValue } }
    var calendarSyncStatus: String { get { scheduleStore.calendarSyncStatus } set { scheduleStore.calendarSyncStatus = newValue } }
    var calendarLastSyncAt: Date? { get { scheduleStore.calendarLastSyncAt } set { scheduleStore.calendarLastSyncAt = newValue } }
    var availableCalendars: [CalendarSourceInfo] { get { scheduleStore.availableCalendars } set { scheduleStore.availableCalendars = newValue } }
    var selectedCalendarIds: Set<String>? { get { scheduleStore.selectedCalendarIds } set { scheduleStore.selectedCalendarIds = newValue } }
    var calendarSelectionUnavailable: Bool { scheduleStore.calendarSelectionUnavailable }

    func refreshCalendarAuthState() { scheduleStore.refreshCalendarAuthState() }
    func refreshTodaySchedule() async { await scheduleStore.refreshTodaySchedule() }
    func refreshSchedule(silentError: Bool = false) async { await scheduleStore.refreshSchedule(silentError: silentError) }
    func setCalendarSyncEnabled(_ enabled: Bool) { scheduleStore.setCalendarSyncEnabled(enabled) }
    func requestCalendarSync() { scheduleStore.requestCalendarSync() }
    func refreshAvailableCalendars() async { await scheduleStore.refreshAvailableCalendars() }
    func toggleCalendarSelection(_ calendarId: String) { scheduleStore.toggleCalendarSelection(calendarId) }
    func setCalendarSelection(_ ids: Set<String>) { scheduleStore.setCalendarSelection(ids) }
    func syncMacCalendarNow(requestPermissionIfNeeded: Bool, forceUpload: Bool = false) async {
        await scheduleStore.syncMacCalendarNow(requestPermissionIfNeeded: requestPermissionIfNeeded, forceUpload: forceUpload)
    }

    // MARK: - Inbox (InboxStore)

    var inboxFilter: InboxFilterStatus { get { inboxStore.inboxFilter } set { inboxStore.inboxFilter = newValue } }
    var inboxTagFilter: String? { get { inboxStore.inboxTagFilter } set { inboxStore.inboxTagFilter = newValue } }
    var inboxItems: [InboxItem] { get { inboxStore.inboxItems } set { inboxStore.inboxItems = newValue } }
    var inboxNextCursor: String? { get { inboxStore.inboxNextCursor } set { inboxStore.inboxNextCursor = newValue } }
    var loadingInbox: Bool { get { inboxStore.loadingInbox } set { inboxStore.loadingInbox = newValue } }
    var selectedInboxId: String? { get { inboxStore.selectedInboxId } set { inboxStore.selectedInboxId = newValue } }
    var selectedInboxDetail: InboxItem? { get { inboxStore.selectedInboxDetail } set { inboxStore.selectedInboxDetail = newValue } }
    var selectedInboxMarkdown: String { get { inboxStore.selectedInboxMarkdown } set { inboxStore.selectedInboxMarkdown = newValue } }
    var loadedInboxBodyId: String? { get { inboxStore.loadedInboxBodyId } set { inboxStore.loadedInboxBodyId = newValue } }
    var activeEditedInboxId: String? { get { inboxStore.activeEditedInboxId } set { inboxStore.activeEditedInboxId = newValue } }
    var inboxRemoteUpdatedIds: Set<String> { get { inboxStore.inboxRemoteUpdatedIds } set { inboxStore.inboxRemoteUpdatedIds = newValue } }
    var loadingInboxBody: Bool { get { inboxStore.loadingInboxBody } set { inboxStore.loadingInboxBody = newValue } }
    var uploadingInboxAsset: Bool { get { inboxStore.uploadingInboxAsset } set { inboxStore.uploadingInboxAsset = newValue } }
    var inboxDraftIds: Set<String> { inboxStore.inboxDraftIds }

    static var supportedInboxAssetMimes: Set<String> { InboxMedia.supportedInboxAssetMimes }
    static func normalizedWebURL(_ raw: String?) -> String? { VitalProtocol.normalizedWebURL(raw) }
    static func validatedLocalFile(at url: URL, maxBytes: Int = InboxMedia.maxFileBytes) -> InboxMedia? {
        InboxMedia.validatedLocalFile(url, allowedMimes: InboxMedia.supportedInboxFileMimes, maxBytes: maxBytes)
    }

    func loadInbox(reset: Bool, silentError: Bool = false) async { await inboxStore.loadInbox(reset: reset, silentError: silentError) }
    func selectInboxItem(_ id: String, notifyIfMissing: Bool = false) async { await inboxStore.selectInboxItem(id, notifyIfMissing: notifyIfMissing) }
    func openInboxItemDeepLink(itemId: String) async { await inboxStore.openInboxItemDeepLink(itemId: itemId) }
    func resolveUploadURL(attachmentId: String) async -> URL? { await inboxStore.resolveUploadURL(attachmentId: attachmentId) }
    func uploadEditorAttachment(data: Data, mime: String, filename: String, ownerType: String, ownerId: String) async -> (url: String, name: String, isImage: Bool)? {
        await inboxStore.uploadEditorAttachment(data: data, mime: mime, filename: filename, ownerType: ownerType, ownerId: ownerId)
    }
    @discardableResult
    func captureInbox(title: String, url: String?, markdown: String?, attachments: [InboxMedia] = []) async -> Bool {
        await inboxStore.captureInbox(title: title, url: url, markdown: markdown, attachments: attachments)
    }
    func receiveInboxMedia(_ media: [InboxMedia], itemId: String?, generation: Int) async {
        await inboxStore.receiveInboxMedia(media, itemId: itemId, generation: generation)
    }
    func deleteInboxAsset(item: InboxItem, attachmentId: String) async { await inboxStore.deleteInboxAsset(item: item, attachmentId: attachmentId) }
    func loadInboxDraft(itemId: String) -> InboxDraft? { inboxStore.loadInboxDraft(itemId: itemId) }
    func saveLocalInboxDraft(_ draft: InboxDraft) { inboxStore.saveLocalInboxDraft(draft) }
    func clearLocalInboxDraft(itemId: String) { inboxStore.clearLocalInboxDraft(itemId: itemId) }
    @discardableResult
    func updateInboxItem(_ item: InboxItem, fields: [String: Any], submittedDraft: InboxDraft? = nil) async -> Bool {
        await inboxStore.updateInboxItem(item, fields: fields, submittedDraft: submittedDraft)
    }
    func updateInboxStatus(_ item: InboxItem, status: String) async { await inboxStore.updateInboxStatus(item, status: status) }
    @discardableResult
    func convertInboxToTask(_ item: InboxItem, listId: String? = nil, title: String? = nil) async -> Bool {
        await inboxStore.convertInboxToTask(item, listId: listId, title: title)
    }
    func deleteInboxItem(_ item: InboxItem) async { await inboxStore.deleteInboxItem(item) }
    func handleSystemServiceCapture(text: String?, fileURLs: [URL], imageData: (Data, String, String)? = nil) {
        inboxStore.handleSystemServiceCapture(text: text, fileURLs: fileURLs, imageData: imageData)
    }

    // MARK: - Habits (HabitsStore)

    var habits: [VitalHabit] { get { habitsStore.habits } set { habitsStore.habits = newValue } }
    var habitCheckins: [String: [String: Int]] { get { habitsStore.habitCheckins } set { habitsStore.habitCheckins = newValue } }
    var loadingHabits: Bool { get { habitsStore.loadingHabits } set { habitsStore.loadingHabits = newValue } }

    static func normalizedHHMM(_ raw: String?) -> String? { VitalProtocol.normalizedHHMM(raw) }
    func refreshHabits(silentError: Bool = false) async { await habitsStore.refreshHabits(silentError: silentError) }
    func tickHabit(_ habit: VitalHabit) async { await habitsStore.tickHabit(habit) }
    func undoHabitTick(_ habit: VitalHabit) async { await habitsStore.undoHabitTick(habit) }
    @discardableResult
    func createHabit(name: String, kind: String, targetCount: Int?, windowStart: String? = nil, windowEnd: String? = nil, outcomeId: String? = nil) async -> Bool {
        await habitsStore.createHabit(name: name, kind: kind, targetCount: targetCount, windowStart: windowStart, windowEnd: windowEnd, outcomeId: outcomeId)
    }
    @discardableResult
    func updateHabit(_ habit: VitalHabit, name: String, targetCount: Int?, windowStart: String?, windowEnd: String?, active: Bool, outcomeId: String?) async -> Bool {
        await habitsStore.updateHabit(habit, name: name, targetCount: targetCount, windowStart: windowStart, windowEnd: windowEnd, active: active, outcomeId: outcomeId)
    }
    func deleteHabit(_ habit: VitalHabit) async { await habitsStore.deleteHabit(habit) }

    // MARK: - Reports (ReportsStore)

    var reportPeriodType: ReportPeriodType { get { reportsStore.reportPeriodType } set { reportsStore.reportPeriodType = newValue } }
    var reportAnchorDate: Date { get { reportsStore.reportAnchorDate } set { reportsStore.reportAnchorDate = newValue } }
    var reportList: [ReportListItem] { get { reportsStore.reportList } set { reportsStore.reportList = newValue } }
    var reportsNextCursor: String? { get { reportsStore.reportsNextCursor } set { reportsStore.reportsNextCursor = newValue } }
    var loadingMoreReports: Bool { get { reportsStore.loadingMoreReports } set { reportsStore.loadingMoreReports = newValue } }
    var selectedReport: VitalReport? { get { reportsStore.selectedReport } set { reportsStore.selectedReport = newValue } }
    var selectedReportReview: ReportReview? { get { reportsStore.selectedReportReview } set { reportsStore.selectedReportReview = newValue } }
    var reportReviewError: String? { get { reportsStore.reportReviewError } set { reportsStore.reportReviewError = newValue } }
    var reportOverview: ReportOverview? { get { reportsStore.reportOverview } set { reportsStore.reportOverview = newValue } }
    var reportDrafts: [String: ReportDraft] { get { reportsStore.reportDrafts } set { reportsStore.reportDrafts = newValue } }
    var reportConflictByReportId: [String: String] { get { reportsStore.reportConflictByReportId } set { reportsStore.reportConflictByReportId = newValue } }
    var reportLastFlushedSavedAt: [String: Date] { get { reportsStore.reportLastFlushedSavedAt } set { reportsStore.reportLastFlushedSavedAt = newValue } }
    var loadingReports: Bool { get { reportsStore.loadingReports } set { reportsStore.loadingReports = newValue } }
    var reportConflictMessage: String? { get { reportsStore.reportConflictMessage } set { reportsStore.reportConflictMessage = newValue } }
    var isViewingCurrentReportPeriod: Bool { reportsStore.isViewingCurrentReportPeriod }
    var canShiftReportForward: Bool { reportsStore.canShiftReportForward }

    func reportConflict(for reportId: String) -> String? { reportsStore.reportConflict(for: reportId) }
    func setReportConflict(_ message: String?, for reportId: String) { reportsStore.setReportConflict(message, for: reportId) }
    func refreshReports() async { await reportsStore.refreshReports() }
    func loadMoreReports() async { await reportsStore.loadMoreReports() }
    func shiftReportPeriod(_ delta: Int) { reportsStore.shiftReportPeriod(delta) }
    @discardableResult func openReport(id: String) async -> VitalReport? { await reportsStore.openReport(id: id) }
    func loadReportReview(reportId: String) async { await reportsStore.loadReportReview(reportId: reportId) }
    func saveReport(_ report: VitalReport, title: String, bodyMd: String, baseRevision: Int? = nil, silentToast: Bool = false, showErrorToast: Bool? = nil, clearDraft: Bool = true) async -> VitalReport? {
        await reportsStore.saveReport(report, title: title, bodyMd: bodyMd, baseRevision: baseRevision, silentToast: silentToast, showErrorToast: showErrorToast, clearDraft: clearDraft)
    }
    @discardableResult
    func fillCurrentReport(_ report: VitalReport, dirtyTitle: String? = nil, dirtyBody: String? = nil, baseRevision: Int? = nil) async -> (report: VitalReport?, didFill: Bool) {
        await reportsStore.fillCurrentReport(report, dirtyTitle: dirtyTitle, dirtyBody: dirtyBody, baseRevision: baseRevision)
    }
    @discardableResult
    func generateCurrentReportAI(_ report: VitalReport, dirtyTitle: String? = nil, dirtyBody: String? = nil, baseRevision: Int? = nil) async -> VitalReport? {
        await reportsStore.generateCurrentReportAI(report, dirtyTitle: dirtyTitle, dirtyBody: dirtyBody, baseRevision: baseRevision)
    }
    func latestReportDraft(reportId: String) -> ReportDraft? { reportsStore.latestReportDraft(reportId: reportId) }
    func saveReportDraft(reportId: String, title: String, bodyMd: String, baseRevision: Int, immediate: Bool = false, savedAt: Date = Date()) {
        reportsStore.saveReportDraft(reportId: reportId, title: title, bodyMd: bodyMd, baseRevision: baseRevision, immediate: immediate, savedAt: savedAt)
    }
    func flushDetachedReportEdit(reportId: String, periodType: String, periodKey: String, content: String, baseUpdatedAt: String? = nil, title: String? = nil, baseRevision: Int? = nil, draftSavedAt: Date? = nil) {
        reportsStore.flushDetachedReportEdit(
            reportId: reportId, periodType: periodType, periodKey: periodKey, content: content,
            baseUpdatedAt: baseUpdatedAt, title: title, baseRevision: baseRevision, draftSavedAt: draftSavedAt
        )
    }
    func clearReportDraft(reportId: String) { reportsStore.clearReportDraft(reportId: reportId) }

    // MARK: - Entity Title Index & Search

    var resolvedEntityTitles: [String: String] { get { entityTitleIndex.resolvedEntityTitles } set { entityTitleIndex.resolvedEntityTitles = newValue } }
    func cachedEntityTitle(kind: String, id: String) -> String? {
        entityTitleIndex.cachedEntityTitle(
            kind: kind, id: id,
            lookupTask: { self.taskStore.cachedTask(id: $0) },
            lookupInbox: { self.inboxStore.cachedInboxItem(id: $0) },
            fallbackEmbeds: { self.reportsStore.selectedReport?.embeds }
        )
    }
    func resolvedEntityChip(kind: String, id: String) -> (title: String, isDone: Bool)? {
        entityTitleIndex.resolvedEntityChip(
            kind: kind, id: id,
            lookupTask: { self.taskStore.cachedTask(id: $0) },
            lookupInbox: { self.inboxStore.cachedInboxItem(id: $0) }
        )
    }
    func hydrateEntityTitles(for entities: [(kind: String, id: String)]) {
        entityTitleIndex.hydrateEntityTitles(
            for: entities,
            isAlreadyCached: { kind, id in self.cachedEntityTitle(kind: kind, id: id) != nil }
        )
    }

    var quickSearchResults: SearchResults { get { searchStore.quickSearchResults } set { searchStore.quickSearchResults = newValue } }
    var fullSearchHits: [SearchHit] { get { searchStore.fullSearchHits } set { searchStore.fullSearchHits = newValue } }
    var searching: Bool { get { searchStore.searching } set { searchStore.searching = newValue } }
    func performSearch(query: String) async { await searchStore.performSearch(query: query) }

    // MARK: - Sync, Offline Queue, Lifecycle, Widget & Routing (SyncCoordinator)

    var hasUnsavedWork: Bool { syncCoordinator.hasUnsavedWork }
    var hasFlushableUnsavedWork: Bool { syncCoordinator.hasFlushableUnsavedWork }

    func activateSession(_ newSession: StoredSession, persistToKeychain: Bool = true, writeInitialKeychain: Bool = true) {
        syncCoordinator.activateSession(newSession, persistToKeychain: persistToKeychain, writeInitialKeychain: writeInitialKeychain)
    }
    func bootstrapAll() async { await syncCoordinator.bootstrapAll() }
    func refreshActiveSection() async { await syncCoordinator.refreshActiveSection() }
    func tick(now: Date = Date()) { syncCoordinator.tick(now: now) }
    @discardableResult func checkDayRolloverIfNeeded(now: Date = Date()) -> Bool { syncCoordinator.checkDayRolloverIfNeeded(now: now) }
    func handleWillSleep() { syncCoordinator.handleWillSleep() }
    func handleWakeOrReconnect() { syncCoordinator.handleWakeOrReconnect() }
    func refreshIfStaleOnWindowReopen() { syncCoordinator.refreshIfStaleOnWindowReopen() }
    func trimMemoryForClosedMainWindow() { syncCoordinator.trimMemoryForClosedMainWindow() }
    func pullIncrementalSync(isSelfEcho: Bool = false) async { await syncCoordinator.pullIncrementalSync(isSelfEcho: isSelfEcho) }
    @discardableResult func discardOfflineOperation(id: String) -> Bool { syncCoordinator.discardOfflineOperation(id: id) }
    @discardableResult func retryOfflineOperation(_ edited: OfflineOperation) -> Bool { syncCoordinator.retryOfflineOperation(edited) }
    func flushOfflineQueue(force: Bool = false) async { await syncCoordinator.flushOfflineQueue(force: force) }
    func syncWidgetAndBadge() { syncCoordinator.syncWidgetAndBadge() }
    func refreshWidgetAll() async { await syncCoordinator.refreshWidgetAll() }
    func submitWidgetQuickCapture() async { await syncCoordinator.submitWidgetQuickCapture() }
    func openFromNotificationURL(_ raw: String) { syncCoordinator.openFromNotificationURL(raw) }
}
