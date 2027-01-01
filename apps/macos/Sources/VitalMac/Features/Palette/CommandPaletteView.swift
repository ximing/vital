import AppKit
import SwiftUI

/// `⌘K` Command Palette & Global Search modal with full keyboard navigation (`↑`/`↓`/`↵`)
/// and unified Meilisearch + Postgres FTS result merging.
struct CommandPaletteView: View {
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedIndex: Int = 0
    @FocusState private var queryFocused: Bool

    private struct PaletteRow: Identifiable {
        let id: String
        let section: String
        let icon: String
        let title: String
        let hint: String
        let keywords: String
        let action: () -> Void
    }

    private func staticCommands() -> [PaletteRow] {
        var rows: [PaletteRow] = [
            PaletteRow(id: "act:new-task", section: "快捷动作", icon: "plus.circle", title: "新建任务", hint: "⌘N", keywords: "new task xinjian renwu") {
                dismiss()
                store.showQuickCreateTask = true
            },
            PaletteRow(id: "act:new-inbox", section: "快捷动作", icon: "tray.and.arrow.down", title: "快速收集", hint: "⌘⇧N", keywords: "inbox collect shouji") {
                dismiss()
                store.showQuickCreateInbox = true
            },
            PaletteRow(id: "act:sync-cal", section: "快捷动作", icon: "calendar.badge.checkmark", title: "立即同步 macOS 系统日历", hint: "", keywords: "calendar sync rili tongbu") {
                dismiss()
                Task { await store.syncMacCalendarNow(requestPermissionIfNeeded: true, forceUpload: true) }
            },
        ]
        for sec in AppSection.allCases {
            rows.append(PaletteRow(
                id: "nav:\(sec.rawValue)",
                section: "跳转到栏目",
                icon: sec.systemImage,
                title: sec.title,
                hint: "⌘\(sec.shortcutDigit)",
                keywords: sec.rawValue
            ) {
                dismiss()
                store.activeSection = sec
                Task { await store.refreshActiveSection() }
            })
        }
        return rows
    }

    private func buildRows() -> [PaletteRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return staticCommands()
        }

        let needle = trimmed.lowercased()
        var rows: [PaletteRow] = []

        // Matching built-in actions & sections remain searchable while typing
        for cmd in staticCommands() {
            if cmd.title.lowercased().contains(needle) || cmd.keywords.lowercased().contains(needle) {
                rows.append(cmd)
            }
        }

        // Merge quickSearchResults (Meili) + fullSearchHits (Postgres FTS fallback) deduplicated by ID
        var seenTaskIds = Set<String>()
        for t in store.quickSearchResults.tasks {
            seenTaskIds.insert(t.id)
            rows.append(PaletteRow(
                id: "task:\(t.id)",
                section: "待办",
                icon: t.status == "done" ? "checkmark.circle.fill" : "circle",
                title: t.title,
                hint: "",
                keywords: ""
            ) {
                dismiss()
                store.activeSection = .todos
                Task { await store.openTaskDeepLink(listId: t.listId, taskId: t.id) }
            })
        }
        for hit in store.fullSearchHits {
            if let t = hit.task, !seenTaskIds.contains(t.id) {
                seenTaskIds.insert(t.id)
                rows.append(PaletteRow(
                    id: "task:\(t.id)",
                    section: "待办",
                    icon: t.status == .done ? "checkmark.circle.fill" : "circle",
                    title: t.title,
                    hint: "",
                    keywords: ""
                ) {
                    dismiss()
                    store.activeSection = .todos
                    Task { await store.openTaskDeepLink(listId: t.listId, taskId: t.id) }
                })
            }
        }

        var seenInboxIds = Set<String>()
        for item in store.quickSearchResults.inbox {
            seenInboxIds.insert(item.id)
            rows.append(PaletteRow(id: "inbox:\(item.id)", section: "收集箱", icon: "doc.text", title: item.title, hint: "", keywords: "") {
                dismiss()
                Task { await store.openInboxItemDeepLink(itemId: item.id) }
            })
        }
        for hit in store.fullSearchHits {
            if let item = hit.inbox, !seenInboxIds.contains(item.id) {
                seenInboxIds.insert(item.id)
                rows.append(PaletteRow(id: "inbox:\(item.id)", section: "收集箱", icon: "doc.text", title: item.title, hint: "", keywords: "") {
                    dismiss()
                    Task { await store.openInboxItemDeepLink(itemId: item.id) }
                })
            }
        }

        for o in store.quickSearchResults.outcomes {
            rows.append(PaletteRow(id: "out:\(o.id)", section: "线程", icon: "point.3.connected.trianglepath.dotted", title: o.name, hint: "", keywords: "") {
                dismiss()
                store.activeSection = .today
                Task { await store.openOutcomeDetail(o.id) }
            })
        }

        for rep in store.fullSearchHits.compactMap(\.report) {
            rows.append(PaletteRow(
                id: "rep:\(rep.id)",
                section: "复盘",
                icon: "book.pages",
                title: rep.title,
                hint: VitalDate.displayReportPeriod(start: rep.periodStart, end: rep.periodEnd),
                keywords: ""
            ) {
                dismiss()
                store.activeSection = .reports
                Task { await store.openReport(id: rep.id) }
            })
        }

        // Local cache fallback when offline or before remote hits arrive
        let seenOutcomeIds = Set(store.quickSearchResults.outcomes.map(\.id))
        let seenReportIds = Set(store.fullSearchHits.compactMap(\.report?.id))
        var localTasks: [VitalTask] = []
        localTasks.reserveCapacity(8)
        for t in (store.todayDashboard?.tasks ?? []) + store.tasks {
            guard !seenTaskIds.contains(t.id) else { continue }
            guard t.title.lowercased().contains(needle) || t.notes.lowercased().contains(needle) else { continue }
            seenTaskIds.insert(t.id)
            localTasks.append(t)
            if localTasks.count >= 8 { break }
        }
        for t in localTasks {
            rows.append(PaletteRow(
                id: "local-task:\(t.id)",
                section: store.online ? "待办" : "本地缓存待办（离线）",
                icon: t.status == .done ? "checkmark.circle.fill" : "circle",
                title: t.title,
                hint: "",
                keywords: ""
            ) {
                dismiss()
                store.activeSection = .todos
                Task { await store.openTaskDeepLink(listId: t.listId, taskId: t.id) }
            })
        }
        for item in store.inboxItems.prefix(30) where !seenInboxIds.contains(item.id)
            && (item.title.lowercased().contains(needle) || (item.excerpt?.lowercased().contains(needle) ?? false)) {
            seenInboxIds.insert(item.id)
            rows.append(PaletteRow(
                id: "local-inbox:\(item.id)",
                section: store.online ? "收集箱" : "本地缓存收集（离线）",
                icon: "doc.text",
                title: item.title,
                hint: "",
                keywords: ""
            ) {
                dismiss()
                Task { await store.openInboxItemDeepLink(itemId: item.id) }
            })
        }
        for o in store.outcomes where !seenOutcomeIds.contains(o.id) && o.name.lowercased().contains(needle) {
            rows.append(PaletteRow(
                id: "local-out:\(o.id)",
                section: "线程",
                icon: "point.3.connected.trianglepath.dotted",
                title: o.name,
                hint: "",
                keywords: ""
            ) {
                dismiss()
                store.activeSection = .today
                Task { await store.openOutcomeDetail(o.id) }
            })
        }
        for rep in store.reportList where !seenReportIds.contains(rep.id) && rep.title.lowercased().contains(needle) {
            rows.append(PaletteRow(
                id: "local-rep:\(rep.id)",
                section: "复盘",
                icon: "book.pages",
                title: rep.title,
                hint: VitalDate.displayReportPeriod(start: rep.periodStart, end: rep.periodEnd),
                keywords: ""
            ) {
                dismiss()
                store.activeSection = .reports
                Task { await store.openReport(id: rep.id) }
            })
        }
        return rows
    }

    var body: some View {
        let rows = buildRows()
        let clampedIndex = rows.isEmpty ? 0 : max(0, min(selectedIndex, rows.count - 1))

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                TextField("搜索待办、收集、复盘、线程，或输入跳转命令…（↑↓ 选择，↵ 打开）", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5))
                    .focused($queryFocused)
                    .onSubmit {
                        if !rows.isEmpty {
                            executeRow(rows[clampedIndex])
                        }
                    }
                    .onMoveCommand { dir in
                        guard !rows.isEmpty else { return }
                        switch dir {
                        case .down: selectedIndex = min(rows.count - 1, clampedIndex + 1)
                        case .up: selectedIndex = max(0, clampedIndex - 1)
                        default: break
                        }
                    }
                    .onChange(of: query) { _, next in
                        selectedIndex = 0
                        searchTask?.cancel()
                        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, store.online else {
                            clearRemoteSearchResultsIfNeeded()
                            return
                        }
                        searchTask = Task {
                            try? await Task.sleep(nanoseconds: 220_000_000)
                            guard !Task.isCancelled else { return }
                            await store.performSearch(query: trimmed)
                        }
                    }
                if store.searching {
                    ProgressView().controlSize(.small)
                }
                Button("Esc") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(14)

            Divider().overlay(Theme.hairline)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if rows.isEmpty && !store.searching {
                            Text("没有找到匹配「\(query)」的结果")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.muted)
                                .padding(.vertical, 24)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                                if idx == 0 || rows[idx - 1].section != row.section {
                                    sectionHeader(row.section)
                                }
                                paletteAction(
                                    icon: row.icon,
                                    title: row.title,
                                    hint: row.hint,
                                    selected: idx == clampedIndex,
                                    action: { executeRow(row) }
                                )
                                .id(row.id)
                            }
                        }
                    }
                    .padding(14)
                }
                .onChange(of: clampedIndex) { _, next in
                    if next < rows.count {
                        proxy.scrollTo(rows[next].id, anchor: .center)
                    }
                }
            }
        }
        .frame(width: 560, height: 440)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            clearRemoteSearchResultsIfNeeded()
            selectedIndex = 0
            DispatchQueue.main.async { queryFocused = true }
        }
        .onDisappear {
            searchTask?.cancel()
            clearRemoteSearchResultsIfNeeded()
        }
    }

    private func executeRow(_ row: PaletteRow) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        row.action()
    }

    private func clearRemoteSearchResultsIfNeeded() {
        if !store.quickSearchResults.tasks.isEmpty
            || !store.quickSearchResults.outcomes.isEmpty
            || !store.quickSearchResults.inbox.isEmpty {
            store.quickSearchResults = SearchResults(tasks: [], outcomes: [], inbox: [])
        }
        if !store.fullSearchHits.isEmpty {
            store.fullSearchHits = []
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.tertiary)
            .padding(.top, 6)
    }

    private func paletteAction(icon: String, title: String, hint: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accent : Theme.ink)
                    .lineLimit(1)
                Spacer()
                if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(selected ? Theme.selected : Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.35) : .clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// `⌘N` Quick Create Task modal aligned with Vital Web's lightweight floating card (`QuickCreateOverlay` + `QuickAdd`).
struct QuickCreateTaskSheet: View {
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var showNotes: Bool = false
    @State private var useAI: Bool = false
    @State private var priority: Int = Theme.defaultTaskPriority
    @State private var schedule: TaskScheduleState = TaskScheduleState.todayDefault()
    @State private var targetListId: String = ""
    @State private var saving: Bool = false
    @FocusState private var titleFocused: Bool

    private var listOptions: [VitalMenuOption<String>] {
        let base = store.lists.map {
            VitalMenuOption(value: $0.id, label: $0.name, icon: $0.kind == "inbox" ? "tray" : "list.bullet")
        }
        return base.isEmpty ? [VitalMenuOption(value: "", label: "默认清单", icon: "tray")] : base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 1. Clean borderless primary input + optional collapsible notes
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: useAI ? "sparkles" : "plus.circle.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.top, 2)

                    TextField(
                        useAI ? "输入自然语言，例如「周五下午 3 点提交季度汇报 紧急」…" : "准备做什么？",
                        text: $title
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .focused($titleFocused)
                    .onSubmit { submit() }
                }

                if !useAI && showNotes {
                    NativeTextEditor(
                        text: $notes,
                        fontSize: 13,
                        placeholder: "补充备注或参考链接（可选，⌘↵ 创建）…",
                        onCommit: { submit() }
                    )
                    .frame(height: 88)
                    .padding(6)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            // 2. Single compact icon tool strip (Schedule Popover + Priority + List + Notes toggle | AI toggle)
            HStack(spacing: 6) {
                if !useAI {
                    VitalTaskScheduleButton(
                        schedule: $schedule,
                        timeZone: store.userTimeZone,
                        compact: true
                    )

                    VitalPriorityMenuButton(priority: $priority, compact: true)
                }

                VitalCompactListMenu(
                    options: listOptions,
                    selection: $targetListId,
                    placeholder: "默认清单",
                    maxWidth: 136
                )

                if !useAI {
                    let hasNotes = showNotes || !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            showNotes.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: hasNotes ? "doc.text.fill" : "doc.text")
                                .font(.system(size: 11.5))
                            Text("备注")
                                .font(.system(size: 11.5, weight: hasNotes ? .semibold : .medium))
                        }
                        .foregroundStyle(hasNotes ? Theme.accent : Theme.muted)
                        .padding(.horizontal, 8)
                        .frame(height: 27)
                        .background(hasNotes ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(hasNotes ? Theme.accent.opacity(0.35) : Theme.hairline, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showNotes ? "收起备注" : "添加备注")
                }

                Spacer(minLength: 4)

                VitalToggleChip(label: "AI 解析", icon: "sparkles", isOn: $useAI)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            Divider().overlay(Theme.hairline)

            // 3. Minimal keyboard-hint footer bar
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    keyCap(showNotes && !useAI ? "⌘↵" : "↵")
                    Text("创建")
                }
                HStack(spacing: 4) {
                    keyCap("Esc")
                    Text("关闭")
                }
                if useAI {
                    Text("✦ 自然语言自动识别时间与优先级")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button {
                    submit()
                } label: {
                    if saving {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Text("创建")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.canvas.opacity(0.55))
        }
        .frame(width: 510)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            schedule = TaskScheduleState.todayDefault(timeZone: store.userTimeZone)
            if store.activeSection == .todos && !store.selectedListId.hasPrefix("smart:") {
                targetListId = store.selectedListId
            } else {
                targetListId = store.defaultInboxListUUID() ?? ""
            }
            DispatchQueue.main.async { titleFocused = true }
        }
    }

    private func keyCap(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.75))
    }

    private func submit() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !saving else { return }
        saving = true
        let chosenList = targetListId.isEmpty ? nil : targetListId
        let dueYmd: String? = (!useAI && schedule.hasDueDate && schedule.isAllDay)
            ? VitalDate.ymd(schedule.dueDate, timeZone: store.userTimeZone)
            : nil
        let dueAt: Date? = (!useAI && schedule.hasDueDate && !schedule.isAllDay) ? schedule.dueDate : nil
        let startAt: Date? = (!useAI && schedule.hasStartDate) ? schedule.startDate : nil
        let remMode: String? = (!useAI && schedule.hasDueDate && schedule.reminderMode != "none") ? schedule.reminderMode : nil
        let remOffset: Int? = (remMode == "offset") ? schedule.reminderOffsetMinutes : nil
        let remAt: Date? = (remMode == "custom") ? schedule.customReminderDate : nil
        let recKind: String? = (!useAI && schedule.hasDueDate && !schedule.recurrenceKind.isEmpty) ? schedule.recurrenceKind : nil

        Task {
            defer { saving = false }
            let res = await store.createTaskQuickWithResult(
                title: text,
                useAI: useAI,
                listId: chosenList,
                dueYmd: dueYmd,
                dueAt: dueAt,
                startAt: startAt,
                isAllDay: schedule.isAllDay,
                priority: priority,
                notes: useAI ? "" : notes,
                reminderMode: remMode,
                reminderOffsetMinutes: remOffset,
                reminderAt: remAt,
                recurrenceKind: recKind
            )
            switch res {
            case .created, .queuedOffline:
                dismiss()
            case .failed:
                break
            }
        }
    }
}

/// `⌘⇧N` Quick Create Inbox modal (also invoked by macOS System Right-Click Service "发送到 Vital").
struct QuickCreateInboxSheet: View {
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var url: String = ""
    @State private var bodyText: String = ""
    @State private var pendingAttachments: [(data: Data, mime: String, filename: String)] = []
    @State private var saving: Bool = false
    @State private var submitTask: Task<Void, Never>?
    @FocusState private var urlFocused: Bool

    private func hydrateFromStore() {
        if !store.quickCreatePendingMedia.isEmpty {
            let incoming = store.quickCreatePendingMedia
            store.quickCreatePendingMedia = []
            pendingAttachments.append(contentsOf: incoming)
            if title.isEmpty, let first = incoming.first {
                title = first.filename
            }
        }
        let initial = store.quickCreateInitialText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !initial.isEmpty {
            if VitalStore.normalizedWebURL(initial) != nil, !initial.contains("\n"), !initial.contains(" ") {
                url = initial
            } else {
                bodyText = initial
                if title.isEmpty {
                    title = String(initial.split(separator: "\n").first?.prefix(60) ?? "剪贴收集")
                }
            }
            store.quickCreateInitialText = ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("快速收集")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)

            TextField("链接 URL（可选，填链接可自动抓取网页正文）", text: $url)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink)
                .focused($urlFocused)
                .padding(.horizontal, 10)
                .frame(height: 31)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                .onSubmit { submit() }

            VitalTextField(placeholder: "标题（若已填链接可留空自动提取）", text: $title) {
                submit()
            }

            if !pendingAttachments.isEmpty {
                VStack(spacing: 6) {
                    ForEach(Array(pendingAttachments.enumerated()), id: \.offset) { idx, att in
                        HStack(spacing: 8) {
                            Image(systemName: att.mime.hasPrefix("image/") ? "photo" : "paperclip")
                                .foregroundStyle(Theme.accent)
                            Text("\(att.filename)（\(ByteCountFormatter.string(fromByteCount: Int64(att.data.count), countStyle: .file))）")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            Button("移除") {
                                if idx < pendingAttachments.count {
                                    pendingAttachments.remove(at: idx)
                                }
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        }
                        .padding(8)
                        .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            NativeTextEditor(
                text: $bodyText,
                fontSize: 13.5,
                placeholder: "随手粘贴摘录、灵感或 Markdown 正文…（⌘↵ 保存）",
                onCommit: { submit() }
            )
            .frame(height: 140)
            .padding(6)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button {
                    submit()
                } label: {
                    if saving { ProgressView().controlSize(.small).tint(Theme.onAccent) }
                    else { Text("存入收集箱 (⌘↵)") }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || (title.trimmingCharacters(in: .whitespaces).isEmpty && url.trimmingCharacters(in: .whitespaces).isEmpty && bodyText.trimmingCharacters(in: .whitespaces).isEmpty && pendingAttachments.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            hydrateFromStore()
            DispatchQueue.main.async { urlFocused = true }
        }
        .onChange(of: store.quickCreateInitialText) { _, next in
            if !next.isEmpty { hydrateFromStore() }
        }
        .onChange(of: store.quickCreatePendingMedia.count) { _, count in
            if count > 0 { hydrateFromStore() }
        }
        .onDisappear {
            submitTask?.cancel()
            submitTask = nil
        }
    }

    private func submit() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard !saving else { return }
        let hasContent = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingAttachments.isEmpty
        guard hasContent else { return }
        saving = true
        submitTask?.cancel()
        submitTask = Task {
            defer { saving = false }
            let ok = await store.captureInbox(title: title, url: url, markdown: bodyText, attachments: pendingAttachments)
            if ok && !Task.isCancelled {
                dismiss()
            }
        }
    }
}
