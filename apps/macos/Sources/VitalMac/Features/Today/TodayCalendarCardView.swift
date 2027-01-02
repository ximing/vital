import AppKit
import SwiftUI

struct TodayCalendarRowItem: Identifiable {
    let event: CalendarInstance
    let timeText: String

    var id: String { event.id }
}

@MainActor
final class TodayCalendarCardCache {
    private var hasValue = false
    private var revision: Int = -1
    private var instanceCount: Int = 0
    private var timeZone: TimeZone?
    private var dayKey: String = ""
    private var cached: [TodayCalendarRowItem] = []

    func items(
        instances: [CalendarInstance],
        revision: Int,
        timeZone: TimeZone,
        dayKey: String
    ) -> [TodayCalendarRowItem] {
        if hasValue,
           self.revision == revision,
           self.instanceCount == instances.count,
           self.timeZone == timeZone,
           self.dayKey == dayKey {
            return cached
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let todayStart = cal.startOfDay(for: Date())
        let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        // Strictly read the dedicated today snapshot and use interval overlap so overnight events into today appear.
        var rows: [TodayCalendarRowItem] = []
        rows.reserveCapacity(instances.count)
        for inst in instances {
            guard let start = VitalDate.parseISO(inst.occurrenceAt) else { continue }
            let endDate = VitalDate.parseISO(inst.endsAt)
            let end = endDate ?? start
            guard start < todayEnd && (end > todayStart || start >= todayStart) else { continue }
            let timeText: String
            if inst.isAllDay {
                timeText = "全天"
            } else {
                let startStr = VitalDate.shortTime(start, timeZone: timeZone)
                if let endDate {
                    timeText = "\(startStr) - \(VitalDate.shortTime(endDate, timeZone: timeZone))"
                } else {
                    timeText = startStr
                }
            }
            rows.append(TodayCalendarRowItem(event: inst, timeText: timeText))
        }
        self.hasValue = true
        self.revision = revision
        self.instanceCount = instances.count
        self.timeZone = timeZone
        self.dayKey = dayKey
        self.cached = rows
        return rows
    }
}

struct TodayCalendarCardView: View {
    let store: VitalStore
    @State private var cache = TodayCalendarCardCache()

    var body: some View {
        let items = cache.items(
            instances: store.todayCalendarInstances,
            revision: store.todayCalendarInstancesRevision,
            timeZone: store.userTimeZone,
            dayKey: store.currentDayKey
        )
        let inspectingTaskId = store.isInspectorOpen(in: .today) ? store.todayInspectorTaskId : nil
        VStack(alignment: .leading, spacing: 10) {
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
            .padding(.horizontal, 8)
            if items.isEmpty {
                Text("今日无时段日程")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8)
            } else {
                VStack(spacing: 4) {
                    ForEach(items.prefix(5)) { item in
                        TodayCalendarEventRowView(
                            item: item,
                            isInspecting: inspectingTaskId == item.event.taskId,
                            store: store
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .vitalCard(cornerRadius: 14)
    }
}

struct TodayCalendarEventRowView: View {
    let item: TodayCalendarRowItem
    let isInspecting: Bool
    let store: VitalStore

    var body: some View {
        let ev = item.event
        Button {
            VitalMarkdownEditorRegistry.commitActiveIME()
            NSApp.keyWindow?.makeFirstResponder(nil)
            Task { await store.openTaskInspector(taskId: ev.taskId, in: .today) }
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(ev.calendarKey != nil ? Theme.warning : Theme.accent)
                    .frame(width: 3, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ev.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(item.timeText)
                        .font(ev.isAllDay ? .system(size: 11) : .system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 38)
            .vitalHover(cornerRadius: 8, active: isInspecting)
        }
        .buttonStyle(.plain)
    }
}
