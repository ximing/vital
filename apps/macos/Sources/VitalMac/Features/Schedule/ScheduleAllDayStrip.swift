import AppKit
import SwiftUI

enum ScheduleAllDayRescheduleMode {
    case tomorrow
    case nextWeek
    case clearDate
}

struct ScheduleAllDayStrip: View {
    let columns: [ScheduleLayout.Day]
    let inspectingTaskId: String?
    let store: VitalStore
    let onDoubleTapDay: (Date) -> Void
    let onOpenInDrawer: (CalendarInstance) -> Void
    let onOpenInTodos: (CalendarInstance) -> Void
    let onToggleCompletion: (CalendarInstance) -> Void
    let onReschedule: (CalendarInstance, ScheduleAllDayRescheduleMode) -> Void
    let onDelete: (CalendarInstance) -> Void

    @State private var expandedAllDayKey: String?

    var body: some View {
        let todayKey = VitalDate.ymd(Date(), timeZone: store.userTimeZone)
        HStack(spacing: 0) {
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
                            onOpenInDrawer: onOpenInDrawer,
                            onOpenInTodos: onOpenInTodos,
                            onToggleCompletion: onToggleCompletion,
                            onReschedule: onReschedule,
                            onDelete: onDelete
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
                                        onOpenInDrawer: onOpenInDrawer,
                                        onOpenInTodos: onOpenInTodos,
                                        onToggleCompletion: onToggleCompletion,
                                        onReschedule: onReschedule,
                                        onDelete: onDelete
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
                    onDoubleTapDay(day)
                }
                .overlay(alignment: .leading) {
                    VitalDivider(style: .grid, axis: .vertical)
                }
            }
        }
        .background(Theme.surface)
    }
}

struct ScheduleAllDayChipView: View {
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
