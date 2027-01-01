import SwiftUI

struct TodayView: View {
    @ObservedObject var store: VitalStore
    @State private var showNewOutcomeSheet: Bool = false

    private struct TodayBuckets {
        let overdue: [VitalTask]
        let regular: [VitalTask]
        let done: [VitalTask]
        var openCount: Int { overdue.count + regular.count }
    }

    private func computeTodayBuckets() -> TodayBuckets {
        // Exclude habit instances (`habitId != nil`) so habits live exclusively in the right-hand Today Habits card
        // and open task counts match server `pulse`/`taskTotal`.
        let all = (store.todayDashboard?.tasks ?? []).filter { $0.habitId == nil }
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = store.userTimeZone
        let todayStart = cal.startOfDay(for: now)
        let todayKey = VitalDate.ymd(now, timeZone: store.userTimeZone)
        var overdue: [VitalTask] = []
        var regular: [VitalTask] = []
        var doneMap: [String: VitalTask] = Dictionary(
            store.todayCompletedTasks.filter { task in
                guard task.habitId == nil && task.deletedAt == nil else { return false }
                guard let compAt = VitalDate.parseISO(task.completedAt) else { return false }
                return VitalDate.ymd(compAt, timeZone: store.userTimeZone) == todayKey
            }.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for t in all {
            switch t.status {
            case .done:
                doneMap[t.id] = t
            case .todo, .doing:
                if let due = VitalDate.parseISO(t.dueAt),
                   (t.isAllDay ? (cal.startOfDay(for: due) < todayStart) : (due < now)) {
                    overdue.append(t)
                } else {
                    regular.append(t)
                }
            case .canceled:
                break
            }
        }
        let done = doneMap.values.sorted { ($0.completedAt ?? $0.updatedAt) > ($1.completedAt ?? $1.updatedAt) }
        return TodayBuckets(overdue: overdue, regular: regular, done: done)
    }

    var body: some View {
        let buckets = computeTodayBuckets()
        let drawerOpen = (store.todayInspectorTaskId != nil)
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        headerSection(openCount: buckets.openCount)
                        TodayQuickAddBar(store: store)
                        if let dash = store.todayDashboard, !dash.now.recommendations.isEmpty && !dash.now.quiet {
                            nowRecommendationCard(dash.now)
                        }

                        // Main 2-column desktop overview
                        HStack(alignment: .top, spacing: 18) {
                            VStack(alignment: .leading, spacing: 16) {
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
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.warning.opacity(0.3), lineWidth: 1))
                                }
                                if !buckets.overdue.isEmpty {
                                    taskGroupCard(title: "已逾期", count: buckets.overdue.count, accent: Theme.danger, items: buckets.overdue)
                                }
                                taskGroupCard(title: "今日待办", count: buckets.regular.count, accent: Theme.accent, items: buckets.regular)
                                if !buckets.done.isEmpty {
                                    taskGroupCard(title: "今日已完成", count: buckets.done.count, accent: Theme.muted, items: buckets.done)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                            VStack(alignment: .leading, spacing: 16) {
                                habitsStripCard
                                TodayEnergyCard(store: store)
                                todayCalendarCard
                            }
                            .frame(width: 296, alignment: .topLeading)
                        }

                        threadsGridSection
                    }
                    .padding(24)
                }
                .background(Theme.canvas)

                if drawerOpen {
                    Color.black.opacity(0.18)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            withAnimation(.easeOut(duration: 0.16)) {
                                store.closeTodayInspector()
                            }
                        }
                        .transition(.opacity)

                    let drawerWidth = min(500, max(400, geo.size.width * 0.48))
                    todayInspectorDrawer
                        .frame(width: drawerWidth)
                        .frame(maxHeight: .infinity)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Theme.hairline, lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.22), radius: 22, x: -4, y: 4)
                        .padding(10)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.18), value: drawerOpen)
        }
        .sheet(item: $store.selectedOutcomeDetail) { detail in
            OutcomeDetailSheet(detail: detail, store: store)
        }
        .sheet(isPresented: $showNewOutcomeSheet) {
            NewOutcomeSheet(store: store)
        }
    }

    @ViewBuilder
    private var todayInspectorDrawer: some View {
        if let inspected = store.inspectedTodayTask {
            TaskDetailEditor(
                task: inspected,
                store: store,
                isDrawer: true,
                onSelectTask: { targetId in
                    Task { await store.openTodayInspector(taskId: targetId) }
                },
                onOpenInTodos: {
                    let targetList = inspected.listId
                    let targetId = inspected.id
                    store.closeTodayInspector()
                    store.activeSection = .todos
                    Task { await store.openTaskDeepLink(listId: targetList, taskId: targetId) }
                },
                onClose: {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    withAnimation(.easeOut(duration: 0.16)) {
                        store.closeTodayInspector()
                    }
                }
            )
            .id(inspected.id)
        } else {
            VStack(spacing: 10) {
                HStack {
                    Spacer()
                    Button {
                        store.closeTodayInspector()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.escape, modifiers: [])
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                Spacer()
                ProgressView("加载任务详情…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                Spacer()
            }
        }
    }

    private func headerSection(openCount: Int) -> some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("今天")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Text(VitalDate.fullHeader())
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            }

            Spacer()

            if let pulse = store.todayDashboard?.pulse {
                HStack(spacing: 10) {
                    pulseChip(icon: "checkmark.circle", label: "今日待办", value: "\(store.todayDashboard?.taskTotal ?? openCount)") {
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
            }

            Button {
                Task { await store.refreshToday() }
            } label: {
                if store.loadingToday {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.muted)
                }
            }
            .buttonStyle(.plain)
            .help("刷新今日总览 (⌘R)")
            .padding(.leading, 6)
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
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

        if let action {
            Button(action: action) { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }

    private func nowRecommendationCard(_ now: TodayNow) -> some View {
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
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        Task { await store.openTodayInspector(taskId: rec.taskId) }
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
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func taskGroupCard(title: String, count: Int, accent: Color, items: [VitalTask]) -> some View {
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

            if items.isEmpty {
                Text("今日待办已清空，享受专注时间。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, task in
                        todayTaskRow(task)
                        if index < items.count - 1 {
                            Divider().overlay(Theme.hairline).padding(.leading, 32)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func todayTaskRow(_ task: VitalTask) -> some View {
        let isInspecting = (store.todayInspectorTaskId == task.id)
        return HStack(spacing: 10) {
            Button {
                Task { await store.toggleTaskCompletion(task) }
            } label: {
                Image(systemName: task.status == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(task.status == .done ? Theme.accent : Theme.priorityColor(task.priority))
            }
            .buttonStyle(.plain)

            Button {
                NSApp.keyWindow?.makeFirstResponder(nil)
                withAnimation(.easeOut(duration: 0.18)) {
                    store.openTodayInspector(task: task)
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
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
                        }
                        if task.calendarKey != nil {
                            Text("系统日历镜像")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    Spacer()
                    if let due = VitalDate.relativeDueLabel(dueAt: task.dueAt, isAllDay: task.isAllDay, timeZone: store.userTimeZone) {
                        Text(due.text)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(due.overdue && task.status != .done ? Theme.danger : Theme.muted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, isInspecting ? 8 : 0)
        .padding(.vertical, 8)
        .background(isInspecting ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contextMenu {
            Button("在右侧浮层编辑") {
                withAnimation(.easeOut(duration: 0.18)) {
                    store.openTodayInspector(task: task)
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
            Button("推迟到明天") {
                let tmr = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                let fields = TodosView.rescheduleFields(for: task, targetDay: tmr)
                Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
            }
            Button("在待办页查看") {
                store.closeTodayInspector()
                store.activeSection = .todos
                Task { await store.openTaskDeepLink(listId: task.listId, taskId: task.id) }
            }
            Divider()
            Button("删除任务", role: .destructive) {
                Task { await store.deleteTask(task) }
            }
        }
    }

    private var habitsStripCard: some View {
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
            if store.habits.isEmpty {
                Text("暂无进行中的习惯")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(store.habits.filter(\.active).prefix(6)) { habit in
                    let target = habit.targetCount ?? max(1, habit.todayTotal)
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

                        Text(habit.name)
                            .font(.system(size: 13.5))
                            .foregroundStyle(completed ? Theme.muted : Theme.ink)
                            .lineLimit(1)
                        Spacer()
                        Text("\(habit.todayDone)/\(target)")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(completed ? Theme.accent : Theme.muted)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private var todayCalendarCard: some View {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        // Strictly read the dedicated today snapshot and use interval overlap so overnight events into today appear.
        let todayEvents = store.todayCalendarInstances.filter { inst in
            guard let start = VitalDate.parseISO(inst.occurrenceAt) else { return false }
            let end = VitalDate.parseISO(inst.endsAt) ?? start
            return start < todayEnd && (end > todayStart || start >= todayStart)
        }
        return VStack(alignment: .leading, spacing: 10) {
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
            if todayEvents.isEmpty {
                Text("今日无时段日程")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
            } else {
                ForEach(todayEvents.prefix(5)) { ev in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(ev.calendarKey != nil ? Theme.warning : Theme.accent)
                            .frame(width: 3, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ev.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            if ev.isAllDay {
                                Text("全天")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.muted)
                            } else if let s = VitalDate.parseISO(ev.occurrenceAt) {
                                let eStr = VitalDate.parseISO(ev.endsAt).map { " - \(VitalDate.shortTime($0))" } ?? ""
                                Text("\(VitalDate.shortTime(s))\(eStr)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                        Spacer()
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    /// Equal-height thread cards matching Vital Harmony & Web requirement (`maxHeight: .infinity`, footer pinned to bottom).
    private var threadsGridSection: some View {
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
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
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
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Isolated quick-add bar so typing never recomputes `TodayView` buckets.
private struct TodayQuickAddBar: View {
    @ObservedObject var store: VitalStore
    @State private var quickTitle: String = ""
    @State private var useAIQuick: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: useAIQuick ? "sparkles" : "plus.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(Theme.accent)
            TextField(useAIQuick ? "输入自然语言，如「明天下午三点开评审会 高优先级」…" : "快速添加一条今日待办（回车提交）…", text: $quickTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink)
                .onSubmit { submit() }

            VitalToggleChip(label: "AI 解析", icon: "sparkles", isOn: $useAIQuick)

            Button("添加") { submit() }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .disabled(quickTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func submit() {
        let text = quickTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        quickTitle = ""
        Task {
            _ = await store.createTaskQuick(
                title: text,
                useAI: useAIQuick,
                listId: useAIQuick ? SmartListId.today.rawValue : nil,
                dueYmd: useAIQuick ? nil : VitalDate.ymd(Date(), timeZone: store.userTimeZone)
            )
        }
    }
}

/// Isolated energy log card so typing a mood tag never re-renders the Today task groups.
private struct TodayEnergyCard: View {
    @ObservedObject var store: VitalStore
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
                                .background(selectedEnergy == level ? Theme.accent : Theme.surfaceMuted, in: Circle())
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
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func commit() {
        let mood = energyMood
        energyMood = ""
        showEnergyForm = false
        Task { await store.logEnergy(level: selectedEnergy, mood: mood, note: nil) }
    }
}

private struct NewOutcomeSheet: View {
    @ObservedObject var store: VitalStore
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
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: Bool = false
    @State private var renameText: String = ""
    @State private var busy: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                                    .background(Theme.surfaceMuted, in: Capsule())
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

            Divider().overlay(Theme.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("关联任务（\(detail.tasks.count)）")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    if detail.tasks.isEmpty {
                        Text("暂无关联任务")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.tertiary)
                    } else {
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
                                }
                                .buttonStyle(.plain)

                                Button {
                                    store.selectedOutcomeDetail = nil
                                    dismiss()
                                    store.openTodayInspector(task: task)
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
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if !detail.habits.isEmpty {
                        Divider().overlay(Theme.hairline)
                        Text("关联习惯（\(detail.habits.count)）")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        ForEach(detail.habits) { habit in
                            let target = habit.targetCount ?? max(1, habit.todayTotal)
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
                                .disabled(!habit.active || done)

                                Text(habit.name)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(habit.active ? Theme.ink : Theme.muted)
                                Spacer()
                                Text("\(habit.todayDone)/\(target)")
                                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                                    .foregroundStyle(done ? Theme.accent : Theme.muted)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if !detail.materials.isEmpty {
                        Divider().overlay(Theme.hairline)
                        Text("关联收集资料（\(detail.materials.count)）")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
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
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
        .padding(20)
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
