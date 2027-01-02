import Foundation

/// Pre-formatted row payload so list rows never re-parse `dueAt` ISO timestamps on unrelated refreshes.
struct TaskDisplayItem: Identifiable, Equatable {
    let task: VitalTask
    let dueLabel: VitalDate.DueLabel?

    var id: String { task.id }
}

struct TodayTaskBuckets: Equatable {
    let overdue: [TaskDisplayItem]
    let regular: [TaskDisplayItem]
    let done: [TaskDisplayItem]
    let orderedIds: [String]

    var openCount: Int { overdue.count + regular.count }

    /// Memoizes Today bucketing and due-label formatting per task revision, timezone, day,
    /// and exact next timed-task overdue boundary.
    final class Cache {
        private var hasValue = false
        private var tasksRevision: Int = -1
        private var completedRevision: Int = -1
        private var timeZone: TimeZone?
        private var dayKey: String = ""
        private var cachedAt: Date = .distantPast
        private var nextOverdueBoundary: Date?
        private var cached = TodayTaskBuckets(overdue: [], regular: [], done: [], orderedIds: [])
        private(set) var recomputeCount: Int = 0

        func buckets(
            dashboardTasks: [VitalTask],
            tasksRevision: Int,
            completedTasks: [VitalTask],
            completedRevision: Int,
            timeZone: TimeZone,
            dayKey: String,
            now: Date = Date()
        ) -> TodayTaskBuckets {
            let withinBoundary = nextOverdueBoundary.map { now <= $0 } ?? true
            if hasValue,
               self.tasksRevision == tasksRevision,
               self.completedRevision == completedRevision,
               self.timeZone == timeZone,
               self.dayKey == dayKey,
               now >= self.cachedAt,
               withinBoundary {
                return cached
            }
            let result = TodayTaskBuckets.computeWithBoundary(
                dashboardTasks: dashboardTasks,
                completedTasks: completedTasks,
                timeZone: timeZone,
                now: now
            )
            self.hasValue = true
            self.tasksRevision = tasksRevision
            self.completedRevision = completedRevision
            self.timeZone = timeZone
            self.dayKey = dayKey
            self.cachedAt = now
            self.nextOverdueBoundary = result.nextOverdueBoundary
            self.cached = result.buckets
            self.recomputeCount += 1
            return result.buckets
        }
    }

    static func compute(
        dashboardTasks: [VitalTask],
        completedTasks: [VitalTask],
        timeZone: TimeZone,
        now: Date = Date()
    ) -> TodayTaskBuckets {
        computeWithBoundary(
            dashboardTasks: dashboardTasks,
            completedTasks: completedTasks,
            timeZone: timeZone,
            now: now
        ).buckets
    }

    private static func computeWithBoundary(
        dashboardTasks: [VitalTask],
        completedTasks: [VitalTask],
        timeZone: TimeZone,
        now: Date
    ) -> (buckets: TodayTaskBuckets, nextOverdueBoundary: Date?) {
        // Exclude habit instances (`habitId != nil`) so habits live exclusively in the right-hand Today Habits card
        // and open task counts match server `pulse`/`taskTotal`.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let todayStart = cal.startOfDay(for: now)
        let todayKey = VitalDate.ymd(now, timeZone: timeZone)

        var overdue: [TaskDisplayItem] = []
        var regular: [TaskDisplayItem] = []
        var nextOverdueBoundary: Date?
        var doneMap: [String: VitalTask] = [:]
        doneMap.reserveCapacity(completedTasks.count)
        for task in completedTasks {
            guard task.habitId == nil && task.deletedAt == nil else { continue }
            guard let compAt = VitalDate.parseISO(task.completedAt) else { continue }
            if VitalDate.ymd(compAt, timeZone: timeZone) == todayKey {
                doneMap[task.id] = task
            }
        }

        for t in dashboardTasks where t.habitId == nil {
            switch t.status {
            case .done:
                doneMap[t.id] = t
            case .todo, .doing:
                if let dueDate = VitalDate.parseISO(t.dueAt) {
                    let label = VitalDate.relativeDueLabel(
                        date: dueDate,
                        isAllDay: t.isAllDay,
                        now: now,
                        calendar: cal,
                        todayStart: todayStart,
                        timeZone: timeZone
                    )
                    if !t.isAllDay && dueDate >= now {
                        if let existing = nextOverdueBoundary {
                            if dueDate < existing { nextOverdueBoundary = dueDate }
                        } else {
                            nextOverdueBoundary = dueDate
                        }
                    }
                    let item = TaskDisplayItem(task: t, dueLabel: label)
                    if label.overdue {
                        overdue.append(item)
                    } else {
                        regular.append(item)
                    }
                } else {
                    regular.append(TaskDisplayItem(task: t, dueLabel: nil))
                }
            case .canceled:
                break
            }
        }

        let sortedDone = doneMap.values
            .sorted {
                let lhsKey = $0.completedAt ?? $0.updatedAt
                let rhsKey = $1.completedAt ?? $1.updatedAt
                if lhsKey != rhsKey { return lhsKey > rhsKey }
                return $0.id < $1.id
            }
            .map { task -> TaskDisplayItem in
                let label = VitalDate.parseISO(task.dueAt).map {
                    VitalDate.relativeDueLabel(
                        date: $0,
                        isAllDay: task.isAllDay,
                        now: now,
                        calendar: cal,
                        todayStart: todayStart,
                        timeZone: timeZone
                    )
                }
                return TaskDisplayItem(task: task, dueLabel: label)
            }

        var orderedIds: [String] = []
        orderedIds.reserveCapacity(overdue.count + regular.count + sortedDone.count)
        orderedIds.append(contentsOf: overdue.map(\.id))
        orderedIds.append(contentsOf: regular.map(\.id))
        orderedIds.append(contentsOf: sortedDone.map(\.id))
        let buckets = TodayTaskBuckets(overdue: overdue, regular: regular, done: sortedDone, orderedIds: orderedIds)
        return (buckets, nextOverdueBoundary)
    }
}

struct TodosTaskGroups: Equatable {
    let doing: [TaskDisplayItem]
    let overdue: [TaskDisplayItem]
    let regular: [TaskDisplayItem]
    let closed: [TaskDisplayItem]
    let isEmpty: Bool

    func visibleIds(isDoneList: Bool, showCompleted: Bool) -> [String] {
        var ids: [String] = []
        let closedCount = (isDoneList || showCompleted) ? closed.count : 0
        ids.reserveCapacity(doing.count + overdue.count + regular.count + closedCount)
        ids.append(contentsOf: doing.map(\.id))
        ids.append(contentsOf: overdue.map(\.id))
        ids.append(contentsOf: regular.map(\.id))
        if isDoneList || showCompleted {
            ids.append(contentsOf: closed.map(\.id))
        }
        return ids
    }

    /// Memoizes Todos grouping, filtering, sorting, and due-label formatting per task revision,
    /// filter state, day, and exact next timed-task overdue boundary.
    final class Cache {
        private var hasValue = false
        private var tasksRevision: Int = -1
        private var filterText: String = ""
        private var sortByPriority: Bool = false
        private var timeZone: TimeZone?
        private var dayKey: String = ""
        private var cachedAt: Date = .distantPast
        private var nextOverdueBoundary: Date?
        private var cached = TodosTaskGroups(doing: [], overdue: [], regular: [], closed: [], isEmpty: true)
        private(set) var recomputeCount: Int = 0

        func groups(
            tasks: [VitalTask],
            tasksRevision: Int,
            filterText: String,
            sortByPriority: Bool,
            timeZone: TimeZone,
            dayKey: String,
            now: Date = Date()
        ) -> TodosTaskGroups {
            let withinBoundary = nextOverdueBoundary.map { now <= $0 } ?? true
            if hasValue,
               self.tasksRevision == tasksRevision,
               self.filterText == filterText,
               self.sortByPriority == sortByPriority,
               self.timeZone == timeZone,
               self.dayKey == dayKey,
               now >= self.cachedAt,
               withinBoundary {
                return cached
            }
            let result = TodosTaskGroups.computeWithBoundary(
                tasks: tasks,
                filterText: filterText,
                sortByPriority: sortByPriority,
                timeZone: timeZone,
                now: now
            )
            self.hasValue = true
            self.tasksRevision = tasksRevision
            self.filterText = filterText
            self.sortByPriority = sortByPriority
            self.timeZone = timeZone
            self.dayKey = dayKey
            self.cachedAt = now
            self.nextOverdueBoundary = result.nextOverdueBoundary
            self.cached = result.groups
            self.recomputeCount += 1
            return result.groups
        }
    }

    static func compute(
        tasks: [VitalTask],
        filterText: String,
        sortByPriority: Bool,
        timeZone: TimeZone,
        now: Date = Date()
    ) -> TodosTaskGroups {
        computeWithBoundary(
            tasks: tasks,
            filterText: filterText,
            sortByPriority: sortByPriority,
            timeZone: timeZone,
            now: now
        ).groups
    }

    private static func computeWithBoundary(
        tasks: [VitalTask],
        filterText: String,
        sortByPriority: Bool,
        timeZone: TimeZone,
        now: Date
    ) -> (groups: TodosTaskGroups, nextOverdueBoundary: Date?) {
        let loadedIds = Set(tasks.map(\.id))
        var filtered = tasks.filter { $0.parentId == nil || !loadedIds.contains($0.parentId!) }
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            filtered = filtered.filter {
                $0.title.lowercased().contains(q) || $0.notes.lowercased().contains(q)
            }
        }
        if sortByPriority {
            // Vital server priority scale: 0 = 紧急 (highest) ... 3 = 普通 (lowest)
            filtered.sort { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                return lhs.sortOrder < rhs.sortOrder
            }
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let todayStart = cal.startOfDay(for: now)

        var doing: [TaskDisplayItem] = []
        var overdue: [TaskDisplayItem] = []
        var regular: [TaskDisplayItem] = []
        var closed: [TaskDisplayItem] = []
        var nextOverdueBoundary: Date?

        for t in filtered {
            let parsedDue = VitalDate.parseISO(t.dueAt)
            let dueLabel = parsedDue.map {
                VitalDate.relativeDueLabel(
                    date: $0,
                    isAllDay: t.isAllDay,
                    now: now,
                    calendar: cal,
                    todayStart: todayStart,
                    timeZone: timeZone
                )
            }
            if (t.status == .todo || t.status == .doing), !t.isAllDay, let dueDate = parsedDue, dueDate >= now {
                if let existing = nextOverdueBoundary {
                    if dueDate < existing { nextOverdueBoundary = dueDate }
                } else {
                    nextOverdueBoundary = dueDate
                }
            }
            let item = TaskDisplayItem(task: t, dueLabel: dueLabel)
            switch t.status {
            case .doing:
                doing.append(item)
            case .todo:
                if dueLabel?.overdue == true {
                    overdue.append(item)
                } else {
                    regular.append(item)
                }
            case .done, .canceled:
                closed.append(item)
            }
        }
        let groups = TodosTaskGroups(
            doing: doing,
            overdue: overdue,
            regular: regular,
            closed: closed,
            isEmpty: filtered.isEmpty
        )
        return (groups, nextOverdueBoundary)
    }
}
