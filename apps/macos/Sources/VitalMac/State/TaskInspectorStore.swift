import Foundation
import Observation

/// Independently-observable floating task inspector drawer state and bounded hot cache.
@MainActor
@Observable
final class TaskInspectorStore {
    @ObservationIgnored private let context: SessionContext

    /// Hot in-place floating inspector drawer state shared across Today, Schedule, Inbox, and Reports.
    var todayInspectorTaskId: String? = nil
    var inspectorSection: AppSection? = nil
    var todayInspectorTasks: [String: VitalTask] = [:]
    var loadingTodayInspectorTask: Bool = false

    /// Convenience alias for callers preferring section-agnostic naming.
    var loadingInspectorTask: Bool {
        get { loadingTodayInspectorTask }
        set { loadingTodayInspectorTask = newValue }
    }

    /// Mirrors visible task order per section for ↑/↓ keyboard stepping while the drawer is open.
    @ObservationIgnored var visibleTodayTaskIds: [String] = []
    @ObservationIgnored var visibleTodoTaskIds: [String] = []
    @ObservationIgnored var visibleScheduleTaskIds: [String] = []

    @ObservationIgnored private var inspectorLoadGeneration: Int = 0

    // MARK: - Cross-Store Hooks

    @ObservationIgnored var lookupCachedTask: ((String) -> VitalTask?)?
    @ObservationIgnored var hasTaskDraft: ((String) -> Bool)?
    @ObservationIgnored var onRemoveResolvedEntityTitle: ((String, String, Bool) -> Void)?

    private static let maxCachedInspectorTasks = 60

    init(context: SessionContext) {
        self.context = context
    }

    // MARK: - Queries

    func isInspectorOpen(in section: AppSection) -> Bool {
        todayInspectorTaskId != nil && inspectorSection == section
    }

    func inspectedTask(in section: AppSection) -> VitalTask? {
        guard inspectorSection == section else { return nil }
        return todayInspectorTaskId.flatMap { lookupCachedTask?($0) ?? todayInspectorTasks[$0] }
    }

    var inspectedTodayTask: VitalTask? {
        inspectedTask(in: .today)
    }

    func isTrackingTask(_ taskId: String) -> Bool {
        todayInspectorTaskId == taskId || todayInspectorTasks[taskId] != nil
    }

    // MARK: - Bounded Hot Cache

    func cacheInspectorTask(_ task: VitalTask, forceReplace: Bool = false) {
        if let existing = todayInspectorTasks[task.id] {
            if existing == task || (!forceReplace && task.updatedAt < existing.updatedAt) {
                return
            }
        }
        todayInspectorTasks[task.id] = task
        if todayInspectorTasks.count > Self.maxCachedInspectorTasks {
            let keepId = todayInspectorTaskId
            let keepParentId = keepId.flatMap { todayInspectorTasks[$0]?.parentId } ?? task.parentId
            todayInspectorTasks = todayInspectorTasks.filter { key, value in
                key == keepId
                    || key == task.id
                    || (keepParentId != nil && key == keepParentId)
                    || (keepId != nil && value.parentId == keepId)
                    || (hasTaskDraft?(key) == true)
            }
        }
    }

    func updateIfTracked(_ task: VitalTask) {
        if todayInspectorTasks[task.id] != nil
            || task.id == todayInspectorTaskId
            || (task.parentId != nil && (task.parentId == todayInspectorTaskId || todayInspectorTasks[task.parentId!] != nil)) {
            cacheInspectorTask(task, forceReplace: true)
        }
    }

    func replaceSubtasks(
        forParentId parentId: String,
        fetchedChildren: [VitalTask],
        allChildIds: Set<String>,
        completedFullScan: Bool
    ) {
        guard todayInspectorTaskId == parentId || todayInspectorTasks[parentId] != nil else { return }
        if completedFullScan {
            let staleIds = todayInspectorTasks.values
                .filter { $0.parentId == parentId && !allChildIds.contains($0.id) }
                .map(\.id)
            for staleId in staleIds {
                todayInspectorTasks.removeValue(forKey: staleId)
            }
        }
        for child in fetchedChildren {
            cacheInspectorTask(child, forceReplace: true)
        }
    }

    // MARK: - Open, Close & Step

    func openTaskInspector(task: VitalTask, in section: AppSection) {
        inspectorLoadGeneration += 1
        let freshest = lookupCachedTask?(task.id)
        let resolved = (freshest != nil && freshest!.updatedAt > task.updatedAt) ? freshest! : task
        inspectorSection = section
        if todayInspectorTaskId != resolved.id {
            todayInspectorTaskId = resolved.id
        }
        cacheInspectorTask(resolved)
        loadingTodayInspectorTask = false
    }

    func openTaskInspector(taskId: String, in section: AppSection) async {
        if let cached = lookupCachedTask?(taskId), cached.deletedAt == nil {
            openTaskInspector(task: cached, in: section)
            return
        }
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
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
            guard context.isCurrentSession(gen), inspectorLoadGeneration == loadGen else { return }
            if fresh.deletedAt != nil {
                if !hadExistingDrawer {
                    todayInspectorTaskId = previousTaskId
                    inspectorSection = previousSection
                }
                onRemoveResolvedEntityTitle?("task", taskId, true)
                context.showToast("任务不存在或已被删除", isError: true)
                return
            }
            cacheInspectorTask(fresh)
            inspectorSection = section
            todayInspectorTaskId = fresh.id
        } catch {
            guard context.isCurrentSession(gen), inspectorLoadGeneration == loadGen else { return }
            if !hadExistingDrawer {
                todayInspectorTaskId = previousTaskId
                inspectorSection = previousSection
            }
            if case VitalError.network = error {
                context.showToast(error.localizedDescription, isError: true)
            } else {
                if case let VitalError.server(status, _, _) = error, status == 404 || status == 410 {
                    onRemoveResolvedEntityTitle?("task", taskId, true)
                }
                context.showToast("任务不存在或已被删除", isError: true)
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

    func stepInspectorTask(delta: Int, in section: AppSection) {
        let orderedIds: [String]
        switch section {
        case .today: orderedIds = visibleTodayTaskIds
        case .todos: orderedIds = visibleTodoTaskIds
        case .schedule: orderedIds = visibleScheduleTaskIds
        default: orderedIds = []
        }
        guard !orderedIds.isEmpty else { return }
        guard let current = todayInspectorTaskId,
              let idx = orderedIds.firstIndex(of: current) else {
            if let first = orderedIds.first {
                Task { await openTaskInspector(taskId: first, in: section) }
            }
            return
        }
        let next = max(0, min(orderedIds.count - 1, idx + delta))
        let targetId = orderedIds[next]
        guard targetId != current else { return }
        if let cached = lookupCachedTask?(targetId) {
            openTaskInspector(task: cached, in: section)
        } else {
            Task { await openTaskInspector(taskId: targetId, in: section) }
        }
    }

    func selectAdjacentTodayTask(delta: Int) {
        stepInspectorTask(delta: delta, in: .today)
    }

    // MARK: - Sync & Deletion

    /// Keeps hot inspector cache synchronized across sync/WS updates, reschedules, completions, and soft-deletes.
    func syncIncomingTasks(_ incoming: [VitalTask]) {
        guard !todayInspectorTasks.isEmpty || todayInspectorTaskId != nil else { return }
        var deletedInspectorIds: Set<String> = []
        for item in incoming {
            if item.deletedAt != nil {
                if todayInspectorTasks[item.id] != nil {
                    todayInspectorTasks.removeValue(forKey: item.id)
                }
                deletedInspectorIds.insert(item.id)
            } else {
                updateIfTracked(item)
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

    func removeInspectorTasks(ids removedIds: Set<String>, fallbackParentId: String? = nil) {
        for rid in removedIds {
            if todayInspectorTasks[rid] != nil {
                todayInspectorTasks.removeValue(forKey: rid)
            }
        }
        if let insp = todayInspectorTaskId, removedIds.contains(insp) {
            if let pid = fallbackParentId, lookupCachedTask?(pid) != nil {
                todayInspectorTaskId = pid
            } else {
                todayInspectorTaskId = nil
            }
        }
    }

    // MARK: - Lifecycle Cleanup

    func trimMemory(hasAnyUnsavedWork: Bool) {
        visibleTodayTaskIds = []
        visibleTodoTaskIds = []
        visibleScheduleTaskIds = []
        if let insp = todayInspectorTaskId, hasTaskDraft?(insp) != true {
            todayInspectorTaskId = nil
            inspectorSection = nil
            loadingTodayInspectorTask = false
        }
        if !hasAnyUnsavedWork {
            todayInspectorTasks = [:]
        } else if !todayInspectorTasks.isEmpty {
            todayInspectorTasks = todayInspectorTasks.filter { hasTaskDraft?($0.key) == true }
        }
    }

    func clearForSignOut() {
        inspectorLoadGeneration += 1
        todayInspectorTaskId = nil
        inspectorSection = nil
        todayInspectorTasks = [:]
        loadingTodayInspectorTask = false
        visibleTodayTaskIds = []
        visibleTodoTaskIds = []
        visibleScheduleTaskIds = []
    }
}
