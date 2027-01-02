import AppKit
import SwiftUI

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

struct VitalTaskSchedulePopoverContent: View {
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
struct VitalMaxWidthContainer: Layout {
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
