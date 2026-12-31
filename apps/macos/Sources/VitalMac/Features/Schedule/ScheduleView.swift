import SwiftUI

struct ScheduleView: View {
    @ObservedObject var store: VitalStore
    @State private var showNewEventSheet: Bool = false
    @State private var eventTitle: String = ""
    @State private var eventStart: Date = Date()
    @State private var eventEnd: Date = Date().addingTimeInterval(3600)
    @State private var eventAllDay: Bool = false

    private let hourHeight: CGFloat = 54

    private var visibleDays: [Date] {
        let cal = Calendar.current
        if store.scheduleMode == .day {
            return [cal.startOfDay(for: store.scheduleAnchorDate)]
        }
        let weekday = cal.component(.weekday, from: store.scheduleAnchorDate)
        let offset = store.weekStartsOnMonday ? ((weekday + 5) % 7) : (weekday - 1)
        let firstDay = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: store.scheduleAnchorDate))
            ?? cal.startOfDay(for: store.scheduleAnchorDate)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: firstDay) }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbarHeader
            Divider().overlay(Theme.hairline)
            allDayStrip
            Divider().overlay(Theme.hairline)
            timelineGrid
        }
        .background(Theme.canvas)
        .sheet(isPresented: $showNewEventSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("新建日程")
                    .font(.system(size: 16, weight: .bold))
                TextField("日程标题", text: $eventTitle)
                    .textFieldStyle(.roundedBorder)
                DatePicker("开始时间", selection: $eventStart, displayedComponents: eventAllDay ? [.date] : [.date, .hourAndMinute])
                    .onChange(of: eventStart) { _, next in
                        if eventEnd <= next {
                            eventEnd = next.addingTimeInterval(3600)
                        }
                    }
                if !eventAllDay {
                    DatePicker("结束时间", selection: $eventEnd, in: eventStart..., displayedComponents: [.date, .hourAndMinute])
                }
                Toggle("全天日程", isOn: $eventAllDay)
                    .toggleStyle(.checkbox)
                HStack {
                    Spacer()
                    Button("取消") { showNewEventSheet = false }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("创建") {
                        let t = eventTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty else { return }
                        showNewEventSheet = false
                        eventTitle = ""
                        Task {
                            _ = await store.createTaskQuick(
                                title: t,
                                dueYmd: eventAllDay ? VitalDate.ymd(eventStart) : nil,
                                dueAt: eventAllDay ? nil : eventEnd,
                                startAt: eventAllDay ? nil : eventStart,
                                isAllDay: eventAllDay
                            )
                            await store.refreshSchedule()
                        }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(eventTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 380)
        }
    }

    private var toolbarHeader: some View {
        HStack(spacing: 12) {
            Text("日程")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.ink)

            HStack(spacing: 4) {
                Button { shiftPeriod(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 24, height: 24)
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                Button("今天") {
                    store.scheduleAnchorDate = Date()
                    Task { await store.refreshSchedule() }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                Button { shiftPeriod(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 24, height: 24)
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }

            if let first = visibleDays.first, let last = visibleDays.last {
                Text(store.scheduleMode == .day ? VitalDate.fullHeader(first) : "\(VitalDate.shortDate(first)) – \(VitalDate.shortDate(last))")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: store.calendarSyncEnabled ? "calendar.badge.checkmark" : "calendar")
                    .foregroundStyle(store.calendarSyncEnabled ? Theme.accent : Theme.muted)
                Text(store.calendarSyncEnabled ? store.calendarSyncStatus : "系统日历同步未开启")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                Button(store.calendarSyncEnabled ? "立即同步" : "开启同步") {
                    if !store.calendarSyncEnabled {
                        store.calendarSyncEnabled = true
                    } else {
                        Task { await store.syncMacCalendarNow(requestPermissionIfNeeded: true, forceUpload: true) }
                    }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            }

            Picker("", selection: $store.scheduleMode) {
                ForEach(VitalStore.ScheduleMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 96)
            .onChange(of: store.scheduleMode) { _, _ in
                Task { await store.refreshSchedule() }
            }

            Button {
                openCreateSheet(at: Date(), allDay: false)
            } label: {
                Label("新建日程", systemImage: "plus")
            }
            .buttonStyle(VitalPrimaryButtonStyle(compact: true))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Theme.surface)
    }

    private var allDayStrip: some View {
        HStack(spacing: 0) {
            Text("全天")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
                .frame(width: 56, alignment: .trailing)
                .padding(.trailing, 8)

            ForEach(visibleDays, id: \.self) { day in
                let key = VitalDate.ymd(day)
                let isToday = key == VitalDate.ymd()
                let allDayItems = store.calendarInstances.filter { inst in
                    inst.isAllDay && VitalDate.parseISO(inst.occurrenceAt).map { VitalDate.ymd($0) == key } == true
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(VitalDate.dayHeader(day))
                        .font(.system(size: 12, weight: isToday ? .bold : .medium))
                        .foregroundStyle(isToday ? Theme.accent : Theme.muted)
                    ForEach(allDayItems.prefix(3)) { item in
                        Button {
                            openInstanceInTodos(item)
                        } label: {
                            Text(item.title)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    (item.calendarKey != nil ? Theme.warningSoft : Theme.selected),
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    openCreateSheet(at: day, allDay: true)
                }
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                }
            }
        }
        .background(Theme.surface)
    }

    private var timelineGrid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    // Hour rows
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            HStack(alignment: .top, spacing: 0) {
                                Text(String(format: "%02d:00", hour))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Theme.tertiary)
                                    .frame(width: 56, alignment: .trailing)
                                    .padding(.trailing, 8)
                                    .offset(y: -6)
                                VStack {
                                    Divider().overlay(Theme.hairline)
                                    Spacer()
                                }
                            }
                            .frame(height: hourHeight)
                            .id("hour-\(hour)")
                        }
                    }

                    // Day columns with click-to-create slots and non-overlapping column blocks
                    HStack(spacing: 0) {
                        Color.clear.frame(width: 64)
                        ForEach(visibleDays, id: \.self) { day in
                            dayTimelineColumn(day)
                        }
                    }
                }
                .padding(.vertical, 10)
            }
            .onAppear {
                let currentHour = Calendar.current.component(.hour, from: Date())
                let targetHour = max(7, min(18, currentHour - 2))
                proxy.scrollTo("hour-\(targetHour)", anchor: .top)
            }
        }
    }

    private func dayTimelineColumn(_ day: Date) -> some View {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: day)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let isToday = VitalDate.ymd(day) == VitalDate.ymd()
        let placements = ScheduleLayout.layoutDayEvents(store.calendarInstances, dayStart: dayStart, dayEnd: dayEnd)

        return GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Clickable empty hour slots
                VStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { hour in
                        Color.clear
                            .frame(height: hourHeight)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if let slot = cal.date(byAdding: .hour, value: hour, to: dayStart) {
                                    openCreateSheet(at: slot, allDay: false)
                                }
                            }
                    }
                }
                .overlay(alignment: .leading) {
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                }

                // Side-by-side non-overlapping timed event blocks
                let usableWidth = max(44, geo.size.width - 8)
                ForEach(placements) { block in
                    let colWidth = usableWidth / CGFloat(block.columnCount)
                    let xOffset = 4 + CGFloat(block.column) * colWidth
                    let blockWidth = max(28, colWidth - (block.columnCount > 1 ? 3 : 0))
                    let topMinutes = block.start.timeIntervalSince(dayStart) / 60.0
                    let durationMinutes = max(25.0, block.end.timeIntervalSince(block.start) / 60.0)
                    let y = CGFloat(topMinutes / 60.0) * hourHeight
                    let h = CGFloat(durationMinutes / 60.0) * hourHeight
                    let isCalendarMirror = (block.instance.calendarKey != nil)

                    Button {
                        openInstanceInTodos(block.instance)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(block.instance.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(h < 36 ? 1 : 2)
                            if h >= 36 {
                                Text("\(VitalDate.shortTime(block.start)) – \(VitalDate.shortTime(block.end))")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(Theme.muted)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .frame(width: blockWidth, height: max(22, h - 2), alignment: .topLeading)
                        .background(
                            (isCalendarMirror ? Theme.warningSoft : Theme.selected),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isCalendarMirror ? Theme.warning.opacity(0.35) : Theme.accent.opacity(0.3), lineWidth: 0.75)
                        )
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(isCalendarMirror ? Theme.warning : Theme.accent)
                                .frame(width: 3)
                                .padding(.vertical, 3)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("在待办中查看详情") {
                            openInstanceInTodos(block.instance)
                        }
                        if !isCalendarMirror {
                            Button("推迟 30 分钟") {
                                shiftInstance(block, bySeconds: 1800)
                            }
                            Button("推迟到明天此时") {
                                shiftInstance(block, bySeconds: 86_400)
                            }
                        } else {
                            Text("系统日历镜像（只读）")
                        }
                    }
                    .offset(x: xOffset, y: y)
                }

                if isToday {
                    // Only the lightweight red indicator subscribes to 60s ticks (grid layout stays static).
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        let mins = context.date.timeIntervalSince(dayStart) / 60.0
                        let nowY = CGFloat(mins / 60.0) * hourHeight
                        HStack(spacing: 0) {
                            Circle().fill(Theme.danger).frame(width: 7, height: 7)
                            Rectangle().fill(Theme.danger).frame(height: 1.5)
                        }
                        .allowsHitTesting(false)
                        .offset(x: -3, y: nowY - 3)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: hourHeight * 24)
    }

    private func openCreateSheet(at start: Date, allDay: Bool) {
        eventTitle = ""
        eventStart = start
        eventEnd = start.addingTimeInterval(3600)
        eventAllDay = allDay
        showNewEventSheet = true
    }

    private func shiftInstance(_ block: ScheduleBlockPlacement, bySeconds: TimeInterval) {
        Task {
            var target = store.tasks.first(where: { $0.id == block.instance.taskId })
            if target == nil {
                target = await store.reloadSingleTask(id: block.instance.taskId)
            }
            guard let existing = target else { return }
            if existing.recurrenceKind != nil || existing.recurrence != nil {
                store.showToast("重复日程请点击进入待办详情调整基准时间", isError: true)
                return
            }
            var fields: [String: Any] = ["isAllDay": false]
            if block.instance.endsAt != nil {
                fields["startAt"] = VitalDate.formatISO(block.start.addingTimeInterval(bySeconds))
                fields["dueAt"] = VitalDate.formatISO(block.end.addingTimeInterval(bySeconds))
            } else if let origDue = VitalDate.parseISO(existing.dueAt) {
                fields["dueAt"] = VitalDate.formatISO(origDue.addingTimeInterval(bySeconds))
            } else {
                fields["dueAt"] = VitalDate.formatISO(block.start.addingTimeInterval(bySeconds))
            }
            _ = await store.updateTask(existing, fields: fields)
            await store.refreshSchedule()
            await store.refreshTodaySchedule()
        }
    }

    private func shiftPeriod(_ delta: Int) {
        let step = store.scheduleMode == .day ? delta : delta * 7
        if let next = Calendar.current.date(byAdding: .day, value: step, to: store.scheduleAnchorDate) {
            store.scheduleAnchorDate = next
            Task { await store.refreshSchedule() }
        }
    }

    private func openInstanceInTodos(_ inst: CalendarInstance) {
        store.activeSection = .todos
        Task { await store.openTaskDeepLink(listId: inst.listId, taskId: inst.taskId) }
    }
}
