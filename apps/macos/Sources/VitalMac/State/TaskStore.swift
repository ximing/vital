import Foundation
import Observation

enum VitalTaskDraftSyncMode: Sendable {
    case clear
    case preserveEditorManaged
    case mergeExternalPatch
}

struct VitalExternalTaskPatchNotice: Equatable, Sendable {
    let nonce = UUID()
    let taskId: String
    let previousUpdatedAt: String
    let updatedAt: String
    let changedFields: Set<String>
    var clearsDirtyIfMatchesSavedAt: Date? = nil
}

struct VitalTaskAgentProposals: Equatable, Sendable {
    var draftStatus: String = "idle" // "idle" | "queued" | "pending" | "failed"
    var draftAction: AgentAction? = nil
    var decomposeAction: AgentAction? = nil
}

enum VitalTaskPresence: Equatable, Sendable {
    case open
    case closedOrDeleted
    case unavailable
}

enum VitalUndoAction: Sendable {
    case completeTask(taskId: String, completionId: String, title: String, completedUpdatedAt: String? = nil)
    case deleteTask(taskId: String, title: String)
}

/// Independently-observable lists, tags, outcomes index, tasks, drafts, conflicts, undo, and AI proposals store.
@MainActor
@Observable
final class TaskStore {
    typealias TaskDraftSyncMode = VitalTaskDraftSyncMode
    typealias ExternalTaskPatchNotice = VitalExternalTaskPatchNotice
    typealias TaskAgentProposals = VitalTaskAgentProposals
    typealias TaskPresence = VitalTaskPresence
    typealias UndoAction = VitalUndoAction

    struct UndoEntry: Sendable {
        let id: UUID
        let action: UndoAction

        init(id: UUID = UUID(), action: UndoAction) {
            self.id = id
            self.action = action
        }
    }

    @ObservationIgnored private let context: SessionContext

    // MARK: - Observed Domain State

    var lists: [VitalList] = []
    var tags: [VitalTag] = []
    var outcomes: [VitalOutcome] = [] {
        didSet {
            if oldValue != outcomes {
                outcomesRevision &+= 1
            }
        }
    }
    @ObservationIgnored private(set) var outcomesRevision: Int = 0
    var taskCounts: [String: Int] = [:]
    var selectedListId: String = SmartListId.today.rawValue
    var selectedTagId: String? = nil
    var tasks: [VitalTask] = [] {
        didSet {
            if oldValue != tasks {
                tasksRevision &+= 1
                onTasksChanged?()
            }
        }
    }
    @ObservationIgnored private(set) var tasksRevision: Int = 0
    var tasksNextCursor: String? = nil
    var loadingTasks: Bool = false
    var loadingMoreTasks: Bool = false
    var selectedTaskId: String? = nil
    var taskDrafts: [String: TaskDraft] = [:]
    var taskConflictByTaskId: [String: String] = [:]
    var externalTaskPatches: [String: ExternalTaskPatchNotice] = [:]
    var taskAgentProposals: [String: TaskAgentProposals] = [:]
    var loadingSubtasks: Bool = false

    /// Mirrors the currently visible grouped/filtered/sorted top-level task order from `TodosView`.
    @ObservationIgnored var visibleOrderedTaskIds: [String] = []
    @ObservationIgnored var pinnedInPlaceTaskId: String? = nil

    // MARK: - Non-Observed Guards & Queues

    @ObservationIgnored private var tasksGeneration: Int = 0
    @ObservationIgnored private var deepLinkGeneration: Int = 0
    @ObservationIgnored private var inFlightTaskIds = Set<String>()
    @ObservationIgnored private var inFlightScheduleShiftIds = Set<String>()
    @ObservationIgnored private var inFlightDetachedFlushes: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var undoStack: [UndoEntry] = []
    @ObservationIgnored private var isUndoing: Bool = false

    var lastUndo: UndoAction? {
        get { undoStack.last?.action }
        set {
            if let action = newValue {
                undoStack.append(UndoEntry(action: action))
                if undoStack.count > 20 {
                    undoStack.removeFirst(undoStack.count - 20)
                }
            } else {
                undoStack.removeAll()
            }
        }
    }

    // MARK: - Cross-Store Hooks

    @ObservationIgnored var isScheduleSectionActive: (() -> Bool)?
    @ObservationIgnored var activeEditedTaskIdProvider: (() -> String?)?
    @ObservationIgnored var isActivelyEditedTaskProvider: ((String) -> Bool)?
    @ObservationIgnored var lookupTodayTask: ((String) -> VitalTask?)?
    @ObservationIgnored var lookupTodayCompletedTask: ((String) -> VitalTask?)?
    @ObservationIgnored var lookupInspectorTask: ((String) -> VitalTask?)?
    @ObservationIgnored var allTodayAndInspectorTasks: (() -> [VitalTask])?
    @ObservationIgnored var isTaskForToday: ((VitalTask, String) -> Bool)?
    @ObservationIgnored var onTasksChanged: (() -> Void)?
    @ObservationIgnored var onMergeTodayTasksInPlace: (([VitalTask]) -> Void)?
    @ObservationIgnored var onReplaceTodayTaskInPlace: ((VitalTask) -> Void)?
    @ObservationIgnored var onPruneTodayDeletedTasks: ((Set<String>) -> Void)?
    @ObservationIgnored var onSyncInspectorTaskIfTracked: ((VitalTask) -> Void)?
    @ObservationIgnored var onSyncInspectorSubtasks: ((String, [VitalTask], Set<String>, Bool) -> Void)?
    @ObservationIgnored var onIsInspectorTrackingTask: ((String) -> Bool)?
    @ObservationIgnored var onRemoveInspectorTasks: ((Set<String>, String?) -> Void)?
    @ObservationIgnored var onSyncTodayOutcomes: (([VitalOutcome]) -> Void)?
    @ObservationIgnored var onSyncResolvedEntityTitle: ((String, String, String, ReportTaskEmbed?) -> Void)?
    @ObservationIgnored var onRemoveResolvedEntityTitle: ((String, String, Bool) -> Void)?
    @ObservationIgnored var onClearMissingEntityTitle: ((String, String) -> Void)?
    @ObservationIgnored var onRefreshHabits: (() async -> Void)?
    @ObservationIgnored var onRefreshSchedule: (() async -> Void)?
    @ObservationIgnored var onRefreshTodaySchedule: (() async -> Void)?
    @ObservationIgnored var onSyncWidgetAndBadge: (() -> Void)?

    init(context: SessionContext) {
        self.context = context
    }

    // MARK: - Draft & Conflict Queries

    var hasUnsavedDrafts: Bool { !taskDrafts.isEmpty }

    var hasFlushableUnsavedDrafts: Bool {
        taskDrafts.keys.contains { taskConflictByTaskId[$0] == nil }
    }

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
        get { activeEditedTaskIdProvider?().flatMap { taskConflictByTaskId[$0] } }
        set {
            if let active = activeEditedTaskIdProvider?() {
                setTaskConflict(newValue, for: active)
            } else if newValue == nil {
                taskConflictByTaskId = [:]
            }
        }
    }

    func loadAccountData(for session: StoredSession) {
        taskDrafts = context.accountStore.loadTaskDrafts(origin: session.origin, userId: session.user.id)
        lists = context.accountStore.loadCachedLists(origin: session.origin, userId: session.user.id)
    }

    // MARK: - Lookup & List Membership

    /// Returns the freshest in-memory snapshot of a task across Todos, Today, Completed-Today, and Inspector hot cache.
    func cachedTask(id: String) -> VitalTask? {
        var best: VitalTask?
        let candidates: [VitalTask?] = [
            lookupInspectorTask?(id),
            tasks.first(where: { $0.id == id }),
            lookupTodayTask?(id),
            lookupTodayCompletedTask?(id),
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

    func defaultInboxListUUID() -> String? {
        lists.first(where: { $0.kind == "inbox" })?.id ?? lists.first(where: { !$0.id.hasPrefix("smart:") })?.id
    }

    func descendantListIds(of rootId: String) -> Set<String> {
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

    func belongsToSelectedList(_ item: VitalTask, allowedListIds: Set<String>? = nil) -> Bool {
        if !selectedListId.hasPrefix("smart:") {
            let allowed = allowedListIds ?? descendantListIds(of: selectedListId)
            return allowed.contains(item.listId)
        }
        let tz = context.userTimeZone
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

    private func taskMatchesToday(_ item: VitalTask, todayKey: String) -> Bool {
        if let check = isTaskForToday {
            return check(item, todayKey)
        }
        if item.status == .canceled || item.deletedAt != nil { return false }
        let tz = context.userTimeZone
        if let due = VitalDate.parseISO(item.dueAt), VitalDate.ymd(due, timeZone: tz) <= todayKey { return true }
        if let start = VitalDate.parseISO(item.startAt), VitalDate.ymd(start, timeZone: tz) == todayKey { return true }
        return false
    }

    // MARK: - Lists, Tags & Task Counts

    func refreshListsTagsOutcomes(includeOutcomes: Bool = true) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        if let listCol = try? await api.listLists(), context.isCurrentSession(gen) {
            // Server `/api/v1/lists` prepends 5 `kind == "smart"` rows (`smart:*`); exclude them from user lists.
            let nextLists = listCol.items
                .filter { !$0.isArchived && $0.kind != "smart" }
                .sorted { $0.sortOrder < $1.sortOrder }
            if lists != nextLists {
                lists = nextLists
            }
            if let session = context.session {
                context.accountStore.saveCachedLists(lists, origin: session.origin, userId: session.user.id)
            }
        }
        if let tagCol = try? await api.listTags(), context.isCurrentSession(gen) {
            if tags != tagCol.items {
                tags = tagCol.items
            }
        }
        if includeOutcomes, let outs = try? await api.listOutcomes(status: "open"), context.isCurrentSession(gen) {
            if outcomes != outs {
                outcomes = outs
            }
            onSyncTodayOutcomes?(outs)
        }
    }

    func refreshTaskCounts() async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        if let counts = try? await api.taskCounts(), context.isCurrentSession(gen) {
            if taskCounts != counts.counts {
                taskCounts = counts.counts
            }
            onSyncWidgetAndBadge?()
        }
    }

    func createList(name: String, parentId: String? = nil) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try await api.createList(name: trimmed, parentId: parentId)
            guard context.isCurrentSession(gen) else { return }
            lists.append(created)
            selectedListId = created.id
            await loadTasks(listId: created.id, reset: true)
            context.showToast("已创建清单「\(created.name)」")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func renameList(id: String, name: String) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await api.patchList(id: id, name: trimmed)
            guard context.isCurrentSession(gen) else { return }
            if let idx = lists.firstIndex(where: { $0.id == id }) {
                lists[idx] = updated
            }
            context.showToast("已重命名清单")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func deleteList(id: String) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        let removedIds = descendantListIds(of: id)
        do {
            try await api.deleteList(id: id)
            guard context.isCurrentSession(gen) else { return }
            context.markLocalMutation()
            lists.removeAll { removedIds.contains($0.id) }
            await refreshListsTagsOutcomes()
            guard context.isCurrentSession(gen) else { return }
            await refreshTaskCounts()
            guard context.isCurrentSession(gen) else { return }
            if !selectedListId.hasPrefix("smart:") && !lists.contains(where: { $0.id == selectedListId }) {
                selectedListId = SmartListId.today.rawValue
                await loadTasks(listId: SmartListId.today.rawValue, reset: true)
            }
            guard context.isCurrentSession(gen) else { return }
            context.showToast("已删除清单")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func createTag(name: String) async -> VitalTag? {
        guard let api = context.api else { return nil }
        let gen = context.sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = tags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        do {
            let created = try await api.createTag(name: trimmed)
            guard context.isCurrentSession(gen) else { return nil }
            tags.append(created)
            return created
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    // MARK: - Task Loading, Selection & Deep Links

    func loadTasks(listId: String, reset: Bool, preserveTaskId: String? = nil, silentError: Bool = false) async {
        guard let api = context.api else { return }
        let sGen = context.sessionGeneration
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
        if !reset { loadingMoreTasks = true }
        defer {
            if tasksGeneration == tGen {
                loadingTasks = false
                loadingMoreTasks = false
            }
        }
        do {
            let col = try await api.listTasks(listId: listId, cursor: reset ? nil : tasksNextCursor, limit: 50)
            guard context.isCurrentSession(sGen), tasksGeneration == tGen else { return }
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
            if !silentError && context.isCurrentSession(sGen) && tasksGeneration == tGen {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    /// Deep-links reliably to any task (even completed, subtask, or beyond page 1).
    func openTaskDeepLink(listId: String?, taskId: String) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        deepLinkGeneration += 1
        let dGen = deepLinkGeneration
        var targetList = listId
        var fetchedTask: VitalTask?
        var fetchError: Error?
        if targetList == nil || targetList?.hasPrefix("smart:") == true {
            do {
                let fresh = try await api.getTask(id: taskId)
                guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
                fetchedTask = fresh
                if fresh.deletedAt != nil {
                    onRemoveResolvedEntityTitle?("task", taskId, true)
                    context.showToast("任务不存在或已被删除", isError: true)
                    return
                }
                if targetList == nil || (targetList == SmartListId.today.rawValue && !taskMatchesToday(fresh, todayKey: VitalDate.ymd(Date(), timeZone: context.userTimeZone))) {
                    targetList = fresh.listId
                }
            } catch {
                guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
                fetchError = error
                if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                    onRemoveResolvedEntityTitle?("task", taskId, true)
                    context.showToast("任务不存在或已被删除", isError: true)
                    return
                }
            }
        }
        guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
        let resolvedList = targetList ?? SmartListId.today.rawValue
        selectedTaskId = taskId
        await loadTasks(listId: resolvedList, reset: true, preserveTaskId: taskId)
        guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
        if !tasks.contains(where: { $0.id == taskId }) {
            let ensureTask: VitalTask?
            if let fetchedTask {
                ensureTask = fetchedTask
            } else if fetchError == nil {
                do {
                    ensureTask = try await api.getTask(id: taskId)
                } catch {
                    guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
                    if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                        onRemoveResolvedEntityTitle?("task", taskId, true)
                        context.showToast("任务不存在或已被删除", isError: true)
                    } else if case VitalError.network = error {
                        context.showToast(error.localizedDescription, isError: true)
                    } else {
                        context.showToast("任务不存在或已被删除", isError: true)
                    }
                    return
                }
            } else {
                ensureTask = nil
            }
            guard context.isCurrentSession(gen), deepLinkGeneration == dGen else { return }
            guard let ensureTask else {
                if let fetchError {
                    if case VitalError.network = fetchError {
                        context.showToast(fetchError.localizedDescription, isError: true)
                    } else {
                        context.showToast("任务不存在或已被删除", isError: true)
                    }
                }
                return
            }
            if ensureTask.deletedAt != nil {
                onRemoveResolvedEntityTitle?("task", taskId, true)
                context.showToast("任务不存在或已被删除", isError: true)
                return
            }
            tasks.removeAll { $0.id == ensureTask.id }
            tasks.insert(ensureTask, at: 0)
            selectedTaskId = ensureTask.id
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

    /// Loads dateless/unlisted subtasks of a parent task (works in smart lists, after parent restore, and inside Today's drawer).
    func loadSubtasksForParent(_ parent: VitalTask, force: Bool = false, intoTodayInspector: Bool = false) async {
        guard let api = context.api, parent.parentId == nil, (intoTodayInspector || force || selectedListId.hasPrefix("smart:")) else { return }
        let gen = context.sessionGeneration
        let tGen = tasksGeneration
        let listSnapshot = selectedListId
        loadingSubtasks = true
        defer {
            if context.isCurrentSession(gen) { loadingSubtasks = false }
        }

        var fetchedChildren: [VitalTask] = []
        var allChildIds = Set<String>()
        var cursor: String? = nil
        var pages = 0
        var fetchedAnyPage = false
        var completedFullScan = false

        while pages < 3 {
            pages += 1
            guard let col = try? await api.listTasks(listId: parent.listId, cursor: cursor, limit: 100),
                  context.isCurrentSession(gen) else {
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
        guard context.isCurrentSession(gen), fetchedAnyPage else { return }

        if intoTodayInspector {
            onSyncInspectorSubtasks?(parent.id, fetchedChildren, allChildIds, completedFullScan)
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

    // MARK: - Task Creation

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
        guard let api = context.api else { return .failed }
        let gen = context.sessionGeneration
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failed }
        var resolvedList = (listId?.hasPrefix("smart:") == false ? listId : nil) ?? defaultInboxListUUID()
        if resolvedList == nil && !useAI && context.online {
            await refreshListsTagsOutcomes()
            guard context.isCurrentSession(gen) else { return .failed }
            resolvedList = defaultInboxListUUID()
        }

        let timezone = context.session?.user.timezone ?? TimeZone.current.identifier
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
                context.showToast("请先同步清单后再新建任务", isError: true)
                return .failed
            }
            guard context.isCurrentSession(gen) else { return .failed }
            context.markLocalMutation()
            let belongs = belongsToSelectedList(created)
            let isChildOfVisibleParent = (parentId != nil && tasks.contains(where: { $0.id == parentId }))
            if belongs || isChildOfVisibleParent {
                tasks.removeAll { $0.id == created.id }
                tasks.insert(created, at: 0)
            }
            if let parentId, onIsInspectorTrackingTask?(parentId) == true {
                onSyncInspectorTaskIfTracked?(created)
            }
            onMergeTodayTasksInPlace?([created])
            if parentId == nil && belongsToSelectedList(created) { selectTask(created.id) }
            await refreshTaskCounts()
            guard context.isCurrentSession(gen) else { return .failed }
            if isScheduleSectionActive?() == true {
                await onRefreshSchedule?()
                guard context.isCurrentSession(gen) else { return .failed }
            }
            if taskMatchesToday(created, todayKey: VitalDate.ymd(Date(), timeZone: context.userTimeZone)) {
                await onRefreshTodaySchedule?()
                guard context.isCurrentSession(gen) else { return .failed }
            }
            context.showToast("已创建任务「\(created.title)」")
            return .created(created)
        } catch VitalError.network {
            guard context.isCurrentSession(gen) else { return .failed }
            if let intent {
                guard context.offlineWrites.enqueue(intent) else { return .failed }
                context.showToast("当前离线，任务已入队，联网后自动提交")
                return .queuedOffline
            } else {
                context.showToast("当前网络不可用，无法使用 AI 解析新建", isError: true)
                return .failed
            }
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return .failed
        }
    }

    // MARK: - Task Completion, Recurrence Eviction & Undo

    /// Optimistically flips completion state immediately and rolls back on failure (queues on network outage).
    func toggleTaskCompletion(_ task: VitalTask) async {
        guard let api = context.api else { return }
        guard !inFlightTaskIds.contains(task.id) else { return }
        let gen = context.sessionGeneration
        inFlightTaskIds.insert(task.id)
        defer { if context.isCurrentSession(gen) { inFlightTaskIds.remove(task.id) } }

        if task.status == .canceled {
            let reopened = await updateTask(
                task,
                patch: TaskPatch(status: .value(.todo)),
                enforceVersion: true,
                silentToast: true,
                showErrorToast: true,
                draftMode: .mergeExternalPatch
            )
            if reopened != nil {
                if task.habitId != nil {
                    await onRefreshHabits?()
                }
                context.showToast("已重新打开任务")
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
        onMergeTodayTasksInPlace?([optimistic])
        adjustTodayCountOptimistically(delta: wasDone ? 1 : -1, task: task)

        do {
            if wasDone {
                let restored: VitalTask
                if let completionId = task.completionId {
                    restored = try await api.uncompleteTask(id: task.id, completionId: completionId)
                } else {
                    restored = try await api.updateTask(id: task.id, patch: TaskPatch(status: .value(.todo)))
                }
                guard context.isCurrentSession(gen) else { return }
                context.markLocalMutation()
                syncDraftWithExternalMutation(
                    previousUpdatedAt: task.updatedAt,
                    updated: restored,
                    changedFields: Self.externalChangedFields(before: task, after: restored, explicit: ["status"])
                )
                mergeTasks([restored])
                onSyncInspectorTaskIfTracked?(restored)
                onMergeTodayTasksInPlace?([restored])
                context.showToast("已重新打开任务")
            } else {
                let res = try await api.completeTask(id: task.id, idempotencyKey: operation.idempotencyKey)
                guard context.isCurrentSession(gen) else { return }
                context.markLocalMutation()
                syncDraftWithExternalMutation(
                    previousUpdatedAt: task.updatedAt,
                    updated: res.task,
                    changedFields: Self.externalChangedFields(before: task, after: res.task, explicit: ["status"])
                )
                // Recurring tasks roll forward (`status: .todo` with future `dueAt`) — evict from Today / smart:today cleanly.
                let todayKey = VitalDate.ymd(Date(), timeZone: context.userTimeZone)
                if res.task.status == .todo && !taskMatchesToday(res.task, todayKey: todayKey) {
                    evictRolledForwardTask(res.task)
                } else {
                    replaceTaskLocally(res.task)
                    onMergeTodayTasksInPlace?([res.task])
                }
                lastUndo = .completeTask(
                    taskId: task.id,
                    completionId: res.undo.completionId,
                    title: task.title,
                    completedUpdatedAt: res.task.updatedAt
                )
                context.showToast("已完成「\(task.title)」", actionLabel: "撤销") { [weak self] in
                    Task { _ = await self?.undoLastAction() }
                }
            }
            await refreshTaskCounts()
            if task.habitId != nil {
                await onRefreshHabits?()
            }
            if isScheduleSectionActive?() == true {
                await onRefreshSchedule?()
            } else {
                await onRefreshTodaySchedule?()
            }
        } catch VitalError.network {
            guard context.isCurrentSession(gen) else { return }
            guard context.offlineWrites.enqueue(operation) else {
                replaceTaskLocally(task)
                onMergeTodayTasksInPlace?([task])
                adjustTodayCountOptimistically(delta: wasDone ? -1 : 1, task: task)
                return
            }
            context.showToast("网络离线，状态已暂存，联网后自动同步")
        } catch {
            guard context.isCurrentSession(gen) else { return }
            // Rollback optimistic change on server rejection
            replaceTaskLocally(task)
            onMergeTodayTasksInPlace?([task])
            adjustTodayCountOptimistically(delta: wasDone ? -1 : 1, task: task)
            context.showToast(error.localizedDescription, isError: true)
        }
    }

    func evictRolledForwardTask(_ rolled: VitalTask) {
        if rolled.id == selectedTaskId && taskDrafts[rolled.id] != nil {
            pinnedInPlaceTaskId = rolled.id
            if let idx = tasks.firstIndex(where: { $0.id == rolled.id }) {
                tasks[idx] = rolled
            }
            onSyncInspectorTaskIfTracked?(rolled)
            onMergeTodayTasksInPlace?([rolled])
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
        onMergeTodayTasksInPlace?([rolled])
    }

    private func adjustTodayCountOptimistically(delta: Int, task: VitalTask) {
        guard taskMatchesToday(task, todayKey: VitalDate.ymd(Date(), timeZone: context.userTimeZone)) else { return }
        let current = taskCounts[SmartListId.today.rawValue] ?? context.widget.todayRemainingCount
        let next = max(0, current + delta)
        taskCounts[SmartListId.today.rawValue] = next
        onSyncWidgetAndBadge?()
    }

    func undoLastAction() async -> Bool {
        guard !isUndoing else { return false }
        guard let api = context.api, let entry = undoStack.last else { return false }
        let gen = context.sessionGeneration
        isUndoing = true
        defer {
            if context.isCurrentSession(gen) {
                isUndoing = false
            }
        }
        switch entry.action {
        case .completeTask(let taskId, let completionId, let title, let completedUpdatedAt):
            let before = tasks.first(where: { $0.id == taskId })
                ?? lookupTodayTask?(taskId)
                ?? lookupTodayCompletedTask?(taskId)
            do {
                let restored = try await api.uncompleteTask(id: taskId, completionId: completionId)
                guard context.isCurrentSession(gen) else { return false }
                undoStack.removeAll { $0.id == entry.id }
                context.markLocalMutation()
                syncDraftWithExternalMutation(
                    previousUpdatedAt: before?.updatedAt ?? completedUpdatedAt,
                    updated: restored,
                    changedFields: Self.externalChangedFields(before: before, after: restored, explicit: ["status"])
                )
                replaceTaskLocally(restored)
                onMergeTodayTasksInPlace?([restored])
                if belongsToSelectedList(restored) && !tasks.contains(where: { $0.id == restored.id }) {
                    tasks.insert(restored, at: 0)
                }
                await refreshTaskCounts()
                if restored.habitId != nil {
                    await onRefreshHabits?()
                }
                if isScheduleSectionActive?() == true {
                    await onRefreshSchedule?()
                } else {
                    await onRefreshTodaySchedule?()
                }
                context.showToast("已撤销完成「\(title)」")
                return true
            } catch {
                if context.isCurrentSession(gen) {
                    context.showToast(error.localizedDescription, isError: true)
                }
                return false
            }
        case .deleteTask(let taskId, _):
            let ok = await restoreDeletedTask(id: taskId)
            guard context.isCurrentSession(gen) else { return false }
            if ok {
                undoStack.removeAll { $0.id == entry.id }
            }
            return ok
        }
    }

    // MARK: - Task Drag-and-Drop & Schedule Rescheduling

    /// Shared drop handler for dragging a task row onto any sidebar list or smart list in `TodosView`.
    func handleTaskDrop(taskId: String, ontoListId targetListId: String) async {
        guard let task = cachedTask(id: taskId) else { return }
        let isDateSmartList = targetListId == SmartListId.today.rawValue
            || targetListId == SmartListId.upcoming.rawValue
            || targetListId == SmartListId.someday.rawValue
        let isListMoveTarget = !targetListId.hasPrefix("smart:") || targetListId == SmartListId.inbox.rawValue

        if task.habitId != nil && (isDateSmartList || isListMoveTarget) {
            context.showToast("习惯实例请前往习惯页管理", isError: true)
            return
        }
        if task.calendarKey != nil && isDateSmartList {
            context.showToast("系统日历镜像的时间由系统日历同步，无法在此改期", isError: true)
            return
        }
        if task.parentId != nil && isListMoveTarget {
            context.showToast("子任务需随所属父任务移动清单", isError: true)
            return
        }
        if isDateSmartList && (task.status == .done || task.status == .canceled) {
            context.showToast("已完成或已取消的任务请先重新打开再排期", isError: true)
            return
        }

        switch targetListId {
        case SmartListId.today.rawValue:
            let fields = TaskSchedule.rescheduleFields(for: task, targetDay: Date(), timeZone: context.userTimeZone)
            if await updateTask(task, fields: fields, silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                context.showToast("已将「\(task.title)」安排到今天")
            }
        case SmartListId.inbox.rawValue:
            guard let inboxId = defaultInboxListUUID(), task.listId != inboxId else { return }
            if await updateTask(task, patch: TaskPatch(listId: .value(inboxId)), silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                context.showToast("已将「\(task.title)」移至「收集清单」")
            }
        case SmartListId.someday.rawValue:
            let clearFields = TaskSchedule.clearDueFields(for: task)
            if await updateTask(task, fields: clearFields, silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                context.showToast("已清除「\(task.title)」的日期")
            }
        case SmartListId.done.rawValue:
            guard task.status == .todo || task.status == .doing else { return }
            await toggleTaskCompletion(task)
        case SmartListId.upcoming.rawValue:
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = context.userTimeZone
            let tmr = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
            let fields = TaskSchedule.rescheduleFields(for: task, targetDay: tmr, timeZone: context.userTimeZone)
            if await updateTask(task, fields: fields, silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                context.showToast("已将「\(task.title)」安排到明天")
            }
        default:
            guard !targetListId.hasPrefix("smart:"), task.listId != targetListId else { return }
            let listName = lists.first(where: { $0.id == targetListId })?.name ?? "目标清单"
            if await updateTask(task, patch: TaskPatch(listId: .value(targetListId)), silentToast: true, showErrorToast: true, draftMode: .mergeExternalPatch) != nil {
                context.showToast("已将「\(task.title)」移至「\(listName)」")
            }
        }
    }

    func moveTask(taskId: String, ontoListId targetListId: String) async {
        await handleTaskDrop(taskId: taskId, ontoListId: targetListId)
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

    // MARK: - AI Draft & Agent Proposals

    func fetchTaskAgentProposals(task: VitalTask) async -> TaskAgentProposals {
        guard let api = context.api else { return TaskAgentProposals() }
        let gen = context.sessionGeneration
        let canDraft = (task.delegable == true) && (task.status == .todo || task.status == .doing)
        async let draftResp: TaskDraftTrigger? = canDraft ? (try? await api.getTaskDraft(id: task.id)) : nil
        async let actionsResp: [AgentAction] = (try? await api.listAgentActions(targetType: "task", targetId: task.id, feedback: "pending")) ?? []
        let (draftTrigger, actions) = await (draftResp, actionsResp)
        guard context.isCurrentSession(gen) else { return TaskAgentProposals() }
        let decompose = (task.parentId == nil) ? actions.first(where: { $0.actionType == "task.decompose" }) : nil
        let draftAction = canDraft ? (draftTrigger?.action ?? actions.first(where: { $0.actionType == "task.draft" })) : nil
        let status = draftTrigger?.status ?? (draftAction != nil ? "pending" : "idle")
        let proposals = TaskAgentProposals(draftStatus: status, draftAction: draftAction, decomposeAction: decompose)
        if taskAgentProposals[task.id] != proposals {
            taskAgentProposals[task.id] = proposals
        }
        return proposals
    }

    func triggerTaskDraft(taskId: String) async -> TaskDraftTrigger? {
        guard let api = context.api else { return nil }
        let gen = context.sessionGeneration
        do {
            let result = try await api.requestTaskDraft(id: taskId)
            guard context.isCurrentSession(gen) else { return nil }
            if result.status == "queued" {
                context.showToast("已交由 AI 起草执行计划…")
            }
            return result
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func settleAgentAction(_ action: AgentAction, task: VitalTask, feedback: String) async -> VitalTask? {
        guard let api = context.api else { return nil }
        let gen = context.sessionGeneration
        do {
            try await api.sendAgentActionFeedback(id: action.id, feedback: feedback)
            guard context.isCurrentSession(gen) else { return nil }
            if feedback == "accepted" {
                context.markLocalMutation()
                let fresh = try? await api.getTask(id: task.id)
                guard context.isCurrentSession(gen) else { return nil }
                if let fresh {
                    replaceTaskLocally(fresh)
                    onMergeTodayTasksInPlace?([fresh])
                    await loadSubtasksForParent(
                        fresh,
                        force: true,
                        intoTodayInspector: onIsInspectorTrackingTask?(fresh.id) == true
                    )
                }
                await refreshTaskCounts()
                context.showToast(action.actionType == "task.decompose" ? "已采纳并生成子任务" : "已将 AI 计划采纳到任务")
                return fresh
            } else {
                context.showToast("已忽略 AI 建议")
                return nil
            }
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    // MARK: - Task Updates, Detached Flushes & External Patch Sync

    func updateTask(
        _ task: VitalTask,
        patch: TaskPatch,
        enforceVersion: Bool = true,
        expectedUpdatedAt: String? = nil,
        silentToast: Bool = false,
        showErrorToast: Bool? = nil,
        draftMode: TaskDraftSyncMode = .clear,
        keepSelectedInPlace: Bool = false
    ) async -> VitalTask? {
        guard let api = context.api else { return nil }
        let gen = context.sessionGeneration
        guard !patch.isEmpty else { return task }
        var payload = patch
        let versionToSend: String? = enforceVersion ? (expectedUpdatedAt ?? task.updatedAt) : nil
        payload.expectedUpdatedAt = versionToSend
        if draftMode != .mergeExternalPatch && taskConflictByTaskId[task.id] != nil {
            taskConflictByTaskId.removeValue(forKey: task.id)
        }
        let explicitKeys = Self.changedKeys(in: patch)
        do {
            let updated = try await api.updateTask(id: task.id, patch: payload, expectedUpdatedAt: versionToSend)
            guard context.isCurrentSession(gen) else { return nil }
            context.markLocalMutation()
            switch draftMode {
            case .clear:
                clearTaskDraft(taskId: task.id)
            case .preserveEditorManaged:
                break
            case .mergeExternalPatch:
                syncDraftWithExternalMutation(
                    previousUpdatedAt: expectedUpdatedAt ?? task.updatedAt,
                    updated: updated,
                    changedFields: Self.externalChangedFields(before: task, after: updated, explicit: explicitKeys)
                )
            }
            // Re-evaluate list membership when listId or schedule fields change.
            // During active auto-save (`keepSelectedInPlace == true`), keep the currently edited task
            // in place and pin it against WS self-echo eviction until the user switches away.
            let membershipAffected = patch.listId.isChanged
                || patch.dueAt.isChanged
                || patch.dueYmd.isChanged
                || patch.startAt.isChanged
                || patch.status.isChanged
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
            onMergeTodayTasksInPlace?([updated])
            if membershipAffected {
                await refreshTaskCounts()
            }
            if isScheduleSectionActive?() == true {
                await onRefreshSchedule?()
            } else if membershipAffected {
                await onRefreshTodaySchedule?()
            }
            guard context.isCurrentSession(gen) else { return nil }
            if !silentToast {
                context.showToast("任务已保存")
            }
            return updated
        } catch VitalError.conflict(let msg) {
            if context.isCurrentSession(gen) {
                taskConflictByTaskId[task.id] = msg
                context.showToast("任务已在其他设备更新，请刷新或覆盖保存", isError: true)
                context.notifyDraftsClearedIfWindowHidden()
            }
            return nil
        } catch {
            if context.isCurrentSession(gen) {
                // Always surface real validation/server errors even on auto-save so user isn't left with silent 400s
                if showErrorToast ?? (!silentToast || context.isValidationError(error)) {
                    context.showToast(error.localizedDescription, isError: true)
                }
            }
            return nil
        }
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
        guard !fields.isEmpty else { return task }
        let patch = TaskPatch(from: fields)
        return await updateTask(
            task,
            patch: patch,
            enforceVersion: enforceVersion,
            expectedUpdatedAt: expectedUpdatedAt,
            silentToast: silentToast,
            showErrorToast: showErrorToast,
            draftMode: draftMode,
            keepSelectedInPlace: keepSelectedInPlace
        )
    }

    func flushDetachedTaskEdit(
        taskId: String,
        baseline: VitalTask,
        fields: [String: Any],
        expectedUpdatedAt: String,
        snapshotSavedAt: Date
    ) {
        let patch = TaskPatch(from: fields)
        guard !patch.isEmpty else { return }
        let previous = inFlightDetachedFlushes[taskId]
        let gen = context.sessionGeneration
        let work = Task<Void, Never> { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.context.isCurrentSession(gen) else { return }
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
                patch: patch,
                enforceVersion: true,
                expectedUpdatedAt: sendVersion,
                silentToast: true,
                showErrorToast: false,
                draftMode: .preserveEditorManaged,
                keepSelectedInPlace: false
            )
            guard self.context.isCurrentSession(gen) else { return }
            if let updated {
                if let existingDraft = self.latestTaskDraft(taskId: taskId) {
                    if existingDraft.savedAt == snapshotSavedAt {
                        self.clearTaskDraft(taskId: taskId)
                    } else if existingDraft.baseUpdatedAt == sendVersion {
                        var rebased = existingDraft
                        rebased.baseUpdatedAt = updated.updatedAt
                        if let session = self.context.session {
                            self.context.accountStore.saveTaskDraft(rebased, origin: session.origin, userId: session.user.id, immediate: true)
                        }
                        self.taskDrafts[taskId] = rebased
                    }
                }
                if self.isActivelyEditedTaskProvider?(taskId) == true {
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

    private static func changedKeys(in patch: TaskPatch) -> Set<String> {
        var keys: Set<String> = []
        if patch.title.isChanged { keys.insert("title") }
        if patch.notes.isChanged { keys.insert("notes") }
        if patch.listId.isChanged { keys.insert("listId") }
        if patch.parentId.isChanged { keys.insert("parentId") }
        if patch.status.isChanged { keys.insert("status") }
        if patch.priority.isChanged { keys.insert("priority") }
        if patch.pinned.isChanged { keys.insert("pinned") }
        if patch.estimateMinutes.isChanged { keys.insert("estimateMinutes") }
        if patch.dueAt.isChanged { keys.insert("dueAt") }
        if patch.dueYmd.isChanged { keys.insert("dueYmd") }
        if patch.startAt.isChanged { keys.insert("startAt") }
        if patch.isAllDay.isChanged { keys.insert("isAllDay") }
        if patch.timezone.isChanged { keys.insert("timezone") }
        if patch.recurrence.isChanged { keys.insert("recurrence") }
        if patch.recurrenceKind.isChanged { keys.insert("recurrenceKind") }
        if patch.reminderMode.isChanged { keys.insert("reminderMode") }
        if patch.reminderOffsetMinutes.isChanged { keys.insert("reminderOffsetMinutes") }
        if patch.reminderAt.isChanged { keys.insert("reminderAt") }
        if patch.delegable.isChanged { keys.insert("delegable") }
        if patch.agentScheduled.isChanged { keys.insert("agentScheduled") }
        if patch.isMilestone.isChanged { keys.insert("isMilestone") }
        if patch.tagIds.isChanged { keys.insert("tagIds") }
        if patch.outcomeId.isChanged { keys.insert("outcomeId") }
        if patch.sortOrder.isChanged { keys.insert("sortOrder") }
        return keys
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
                        draft.dueAtISO = VitalDate.ymd(parsed, timeZone: context.userTimeZone)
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
            if let session = context.session {
                context.accountStore.saveTaskDraft(draft, origin: session.origin, userId: session.user.id, immediate: true)
            }
            taskDrafts[updated.id] = draft
        }
        if isActivelyEditedTaskProvider?(updated.id) == true {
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

    // MARK: - Alert Presence, Single Reload, Delete & Restore

    func checkTaskPresence(id: String) async -> TaskPresence {
        if let local = cachedTask(id: id) {
            return (local.deletedAt == nil && (local.status == .todo || local.status == .doing))
                ? .open
                : .closedOrDeleted
        }
        guard let api = context.api else { return .unavailable }
        let gen = context.sessionGeneration
        do {
            let fresh = try await api.getTask(id: id)
            guard context.isCurrentSession(gen) else { return .unavailable }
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
        guard context.isAuthenticated else { return }
        let gen = context.sessionGeneration
        if let local = cachedTask(id: taskId) {
            if local.deletedAt == nil && (local.status == .todo || local.status == .doing) {
                await toggleTaskCompletion(local)
            }
            return
        }
        if !context.online {
            let op = OfflineOperation(kind: .completeTask, targetId: taskId, label: nil)
            if context.offlineWrites.enqueue(op) {
                context.showToast("网络离线，完成操作已暂存，联网后自动同步")
            }
            return
        }
        guard let api = context.api else { return }
        do {
            let fetched = try await api.getTask(id: taskId)
            guard context.isCurrentSession(gen) else { return }
            if fetched.deletedAt == nil && (fetched.status == .todo || fetched.status == .doing) {
                await toggleTaskCompletion(fetched)
            }
        } catch VitalError.network {
            guard context.isCurrentSession(gen) else { return }
            let op = OfflineOperation(kind: .completeTask, targetId: taskId, label: nil)
            if context.offlineWrites.enqueue(op) {
                context.showToast("网络离线，完成操作已暂存，联网后自动同步")
            }
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast("无法完成该任务：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func fetchTaskReadOnly(id: String) async -> VitalTask? {
        guard let api = context.api else { return nil }
        let gen = context.sessionGeneration
        guard let fresh = try? await api.getTask(id: id), context.isCurrentSession(gen) else { return nil }
        return fresh
    }

    func reloadSingleTask(id: String) async -> VitalTask? {
        guard let api = context.api else { return nil }
        let gen = context.sessionGeneration
        do {
            let fresh = try await api.getTask(id: id)
            guard context.isCurrentSession(gen) else { return nil }
            replaceTaskLocally(fresh)
            onMergeTodayTasksInPlace?([fresh])
            taskConflictByTaskId.removeValue(forKey: id)
            clearTaskDraft(taskId: id)
            externalTaskPatches.removeValue(forKey: id)
            return fresh
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func deleteTask(_ task: VitalTask) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        do {
            try await api.deleteTask(id: task.id)
            guard context.isCurrentSession(gen) else { return }
            context.markLocalMutation()
            // Server cascades soft-delete to all subtasks (`parentId == task.id`); purge them locally across all caches so they never resurrect as ghost items.
            let allKnownTasks: [VitalTask] = tasks + (allTodayAndInspectorTasks?() ?? [])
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
            onRemoveInspectorTasks?(removedIds, task.parentId)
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
                if taskAgentProposals[rid] != nil {
                    taskAgentProposals.removeValue(forKey: rid)
                }
                inFlightDetachedFlushes.removeValue(forKey: rid)?.cancel()
                onRemoveResolvedEntityTitle?("task", rid, true)
            }
            onPruneTodayDeletedTasks?(removedIds)
            await refreshTaskCounts()
            if task.habitId != nil {
                await onRefreshHabits?()
            }
            if isScheduleSectionActive?() == true {
                await onRefreshSchedule?()
            } else {
                await onRefreshTodaySchedule?()
            }
            lastUndo = .deleteTask(taskId: task.id, title: task.title)
            context.showToast("已删除「\(task.title)」", actionLabel: "撤销") { [weak self] in
                Task { _ = await self?.undoLastAction() }
            }
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    @discardableResult
    func restoreDeletedTask(id: String) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        do {
            let restored = try await api.restoreTask(id: id)
            guard context.isCurrentSession(gen) else { return false }
            context.markLocalMutation()
            onClearMissingEntityTitle?("task", restored.id)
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
            onMergeTodayTasksInPlace?([restored])
            await refreshTaskCounts()
            if restored.habitId != nil {
                await onRefreshHabits?()
            }
            if isScheduleSectionActive?() == true {
                await onRefreshSchedule?()
            } else {
                await onRefreshTodaySchedule?()
            }
            context.showToast("已恢复任务「\(restored.title)」")
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    // MARK: - Task Draft Persistence

    func latestTaskDraft(taskId: String) -> TaskDraft? {
        guard let session = context.session else { return taskDrafts[taskId] }
        return context.accountStore.loadTaskDrafts(origin: session.origin, userId: session.user.id)[taskId] ?? taskDrafts[taskId]
    }

    func saveTaskDraft(_ draft: TaskDraft, immediate: Bool = false) {
        guard let session = context.session else { return }
        context.accountStore.saveTaskDraft(draft, origin: session.origin, userId: session.user.id, immediate: immediate)
        // Only publish to SwiftUI when transitioning clean -> dirty (avoids full-tree re-renders on every keystroke).
        if taskDrafts[draft.taskId] == nil {
            taskDrafts[draft.taskId] = draft
        }
    }

    func clearTaskDraft(taskId: String) {
        if taskDrafts[taskId] != nil {
            taskDrafts.removeValue(forKey: taskId)
        }
        if let session = context.session {
            context.accountStore.removeTaskDraft(taskId: taskId, origin: session.origin, userId: session.user.id)
        }
        context.notifyDraftsClearedIfWindowHidden()
    }

    // MARK: - Local Replacement & Incremental Sync Merge

    func replaceTaskLocally(_ updated: VitalTask) {
        onSyncResolvedEntityTitle?(
            "task",
            updated.id,
            updated.title,
            ReportTaskEmbed(id: updated.id, title: updated.title, status: updated.status, deletedAt: updated.deletedAt)
        )
        if let idx = tasks.firstIndex(where: { $0.id == updated.id }), tasks[idx] != updated {
            tasks[idx] = updated
        }
        onSyncInspectorTaskIfTracked?(updated)
        onReplaceTodayTaskInPlace?(updated)
    }

    func mergeTasks(_ incoming: [VitalTask]) {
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
                taskAgentProposals.removeValue(forKey: item.id)
                inFlightDetachedFlushes.removeValue(forKey: item.id)?.cancel()
                onRemoveResolvedEntityTitle?("task", item.id, true)
                deletedIds.insert(item.id)
                evictedIds.insert(item.id)
                continue
            }
            onSyncResolvedEntityTitle?(
                "task",
                item.id,
                item.title,
                ReportTaskEmbed(id: item.id, title: item.title, status: item.status, deletedAt: nil)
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
                        taskAgentProposals.removeValue(forKey: child.id)
                        inFlightDetachedFlushes.removeValue(forKey: child.id)?.cancel()
                        onRemoveResolvedEntityTitle?("task", child.id, true)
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

    // MARK: - Lifecycle Cleanup

    func trimMemory(hasAnyUnsavedWork: Bool) {
        visibleOrderedTaskIds = []
        if !taskAgentProposals.isEmpty {
            taskAgentProposals = [:]
        }
        if !hasAnyUnsavedWork, selectedListId != SmartListId.today.rawValue {
            tasks = []
            tasksNextCursor = nil
        }
    }

    func clearForSignOut() {
        tasksGeneration += 1
        deepLinkGeneration += 1
        undoStack.removeAll()
        isUndoing = false
        visibleOrderedTaskIds = []
        inFlightTaskIds.removeAll()
        inFlightScheduleShiftIds.removeAll()
        for work in inFlightDetachedFlushes.values { work.cancel() }
        inFlightDetachedFlushes.removeAll()
        pinnedInPlaceTaskId = nil
        if !taskConflictByTaskId.isEmpty { taskConflictByTaskId = [:] }
        if !externalTaskPatches.isEmpty { externalTaskPatches = [:] }
        if !taskAgentProposals.isEmpty { taskAgentProposals = [:] }
        selectedListId = SmartListId.today.rawValue
        selectedTagId = nil
        loadingTasks = false
        loadingMoreTasks = false
        loadingSubtasks = false
        lists = []
        tags = []
        outcomes = []
        taskCounts = [:]
        tasks = []
        tasksNextCursor = nil
        selectedTaskId = nil
        taskDrafts = [:]
    }
}
