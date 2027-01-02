import AppKit
import SwiftUI

/// `⌘K` Command Palette & Global Search modal with full keyboard navigation (`↑`/`↓`/`↵`)
/// and unified Meilisearch + Postgres FTS result merging.
struct CommandPaletteView: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedIndex: Int = 0
    @State private var cachedRows: [Row] = CommandPaletteView.staticCommands()
    @FocusState private var queryFocused: Bool

    private enum RowAction {
        case quickCreateTask
        case quickCreateInbox
        case syncCalendar
        case navigateSection(AppSection)
        case openRemoteTask(listId: String?, taskId: String)
        case openLocalTask(VitalTask)
        case openInbox(itemId: String)
        case openOutcome(outcomeId: String)
        case openReport(reportId: String)
    }

    private struct Row: Identifiable {
        let id: String
        let section: String
        let icon: String
        let title: String
        let hint: String
        let keywords: String
        let action: RowAction
    }

    private struct RowsCacheKey: Equatable {
        let query: String
        let online: Bool
        let quickSearchResults: SearchResults
        let fullSearchHits: [SearchHit]
        let tasksRevision: Int
        let todayTasksRevision: Int
        let inboxCount: Int
        let reportCount: Int
        let outcomeCount: Int
    }

    private static func staticCommands() -> [Row] {
        var rows: [Row] = [
            Row(id: "act:new-task", section: "快捷动作", icon: "plus.circle", title: "新建任务", hint: "⌘N", keywords: "new task xinjian renwu", action: .quickCreateTask),
            Row(id: "act:new-inbox", section: "快捷动作", icon: "tray.and.arrow.down", title: "快速收集", hint: "⌘⇧N", keywords: "inbox collect shouji", action: .quickCreateInbox),
            Row(id: "act:sync-cal", section: "快捷动作", icon: "calendar.badge.checkmark", title: "立即同步 macOS 系统日历", hint: "", keywords: "calendar sync rili tongbu", action: .syncCalendar),
        ]
        for sec in AppSection.allCases {
            rows.append(Row(
                id: "nav:\(sec.rawValue)",
                section: "跳转到栏目",
                icon: sec.systemImage,
                title: sec.title,
                hint: "⌘\(sec.shortcutDigit)",
                keywords: sec.rawValue,
                action: .navigateSection(sec)
            ))
        }
        return rows
    }

    private func buildRows() -> [Row] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Self.staticCommands()
        }

        var rows: [Row] = []

        // Matching built-in actions & sections remain searchable while typing
        for cmd in Self.staticCommands() {
            if cmd.title.localizedCaseInsensitiveContains(trimmed) || cmd.keywords.localizedCaseInsensitiveContains(trimmed) {
                rows.append(cmd)
            }
        }

        // Merge quickSearchResults (Meili) + fullSearchHits (Postgres FTS fallback) deduplicated by ID
        var seenTaskIds = Set<String>()
        for t in store.quickSearchResults.tasks {
            seenTaskIds.insert(t.id)
            rows.append(Row(
                id: "task:\(t.id)",
                section: "待办",
                icon: t.status == "done" ? "checkmark.circle.fill" : "circle",
                title: t.title,
                hint: "",
                keywords: "",
                action: .openRemoteTask(listId: t.listId, taskId: t.id)
            ))
        }
        for hit in store.fullSearchHits {
            if let t = hit.task, !seenTaskIds.contains(t.id) {
                seenTaskIds.insert(t.id)
                rows.append(Row(
                    id: "task:\(t.id)",
                    section: "待办",
                    icon: t.status == .done ? "checkmark.circle.fill" : "circle",
                    title: t.title,
                    hint: "",
                    keywords: "",
                    action: .openRemoteTask(listId: t.listId, taskId: t.id)
                ))
            }
        }

        var seenInboxIds = Set<String>()
        for item in store.quickSearchResults.inbox {
            seenInboxIds.insert(item.id)
            rows.append(Row(
                id: "inbox:\(item.id)",
                section: "收集箱",
                icon: "doc.text",
                title: item.title,
                hint: "",
                keywords: "",
                action: .openInbox(itemId: item.id)
            ))
        }
        for hit in store.fullSearchHits {
            if let item = hit.inbox, !seenInboxIds.contains(item.id) {
                seenInboxIds.insert(item.id)
                rows.append(Row(
                    id: "inbox:\(item.id)",
                    section: "收集箱",
                    icon: "doc.text",
                    title: item.title,
                    hint: "",
                    keywords: "",
                    action: .openInbox(itemId: item.id)
                ))
            }
        }

        for o in store.quickSearchResults.outcomes {
            rows.append(Row(
                id: "out:\(o.id)",
                section: "线程",
                icon: "point.3.connected.trianglepath.dotted",
                title: o.name,
                hint: "",
                keywords: "",
                action: .openOutcome(outcomeId: o.id)
            ))
        }

        for rep in store.fullSearchHits.compactMap(\.report) {
            rows.append(Row(
                id: "rep:\(rep.id)",
                section: "复盘",
                icon: "book.pages",
                title: rep.title,
                hint: VitalDate.displayReportPeriod(start: rep.periodStart, end: rep.periodEnd),
                keywords: "",
                action: .openReport(reportId: rep.id)
            ))
        }

        // Local cache fallback when offline or before remote hits arrive
        let seenOutcomeIds = Set(store.quickSearchResults.outcomes.map(\.id))
        let seenReportIds = Set(store.fullSearchHits.compactMap(\.report?.id))
        var localTasks: [VitalTask] = []
        localTasks.reserveCapacity(8)
        for t in (store.todayDashboard?.tasks ?? []) + store.tasks {
            guard !seenTaskIds.contains(t.id) else { continue }
            guard t.title.localizedCaseInsensitiveContains(trimmed) || t.notes.localizedCaseInsensitiveContains(trimmed) else { continue }
            seenTaskIds.insert(t.id)
            localTasks.append(t)
            if localTasks.count >= 8 { break }
        }
        for t in localTasks {
            rows.append(Row(
                id: "local-task:\(t.id)",
                section: store.online ? "待办" : "本地缓存待办（离线）",
                icon: t.status == .done ? "checkmark.circle.fill" : "circle",
                title: t.title,
                hint: "",
                keywords: "",
                action: .openLocalTask(t)
            ))
        }
        for item in store.inboxItems.prefix(30) where !seenInboxIds.contains(item.id)
            && (item.title.localizedCaseInsensitiveContains(trimmed) || (item.excerpt?.localizedCaseInsensitiveContains(trimmed) ?? false)) {
            seenInboxIds.insert(item.id)
            rows.append(Row(
                id: "local-inbox:\(item.id)",
                section: store.online ? "收集箱" : "本地缓存收集（离线）",
                icon: "doc.text",
                title: item.title,
                hint: "",
                keywords: "",
                action: .openInbox(itemId: item.id)
            ))
        }
        for o in store.outcomes where !seenOutcomeIds.contains(o.id) && o.name.localizedCaseInsensitiveContains(trimmed) {
            rows.append(Row(
                id: "local-out:\(o.id)",
                section: "线程",
                icon: "point.3.connected.trianglepath.dotted",
                title: o.name,
                hint: "",
                keywords: "",
                action: .openOutcome(outcomeId: o.id)
            ))
        }
        for rep in store.reportList where !seenReportIds.contains(rep.id) && rep.title.localizedCaseInsensitiveContains(trimmed) {
            rows.append(Row(
                id: "local-rep:\(rep.id)",
                section: "复盘",
                icon: "book.pages",
                title: rep.title,
                hint: VitalDate.displayReportPeriod(start: rep.periodStart, end: rep.periodEnd),
                keywords: "",
                action: .openReport(reportId: rep.id)
            ))
        }
        return rows
    }

    var body: some View {
        // Subscribe to observed task arrays so `@ObservationIgnored` revision counters always refresh `rowsCacheKey`.
        let _ = store.tasks
        let _ = store.todayDashboard
        let rowsCacheKey = RowsCacheKey(
            query: query,
            online: store.online,
            quickSearchResults: store.quickSearchResults,
            fullSearchHits: store.fullSearchHits,
            tasksRevision: store.tasksRevision,
            todayTasksRevision: store.todayTasksRevision,
            inboxCount: store.inboxItems.count,
            reportCount: store.reportList.count,
            outcomeCount: store.outcomes.count
        )
        let rows = cachedRows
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

            VitalDivider(style: .subtle)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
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
            cachedRows = buildRows()
            DispatchQueue.main.async { queryFocused = true }
        }
        .onChange(of: rowsCacheKey) { _, _ in
            cachedRows = buildRows()
        }
        .onDisappear {
            searchTask?.cancel()
            clearRemoteSearchResultsIfNeeded()
        }
    }

    private func executeRow(_ row: Row) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        switch row.action {
        case .quickCreateTask:
            store.presentRootSheet(.quickCreateTask)
        case .quickCreateInbox:
            store.presentRootSheet(.quickCreateInbox)
        case .syncCalendar:
            dismiss()
            triggerCalendarSyncWithFeedback()
        case .navigateSection(let sec):
            dismiss()
            store.activeSection = sec
            Task { await store.refreshActiveSection() }
        case .openRemoteTask(let listId, let taskId):
            dismiss()
            store.activeSection = .todos
            Task { await store.openTaskDeepLink(listId: listId, taskId: taskId) }
        case .openLocalTask(let task):
            dismiss()
            if !store.online {
                if store.tasks.contains(where: { $0.id == task.id }) {
                    store.activeSection = .todos
                    store.selectedTaskId = task.id
                } else {
                    store.activeSection = .today
                    store.openTaskInspector(task: task, in: .today)
                }
            } else {
                store.activeSection = .todos
                Task { await store.openTaskDeepLink(listId: task.listId, taskId: task.id) }
            }
        case .openInbox(let itemId):
            dismiss()
            Task { await store.openInboxItemDeepLink(itemId: itemId) }
        case .openOutcome(let outcomeId):
            dismiss()
            store.activeSection = .today
            Task { await store.openOutcomeDetail(outcomeId) }
        case .openReport(let reportId):
            dismiss()
            store.activeSection = .reports
            Task { await store.openReport(id: reportId) }
        }
    }

    private func triggerCalendarSyncWithFeedback() {
        guard store.isAuthenticated else {
            store.showToast("请先登录后再同步系统日历", isError: true)
            return
        }
        if store.calendarSelectionUnavailable {
            store.showToast("日历源配置不可用，请先在设置中重新选择日历源", isError: true)
            return
        }
        store.showToast("正在同步 macOS 系统日历…")
        let gen = store.sessionGeneration
        Task { @MainActor in
            await store.syncMacCalendarNow(requestPermissionIfNeeded: true, forceUpload: true)
            guard store.sessionGeneration == gen else { return }
            if store.calendarSelectionUnavailable {
                store.showToast("未能恢复日历源，请在设置中重新选择", isError: true)
            } else {
                let status = store.calendarSyncStatus
                let isError = status.hasPrefix("同步失败") || store.calendarAuthState != .authorized
                store.showToast("系统日历：\(status)", isError: isError)
            }
        }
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
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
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
            .vitalHover(cornerRadius: 8, active: selected)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.32) : .clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

/// `⌘N` Quick Create Task modal aligned with Vital Web's lightweight floating card (`QuickCreateOverlay` + `QuickAdd`).
struct QuickCreateTaskSheet: View {
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var showNotes: Bool = false
    @State private var useAI: Bool = false
    @State private var priority: Int = TaskSchedule.defaultTaskPriority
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
                    .vitalSubtleSurface(cornerRadius: 10)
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
                        .background(hasNotes ? Theme.selected : Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(hasNotes ? Theme.accent.opacity(0.35) : .clear, lineWidth: 1)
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

            VitalDivider(style: .subtle)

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
            .background(Theme.surface)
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
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
    }

    private func submit() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !saving else { return }
        saving = true
        let gen = store.sessionGeneration
        let input = QuickTaskInput(
            title: text, useAI: useAI,
            listId: targetListId.isEmpty ? nil : targetListId,
            priority: priority, schedule: schedule, notes: notes
        )
        Task {
            defer { saving = false }
            guard store.sessionGeneration == gen else { return }
            let res = await input.submit(to: store)
            guard store.sessionGeneration == gen else { return }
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
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var url: String = ""
    @State private var bodyText: String = ""
    @State private var pendingAttachments: [InboxMedia] = []
    @State private var saving: Bool = false
    @State private var submitTask: Task<Void, Never>?
    @FocusState private var urlFocused: Bool

    private func hydrateFromStore() {
        if !store.quickCreatePendingMedia.isEmpty {
            let incoming = store.quickCreatePendingMedia
            store.quickCreatePendingMedia = []
            var rejected = 0
            for media in incoming {
                if InboxMedia.canAppend(media, to: pendingAttachments) {
                    pendingAttachments.append(media)
                } else {
                    rejected += 1
                }
            }
            if rejected > 0 { store.showToast("已跳过 \(rejected) 个超限附件", isError: true) }
            if title.isEmpty, let first = pendingAttachments.first {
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
                .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(urlFocused ? Theme.accent.opacity(0.55) : .clear, lineWidth: 1.25)
                )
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
                            Text("\(att.filename)（\(ByteCountFormatter.string(fromByteCount: Int64(att.byteCount), countStyle: .file))）")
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
            .vitalSubtleSurface(cornerRadius: 10)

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
        let gen = store.sessionGeneration
        submitTask?.cancel()
        submitTask = Task {
            defer { saving = false }
            guard store.sessionGeneration == gen else { return }
            let ok = await store.captureInbox(title: title, url: url, markdown: bodyText, attachments: pendingAttachments)
            if ok && !Task.isCancelled && store.sessionGeneration == gen {
                dismiss()
            }
        }
    }
}
