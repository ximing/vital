import AppKit
import SwiftUI

// MARK: - Mineral Garden Custom Controls Kit
// Replaces default macOS Aqua blue checkboxes, grey popup chevrons, chunky segmented controls,
// and Aqua DatePicker/TextField chrome with cohesive Mineral Garden surfaces & emerald accents.

struct VitalSegmentedOption<T: Hashable>: Identifiable {
    let value: T
    let label: String
    var tint: Color? = nil
    var id: T { value }
}

/// Custom Mineral Garden segmented pill control with optional per-option semantic tint.
struct VitalSegmentedControl<T: Hashable>: View {
    let options: [VitalSegmentedOption<T>]
    @Binding var selection: T
    var compact: Bool = false

    @State private var userTapCount: Int = 0

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { opt in
                let active = (selection == opt.value)
                let activeColor = opt.tint ?? Theme.accent
                Button {
                    if selection != opt.value {
                        selection = opt.value
                        userTapCount += 1
                    }
                } label: {
                    Text(opt.label)
                        .font(.system(size: compact ? 11.5 : 12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? (opt.tint != nil ? activeColor : Theme.ink) : Theme.muted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, compact ? 6 : 8)
                        .padding(.vertical, compact ? 4 : 5)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                    .fill(opt.tint != nil ? activeColor.opacity(0.14) : Theme.controlThumb)
                                    .shadow(
                                        color: opt.tint != nil ? .clear : Theme.cardShadow,
                                        radius: 2,
                                        x: 0,
                                        y: 1
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                            .strokeBorder(opt.tint != nil ? activeColor.opacity(0.28) : Theme.cardEdge, lineWidth: 0.5)
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(opt.label)
                .accessibilityValue(active ? "已选中" : "未选中")
                .vitalAccessibilitySelected(active)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: userTapCount)
        .padding(3)
        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct VitalMenuOption<T: Hashable>: Identifiable {
    let value: T
    let label: String
    var icon: String? = nil
    var id: T { value }
}

/// Custom Mineral Garden dropdown menu without macOS Aqua blue chevron pills.
/// Uses an inline `Picker` inside `Menu` so AppKit renders native left checkmarks cleanly alongside icons
/// and ignores no-op re-selections of the already-active value.
struct VitalDropdown<T: Hashable>: View {
    let options: [VitalMenuOption<T>]
    @Binding var selection: T
    var placeholder: String = "选择"
    var fallbackLabel: String? = nil
    var leadingIcon: String? = nil
    var disabled: Bool = false
    var compact: Bool = false

    @State private var hovering: Bool = false

    private var currentLabel: String {
        options.first(where: { $0.value == selection })?.label ?? fallbackLabel ?? placeholder
    }

    private var deduplicatedSelection: Binding<T> {
        Binding(
            get: { selection },
            set: { next in
                if next != selection {
                    selection = next
                }
            }
        )
    }

    var body: some View {
        let hasMatch = options.contains(where: { $0.value == selection })
        Menu {
            Picker("", selection: deduplicatedSelection) {
                if !hasMatch, let fallbackLabel {
                    Text(fallbackLabel).tag(selection)
                }
                ForEach(options) { opt in
                    if let icon = opt.icon {
                        Label(opt.label, systemImage: icon).tag(opt.value)
                    } else {
                        Text(opt.label).tag(opt.value)
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                if let leadingIcon {
                    Image(systemName: leadingIcon)
                        .font(.system(size: 11.5))
                        .foregroundStyle(disabled ? Theme.tertiary : Theme.muted)
                }
                Text(currentLabel)
                    .font(.system(size: compact ? 12 : 12.5, weight: .medium))
                    .foregroundStyle(disabled ? Theme.tertiary : Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, compact ? 8 : 10)
            .frame(height: compact ? 26 : 29)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                disabled ? Theme.surfaceSubtle.opacity(0.55) : (hovering ? Theme.surfaceMuted : Theme.surfaceSubtle),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(maxWidth: .infinity)
        .disabled(disabled)
        .opacity(disabled ? 0.58 : 1.0)
        .onHover { hovering = $0 }
    }
}

/// Custom Mineral Garden emerald checkbox (replaces system blue Aqua checkbox).
struct VitalCheckbox: View {
    let label: String
    @Binding var isOn: Bool
    var disabled: Bool = false
    var fontSize: CGFloat = 12.5

    @State private var userTapCount: Int = 0

    var body: some View {
        Button {
            guard !disabled else { return }
            isOn.toggle()
            userTapCount += 1
        } label: {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(isOn ? Theme.accent : Theme.surface)
                        .frame(width: 15.5, height: 15.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .strokeBorder(isOn ? Theme.accent : Theme.tertiary.opacity(0.55), lineWidth: 1.2)
                        )
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Theme.onAccent)
                    }
                }
                .animation(.easeInOut(duration: 0.12), value: userTapCount)
                if !label.isEmpty {
                    Text(label)
                        .font(.system(size: fontSize))
                        .foregroundStyle(disabled ? Theme.tertiary : Theme.ink)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1.0)
        .accessibilityLabel(label.isEmpty ? "复选框" : label)
        .accessibilityValue(isOn ? "已勾选" : "未勾选")
        .vitalAccessibilitySelected(isOn)
    }
}

/// Custom Mineral Garden pill switch for Settings rows.
struct VitalSwitchRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var trailingBadge: String? = nil

    @State private var userTapCount: Int = 0

    var body: some View {
        Button {
            isOn.toggle()
            userTapCount += 1
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                Spacer(minLength: 8)
                if let trailingBadge {
                    Text(trailingBadge)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? Theme.accent : Theme.tertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(isOn ? Theme.selected : Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 6))
                }
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Theme.accent : Theme.surfaceMuted)
                        .frame(width: 34, height: 19)
                    Circle()
                        .fill(isOn ? Theme.onAccent : Theme.surface)
                        .frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.16), radius: 1.5, y: 0.5)
                        .padding(.horizontal, 2.5)
                }
                .animation(.easeInOut(duration: 0.14), value: userTapCount)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }
}

/// Compact Mineral Garden toggle chip for boolean task flags (置顶 / 可委托助手 / 里程碑 / 全天 / AI 解析).
struct VitalToggleChip: View {
    let label: String
    let icon: String
    @Binding var isOn: Bool
    var disabled: Bool = false

    @State private var userTapCount: Int = 0
    @State private var hovering: Bool = false

    var body: some View {
        Button {
            guard !disabled else { return }
            isOn.toggle()
            userTapCount += 1
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
                    .font(.system(size: 12, weight: isOn ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? Theme.accent : (disabled ? Theme.tertiary : Theme.muted))
            .padding(.horizontal, 9)
            .frame(height: 27)
            .background(
                isOn ? Theme.selected : (hovering && !disabled ? Theme.surfaceMuted : Theme.surfaceSubtle),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .animation(.easeInOut(duration: 0.12), value: userTapCount)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .vitalAccessibilitySelected(isOn)
    }
}

private extension View {
    @ViewBuilder
    func vitalAccessibilitySelected(_ isSelected: Bool) -> some View {
        if isSelected {
            self.accessibilityAddTraits(.isSelected)
        } else {
            self.accessibilityRemoveTraits(.isSelected)
        }
    }
}

/// Mineral Garden text field styled consistently across light & dark modes with focus ring & full-box click focus.
struct VitalTextField: View {
    let placeholder: String
    @Binding var text: String
    var fontSize: CGFloat = 13
    var monospaced: Bool = false
    var autoFocus: Bool = false
    var onSubmit: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(monospaced ? .system(size: fontSize, design: .monospaced) : .system(size: fontSize))
            .foregroundStyle(Theme.ink)
            .focused($isFocused)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .onAppear {
                if autoFocus {
                    DispatchQueue.main.async { isFocused = true }
                }
            }
            .onSubmit { onSubmit?() }
    }
}

struct VitalSecureField: View {
    let placeholder: String
    @Binding var text: String
    var fontSize: CGFloat = 13
    var onSubmit: (() -> Void)? = nil

    @FocusState private var isFocused: Bool

    var body: some View {
        SecureField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: fontSize))
            .foregroundStyle(Theme.ink)
            .focused($isFocused)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .onSubmit { onSubmit?() }
    }
}

/// Mineral Garden integer stepper (`−`  value  `+`) replacing Aqua Stepper.
struct VitalStepper: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit: String = ""

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink)
            Spacer()
            HStack(spacing: 0) {
                Button {
                    if value > range.lowerBound { value -= 1 }
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 26)
                        .foregroundStyle(value > range.lowerBound ? Theme.ink : Theme.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(value <= range.lowerBound)

                VitalDivider(style: .subtle, axis: .vertical).frame(height: 14)

                Text("\(value)\(unit)")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .frame(minWidth: 44)

                VitalDivider(style: .subtle, axis: .vertical).frame(height: 14)

                Button {
                    if value < range.upperBound { value += 1 }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 26)
                        .foregroundStyle(value < range.upperBound ? Theme.ink : Theme.tertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(value >= range.upperBound)
            }
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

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
private struct VitalGraphicalCalendarPicker: NSViewRepresentable {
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

private struct VitalDatePopoverContent: View {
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

/// Adaptive wrapping horizontal layout so toggle chips gracefully flow onto a second line on narrow windows.
struct VitalFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxW + 0.5 {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}

// MARK: - Unified Task Schedule Popover & Compact Toolbar Pickers

/// Pure formatter for compact schedule summary chips (shared by UI and unit tests).
enum VitalScheduleSummary {
    static func dayLabel(for date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let targetYmd = VitalDate.ymd(date, timeZone: timeZone)
        let todayYmd = VitalDate.ymd(now, timeZone: timeZone)
        if targetYmd == todayYmd { return "今天" }
        var cal = Calendar.current
        cal.timeZone = timeZone
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           VitalDate.ymd(tomorrow, timeZone: timeZone) == targetYmd {
            return "明天"
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           VitalDate.ymd(yesterday, timeZone: timeZone) == targetYmd {
            return "昨天"
        }
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let nowComps = cal.dateComponents([.year], from: now)
        if let y = comps.year, let m = comps.month, let d = comps.day {
            if y != nowComps.year {
                return "\(y)/\(m)/\(d)"
            }
            return "\(m)月\(d)日"
        }
        return targetYmd
    }

    static func isOverdue(_ state: TaskScheduleState, isDone: Bool, now: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        guard !isDone, state.hasDueDate else { return false }
        let dueYmd = VitalDate.ymd(state.dueDate, timeZone: timeZone)
        let todayYmd = VitalDate.ymd(now, timeZone: timeZone)
        if state.isAllDay {
            return dueYmd < todayYmd
        }
        return state.dueDate < now
    }

    static func isToday(_ state: TaskScheduleState, now: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        let todayYmd = VitalDate.ymd(now, timeZone: timeZone)
        if state.hasDueDate && VitalDate.ymd(state.dueDate, timeZone: timeZone) == todayYmd { return true }
        if !state.hasDueDate && state.hasStartDate && VitalDate.ymd(state.startDate, timeZone: timeZone) == todayYmd { return true }
        return false
    }

    static func shortReminderLabel(mode: String, offsetMinutes: Int) -> String? {
        switch mode {
        case "due": return "到期"
        case "offset":
            if offsetMinutes == 1440 { return "1天前" }
            if offsetMinutes % 60 == 0 { return "\(offsetMinutes / 60)h前" }
            return "\(offsetMinutes)分前"
        case "custom": return "定时"
        default: return nil
        }
    }

    static func shortRecurrenceLabel(_ kind: String) -> String? {
        switch kind {
        case "daily": return "每天"
        case "weekly": return "每周"
        case "monthly": return "每月"
        case "yearly": return "每年"
        case "weekdays": return "工作日"
        case "weekends": return "周末"
        case "legal_workdays": return "法定工作日"
        case "holidays": return "节假日"
        case TaskScheduleState.customRecurrenceSentinel: return "自定义"
        default: return nil
        }
    }

    static func label(for state: TaskScheduleState, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard state.hasAnyDate else { return "添加日期" }
        if state.hasDueDate {
            let dueDay = dayLabel(for: state.dueDate, now: now, timeZone: timeZone)
            if state.hasStartDate {
                let startYmd = VitalDate.ymd(state.startDate, timeZone: timeZone)
                let dueYmd = VitalDate.ymd(state.dueDate, timeZone: timeZone)
                if state.isAllDay {
                    if startYmd == dueYmd { return dueDay }
                    let startDay = dayLabel(for: state.startDate, now: now, timeZone: timeZone)
                    return "\(startDay) – \(dueDay)"
                } else {
                    let sTime = VitalDate.shortTime(state.startDate, timeZone: timeZone)
                    let dTime = VitalDate.shortTime(state.dueDate, timeZone: timeZone)
                    if startYmd == dueYmd {
                        return sTime == dTime ? "\(dueDay) \(dTime)" : "\(dueDay) \(sTime)–\(dTime)"
                    }
                    let startDay = dayLabel(for: state.startDate, now: now, timeZone: timeZone)
                    return "\(startDay) \(sTime) – \(dueDay) \(dTime)"
                }
            }
            return state.isAllDay ? dueDay : "\(dueDay) \(VitalDate.shortTime(state.dueDate, timeZone: timeZone))"
        }
        let startDay = dayLabel(for: state.startDate, now: now, timeZone: timeZone)
        return state.isAllDay ? "\(startDay) 开始" : "\(startDay) \(VitalDate.shortTime(state.startDate, timeZone: timeZone)) 开始"
    }
}

/// Unified Schedule Popover trigger pill + full date/time/start/reminder/recurrence editor popover.
/// Buffers edits inside the popover so opening and clicking outside without changes never mutates bindings.
struct VitalTaskScheduleButton: View {
    @Binding var schedule: TaskScheduleState
    var isDone: Bool = false
    var timeZone: TimeZone = .current
    var compact: Bool = false
    var disabled: Bool = false
    var onCommit: (() -> Void)? = nil

    @State private var showPopover: Bool = false
    @State private var hovering: Bool = false
    @State private var draft: TaskScheduleState = TaskScheduleState()
    @State private var userModified: Bool = false
    @State private var committedExplicitly: Bool = false

    private func commitIfNeeded() {
        if draft != schedule {
            schedule = draft
            onCommit?()
        }
    }

    var body: some View {
        let overdue = VitalScheduleSummary.isOverdue(schedule, isDone: isDone, timeZone: timeZone)
        let today = VitalScheduleSummary.isToday(schedule, timeZone: timeZone)
        let text = VitalScheduleSummary.label(for: schedule, timeZone: timeZone)
        let hasReminder = schedule.hasDueDate && schedule.reminderMode != "none"
        let hasRepeat = schedule.hasDueDate && !schedule.recurrenceKind.isEmpty

        let fgColor: Color = {
            if !schedule.hasAnyDate { return Theme.muted }
            if overdue { return Theme.danger }
            if today { return Theme.accent }
            return Theme.ink
        }()
        let bgColor: Color = {
            if overdue { return Theme.dangerSoft }
            if today { return Theme.selected }
            if (hovering || showPopover) && !disabled { return Theme.surfaceMuted }
            return Theme.surfaceSubtle
        }()
        let borderColor: Color = (showPopover && !disabled) ? Theme.accent.opacity(0.45) : .clear

        Button {
            guard !disabled else { return }
            draft = schedule
            userModified = false
            committedExplicitly = false
            showPopover = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: schedule.hasAnyDate && !schedule.isAllDay ? "calendar.badge.clock" : "calendar")
                    .font(.system(size: compact ? 11.5 : 12, weight: .medium))
                Text(text)
                    .font(.system(size: compact ? 12 : 12.5, weight: schedule.hasAnyDate ? .medium : .regular).monospacedDigit())
                    .lineLimit(1)
                if hasReminder {
                    Image(systemName: "bell.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(overdue ? Theme.danger : Theme.accent)
                        .help(VitalScheduleSummary.shortReminderLabel(mode: schedule.reminderMode, offsetMinutes: schedule.reminderOffsetMinutes) ?? "已设提醒")
                }
                if hasRepeat {
                    Image(systemName: "repeat")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(overdue ? Theme.danger : Theme.accent)
                        .help(VitalScheduleSummary.shortRecurrenceLabel(schedule.recurrenceKind) ?? "重复任务")
                }
            }
            .foregroundStyle(fgColor)
            .padding(.horizontal, compact ? 9 : 10)
            .frame(height: compact ? 27 : 29)
            .background(bgColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.65 : 1.0)
        .layoutPriority(2)
        .onHover { hovering = $0 }
        .onChange(of: showPopover) { _, open in
            if !open && !committedExplicitly && userModified {
                commitIfNeeded()
            }
        }
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VitalTaskSchedulePopoverContent(
                draft: $draft,
                timeZone: timeZone,
                onMutated: { userModified = true },
                onCancel: {
                    committedExplicitly = true
                    userModified = false
                    showPopover = false
                },
                onClear: {
                    committedExplicitly = true
                    draft.hasDueDate = false
                    draft.hasStartDate = false
                    draft.isAllDay = true
                    draft.reminderMode = "none"
                    draft.recurrenceKind = ""
                    showPopover = false
                    commitIfNeeded()
                },
                onDone: {
                    committedExplicitly = true
                    showPopover = false
                    commitIfNeeded()
                }
            )
        }
    }
}

private struct VitalTaskSchedulePopoverContent: View {
    @Binding var draft: TaskScheduleState
    let timeZone: TimeZone
    var onMutated: () -> Void
    var onCancel: () -> Void
    var onClear: () -> Void
    var onDone: () -> Void

    @State private var fallbackDisplayDate: Date = Date()

    private var tzCalendar: Calendar {
        VitalDatePopoverHelper.tzCalendar(for: timeZone)
    }

    private var displayedCalendarDate: Date {
        draft.hasDueDate ? draft.dueDate : (draft.hasStartDate ? draft.startDate : fallbackDisplayDate)
    }

    private func selectCalendarDate(_ next: Date) {
        let cal = tzCalendar
        let dayComps = cal.dateComponents([.year, .month, .day], from: next)
        let prevTime = cal.dateComponents([.hour, .minute], from: draft.hasDueDate ? draft.dueDate : fallbackDisplayDate)
        var merged = dayComps
        merged.hour = draft.isAllDay ? 9 : (prevTime.hour ?? 9)
        merged.minute = draft.isAllDay ? 0 : (prevTime.minute ?? 0)
        if let resolved = cal.date(from: merged) {
            let changed = !draft.hasDueDate || resolved != draft.dueDate
            draft.dueDate = resolved
            draft.hasDueDate = true
            if changed {
                onMutated()
            }
        }
    }

    private var dueHourBinding: Binding<Int> {
        VitalDatePopoverHelper.hourBinding(for: $draft.dueDate, timeZone: timeZone, onMutated: onMutated)
    }

    private var dueMinuteBinding: Binding<Int> {
        VitalDatePopoverHelper.minuteBinding(for: $draft.dueDate, timeZone: timeZone, onMutated: onMutated)
    }

    private var unifiedReminderSelection: Binding<String> {
        Binding(
            get: {
                switch draft.reminderMode {
                case "due": return "due"
                case "offset": return "offset:\(draft.reminderOffsetMinutes)"
                case "custom": return "custom"
                default: return "none"
                }
            },
            set: { token in
                if token == "none" {
                    draft.reminderMode = "none"
                } else if token == "due" {
                    draft.reminderMode = "due"
                } else if token == "custom" {
                    if draft.reminderMode != "custom" {
                        draft.customReminderDate = draft.dueDate.addingTimeInterval(-900)
                    }
                    draft.reminderMode = "custom"
                } else if token.hasPrefix("offset:"), let mins = Int(token.dropFirst("offset:".count)) {
                    draft.reminderMode = "offset"
                    draft.reminderOffsetMinutes = mins
                }
                onMutated()
            }
        )
    }

    private var unifiedReminderOptions: [VitalMenuOption<String>] {
        var presets = [5, 15, 30, 60, 1440]
        if draft.reminderMode == "offset", draft.reminderOffsetMinutes > 0, !presets.contains(draft.reminderOffsetMinutes) {
            presets.append(draft.reminderOffsetMinutes)
            presets.sort()
        }
        var opts: [VitalMenuOption<String>] = [
            VitalMenuOption(value: "none", label: "不提醒"),
            VitalMenuOption(value: "due", label: "到期时"),
        ]
        for mins in presets {
            let label: String
            if mins == 1440 { label = "提前 1 天" }
            else if mins % 60 == 0 { label = "提前 \(mins / 60) 小时" }
            else { label = "提前 \(mins) 分钟" }
            opts.append(VitalMenuOption(value: "offset:\(mins)", label: label))
        }
        opts.append(VitalMenuOption(value: "custom", label: "自定义时间"))
        return opts
    }

    private var recurrenceOptions: [VitalMenuOption<String>] {
        var opts: [VitalMenuOption<String>] = [
            VitalMenuOption(value: "", label: "不重复"),
            VitalMenuOption(value: "daily", label: "每天"),
            VitalMenuOption(value: "weekly", label: "每周"),
            VitalMenuOption(value: "monthly", label: "每月"),
            VitalMenuOption(value: "yearly", label: "每年"),
            VitalMenuOption(value: "weekdays", label: "工作日"),
            VitalMenuOption(value: "weekends", label: "周末"),
            VitalMenuOption(value: "legal_workdays", label: "法定工作日"),
            VitalMenuOption(value: "holidays", label: "法定节假日"),
        ]
        if draft.hasCustomRecurrence {
            opts.insert(VitalMenuOption(value: TaskScheduleState.customRecurrenceSentinel, label: "自定义规则"), at: 1)
        }
        return opts
    }

    private var recurrenceBinding: Binding<String> {
        Binding(
            get: { draft.recurrenceKind },
            set: { next in
                if next != draft.recurrenceKind {
                    draft.recurrenceKind = next
                    onMutated()
                }
            }
        )
    }

    private var allDayBinding: Binding<Bool> {
        Binding(
            get: { draft.isAllDay },
            set: { next in
                if next != draft.isAllDay {
                    draft.isAllDay = next
                    if !next {
                        ensureReasonableTime(for: \.dueDate)
                        if draft.hasStartDate { ensureReasonableTime(for: \.startDate) }
                    }
                    onMutated()
                }
            }
        )
    }

    var body: some View {
        let dueMinutes = VitalTimeOptions.minuteChoices(including: dueMinuteBinding.wrappedValue)
        let todayYmd = VitalDate.ymd(Date(), timeZone: timeZone)
        let currentDueYmd = draft.hasDueDate ? VitalDate.ymd(draft.dueDate, timeZone: timeZone) : nil

        VStack(alignment: .leading, spacing: 10) {
            // Quick day presets
            HStack(spacing: 6) {
                presetChip("今天", active: currentDueYmd == todayYmd) { setDayOffset(0) }
                presetChip("明天", active: currentDueYmd == offsetYmd(1)) { setDayOffset(1) }
                presetChip("3 天后", active: currentDueYmd == offsetYmd(3)) { setDayOffset(3) }
                presetChip("下周", active: currentDueYmd == offsetYmd(7)) { setDayOffset(7) }
            }

            VitalGraphicalCalendarPicker(
                date: displayedCalendarDate,
                timeZone: timeZone,
                onSelect: selectCalendarDate
            )
            .tint(Theme.accent)

            VitalDivider(style: .subtle)

            // All-day toggle + time picker
            HStack(spacing: 8) {
                VitalCheckbox(label: "全天", isOn: allDayBinding, disabled: !draft.hasAnyDate, fontSize: 12)
                Spacer()
                if draft.hasDueDate && !draft.isAllDay {
                    VitalDropdown(
                        options: (0..<24).map { VitalMenuOption(value: $0, label: String(format: "%02d时", $0)) },
                        selection: dueHourBinding,
                        compact: true
                    )
                    .frame(width: 68)
                    Text(":")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.muted)
                    VitalDropdown(
                        options: dueMinutes.map { VitalMenuOption(value: $0, label: String(format: "%02d分", $0)) },
                        selection: dueMinuteBinding,
                        compact: true
                    )
                    .frame(width: 68)
                }
            }

            // Optional Start Date row (progressive disclosure — single link until enabled)
            if draft.hasStartDate {
                HStack(spacing: 8) {
                    Text("开始")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 32, alignment: .leading)
                    VitalDateField(
                        placeholder: "开始时间",
                        date: Binding(
                            get: { draft.startDate },
                            set: { next in
                                draft.startDate = next
                                onMutated()
                            }
                        ),
                        isAllDay: draft.isAllDay,
                        isSet: true,
                        timeZone: timeZone,
                        commitImmediately: true,
                        onClear: {
                            draft.hasStartDate = false
                            onMutated()
                        }
                    )
                }
            } else {
                Button {
                    draft.startDate = draft.hasDueDate ? draft.dueDate : Date()
                    draft.hasStartDate = true
                    onMutated()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 11.5))
                        Text("添加开始时间")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
            }

            VitalDivider(style: .subtle)

            // Unified Reminder + Repeat rows
            HStack(spacing: 8) {
                Text("提醒")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 32, alignment: .leading)
                VitalDropdown(
                    options: unifiedReminderOptions,
                    selection: unifiedReminderSelection,
                    leadingIcon: "bell",
                    disabled: !draft.hasDueDate,
                    compact: true
                )
            }

            if draft.hasDueDate && draft.reminderMode == "custom" {
                HStack(spacing: 8) {
                    Text("时刻")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 32, alignment: .leading)
                    VitalDateField(
                        placeholder: "选择提醒时间",
                        date: Binding(
                            get: { draft.customReminderDate },
                            set: { next in
                                draft.customReminderDate = next
                                onMutated()
                            }
                        ),
                        isAllDay: false,
                        isSet: true,
                        timeZone: timeZone,
                        commitImmediately: true
                    )
                }
            }

            HStack(spacing: 8) {
                Text("重复")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 32, alignment: .leading)
                VitalDropdown(
                    options: recurrenceOptions,
                    selection: recurrenceBinding,
                    leadingIcon: "repeat",
                    disabled: !draft.hasDueDate,
                    compact: true
                )
            }

            VitalDivider(style: .subtle)

            HStack(spacing: 8) {
                if draft.hasAnyDate {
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
        .frame(width: 304)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func presetChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Theme.accent : Theme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(active ? Theme.selected : Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func offsetYmd(_ days: Int) -> String {
        let cal = tzCalendar
        let target = cal.date(byAdding: .day, value: days, to: Date()) ?? Date()
        return VitalDate.ymd(target, timeZone: timeZone)
    }

    private func setDayOffset(_ days: Int) {
        if let updated = VitalDatePopoverHelper.dateBySettingDayOffset(
            days,
            preservingTimeFrom: draft.dueDate,
            isAllDay: draft.isAllDay,
            timeZone: timeZone
        ) {
            draft.dueDate = updated
            draft.hasDueDate = true
            onMutated()
        }
    }

    private func ensureReasonableTime(for keyPath: WritableKeyPath<TaskScheduleState, Date>) {
        let cal = tzCalendar
        var comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: draft[keyPath: keyPath])
        if comps.hour == 0 && comps.minute == 0 {
            comps.hour = 9
            comps.minute = 0
            if let d = cal.date(from: comps) {
                draft[keyPath: keyPath] = d
            }
        }
    }
}

/// Compact Mineral Garden toolbar Priority icon/pill menu (shared by TaskDetailEditor & QuickCreateTaskSheet).
struct VitalPriorityMenuButton: View {
    @Binding var priority: Int
    var compact: Bool = false

    @State private var hovering: Bool = false

    private var deduplicatedBinding: Binding<Int> {
        Binding(
            get: { priority },
            set: { next in
                if next != priority {
                    priority = next
                }
            }
        )
    }

    var body: some View {
        let elevated = Theme.isElevatedPriority(priority)
        let tint = Theme.priorityColor(priority)
        let bg: Color = {
            switch priority {
            case 0: return Theme.dangerSoft
            case 1: return Theme.warningSoft
            case 2: return Theme.selected
            default: return hovering ? Theme.surfaceSubtle : .clear
            }
        }()

        Menu {
            Picker("", selection: deduplicatedBinding) {
                Label("紧急", systemImage: "flag.fill").tag(0)
                Label("高优先级", systemImage: "flag.fill").tag(1)
                Label("中优先级", systemImage: "flag.fill").tag(2)
                Label("普通", systemImage: "flag").tag(3)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: elevated ? "flag.fill" : "flag")
                    .font(.system(size: compact ? 12 : 12.5, weight: .semibold))
                if elevated {
                    Text(Theme.priorityLabel(priority))
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(elevated ? tint : Theme.muted)
            .padding(.horizontal, elevated ? 8 : 7)
            .frame(height: compact ? 27 : 29)
            .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .layoutPriority(1)
        .help("优先级：\(Theme.priorityLabel(priority))")
        .onHover { hovering = $0 }
    }
}

/// Tight-hugging max-width cap layout: hugs short content tightly while clamping wide content at `maxWidth`.
private struct VitalMaxWidthContainer: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let sub = subviews.first else { return .zero }
        let clamped = ProposedViewSize(width: min(proposal.width ?? maxWidth, maxWidth), height: proposal.height)
        let size = sub.sizeThatFits(clamped)
        return CGSize(width: min(size.width, maxWidth), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let sub = subviews.first else { return }
        sub.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// Compact Mineral Garden toolbar List selector pill (shared by TaskDetailEditor & QuickCreateTaskSheet).
struct VitalCompactListMenu: View {
    let options: [VitalMenuOption<String>]
    @Binding var selection: String
    var placeholder: String = "选择清单"
    var fallbackLabel: String? = nil
    var disabled: Bool = false
    var maxWidth: CGFloat = 136

    @State private var hovering: Bool = false

    private var currentOption: VitalMenuOption<String>? {
        options.first(where: { $0.value == selection })
    }

    private var deduplicatedBinding: Binding<String> {
        Binding(
            get: { selection },
            set: { next in
                if next != selection {
                    selection = next
                }
            }
        )
    }

    var body: some View {
        let label = currentOption?.label ?? fallbackLabel ?? placeholder
        let icon = currentOption?.icon ?? "tray"
        Menu {
            Picker("", selection: deduplicatedBinding) {
                if currentOption == nil, let fallbackLabel {
                    Text(fallbackLabel).tag(selection)
                }
                ForEach(options) { opt in
                    if let ic = opt.icon {
                        Label(opt.label, systemImage: ic).tag(opt.value)
                    } else {
                        Text(opt.label).tag(opt.value)
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            VitalMaxWidthContainer(maxWidth: maxWidth) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                }
                .padding(.horizontal, 8)
                .frame(height: 27)
                .background(
                    hovering && !disabled ? Theme.surfaceMuted : Theme.surfaceSubtle,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(Rectangle())
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .layoutPriority(-1)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1.0)
        .help("所属清单：\(label)")
        .onHover { hovering = $0 }
    }
}

// MARK: - Shared Inline Task Quick-Add Bar & Reschedule Context Menu

/// Reusable inline quick-add bar shared by `TodayView` and `TodosView` (aligned with Web's `QuickAdd`).
/// Bundles title entry with inline Schedule Popover, Priority menu, and optional AI natural-language toggle.
struct VitalTaskQuickAddBar: View {
    let store: VitalStore
    let placeholder: String
    var aiPlaceholder: String = "输入自然语言，如「明天下午三点开评审会 高优先级」…"
    var showAIToggle: Bool = false
    var defaultDueToday: Bool = true
    var targetListId: String? = nil
    var compact: Bool = false

    @State private var title: String = ""
    @State private var useAI: Bool = false
    @State private var priority: Int = TaskSchedule.defaultTaskPriority
    @State private var schedule: TaskScheduleState = TaskScheduleState()
    @State private var initializedSchedule: Bool = false
    @State private var submitting: Bool = false

    private var canShowSubmit: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || submitting
    }

    private var submitButton: some View {
        Button {
            submit()
        } label: {
            if submitting {
                ProgressView().controlSize(.mini).tint(Theme.onAccent)
            } else {
                Text("添加")
            }
        }
        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
        .disabled(submitting)
    }

    var body: some View {
        Group {
            if compact {
                // 2-row card composer for narrow Todos column (aligned with Web QuickAdd variant="card")
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: useAI ? "sparkles" : "plus.circle.fill")
                            .font(.system(size: 14.5))
                            .foregroundStyle(Theme.accent)

                        TextField(useAI ? aiPlaceholder : placeholder, text: $title)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink)
                            .onSubmit { submit() }
                    }

                    HStack(spacing: 6) {
                        if !useAI {
                            VitalTaskScheduleButton(
                                schedule: $schedule,
                                timeZone: store.userTimeZone,
                                compact: true
                            )
                            VitalPriorityMenuButton(priority: $priority, compact: true)
                        }

                        if showAIToggle {
                            VitalToggleChip(label: "AI 解析", icon: "sparkles", isOn: $useAI)
                        }

                        Spacer(minLength: 4)

                        if canShowSubmit {
                            submitButton
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: useAI ? "sparkles" : "plus.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.accent)

                    TextField(useAI ? aiPlaceholder : placeholder, text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink)
                        .onSubmit { submit() }

                    if !useAI {
                        VitalTaskScheduleButton(
                            schedule: $schedule,
                            timeZone: store.userTimeZone,
                            compact: true
                        )
                        VitalPriorityMenuButton(priority: $priority, compact: true)
                    }

                    if showAIToggle {
                        VitalToggleChip(label: "AI 解析", icon: "sparkles", isOn: $useAI)
                    }

                    if canShowSubmit {
                        submitButton
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        }
        .vitalCard(cornerRadius: 12)
        .onAppear {
            if !initializedSchedule {
                resetSchedule()
                initializedSchedule = true
            }
        }
        .onChange(of: defaultDueToday) { _, _ in
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resetSchedule()
            }
        }
        .onChange(of: targetListId) { _, _ in
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resetSchedule()
            }
        }
        .onChange(of: store.currentDayKey) { _, _ in
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                resetSchedule()
            }
        }
    }

    private func resetSchedule() {
        schedule = defaultDueToday
            ? TaskScheduleState.todayDefault(timeZone: store.userTimeZone)
            : TaskScheduleState()
    }

    private func submit() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !submitting else { return }
        submitting = true
        let gen = store.sessionGeneration
        let input = QuickTaskInput(
            title: text, useAI: useAI,
            listId: useAI ? (targetListId ?? SmartListId.today.rawValue) : targetListId,
            priority: priority, schedule: schedule
        )

        title = ""
        priority = TaskSchedule.defaultTaskPriority
        resetSchedule()

        Task {
            defer { submitting = false }
            guard store.sessionGeneration == gen else { return }
            let res = await input.submit(to: store)
            guard store.sessionGeneration == gen else { return }
            if case .failed = res, title.isEmpty {
                title = text
                priority = input.priority
                schedule = input.schedule
            }
        }
    }
}

/// Shared context-menu reschedule submenu (今天 / 明天 / 下周一 / 清除日期) reused across `TodayView` and `TodosView`.
struct VitalTaskRescheduleMenu: View {
    let task: VitalTask
    let store: VitalStore

    var body: some View {
        if task.calendarKey == nil && task.habitId == nil {
            Menu("改期") {
                Button("今天") {
                    let tz = store.userTimeZone
                    let fields = TaskSchedule.rescheduleFields(for: task, targetDay: Date(), timeZone: tz)
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                Button("明天") {
                    let tz = store.userTimeZone
                    var cal = Calendar(identifier: .gregorian)
                    cal.timeZone = tz
                    let tmr = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                    let fields = TaskSchedule.rescheduleFields(for: task, targetDay: tmr, timeZone: tz)
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                Button("下周一") {
                    let tz = store.userTimeZone
                    let mon = VitalDate.nextMonday(from: Date(), timeZone: tz)
                    let fields = TaskSchedule.rescheduleFields(for: task, targetDay: mon, timeZone: tz)
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                if task.dueAt != nil || task.startAt != nil {
                    Divider()
                    Button("清除日期") {
                        let clearFields = TaskSchedule.clearDueFields(for: task)
                        Task { _ = await store.updateTask(task, fields: clearFields, draftMode: .mergeExternalPatch) }
                    }
                }
            }
        }
    }
}
