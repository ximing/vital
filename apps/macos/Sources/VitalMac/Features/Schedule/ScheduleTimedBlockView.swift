import AppKit
import SwiftUI

struct ScheduleTimedBlockView: View {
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

    static func dragDeltaBounds(topMinutes: Double) -> (minDelta: Int, maxDelta: Int) {
        let minDelta = -Int(floor(topMinutes / 15.0)) * 15
        let maxDelta = max(0, Int(floor((24.0 * 60.0 - topMinutes - 15.0) / 15.0)) * 15)
        return (minDelta, maxDelta)
    }

    static func visualTopY(topMinutes: Double, dragDeltaMinutes: Int, hourHeight: CGFloat) -> CGFloat {
        let maxColumnY = hourHeight * 24
        let rawY = CGFloat(topMinutes / 60.0) * hourHeight + CGFloat(dragDeltaMinutes) / 60.0 * hourHeight
        return max(0, min(maxColumnY - 22, rawY))
    }

    var body: some View {
        let colWidth = usableWidth / CGFloat(block.columnCount)
        let xOffset = 4 + CGFloat(block.column) * colWidth
        let blockWidth = max(28, colWidth - (block.columnCount > 1 ? 3 : 0))
        let topMinutes = block.topMinutes
        let durationMinutes = max(25.0, block.endMinutes - topMinutes)
        let isDraggingThis = isDragging
        let h = CGFloat(durationMinutes / 60.0) * hourHeight
        let y = Self.visualTopY(
            topMinutes: topMinutes,
            dragDeltaMinutes: isDraggingThis ? localDragDeltaMinutes : 0,
            hourHeight: hourHeight
        )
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
                    let bounds = Self.dragDeltaBounds(topMinutes: topMinutes)
                    let clamped = max(bounds.minDelta, min(bounds.maxDelta, snapped))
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
