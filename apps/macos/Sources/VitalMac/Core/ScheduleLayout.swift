import Foundation

struct ScheduleBlockPlacement: Identifiable, Equatable {
    let instance: CalendarInstance
    let start: Date
    let end: Date
    let topMinutes: Double
    let endMinutes: Double
    let column: Int
    let columnCount: Int

    var id: String { "\(instance.id)|\(Int(start.timeIntervalSince1970))" }
}

/// All-day and timed entries share one pass over the visible interval.
enum ScheduleLayout {
    struct Day: Identifiable {
        let start: Date
        let end: Date
        var allDay: [CalendarInstance] = []
        var placements: [ScheduleBlockPlacement] = []
        var id: Date { start }
    }

    /// One cache per ScheduleView. Drag offsets, selection and unrelated store
    /// updates reuse the same immutable columns. When a store revision token is
    /// provided, cache hits verify in O(1) without element-wise array equality.
    final class Cache {
        private var hasValue = false
        private var instances: [CalendarInstance] = []
        private var revision: Int?
        private var instanceCount: Int = 0
        private var days: [Date] = []
        private var calendar: Calendar?
        private var columns: [Day] = []
        private(set) var recomputeCount: Int = 0

        func layout(
            _ instances: [CalendarInstance],
            revision: Int? = nil,
            days: [Date],
            calendar: Calendar
        ) -> [Day] {
            let sameContext = hasValue && self.calendar == calendar && self.days == days
            let sameInstances: Bool
            if !sameContext {
                sameInstances = false
            } else if let revision, let cachedRevision = self.revision {
                sameInstances = (cachedRevision == revision && self.instanceCount == instances.count)
            } else {
                sameInstances = (self.revision == nil && revision == nil && self.instances == instances)
            }
            if !sameInstances {
                self.hasValue = true
                self.calendar = calendar
                self.days = days
                self.revision = revision
                self.instanceCount = instances.count
                self.instances = revision == nil ? instances : []
                self.columns = ScheduleLayout.layout(instances, days: days, calendar: calendar)
                self.recomputeCount += 1
            }
            return columns
        }
    }

    static func layout(_ instances: [CalendarInstance], days: [Date], calendar: Calendar) -> [Day] {
        let columns = days.compactMap { date -> Day? in
            guard let interval = calendar.dateInterval(of: .day, for: date) else { return nil }
            return Day(start: interval.start, end: interval.end)
        }
        return layout(instances, columns: columns, timeZone: calendar.timeZone, minDurationSeconds: 25 * 60)
    }

    static func layoutDayEvents(
        _ instances: [CalendarInstance], dayStart: Date, dayEnd: Date,
        minDurationSeconds: TimeInterval = 25 * 60
    ) -> [ScheduleBlockPlacement] {
        layout(instances, columns: [Day(start: dayStart, end: dayEnd)],
               timeZone: .current, minDurationSeconds: minDurationSeconds)[0].placements
    }

    /// The grid has 24 local hour labels even on a 23- or 25-hour day.
    static func wallMinutes(_ date: Date, from start: Date, in timeZone: TimeZone) -> Double {
        let offset = timeZone.secondsFromGMT(for: date) - timeZone.secondsFromGMT(for: start)
        return (date.timeIntervalSince(start) + Double(offset)) / 60
    }

    /// Translate a vertical drag in displayed wall minutes into an elapsed
    /// interval. Preserve the current occurrence of a repeated fall-back hour.
    static func dragInterval(from start: Date, minutes: Int, calendar: Calendar) -> TimeInterval {
        let elapsed = TimeInterval(minutes * 60)
        let estimated = start.addingTimeInterval(elapsed)
        let timeZone = calendar.timeZone
        guard timeZone.secondsFromGMT(for: start) != timeZone.secondsFromGMT(for: estimated) else {
            return elapsed
        }
        let clock = calendar.dateComponents([.hour, .minute, .second], from: start)
        let target = (clock.hour ?? 0) * 60 + (clock.minute ?? 0) + minutes
        guard (0..<1440).contains(target), let mapped = calendar.date(
            bySettingHour: target / 60, minute: target % 60, second: clock.second ?? 0, of: start,
            matchingPolicy: .nextTimePreservingSmallerComponents
        ) else { return elapsed }
        return mapped.timeIntervalSince(start)
    }

    private struct RawSpan {
        let instance: CalendarInstance
        let start: Date
        let end: Date
        let topMinutes: Double
        let endMinutes: Double
    }

    private static func layout(
        _ instances: [CalendarInstance], columns: [Day], timeZone: TimeZone, minDurationSeconds: TimeInterval
    ) -> [Day] {
        var result = columns
        var buckets = Array(repeating: [RawSpan](), count: columns.count)
        for instance in instances {
            guard let start = VitalDate.parseISO(instance.occurrenceAt) else { continue }
            let end = VitalDate.parseISO(instance.endsAt) ?? (instance.isAllDay ? start : start.addingTimeInterval(3600))
            for (index, day) in columns.enumerated() {
                guard start < day.end && (end > start ? end > day.start : start >= day.start) else { continue }
                if instance.isAllDay {
                    result[index].allDay.append(instance)
                    continue
                }
                let from = max(start, day.start)
                let to = min(max(end, from.addingTimeInterval(minDurationSeconds)), day.end)
                let top = wallMinutes(from, from: day.start, in: timeZone)
                let bottom = to == day.end ? 1440.0 : wallMinutes(to, from: day.start, in: timeZone)
                buckets[index].append(RawSpan(
                    instance: instance, start: from, end: to, topMinutes: top,
                    endMinutes: min(1440, max(bottom, top + minDurationSeconds / 60))
                ))
            }
        }
        for index in result.indices {
            result[index].placements = place(buckets[index])
        }
        return result
    }

    private static func place(_ bucket: [RawSpan]) -> [ScheduleBlockPlacement] {
        let spans = bucket.sorted { lhs, rhs in
            if lhs.topMinutes != rhs.topMinutes { return lhs.topMinutes < rhs.topMinutes }
            if lhs.endMinutes != rhs.endMinutes { return lhs.endMinutes > rhs.endMinutes }
            return lhs.instance.id < rhs.instance.id
        }

        guard !spans.isEmpty else { return [] }

        // Partition into connected overlap clusters
        var clusters: [[RawSpan]] = []
        var currentCluster: [RawSpan] = []
        var clusterMaxEnd = -Double.infinity

        for span in spans {
            if currentCluster.isEmpty || span.topMinutes < clusterMaxEnd {
                currentCluster.append(span)
                if span.endMinutes > clusterMaxEnd { clusterMaxEnd = span.endMinutes }
            } else {
                clusters.append(currentCluster)
                currentCluster = [span]
                clusterMaxEnd = span.endMinutes
            }
        }
        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        var placements: [ScheduleBlockPlacement] = []
        for cluster in clusters {
            var columnEnds: [Double] = []
            var assigned: [(RawSpan, Int)] = []

            for span in cluster {
                if let colIdx = columnEnds.firstIndex(where: { $0 <= span.topMinutes }) {
                    columnEnds[colIdx] = span.endMinutes
                    assigned.append((span, colIdx))
                } else {
                    let newCol = columnEnds.count
                    columnEnds.append(span.endMinutes)
                    assigned.append((span, newCol))
                }
            }

            let totalCols = max(1, columnEnds.count)
            for (span, col) in assigned {
                placements.append(ScheduleBlockPlacement(
                    instance: span.instance,
                    start: span.start,
                    end: span.end,
                    topMinutes: span.topMinutes,
                    endMinutes: span.endMinutes,
                    column: col,
                    columnCount: totalCols
                ))
            }
        }

        return placements
    }
}
