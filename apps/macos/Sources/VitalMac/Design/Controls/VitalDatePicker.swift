import AppKit
import SwiftUI

/// Custom Mineral Garden Date & Time selector with popover calendar + clean HH:mm picker.
/// Buffers edits inside the popover so opening and clicking outside never creates premature dirty drafts or PATCHes,
/// and preserves exact non-5-minute timestamps without silent rounding.
struct VitalDateField: View {
    let placeholder: String
    @Binding var date: Date
    var isAllDay: Bool
    var isSet: Bool = true
    var timeZone: TimeZone = .current
    var commitImmediately: Bool = false
    var onEnable: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil

    @State private var showPopover: Bool = false
    @State private var hovering: Bool = false
    @State private var draftDate: Date = Date()
    @State private var originalDate: Date = Date()
    @State private var userModified: Bool = false
    @State private var committedExplicitly: Bool = false

    private var formattedValue: String {
        if !isSet { return placeholder }
        let ymd = VitalDate.ymd(date, timeZone: timeZone).replacingOccurrences(of: "-", with: "/")
        return isAllDay ? ymd : "\(ymd) \(VitalDate.shortTime(date, timeZone: timeZone))"
    }

    private func commitDraft() {
        if date != draftDate {
            date = draftDate
        }
        if !isSet { onEnable?() }
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                let initial = isSet ? date : Date()
                draftDate = initial
                originalDate = initial
                userModified = false
                committedExplicitly = false
                showPopover = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isSet ? (isAllDay ? "calendar" : "calendar.badge.clock") : "calendar")
                        .font(.system(size: 11.5))
                        .foregroundStyle(isSet ? Theme.accent : Theme.tertiary)
                    Text(formattedValue)
                        .font(.system(size: 12.5, weight: isSet ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(isSet ? Theme.ink : Theme.tertiary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .padding(.leading, 9)
                .padding(.trailing, isSet && onClear != nil ? 4 : 9)
                .frame(height: 29)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isSet, let onClear {
                Button {
                    committedExplicitly = true
                    showPopover = false
                    onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                        .padding(.trailing, 7)
                        .frame(height: 29)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清除日期")
            }
        }
        .background(
            (hovering || showPopover) ? Theme.surfaceMuted : Theme.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(showPopover ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
        )
        .onHover { hovering = $0 }
        .onChange(of: showPopover) { _, open in
            if !open && !committedExplicitly && userModified {
                commitDraft()
            }
        }
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VitalDatePopoverContent(
                date: $draftDate,
                isAllDay: isAllDay,
                timeZone: timeZone,
                onMutated: {
                    userModified = true
                    if commitImmediately {
                        commitDraft()
                    }
                },
                onCancel: {
                    committedExplicitly = true
                    if commitImmediately && userModified && isSet && date != originalDate {
                        date = originalDate
                    }
                    userModified = false
                    showPopover = false
                },
                onClear: onClear.map { clear in
                    {
                        committedExplicitly = true
                        showPopover = false
                        clear()
                    }
                },
                onDone: {
                    committedExplicitly = true
                    commitDraft()
                    showPopover = false
                }
            )
        }
    }
}

/// Pure helper computing minute choices that always preserve an exact non-5-minute timestamp.
enum VitalTimeOptions {
    static func minuteChoices(including currentMinute: Int) -> [Int] {
        let clamped = max(0, min(59, currentMinute))
        var values = Array(stride(from: 0, to: 60, by: 5))
        if !values.contains(clamped) {
            values.append(clamped)
            values.sort()
        }
        return values
    }
}

/// Shared calendar/time-binding helpers reused by `VitalDatePopoverContent` and `VitalTaskSchedulePopoverContent`.
enum VitalDatePopoverHelper {
    static func tzCalendar(for timeZone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c
    }

    @MainActor
    static func hourBinding(
        for date: Binding<Date>,
        timeZone: TimeZone,
        onMutated: @escaping @MainActor () -> Void
    ) -> Binding<Int> {
        Binding(
            get: { tzCalendar(for: timeZone).component(.hour, from: date.wrappedValue) },
            set: { newHour in
                let cal = tzCalendar(for: timeZone)
                var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date.wrappedValue)
                comps.hour = newHour
                if let d = cal.date(from: comps), d != date.wrappedValue {
                    date.wrappedValue = d
                    onMutated()
                }
            }
        )
    }

    @MainActor
    static func minuteBinding(
        for date: Binding<Date>,
        timeZone: TimeZone,
        onMutated: @escaping @MainActor () -> Void
    ) -> Binding<Int> {
        Binding(
            get: { tzCalendar(for: timeZone).component(.minute, from: date.wrappedValue) },
            set: { newMin in
                let cal = tzCalendar(for: timeZone)
                var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date.wrappedValue)
                comps.minute = newMin
                if let d = cal.date(from: comps), d != date.wrappedValue {
                    date.wrappedValue = d
                    onMutated()
                }
            }
        )
    }

    static func dateBySettingDayOffset(
        _ days: Int,
        preservingTimeFrom reference: Date,
        isAllDay: Bool,
        timeZone: TimeZone,
        now: Date = Date()
    ) -> Date? {
        let cal = tzCalendar(for: timeZone)
        let targetDay = cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: now)) ?? now
        var comps = cal.dateComponents([.year, .month, .day], from: targetDay)
        let timeComps = cal.dateComponents([.hour, .minute], from: reference)
        comps.hour = isAllDay ? 9 : (timeComps.hour ?? 9)
        comps.minute = isAllDay ? 0 : (timeComps.minute ?? 0)
        return cal.date(from: comps)
    }

    static func setDayOffset(
        _ days: Int,
        date: Binding<Date>,
        isAllDay: Bool,
        timeZone: TimeZone,
        now: Date = Date(),
        onMutated: () -> Void
    ) {
        if let updated = dateBySettingDayOffset(
            days,
            preservingTimeFrom: date.wrappedValue,
            isAllDay: isAllDay,
            timeZone: timeZone,
            now: now
        ) {
            date.wrappedValue = updated
            onMutated()
        }
    }
}

/// Graphical `NSDatePicker` matching SwiftUI's `.datePickerStyle(.graphical)` that also fires `onSelect`
/// when the user clicks the already-highlighted day cell in the calendar grid (e.g. selecting "today"
/// directly when a task currently has `hasDueDate == false`).
struct VitalGraphicalCalendarPicker: NSViewRepresentable {
    let date: Date
    let timeZone: TimeZone
    let onSelect: (Date) -> Void

    final class TrackingDatePicker: NSDatePicker {
        enum HeaderNavigationAction: Equatable, Sendable {
            case previousMonth
            case resetToSelectedMonth
            case nextMonth
        }

        private nonisolated static let horizontalInset: CGFloat = 4
        private nonisolated static let headerHeight: CGFloat = 38.5
        private nonisolated static let bottomInset: CGFloat = 3
        private nonisolated static let navBarHeight: CGFloat = 22
        nonisolated static let cellHitTolerance: CGFloat = 2

        var onSameDayGridClick: ((Date) -> Void)?
        var didSendActionDuringClick = false
        private(set) var displayedMonthStart: Date?

        override var dateValue: Date {
            didSet {
                syncDisplayedMonthToDateValue()
            }
        }

        var effectiveCalendar: Calendar {
            if var cal = self.calendar {
                if let tz = self.timeZone {
                    cal.timeZone = tz
                }
                return cal
            }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = self.timeZone ?? .current
            return cal
        }

        nonisolated static func monthStart(for date: Date, calendar: Calendar) -> Date {
            if let start = calendar.dateInterval(of: .month, for: date)?.start {
                return start
            }
            let comps = calendar.dateComponents([.year, .month], from: date)
            return calendar.date(from: comps) ?? date
        }

        nonisolated static func isSameMonth(_ lhs: Date, _ rhs: Date, calendar: Calendar) -> Bool {
            let a = calendar.dateComponents([.era, .year, .month], from: lhs)
            let b = calendar.dateComponents([.era, .year, .month], from: rhs)
            return a.era == b.era && a.year == b.year && a.month == b.month
        }

        nonisolated static func daysGridRect(in bounds: CGRect, isFlipped: Bool) -> CGRect {
            let width = max(0, bounds.width - horizontalInset * 2)
            let height = max(0, bounds.height - headerHeight - bottomInset)
            let y = isFlipped ? (bounds.minY + headerHeight) : (bounds.minY + bottomInset)
            return CGRect(x: bounds.minX + horizontalInset, y: y, width: width, height: height)
        }

        /// Pure geometric 7-column × 6-row cell rect for `date` inside the graphical calendar day grid.
        nonisolated static func dayCellRect(
            for date: Date,
            in daysRect: CGRect,
            isFlipped: Bool,
            calendar: Calendar
        ) -> CGRect? {
            guard daysRect.width > 0, daysRect.height > 0 else { return nil }
            let day = calendar.component(.day, from: date)
            guard day >= 1 else { return nil }
            let firstOfMonth = monthStart(for: date, calendar: calendar)
            let firstWeekdayOfMonth = calendar.component(.weekday, from: firstOfMonth)
            let leadingSlots = (firstWeekdayOfMonth - calendar.firstWeekday + 7) % 7
            let slotIndex = leadingSlots + (day - 1)
            let row = slotIndex / 7
            let col = slotIndex % 7
            guard (0..<6).contains(row), (0..<7).contains(col) else { return nil }

            let cellWidth = daysRect.width / 7.0
            let cellHeight = daysRect.height / 6.0
            let x = daysRect.minX + CGFloat(col) * cellWidth
            let y = isFlipped
                ? (daysRect.minY + CGFloat(row) * cellHeight)
                : (daysRect.maxY - CGFloat(row + 1) * cellHeight)
            return CGRect(x: x, y: y, width: cellWidth, height: cellHeight)
        }

        /// Validates that both mouse-down and mouse-up landed inside `date`'s exact day cell
        /// (with a small ±tolerance clamped to `daysRect`) while the calendar is showing `date`'s month.
        nonisolated static func isSameDayCellClick(
            downPoint: CGPoint,
            upPoint: CGPoint,
            date: Date,
            displayedMonthStart: Date,
            daysRect: CGRect,
            isFlipped: Bool,
            calendar: Calendar,
            tolerance: CGFloat = cellHitTolerance
        ) -> Bool {
            guard isSameMonth(displayedMonthStart, date, calendar: calendar),
                  let cellRect = dayCellRect(for: date, in: daysRect, isFlipped: isFlipped, calendar: calendar) else {
                return false
            }
            let hitRect = cellRect.insetBy(dx: -tolerance, dy: -tolerance).intersection(daysRect)
            guard !hitRect.isNull, !hitRect.isEmpty else { return false }
            return hitRect.contains(downPoint) && hitRect.contains(upPoint)
        }

        /// Detects clicks on AppKit's top-right `<` / `•` / `>` month-navigation header controls.
        nonisolated static func headerNavigationAction(
            for point: CGPoint,
            in bounds: CGRect,
            isFlipped: Bool
        ) -> HeaderNavigationAction? {
            let navMinY = isFlipped ? bounds.minY : (bounds.maxY - navBarHeight)
            let navRect = CGRect(x: bounds.minX, y: navMinY, width: bounds.width, height: navBarHeight)
            guard navRect.contains(point) else { return nil }
            let prevRect = CGRect(x: bounds.maxX - 45.5, y: navMinY, width: 14.5, height: navBarHeight)
            let resetRect = CGRect(x: bounds.maxX - 31.0, y: navMinY, width: 14.5, height: navBarHeight)
            let nextRect = CGRect(x: bounds.maxX - 16.5, y: navMinY, width: 16.5, height: navBarHeight)
            if prevRect.contains(point) { return .previousMonth }
            if resetRect.contains(point) { return .resetToSelectedMonth }
            if nextRect.contains(point) { return .nextMonth }
            return nil
        }

        func syncDisplayedMonthToDateValue() {
            displayedMonthStart = Self.monthStart(for: dateValue, calendar: effectiveCalendar)
        }

        func applyHeaderNavigation(_ action: HeaderNavigationAction, calendar: Calendar? = nil) {
            let cal = calendar ?? effectiveCalendar
            let current = displayedMonthStart ?? Self.monthStart(for: dateValue, calendar: cal)
            switch action {
            case .previousMonth:
                if let prev = cal.date(byAdding: .month, value: -1, to: current) {
                    displayedMonthStart = Self.monthStart(for: prev, calendar: cal)
                }
            case .nextMonth:
                if let next = cal.date(byAdding: .month, value: 1, to: current) {
                    displayedMonthStart = Self.monthStart(for: next, calendar: cal)
                }
            case .resetToSelectedMonth:
                displayedMonthStart = Self.monthStart(for: dateValue, calendar: cal)
            }
        }

        override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
            didSendActionDuringClick = true
            syncDisplayedMonthToDateValue()
            return super.sendAction(action, to: target)
        }

        override func mouseDown(with event: NSEvent) {
            let downPoint = convert(event.locationInWindow, from: nil)
            let before = dateValue
            let cal = effectiveCalendar
            if displayedMonthStart == nil {
                displayedMonthStart = Self.monthStart(for: before, calendar: cal)
            }
            didSendActionDuringClick = false
            super.mouseDown(with: event)

            guard let upEvent = window?.currentEvent, upEvent.type == .leftMouseUp else {
                if didSendActionDuringClick || dateValue != before {
                    syncDisplayedMonthToDateValue()
                }
                return
            }
            let upPoint = convert(upEvent.locationInWindow, from: nil)

            guard !didSendActionDuringClick && dateValue == before else {
                syncDisplayedMonthToDateValue()
                return
            }

            if let downNav = Self.headerNavigationAction(for: downPoint, in: bounds, isFlipped: isFlipped),
               let upNav = Self.headerNavigationAction(for: upPoint, in: bounds, isFlipped: isFlipped),
               downNav == upNav {
                applyHeaderNavigation(downNav, calendar: cal)
                return
            }

            let currentDisplayedMonth = displayedMonthStart ?? Self.monthStart(for: before, calendar: cal)
            let daysRect = Self.daysGridRect(in: bounds, isFlipped: isFlipped)
            if Self.isSameDayCellClick(
                downPoint: downPoint,
                upPoint: upPoint,
                date: dateValue,
                displayedMonthStart: currentDisplayedMonth,
                daysRect: daysRect,
                isFlipped: isFlipped,
                calendar: cal
            ) {
                onSameDayGridClick?(dateValue)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onSelect: (Date) -> Void

        init(onSelect: @escaping (Date) -> Void) {
            self.onSelect = onSelect
        }

        @objc func dateChanged(_ sender: NSDatePicker) {
            onSelect(sender.dateValue)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> TrackingDatePicker {
        let picker = TrackingDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.isBezeled = true
        picker.isBordered = false
        picker.drawsBackground = false
        picker.calendar = VitalDatePopoverHelper.tzCalendar(for: timeZone)
        picker.timeZone = timeZone
        picker.dateValue = date
        picker.syncDisplayedMonthToDateValue()
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.dateChanged(_:))
        picker.onSameDayGridClick = { [weak coordinator = context.coordinator] selected in
            coordinator?.onSelect(selected)
        }
        return picker
    }

    func updateNSView(_ nsView: TrackingDatePicker, context: Context) {
        context.coordinator.onSelect = onSelect
        nsView.onSameDayGridClick = { [weak coordinator = context.coordinator] selected in
            coordinator?.onSelect(selected)
        }
        var needsMonthSync = false
        if nsView.timeZone != timeZone {
            nsView.calendar = VitalDatePopoverHelper.tzCalendar(for: timeZone)
            nsView.timeZone = timeZone
            needsMonthSync = true
        }
        if nsView.dateValue != date {
            nsView.dateValue = date
            needsMonthSync = true
        }
        if needsMonthSync {
            nsView.syncDisplayedMonthToDateValue()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TrackingDatePicker, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        guard intrinsic.width > 0, intrinsic.height > 0 else { return nil }
        return intrinsic
    }
}

struct VitalDatePopoverContent: View {
    @Binding var date: Date
    let isAllDay: Bool
    let timeZone: TimeZone
    var onMutated: () -> Void
    var onCancel: () -> Void
    var onClear: (() -> Void)?
    var onDone: () -> Void

    private var trackedDateBinding: Binding<Date> {
        Binding(
            get: { date },
            set: { next in
                if next != date {
                    date = next
                    onMutated()
                }
            }
        )
    }

    private var hourBinding: Binding<Int> {
        VitalDatePopoverHelper.hourBinding(for: $date, timeZone: timeZone, onMutated: onMutated)
    }

    private var minuteBinding: Binding<Int> {
        VitalDatePopoverHelper.minuteBinding(for: $date, timeZone: timeZone, onMutated: onMutated)
    }

    var body: some View {
        let minuteValues = VitalTimeOptions.minuteChoices(including: minuteBinding.wrappedValue)
        VStack(alignment: .leading, spacing: 10) {
            // Quick date presets
            HStack(spacing: 6) {
                quickPreset("今天") { setDayOffset(0) }
                quickPreset("明天") { setDayOffset(1) }
                quickPreset("3 天后") { setDayOffset(3) }
                quickPreset("下周") { setDayOffset(7) }
            }

            DatePicker("", selection: trackedDateBinding, displayedComponents: [.date])
                .datePickerStyle(.graphical)
                .labelsHidden()
                .environment(\.timeZone, timeZone)
                .tint(Theme.accent)

            if !isAllDay {
                VitalDivider(style: .subtle)
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.accent)
                    Text("时间")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.muted)
                    Spacer()
                    VitalDropdown(
                        options: (0..<24).map { VitalMenuOption(value: $0, label: String(format: "%02d 时", $0)) },
                        selection: hourBinding,
                        compact: true
                    )
                    .frame(width: 72)
                    Text(":")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.muted)
                    VitalDropdown(
                        options: minuteValues.map { VitalMenuOption(value: $0, label: String(format: "%02d 分", $0)) },
                        selection: minuteBinding,
                        compact: true
                    )
                    .frame(width: 72)
                }
            }

            VitalDivider(style: .subtle)

            HStack(spacing: 8) {
                if let onClear {
                    Button("清除") { onClear() }
                        .buttonStyle(VitalDangerButtonStyle(compact: true))
                }
                Spacer()
                Button("取消") { onCancel() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
                Button("完成") { onDone() }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
            }
        }
        .padding(14)
        .frame(width: 286)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func quickPreset(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
    }

    private func setDayOffset(_ days: Int) {
        VitalDatePopoverHelper.setDayOffset(
            days,
            date: $date,
            isAllDay: isAllDay,
            timeZone: timeZone,
            onMutated: onMutated
        )
    }
}
