import AppKit
import SwiftUI

struct ScheduleView: View {
    let store: VitalStore
    @State private var draftSheetContext: NewEventContext?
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
            ScheduleAllDayStrip(
                columns: columns,
                inspectingTaskId: inspectingTaskId,
                store: store,
                onDoubleTapDay: { day in
                    draftSheetContext = NewEventContext(start: day, allDay: true)
                },
                onOpenInDrawer: { openInstanceInDrawer($0) },
                onOpenInTodos: { openInstanceInTodos($0) },
                onToggleCompletion: { toggleInstanceCompletion($0) },
                onReschedule: { rescheduleAllDayInstance($0, mode: $1) },
                onDelete: { deleteInstance($0) }
            )
            VitalDivider(style: .pane, axis: .horizontal)
            timelineGrid(columns, inspectingTaskId: inspectingTaskId)
        }
        .background(Theme.canvas)
        .taskInspectorDrawer(store: store, section: .schedule)
        .sheet(item: $draftSheetContext) { ctx in
            NewScheduleEventSheet(store: store, initialStart: ctx.start, initialAllDay: ctx.allDay)
        }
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
        .frame(maxWidth: .infinity)
        .frame(height: hourHeight * 24)
        .clipped()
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
