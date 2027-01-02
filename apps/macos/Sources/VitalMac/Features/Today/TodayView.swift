import SwiftUI

struct TodayView: View {
    let store: VitalStore
    @State private var showNewOutcomeSheet: Bool = false

    var body: some View {
        GeometryReader { geo in
            let availableWidth = geo.size.width
            let isStacked = availableWidth < 680
            let compactHeader = availableWidth < 860
            let sidebarWidth: CGFloat? = isStacked ? nil : (availableWidth < 820 ? 236 : 296)
            let mainLayout = isStacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 18))

            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    TodayHeaderView(store: store, compact: compactHeader)
                    VitalTaskQuickAddBar(
                        store: store,
                        placeholder: "快速添加一条今日待办（回车提交）…",
                        showAIToggle: true,
                        defaultDueToday: true,
                        targetListId: nil,
                        compact: false
                    )
                    TodayNowRecommendationCardView(store: store)

                    // Main responsive desktop overview (preserves subview identity across breakpoints via AnyLayout)
                    mainLayout {
                        TodayTasksColumnView(store: store)
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                        VStack(alignment: .leading, spacing: 14) {
                            TodayHabitsCardView(store: store)
                            TodayEnergyCard(store: store)
                            TodayCalendarCardView(store: store)
                        }
                        .frame(width: sidebarWidth, alignment: .topLeading)
                        .frame(maxWidth: isStacked ? .infinity : nil, alignment: .topLeading)
                    }

                    TodayThreadsGridView(store: store, showNewOutcomeSheet: $showNewOutcomeSheet)
                }
                .padding(.horizontal, isStacked ? 18 : 24)
                .padding(.vertical, isStacked ? 16 : 20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Theme.canvas)
        .taskInspectorDrawer(store: store, section: .today)
        .modifier(TodayOutcomeDetailSheetModifier(store: store))
        .sheet(isPresented: $showNewOutcomeSheet) {
            NewOutcomeSheet(store: store)
        }
    }
}

private struct TodayOutcomeDetailSheetModifier: ViewModifier {
    @Bindable var store: VitalStore

    func body(content: Content) -> some View {
        content
            .sheet(item: $store.selectedOutcomeDetail) { detail in
                OutcomeDetailSheet(detail: detail, store: store)
            }
    }
}

private struct TodayHeaderView: View {
    let store: VitalStore
    let compact: Bool

    private var fallbackOpenCount: Int {
        (store.todayDashboard?.tasks ?? []).reduce(into: 0) { count, task in
            if task.habitId == nil && (task.status == .todo || task.status == .doing) {
                count += 1
            }
        }
    }

    var body: some View {
        let _ = store.currentDayKey
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("今天")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Text(VitalDate.fullHeader(Date(), timeZone: store.userTimeZone))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 8)

                if !compact, let pulse = store.todayDashboard?.pulse {
                    HStack(spacing: 10) {
                        pulseChips(pulse: pulse)
                    }
                }

                TodayRefreshButton(store: store)
            }

            if compact, let pulse = store.todayDashboard?.pulse {
                VitalFlowLayout(spacing: 8, lineSpacing: 8) {
                    pulseChips(pulse: pulse)
                }
            }
        }
    }

    @ViewBuilder
    private func pulseChips(pulse: TodayPulse) -> some View {
        let openTotal = store.todayDashboard?.taskTotal ?? fallbackOpenCount
        pulseChip(icon: "checkmark.circle", label: "今日待办", value: "\(openTotal)") {
            store.activeSection = .todos
            Task { await store.loadTasks(listId: SmartListId.today.rawValue, reset: true) }
        }
        pulseChip(icon: "tray", label: "未读收集", value: "\(pulse.inboxPending)") {
            store.activeSection = .inbox
            store.inboxFilter = .unread
            Task { await store.loadInbox(reset: true) }
        }
        pulseChip(icon: "flame", label: "连续复盘", value: "\(pulse.reportStreak) 天") {
            store.activeSection = .reports
            Task {
                if let rid = pulse.todayReportId {
                    await store.openReport(id: rid)
                } else {
                    await store.refreshReports()
                }
            }
        }
        if let upcoming = pulse.upcomingDay, let name = upcoming.name ?? upcoming.title {
            let days = upcoming.daysUntil ?? 0
            pulseChip(icon: "calendar.badge.clock", label: name, value: days == 0 ? "今天" : "\(days) 天后", action: nil)
        }
    }

    @ViewBuilder
    private func pulseChip(icon: String, label: String, value: String, action: (() -> Void)?) -> some View {
        let content = HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.accent)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)

        if let action {
            Button(action: action) {
                content
                    .vitalHover(cornerRadius: 9)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Theme.surface)
                            .shadow(color: Theme.cardShadow, radius: 4, x: 0, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    )
            }
            .buttonStyle(.plain)
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.surface)
                        .shadow(color: Theme.cardShadow, radius: 4, x: 0, y: 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
        }
    }
}

private struct TodayRefreshButton: View {
    let store: VitalStore

    var body: some View {
        Button {
            Task { await store.refreshToday() }
        } label: {
            Group {
                if store.loadingToday {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 28, height: 28)
            .vitalHover(cornerRadius: 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Theme.surface)
                    .shadow(color: Theme.cardShadow, radius: 4, x: 0, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
        }
        .buttonStyle(.plain)
        .help("刷新今日总览 (⌘R)")
    }
}

private struct TodayNowRecommendationCardView: View {
    let store: VitalStore

    var body: some View {
        if let now = store.todayDashboard?.now, !now.recommendations.isEmpty && !now.quiet {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("当下建议", systemImage: "scope")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Spacer()
                    if now.continuousMinutes > 0 {
                        Text("连续空闲约 \(now.continuousMinutes) 分钟")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                    }
                }
                if !now.reason.isEmpty {
                    Text(now.reason)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                }
                HStack(spacing: 10) {
                    ForEach(now.recommendations.prefix(3)) { rec in
                        Button {
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            Task { await store.openTaskInspector(taskId: rec.taskId, in: .today) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rec.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                HStack(spacing: 6) {
                                    if let mins = rec.estimateMinutes {
                                        Text("\(mins) 分钟")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Theme.muted)
                                    }
                                    if rec.dueSoon {
                                        Text("临近到期")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(Theme.warning)
                                    }
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .vitalCard(cornerRadius: 14)
        }
    }
}

private struct TodayOfflineTasksBanner: View {
    let store: VitalStore

    var body: some View {
        let queuedOfflineTasks = store.offlineQueue.filter { $0.kind == .createTask }
        if !queuedOfflineTasks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("待补传离线任务（\(queuedOfflineTasks.count)）", systemImage: "icloud.and.arrow.up")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                ForEach(queuedOfflineTasks.prefix(4)) { op in
                    Text("• \(op.payload["title"] ?? op.displaySummary)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warningSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

private struct TodayTasksColumnView: View {
    let store: VitalStore
    @State private var bucketsCache = TodayTaskBuckets.Cache()

    var body: some View {
        let _ = store.overdueBoundaryTick
        let buckets = bucketsCache.buckets(
            dashboardTasks: store.todayDashboard?.tasks ?? [],
            tasksRevision: store.todayTasksRevision,
            completedTasks: store.todayCompletedTasks,
            completedRevision: store.todayCompletedTasksRevision,
            timeZone: store.userTimeZone,
            dayKey: store.currentDayKey
        )
        let inspectingTaskId = store.isInspectorOpen(in: .today) ? store.todayInspectorTaskId : nil
        VStack(alignment: .leading, spacing: 14) {
            TodayOfflineTasksBanner(store: store)
            if !buckets.overdue.isEmpty {
                TodayTaskGroupCard(title: "已逾期", count: buckets.overdue.count, accent: Theme.danger, items: buckets.overdue, inspectingTaskId: inspectingTaskId, store: store)
            }
            TodayTaskGroupCard(title: "今日待办", count: buckets.regular.count, accent: Theme.accent, items: buckets.regular, inspectingTaskId: inspectingTaskId, store: store)
            if !buckets.done.isEmpty {
                TodayTaskGroupCard(title: "今日已完成", count: buckets.done.count, accent: Theme.muted, items: buckets.done, inspectingTaskId: inspectingTaskId, store: store)
            }
        }
        .onAppear {
            store.visibleTodayTaskIds = buckets.orderedIds
        }
        .onChange(of: buckets.orderedIds) { _, next in
            store.visibleTodayTaskIds = next
        }
    }
}

private struct TodayTaskGroupCard: View {
    let title: String
    let count: Int
    let accent: Color
    let items: [TaskDisplayItem]
    let inspectingTaskId: String?
    let store: VitalStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("\(count)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(accent.opacity(0.12), in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 8)

            if items.isEmpty {
                Text("今日待办已清空，享受专注时间。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            } else {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        TodayTaskRowView(item: item, isInspecting: inspectingTaskId == item.id, store: store)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .vitalCard(cornerRadius: 14)
    }
}

private struct TodayTaskRowView: View {
    let item: TaskDisplayItem
    let isInspecting: Bool
    let store: VitalStore

    var body: some View {
        let task = item.task
        let due = item.dueLabel
        let hasTrailingMeta = task.calendarKey != nil || due != nil
        HStack(spacing: 0) {
            Button {
                Task { await store.toggleTaskCompletion(task) }
            } label: {
                Image(systemName: task.status == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(task.status == .done ? Theme.accent : Theme.priorityColor(task.priority))
                    .frame(minHeight: 24)
                    .padding(.leading, 8)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.status == .done ? "标记「\(task.title)」为未完成" : "完成任务「\(task.title)」")

            Button {
                VitalMarkdownEditorRegistry.commitActiveIME()
                NSApp.keyWindow?.makeFirstResponder(nil)
                withAnimation(.easeOut(duration: 0.18)) {
                    store.openTaskInspector(task: task, in: .today)
                }
            } label: {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        if task.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.accent)
                        }
                        Text(task.title)
                            .font(.system(size: 14))
                            .strikethrough(task.status == .done)
                            .foregroundStyle(task.status == .done ? Theme.muted : Theme.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if hasTrailingMeta {
                        Spacer(minLength: 8)

                        HStack(spacing: 6) {
                            if task.calendarKey != nil {
                                HStack(spacing: 3) {
                                    Image(systemName: "calendar")
                                        .font(.system(size: 9.5, weight: .medium))
                                    Text("日历")
                                        .font(.system(size: 10.5, weight: .medium))
                                }
                                .foregroundStyle(Theme.warning)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.warningSoft, in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                                .help("系统日历镜像（只读）")
                            }
                            if let due {
                                Text(due.text)
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(due.overdue && task.status != .done ? Theme.danger : Theme.muted)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .vitalHover(cornerRadius: 8, active: isInspecting)
        .contextMenu {
            Button("在右侧浮层编辑") {
                VitalMarkdownEditorRegistry.commitActiveIME()
                NSApp.keyWindow?.makeFirstResponder(nil)
                withAnimation(.easeOut(duration: 0.18)) {
                    store.openTaskInspector(task: task, in: .today)
                }
            }
            Button(task.status == .done ? "标记为未完成" : "标记为完成") {
                Task { await store.toggleTaskCompletion(task) }
            }
            if task.parentId == nil {
                Button(task.pinned ? "取消置顶" : "置顶任务") {
                    Task { _ = await store.updateTask(task, fields: ["pinned": !task.pinned], draftMode: .mergeExternalPatch) }
                }
            }
            VitalTaskRescheduleMenu(task: task, store: store)
            Button("在待办页查看") {
                VitalMarkdownEditorRegistry.commitActiveIME()
                store.closeTaskInspector()
                store.activeSection = .todos
                Task { await store.openTaskDeepLink(listId: task.listId, taskId: task.id) }
            }
            if task.habitId == nil && task.calendarKey == nil {
                Divider()
                Button("删除任务", role: .destructive) {
                    Task { await store.deleteTask(task) }
                }
            }
        }
    }
}

private struct TodayHabitsCardView: View {
    let store: VitalStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("今日习惯")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button("全部") {
                    store.activeSection = .habits
                    Task { await store.refreshActiveSection() }
                }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, 8)
            let activeHabits = store.habits.filter(\.active)
            if activeHabits.isEmpty {
                Text("暂无进行中的习惯")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
            } else {
                VStack(spacing: 4) {
                    ForEach(activeHabits.prefix(6)) { habit in
                        let target = habit.effectiveTarget
                        let completed = habit.todayDone >= target
                        HStack(spacing: 10) {
                            Button {
                                Task { await store.tickHabit(habit) }
                            } label: {
                                Image(systemName: completed ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(completed ? Theme.accent : Theme.muted)
                            }
                            .buttonStyle(.plain)
                            .disabled(completed)
                            .help(completed ? "今日已达标（右键或菜单可撤销打卡）" : "今日打卡 +1")
                            .accessibilityLabel(completed ? "习惯「\(habit.name)」今日已达标" : "习惯「\(habit.name)」今日打卡")

                            Text(habit.name)
                                .font(.system(size: 13.5))
                                .foregroundStyle(completed ? Theme.muted : Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            Text("\(habit.todayDone)/\(target)")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(completed ? Theme.accent : Theme.muted)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(minHeight: 38)
                        .vitalHover(cornerRadius: 8)
                        .contextMenu {
                            Button("今日打卡 +1") {
                                Task { await store.tickHabit(habit) }
                            }
                            .disabled(completed)
                            Button("撤销今日最近一次打卡") {
                                Task { await store.undoHabitTick(habit) }
                            }
                            .disabled(habit.todayDone <= 0)
                            Divider()
                            Button("在习惯页管理") {
                                store.activeSection = .habits
                                Task { await store.refreshHabits() }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .vitalCard(cornerRadius: 14)
    }
}

private struct TodayCalendarRowItem: Identifiable {
    let event: CalendarInstance
    let timeText: String

    var id: String { event.id }
}

private final class CalendarCardCache {
    private var hasValue = false
    private var revision: Int = -1
    private var instanceCount: Int = 0
    private var timeZone: TimeZone?
    private var dayKey: String = ""
    private var cached: [TodayCalendarRowItem] = []

    func items(
        instances: [CalendarInstance],
        revision: Int,
        timeZone: TimeZone,
        dayKey: String
    ) -> [TodayCalendarRowItem] {
        if hasValue,
           self.revision == revision,
           self.instanceCount == instances.count,
           self.timeZone == timeZone,
           self.dayKey == dayKey {
            return cached
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let todayStart = cal.startOfDay(for: Date())
        let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        // Strictly read the dedicated today snapshot and use interval overlap so overnight events into today appear.
        var rows: [TodayCalendarRowItem] = []
        rows.reserveCapacity(instances.count)
        for inst in instances {
            guard let start = VitalDate.parseISO(inst.occurrenceAt) else { continue }
            let endDate = VitalDate.parseISO(inst.endsAt)
            let end = endDate ?? start
            guard start < todayEnd && (end > todayStart || start >= todayStart) else { continue }
            let timeText: String
            if inst.isAllDay {
                timeText = "全天"
            } else {
                let startStr = VitalDate.shortTime(start, timeZone: timeZone)
                if let endDate {
                    timeText = "\(startStr) - \(VitalDate.shortTime(endDate, timeZone: timeZone))"
                } else {
                    timeText = startStr
                }
            }
            rows.append(TodayCalendarRowItem(event: inst, timeText: timeText))
        }
        self.hasValue = true
        self.revision = revision
        self.instanceCount = instances.count
        self.timeZone = timeZone
        self.dayKey = dayKey
        self.cached = rows
        return rows
    }
}

private struct TodayCalendarCardView: View {
    let store: VitalStore
    @State private var cache = CalendarCardCache()

    var body: some View {
        let items = cache.items(
            instances: store.todayCalendarInstances,
            revision: store.todayCalendarInstancesRevision,
            timeZone: store.userTimeZone,
            dayKey: store.currentDayKey
        )
        let inspectingTaskId = store.isInspectorOpen(in: .today) ? store.todayInspectorTaskId : nil
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("今日日程")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button("日程表") {
                    store.activeSection = .schedule
                    Task { await store.refreshActiveSection() }
                }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, 8)
            if items.isEmpty {
                Text("今日无时段日程")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
            } else {
                VStack(spacing: 4) {
                    ForEach(items.prefix(5)) { item in
                        TodayCalendarEventRowView(
                            item: item,
                            isInspecting: inspectingTaskId == item.event.taskId,
                            store: store
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .vitalCard(cornerRadius: 14)
    }
}

private struct TodayCalendarEventRowView: View {
    let item: TodayCalendarRowItem
    let isInspecting: Bool
    let store: VitalStore

    var body: some View {
        let ev = item.event
        Button {
            VitalMarkdownEditorRegistry.commitActiveIME()
            NSApp.keyWindow?.makeFirstResponder(nil)
            Task { await store.openTaskInspector(taskId: ev.taskId, in: .today) }
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(ev.calendarKey != nil ? Theme.warning : Theme.accent)
                    .frame(width: 3, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ev.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(item.timeText)
                        .font(ev.isAllDay ? .system(size: 11) : .system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 38)
            .vitalHover(cornerRadius: 8, active: isInspecting)
        }
        .buttonStyle(.plain)
    }
}

/// Equal-height thread cards matching Vital Harmony & Web requirement (`maxHeight: .infinity`, footer pinned to bottom).
private struct TodayThreadsGridView: View {
    let store: VitalStore
    @Binding var showNewOutcomeSheet: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("进行中的线程")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button {
                    showNewOutcomeSheet = true
                } label: {
                    Label("新建线程", systemImage: "plus")
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }

            if store.outcomes.isEmpty {
                Text("还没有进行中的线程，可用来把相关待办、习惯和收集资料串联到一起。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .vitalCard(cornerRadius: 14)
            } else {
                let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: 12, alignment: .top)]
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(store.outcomes) { outcome in
                        Button {
                            Task { await store.openOutcomeDetail(outcome.id) }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top) {
                                    Text(outcome.name)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer()
                                    if let sig = outcome.ruleSignal {
                                        Circle()
                                            .fill(sig == "alert" ? Theme.danger : (sig == "up" ? Theme.accent : Theme.tertiary))
                                            .frame(width: 8, height: 8)
                                            .padding(.top, 5)
                                    }
                                }

                                if let headline = outcome.agentHeadline ?? outcome.ruleNextStep, !headline.isEmpty {
                                    Text(headline)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(Theme.muted)
                                        .lineLimit(3)
                                        .multilineTextAlignment(.leading)
                                }

                                Spacer(minLength: 8)

                                HStack(spacing: 12) {
                                    Label("\(outcome.openTaskCount) 待办", systemImage: "checklist")
                                    Label("\(outcome.materialCount) 资料", systemImage: "doc.text")
                                    Spacer()
                                    if let done = outcome.milestoneDone, let total = outcome.milestoneTotal, total > 0 {
                                        Text("里程碑 \(done)/\(total)")
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Theme.tertiary)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity, alignment: .topLeading)
                            .vitalHover(cornerRadius: 14)
                            .vitalCard(cornerRadius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Isolated energy log card so typing a mood tag never re-renders the Today task groups.
private struct TodayEnergyCard: View {
    let store: VitalStore
    @State private var selectedEnergy: Int = 4
    @State private var energyMood: String = ""
    @State private var showEnergyForm: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("精力与状态")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button(showEnergyForm ? "收起" : "记一笔") {
                    showEnergyForm.toggle()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }

            if let latest = store.todayEnergyLogs.first {
                HStack(spacing: 8) {
                    Text("最近：\(latest.energy)/5")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    if let mood = latest.mood, !mood.isEmpty {
                        Text(mood)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                    }
                }
            } else {
                Text("今天尚未记录精力状态")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
            }

            if showEnergyForm {
                HStack(spacing: 6) {
                    ForEach(1...5, id: \.self) { level in
                        Button {
                            selectedEnergy = level
                        } label: {
                            Text("\(level)")
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                .frame(width: 28, height: 28)
                                .background(selectedEnergy == level ? Theme.accent : Theme.surfaceSubtle, in: Circle())
                                .foregroundStyle(selectedEnergy == level ? Theme.onAccent : Theme.ink)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    VitalTextField(placeholder: "心情标签（可选，如专注/疲惫）", text: $energyMood, fontSize: 12.5, onSubmit: commit)
                    Button("保存", action: commit)
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                }
            }
        }
        .padding(16)
        .vitalCard(cornerRadius: 14)
    }

    private func commit() {
        let mood = energyMood
        energyMood = ""
        showEnergyForm = false
        Task { await store.logEnergy(level: selectedEnergy, mood: mood, note: nil) }
    }
}

private struct NewOutcomeSheet: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var saving: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建线程")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)
            VitalTextField(placeholder: "线程名称（如：macOS 原生版发布、年度健康计划）", text: $name, autoFocus: true, onSubmit: submit)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button("创建", action: submit)
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func submit() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            if await store.createOutcome(name: clean) != nil {
                dismiss()
            }
        }
    }
}

private struct OutcomeDetailSheet: View {
    let detail: OutcomeDetail
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: Bool = false
    @State private var renameText: String = ""
    @State private var busy: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if renaming {
                        HStack(spacing: 8) {
                            VitalTextField(placeholder: "线程名称", text: $renameText, autoFocus: true) {
                                commitRename()
                            }
                            Button("保存") { commitRename() }
                                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                                .disabled(busy || renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                            Button("取消") { renaming = false }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text(detail.outcome.name)
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(Theme.ink)
                            if detail.outcome.status != "open" {
                                Text("已关闭")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Theme.surfaceSubtle, in: Capsule())
                            }
                        }
                    }
                    if let next = detail.outcome.agentHeadline ?? detail.outcome.ruleNextStep {
                        Text(next)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                    }
                }
                Spacer()
                if !renaming {
                    Button("重命名") {
                        renameText = detail.outcome.name
                        renaming = true
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(busy)

                    if detail.outcome.status == "open" {
                        Button("关闭线程") {
                            busy = true
                            Task {
                                defer { busy = false }
                                _ = await store.closeOutcome(id: detail.outcome.id)
                            }
                        }
                        .buttonStyle(VitalDangerButtonStyle(compact: true))
                        .disabled(busy)
                    } else {
                        Button("重新打开") {
                            busy = true
                            Task {
                                defer { busy = false }
                                _ = await store.reopenOutcome(id: detail.outcome.id)
                            }
                        }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                        .disabled(busy)
                    }
                }
                Button("完成") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("关联任务（\(detail.tasks.count)）")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 8)
                        if detail.tasks.isEmpty {
                            Text("暂无关联任务")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.tertiary)
                                .padding(.horizontal, 8)
                        } else {
                            VStack(spacing: 2) {
                                ForEach(detail.tasks) { task in
                                    HStack(spacing: 8) {
                                        Button {
                                            Task {
                                                await store.toggleTaskCompletion(task)
                                                await store.openOutcomeDetail(detail.outcome.id, onlyIfOpen: true)
                                            }
                                        } label: {
                                            Image(systemName: task.status == .done ? "checkmark.circle.fill" : (task.status == .canceled ? "xmark.circle" : "circle"))
                                                .foregroundStyle(task.status == .done ? Theme.accent : (task.status == .canceled ? Theme.tertiary : Theme.priorityColor(task.priority)))
                                                .padding(.leading, 8)
                                                .padding(.vertical, 6)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(
                                            task.status == .done
                                                ? "标记「\(task.title)」为未完成"
                                                : (task.status == .canceled ? "重新打开「\(task.title)」" : "完成任务「\(task.title)」")
                                        )

                                        Button {
                                            store.selectedOutcomeDetail = nil
                                            dismiss()
                                            store.openTaskInspector(task: task, in: .today)
                                        } label: {
                                            HStack {
                                                Text(task.title)
                                                    .font(.system(size: 13.5))
                                                    .strikethrough(task.status == .done || task.status == .canceled)
                                                    .foregroundStyle((task.status == .done || task.status == .canceled) ? Theme.muted : Theme.ink)
                                                    .lineLimit(1)
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(Theme.tertiary)
                                            }
                                            .padding(.trailing, 8)
                                            .padding(.vertical, 6)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .vitalHover(cornerRadius: 8)
                                }
                            }
                        }
                    }

                    if !detail.habits.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("关联习惯（\(detail.habits.count)）")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 8)
                            VStack(spacing: 2) {
                                ForEach(detail.habits) { habit in
                                    let target = habit.effectiveTarget
                                    let done = habit.todayDone >= target
                                    HStack(spacing: 8) {
                                        Button {
                                            Task {
                                                await store.tickHabit(habit)
                                                await store.openOutcomeDetail(detail.outcome.id, onlyIfOpen: true)
                                            }
                                        } label: {
                                            Image(systemName: done ? "checkmark.circle.fill" : "plus.circle")
                                                .foregroundStyle(done ? Theme.accent : Theme.muted)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(done ? "习惯「\(habit.name)」今日已达标" : "习惯「\(habit.name)」今日打卡")
                                        .disabled(!habit.active || done)

                                        Text(habit.name)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(habit.active ? Theme.ink : Theme.muted)
                                        Spacer()
                                        Text("\(habit.todayDone)/\(target)")
                                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                                            .foregroundStyle(done ? Theme.accent : Theme.muted)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .vitalHover(cornerRadius: 8)
                                }
                            }
                        }
                    }

                    if !detail.materials.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("关联收集资料（\(detail.materials.count)）")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 8)
                            VStack(spacing: 2) {
                                ForEach(detail.materials) { mat in
                                    Button {
                                        store.selectedOutcomeDetail = nil
                                        dismiss()
                                        Task { await store.openInboxItemDeepLink(itemId: mat.id) }
                                    } label: {
                                        HStack(alignment: .top, spacing: 8) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(mat.title)
                                                    .font(.system(size: 13.5, weight: .medium))
                                                    .foregroundStyle(Theme.ink)
                                                    .lineLimit(1)
                                                if let ex = mat.excerpt, !ex.isEmpty {
                                                    Text(ex)
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(Theme.muted)
                                                        .lineLimit(2)
                                                }
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(Theme.tertiary)
                                                .padding(.top, 3)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .vitalHover(cornerRadius: 8)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 20)
            }
        }
        .frame(width: 560, height: 480)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func commitRename() {
        let clean = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            if await store.renameOutcome(id: detail.outcome.id, name: clean) {
                renaming = false
            }
        }
    }
}

extension OutcomeDetail: Identifiable {
    var id: String { outcome.id }
}
