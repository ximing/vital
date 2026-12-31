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
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(opt.tint != nil ? activeColor.opacity(0.14) : Theme.surface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(opt.tint != nil ? activeColor.opacity(0.45) : Theme.hairline, lineWidth: 1)
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .animation(.easeInOut(duration: 0.14), value: userTapCount)
        .padding(2.5)
        .background(Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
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
                disabled ? Theme.surfaceMuted.opacity(0.55) : Theme.surface,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(hovering && !disabled ? Theme.accent.opacity(0.45) : Theme.hairline, lineWidth: 1)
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
                        .background(isOn ? Theme.selected : Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 6))
                }
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? Theme.accent : Theme.surfaceMuted)
                        .frame(width: 34, height: 19)
                        .overlay(Capsule().strokeBorder(isOn ? Theme.accent : Theme.hairline, lineWidth: 1))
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
                isOn ? Theme.selected : Theme.surface,
                in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(isOn ? Theme.accent.opacity(0.45) : Theme.hairline, lineWidth: 1)
            )
            .animation(.easeInOut(duration: 0.12), value: userTapCount)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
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
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isFocused ? Theme.accent.opacity(0.7) : Theme.hairline, lineWidth: isFocused ? 1.25 : 1)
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
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isFocused ? Theme.accent.opacity(0.7) : Theme.hairline, lineWidth: isFocused ? 1.25 : 1)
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

                Divider().frame(height: 14).overlay(Theme.hairline)

                Text("\(value)\(unit)")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.ink)
                    .frame(minWidth: 44)

                Divider().frame(height: 14).overlay(Theme.hairline)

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
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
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
    var onEnable: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil

    @State private var showPopover: Bool = false
    @State private var hovering: Bool = false
    @State private var draftDate: Date = Date()
    @State private var userModified: Bool = false
    @State private var committedExplicitly: Bool = false

    private var formattedValue: String {
        if !isSet { return placeholder }
        let ymd = VitalDate.ymd(date).replacingOccurrences(of: "-", with: "/")
        return isAllDay ? ymd : "\(ymd) \(VitalDate.shortTime(date))"
    }

    private func commitDraft() {
        date = draftDate
        if !isSet { onEnable?() }
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                draftDate = isSet ? date : Date()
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
            isSet ? Theme.surface : Theme.surfaceMuted.opacity(0.55),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(hovering || showPopover ? Theme.accent.opacity(0.45) : Theme.hairline, lineWidth: 1)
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
                onMutated: { userModified = true },
                onCancel: {
                    committedExplicitly = true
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

private struct VitalDatePopoverContent: View {
    @Binding var date: Date
    let isAllDay: Bool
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
        Binding(
            get: { Calendar.current.component(.hour, from: date) },
            set: { newHour in
                var comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                comps.hour = newHour
                if let d = Calendar.current.date(from: comps), d != date {
                    date = d
                    onMutated()
                }
            }
        )
    }

    private var minuteBinding: Binding<Int> {
        Binding(
            get: { Calendar.current.component(.minute, from: date) },
            set: { newMin in
                var comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                comps.minute = newMin
                if let d = Calendar.current.date(from: comps), d != date {
                    date = d
                    onMutated()
                }
            }
        )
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
                .tint(Theme.accent)

            if !isAllDay {
                Divider().overlay(Theme.hairline)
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

            Divider().overlay(Theme.hairline)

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
        let cal = Calendar.current
        let targetDay = cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: Date())) ?? Date()
        var comps = cal.dateComponents([.year, .month, .day], from: targetDay)
        let timeComps = cal.dateComponents([.hour, .minute], from: date)
        comps.hour = isAllDay ? 9 : (timeComps.hour ?? 9)
        comps.minute = isAllDay ? 0 : (timeComps.minute ?? 0)
        if let updated = cal.date(from: comps) {
            date = updated
            onMutated()
        }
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
