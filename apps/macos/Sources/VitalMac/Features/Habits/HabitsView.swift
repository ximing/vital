import SwiftUI

struct HabitsView: View {
    @ObservedObject var store: VitalStore
    @State private var showCreateSheet: Bool = false
    @State private var editingHabit: VitalHabit?

    @State private var formName: String = ""
    @State private var formKind: String = "daily"
    @State private var formTargetCount: Int = 3
    @State private var formWindowStart: String = ""
    @State private var formWindowEnd: String = ""
    @State private var formActive: Bool = true
    @State private var formOutcomeId: String = ""
    @State private var submitting: Bool = false

    var body: some View {
        let days35 = VitalDate.recentYMDs(count: 35)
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
                        formName = ""
                        formKind = "daily"
                        formTargetCount = 3
                        formWindowStart = ""
                        formWindowEnd = ""
                        formActive = true
                        formOutcomeId = ""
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
                            habitCard(habit, days35: days35)
                        }
                    }
                }
            }
            .padding(24)
        }
        .background(Theme.canvas)
        .sheet(isPresented: $showCreateSheet) {
            habitFormSheet(title: "新建习惯", isEdit: false) {
                guard !submitting else { return }
                let name = formName
                let kind = formKind
                let count = formKind == "count" ? formTargetCount : nil
                let ws = formWindowStart.trimmingCharacters(in: .whitespaces)
                let we = formWindowEnd.trimmingCharacters(in: .whitespaces)
                let oid = formOutcomeId.isEmpty ? nil : formOutcomeId
                submitting = true
                Task {
                    defer { submitting = false }
                    let ok = await store.createHabit(
                        name: name,
                        kind: kind,
                        targetCount: count,
                        windowStart: ws.isEmpty ? nil : ws,
                        windowEnd: we.isEmpty ? nil : we,
                        outcomeId: oid
                    )
                    if ok { showCreateSheet = false }
                }
            }
        }
        .sheet(item: $editingHabit) { habit in
            habitFormSheet(title: "编辑习惯", isEdit: true) {
                guard !submitting else { return }
                let name = formName
                let count = habit.kind == "count" ? formTargetCount : nil
                let ws = formWindowStart.trimmingCharacters(in: .whitespaces)
                let we = formWindowEnd.trimmingCharacters(in: .whitespaces)
                let active = formActive
                let oid = formOutcomeId.isEmpty ? nil : formOutcomeId
                submitting = true
                Task {
                    defer { submitting = false }
                    let ok = await store.updateHabit(
                        habit,
                        name: name,
                        targetCount: count,
                        windowStart: ws.isEmpty ? nil : ws,
                        windowEnd: we.isEmpty ? nil : we,
                        active: active,
                        outcomeId: oid
                    )
                    if ok { editingHabit = nil }
                }
            }
        }
    }

    private func habitFormSheet(title: String, isEdit: Bool, onSave: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
            TextField("习惯名称（如：早起喝水、阅读 30 分钟）", text: $formName)
                .textFieldStyle(.roundedBorder)

            if !isEdit {
                Picker("类型", selection: $formKind) {
                    Text("每日一次").tag("daily")
                    Text("按次计数").tag("count")
                }
                .pickerStyle(.segmented)
            }

            if formKind == "count" {
                Stepper("每日目标：\(formTargetCount) 次", value: $formTargetCount, in: 1...99)
                    .font(.system(size: 13))
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("开始时间窗（可选 HH:mm）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                    TextField("07:00", text: $formWindowStart)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("结束时间窗（可选 HH:mm）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                    TextField("22:00", text: $formWindowEnd)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Text("关联线程")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                Spacer()
                Picker("", selection: $formOutcomeId) {
                    Text("无").tag("")
                    ForEach(store.outcomes) { o in
                        Text(o.name).tag(o.id)
                    }
                }
                .labelsHidden()
                .frame(width: 210)
            }

            if isEdit {
                Toggle("启用该习惯", isOn: $formActive)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13))
            }

            HStack {
                Spacer()
                Button("取消") {
                    showCreateSheet = false
                    editingHabit = nil
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                Button(isEdit ? "保存" : "创建") { onSave() }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(submitting || formName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 390)
    }

    private func habitCard(_ habit: VitalHabit, days35: [String]) -> some View {
        let target = habit.targetCount ?? max(1, habit.todayTotal)
        let done = habit.todayDone >= target
        let dayMap = store.habitCheckins[habit.id] ?? [:]

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    Task { await store.tickHabit(habit) }
                } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "plus.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(done ? Theme.accent : Theme.muted)
                }
                .buttonStyle(.plain)
                .disabled(!habit.active || done)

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
                                .background(Theme.surfaceMuted, in: Capsule())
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
                    Button("今日打卡 +1") {
                        Task { await store.tickHabit(habit) }
                    }
                    Button("编辑习惯…") {
                        formName = habit.name
                        formKind = habit.kind
                        formTargetCount = habit.targetCount ?? 3
                        formWindowStart = habit.windowStart ?? ""
                        formWindowEnd = habit.windowEnd ?? ""
                        formActive = habit.active
                        formOutcomeId = habit.outcomeId ?? ""
                        editingHabit = habit
                    }
                    Divider()
                    Button("删除习惯", role: .destructive) {
                        Task { await store.deleteHabit(habit) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Theme.muted)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            let gridCols = Array(repeating: GridItem(.flexible(minimum: 10, maximum: 20), spacing: 4), count: 7)
            LazyVGrid(columns: gridCols, spacing: 4) {
                ForEach(days35, id: \.self) { dayKey in
                    let count = dayMap[dayKey] ?? 0
                    let ratio = min(1.0, Double(count) / Double(max(1, target)))
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(count > 0 ? Theme.accent.opacity(0.28 + 0.72 * ratio) : Theme.surfaceMuted)
                        .frame(height: 14)
                        .help("\(dayKey)：完成 \(count)/\(target)")
                }
            }
        }
        .padding(16)
        .opacity(habit.active ? 1.0 : 0.72)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
