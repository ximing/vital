import Foundation
import Observation

/// Independently-observable habits & check-ins domain store.
@MainActor
@Observable
final class HabitsStore {
    @ObservationIgnored private let context: SessionContext

    var habits: [VitalHabit] = []
    var habitCheckins: [String: [String: Int]] = [:]
    var loadingHabits: Bool = false

    @ObservationIgnored private var habitsGeneration: Int = 0
    @ObservationIgnored private var inFlightHabitIds = Set<String>()

    // MARK: - Cross-Store Callbacks

    @ObservationIgnored var isScheduleSectionActive: (() -> Bool)?
    @ObservationIgnored var hasLoadedCalendarInstances: (() -> Bool)?
    @ObservationIgnored var onRefreshTaskCounts: (() async -> Void)?
    @ObservationIgnored var onRefreshSchedule: ((Bool) async -> Void)?
    @ObservationIgnored var onRefreshTodaySchedule: (() async -> Void)?
    @ObservationIgnored var onDiscardOfflineOperation: ((String) -> Bool)?

    init(context: SessionContext) {
        self.context = context
    }

    func refreshHabits(silentError: Bool = false) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        habitsGeneration += 1
        let hGen = habitsGeneration
        loadingHabits = true
        defer {
            if habitsGeneration == hGen { loadingHabits = false }
        }
        do {
            let list = try await api.listHabits()
            guard context.isCurrentSession(gen), habitsGeneration == hGen else { return }
            if habits != list {
                habits = list
            }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = context.userTimeZone
            let today = Date()
            let fromDate = cal.date(byAdding: .day, value: -34, to: today) ?? today
            let checkins = try await api.listHabitCheckins(
                from: VitalDate.ymd(fromDate, timeZone: context.userTimeZone),
                to: VitalDate.ymd(today, timeZone: context.userTimeZone)
            )
            guard context.isCurrentSession(gen), habitsGeneration == hGen else { return }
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
            if !silentError && context.isCurrentSession(gen) && habitsGeneration == hGen {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func tickHabit(_ habit: VitalHabit) async {
        guard let api = context.api else { return }
        guard !inFlightHabitIds.contains(habit.id) else { return }
        let target = habit.effectiveTarget
        guard habit.todayDone < target else {
            context.showToast("「\(habit.name)」今日已达标")
            return
        }
        let gen = context.sessionGeneration
        inFlightHabitIds.insert(habit.id)
        defer { if context.isCurrentSession(gen) { inFlightHabitIds.remove(habit.id) } }

        let original = habit
        let todayKey = VitalDate.ymd(Date(), timeZone: context.userTimeZone)
        let prevDayCount = habitCheckins[habit.id]?[todayKey] ?? habit.todayDone

        let intent = OfflineOperation(
            kind: .tickHabit,
            targetId: habit.id,
            payload: ["day": todayKey, "timezone": context.userTimeZone.identifier],
            label: habit.name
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
            let updated = try await intent.tick(using: api, timeZone: context.userTimeZone)
            guard context.isCurrentSession(gen) else { return }
            context.markLocalMutation()
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = updated
            }
            var synced = habitCheckins[habit.id] ?? [:]
            synced[todayKey] = updated.todayDone
            habitCheckins[habit.id] = synced
            await onRefreshTaskCounts?()
            if isScheduleSectionActive?() == true {
                await onRefreshSchedule?(false)
            } else {
                await onRefreshTodaySchedule?()
            }
            guard context.isCurrentSession(gen) else { return }
            context.showToast("已打卡「\(habit.name)」", actionLabel: "撤销") { [weak self] in
                Task {
                    guard let self, self.context.isCurrentSession(gen), intent.isTickForToday(in: self.context.userTimeZone) else { return }
                    await self.undoHabitTick(updated)
                }
            }
        } catch {
            guard context.isCurrentSession(gen) else { return }
            if case VitalError.network = error {
                if context.offlineWrites.enqueue(intent) {
                    context.showToast("当前离线，打卡已暂存，联网后自动同步")
                    return
                }
            } else {
                context.showToast(error.localizedDescription, isError: true)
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
        guard let api = context.api else { return }
        guard habit.todayDone > 0 else { return }
        guard !inFlightHabitIds.contains(habit.id) else { return }
        let gen = context.sessionGeneration
        inFlightHabitIds.insert(habit.id)
        defer { if context.isCurrentSession(gen) { inFlightHabitIds.remove(habit.id) } }

        if let pending = context.offlineWrites.items.last(where: {
            $0.kind == .tickHabit && $0.targetId == habit.id && $0.isTickForToday(in: context.userTimeZone)
        }) {
            let discarded = onDiscardOfflineOperation?(pending.id) ?? context.offlineWrites.discard(id: pending.id)
            guard discarded else { return }
            let todayKey = VitalDate.ymd(Date(), timeZone: context.userTimeZone)
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx].todayDone = max(0, habits[idx].todayDone - 1)
                var dayMap = habitCheckins[habit.id] ?? [:]
                dayMap[todayKey] = habits[idx].todayDone
                habitCheckins[habit.id] = dayMap
            } else if var dayMap = habitCheckins[habit.id], let cur = dayMap[todayKey] {
                dayMap[todayKey] = max(0, cur - 1)
                habitCheckins[habit.id] = dayMap
            }
            context.showToast("已撤销暂存的「\(habit.name)」打卡")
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
                guard context.isCurrentSession(gen) else { return }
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
                guard context.isCurrentSession(gen) else { return }
                context.showToast("未找到今日可撤销的打卡记录", isError: true)
                return
            }
            _ = try await api.uncompleteTask(id: target.id, completionId: completionId)
            guard context.isCurrentSession(gen) else { return }
            context.markLocalMutation()
            await refreshHabits()
            await onRefreshTaskCounts?()
            if isScheduleSectionActive?() == true {
                await onRefreshSchedule?(false)
            } else {
                await onRefreshTodaySchedule?()
            }
            guard context.isCurrentSession(gen) else { return }
            context.showToast("已撤销今日「\(habit.name)」的最近一次打卡")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    @discardableResult
    func createHabit(
        name: String,
        kind: String,
        targetCount: Int?,
        windowStart: String? = nil,
        windowEnd: String? = nil,
        outcomeId: String? = nil
    ) async -> Bool {
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let cleanStart: String?
        if let ws = windowStart, !ws.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(ws) else {
                context.showToast("开始时间请使用 HH:mm 格式（例如 07:00）", isError: true)
                return false
            }
            cleanStart = norm
        } else {
            cleanStart = nil
        }
        let cleanEnd: String?
        if let we = windowEnd, !we.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(we) else {
                context.showToast("结束时间请使用 HH:mm 格式（例如 22:00）", isError: true)
                return false
            }
            cleanEnd = norm
        } else {
            cleanEnd = nil
        }
        if (cleanStart == nil) != (cleanEnd == nil) {
            context.showToast("时间窗需同时填写开始和结束时间，或两者都留空", isError: true)
            return false
        }
        if let s = cleanStart, let e = cleanEnd, s >= e {
            context.showToast("结束时间窗必须晚于开始时间窗", isError: true)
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
            guard context.isCurrentSession(gen) else { return false }
            context.markLocalMutation()
            habits.append(created)
            context.showToast("已新建习惯「\(created.name)」")
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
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
        guard let api = context.api else { return false }
        let gen = context.sessionGeneration

        let cleanStartStr: String?
        if let ws = windowStart, !ws.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(ws) else {
                context.showToast("开始时间请使用 HH:mm 格式（例如 07:00）", isError: true)
                return false
            }
            cleanStartStr = norm
        } else {
            cleanStartStr = nil
        }
        let cleanEndStr: String?
        if let we = windowEnd, !we.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let norm = VitalProtocol.normalizedHHMM(we) else {
                context.showToast("结束时间请使用 HH:mm 格式（例如 22:00）", isError: true)
                return false
            }
            cleanEndStr = norm
        } else {
            cleanEndStr = nil
        }
        if (cleanStartStr == nil) != (cleanEndStr == nil) {
            context.showToast("时间窗需同时填写开始和结束时间，或两者都留空", isError: true)
            return false
        }
        if let s = cleanStartStr, let e = cleanEndStr, s >= e {
            context.showToast("结束时间窗必须晚于开始时间窗", isError: true)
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
            let patch = try JSONPatch(body)
            var updated = try await api.patchHabit(id: habit.id, body: patch)
            guard context.isCurrentSession(gen) else { return false }
            // Server `PATCH /api/v1/habits/:id` omits today's live check-in counts (`0, 0`) — preserve local progress!
            if updated.todayDone == 0 && updated.todayTotal == 0 {
                updated.todayDone = habit.todayDone
                updated.todayTotal = updated.kind == "count" ? (updated.targetCount ?? habit.todayTotal) : 1
            }
            context.markLocalMutation()
            if let idx = habits.firstIndex(where: { $0.id == habit.id }) {
                habits[idx] = updated
            }
            await onRefreshTaskCounts?()
            guard context.isCurrentSession(gen) else { return true }
            let scheduleActive = isScheduleSectionActive?() == true
            if scheduleActive || hasLoadedCalendarInstances?() == true {
                await onRefreshSchedule?(!scheduleActive)
                guard context.isCurrentSession(gen) else { return true }
            }
            await onRefreshTodaySchedule?()
            guard context.isCurrentSession(gen) else { return true }
            context.showToast("已更新习惯「\(updated.name)」")
            return true
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
            return false
        }
    }

    func deleteHabit(_ habit: VitalHabit) async {
        guard let api = context.api else { return }
        let gen = context.sessionGeneration
        do {
            try await api.deleteHabit(id: habit.id)
            guard context.isCurrentSession(gen) else { return }
            context.markLocalMutation()
            habits.removeAll { $0.id == habit.id }
            habitCheckins.removeValue(forKey: habit.id)
            await onRefreshTaskCounts?()
            guard context.isCurrentSession(gen) else { return }
            let scheduleActive = isScheduleSectionActive?() == true
            if scheduleActive || hasLoadedCalendarInstances?() == true {
                await onRefreshSchedule?(!scheduleActive)
                guard context.isCurrentSession(gen) else { return }
            }
            await onRefreshTodaySchedule?()
            guard context.isCurrentSession(gen) else { return }
            context.showToast("已删除习惯")
        } catch {
            if context.isCurrentSession(gen) {
                context.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    func trimMemory() {
        habitCheckins = [:]
    }

    func clearForSignOut() {
        habitsGeneration += 1
        inFlightHabitIds.removeAll()
        loadingHabits = false
        habits = []
        habitCheckins = [:]
    }
}
