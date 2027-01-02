import SwiftUI

@MainActor
private final class HabitDays35Cache {
    private var lastKey: (dayKey: String, timeZoneId: String)?
    private var cached: [String] = []

    func days(dayKey: String, timeZone: TimeZone) -> [String] {
        let key = (dayKey, timeZone.identifier)
        if let last = lastKey, last == key {
            return cached
        }
        let anchor = VitalDate.parseYMD(dayKey, timeZone: timeZone) ?? Date()
        let result = VitalDate.recentYMDs(count: 35, now: anchor, timeZone: timeZone)
        lastKey = key
        cached = result
        return result
    }
}

struct HabitsView: View {
    let store: VitalStore
    @State private var showCreateSheet: Bool = false
    @State private var editingHabit: VitalHabit?
    @State private var deletingHabit: VitalHabit?
    @State private var daysCache = HabitDays35Cache()

    var body: some View {
        let days35 = daysCache.days(dayKey: store.currentDayKey, timeZone: store.userTimeZone)
        let checkins = store.habitCheckins
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("习惯")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Theme.ink)
                        Text("每日打卡、时间窗管理与近 5 周连续轨迹")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button {
                        Task { await store.refreshHabits() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Theme.muted)
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button {
                        showCreateSheet = true
                    } label: {
                        Label("新建习惯", systemImage: "plus")
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                }

                if store.loadingHabits && store.habits.isEmpty {
                    ProgressView().padding(.top, 40)
                } else if store.habits.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "repeat")
                            .font(.system(size: 30))
                            .foregroundStyle(Theme.tertiary)
                        Text("还没有习惯，点击右上角「新建习惯」开始记录")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    let cols = [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 14, alignment: .top)]
                    LazyVGrid(columns: cols, spacing: 14) {
                        ForEach(store.habits) { habit in
                            HabitCardView(
                                habit: habit,
                                days35: days35,
                                dayMap: checkins[habit.id] ?? [:],
                                onTick: {
                                    Task { await store.tickHabit(habit) }
                                },
                                onUndoTick: {
                                    Task { await store.undoHabitTick(habit) }
                                },
                                onEdit: {
                                    editingHabit = habit
                                },
                                onRequestDelete: {
                                    deletingHabit = habit
                                }
                            )
                            .equatable()
                        }
                    }
                }
            }
            .padding(24)
        }
        .background(Theme.canvas)
        .sheet(isPresented: $showCreateSheet) {
            HabitFormSheet(store: store, editingHabit: nil)
        }
        .sheet(item: $editingHabit) { habit in
            HabitFormSheet(store: store, editingHabit: habit)
        }
        .confirmationDialog(
            "删除习惯「\(deletingHabit?.name ?? "")」？",
            isPresented: Binding(
                get: { deletingHabit != nil },
                set: { if !$0 { deletingHabit = nil } }
            ),
            titleVisibility: .visible,
            presenting: deletingHabit
        ) { habit in
            Button("删除习惯", role: .destructive) {
                deletingHabit = nil
                Task { await store.deleteHabit(habit) }
            }
            Button("取消", role: .cancel) {
                deletingHabit = nil
            }
        } message: { _ in
            Text("删除后该习惯及其历史打卡记录将不再显示，此操作不可撤销。")
        }
    }
}

private struct HabitCardView: View, Equatable {
    let habit: VitalHabit
    let days35: [String]
    let dayMap: [String: Int]
    let onTick: () -> Void
    let onUndoTick: () -> Void
    let onEdit: () -> Void
    let onRequestDelete: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.habit == rhs.habit
            && lhs.days35 == rhs.days35
            && lhs.dayMap == rhs.dayMap
    }

    var body: some View {
        let target = habit.effectiveTarget
        let done = habit.todayDone >= target

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button(action: onTick) {
                    Image(systemName: done ? "checkmark.circle.fill" : "plus.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(done ? Theme.accent : Theme.muted)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .vitalHover(cornerRadius: 6)
                .disabled(!habit.active || done)
                .help(!habit.active ? "习惯已暂停" : (done ? "今日已达标（右键或菜单可撤销打卡）" : "今日打卡 +1"))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(habit.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(habit.active ? Theme.ink : Theme.muted)
                        if !habit.active {
                            Text("已暂停")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.tertiary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Theme.surfaceSubtle, in: Capsule())
                        }
                    }
                    HStack(spacing: 8) {
                        Text(habit.kind == "count" ? "今日进度 \(habit.todayDone)/\(target) 次" : (done ? "今日已完成" : "今日未打卡"))
                            .foregroundStyle(done ? Theme.accent : Theme.muted)
                        if let ws = habit.windowStart, let we = habit.windowEnd, !ws.isEmpty, !we.isEmpty {
                            Text("\(ws)–\(we)")
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    .font(.system(size: 12))
                }

                Spacer()

                Menu {
                    Button("今日打卡 +1", action: onTick)
                        .disabled(!habit.active || done)
                    Button("撤销今日最近一次打卡", action: onUndoTick)
                        .disabled(habit.todayDone <= 0)
                    Button("编辑习惯…", action: onEdit)
                    Divider()
                    Button("删除习惯", role: .destructive, action: onRequestDelete)
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Theme.muted)
                        .frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .vitalHover(cornerRadius: 6)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(0..<5, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(0..<7, id: \.self) { col in
                            let idx = row * 7 + col
                            if idx < days35.count {
                                let dayKey = days35[idx]
                                let count = dayMap[dayKey] ?? 0
                                let ratio = min(1.0, Double(count) / Double(max(1, target)))
                                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                    .fill(count > 0 ? Theme.accent.opacity(0.28 + 0.72 * ratio) : Theme.surfaceSubtle)
                                    .frame(minWidth: 10, maxWidth: 20, minHeight: 14, maxHeight: 14)
                                    .help("\(dayKey)：完成 \(count)/\(target)")
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .opacity(habit.active ? 1.0 : 0.72)
        .vitalCard(cornerRadius: 14)
    }
}

/// Isolated modal view so typing in the habit form never re-renders all N × 35 heatmap cells in `HabitsView`.
private struct HabitFormSheet: View {
    let store: VitalStore
    let editingHabit: VitalHabit?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var kind: String = "daily"
    @State private var targetCount: Int = 3
    @State private var windowStart: String = ""
    @State private var windowEnd: String = ""
    @State private var active: Bool = true
    @State private var outcomeId: String = ""
    @State private var submitting: Bool = false

    private var isEdit: Bool { editingHabit != nil }

    private var windowValidationError: String? {
        let ws = windowStart.trimmingCharacters(in: .whitespaces)
        let we = windowEnd.trimmingCharacters(in: .whitespaces)
        if ws.isEmpty && we.isEmpty { return nil }
        if ws.isEmpty != we.isEmpty {
            return "时间窗需同时填写开始和结束时间，或两者都留空"
        }
        guard let ns = VitalStore.normalizedHHMM(ws), let ne = VitalStore.normalizedHHMM(we) else {
            return "请使用 HH:mm 格式（如 07:00 与 22:00）"
        }
        if ns >= ne {
            return "结束时间窗必须晚于开始时间窗"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEdit ? "编辑习惯" : "新建习惯")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)

            VitalTextField(placeholder: "习惯名称（如：早起喝水、阅读 30 分钟）", text: $name, autoFocus: true) {
                submit()
            }

            if !isEdit {
                VitalSegmentedControl(
                    options: [
                        VitalSegmentedOption(value: "daily", label: "每日一次"),
                        VitalSegmentedOption(value: "count", label: "按次计数"),
                    ],
                    selection: $kind
                )
            }

            if kind == "count" {
                VitalStepper(label: "每日目标", value: $targetCount, range: 1...99, unit: " 次")
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("开始时间窗（可选 HH:mm）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                    VitalTextField(placeholder: "07:00", text: $windowStart, fontSize: 12.5, monospaced: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("结束时间窗（可选 HH:mm）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                    VitalTextField(placeholder: "22:00", text: $windowEnd, fontSize: 12.5, monospaced: true)
                }
            }

            if let err = windowValidationError {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.danger)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("关联线程")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                VitalDropdown(
                    options: [VitalMenuOption(value: "", label: "无")]
                        + store.outcomes.map { VitalMenuOption(value: $0.id, label: $0.name, icon: "point.3.connected.trianglepath.dotted") },
                    selection: $outcomeId,
                    placeholder: "无",
                    fallbackLabel: "已关闭线程",
                    leadingIcon: "point.3.connected.trianglepath.dotted"
                )
            }

            if isEdit {
                VitalCheckbox(label: "启用该习惯", isOn: $active)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button(isEdit ? "保存" : "创建") { submit() }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(submitting || name.trimmingCharacters(in: .whitespaces).isEmpty || windowValidationError != nil)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            if let habit = editingHabit {
                name = habit.name
                kind = habit.kind
                targetCount = habit.targetCount ?? 3
                windowStart = habit.windowStart ?? ""
                windowEnd = habit.windowEnd ?? ""
                active = habit.active
                outcomeId = habit.outcomeId ?? ""
            }
        }
    }

    private func submit() {
        guard !submitting else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        let ws = windowStart.trimmingCharacters(in: .whitespaces)
        let we = windowEnd.trimmingCharacters(in: .whitespaces)
        let oid = outcomeId.isEmpty ? nil : outcomeId
        submitting = true
        Task {
            defer { submitting = false }
            let ok: Bool
            if let habit = editingHabit {
                ok = await store.updateHabit(
                    habit,
                    name: cleanName,
                    targetCount: habit.kind == "count" ? targetCount : nil,
                    windowStart: ws.isEmpty ? nil : ws,
                    windowEnd: we.isEmpty ? nil : we,
                    active: active,
                    outcomeId: oid
                )
            } else {
                ok = await store.createHabit(
                    name: cleanName,
                    kind: kind,
                    targetCount: kind == "count" ? targetCount : nil,
                    windowStart: ws.isEmpty ? nil : ws,
                    windowEnd: we.isEmpty ? nil : we,
                    outcomeId: oid
                )
            }
            if ok { dismiss() }
        }
    }
}
