import SwiftUI

/// `⌘K` Command Palette & Global Search modal.
struct CommandPaletteView: View {
    @ObservedObject var store: VitalStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                TextField("搜索待办、收集、复盘、线程，或输入跳转命令…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .onChange(of: query) { _, next in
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

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sectionHeader("快捷动作")
                        paletteAction(icon: "plus.circle", title: "新建任务", hint: "⌘N") {
                            dismiss()
                            store.showQuickCreateTask = true
                        }
                        paletteAction(icon: "tray.and.arrow.down", title: "快速收集", hint: "⌘⇧N") {
                            dismiss()
                            store.showQuickCreateInbox = true
                        }
                        paletteAction(icon: "calendar.badge.checkmark", title: "立即同步 macOS 系统日历", hint: "") {
                            dismiss()
                            Task { await store.syncMacCalendarNow(requestPermissionIfNeeded: true) }
                        }

                        sectionHeader("跳转到栏目")
                        ForEach(AppSection.allCases) { sec in
                            paletteAction(icon: sec.systemImage, title: sec.title, hint: "⌘\(sec.shortcutDigit)") {
                                dismiss()
                                store.activeSection = sec
                                Task { await store.refreshActiveSection() }
                            }
                        }
                    } else {
                        if !store.quickSearchResults.tasks.isEmpty {
                            sectionHeader("待办")
                            ForEach(store.quickSearchResults.tasks) { t in
                                paletteAction(icon: t.status == "done" ? "checkmark.circle.fill" : "circle", title: t.title, hint: "") {
                                    dismiss()
                                    store.activeSection = .todos
                                    store.selectedTaskId = t.id
                                    Task { await store.loadTasks(listId: t.listId, reset: true) }
                                }
                            }
                        }

                        if !store.quickSearchResults.inbox.isEmpty {
                            sectionHeader("收集箱")
                            ForEach(store.quickSearchResults.inbox) { item in
                                paletteAction(icon: "doc.text", title: item.title, hint: "") {
                                    dismiss()
                                    store.activeSection = .inbox
                                    Task {
                                        await store.loadInbox(reset: true)
                                        await store.selectInboxItem(item.id)
                                    }
                                }
                            }
                        }

                        if !store.quickSearchResults.outcomes.isEmpty {
                            sectionHeader("线程")
                            ForEach(store.quickSearchResults.outcomes) { o in
                                paletteAction(icon: "point.3.connected.trianglepath.dotted", title: o.name, hint: "") {
                                    dismiss()
                                    store.activeSection = .today
                                    Task { await store.openOutcomeDetail(o.id) }
                                }
                            }
                        }

                        let reportHits = store.fullSearchHits.compactMap(\.report)
                        if !reportHits.isEmpty {
                            sectionHeader("复盘")
                            ForEach(reportHits) { rep in
                                paletteAction(icon: "book.pages", title: rep.title, hint: rep.periodStart) {
                                    dismiss()
                                    store.activeSection = .reports
                                    Task { await store.openReport(id: rep.id) }
                                }
                            }
                        }

                        if !store.searching
                            && store.quickSearchResults.tasks.isEmpty
                            && store.quickSearchResults.inbox.isEmpty
                            && store.quickSearchResults.outcomes.isEmpty
                            && reportHits.isEmpty {
                            Text("没有找到匹配「\(query)」的结果")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.muted)
                                .padding(.vertical, 24)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 560, height: 440)
        .background(Theme.surface)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.tertiary)
            .padding(.top, 4)
    }

    private func paletteAction(icon: String, title: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink)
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
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
            let created = await store.createTaskQuick(
                title: text,
                useAI: useAI,
                listId: useAI ? SmartListId.today.rawValue : store.selectedListId,
                dueYmd: (!useAI && dueToday) ? VitalDate.ymd() : nil,
                priority: priority,
                notes: notes
            )
            if created != nil {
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
            await store.captureInbox(title: title, url: url, markdown: bodyText, attachment: pendingAttachment)
            dismiss()
        }
    }
}
