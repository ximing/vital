import AppKit
import SwiftUI

struct ScheduleView: View {
    let store: VitalStore
    @State private var draftSheetContext: NewEventContext?
    @State private var expandedAllDayKey: String?
    @State private var layoutCache = ScheduleLayout.Cache()

    private struct NewEventContext: Identifiable {
        let id = UUID()
        let start: Date
        let allDay: Bool
    }

    private let hourHeight: CGFloat = 54

    private var tzCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = store.userTimeZone
        return c
    }

    private var visibleDays: [Date] {
        let cal = tzCalendar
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
        let _ = store.currentDayKey
        let days = visibleDays
        let cal = tzCalendar
        let columns = layoutCache.layout(
            store.calendarInstances,
            revision: store.calendarInstancesRevision,
            days: days,
            calendar: cal
        )
        let inspectingTaskId = store.isInspectorOpen(in: .schedule) ? store.todayInspectorTaskId : nil
        VStack(spacing: 0) {
            ScheduleToolbarHeaderView(
                store: store,
                visibleDays: days,
                onShiftPeriod: { shiftPeriod($0) },
                onNewEvent: { draftSheetContext = NewEventContext(start: Date(), allDay: false) }
            )
            allDayStrip(columns, inspectingTaskId: inspectingTaskId)
            VitalDivider(style: .pane, axis: .horizontal)
            timelineGrid(columns, inspectingTaskId: inspectingTaskId)
        }
        .background(Theme.canvas)
        .taskInspectorDrawer(store: store, section: .schedule)
        .sheet(item: $draftSheetContext) { ctx in
            NewScheduleEventSheet(store: store, initialStart: ctx.start, initialAllDay: ctx.allDay)
        }
    }

    private func allDayStrip(_ columns: [ScheduleLayout.Day], inspectingTaskId: String?) -> some View {
        let todayKey = VitalDate.ymd(Date(), timeZone: store.userTimeZone)
        return HStack(spacing: 0) {
            Text("全天")
                .font(.system(size: 11))
                .foregroundStyle(Theme.tertiary)
                .frame(width: 56, alignment: .trailing)
                .padding(.trailing, 8)

            ForEach(columns) { column in
                let day = column.start
                let dayKey = VitalDate.ymd(day, timeZone: store.userTimeZone)
                let isToday = dayKey == todayKey
                let allDayItems = column.allDay
                VStack(alignment: .leading, spacing: 4) {
                    Text(VitalDate.dayHeader(day, timeZone: store.userTimeZone))
                        .font(.system(size: 12, weight: isToday ? .bold : .medium))
                        .foregroundStyle(isToday ? Theme.accent : Theme.muted)
                    ForEach(allDayItems.prefix(3)) { item in
                        ScheduleAllDayChipView(
                            item: item,
                            isInspecting: inspectingTaskId == item.taskId,
                            store: store,
                            style: .strip,
                            onDismissPopover: nil,
                            onOpenInDrawer: { openInstanceInDrawer($0) },
                            onOpenInTodos: { openInstanceInTodos($0) },
                            onToggleCompletion: { toggleInstanceCompletion($0) },
                            onReschedule: { rescheduleAllDayInstance($0, mode: $1) },
                            onDelete: { deleteInstance($0) }
                        )
                    }
                    if allDayItems.count > 3 {
                        Button {
                            expandedAllDayKey = dayKey
                        } label: {
                            Text("+\(allDayItems.count - 3) 更多")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: Binding(
                            get: { expandedAllDayKey == dayKey },
                            set: { if !$0 { expandedAllDayKey = nil } }
                        ), arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(VitalDate.dayHeader(day, timeZone: store.userTimeZone)) 全部全天日程（\(allDayItems.count)）")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(Theme.ink)
                                ForEach(allDayItems) { item in
                                    ScheduleAllDayChipView(
                                        item: item,
                                        isInspecting: inspectingTaskId == item.taskId,
                                        store: store,
                                        style: .popover,
                                        onDismissPopover: { expandedAllDayKey = nil },
                                        onOpenInDrawer: { openInstanceInDrawer($0) },
                                        onOpenInTodos: { openInstanceInTodos($0) },
                                        onToggleCompletion: { toggleInstanceCompletion($0) },
                                        onReschedule: { rescheduleAllDayInstance($0, mode: $1) },
                                        onDelete: { deleteInstance($0) }
                                    )
                                }
                            }
                            .padding(12)
                            .frame(width: 248)
                            .background(Theme.surface)
                        }
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if store.isInspectorOpen(in: .schedule) {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        store.closeTaskInspector()
                        return
                    }
                    draftSheetContext = NewEventContext(start: day, allDay: true)
                }
                .overlay(alignment: .leading) {
                    VitalDivider(style: .grid, axis: .vertical)
                }
            }
        }
        .background(Theme.surface)
    }

    private func timelineGrid(_ columns: [ScheduleLayout.Day], inspectingTaskId: String?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    // Scroll anchors sit 12pt above each hour's gridline so `scrollTo("hour-H", anchor: .top)`
                    // leaves clean top breathing room and never slices the top hour label in half.
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            Color.clear
                                .frame(width: 1, height: hourHeight)
                                .id("hour-\(hour)")
                        }
                    }
                    .allowsHitTesting(false)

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
                                        .offset(y: -6.5)
                                    VStack(spacing: 0) {
                                        VitalDivider(style: .grid, axis: .horizontal)
                                        Spacer(minLength: 0)
                                    }
                                }
                                .frame(height: hourHeight)
                            }
                        }

                        // Day columns with click-to-create slots and non-overlapping column blocks
                        HStack(spacing: 0) {
                            Color.clear.frame(width: 64)
                            ForEach(columns) { column in
                                dayTimelineColumn(column, inspectingTaskId: inspectingTaskId)
                            }
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
            .onAppear {
                let currentHour = tzCalendar.component(.hour, from: Date())
                let targetHour = max(7, min(18, currentHour - 2))
                proxy.scrollTo("hour-\(targetHour)", anchor: .top)
            }
        }
    }

    private func dayTimelineColumn(_ column: ScheduleLayout.Day, inspectingTaskId: String?) -> some View {
        let cal = tzCalendar
        let dayStart = column.start
        let dayEnd = column.end
        let isToday = cal.isDateInToday(dayStart)
        let placements = column.placements

        return GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Clickable empty hour slots
                VStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { hour in
                        Color.clear
                            .frame(height: hourHeight)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if store.isInspectorOpen(in: .schedule) {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    store.closeTaskInspector()
                                    return
                                }
                                if let slot = cal.date(bySettingHour: hour, minute: 0, second: 0, of: dayStart), slot < dayEnd {
                                    draftSheetContext = NewEventContext(start: slot, allDay: false)
                                }
                            }
                    }
                }
                .overlay(alignment: .leading) {
                    VitalDivider(style: .grid, axis: .vertical)
                }

                // Side-by-side non-overlapping timed event blocks (with stable named coordinateSpace 15m snap drag)
                let usableWidth = max(44, geo.size.width - 8)
                ForEach(placements) { block in
                    ScheduleTimedBlockView(
                        block: block,
                        isInspecting: inspectingTaskId == block.instance.taskId,
                        store: store,
                        calendar: cal,
                        usableWidth: usableWidth,
                        hourHeight: hourHeight,
                        onOpenInDrawer: { openInstanceInDrawer($0) },
                        onOpenInTodos: { openInstanceInTodos($0) },
                        onToggleCompletion: { toggleInstanceCompletion($0) },
                        onShiftInstance: { shiftInstance($0, bySeconds: $1) },
                        onDeleteInstance: { deleteInstance($0) }
                    )
                }

                if isToday {
                    // Only the lightweight red indicator subscribes to 60s ticks (grid layout stays static).
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        if context.date >= dayStart && context.date < dayEnd {
                            let mins = ScheduleLayout.wallMinutes(context.date, from: dayStart, in: cal.timeZone)
                            let nowY = CGFloat(mins / 60.0) * hourHeight
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(Theme.danger.opacity(0.85))
                                    .frame(height: 1.5)
                                Circle()
                                    .fill(Theme.danger)
                                    .frame(width: 7, height: 7)
                                    .offset(x: -3)
                            }
                            .frame(height: 7)
                            .allowsHitTesting(false)
                            .offset(y: nowY - 3.5)
                        }
                    }
                    .zIndex(3)
                }
            }
            .coordinateSpace(name: "schedule-col")
        }
        .frame(maxWidth: .infinity, minHeight: hourHeight * 24)
    }

    private func shiftInstance(_ block: ScheduleBlockPlacement, bySeconds: TimeInterval) {
        Task {
            // Read-only fetch avoids wiping any unsaved TaskDraft for this task.
            var target = store.cachedTask(id: block.instance.taskId)
            if target == nil {
                target = await store.fetchTaskReadOnly(id: block.instance.taskId)
            }
            guard let existing = target else { return }
            if existing.recurrenceKind != nil || existing.recurrence != nil {
                store.showToast("重复日程请点击进入待办详情调整基准时间", isError: true)
                return
            }
            // Only shift fields that actually exist — never invent `dueAt` on a start-only task.
            var fields: [String: Any] = ["isAllDay": false]
            var shiftedAny = false
            if let origStart = VitalDate.parseISO(existing.startAt) {
                fields["startAt"] = VitalDate.formatISO(origStart.addingTimeInterval(bySeconds), timeZone: store.userTimeZone)
                shiftedAny = true
            }
            if let origDue = VitalDate.parseISO(existing.dueAt) {
                fields["dueAt"] = VitalDate.formatISO(origDue.addingTimeInterval(bySeconds), timeZone: store.userTimeZone)
                shiftedAny = true
            }
            if !shiftedAny, let rawStart = VitalDate.parseISO(block.instance.occurrenceAt) {
                fields["dueAt"] = VitalDate.formatISO(rawStart.addingTimeInterval(bySeconds), timeZone: store.userTimeZone)
            }
            if existing.reminderMode == "custom",
               let oldReminder = VitalDate.parseISO(existing.reminderAt) {
                fields["reminderAt"] = VitalDate.formatISO(oldReminder.addingTimeInterval(bySeconds), timeZone: store.userTimeZone)
            }
            _ = await store.shiftCalendarTask(id: existing.id, fields: fields, expectedUpdatedAt: existing.updatedAt)
        }
    }

    private func rescheduleAllDayInstance(_ inst: CalendarInstance, mode: ScheduleAllDayRescheduleMode) {
        Task {
            var target = store.cachedTask(id: inst.taskId)
            if target == nil { target = await store.fetchTaskReadOnly(id: inst.taskId) }
            guard let task = target else { return }
            let tz = store.userTimeZone
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            let fields: [String: Any]
            switch mode {
            case .tomorrow:
                let tmr = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                fields = TaskSchedule.rescheduleFields(for: task, targetDay: tmr, timeZone: tz)
            case .nextWeek:
                let mon = VitalDate.nextMonday(from: Date(), timeZone: tz)
                fields = TaskSchedule.rescheduleFields(for: task, targetDay: mon, timeZone: tz)
            case .clearDate:
                fields = TaskSchedule.clearDueFields(for: task)
            }
            _ = await store.shiftCalendarTask(id: task.id, fields: fields, expectedUpdatedAt: task.updatedAt)
        }
    }

    private func toggleInstanceCompletion(_ inst: CalendarInstance) {
        Task {
            var task = store.cachedTask(id: inst.taskId)
            if task == nil { task = await store.fetchTaskReadOnly(id: inst.taskId) }
            guard let task else { return }
            await store.toggleTaskCompletion(task)
        }
    }

    private func deleteInstance(_ inst: CalendarInstance) {
        Task {
            var task = store.cachedTask(id: inst.taskId)
            if task == nil { task = await store.fetchTaskReadOnly(id: inst.taskId) }
            guard let task else { return }
            await store.deleteTask(task)
        }
    }

    private func shiftPeriod(_ delta: Int) {
        let step = store.scheduleMode == .day ? delta : delta * 7
        if let next = tzCalendar.date(byAdding: .day, value: step, to: store.scheduleAnchorDate) {
            store.scheduleAnchorDate = next
            Task { await store.refreshSchedule() }
        }
    }

    private func openInstanceInDrawer(_ inst: CalendarInstance) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task { await store.openTaskInspector(taskId: inst.taskId, in: .schedule) }
    }

    private func openInstanceInTodos(_ inst: CalendarInstance) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        store.closeTaskInspector()
        store.activeSection = .todos
        Task { await store.openTaskDeepLink(listId: inst.listId, taskId: inst.taskId) }
    }
}

private enum ScheduleAllDayRescheduleMode {
    case tomorrow
    case nextWeek
    case clearDate
}

private struct ScheduleAllDayChipView: View {
    enum Style {
        case strip
        case popover
    }

    let item: CalendarInstance
    let isInspecting: Bool
    let store: VitalStore
    let style: Style
    let onDismissPopover: (() -> Void)?
    let onOpenInDrawer: (CalendarInstance) -> Void
    let onOpenInTodos: (CalendarInstance) -> Void
    let onToggleCompletion: (CalendarInstance) -> Void
    let onReschedule: (CalendarInstance, ScheduleAllDayRescheduleMode) -> Void
    let onDelete: (CalendarInstance) -> Void

    var body: some View {
        let isClosed = (item.status == .done || item.status == .canceled)
        Button {
            onDismissPopover?()
            onOpenInDrawer(item)
        } label: {
            switch style {
            case .strip:
                Text(item.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .strikethrough(isClosed)
                    .foregroundStyle(isClosed ? Theme.muted : Theme.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        (item.calendarKey != nil ? Theme.warningSoft : Theme.selected).opacity(isClosed ? 0.55 : 1),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(isInspecting ? Theme.accent : .clear, lineWidth: isInspecting ? 1.5 : 0)
                    )
            case .popover:
                HStack(spacing: 6) {
                    Circle()
                        .fill(item.calendarKey != nil ? Theme.warning : Theme.accent)
                        .frame(width: 6, height: 6)
                    Text(item.title)
                        .font(.system(size: 12.5))
                        .strikethrough(isClosed)
                        .foregroundStyle(isClosed ? Theme.muted : Theme.ink)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(isInspecting ? Theme.selected : Theme.canvas, in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isInspecting ? Theme.accent.opacity(0.6) : .clear, lineWidth: isInspecting ? 1 : 0)
                )
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            let isCalendarMirror = (item.calendarKey != nil)
            let isHabitBlock = (item.habitId != nil)
            let isDone = (item.status == .done)
            let isCanceled = (item.status == .canceled)

            if isHabitBlock {
                Button("查看习惯详情") {
                    onDismissPopover?()
                    onOpenInDrawer(item)
                }
                Button("在习惯页管理") {
                    onDismissPopover?()
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    store.closeTaskInspector()
                    store.activeSection = .habits
                    Task { await store.refreshHabits() }
                }
                Divider()
                Button(isDone ? "取消完成" : (isCanceled ? "重新打开为待办" : "标记为完成")) {
                    onToggleCompletion(item)
                }
            } else {
                Button("在右侧浮层查看") {
                    onDismissPopover?()
                    onOpenInDrawer(item)
                }
                Button("在待办页查看") {
                    onDismissPopover?()
                    onOpenInTodos(item)
                }
                Button(isDone ? "取消完成" : (isCanceled ? "重新打开为待办" : "标记为完成")) {
                    onToggleCompletion(item)
                }
                if isCalendarMirror {
                    Divider()
                    Text("标题与时间由系统日历同步")
                } else {
                    Divider()
                    Menu("改期") {
                        Button("明天") {
                            onDismissPopover?()
                            onReschedule(item, .tomorrow)
                        }
                        Button("下周一") {
                            onDismissPopover?()
                            onReschedule(item, .nextWeek)
                        }
                        Divider()
                        Button("清除日期") {
                            onDismissPopover?()
                            onReschedule(item, .clearDate)
                        }
                    }
                    Divider()
                    Button("删除日程", role: .destructive) {
                        onDismissPopover?()
                        onDelete(item)
                    }
                }
            }
        }
    }
}

private struct ScheduleTimedBlockView: View {
    let block: ScheduleBlockPlacement
    let isInspecting: Bool
    let store: VitalStore
    let calendar: Calendar
    let usableWidth: CGFloat
    let hourHeight: CGFloat
    let onOpenInDrawer: (CalendarInstance) -> Void
    let onOpenInTodos: (CalendarInstance) -> Void
    let onToggleCompletion: (CalendarInstance) -> Void
    let onShiftInstance: (ScheduleBlockPlacement, TimeInterval) -> Void
    let onDeleteInstance: (CalendarInstance) -> Void

    @State private var isDragging: Bool = false
    @State private var localDragDeltaMinutes: Int = 0

    var body: some View {
        let maxColumnY = hourHeight * 24
        let colWidth = usableWidth / CGFloat(block.columnCount)
        let xOffset = 4 + CGFloat(block.column) * colWidth
        let blockWidth = max(28, colWidth - (block.columnCount > 1 ? 3 : 0))
        let topMinutes = block.topMinutes
        let durationMinutes = max(25.0, block.endMinutes - topMinutes)
        let isDraggingThis = isDragging
        let h = CGFloat(durationMinutes / 60.0) * hourHeight
        let dragOffsetY = isDraggingThis ? CGFloat(localDragDeltaMinutes) / 60.0 * hourHeight : 0
        let rawY = CGFloat(topMinutes / 60.0) * hourHeight + dragOffsetY
        let y = max(0, min(maxColumnY - max(22, h - 2), rawY))
        let isCalendarMirror = (block.instance.calendarKey != nil)
        let isHabitBlock = (block.instance.habitId != nil)
        let isDone = (block.instance.status == .done)
        let isCanceled = (block.instance.status == .canceled)
        let isClosed = isDone || isCanceled
        let dragInterval = isDraggingThis
            ? ScheduleLayout.dragInterval(from: block.start, minutes: localDragDeltaMinutes, calendar: calendar) : 0
        let displayStart = block.start.addingTimeInterval(dragInterval)
        let displayEnd = block.end.addingTimeInterval(dragInterval)
        let useCompactTime = (block.columnCount > 1) || (blockWidth < 95)
        let timeText = useCompactTime
            ? VitalDate.shortTime(displayStart, timeZone: store.userTimeZone)
            : "\(VitalDate.shortTime(displayStart, timeZone: store.userTimeZone)) – \(VitalDate.shortTime(displayEnd, timeZone: store.userTimeZone))"

        Button {
            onOpenInDrawer(block.instance)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if isDone {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.accent)
                    } else if isCanceled {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.tertiary)
                    }
                    Text(block.instance.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .strikethrough(isClosed)
                        .foregroundStyle(isClosed ? Theme.muted : Theme.ink)
                        .lineLimit(h < 36 ? 1 : 2)
                }
                if h >= 36 || isDraggingThis {
                    Text(timeText)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(isDraggingThis ? Theme.accent : Theme.muted)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 7)
            .padding(.trailing, 5)
            .padding(.vertical, 4)
            .frame(width: blockWidth, height: max(22, h - 2), alignment: .topLeading)
            .background(
                (isCalendarMirror ? Theme.warningSoft : Theme.selected).opacity(isClosed ? 0.55 : (isDraggingThis ? 0.92 : 1)),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        (isDraggingThis || isInspecting) ? Theme.accent : (isCalendarMirror ? Theme.warning.opacity(0.35) : Theme.accent.opacity(0.3)),
                        lineWidth: (isDraggingThis || isInspecting) ? 1.5 : 0.75
                    )
            )
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(isCalendarMirror ? Theme.warning : Theme.accent)
                    .frame(width: 3)
                    .padding(.vertical, 3)
            }
            .shadow(color: isDraggingThis ? .black.opacity(0.18) : (isInspecting ? Theme.accent.opacity(0.22) : .clear), radius: isDraggingThis ? 6 : 4, y: isDraggingThis ? 3 : 1)
        }
        .buttonStyle(.plain)
        .highPriorityGesture(
            DragGesture(minimumDistance: 10, coordinateSpace: .named("schedule-col"))
                .onChanged { val in
                    // Never drag read-only system calendar mirrors or habit blocks (habits belong to a fixed date key).
                    guard !isCalendarMirror && !isHabitBlock else { return }
                    let rawMins = Double(val.translation.height / hourHeight) * 60.0
                    let snapped = Int((rawMins / 15.0).rounded()) * 15
                    let minDelta = -Int(floor(topMinutes / 15.0)) * 15
                    let maxStart = max(0.0, 24.0 * 60.0 - durationMinutes)
                    let maxDelta = max(0, Int(floor((maxStart - topMinutes) / 15.0)) * 15)
                    let clamped = max(minDelta, min(maxDelta, snapped))
                    if !isDragging || clamped != localDragDeltaMinutes {
                        isDragging = true
                        localDragDeltaMinutes = clamped
                    }
                }
                .onEnded { _ in
                    guard isDragging else { return }
                    let delta = localDragDeltaMinutes
                    isDragging = false
                    localDragDeltaMinutes = 0
                    if delta != 0 {
                        let interval = ScheduleLayout.dragInterval(from: block.start, minutes: delta, calendar: calendar)
                        onShiftInstance(block, interval)
                    }
                }
        )
        .onChange(of: block.id) { _, _ in
            isDragging = false
            localDragDeltaMinutes = 0
        }
        .onDisappear {
            isDragging = false
            localDragDeltaMinutes = 0
        }
        .contextMenu {
            if isHabitBlock {
                Button("查看习惯详情") {
                    onOpenInDrawer(block.instance)
                }
                Button("在习惯页管理") {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    store.closeTaskInspector()
                    store.activeSection = .habits
                    Task { await store.refreshHabits() }
                }
                Divider()
                Button(isDone ? "标记为未完成" : (isCanceled ? "重新打开为待办" : "标记为完成")) {
                    onToggleCompletion(block.instance)
                }
            } else if isCalendarMirror {
                Button("在右侧浮层查看") {
                    onOpenInDrawer(block.instance)
                }
                Button("在待办页查看") {
                    onOpenInTodos(block.instance)
                }
                Button(isDone ? "取消完成" : (isCanceled ? "重新打开为待办" : "标记为完成")) {
                    onToggleCompletion(block.instance)
                }
                Divider()
                Text("标题与时间由系统日历同步")
            } else {
                Button("在右侧浮层查看") {
                    onOpenInDrawer(block.instance)
                }
                Button("在待办页查看") {
                    onOpenInTodos(block.instance)
                }
                Button(isDone ? "标记为未完成" : (isCanceled ? "重新打开为待办" : "标记为完成")) {
                    onToggleCompletion(block.instance)
                }
                Divider()
                Button("提前 30 分钟") {
                    onShiftInstance(block, -1800)
                }
                Button("推迟 30 分钟") {
                    onShiftInstance(block, 1800)
                }
                Button("推迟到明天此时") {
                    if let next = calendar.date(byAdding: .day, value: 1, to: block.start) {
                        onShiftInstance(block, next.timeIntervalSince(block.start))
                    }
                }
                Divider()
                Button("删除日程", role: .destructive) {
                    onDeleteInstance(block.instance)
                }
            }
        }
        .offset(x: xOffset, y: y)
        .zIndex(isDraggingThis ? 10 : (isInspecting ? 5 : 1))
    }
}

/// Isolated toolbar so calendar sync status, permission state, and drawer compact labels
/// never invalidate the 7×24 schedule grid body.
private struct ScheduleToolbarHeaderView: View {
    @Bindable var store: VitalStore
    let visibleDays: [Date]
    let onShiftPeriod: (Int) -> Void
    let onNewEvent: () -> Void

    var body: some View {
        let isDrawerOpen = store.isInspectorOpen(in: .schedule)
        HStack(spacing: 8) {
            Text("日程")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 3) {
                Button { onShiftPeriod(-1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 26, height: 26)
                        .vitalHover(cornerRadius: 7)
                        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(store.scheduleMode == .day ? "上一天" : "上一周")

                Button {
                    store.scheduleAnchorDate = Date()
                    Task { await store.refreshSchedule() }
                } label: {
                    Text("今天")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .fixedSize(horizontal: true, vertical: false)

                Button { onShiftPeriod(1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 26, height: 26)
                        .vitalHover(cornerRadius: 7)
                        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(store.scheduleMode == .day ? "下一天" : "下一周")
            }

            if let first = visibleDays.first, let last = visibleDays.last {
                Text(
                    store.scheduleMode == .day
                        ? VitalDate.fullHeader(first, timeZone: store.userTimeZone)
                        : "\(VitalDate.shortDate(first, timeZone: store.userTimeZone)) – \(VitalDate.shortDate(last, timeZone: store.userTimeZone))"
                )
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.9)
            }

            Spacer(minLength: 4)

            let authState = store.calendarAuthState
            let syncButtonTitle: String = {
                if authState == .denied || authState == .restricted {
                    return isDrawerOpen ? "日历权限" : "系统日历权限"
                }
                return store.calendarSyncEnabled ? (isDrawerOpen ? "同步" : "立即同步") : (isDrawerOpen ? "日历同步" : "开启同步")
            }()

            Button {
                if authState == .denied || authState == .restricted {
                    Task {
                        _ = await store.calendarService.openSystemCalendarPrivacySettingsEnsuringEntry()
                        store.refreshCalendarAuthState()
                    }
                } else if !store.calendarSyncEnabled {
                    store.setCalendarSyncEnabled(true)
                } else {
                    store.requestCalendarSync()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: store.calendarSyncEnabled && authState == .authorized ? "calendar.badge.checkmark" : "calendar")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(authState == .denied ? Theme.warning : (store.calendarSyncEnabled ? Theme.accent : Theme.muted))
                    Text(syncButtonTitle)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
            .fixedSize(horizontal: true, vertical: false)
            .help(store.calendarSyncEnabled ? store.calendarSyncStatus : "只读同步 macOS 系统日历未来 8 天日程")

            VitalSegmentedControl(
                options: VitalStore.ScheduleMode.allCases.map { VitalSegmentedOption(value: $0, label: $0.rawValue) },
                selection: $store.scheduleMode,
                compact: true
            )
            .frame(width: 72)
            .onChange(of: store.scheduleMode) { _, _ in
                Task { await store.refreshSchedule() }
            }

            Button {
                onNewEvent()
            } label: {
                Label(isDrawerOpen ? "新建" : "新建日程", systemImage: "plus")
            }
            .buttonStyle(VitalPrimaryButtonStyle(compact: true))
            .fixedSize(horizontal: true, vertical: false)
            .help("新建日程")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Theme.surface)
    }
}

/// Isolated sheet view so typing in `eventTitle` never re-runs the 7×24 `ScheduleView` layout.
private struct NewScheduleEventSheet: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var eventTitle: String = ""
    @State private var eventStart: Date
    @State private var eventEnd: Date
    @State private var eventAllDay: Bool
    @State private var saving: Bool = false

    init(store: VitalStore, initialStart: Date, initialAllDay: Bool) {
        self.store = store
        self._eventStart = State(initialValue: initialStart)
        self._eventEnd = State(initialValue: initialStart.addingTimeInterval(3600))
        self._eventAllDay = State(initialValue: initialAllDay)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新建日程")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)

            VitalTextField(placeholder: "日程标题", text: $eventTitle, autoFocus: true) {
                submit()
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("开始时间")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    VitalDateField(placeholder: "开始时间", date: $eventStart, isAllDay: eventAllDay, timeZone: store.userTimeZone)
                        .onChange(of: eventStart) { _, next in
                            if eventEnd <= next {
                                eventEnd = next.addingTimeInterval(3600)
                            }
                        }
                }
                .frame(maxWidth: .infinity)

                if !eventAllDay {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("结束时间")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.muted)
                        VitalDateField(placeholder: "结束时间", date: $eventEnd, isAllDay: false, timeZone: store.userTimeZone)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            VitalCheckbox(label: "全天日程", isOn: $eventAllDay)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button("创建") { submit() }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(saving || eventTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(Theme.surface)
    }

    private func submit() {
        let t = eventTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            let finalEnd = max(eventEnd, eventStart.addingTimeInterval(900))
            let res = await store.createTaskQuickWithResult(
                title: t,
                dueYmd: eventAllDay ? VitalDate.ymd(eventStart, timeZone: store.userTimeZone) : nil,
                dueAt: eventAllDay ? nil : finalEnd,
                startAt: eventAllDay ? nil : eventStart,
                isAllDay: eventAllDay
            )
            switch res {
            case .created, .queuedOffline:
                dismiss()
            case .failed:
                break
            }
        }
    }
}
