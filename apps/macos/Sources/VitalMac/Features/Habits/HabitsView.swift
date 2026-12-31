import SwiftUI

struct HabitsView: View {
    @ObservedObject var store: VitalStore
    @State private var showCreateSheet: Bool = false
    @State private var newName: String = ""
    @State private var newKind: String = "daily"
    @State private var newTargetCount: Int = 3

    private var last35Days: [String] {
        let cal = Calendar.current
        let today = Date()
        return (0..<35).reversed().compactMap { offset in
            cal.date(byAdding: .day, value: -offset, to: today).map { VitalDate.ymd($0) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("习惯")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Theme.ink)
                        Text("每日打卡与近 5 周连续轨迹")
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
                        newName = ""
                        newKind = "daily"
                        newTargetCount = 3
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
                            habitCard(habit)
                        }
                    }
                }
            }
            .padding(24)
        }
        .background(Theme.canvas)
        .sheet(isPresented: $showCreateSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("新建习惯")
                    .font(.system(size: 16, weight: .bold))
                TextField("习惯名称（如：早起喝水、阅读 30 分钟）", text: $newName)
                    .textFieldStyle(.roundedBorder)
                Picker("类型", selection: $newKind) {
                    Text("每日一次").tag("daily")
                    Text("按次计数").tag("count")
                }
                .pickerStyle(.segmented)
                if newKind == "count" {
                    Stepper("每日目标：\(newTargetCount) 次", value: $newTargetCount, in: 2...30)
                        .font(.system(size: 13))
                }
                HStack {
                    Spacer()
                    Button("取消") { showCreateSheet = false }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("创建") {
                        let name = newName
                        let kind = newKind
                        let count = newKind == "count" ? newTargetCount : nil
                        showCreateSheet = false
                        Task { await store.createHabit(name: name, kind: kind, targetCount: count) }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 360)
        }
    }

    private func habitCard(_ habit: VitalHabit) -> some View {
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

                VStack(alignment: .leading, spacing: 2) {
                    Text(habit.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(habit.kind == "count" ? "今日进度 \(habit.todayDone)/\(target) 次" : (done ? "今日已完成" : "今日未打卡"))
                        .font(.system(size: 12))
                        .foregroundStyle(done ? Theme.accent : Theme.muted)
                }

                Spacer()

                Menu {
                    Button("今日打卡 +1") {
                        Task { await store.tickHabit(habit) }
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

            // 5-week (35 days) mini heatmap grid
            let gridCols = Array(repeating: GridItem(.flexible(minimum: 10, maximum: 20), spacing: 4), count: 7)
            LazyVGrid(columns: gridCols, spacing: 4) {
                ForEach(last35Days, id: \.self) { dayKey in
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
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
