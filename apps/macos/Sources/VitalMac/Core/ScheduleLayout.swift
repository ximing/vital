import Foundation

struct ScheduleBlockPlacement: Identifiable, Equatable {
    let instance: CalendarInstance
    let start: Date
    let end: Date
    let column: Int
    let columnCount: Int

    var id: String { instance.id }
}

/// Computes non-overlapping side-by-side column geometry for timed events within a single day.
enum ScheduleLayout {
    static func layoutDayEvents(
        _ instances: [CalendarInstance],
        dayStart: Date,
        dayEnd: Date,
        minDurationSeconds: TimeInterval = 25 * 60
    ) -> [ScheduleBlockPlacement] {
        struct RawSpan {
            let instance: CalendarInstance
            let start: Date
            let end: Date
        }

        let spans: [RawSpan] = instances
            .compactMap { inst -> RawSpan? in
                guard !inst.isAllDay, let rawStart = VitalDate.parseISO(inst.occurrenceAt) else { return nil }
                let rawEnd = VitalDate.parseISO(inst.endsAt) ?? rawStart.addingTimeInterval(3600)
                guard rawStart < dayEnd && rawEnd > dayStart else { return nil }
                let clampedStart = max(rawStart, dayStart)
                let clampedEnd = min(max(rawEnd, clampedStart.addingTimeInterval(minDurationSeconds)), dayEnd)
                return RawSpan(instance: inst, start: clampedStart, end: clampedEnd)
            }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                if lhs.end != rhs.end { return lhs.end > rhs.end }
                return lhs.instance.taskId < rhs.instance.taskId
            }

        guard !spans.isEmpty else { return [] }

        // Partition into connected overlap clusters
        var clusters: [[RawSpan]] = []
        var currentCluster: [RawSpan] = []
        var clusterMaxEnd = Date.distantPast

        for span in spans {
            if currentCluster.isEmpty || span.start < clusterMaxEnd {
                currentCluster.append(span)
                if span.end > clusterMaxEnd { clusterMaxEnd = span.end }
            } else {
                clusters.append(currentCluster)
                currentCluster = [span]
                clusterMaxEnd = span.end
            }
        }
        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        var placements: [ScheduleBlockPlacement] = []
        for cluster in clusters {
            var columnEnds: [Date] = []
            var assigned: [(RawSpan, Int)] = []

            for span in cluster {
                if let colIdx = columnEnds.firstIndex(where: { $0 <= span.start }) {
                    columnEnds[colIdx] = span.end
                    assigned.append((span, colIdx))
                } else {
                    let newCol = columnEnds.count
                    columnEnds.append(span.end)
                    assigned.append((span, newCol))
                }
            }

            let totalCols = max(1, columnEnds.count)
            for (span, col) in assigned {
                placements.append(ScheduleBlockPlacement(
                    instance: span.instance,
                    start: span.start,
                    end: span.end,
                    column: col,
                    columnCount: totalCols
                ))
            }
        }

        return placements
    }
}
