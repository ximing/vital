import AppKit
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
        store.todayStore.todayTasks.reduce(into: 0) { count, task in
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

                if !compact, let pulse = store.todayStore.todayPulse {
                    HStack(spacing: 10) {
                        pulseChips(pulse: pulse)
                    }
                }

                TodayRefreshButton(store: store)
            }

            if compact, let pulse = store.todayStore.todayPulse {
                VitalFlowLayout(spacing: 8, lineSpacing: 8) {
                    pulseChips(pulse: pulse)
                }
            }
        }
    }

    @ViewBuilder
    private func pulseChips(pulse: TodayPulse) -> some View {
        let openTotal = store.todayStore.todayTaskTotal ?? fallbackOpenCount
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
                if store.todayStore.loadingToday {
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
        if let now = store.todayStore.todayNow, !now.recommendations.isEmpty && !now.quiet {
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

            let activeOutcomes = store.todayStore.todayOutcomes
            if activeOutcomes.isEmpty {
                Text("还没有进行中的线程，可用来把相关待办、习惯和收集资料串联到一起。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .vitalCard(cornerRadius: 14)
            } else {
                let columns = [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: 12, alignment: .top)]
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(activeOutcomes) { outcome in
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

            if let latest = store.todayStore.todayEnergyLogs.first {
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
