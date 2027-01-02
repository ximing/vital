import Foundation
import Observation

/// Independently-observable Today dashboard, energy logs, and outcomes detail store.
///
/// Splits `TodayDashboard` into fine-grained stored `@Observable` properties so pulse,
/// now-recommendation, or outcome refreshes NEVER invalidate `TodayTasksColumnView`.
@MainActor
@Observable
final class TodayStore {
    @ObservationIgnored private let context: SessionContext

    // MARK: - Fine-Grained Today Dashboard Properties

    var hasTodayDashboard: Bool = false
    var todayDateYMD: String? = nil
    var todayTasks: [VitalTask] = [] {
        didSet {
            if oldValue != todayTasks {
                todayTasksRevision &+= 1
                onTodayTasksChanged?()
            }
        }
    }
    var todayOutcomes: [VitalOutcome] = []
    var todayPulse: TodayPulse? = nil
    var todayNow: TodayNow? = nil
    var todayNextCursor: String? = nil
    var todayTaskTotal: Int? = nil
    var todayDoneTodayCount: Int? = nil
    var todayGeneratedAt: String = ""

    var doneTodayCount: Int {
        todayDoneTodayCount ?? todayCompletedTasks.count
    }

    var todayCompletedTasks: [VitalTask] = [] {
        didSet { if oldValue != todayCompletedTasks { todayCompletedTasksRevision &+= 1 } }
    }
    @ObservationIgnored private(set) var todayTasksRevision: Int = 0
    @ObservationIgnored private(set) var todayCompletedTasksRevision: Int = 0

    var todayEnergyLogs: [EnergyLog] = []
    var energyLogs: [EnergyLog] {
        get { todayEnergyLogs }
        set { todayEnergyLogs = newValue }
    }

    var loadingToday: Bool = false
    var selectedOutcomeDetail: OutcomeDetail? = nil

    /// Computed compatibility bridge reconstructing / decomposing `TodayDashboard` without
    /// touching unchanged slice properties (preserving observation isolation for all subviews).
    var todayDashboard: TodayDashboard? {
        get {
            guard hasTodayDashboard, let pulse = todayPulse, let now = todayNow else { return nil }
            return TodayDashboard(
                outcomes: todayOutcomes,
                tasks: todayTasks,
                nextCursor: todayNextCursor,
                taskTotal: todayTaskTotal,
                doneTodayCount: todayDoneTodayCount,
                pulse: pulse,
                now: now,
                generatedAt: todayGeneratedAt
            )
        }
        set {
            if let dash = newValue {
                if todayOutcomes != dash.outcomes { todayOutcomes = dash.outcomes }
                if todayTasks != dash.tasks { todayTasks = dash.tasks }
                if todayNextCursor != dash.nextCursor { todayNextCursor = dash.nextCursor }
                if todayTaskTotal != dash.taskTotal { todayTaskTotal = dash.taskTotal }
                if todayDoneTodayCount != dash.doneTodayCount { todayDoneTodayCount = dash.doneTodayCount }
                if todayPulse != dash.pulse { todayPulse = dash.pulse }
                if todayNow != dash.now { todayNow = dash.now }
                if todayGeneratedAt != dash.generatedAt { todayGeneratedAt = dash.generatedAt }
                let ymd = VitalDate.ymd(Date(), timeZone: context.userTimeZone)
                if todayDateYMD != ymd { todayDateYMD = ymd }
                if !hasTodayDashboard { hasTodayDashboard = true }
            } else {
                if hasTodayDashboard { hasTodayDashboard = false }
                if todayDateYMD != nil { todayDateYMD = nil }
                if !todayOutcomes.isEmpty { todayOutcomes = [] }
                if !todayTasks.isEmpty { todayTasks = [] }
                if todayNextCursor != nil { todayNextCursor = nil }
                if todayTaskTotal != nil { todayTaskTotal = nil }
                if todayDoneTodayCount != nil { todayDoneTodayCount = nil }
                if todayPulse != nil { todayPulse = nil }
                if todayNow != nil { todayNow = nil }
                if !todayGeneratedAt.isEmpty { todayGeneratedAt = "" }
            }
        }
    }

    // MARK: - Generation Guards

    @ObservationIgnored private var todayGeneration: Int = 0
    @ObservationIgnored private var outcomeDetailGeneration: Int = 0

    // MARK: - Cross-Store Hooks

    @ObservationIgnored var onTodayTasksChanged: (() -> Void)?
    @ObservationIgnored var onSyncWidgetAndBadge: (() -> Void)?
    @ObservationIgnored var onSyncInspectorIncoming: (([VitalTask]) -> Void)?
    @ObservationIgnored var onSyncOutcomes: (([VitalOutcome]) -> Void)?
    @ObservationIgnored var onOutcomeCreated: ((VitalOutcome) -> Void)?
    @ObservationIgnored var onOutcomeUpdated: ((VitalOutcome) -> Void)?
    @ObservationIgnored var onOutcomeClosed: ((String) -> Void)?
    @ObservationIgnored var onOutcomeReopened: ((VitalOutcome) -> Void)?

    init(context: SessionContext) {
        self.context = context
    }

    // MARK: - Today Dashboard & Energy

    func isTaskForToday(_ item: VitalTask, todayKey: String) -> Bool {
        if item.status == .canceled || item.deletedAt != nil { return false }
        let tz = context.userTimeZone
        if let due = VitalDate.parseISO(item.dueAt), VitalDate.ymd(due, timeZone: tz) <= todayKey { return true }
        if let start = VitalDate.parseISO(item.startAt), VitalDate.ymd(start, timeZone: tz) == todayKey { return true }
        return false
    }

    func refreshToday(silentError: Bool = false) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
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
            guard context.isCurrentSession(gen), todayGeneration == tGen else { return }
            var allTasks = dashboard.tasks
            var cursor = dashboard.nextCursor
            var guardPages = 0
            while let next = cursor, !next.isEmpty, guardPages < 6 {
                guardPages += 1
                let page = try await api.listTasks(listId: SmartListId.today.rawValue, cursor: next, limit: 100)
                guard context.isCurrentSession(gen), todayGeneration == tGen else { return }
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
                if todayCompletedTasks != nextCompleted {
                    todayCompletedTasks = nextCompleted
                }
            }
            let nextTaskTotal = dashboard.taskTotal ?? allTasks.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count
            let nextDoneCount = dashboard.doneTodayCount ?? todayCompletedTasks.count
            if todayOutcomes != dashboard.outcomes { todayOutcomes = dashboard.outcomes }
            if todayTasks != allTasks { todayTasks = allTasks }
            if todayNextCursor != nil { todayNextCursor = nil }
            if todayTaskTotal != nextTaskTotal { todayTaskTotal = nextTaskTotal }
            if todayDoneTodayCount != nextDoneCount { todayDoneTodayCount = nextDoneCount }
            if todayPulse != dashboard.pulse { todayPulse = dashboard.pulse }
            if todayNow != dashboard.now { todayNow = dashboard.now }
            if todayGeneratedAt != dashboard.generatedAt { todayGeneratedAt = dashboard.generatedAt }
            let ymd = VitalDate.ymd(Date(), timeZone: context.userTimeZone)
            if todayDateYMD != ymd { todayDateYMD = ymd }
            if !hasTodayDashboard { hasTodayDashboard = true }

            onSyncOutcomes?(dashboard.outcomes)

            await refreshEnergyLogs(sessionGen: gen, todayGen: tGen)
            guard context.isCurrentSession(gen), todayGeneration == tGen else { return }
            onSyncWidgetAndBadge?()
        } catch {
            if !silentError && context.isCurrentSession(gen) && todayGeneration == tGen {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func refreshEnergyLogs() async {
        let gen = context.sessionGeneration
        await refreshEnergyLogs(sessionGen: gen, todayGen: nil)
    }

    private func refreshEnergyLogs(sessionGen gen: Int, todayGen tGen: Int?) async {
        guard let api = context.api else { return }
        if let logs = try? await api.listEnergyLogs(date: VitalDate.ymd(Date(), timeZone: context.userTimeZone)),
           context.isCurrentSession(gen),
           (tGen == nil || todayGeneration == tGen) {
            if todayEnergyLogs != logs.items {
                todayEnergyLogs = logs.items
            }
        }
    }

    func logEnergy(level: Int, mood: String?, note: String?) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        do {
            let created = try await api.createEnergyLog(energy: level, mood: mood, note: note)
            guard context.isCurrentSession(gen) else { return }
            todayEnergyLogs.insert(created, at: 0)
            context.showToast("已记录当前精力（\(level)/5）")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: - In-Place Task & Pulse Mutations

    func mergeTodayTasksInPlace(_ incoming: [VitalTask]) {
        let todayKey = VitalDate.ymd(Date(), timeZone: context.userTimeZone)

        // Keep dedicated "completed today" list in sync without overwriting real server `doneTodayCount` with 0,
        // and drop any stale entries whose `completedAt` no longer matches `todayKey`.
        let freshCompleted = todayCompletedTasks.filter { existing in
            guard existing.deletedAt == nil, existing.status == .done, existing.habitId == nil,
                  let compAt = VitalDate.parseISO(existing.completedAt) else {
                return false
            }
            return VitalDate.ymd(compAt, timeZone: context.userTimeZone) == todayKey
        }
        var completedMap = Dictionary(freshCompleted.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        for item in incoming {
            if item.deletedAt != nil || item.status != .done || item.habitId != nil {
                completedMap.removeValue(forKey: item.id)
            } else if let compAt = VitalDate.parseISO(item.completedAt),
                      VitalDate.ymd(compAt, timeZone: context.userTimeZone) == todayKey {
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

        // Keep hot inspector cache synchronized across sync/WS updates, reschedules, completions, and soft-deletes.
        onSyncInspectorIncoming?(incoming)

        guard hasTodayDashboard else { return }
        var map = Dictionary(todayTasks.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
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

        var changed = false
        if todayTasks != merged {
            todayTasks = merged
            changed = true
        }
        let nextTotal = merged.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count
        if todayTaskTotal != nextTotal {
            todayTaskTotal = nextTotal
            changed = true
        }
        let nextDoneCount = max(todayCompletedTasks.count, todayDoneTodayCount ?? 0)
        if todayDoneTodayCount != nextDoneCount {
            todayDoneTodayCount = nextDoneCount
            changed = true
        }
        if !closedOrDeletedIds.isEmpty, let currentNow = todayNow {
            let filteredRecs = currentNow.recommendations.filter { !closedOrDeletedIds.contains($0.taskId) }
            if filteredRecs != currentNow.recommendations {
                todayNow = TodayNow(
                    continuousMinutes: currentNow.continuousMinutes,
                    quiet: currentNow.quiet,
                    recommendations: filteredRecs,
                    reason: currentNow.reason
                )
                changed = true
            }
        }
        if changed {
            onSyncWidgetAndBadge?()
        }
    }

    func replaceTaskInPlace(_ updated: VitalTask) {
        guard hasTodayDashboard, let idx = todayTasks.firstIndex(where: { $0.id == updated.id }) else { return }
        var changed = false
        if todayTasks[idx] != updated {
            todayTasks[idx] = updated
            changed = true
        }
        let nextTotal = todayTasks.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count
        if todayTaskTotal != nextTotal {
            todayTaskTotal = nextTotal
            changed = true
        }
        let nextDoneCount = max(todayCompletedTasks.count, todayDoneTodayCount ?? 0)
        if todayDoneTodayCount != nextDoneCount {
            todayDoneTodayCount = nextDoneCount
            changed = true
        }
        if changed {
            onSyncWidgetAndBadge?()
        }
    }

    func pruneDeletedTasks(ids removedIds: Set<String>) {
        guard !removedIds.isEmpty else { return }
        if todayCompletedTasks.contains(where: { removedIds.contains($0.id) }) {
            todayCompletedTasks.removeAll { removedIds.contains($0.id) }
        }
        guard hasTodayDashboard else { return }
        var changed = false
        let remaining = todayTasks.filter { !removedIds.contains($0.id) }
        if remaining != todayTasks {
            todayTasks = remaining
            changed = true
        }
        let nextTotal = remaining.filter { ($0.status == .todo || $0.status == .doing) && $0.habitId == nil }.count
        if todayTaskTotal != nextTotal {
            todayTaskTotal = nextTotal
            changed = true
        }
        let nextDoneCount = todayCompletedTasks.count
        if todayDoneTodayCount != nextDoneCount {
            todayDoneTodayCount = nextDoneCount
            changed = true
        }
        if let currentNow = todayNow {
            let filteredRecs = currentNow.recommendations.filter { !removedIds.contains($0.taskId) }
            if filteredRecs != currentNow.recommendations {
                todayNow = TodayNow(
                    continuousMinutes: currentNow.continuousMinutes,
                    quiet: currentNow.quiet,
                    recommendations: filteredRecs,
                    reason: currentNow.reason
                )
                changed = true
            }
        }
        if changed {
            onSyncWidgetAndBadge?()
        }
    }

    func adjustInboxPending(delta: Int) {
        guard delta != 0 else { return }
        if hasTodayDashboard, var pulse = todayPulse {
            let nextPending = max(0, pulse.inboxPending + delta)
            if pulse.inboxPending != nextPending {
                pulse.inboxPending = nextPending
                todayPulse = pulse
            }
            if context.widget.inboxPendingCount != nextPending {
                context.widget.inboxPendingCount = nextPending
            }
        } else {
            let nextPending = max(0, context.widget.inboxPendingCount + delta)
            if context.widget.inboxPendingCount != nextPending {
                context.widget.inboxPendingCount = nextPending
            }
        }
    }

    func clearCompletedTasksForDayRollover() {
        if !todayCompletedTasks.isEmpty {
            todayCompletedTasks = []
        }
    }

    // MARK: - Outcomes

    @discardableResult
    func createOutcome(name: String) async -> VitalOutcome? {
        guard let api = context.api else { return nil }
        let gen = context.sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let created = try await api.createOutcome(name: trimmed)
            guard context.isCurrentSession(gen) else { return nil }
            context.markLocalMutation()
            if !todayOutcomes.contains(where: { $0.id == created.id }) {
                todayOutcomes.append(created)
            }
            onOutcomeCreated?(created)
            context.showToast("已新建线程「\(created.name)」")
            return created
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return nil
        }
    }

    func openOutcomeDetail(_ outcomeId: String, onlyIfOpen: Bool = false) async {
        guard let api = context.api else { return }
        if onlyIfOpen && selectedOutcomeDetail?.outcome.id != outcomeId {
            return
        }
        let gen = context.sessionGeneration
        outcomeDetailGeneration += 1
        let oGen = outcomeDetailGeneration
        do {
            let detail = try await api.getOutcomeDetail(id: outcomeId)
            guard context.isCurrentSession(gen), outcomeDetailGeneration == oGen else { return }
            if onlyIfOpen && selectedOutcomeDetail?.outcome.id != outcomeId {
                return
            }
            selectedOutcomeDetail = detail
        } catch {
            if context.isCurrentSession(gen) && outcomeDetailGeneration == oGen {
                if !onlyIfOpen || selectedOutcomeDetail?.outcome.id == outcomeId {
                    context.showToast(error.localizedDescription, isError: true)
                }
            }
        }
    }

    func loadOutcomeDetail(_ outcomeId: String, onlyIfOpen: Bool = false) async {
        await openOutcomeDetail(outcomeId, onlyIfOpen: onlyIfOpen)
    }

    @discardableResult
    func renameOutcome(id: String, name: String) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            let updated = try await api.patchOutcome(id: id, name: trimmed)
            guard context.isCurrentSession(gen) else { return false }
            context.markLocalMutation()
            if let idx = todayOutcomes.firstIndex(where: { $0.id == id }) {
                todayOutcomes[idx] = updated
            }
            onOutcomeUpdated?(updated)
            if let cur = selectedOutcomeDetail, cur.outcome.id == id {
                selectedOutcomeDetail = OutcomeDetail(outcome: updated, tasks: cur.tasks, habits: cur.habits, materials: cur.materials)
            }
            await refreshToday()
            context.showToast("已重命名线程")
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    @discardableResult
    func updateOutcome(id: String, name: String) async -> Bool {
        await renameOutcome(id: id, name: name)
    }

    @discardableResult
    func closeOutcome(id: String) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        do {
            let updated = try await api.closeOutcome(id: id)
            guard context.isCurrentSession(gen) else { return false }
            context.markLocalMutation()
            todayOutcomes.removeAll { $0.id == id }
            onOutcomeClosed?(id)
            if let cur = selectedOutcomeDetail, cur.outcome.id == id {
                selectedOutcomeDetail = OutcomeDetail(outcome: updated, tasks: cur.tasks, habits: cur.habits, materials: cur.materials)
            }
            await refreshToday()
            context.showToast("已关闭线程「\(updated.name)」")
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    @discardableResult
    func deleteOutcome(id: String) async -> Bool {
        await closeOutcome(id: id)
    }

    @discardableResult
    func reopenOutcome(id: String) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        do {
            let updated = try await api.reopenOutcome(id: id)
            guard context.isCurrentSession(gen) else { return false }
            context.markLocalMutation()
            if !todayOutcomes.contains(where: { $0.id == id }) {
                todayOutcomes.append(updated)
            }
            onOutcomeReopened?(updated)
            if let cur = selectedOutcomeDetail, cur.outcome.id == id {
                selectedOutcomeDetail = OutcomeDetail(outcome: updated, tasks: cur.tasks, habits: cur.habits, materials: cur.materials)
            }
            await refreshToday()
            context.showToast("已重新打开线程「\(updated.name)」")
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    // MARK: - Lifecycle Cleanup

    func trimMemory() {
        outcomeDetailGeneration += 1
        selectedOutcomeDetail = nil
    }

    func clearForSignOut() {
        todayGeneration += 1
        outcomeDetailGeneration += 1
        loadingToday = false
        todayDashboard = nil
        todayCompletedTasks = []
        todayEnergyLogs = []
        selectedOutcomeDetail = nil
    }
}
