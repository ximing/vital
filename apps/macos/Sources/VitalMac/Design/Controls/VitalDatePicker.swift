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
        var onSameDayGridClick: ((Date) -> Void)?
        var didSendActionDuringClick = false

        override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
            didSendActionDuringClick = true
            return super.sendAction(action, to: target)
        }

        override func mouseDown(with event: NSEvent) {
            let localPoint = convert(event.locationInWindow, from: nil)
            let before = dateValue
            didSendActionDuringClick = false
            super.mouseDown(with: event)
            // Exclude top month-navigation + weekday header (~38pt) so browsing months does not trigger selection.
            let isInDayGrid = isFlipped ? (localPoint.y >= 38) : (localPoint.y <= bounds.height - 38)
            if isInDayGrid && !didSendActionDuringClick && dateValue == before {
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
        if nsView.timeZone != timeZone {
            nsView.calendar = VitalDatePopoverHelper.tzCalendar(for: timeZone)
            nsView.timeZone = timeZone
        }
        if nsView.dateValue != date {
            nsView.dateValue = date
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
