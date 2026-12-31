import SwiftUI

/// `⌘K` Command Palette & Global Search modal with full keyboard navigation (`↑`/`↓`/`↵`)
/// and unified Meilisearch + Postgres FTS result merging.
struct CommandPaletteView: View {
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?
    @State private var selectedIndex: Int = 0

    private struct PaletteRow: Identifiable {
        let id: String
        let section: String
        let icon: String
        let title: String
        let hint: String
        let action: () -> Void
    }

    private func buildRows() -> [PaletteRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [PaletteRow] = []

        if trimmed.isEmpty {
            rows.append(PaletteRow(id: "act:new-task", section: "快捷动作", icon: "plus.circle", title: "新建任务", hint: "⌘N") {
                dismiss()
                store.showQuickCreateTask = true
            })
            rows.append(PaletteRow(id: "act:new-inbox", section: "快捷动作", icon: "tray.and.arrow.down", title: "快速收集", hint: "⌘⇧N") {
                dismiss()
                store.showQuickCreateInbox = true
            })
            rows.append(PaletteRow(id: "act:sync-cal", section: "快捷动作", icon: "calendar.badge.checkmark", title: "立即同步 macOS 系统日历", hint: "") {
                dismiss()
                Task { await store.syncMacCalendarNow(requestPermissionIfNeeded: true, forceUpload: true) }
            })
            for sec in AppSection.allCases {
                rows.append(PaletteRow(id: "nav:\(sec.rawValue)", section: "跳转到栏目", icon: sec.systemImage, title: sec.title, hint: "⌘\(sec.shortcutDigit)") {
                    dismiss()
                    store.activeSection = sec
                    Task { await store.refreshActiveSection() }
                })
            }
            return rows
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
                hint: ""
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
                    hint: ""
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
            rows.append(PaletteRow(id: "inbox:\(item.id)", section: "收集箱", icon: "doc.text", title: item.title, hint: "") {
                dismiss()
                store.activeSection = .inbox
                Task {
                    await store.loadInbox(reset: true)
                    await store.selectInboxItem(item.id)
                }
            })
        }
        for hit in store.fullSearchHits {
            if let item = hit.inbox, !seenInboxIds.contains(item.id) {
                seenInboxIds.insert(item.id)
                rows.append(PaletteRow(id: "inbox:\(item.id)", section: "收集箱", icon: "doc.text", title: item.title, hint: "") {
                    dismiss()
                    store.activeSection = .inbox
                    Task {
                        await store.loadInbox(reset: true)
                        await store.selectInboxItem(item.id)
                    }
                })
            }
        }

        for o in store.quickSearchResults.outcomes {
            rows.append(PaletteRow(id: "out:\(o.id)", section: "线程", icon: "point.3.connected.trianglepath.dotted", title: o.name, hint: "") {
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
                hint: VitalDate.displayReportPeriod(start: rep.periodStart, end: rep.periodEnd)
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
                    .onSubmit {
                        if !rows.isEmpty {
                            rows[clampedIndex].action()
                        }
                    }
                    .onKeyPress(.downArrow) {
                        if !rows.isEmpty { selectedIndex = min(rows.count - 1, clampedIndex + 1) }
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        if !rows.isEmpty { selectedIndex = max(0, clampedIndex - 1) }
                        return .handled
                    }
                    .onChange(of: query) { _, next in
                        selectedIndex = 0
                        searchTask?.cancel()
                        let trimmed = next.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            store.quickSearchResults = SearchResults(tasks: [], outcomes: [], inbox: [])
                            store.fullSearchHits = []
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
                                    action: row.action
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

/// `⌘N` Quick Create Task modal with optional AI natural language parsing.
struct QuickCreateTaskSheet: View {
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var useAI: Bool = false
    @State private var priority: Int = 0
    @State private var dueToday: Bool = true
    @State private var saving: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("新建任务")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Toggle("AI 智能解析", isOn: $useAI)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12.5))
            }

            TextField(useAI ? "输入自然语言，例如「周五下午 3 点提交季度汇报 紧急」…" : "任务标题", text: $title)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 14))
                .onSubmit { submit() }

            if !useAI {
                HStack(spacing: 14) {
                    Toggle("安排在今天", isOn: $dueToday)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12.5))
                    Picker("优先级", selection: $priority) {
                        Text("普通").tag(0)
                        Text("中").tag(1)
                        Text("高").tag(2)
                        Text("紧急").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }

                NativeTextEditor(
                    text: $notes,
                    fontSize: 13.5,
                    placeholder: "备注（可选，⌘↵ 提交）",
                    onCommit: { submit() }
                )
                .frame(height: 110)
                .padding(6)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .keyboardShortcut(.escape, modifiers: [])
                Button {
                    submit()
                } label: {
                    if saving { ProgressView().controlSize(.small).tint(Theme.onAccent) }
                    else { Text("创建 (⌘↵)") }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.surface)
    }

    private func submit() {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            let beforeQueue = store.offlineQueue.count
            let created = await store.createTaskQuick(
                title: text,
                useAI: useAI,
                listId: useAI ? SmartListId.today.rawValue : store.selectedListId,
                dueYmd: (!useAI && dueToday) ? VitalDate.ymd() : nil,
                priority: priority,
                notes: notes
            )
            if created != nil || store.offlineQueue.count > beforeQueue {
                dismiss()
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
    @State private var pendingAttachment: (data: Data, mime: String, filename: String)?
    @State private var saving: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("快速收集")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)

            TextField("链接 URL（可选，填链接可自动抓取网页正文）", text: $url)
                .textFieldStyle(.roundedBorder)

            TextField("标题（若已填链接可留空自动提取）", text: $title)
                .textFieldStyle(.roundedBorder)

            if let att = pendingAttachment {
                HStack(spacing: 8) {
                    Image(systemName: att.mime.hasPrefix("image/") ? "photo" : "paperclip")
                        .foregroundStyle(Theme.accent)
                    Text("\(att.filename)（\(ByteCountFormatter.string(fromByteCount: Int64(att.data.count), countStyle: .file))）")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer()
                    Button("移除") { pendingAttachment = nil }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                }
                .padding(8)
                .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
            }

            NativeTextEditor(
                text: $bodyText,
                fontSize: 13.5,
                placeholder: "随手粘贴摘录、灵感或 Markdown 正文…（⌘↵ 保存）",
                onCommit: { submit() }
            )
            .frame(height: 140)
            .padding(6)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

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
                .disabled(saving || (title.trimmingCharacters(in: .whitespaces).isEmpty && url.trimmingCharacters(in: .whitespaces).isEmpty && bodyText.trimmingCharacters(in: .whitespaces).isEmpty && pendingAttachment == nil))
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Theme.surface)
        .onAppear {
            if let media = store.quickCreatePendingMedia {
                pendingAttachment = media
                store.quickCreatePendingMedia = nil
                if title.isEmpty { title = media.filename }
            }
            let initial = store.quickCreateInitialText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !initial.isEmpty {
                if initial.hasPrefix("http://") || initial.hasPrefix("https://"), !initial.contains("\n"), !initial.contains(" ") {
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
    }

    private func submit() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            let ok = await store.captureInbox(title: title, url: url, markdown: bodyText, attachment: pendingAttachment)
            if ok {
                dismiss()
            }
        }
    }
}
