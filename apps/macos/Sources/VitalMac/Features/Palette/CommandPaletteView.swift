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
        let inboxItemsRevision: Int
        let reportListRevision: Int
        let outcomesRevision: Int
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
        for t in store.todayStore.todayTasks + store.tasks {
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
        // Subscribe to observed arrays so `@ObservationIgnored` revision counters always refresh `rowsCacheKey`.
        let _ = store.tasks
        let _ = store.todayStore.todayTasks
        let _ = store.inboxItems
        let _ = store.reportList
        let _ = store.outcomes
        let rowsCacheKey = RowsCacheKey(
            query: query,
            online: store.online,
            quickSearchResults: store.quickSearchResults,
            fullSearchHits: store.fullSearchHits,
            tasksRevision: store.tasksRevision,
            todayTasksRevision: store.todayTasksRevision,
            inboxItemsRevision: store.inboxStore.inboxItemsRevision,
            reportListRevision: store.reportsStore.reportListRevision,
            outcomesRevision: store.taskStore.outcomesRevision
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
