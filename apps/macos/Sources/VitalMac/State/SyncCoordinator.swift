import Foundation
import Observation

/// Cross-domain orchestration coordinator for bootstrap, WebSocket/incremental sync,
/// offline queue replay, day rollover, overdue boundaries, widget/badge, notifications,
/// deep-link routing, sign-out cleanup, and closed-window memory trimming.
@MainActor
@Observable
final class SyncCoordinator {
    @ObservationIgnored private let context: SessionContext
    @ObservationIgnored private let nav: NavigationStore
    @ObservationIgnored private let prefs: PreferencesStore
    @ObservationIgnored private let entityTitleIndex: EntityTitleIndex
    @ObservationIgnored private let habitsStore: HabitsStore
    @ObservationIgnored private let searchStore: SearchStore
    @ObservationIgnored private let reportsStore: ReportsStore
    @ObservationIgnored private let scheduleStore: ScheduleStore
    @ObservationIgnored private let inboxStore: InboxStore
    @ObservationIgnored private let inspectorStore: TaskInspectorStore
    @ObservationIgnored private let todayStore: TodayStore
    @ObservationIgnored private let taskStore: TaskStore

    // MARK: - App-Shell Callbacks

    @ObservationIgnored var onOpenMainWindow: ((AppSection) -> Void)?
    @ObservationIgnored var onShowStickyAlert: ((StickyAlertItem) -> Void)?
    @ObservationIgnored var onClearStickyAlerts: (() -> Void)?
    @ObservationIgnored var onBadgeChanged: ((Int) -> Void)?

    // MARK: - Runtime Sync & Scheduling Trackers

    @ObservationIgnored private var nextTrackedOverdueBoundary: Date? = nil
    @ObservationIgnored private var trackedBoundaryRevisions: (Int, Int, String) = (-1, -1, "")
    @ObservationIgnored private var lastDueScanKey: (Int, Int, Int)? = nil
    @ObservationIgnored private var lastDeepLinkNavigationAt: Date? = nil
    @ObservationIgnored private var lastFullRefreshAt: Date? = nil
    @ObservationIgnored private var hasConnectedWebSocketOnce: Bool = false
    @ObservationIgnored private let incrementalSync = IncrementalSync()
    @ObservationIgnored private var pendingDayRollover: Bool = false
    @ObservationIgnored private var widgetStatusDismissTask: Task<Void, Never>? = nil

    enum WebSocketEvent {
        case stateChanged(SyncSocketState)
        case invalidate
        case notify(StickyAlertItem)
    }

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

    init(
        context: SessionContext,
        nav: NavigationStore,
        prefs: PreferencesStore,
        entityTitleIndex: EntityTitleIndex,
        habitsStore: HabitsStore,
        searchStore: SearchStore,
        reportsStore: ReportsStore,
        scheduleStore: ScheduleStore,
        inboxStore: InboxStore,
        inspectorStore: TaskInspectorStore,
        todayStore: TodayStore,
        taskStore: TaskStore
    ) {
        self.context = context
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

        bindSocketAndNotificationCallbacks()
        wireCrossStoreHooks()
    }

    private func wireCrossStoreHooks() {
        let nav = self.nav
        let entityTitleIndex = self.entityTitleIndex
        let habitsStore = self.habitsStore
        let scheduleStore = self.scheduleStore
        let inboxStore = self.inboxStore
        let inspectorStore = self.inspectorStore
        let todayStore = self.todayStore
        let taskStore = self.taskStore

        // SessionContext hooks
        context.onShowToast = { [weak nav] message, isError, actionLabel, onAction in
            nav?.showToast(message, isError: isError, actionLabel: actionLabel, onAction: onAction)
        }
        context.onTimeZoneChanged = { [weak self] in
            self?.recomputeTrackedOverdueBoundary(now: Date())
            self?.resetDueScanKey()
        }
        context.onNotificationPrefsChanged = { [weak self] in
            self?.resetDueScanKey()
        }
        context.hasFlushableUnsavedWork = { [weak self] in
            self?.hasFlushableUnsavedWork ?? false
        }
        context.onActivateSession = { [weak self] stored, persist, writeInitial in
            self?.activateSession(stored, persistToKeychain: persist, writeInitialKeychain: writeInitial)
        }
        context.onClearAllDomainStores = { [weak self] in
            self?.clearAllInMemoryUserData()
        }

        // PreferencesStore hooks
        prefs.onNotificationPreferenceChanged = { [weak self] in
            self?.resetDueScanKey()
        }
        prefs.onRefreshScheduleIfActive = { [weak nav, weak scheduleStore] in
            guard nav?.activeSection == .schedule else { return }
            await scheduleStore?.refreshSchedule()
        }

        // HabitsStore hooks
        habitsStore.isScheduleSectionActive = { [weak nav] in nav?.activeSection == .schedule }
        habitsStore.hasLoadedCalendarInstances = { [weak scheduleStore] in !(scheduleStore?.calendarInstances.isEmpty ?? true) }
        habitsStore.onRefreshTaskCounts = { [weak taskStore] in await taskStore?.refreshTaskCounts() }
        habitsStore.onRefreshSchedule = { [weak scheduleStore] silent in await scheduleStore?.refreshSchedule(silentError: silent) }
        habitsStore.onRefreshTodaySchedule = { [weak scheduleStore] in await scheduleStore?.refreshTodaySchedule() }
        habitsStore.onDiscardOfflineOperation = { [weak self] id in self?.discardOfflineOperation(id: id) ?? false }

        // ScheduleStore hooks
        scheduleStore.onSyncWidgetAndBadge = { [weak self] in self?.syncWidgetAndBadge() }
        scheduleStore.onRefreshToday = { [weak todayStore] in await todayStore?.refreshToday() }

        // TaskInspectorStore hooks
        inspectorStore.lookupCachedTask = { [weak taskStore] id in taskStore?.cachedTask(id: id) }
        inspectorStore.hasTaskDraft = { [weak taskStore] id in taskStore?.taskDrafts[id] != nil }
        inspectorStore.onRemoveResolvedEntityTitle = { [weak entityTitleIndex] kind, id, markMissing in
            entityTitleIndex?.removeTitle(kind: kind, id: id, markMissing: markMissing)
        }

        // TodayStore hooks
        todayStore.onTodayTasksChanged = { [weak self] in self?.recomputeTrackedOverdueBoundary(now: Date()) }
        todayStore.onSyncWidgetAndBadge = { [weak self] in self?.syncWidgetAndBadge() }
        todayStore.onSyncInspectorIncoming = { [weak inspectorStore] incoming in inspectorStore?.syncIncomingTasks(incoming) }
        todayStore.onSyncOutcomes = { [weak taskStore] next in
            guard let taskStore, taskStore.outcomes != next else { return }
            taskStore.outcomes = next
        }
        todayStore.onOutcomeCreated = { [weak taskStore] created in taskStore?.outcomes.append(created) }
        todayStore.onOutcomeUpdated = { [weak taskStore] updated in
            if let idx = taskStore?.outcomes.firstIndex(where: { $0.id == updated.id }) {
                taskStore?.outcomes[idx] = updated
            }
        }
        todayStore.onOutcomeClosed = { [weak taskStore] id in taskStore?.outcomes.removeAll { $0.id == id } }
        todayStore.onOutcomeReopened = { [weak taskStore] updated in
            guard let taskStore, !taskStore.outcomes.contains(where: { $0.id == updated.id }) else { return }
            taskStore.outcomes.append(updated)
        }

        // InboxStore hooks
        inboxStore.isInboxSectionActive = { [weak nav] in nav?.activeSection == .inbox }
        inboxStore.defaultInboxListUUID = { [weak taskStore] in taskStore?.defaultInboxListUUID() }
        inboxStore.readQuickCreatePendingMedia = { [weak nav] in nav?.quickCreatePendingMedia ?? [] }
        inboxStore.onSetQuickCreateInput = { [weak nav] initialText, media in
            guard let nav else { return }
            if let initialText { nav.quickCreateInitialText = initialText }
            nav.quickCreatePendingMedia = media
        }
        inboxStore.onPresentQuickCreateInbox = { [weak nav] in nav?.presentRootSheet(.quickCreateInbox) }
        inboxStore.onNavigateToInbox = { [weak nav] in nav?.activeSection = .inbox }
        inboxStore.onAdjustInboxPending = { [weak todayStore] delta in todayStore?.adjustInboxPending(delta: delta) }
        inboxStore.onTaskCreated = { [weak todayStore] task in todayStore?.mergeTodayTasksInPlace([task]) }
        inboxStore.onRefreshTaskCounts = { [weak taskStore] in await taskStore?.refreshTaskCounts() }
        inboxStore.onSyncResolvedEntityTitle = { [weak entityTitleIndex] kind, id, title, embed in
            entityTitleIndex?.syncTitle(kind: kind, id: id, title: title, inboxEmbed: embed)
        }
        inboxStore.onRemoveResolvedEntityTitle = { [weak entityTitleIndex] kind, id, markMissing in
            entityTitleIndex?.removeTitle(kind: kind, id: id, markMissing: markMissing)
        }

        // TaskStore hooks
        taskStore.isScheduleSectionActive = { [weak nav] in nav?.activeSection == .schedule }
        taskStore.activeEditedTaskIdProvider = { [weak self] in self?.activeEditedTaskId }
        taskStore.isActivelyEditedTaskProvider = { [weak self] id in self?.isActivelyEditedTask(id) ?? false }
        taskStore.lookupTodayTask = { [weak todayStore] id in todayStore?.todayTasks.first(where: { $0.id == id }) }
        taskStore.lookupTodayCompletedTask = { [weak todayStore] id in todayStore?.todayCompletedTasks.first(where: { $0.id == id }) }
        taskStore.lookupInspectorTask = { [weak inspectorStore] id in inspectorStore?.todayInspectorTasks[id] }
        taskStore.allTodayAndInspectorTasks = { [weak inspectorStore, weak todayStore] in
            let insp = inspectorStore.map { Array($0.todayInspectorTasks.values) } ?? []
            let today = todayStore?.todayTasks ?? []
            let done = todayStore?.todayCompletedTasks ?? []
            return insp + today + done
        }
        taskStore.isTaskForToday = { [weak todayStore] item, todayKey in
            todayStore?.isTaskForToday(item, todayKey: todayKey) ?? false
        }
        taskStore.onTasksChanged = { [weak self] in self?.recomputeTrackedOverdueBoundary(now: Date()) }
        taskStore.onMergeTodayTasksInPlace = { [weak todayStore] incoming in todayStore?.mergeTodayTasksInPlace(incoming) }
        taskStore.onReplaceTodayTaskInPlace = { [weak todayStore] updated in todayStore?.replaceTaskInPlace(updated) }
        taskStore.onPruneTodayDeletedTasks = { [weak todayStore] removedIds in todayStore?.pruneDeletedTasks(ids: removedIds) }
        taskStore.onSyncInspectorTaskIfTracked = { [weak inspectorStore] task in inspectorStore?.updateIfTracked(task) }
        taskStore.onSyncInspectorSubtasks = { [weak inspectorStore] parentId, children, allChildIds, fullScan in
            inspectorStore?.replaceSubtasks(
                forParentId: parentId,
                fetchedChildren: children,
                allChildIds: allChildIds,
                completedFullScan: fullScan
            )
        }
        taskStore.onIsInspectorTrackingTask = { [weak inspectorStore] taskId in inspectorStore?.isTrackingTask(taskId) ?? false }
        taskStore.onRemoveInspectorTasks = { [weak inspectorStore] ids, fallbackParentId in
            inspectorStore?.removeInspectorTasks(ids: ids, fallbackParentId: fallbackParentId)
        }
        taskStore.onSyncTodayOutcomes = { [weak todayStore] outs in
            guard let todayStore, todayStore.todayOutcomes != outs else { return }
            todayStore.todayOutcomes = outs
        }
        taskStore.onSyncResolvedEntityTitle = { [weak entityTitleIndex] kind, id, title, embed in
            entityTitleIndex?.syncTitle(kind: kind, id: id, title: title, taskEmbed: embed)
        }
        taskStore.onRemoveResolvedEntityTitle = { [weak entityTitleIndex] kind, id, markMissing in
            entityTitleIndex?.removeTitle(kind: kind, id: id, markMissing: markMissing)
        }
        taskStore.onClearMissingEntityTitle = { [weak entityTitleIndex] kind, id in
            entityTitleIndex?.clearMissing(kind: kind, id: id)
        }
        taskStore.onRefreshHabits = { [weak habitsStore] in await habitsStore?.refreshHabits() }
        taskStore.onRefreshSchedule = { [weak scheduleStore] in await scheduleStore?.refreshSchedule() }
        taskStore.onRefreshTodaySchedule = { [weak scheduleStore] in await scheduleStore?.refreshTodaySchedule() }
        taskStore.onSyncWidgetAndBadge = { [weak self] in self?.syncWidgetAndBadge() }
    }

    private func bindSocketAndNotificationCallbacks() {
        context.notificationEngine.onTriggerStickyAlert = { [weak self] item in
            self?.onShowStickyAlert?(item)
        }
        context.notificationEngine.onOpenURL = { [weak self] url in
            self?.openFromNotificationURL(url)
        }

        context.syncSocket.onStateChanged = { [weak self] state in
            self?.handleWebSocketEvent(.stateChanged(state))
        }
        context.syncSocket.onInvalidate = { [weak self] in
            self?.handleWebSocketEvent(.invalidate)
        }
        context.syncSocket.onNotify = { [weak self] alert in
            self?.handleWebSocketEvent(.notify(alert))
        }
    }

    // MARK: - Unsaved Work, Active Editor & Boundary Tracking

    var activeEditedTaskId: String? {
        if nav.activeSection == .todos { return taskStore.selectedTaskId }
        if inspectorStore.inspectorSection == nav.activeSection { return inspectorStore.todayInspectorTaskId }
        return nil
    }

    func isActivelyEditedTask(_ id: String) -> Bool {
        (nav.activeSection == .todos && taskStore.selectedTaskId == id)
            || (inspectorStore.inspectorSection == nav.activeSection && inspectorStore.todayInspectorTaskId == id)
    }

    var hasUnsavedWork: Bool {
        taskStore.hasUnsavedDrafts || reportsStore.hasUnsavedDrafts
    }

    var hasFlushableUnsavedWork: Bool {
        taskStore.hasFlushableUnsavedDrafts || reportsStore.hasFlushableUnsavedDrafts
    }

    func resetDueScanKey() {
        lastDueScanKey = nil
    }

    func recomputeTrackedOverdueBoundary(now: Date = Date()) {
        let todayTasks = todayStore.todayTasks.filter { $0.habitId == nil }
        let todayBoundary = TodayTaskBuckets.earliestOverdueBoundary(
            in: todayTasks,
            now: now,
            timeZone: context.userTimeZone
        )
        let todosBoundary = TodayTaskBuckets.earliestOverdueBoundary(
            in: taskStore.tasks,
            now: now,
            timeZone: context.userTimeZone
        )
        switch (todayBoundary, todosBoundary) {
        case let (a?, b?): nextTrackedOverdueBoundary = min(a, b)
        case let (a?, nil): nextTrackedOverdueBoundary = a
        case let (nil, b?): nextTrackedOverdueBoundary = b
        case (nil, nil): nextTrackedOverdueBoundary = nil
        }
        trackedBoundaryRevisions = (todayStore.todayTasksRevision, taskStore.tasksRevision, context.userTimeZone.identifier)
    }

    func advanceOverdueBoundaryIfNeeded(now: Date = Date()) {
        let currentRevisions = (todayStore.todayTasksRevision, taskStore.tasksRevision, context.userTimeZone.identifier)
        if trackedBoundaryRevisions != currentRevisions {
            recomputeTrackedOverdueBoundary(now: now)
            return
        }
        if let boundary = nextTrackedOverdueBoundary, now >= boundary {
            context.overdueBoundaryTick &+= 1
            recomputeTrackedOverdueBoundary(now: now)
        }
    }

    // MARK: - Session Activation, Bootstrap & Active Refresh

    func activateSession(
        _ newSession: StoredSession,
        persistToKeychain: Bool = true,
        writeInitialKeychain: Bool = true
    ) {
        let (gen, client) = context.bindActivatedSession(
            newSession,
            persistToKeychain: persistToKeychain,
            writeInitialKeychain: writeInitialKeychain
        )
        lastDueScanKey = nil

        // Load isolated account drafts, cached lists, and calendar selection state
        taskStore.loadAccountData(for: newSession)
        reportsStore.loadDrafts(for: newSession)
        inboxStore.loadDraftIds(for: newSession)
        scheduleStore.resetCalendarContext(for: newSession)
        let authState = context.calendarService.authorizationState
        if scheduleStore.calendarAuthState != authState {
            scheduleStore.calendarAuthState = authState
        }

        if persistToKeychain {
            context.syncSocket.start(
                origin: newSession.origin,
                tokenProvider: { [weak client] in client?.accessToken ?? "" },
                tokenRefresher: { [weak client] failedToken in
                    guard let client else { return nil }
                    return try? await client.refreshAccessTokenIfNeeded(failedToken: failedToken)
                }
            )
            Task { [weak self] in
                guard let self, self.context.isCurrentSession(gen) else { return }
                await self.bootstrap()
            }
        }
    }

    func bootstrap() async {
        await bootstrapAll()
    }

    func bootstrapAll() async {
        guard let api = context.api, let session = context.session else { return }
        let gen = context.sessionGeneration
        lastFullRefreshAt = Date()
        let authState = context.calendarService.authorizationState
        if scheduleStore.calendarAuthState != authState {
            scheduleStore.calendarAuthState = authState
        }
        if !context.offlineWrites.items.isEmpty {
            await flushOfflineQueue(force: true)
        }
        guard context.isCurrentSession(gen) else { return }
        // Initialize sync cursor before full bootstrap so a later >5m sleep never skips remote changes permanently.
        if context.accountStore.loadSyncCursor(origin: session.origin, userId: session.user.id) == nil {
            if let headBatch = try? await api.getSyncChanges(since: VitalDate.formatISOUTC(Date()), limit: 1),
               context.isCurrentSession(gen) {
                context.accountStore.saveSyncCursor(headBatch.nextSince, origin: session.origin, userId: session.user.id)
            }
        }
        guard context.isCurrentSession(gen) else { return }
        async let profileLoad: Void = context.refreshUserProfile()
        async let todayLoad: Void = todayStore.refreshToday()
        async let metaLoad: Void = taskStore.refreshListsTagsOutcomes(includeOutcomes: false)
        async let countsLoad: Void = taskStore.refreshTaskCounts()
        async let habitsLoad: Void = habitsStore.refreshHabits()
        async let tasksLoad: Void = loadBootstrapTasks()
        // `refreshSchedule()` on launch covers today and updates `todayCalendarInstances` — no duplicate `/tasks/calendar`.
        async let calLoad: Void = scheduleStore.refreshSchedule()
        async let calListLoad: Void = scheduleStore.refreshAvailableCalendars()
        _ = await (profileLoad, todayLoad, metaLoad, countsLoad, habitsLoad, tasksLoad, calLoad, calListLoad)

        guard context.isCurrentSession(gen) else { return }
        if scheduleStore.calendarSyncEnabled {
            await scheduleStore.syncMacCalendarNow(requestPermissionIfNeeded: false)
        }
        guard context.isCurrentSession(gen) else { return }
        scanLocalDueNotifications()
    }

    private func loadBootstrapTasks() async {
        let recentTodosDeepLink = nav.activeSection == .todos
            && lastDeepLinkNavigationAt.map { Date().timeIntervalSince($0) < 5.0 } == true
        if recentTodosDeepLink {
            if taskStore.selectedTaskId != nil {
                // `openTaskDeepLink` already owns loading the target list & task; avoid cancelling or wiping it.
                return
            }
            await taskStore.loadTasks(listId: taskStore.selectedListId, reset: true, preserveTaskId: taskStore.selectedTaskId)
            return
        }
        await taskStore.loadTasks(listId: taskStore.selectedListId, reset: true)
    }

    func refreshActiveSection() async {
        guard context.api != nil else { return }
        let gen = context.sessionGeneration
        lastFullRefreshAt = Date()
        switch nav.activeSection {
        case .today:
            await todayStore.refreshToday()
            guard context.isCurrentSession(gen) else { return }
            await scheduleStore.refreshTodaySchedule()
            guard context.isCurrentSession(gen) else { return }
            await habitsStore.refreshHabits()
        case .todos:
            await taskStore.refreshListsTagsOutcomes()
            guard context.isCurrentSession(gen) else { return }
            await taskStore.refreshTaskCounts()
            guard context.isCurrentSession(gen) else { return }
            await taskStore.loadTasks(listId: taskStore.selectedListId, reset: true)
        case .schedule:
            await scheduleStore.refreshSchedule()
        case .inbox:
            await inboxStore.loadInbox(reset: true)
        case .habits:
            await habitsStore.refreshHabits()
        case .reports:
            await reportsStore.refreshReports()
        }
        guard context.isCurrentSession(gen) else { return }
        scanLocalDueNotifications()
    }

    // MARK: - Periodic Tick, Day Rollover & Sleep/Wake Lifecycle

    func tick(now: Date = Date()) {
        guard context.isAuthenticated, !context.asleep else { return }
        // Delivery and time-dependent UI use cached data even without a network.
        let rolled = checkDayRolloverIfNeeded(now: now)
        advanceOverdueBoundaryIfNeeded(now: now)
        scanLocalDueNotifications(now: now, force: false)
        syncWidgetAndBadge()
        guard context.online, !rolled else { return }
        if context.offlineWrites.readyToFlush {
            let gen = context.sessionGeneration
            Task { [weak self] in
                guard let self, self.context.isCurrentSession(gen) else { return }
                await self.flushOfflineQueue()
            }
        }
        if context.wsState == .disconnected {
            context.syncSocket.reconnectIfNeeded()
        }
        // EventKit `.EKEventStoreChanged` triggers immediate sync; fallback interval is 10m to minimize XPC/battery wakeups.
        if scheduleStore.shouldRunPeriodicCalendarSync(now: now) {
            Task { await scheduleStore.syncMacCalendarNow(requestPermissionIfNeeded: false) }
        }
        if context.windowVisible && context.wsState != .connected {
            let sinceRefresh = now.timeIntervalSince(lastFullRefreshAt ?? .distantPast)
            if sinceRefresh >= 120 {
                Task { await pullIncrementalSync() }
            }
        }
    }

    @discardableResult
    func checkDayRolloverIfNeeded(now: Date = Date()) -> Bool {
        let nowYMD = VitalDate.ymd(now, timeZone: context.userTimeZone)
        if nowYMD != context.lastKnownYMD {
            let previousYMD = context.lastKnownYMD
            context.lastKnownYMD = nowYMD
            context.currentDayKey = nowYMD
            todayStore.clearCompletedTasksForDayRollover()
            if VitalDate.ymd(scheduleStore.scheduleAnchorDate, timeZone: context.userTimeZone) == previousYMD {
                scheduleStore.scheduleAnchorDate = now
            }
            if nav.activeSection == .reports,
               let rep = reportsStore.selectedReport,
               reportsStore.reportDrafts[rep.id] != nil {
                nav.showToast("新的一天已开始，可点击 > 切换至今日复盘")
            } else if VitalDate.ymd(reportsStore.reportAnchorDate, timeZone: context.userTimeZone) == previousYMD {
                VitalMarkdownEditorRegistry.commitActiveIME()
                reportsStore.reportAnchorDate = now
            }
            pendingDayRollover = true
        }

        guard pendingDayRollover, context.isAuthenticated, context.online, !context.asleep else { return false }
        pendingDayRollover = false
        let gen = context.sessionGeneration
        Task { [weak self] in
            guard let self, self.context.isCurrentSession(gen) else { return }
            await self.todayStore.refreshToday()
            guard self.context.isCurrentSession(gen) else { return }
            await self.habitsStore.refreshHabits()
            guard self.context.isCurrentSession(gen) else { return }
            await self.scheduleStore.refreshTodaySchedule()
            guard self.context.isCurrentSession(gen) else { return }
            await self.taskStore.refreshTaskCounts()
            guard self.context.isCurrentSession(gen) else { return }
            if self.nav.activeSection == .schedule {
                await self.scheduleStore.refreshSchedule()
            } else if self.nav.activeSection == .todos && self.taskStore.selectedListId.hasPrefix("smart:") {
                await self.taskStore.loadTasks(listId: self.taskStore.selectedListId, reset: true)
            } else if self.nav.activeSection == .reports {
                if let rep = self.reportsStore.selectedReport, self.reportsStore.reportDrafts[rep.id] != nil {
                    await self.reportsStore.refreshReportListOnly()
                } else {
                    await self.reportsStore.refreshReports()
                }
            }
            if self.context.isCurrentSession(gen) && self.scheduleStore.calendarSyncEnabled {
                await self.scheduleStore.syncMacCalendarNow(requestPermissionIfNeeded: false, forceUpload: true)
            }
        }
        return true
    }

    func handleWillSleep() {
        context.asleep = true
        context.syncSocket.pauseForSleep()
    }

    func handleWakeOrReconnect() {
        context.asleep = false
        entityTitleIndex.clearMissingCache()
        // Update online flag without auto-reconnecting so `resumeFromWake()` triggers a single clean WebSocket connect.
        context.syncSocket.setOnline(context.online, autoReconnect: false)
        guard context.isAuthenticated else { return }
        guard context.online else {
            tick()
            return
        }
        context.syncSocket.resumeFromWake()
        let gen = context.sessionGeneration
        let rolled = checkDayRolloverIfNeeded()
        advanceOverdueBoundaryIfNeeded()
        scanLocalDueNotifications()
        syncWidgetAndBadge()
        Task { [weak self] in
            guard let self, self.context.isCurrentSession(gen) else { return }
            if !self.context.offlineWrites.items.isEmpty { await self.flushOfflineQueue(force: true) }
            // The rollover already scheduled a full refresh and a forced calendar sync.
            guard !rolled, self.context.isCurrentSession(gen) else { return }
            await self.pullIncrementalSync()
            if self.context.isCurrentSession(gen) && self.scheduleStore.calendarSyncEnabled {
                await self.scheduleStore.syncMacCalendarNow(requestPermissionIfNeeded: false)
            }
        }
    }

    func refreshIfStaleOnWindowReopen() {
        guard context.isAuthenticated else { return }
        scheduleStore.refreshCalendarAuthState()
        advanceOverdueBoundaryIfNeeded()
        if let deepLinkAt = lastDeepLinkNavigationAt, Date().timeIntervalSince(deepLinkAt) < 3.0 {
            // A deep-link / notification navigation just opened the window and owns its targeted fetch;
            // skip spawning a concurrent stale refresh that would bump generation counters and clobber selection.
            return
        }
        if checkDayRolloverIfNeeded() { return }
        let stale = Date().timeIntervalSince(lastFullRefreshAt ?? .distantPast) > 30
        if stale || (nav.activeSection == .reports && reportsStore.selectedReport == nil) || (nav.activeSection == .todos && taskStore.tasks.isEmpty) {
            Task { await refreshActiveSection() }
            return
        }
        // Restore trimmed secondary details & pagination on quick reopen (< 30s) so views never lose cursors or render blank.
        if nav.activeSection == .inbox {
            if inboxStore.inboxTrimmedOnClose {
                inboxStore.inboxTrimmedOnClose = false
                Task { await inboxStore.loadInbox(reset: true) }
            } else if let id = inboxStore.selectedInboxId,
                      (inboxStore.selectedInboxDetail == nil || inboxStore.loadedInboxBodyId != id),
                      inboxStore.activeEditedInboxId != id {
                Task { await inboxStore.selectInboxItem(id) }
            }
        } else if nav.activeSection == .habits && !habitsStore.habits.isEmpty && habitsStore.habitCheckins.isEmpty {
            Task { await habitsStore.refreshHabits() }
        }
    }

    // MARK: - WebSocket & Incremental Sync

    func handleWebSocketEvent(_ event: WebSocketEvent) {
        switch event {
        case .stateChanged(let state):
            if context.wsState != state {
                context.wsState = state
            }
            if state == .connected {
                if hasConnectedWebSocketOnce {
                    let gen = context.sessionGeneration
                    Task { [weak self] in
                        guard let self, self.context.isCurrentSession(gen) else { return }
                        await self.pullIncrementalSync()
                        if self.context.isCurrentSession(gen) && !self.context.offlineWrites.items.isEmpty {
                            await self.flushOfflineQueue()
                        }
                    }
                }
                hasConnectedWebSocketOnce = true
            }
        case .invalidate:
            handleRemoteInvalidate()
        case .notify(let alert):
            _ = context.notificationEngine.deliver(
                alert: alert,
                stickyEnabled: prefs.stickyAlertsEnabled,
                systemNotificationsEnabled: prefs.systemNotificationsEnabled
            )
            persistShownNotifications()
        }
    }

    func handleRemoteInvalidate() {
        // Suppress immediate self-echo full reloads triggered by our own local mutations (< 1.2s ago).
        let isSelfEcho = Date().timeIntervalSince(context.lastLocalMutationAt ?? .distantPast) < 1.2
        let gen = context.sessionGeneration
        incrementalSync.schedule(isSelfEcho: isSelfEcho) { [weak self] in
            guard let self, self.context.isCurrentSession(gen) else { return }
            await self.pullIncrementalSync(isSelfEcho: isSelfEcho)
        }
    }

    func pullIncrementalSync(isSelfEcho: Bool = false) async {
        guard let api = context.api, let session = context.session else { return }
        let gen = context.sessionGeneration
        guard incrementalSync.begin(session: gen) else { return }
        defer {
            if incrementalSync.finish(session: gen) && context.isCurrentSession(gen) {
                Task { [weak self] in
                    guard let self, self.context.isCurrentSession(gen) else { return }
                    await self.pullIncrementalSync()
                }
            }
        }

        guard let since = context.accountStore.loadSyncCursor(origin: session.origin, userId: session.user.id) else {
            // No baseline cursor yet (e.g. first launch failed offline) — run a full refresh instead of
            // advancing past >5m old remote changes with a `-300s` fallback window.
            let initialBatch = try? await api.getSyncChanges(since: VitalDate.formatISOUTC(Date()), limit: 1)
            guard context.isCurrentSession(gen) else { return }
            await refreshActiveSection()
            guard context.isCurrentSession(gen) else { return }
            if nav.activeSection != .today {
                await todayStore.refreshToday()
            }
            if let initialBatch, context.isCurrentSession(gen) {
                context.accountStore.saveSyncCursor(initialBatch.nextSince, origin: session.origin, userId: session.user.id)
            }
            return
        }
        guard let batch = try? await incrementalSync.fetch(api: api, since: since, session: gen),
              context.isCurrentSession(gen) else { return }
        let changedTasks = batch.tasks
        let changedInbox = batch.inbox
        let changedReports = batch.reports
        // Commit both lists and their cursor in the same MainActor turn. No suspension
        // may split the identity check from applying a delta for this account.
        let refreshTasks = !changedTasks.isEmpty && (!isSelfEcho || changedTasks.contains { incoming in
            taskStore.cachedTask(id: incoming.id)?.updatedAt != incoming.updatedAt
        })
        if !changedTasks.isEmpty {
            taskStore.mergeTasks(changedTasks)
            todayStore.mergeTodayTasksInPlace(changedTasks)
        }
        let (reloadInboxId, needsTodayRefreshForInbox) = inboxStore.applyInboxChanges(changedInbox, isSelfEcho: isSelfEcho)
        context.accountStore.saveSyncCursor(batch.cursor, origin: session.origin, userId: session.user.id)

        if let reloadInboxId {
            await inboxStore.selectInboxItem(reloadInboxId)
            guard context.isCurrentSession(gen) else { return }
        }
        if refreshTasks {
            await taskStore.refreshTaskCounts()
            guard context.isCurrentSession(gen) else { return }
            await scheduleStore.refreshTodaySchedule()
            guard context.isCurrentSession(gen) else { return }
            if context.windowVisible && nav.activeSection == .schedule {
                await scheduleStore.refreshSchedule()
                guard context.isCurrentSession(gen) else { return }
            }
            if context.windowVisible && (nav.activeSection == .today || nav.activeSection == .habits)
                && changedTasks.contains(where: { $0.habitId != nil }) {
                await habitsStore.refreshHabits()
                guard context.isCurrentSession(gen) else { return }
            }
        }
        if needsTodayRefreshForInbox {
            await todayStore.refreshToday(silentError: nav.activeSection != .today)
            guard context.isCurrentSession(gen) else { return }
        }
        if !changedReports.isEmpty && nav.activeSection == .reports {
            let relevantReports = changedReports.filter { $0.type == reportsStore.reportPeriodType || $0.id == reportsStore.selectedReport?.id }
            if !relevantReports.isEmpty {
                let hadExternalReportChange = relevantReports.contains { r in
                    if r.id == reportsStore.selectedReport?.id {
                        return r.revision != reportsStore.selectedReport?.revision
                    }
                    return reportsStore.reportList.first(where: { $0.id == r.id })?.revision != r.revision
                }
                if !isSelfEcho || hadExternalReportChange {
                    if let current = reportsStore.selectedReport, relevantReports.contains(where: { $0.id == current.id && $0.revision != current.revision }) {
                        _ = await reportsStore.openReport(id: current.id)
                    } else {
                        await reportsStore.refreshReports()
                    }
                }
            }
        }
        guard context.isCurrentSession(gen) else { return }
        // Entities not included in `/sync/changes` (lists/tags/outcomes/habits) refresh on remote invalidation when active.
        if !isSelfEcho && changedTasks.isEmpty && changedInbox.isEmpty && changedReports.isEmpty {
            if context.windowVisible {
                switch nav.activeSection {
                case .habits: await habitsStore.refreshHabits()
                case .today:
                    await habitsStore.refreshHabits()
                    guard context.isCurrentSession(gen) else { return }
                    await todayStore.refreshToday()
                case .todos: await taskStore.refreshListsTagsOutcomes()
                default: break
                }
            }
        } else if !isSelfEcho && context.windowVisible && nav.activeSection == .habits {
            await habitsStore.refreshHabits()
        }
        guard context.isCurrentSession(gen) else { return }
        lastFullRefreshAt = Date()
        scanLocalDueNotifications()
    }

    // MARK: - Offline Queue Replay

    private func refreshImpactedOfflineDomains(_ domains: OfflineImpactDomains, gen: Int) async {
        guard context.isCurrentSession(gen) else { return }
        await refreshActiveSection()
        guard context.isCurrentSession(gen) else { return }
        if domains.today && nav.activeSection != .today {
            await todayStore.refreshToday(silentError: true)
            guard context.isCurrentSession(gen) else { return }
        }
        if domains.tasks && nav.activeSection != .todos {
            await taskStore.refreshTaskCounts()
            guard context.isCurrentSession(gen) else { return }
            if !taskStore.tasks.isEmpty {
                await taskStore.loadTasks(listId: taskStore.selectedListId, reset: true, silentError: true)
                guard context.isCurrentSession(gen) else { return }
            }
        }
        if domains.habits && nav.activeSection != .habits && nav.activeSection != .today {
            await habitsStore.refreshHabits(silentError: true)
            guard context.isCurrentSession(gen) else { return }
        }
        if domains.inbox && nav.activeSection != .inbox {
            await inboxStore.loadInbox(reset: true, silentError: true)
            guard context.isCurrentSession(gen) else { return }
        }
        if (domains.tasks || domains.habits) && nav.activeSection != .today && nav.activeSection != .schedule {
            await scheduleStore.refreshTodaySchedule()
        }
    }

    @discardableResult
    func discardOfflineOperation(id: String) -> Bool {
        let discardedKind = context.offlineWrites.items.first(where: { $0.id == id })?.kind
        guard context.offlineWrites.discard(id: id) else { return false }
        if context.online, context.isAuthenticated, let kind = discardedKind {
            var domains = OfflineImpactDomains()
            domains.include(kind)
            let gen = context.sessionGeneration
            Task { @MainActor [weak self] in
                await self?.refreshImpactedOfflineDomains(domains, gen: gen)
            }
        }
        return true
    }

    @discardableResult
    func retryOfflineOperation(_ edited: OfflineOperation) -> Bool {
        guard context.offlineWrites.prepareRetry(edited) else { return false }
        let gen = context.sessionGeneration
        Task { [weak self] in
            guard let self, self.context.isCurrentSession(gen) else { return }
            await self.flushOfflineQueue(force: true)
        }
        return true
    }

    func flushOfflineQueue(force: Bool = false) async {
        let gen = context.sessionGeneration
        let beforeById = Dictionary(context.offlineWrites.items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        guard let api = context.api,
              let result = await context.offlineWrites.flush(using: api, timeZone: context.userTimeZone, force: force),
              context.isCurrentSession(gen) else { return }
        let afterById = Dictionary(context.offlineWrites.items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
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
            nav.showToast("已补传 \(result.succeeded) 条，\(result.failed) 条失败并保留，请在设置中查看", isError: true)
        } else if result.succeeded > 0 {
            nav.showToast("已补传 \(result.succeeded) 条离线操作")
        }
        if result.succeeded > 0 {
            context.markLocalMutation()
        }
        if result.succeeded > 0 || result.failed > 0 {
            await refreshImpactedOfflineDomains(impacted, gen: gen)
        }
    }

    // MARK: - Widget, Badge, Notifications & Deep-Link Routing

    func syncWidgetAndBadge() {
        let openToday = todayStore.todayTasks.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }
        let nextWidgetTasks = Array(openToday.prefix(8))
        if context.widget.todayTasks != nextWidgetTasks {
            context.widget.todayTasks = nextWidgetTasks
        }
        // Unify remaining count on non-habit open today tasks (`todayDashboard.taskTotal` excludes habits;
        // `/tasks/counts["smart:today"]` includes habit instances which caused "剩余 N" + "已全部完成" contradictions).
        let count = (todayStore.hasTodayDashboard ? todayStore.todayTaskTotal : nil) ?? openToday.count
        if context.widget.todayRemainingCount != count {
            context.widget.todayRemainingCount = count
        }
        let pending = todayStore.todayPulse?.inboxPending ?? 0
        if context.widget.inboxPendingCount != pending {
            context.widget.inboxPendingCount = pending
        }
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = context.userTimeZone
        let tomorrowStart = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        // Strictly use dedicated `todayCalendarInstances`; keep in-progress (`end > now`) & upcoming events today.
        let nextEvent = scheduleStore.todayCalendarInstances
            .compactMap { instance -> (CalendarInstance, Date)? in
                guard !instance.isAllDay, instance.status == .todo || instance.status == .doing else { return nil }
                guard let start = VitalDate.parseISO(instance.occurrenceAt) else { return nil }
                let end = VitalDate.parseISO(instance.endsAt) ?? start.addingTimeInterval(1800)
                guard start < tomorrowStart && (end > now || start >= now.addingTimeInterval(-300)) else { return nil }
                return (instance, start)
            }
            .sorted { $0.1 < $1.1 }
            .first?.0
        if context.widget.nextEvent != nextEvent {
            context.widget.nextEvent = nextEvent
        }
        onBadgeChanged?(count)
    }

    func refreshWidgetAll() async {
        async let t: Void = todayStore.refreshToday()
        async let c: Void = taskStore.refreshTaskCounts()
        async let s: Void = scheduleStore.refreshTodaySchedule()
        _ = await (t, c, s)
    }

    private func showWidgetStatusBriefly(_ message: String) {
        widgetStatusDismissTask?.cancel()
        context.widget.statusMessage = message
        widgetStatusDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            self?.context.widget.statusMessage = nil
        }
    }

    func captureFromWidget() async {
        await submitWidgetQuickCapture()
    }

    func submitWidgetQuickCapture() async {
        guard !context.widget.saving else { return }
        let text = context.widget.quickInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let generation = context.sessionGeneration
        let version = context.widget.editVersion
        context.widget.saving = true
        context.widget.statusMessage = nil
        defer {
            if context.isCurrentSession(generation) { context.widget.saving = false }
        }

        let message: String?
        switch context.widget.captureTarget {
        case .task:
            let res = await taskStore.createTaskQuickWithResult(title: text, dueYmd: VitalDate.ymd(Date(), timeZone: context.userTimeZone))
            switch res {
            case .created: message = "已添加到今天"
            case .queuedOffline: message = "已离线暂存"
            case .failed: message = nil
            }
        case .inbox:
            let isURL = VitalProtocol.normalizedWebURL(text) != nil && !text.contains("\n") && !text.contains(" ")
            let ok = await inboxStore.captureInbox(
                title: isURL ? "" : String(text.prefix(80)),
                url: isURL ? text : nil,
                markdown: isURL ? nil : text
            )
            message = ok ? (context.online ? "已存入收集箱" : "已离线暂存") : nil
        }
        guard context.isCurrentSession(generation) else { return }
        guard let message else {
            context.widget.statusMessage = "保存失败"
            return
        }
        if context.widget.editVersion == version {
            context.widget.quickInputText = ""
            context.widget.composeMode = false
        }
        showWidgetStatusBriefly(message)
    }

    func openFromNotificationURL(_ raw: String) {
        lastDeepLinkNavigationAt = Date()
        let route = VitalProtocol.parseAppRoute(from: raw)
        switch route {
        case .today:
            nav.activeSection = .today
            onOpenMainWindow?(.today)
            if context.isAuthenticated {
                Task { await todayStore.refreshToday() }
            }
        case .outcome(let id):
            nav.activeSection = .today
            onOpenMainWindow?(.today)
            if context.isAuthenticated {
                Task { await todayStore.openOutcomeDetail(id) }
            }
        case .todos(let listId, let taskId):
            nav.activeSection = .todos
            onOpenMainWindow?(.todos)
            guard context.isAuthenticated else { return }
            if let taskId {
                taskStore.selectedTaskId = taskId
                Task { await taskStore.openTaskDeepLink(listId: listId, taskId: taskId) }
            } else {
                let targetList = listId ?? SmartListId.today.rawValue
                taskStore.selectedListId = targetList
                Task { await taskStore.loadTasks(listId: targetList, reset: true) }
            }
        case .schedule:
            nav.activeSection = .schedule
            onOpenMainWindow?(.schedule)
            if context.isAuthenticated {
                Task { await scheduleStore.refreshSchedule() }
            }
        case .inbox(let itemId):
            nav.activeSection = .inbox
            onOpenMainWindow?(.inbox)
            guard context.isAuthenticated else { return }
            Task {
                if let itemId {
                    await inboxStore.openInboxItemDeepLink(itemId: itemId)
                } else {
                    await inboxStore.loadInbox(reset: true)
                }
            }
        case .habits:
            nav.activeSection = .habits
            onOpenMainWindow?(.habits)
            if context.isAuthenticated {
                Task { await habitsStore.refreshHabits() }
            }
        case .reports(let reportId):
            nav.activeSection = .reports
            onOpenMainWindow?(.reports)
            guard context.isAuthenticated else { return }
            Task {
                if let reportId {
                    _ = await reportsStore.openReport(id: reportId)
                } else {
                    await reportsStore.refreshReports()
                }
            }
        }
    }

    func scanLocalDueNotifications(now: Date = Date(), force: Bool = true) {
        let minuteBucket = Int(now.timeIntervalSince1970 / 60)
        let scanKey = (todayStore.todayTasksRevision, taskStore.tasksRevision, minuteBucket)
        if !force, let last = lastDueScanKey, last == scanKey {
            return
        }
        lastDueScanKey = scanKey

        let candidates = todayStore.todayTasks + taskStore.tasks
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
        let fired = context.notificationEngine.scanDueTasks(
            Array(unique.values),
            now: now,
            stickyEnabled: prefs.stickyAlertsEnabled,
            systemNotificationsEnabled: prefs.systemNotificationsEnabled,
            prefs: context.session?.user.notifications,
            timeZone: context.userTimeZone
        )
        if !fired.isEmpty {
            persistShownNotifications()
        }
    }

    func persistShownNotifications() {
        guard let session = context.session else { return }
        context.accountStore.saveShownNotificationKeys(
            context.notificationEngine.exportShownKeys(),
            origin: session.origin,
            userId: session.user.id
        )
    }

    // MARK: - Sign-Out & Memory Trimming

    func clearAllInMemoryUserData() {
        incrementalSync.reset()
        lastFullRefreshAt = nil
        nextTrackedOverdueBoundary = nil
        trackedBoundaryRevisions = (-1, -1, "")
        lastDueScanKey = nil
        widgetStatusDismissTask?.cancel()
        widgetStatusDismissTask = nil
        lastDeepLinkNavigationAt = nil
        hasConnectedWebSocketOnce = false
        pendingDayRollover = false

        context.oidcAuthenticator.clearPendingAttempt()
        nav.clearForSignOut()
        entityTitleIndex.clearForSignOut()
        habitsStore.clearForSignOut()
        searchStore.clearForSignOut()
        reportsStore.clearForSignOut()
        scheduleStore.clearForSignOut()
        inboxStore.clearForSignOut()
        inspectorStore.clearForSignOut()
        todayStore.clearForSignOut()
        taskStore.clearForSignOut()
        context.clearForSignOut()
        onClearStickyAlerts?()
        onBadgeChanged?(0)
        if !context.windowVisible {
            context.onDraftsClearedWhileWindowHidden?()
        }
    }

    /// Releases heavy secondary caches when the main window closes so background resident footprint stays low.
    func trimMemoryForClosedMainWindow() {
        let unsaved = hasUnsavedWork
        inboxStore.trimMemory()
        todayStore.trimMemory()
        inspectorStore.trimMemory(hasAnyUnsavedWork: unsaved)
        taskStore.trimMemory(hasAnyUnsavedWork: unsaved)
        reportsStore.trimMemory(hasAnyUnsavedWork: unsaved)
        scheduleStore.trimMemory()
        searchStore.trimMemory()
        entityTitleIndex.trimMemory()
        if !unsaved {
            habitsStore.trimMemory()
        }
        context.purgeUICaches()
    }
}
