import SwiftUI

struct TodosView: View {
    let store: VitalStore

    var body: some View {
        HStack(spacing: 0) {
            TodosListsSidebarView(store: store)
                .frame(width: 156)
                .background(Theme.surface)

            VitalDivider(style: .pane, axis: .vertical)

            TodosTaskListColumnView(store: store)
                .frame(minWidth: 210, idealWidth: 244, maxWidth: 296)
                .background(Theme.canvas)

            VitalDivider(style: .pane, axis: .vertical)

            TodosTaskDetailColumnView(store: store)
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)
        }
    }
}

private struct TodosListsSidebarView: View {
    private struct FlattenedListRow: Identifiable {
        let list: VitalList
        let depth: Int
        var id: String { list.id }
    }

    let store: VitalStore
    @State private var showNewListSheet: Bool = false
    @State private var newListParentId: String? = nil
    @State private var newListName: String = ""
    @State private var renamingList: VitalList?
    @State private var renameListText: String = ""
    @State private var deletingList: VitalList?
    @State private var dropTargetedListId: String? = nil

    private var flattenedUserLists: [FlattenedListRow] {
        let lists = store.lists
        let allIds = Set(lists.map(\.id))
        var childrenByParent: [String: [VitalList]] = [:]
        for list in lists {
            if let pid = list.parentId {
                childrenByParent[pid, default: []].append(list)
            }
        }
        var result: [FlattenedListRow] = []
        result.reserveCapacity(lists.count)
        var visited = Set<String>()

        func appendTree(_ list: VitalList, depth: Int) {
            guard visited.insert(list.id).inserted else { return }
            result.append(FlattenedListRow(list: list, depth: depth))
            if let children = childrenByParent[list.id] {
                for child in children {
                    appendTree(child, depth: depth + 1)
                }
            }
        }

        // Standard roots plus orphaned lists whose parent is no longer present in `store.lists`.
        for list in lists where list.parentId == nil || !allIds.contains(list.parentId!) {
            appendTree(list, depth: 0)
        }
        // Fallback pass for any cyclic parent chain so no list is ever silently hidden.
        for list in lists where !visited.contains(list.id) {
            appendTree(list, depth: 0)
        }
        return result
    }

    private func indentWidth(for depth: Int) -> CGFloat {
        switch depth {
        case ...0: return 0
        case 1: return 14
        case 2: return 24
        default: return 32
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("智能清单")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .padding(.bottom, 4)

                ForEach(SmartListId.allCases) { smart in
                    listRowButton(
                        id: smart.rawValue,
                        title: smart.title,
                        icon: smart.systemImage,
                        count: store.taskCounts[smart.rawValue]
                    )
                }

                HStack {
                    Text("我的清单")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                    Spacer()
                    Button {
                        newListName = ""
                        newListParentId = nil
                        showNewListSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 22, height: 22)
                            .vitalHover(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .help("新建清单")
                }
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 4)

                ForEach(flattenedUserLists) { row in
                    userListRow(row.list, indent: indentWidth(for: row.depth))
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 16)
        }
        .sheet(isPresented: $showNewListSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text(newListParentId == nil ? "新建清单" : "新建子清单")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.ink)
                VitalTextField(placeholder: "输入清单名称", text: $newListName, autoFocus: true, onSubmit: commitNewList)
                HStack {
                    Spacer()
                    Button("取消") { showNewListSheet = false }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .keyboardShortcut(.escape, modifiers: [])
                    Button("创建") { commitNewList() }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(newListName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 320)
            .background(Theme.surface)
            .tint(Theme.accent)
        }
        .sheet(item: $renamingList) { list in
            VStack(alignment: .leading, spacing: 14) {
                Text("重命名清单")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.ink)
                VitalTextField(placeholder: "清单名称", text: $renameListText, autoFocus: true) {
                    let name = renameListText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    renamingList = nil
                    Task { await store.renameList(id: list.id, name: name) }
                }
                HStack {
                    Spacer()
                    Button("取消") { renamingList = nil }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .keyboardShortcut(.escape, modifiers: [])
                    Button("保存") {
                        let name = renameListText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        renamingList = nil
                        Task { await store.renameList(id: list.id, name: name) }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(renameListText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 320)
            .background(Theme.surface)
            .tint(Theme.accent)
        }
        .confirmationDialog(
            "确认删除清单？",
            isPresented: Binding(
                get: { deletingList != nil },
                set: { if !$0 { deletingList = nil } }
            ),
            titleVisibility: .visible,
            presenting: deletingList
        ) { list in
            Button("删除清单", role: .destructive) {
                deletingList = nil
                Task { await store.deleteList(id: list.id) }
            }
            Button("取消", role: .cancel) {
                deletingList = nil
            }
        } message: { list in
            let hasChildren = store.lists.contains(where: { $0.parentId == list.id })
            Text(hasChildren
                ? "确认删除清单「\(list.name)」及其子清单吗？此操作不可撤销。"
                : "确认删除清单「\(list.name)」吗？此操作不可撤销。")
        }
    }

    private func commitNewList() {
        let name = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let parentId = newListParentId
        newListName = ""
        newListParentId = nil
        showNewListSheet = false
        Task { await store.createList(name: name, parentId: parentId) }
    }

    private func userListRow(_ list: VitalList, indent: CGFloat) -> some View {
        listRowButton(
            id: list.id,
            title: list.name,
            icon: list.kind == "inbox" ? "tray" : "list.bullet",
            count: store.taskCounts[list.id],
            indent: indent
        )
        .contextMenu {
            if list.kind == "user" {
                if list.parentId == nil {
                    Button("新建子清单") {
                        newListName = ""
                        newListParentId = list.id
                        showNewListSheet = true
                    }
                }
                Button("重命名") {
                    renameListText = list.name
                    renamingList = list
                }
                Button("删除清单", role: .destructive) {
                    deletingList = list
                }
            }
        }
    }

    private func listRowButton(id: String, title: String, icon: String, count: Int?, indent: CGFloat = 0) -> some View {
        let active = store.selectedListId == id
        return Button {
            VitalMarkdownEditorRegistry.commitActiveIME()
            Task { await store.loadTasks(listId: id, reset: true) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(active ? Theme.accent : Theme.muted)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Theme.accent : Theme.ink)
                    .lineLimit(1)
                Spacer()
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(active ? Theme.accent : Theme.tertiary)
                }
            }
            .padding(.leading, 10 + indent)
            .padding(.trailing, 10)
            .padding(.vertical, 7)
            .vitalHover(cornerRadius: 8, active: active)
        }
        .buttonStyle(.plain)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(dropTargetedListId == id ? Theme.accent : .clear, lineWidth: 1.5)
        )
        .dropDestination(for: String.self) { items, _ in
            guard let taskId = items.first, !taskId.isEmpty else { return false }
            Task { await store.handleTaskDrop(taskId: taskId, ontoListId: id) }
            return true
        } isTargeted: { targeted in
            if targeted {
                dropTargetedListId = id
            } else if dropTargetedListId == id {
                dropTargetedListId = nil
            }
        }
    }
}

private struct TodosOfflineTasksBanner: View {
    let store: VitalStore

    var body: some View {
        let queuedOfflineTasks = store.offlineQueue.filter { $0.kind == .createTask }
        if !queuedOfflineTasks.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("待补传离线任务（\(queuedOfflineTasks.count)）", systemImage: "icloud.and.arrow.up")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                ForEach(queuedOfflineTasks.prefix(3)) { op in
                    Text("• \(op.payload["title"] ?? op.displaySummary)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warningSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

private struct TodosSelectionScrollSync: View {
    let store: VitalStore
    let proxy: ScrollViewProxy

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: store.selectedTaskId, initial: true) { _, nextId in
                if let nextId {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        proxy.scrollTo(nextId, anchor: .center)
                    }
                }
            }
    }
}

private struct TodosSelectedListTitleView: View {
    let store: VitalStore

    private var selectedListTitle: String {
        if let smart = SmartListId(rawValue: store.selectedListId) {
            return smart.title
        }
        return store.lists.first(where: { $0.id == store.selectedListId })?.name ?? "待办"
    }

    var body: some View {
        Text(selectedListTitle)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(Theme.ink)
    }
}

private struct TodosTaskListColumnView: View {
    let store: VitalStore
    @State private var filterText: String = ""
    @State private var sortByPriority: Bool = false
    @State private var showCompletedSection: Bool = false
    @State private var groupCache = TodosTaskGroups.Cache()
    @FocusState private var filterFieldFocused: Bool

    var body: some View {
        let _ = store.overdueBoundaryTick
        let groups = groupCache.groups(
            tasks: store.tasks,
            tasksRevision: store.tasksRevision,
            filterText: filterText,
            sortByPriority: sortByPriority,
            timeZone: store.userTimeZone,
            dayKey: store.currentDayKey
        )
        let visibleOrder = groups.visibleIds(
            isDoneList: store.selectedListId == SmartListId.done.rawValue,
            showCompleted: showCompletedSection
        )
        let selectedTaskId = store.selectedTaskId
        let draftTaskIds = Set(store.taskDrafts.keys)

        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    TodosSelectedListTitleView(store: store)
                    Spacer()
                    Button {
                        sortByPriority.toggle()
                    } label: {
                        Label(sortByPriority ? "按优先级" : "默认排序", systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 11.5, weight: sortByPriority ? .semibold : .regular))
                            .foregroundStyle(sortByPriority ? Theme.accent : Theme.muted)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .vitalHover(cornerRadius: 7, active: sortByPriority)
                    }
                    .buttonStyle(.plain)
                }

                if store.selectedListId != SmartListId.done.rawValue {
                    VitalTaskQuickAddBar(
                        store: store,
                        placeholder: "在当前清单新建任务…",
                        showAIToggle: false,
                        defaultDueToday: store.selectedListId == SmartListId.today.rawValue || store.selectedListId == SmartListId.upcoming.rawValue,
                        targetListId: store.selectedListId,
                        compact: true
                    )
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(filterFieldFocused ? Theme.accent : Theme.tertiary)
                    TextField("筛选当前清单… (⌘F)", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .focused($filterFieldFocused)
                    if !filterText.isEmpty {
                        Button { filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .vitalSubtleSurface(cornerRadius: 9)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(filterFieldFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                )
                .help("筛选当前清单（⌘F 聚焦，↑↓ 切换，Space 完成）")
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 12)

            TodosOfflineTasksBanner(store: store)

            if store.loadingTasks && store.tasks.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if groups.isEmpty {
                let trimmedFilter = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
                Spacer()
                if !trimmedFilter.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 26))
                            .foregroundStyle(Theme.tertiary)
                        Text("已加载的 \(store.tasks.count) 条中没有匹配「\(trimmedFilter)」")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                        VStack(spacing: 6) {
                            HStack(spacing: 8) {
                                Button("清除筛选") {
                                    filterText = ""
                                }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                                if store.tasksNextCursor != nil {
                                    if store.loadingTasks {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Button("加载更多") {
                                            Task { await store.loadTasks(listId: store.selectedListId, reset: false) }
                                        }
                                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                                    }
                                }
                            }
                            Button("全局搜索 (⌘K)") {
                                store.presentRootSheet(.commandPalette)
                            }
                            .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                        }
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "checkmark.seal")
                            .font(.system(size: 28))
                            .foregroundStyle(Theme.tertiary)
                        Text("当前清单没有任务")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.muted)
                    }
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if !groups.doing.isEmpty {
                                groupSection(
                                    title: "进行中",
                                    color: Theme.accent,
                                    items: groups.doing,
                                    selectedTaskId: selectedTaskId,
                                    draftTaskIds: draftTaskIds
                                )
                            }
                            if !groups.overdue.isEmpty {
                                groupSection(
                                    title: "已逾期",
                                    color: Theme.danger,
                                    items: groups.overdue,
                                    selectedTaskId: selectedTaskId,
                                    draftTaskIds: draftTaskIds
                                )
                            }
                            if !groups.regular.isEmpty {
                                let title = (groups.doing.isEmpty && groups.overdue.isEmpty) ? nil : "待办"
                                groupSection(
                                    title: title,
                                    color: Theme.muted,
                                    items: groups.regular,
                                    selectedTaskId: selectedTaskId,
                                    draftTaskIds: draftTaskIds
                                )
                            }
                            if !groups.closed.isEmpty {
                                if store.selectedListId == SmartListId.done.rawValue {
                                    groupSection(
                                        title: nil,
                                        color: Theme.muted,
                                        items: groups.closed,
                                        selectedTaskId: selectedTaskId,
                                        draftTaskIds: draftTaskIds
                                    )
                                } else {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            showCompletedSection.toggle()
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: showCompletedSection ? "chevron.down" : "chevron.right")
                                                .font(.system(size: 10, weight: .semibold))
                                            Text("已完成 / 已取消（\(groups.closed.count)）")
                                                .font(.system(size: 11.5, weight: .semibold))
                                            Spacer()
                                        }
                                        .foregroundStyle(Theme.tertiary)
                                        .padding(.horizontal, 10)
                                        .padding(.top, 12)
                                        .padding(.bottom, 4)
                                    }
                                    .buttonStyle(.plain)

                                    if showCompletedSection {
                                        ForEach(groups.closed) { item in
                                            TodoTaskRowView(
                                                item: item,
                                                isSelected: selectedTaskId == item.id,
                                                hasDraft: draftTaskIds.contains(item.id),
                                                store: store
                                            )
                                        }
                                    }
                                }
                            }

                            if store.tasksNextCursor != nil {
                                Color.clear
                                    .frame(height: 1)
                                    .onAppear {
                                        if !store.loadingTasks {
                                            Task { await store.loadTasks(listId: store.selectedListId, reset: false) }
                                        }
                                    }
                                HStack {
                                    Spacer()
                                    if store.loadingTasks {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Button("加载更多") {
                                            Task { await store.loadTasks(listId: store.selectedListId, reset: false) }
                                        }
                                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 12)
                    }
                    .background(TodosSelectionScrollSync(store: store, proxy: proxy))
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vitalFocusLocalSearch)) { _ in
            filterFieldFocused = true
        }
        .onAppear {
            store.visibleOrderedTaskIds = visibleOrder
            revealCompletedIfSelected(closed: groups.closed)
        }
        .onChange(of: visibleOrder) { _, next in store.visibleOrderedTaskIds = next }
        .onChange(of: store.selectedTaskId) { _, _ in
            revealCompletedIfSelected(closed: groups.closed)
        }
        .onChange(of: groups.closed.count) { _, _ in
            revealCompletedIfSelected(closed: groups.closed)
        }
    }

    private func revealCompletedIfSelected(closed: [TaskDisplayItem]) {
        guard !showCompletedSection,
              let selectedId = store.selectedTaskId,
              closed.contains(where: { $0.id == selectedId }) else { return }
        showCompletedSection = true
    }

    @ViewBuilder
    private func groupSection(
        title: String?,
        color: Color,
        items: [TaskDisplayItem],
        selectedTaskId: String?,
        draftTaskIds: Set<String>
    ) -> some View {
        if let title {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(color)
                Text("\(items.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color.opacity(0.85))
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 2)
        }
        ForEach(items) { item in
            TodoTaskRowView(
                item: item,
                isSelected: selectedTaskId == item.id,
                hasDraft: draftTaskIds.contains(item.id),
                store: store
            )
        }
    }
}

private struct TodoTaskRowView: View {
    let item: TaskDisplayItem
    let isSelected: Bool
    let hasDraft: Bool
    let store: VitalStore

    var body: some View {
        let task = item.task
        let due = item.dueLabel
        let hasEstimate = (task.estimateMinutes ?? 0) > 0
        let hasMeta = task.calendarKey != nil || due != nil || hasEstimate || Theme.isElevatedPriority(task.priority)
        HStack(alignment: .top, spacing: 10) {
            Button {
                VitalMarkdownEditorRegistry.commitActiveIME()
                NSApp.keyWindow?.makeFirstResponder(nil)
                Task { await store.toggleTaskCompletion(task) }
            } label: {
                Image(systemName: task.status == .done ? "checkmark.circle.fill" : (task.status == .canceled ? "xmark.circle" : "circle"))
                    .font(.system(size: 16))
                    .foregroundStyle(task.status == .done ? Theme.accent : (task.status == .canceled ? Theme.tertiary : Theme.priorityColor(task.priority)))
                    .padding(.top, 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                task.status == .done
                    ? "标记「\(task.title)」为未完成"
                    : (task.status == .canceled ? "重新打开「\(task.title)」" : "完成任务「\(task.title)」")
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if task.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.accent)
                    }
                    if task.isMilestone == true {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.warning)
                    }
                    Text(task.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                        .strikethrough(task.status == .done || task.status == .canceled)
                        .foregroundStyle((task.status == .done || task.status == .canceled) ? Theme.muted : Theme.ink)
                        .lineLimit(2)
                    if hasDraft {
                        Text("草稿")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.warning)
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.warningSoft, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                if hasMeta {
                    HStack(spacing: 6) {
                        if task.calendarKey != nil {
                            HStack(spacing: 3) {
                                Image(systemName: "calendar")
                                    .font(.system(size: 9.5, weight: .medium))
                                Text("日历")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(Theme.warning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.warningSoft, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                            .help("系统日历镜像（只读）")
                        }
                        if let due {
                            Text(due.text)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(due.overdue && task.status != .done && task.status != .canceled ? Theme.danger : Theme.muted)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if let mins = task.estimateMinutes, mins > 0 {
                            Text("\(mins)m")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(Theme.tertiary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if Theme.isElevatedPriority(task.priority) {
                            Text(Theme.priorityLabel(task.priority))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Theme.priorityColor(task.priority))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
            Spacer()
        }
        .id(task.id)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .vitalHover(cornerRadius: 9, active: isSelected)
        .vitalClaimsHitBounds()
        .onTapGesture {
            VitalMarkdownEditorRegistry.commitActiveIME()
            NSApp.keyWindow?.makeFirstResponder(nil)
            store.selectTask(task.id)
        }
        .draggable(task.id)
        .contextMenu {
            Button(task.status == .done ? "标记为未完成" : (task.status == .canceled ? "重新打开为待办" : "标记为完成")) {
                Task { await store.toggleTaskCompletion(task) }
            }
            if task.parentId == nil {
                Button(task.pinned ? "取消置顶" : "置顶任务") {
                    Task { _ = await store.updateTask(task, fields: ["pinned": !task.pinned], draftMode: .mergeExternalPatch) }
                }
            }
            VitalTaskRescheduleMenu(task: task, store: store)
            Menu("优先级") {
                ForEach([0, 1, 2, 3], id: \.self) { p in
                    Button(Theme.priorityLabel(p)) {
                        Task { _ = await store.updateTask(task, fields: ["priority": p], draftMode: .mergeExternalPatch) }
                    }
                }
            }
            if task.habitId == nil && task.calendarKey == nil {
                Divider()
                Button("删除任务", role: .destructive) {
                    Task { await store.deleteTask(task) }
                }
            }
        }
    }
}

private struct TodosTaskDetailColumnView: View {
    let store: VitalStore

    private var selectedTask: VitalTask? {
        guard let id = store.selectedTaskId else { return nil }
        return store.tasks.first(where: { $0.id == id })
    }

    var body: some View {
        if let task = selectedTask {
            TaskDetailEditor(task: task, store: store)
                .id("\(store.sessionGeneration):\(task.id)")
        } else {
            VStack(spacing: 8) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.tertiary)
                Text("选择一条任务查看与编辑详情")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TaskDetailEditor: View {
    let task: VitalTask
    let store: VitalStore
    var isDrawer: Bool = false
    var onSelectTask: ((String) -> Void)? = nil
    var onOpenInTodos: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var status: TaskStatus = .todo
    @State private var priority: Int = TaskSchedule.defaultTaskPriority
    @State private var pinned: Bool = false
    @State private var delegable: Bool = false
    @State private var isMilestone: Bool = false
    @State private var estimateMinutes: Int = 0
    @State private var hasStartDate: Bool = false
    @State private var startDate: Date = Date()
    @State private var hasDueDate: Bool = false
    @State private var isAllDay: Bool = true
    @State private var dueDate: Date = Date()
    @State private var reminderMode: String = "none"
    @State private var reminderOffsetMinutes: Int = 15
    @State private var customReminderDate: Date = Date()
    @State private var recurrenceKind: String = ""
    @State private var outcomeId: String = ""
    @State private var listId: String = ""
    @State private var selectedTagIds: Set<String> = []
    @State private var baseUpdatedAt: String = ""
    @State private var saving: Bool = false
    @State private var pendingSaveAfterInFlight: Bool = false
    @State private var pendingSaveEnforceVersion: Bool = true
    @State private var pendingSaveSilent: Bool = true
    @State private var pendingSaveShowErrorToast: Bool? = nil
    @State private var dirty: Bool = false
    @State private var recoveredDraft: Bool = false
    @State private var isHydrating: Bool = true
    @State private var hydrationToken: Int = 0
    @State private var editVersion: Int = 0
    @State private var autoSave = EditorAutoSave()
    @State private var editingSession: Int?
    @State private var showTagPopover: Bool = false
    @State private var showMoreProperties: Bool = false
    @State private var newTagName: String = ""
    @State private var notesRawSourceOverride: Bool? = nil
    @State private var agentProposals = VitalStore.TaskAgentProposals()
    @State private var aiActionBusy: Bool = false
    @State private var draftPollTask: Task<Void, Never>?
    @State private var draftPollToken: UUID = UUID()
    @State private var draftPollTimedOut: Bool = false
    @State private var proposalsFetchNonce: Int = 0
    @State private var isDisappeared: Bool = false
    @State private var lastDraftSavedAt: Date? = nil

    private var isCalendarMirror: Bool { task.calendarKey != nil }
    private var isHabitInstance: Bool { task.habitId != nil }

    private var currentServerTask: VitalTask {
        store.cachedTask(id: task.id) ?? task
    }

    private var parentTaskTitle: String? {
        guard let pid = task.parentId else { return nil }
        return store.cachedTask(id: pid)?.title
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { title },
            set: { next in
                let cleaned: String
                if next.contains("\n") {
                    cleaned = next
                        .trimmingCharacters(in: .newlines)
                        .replacingOccurrences(of: "\r\n", with: " ")
                        .replacingOccurrences(of: "\n", with: " ")
                } else {
                    cleaned = next
                }
                guard cleaned != title else { return }
                title = cleaned
                onFieldEdited()
            }
        )
    }

    private var notesBinding: Binding<String> {
        Binding(
            get: { notes },
            set: { next in
                guard next != notes else { return }
                notes = next
                onFieldEdited()
            }
        )
    }

    private var listMenuOptions: [VitalMenuOption<String>] {
        store.lists.map {
            VitalMenuOption(value: $0.id, label: $0.name, icon: $0.kind == "inbox" ? "tray" : "list.bullet")
        }
    }

    private var scheduleBinding: Binding<TaskScheduleState> {
        Binding(
            get: {
                TaskScheduleState(
                    hasDueDate: hasDueDate,
                    dueDate: dueDate,
                    hasStartDate: hasStartDate,
                    startDate: startDate,
                    isAllDay: isAllDay,
                    reminderMode: reminderMode,
                    reminderOffsetMinutes: reminderOffsetMinutes,
                    customReminderDate: customReminderDate,
                    recurrenceKind: recurrenceKind,
                    hasCustomRecurrence: task.recurrence != nil && task.recurrenceKind == nil
                )
            },
            set: { next in
                hasDueDate = next.hasDueDate
                dueDate = next.dueDate
                hasStartDate = next.hasStartDate
                startDate = next.startDate
                isAllDay = next.isAllDay
                if !next.hasDueDate {
                    reminderMode = "none"
                    recurrenceKind = ""
                } else {
                    reminderMode = next.reminderMode
                    reminderOffsetMinutes = next.reminderOffsetMinutes
                    customReminderDate = next.customReminderDate
                    recurrenceKind = next.recurrenceKind
                }
            }
        )
    }

    private var estimateOptions: [VitalMenuOption<Int>] {
        var presets = [0, 15, 30, 45, 60, 120]
        if estimateMinutes > 0 && !presets.contains(estimateMinutes) {
            presets.append(estimateMinutes)
            presets.sort()
        }
        return presets.map { mins in
            if mins == 0 { return VitalMenuOption(value: 0, label: "未设") }
            if mins % 60 == 0 { return VitalMenuOption(value: mins, label: "\(mins / 60) 小时") }
            return VitalMenuOption(value: mins, label: "\(mins) 分钟")
        }
    }

    private var formattedEstimate: String {
        guard estimateMinutes > 0 else { return "" }
        if estimateMinutes % 60 == 0 { return "\(estimateMinutes / 60) 小时" }
        return "\(estimateMinutes) 分钟"
    }

    private var outcomeDisplayName: String? {
        guard !outcomeId.isEmpty else { return nil }
        return store.outcomes.first(where: { $0.id == outcomeId })?.name ?? "已关闭线程"
    }

    private var selectedTags: [VitalTag] {
        store.tags.filter { selectedTagIds.contains($0.id) }
    }

    private var configuredMorePropertiesCount: Int {
        var count = 0
        if task.status != .done && status != .todo { count += 1 }
        if !outcomeId.isEmpty { count += 1 }
        if estimateMinutes > 0 { count += 1 }
        if delegable && !isHabitInstance && !isCalendarMirror { count += 1 }
        return count
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Lightweight single-row top toolbar (Check + Unified Schedule Popover | Save status + Pin + Priority + List + More)
            HStack(spacing: 6) {
                Button {
                    Task { await toggleCompletionFromEditor() }
                } label: {
                    ZStack {
                        if task.status == .done {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 20, height: 20)
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Theme.onAccent)
                        } else if task.status == .canceled {
                            Circle()
                                .fill(Theme.surfaceMuted)
                                .frame(width: 20, height: 20)
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                        } else {
                            Circle()
                                .strokeBorder(Theme.isElevatedPriority(priority) ? Theme.priorityColor(priority) : Theme.tertiary, lineWidth: 1.6)
                                .frame(width: 20, height: 20)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .vitalHover(cornerRadius: 8)
                }
                .buttonStyle(.plain)
                .disabled(saving)
                .help(task.status == .done ? "重新打开任务" : (task.status == .canceled ? "重新打开已取消的任务" : "完成任务"))
                .accessibilityLabel(task.status == .done ? "重新打开任务" : (task.status == .canceled ? "重新打开已取消的任务" : "完成任务"))

                VitalTaskScheduleButton(
                    schedule: scheduleBinding,
                    isDone: task.status == .done,
                    timeZone: store.userTimeZone,
                    disabled: isCalendarMirror || isHabitInstance,
                    onCommit: { onFieldEdited() }
                )

                if recoveredDraft {
                    HStack(spacing: 4) {
                        Circle().fill(Theme.warning).frame(width: 6, height: 6)
                        Text("已恢复草稿")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.warning)
                    }
                } else if saving {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini).tint(Theme.accent)
                        Text("保存中")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                } else if dirty {
                    Button {
                        Task { await saveChanges(enforceVersion: true, silent: false) }
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            Text("保存")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(Theme.selected, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("立即保存 (⌘↵)")
                }

                Spacer(minLength: 4)

                if task.parentId == nil && task.status != .done {
                    Button {
                        pinned.toggle()
                        onFieldEdited()
                    } label: {
                        Image(systemName: pinned ? "pin.fill" : "pin")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(pinned ? Theme.accent : Theme.muted)
                            .frame(width: 28, height: 28)
                            .vitalHover(cornerRadius: 8, active: pinned)
                    }
                    .buttonStyle(.plain)
                    .help(pinned ? "取消置顶" : "置顶任务")
                }

                VitalPriorityMenuButton(priority: $priority, compact: true)
                    .onChange(of: priority) { _, _ in onFieldEdited() }

                if task.parentId == nil {
                    VitalCompactListMenu(
                        options: listMenuOptions,
                        selection: $listId,
                        placeholder: "选择清单",
                        fallbackLabel: "已归档清单",
                        maxWidth: 108
                    )
                    .disabled(isHabitInstance)
                    .opacity(isHabitInstance ? 0.55 : 1.0)
                    .help(isHabitInstance ? "习惯实例所属清单由习惯模板决定" : "移动任务所属清单")
                    .onChange(of: listId) { _, _ in onFieldEdited() }
                }

                Menu {
                    Button {
                        Task { await saveChanges(enforceVersion: true, silent: false) }
                    } label: {
                        Label("立即保存 (⌘↵)", systemImage: "square.and.arrow.down")
                    }
                    .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Divider()

                    Button {
                        Task { await toggleCompletionFromEditor() }
                    } label: {
                        Label(
                            task.status == .done ? "重新打开任务" : (task.status == .canceled ? "重新打开为待办" : "标记为完成"),
                            systemImage: task.status == .done ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                    }
                    .disabled(saving)

                    if task.status != .done {
                        if status == .doing {
                            Button {
                                status = .todo
                                onFieldEdited()
                            } label: {
                                Label("标为待办", systemImage: "circle")
                            }
                        } else {
                            Button {
                                status = .doing
                                onFieldEdited()
                            } label: {
                                Label("标为进行中", systemImage: "play.circle")
                            }
                        }
                        if status != .canceled {
                            Button {
                                status = .canceled
                                if delegable { delegable = false }
                                onFieldEdited()
                            } label: {
                                Label("取消任务", systemImage: "xmark.circle")
                            }
                        }
                    }

                    if !isCalendarMirror && !isHabitInstance {
                        Divider()
                        Button {
                            quickRescheduleInEditor(dayOffset: 0)
                        } label: {
                            Label("安排到今天", systemImage: "sun.max")
                        }
                        Button {
                            quickRescheduleInEditor(dayOffset: 1)
                        } label: {
                            Label("安排到明天", systemImage: "sunrise")
                        }
                        if hasDueDate || hasStartDate {
                            Button {
                                hasDueDate = false
                                hasStartDate = false
                                isAllDay = true
                                reminderMode = "none"
                                recurrenceKind = ""
                                onFieldEdited()
                            } label: {
                                Label("清除日期", systemImage: "calendar.badge.minus")
                            }
                        }
                    }

                    if isHabitInstance {
                        Divider()
                        Button {
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            store.closeTaskInspector()
                            store.activeSection = .habits
                            Task { await store.refreshHabits() }
                        } label: {
                            Label("前往习惯页", systemImage: "repeat.circle")
                        }
                    }

                    if let onOpenInTodos {
                        Divider()
                        Button {
                            onOpenInTodos()
                        } label: {
                            Label("在待办页查看", systemImage: "arrow.up.right.square")
                        }
                    }

                    if !isHabitInstance && !isCalendarMirror {
                        Divider()

                        Button(role: .destructive) {
                            Task { await store.deleteTask(task) }
                        } label: {
                            Label("删除任务", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .frame(width: 28, height: 28)
                .fixedSize()
                .vitalHover(cornerRadius: 8)
                .help("更多任务操作")

                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .vitalHover(cornerRadius: 8)
                    }
                    .buttonStyle(.plain)
                    .help("关闭详情 (Esc)")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background {
                // Keep ⌘↵ always bound cleanly even when toolbar save pill is hidden
                Button("") {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    Task { await saveChanges(enforceVersion: true, silent: false) }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(0)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }

            if let conflict = store.taskConflict(for: task.id) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text("版本冲突：\(conflict)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.danger)
                    Spacer()
                    Button("拉取最新") {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        Task {
                            autoSave.cancel()
                            saving = true
                            defer { saving = false }
                            if let fresh = await store.reloadSingleTask(id: task.id) {
                                loadFrom(fresh)
                            }
                        }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("覆盖保存") {
                        Task { await saveChanges(enforceVersion: false, silent: false) }
                    }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Theme.dangerSoft)
            }

            // Subtask parent breadcrumb right under the toolbar (Web & HarmonyOS style)
            if let parentId = task.parentId {
                HStack(spacing: 6) {
                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        if let onSelectTask {
                            onSelectTask(parentId)
                        } else if store.tasks.contains(where: { $0.id == parentId }) {
                            store.selectTask(parentId)
                        } else {
                            Task { await store.openTaskDeepLink(listId: task.listId, taskId: parentId) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(parentTaskTitle ?? "返回所属父任务")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Theme.selected, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 2)
                .padding(.bottom, 6)
            }

            // 2. Document-first scrollable body: Hero Title -> Active Context & Tags -> Notes -> Subtasks -> Collapsible More Properties
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isCalendarMirror {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(title.isEmpty ? task.title : title)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(task.status == .done ? Theme.muted : Theme.ink)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 5) {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 11))
                                Text("标题与时间由系统日历同步；可编辑备注、状态、标签与线程")
                                    .font(.system(size: 11.5))
                            }
                            .foregroundStyle(Theme.tertiary)
                        }
                    } else {
                        TextField("任务标题", text: titleBinding, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(task.status == .done ? Theme.muted : Theme.ink)
                            .lineLimit(1...4)
                    }

                    // Compact active metadata badges (only when set) + selected tags + "+ 标签" popover trigger
                    VitalFlowLayout(spacing: 6, lineSpacing: 6) {
                        if task.status == .done {
                            activeContextBadge(icon: "checkmark.circle.fill", text: "已完成", tint: Theme.accent, bg: Theme.selected)
                        } else if status == .doing {
                            activeContextBadge(icon: "play.circle.fill", text: "进行中", tint: Theme.accent, bg: Theme.selected) {
                                showMoreProperties = true
                            }
                        } else if status == .canceled {
                            activeContextBadge(icon: "xmark.circle.fill", text: "已取消", tint: Theme.muted, bg: Theme.surfaceSubtle) {
                                showMoreProperties = true
                            }
                        }

                        if let outcomeName = outcomeDisplayName {
                            activeContextBadge(
                                icon: isMilestone ? "flag.fill" : "point.3.connected.trianglepath.dotted",
                                text: isMilestone ? "\(outcomeName) · 里程碑" : outcomeName,
                                tint: Theme.accent,
                                bg: Theme.selected
                            ) {
                                showMoreProperties = true
                            }
                        }

                        if estimateMinutes > 0 {
                            activeContextBadge(icon: "hourglass", text: formattedEstimate, tint: Theme.muted, bg: Theme.surfaceSubtle) {
                                showMoreProperties = true
                            }
                        }

                        if delegable && !isHabitInstance && !isCalendarMirror && task.status != .done && status != .canceled {
                            activeContextBadge(icon: "sparkles", text: "助手可代办", tint: Theme.accent, bg: Theme.selected) {
                                showMoreProperties = true
                            }
                        }

                        if isCalendarMirror {
                            activeContextBadge(
                                icon: "calendar.badge.clock",
                                text: "系统日历镜像",
                                tint: Theme.warning,
                                bg: Theme.warningSoft
                            )
                        }

                        if isHabitInstance {
                            activeContextBadge(
                                icon: "repeat.circle.fill",
                                text: "每日习惯实例",
                                tint: Theme.accent,
                                bg: Theme.selected
                            )
                            Button {
                                VitalMarkdownEditorRegistry.commitActiveIME()
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                store.closeTaskInspector()
                                store.activeSection = .habits
                                Task { await store.refreshHabits() }
                            } label: {
                                HStack(spacing: 4) {
                                    Text("前往习惯页")
                                        .font(.system(size: 11.5, weight: .medium))
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Theme.surfaceSubtle, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(selectedTags) { tag in
                            HStack(spacing: 4) {
                                Text("#\(tag.name)")
                                    .font(.system(size: 11.5, weight: .medium))
                                Button {
                                    selectedTagIds.remove(tag.id)
                                    onFieldEdited()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(Theme.accent.opacity(0.75))
                                }
                                .buttonStyle(.plain)
                                .help("移除标签 #\(tag.name)")
                            }
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Theme.selected, in: Capsule())
                        }

                        Button {
                            showTagPopover = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("标签")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(Theme.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Theme.surfaceSubtle, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showTagPopover, arrowEdge: .bottom) {
                            tagPickerPopover
                        }
                    }

                    // AI Assistant inline cards (decompose / draft execution plan proposals)
                    aiProposalsSection

                    // Markdown Notes Editor — immediately takes center stage
                    VStack(alignment: .leading, spacing: 8) {
                        let notesRawMode = notesRawSourceOverride ?? !store.liveMarkdownEditorEnabled
                        HStack(spacing: 8) {
                            Text("备注")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                            Spacer()
                            HStack(spacing: 2) {
                                Button {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    notesRawSourceOverride = false
                                } label: {
                                    Text("实时")
                                        .font(.system(size: 11, weight: !notesRawMode ? .semibold : .medium))
                                        .foregroundStyle(!notesRawMode ? Theme.accent : Theme.muted)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .vitalHover(cornerRadius: 6, active: !notesRawMode)
                                }
                                .buttonStyle(.plain)
                                .help("切换模式会清空当前文档撤销记录")

                                Button {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    notesRawSourceOverride = true
                                } label: {
                                    Text("源码")
                                        .font(.system(size: 11, weight: notesRawMode ? .semibold : .medium))
                                        .foregroundStyle(notesRawMode ? Theme.accent : Theme.muted)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .vitalHover(cornerRadius: 6, active: notesRawMode)
                                }
                                .buttonStyle(.plain)
                                .help("切换模式会清空当前文档撤销记录")
                            }
                            .padding(2)
                            .vitalSubtleSurface(cornerRadius: 7)
                        }

                        VitalMarkdownEditor(
                            text: notesBinding,
                            documentId: "task:\(task.id)",
                            defaultLiveMarkdown: store.liveMarkdownEditorEnabled,
                            isOnline: store.online,
                            fontSize: 14,
                            placeholder: "补充背景、步骤或参考链接…",
                            isEditable: true,
                            fitsContent: true,
                            minHeight: 200,
                            showToolbar: true,
                            showSourceToggle: false,
                            externalRawSourceMode: Binding(
                                get: { notesRawSourceOverride ?? !store.liveMarkdownEditorEnabled },
                                set: { notesRawSourceOverride = $0 }
                            ),
                            onOpenEntity: { kind, id in
                                VitalMarkdownEditorRegistry.commitActiveIME()
                                openLinkedEntity(kind: kind, id: id)
                            },
                            onOpenVitalURL: { routePath in
                                VitalMarkdownEditorRegistry.commitActiveIME()
                                store.openFromNotificationURL(routePath)
                            },
                            resolveUploadURL: { attId in
                                await store.resolveUploadURL(attachmentId: attId)
                            },
                            onUploadAttachment: { data, mime, name in
                                guard store.sessionGeneration == editingSession else { return nil }
                                return await store.uploadEditorAttachment(
                                    data: data,
                                    mime: mime,
                                    filename: name,
                                    ownerType: "task",
                                    ownerId: task.id
                                )
                            },
                            onUploadError: { store.showToast($0, isError: true) }
                        )

                        TaskLinkedEntitiesChipsView(
                            notes: notes,
                            store: store,
                            onOpenEntity: { kind, id in
                                openLinkedEntity(kind: kind, id: id)
                            }
                        )
                    }

                    // Subtasks checklist (top-level non-habit tasks; calendar mirrors hide creation input but still show existing subtasks if any)
                    if task.parentId == nil && !isHabitInstance {
                        TaskSubtasksSection(
                            task: task,
                            store: store,
                            isCalendarMirror: isCalendarMirror,
                            onSelectTask: onSelectTask
                        )
                    }

                    // 3. Collapsible low-frequency properties band tucked cleanly at the bottom
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showMoreProperties.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showMoreProperties ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.tertiary)
                                    .frame(width: 12)
                                Text("更多属性")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.muted)
                                Spacer()
                                if configuredMorePropertiesCount > 0 {
                                    Text("已设 \(configuredMorePropertiesCount) 项")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(Theme.accent)
                                } else {
                                    Text("状态 · 线程 · 估时 · 助手")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.tertiary)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                            .vitalHover(cornerRadius: 7)
                        }
                        .buttonStyle(.plain)

                        if showMoreProperties {
                            VStack(alignment: .leading, spacing: 14) {
                                // Status
                                metadataField("任务状态") {
                                    if task.status == .done {
                                        HStack(spacing: 6) {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 12))
                                                .foregroundStyle(Theme.accent)
                                            Text("已完成（点击左上角勾选按钮可重新打开）")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Theme.accent)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                                        .padding(.horizontal, 10)
                                        .background(Theme.selected, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    } else {
                                        VitalSegmentedControl(
                                            options: [
                                                VitalSegmentedOption(value: TaskStatus.todo, label: "待办"),
                                                VitalSegmentedOption(value: TaskStatus.doing, label: "进行中", tint: Theme.accent),
                                                VitalSegmentedOption(value: TaskStatus.canceled, label: "已取消", tint: Theme.muted),
                                            ],
                                            selection: $status
                                        )
                                        .onChange(of: status) { _, next in
                                            if next == .canceled && delegable { delegable = false }
                                            onFieldEdited()
                                        }
                                    }
                                }

                                // Outcome & Estimate side by side
                                HStack(spacing: 12) {
                                    metadataField("关联线程") {
                                        VitalDropdown(
                                            options: [VitalMenuOption(value: "", label: "无")]
                                                + store.outcomes.map { VitalMenuOption(value: $0.id, label: $0.name, icon: "point.3.connected.trianglepath.dotted") },
                                            selection: $outcomeId,
                                            placeholder: "无",
                                            fallbackLabel: "已关闭线程",
                                            leadingIcon: "point.3.connected.trianglepath.dotted"
                                        )
                                        .onChange(of: outcomeId) { _, next in
                                            if next.isEmpty && isMilestone { isMilestone = false }
                                            onFieldEdited()
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    metadataField("预估耗时") {
                                        VitalDropdown(
                                            options: estimateOptions,
                                            selection: $estimateMinutes,
                                            leadingIcon: "hourglass"
                                        )
                                        .onChange(of: estimateMinutes) { _, _ in onFieldEdited() }
                                    }
                                    .frame(width: 132)
                                }

                                // Milestone toggle — only appears when linked to an outcome (Web & HarmonyOS pattern)
                                if !outcomeId.isEmpty {
                                    VitalSwitchRow(
                                        title: "标记为里程碑",
                                        subtitle: "作为关联线程中的关键交付节点高亮展示",
                                        isOn: $isMilestone
                                    )
                                    .onChange(of: isMilestone) { _, _ in onFieldEdited() }
                                }

                                // Delegable switch
                                let delegableDisabled = isHabitInstance || isCalendarMirror || task.status == .done || task.status == .canceled || status == .canceled
                                VitalSwitchRow(
                                    title: "允许 AI 助手代办 / 起草计划",
                                    subtitle: isHabitInstance ? "习惯实例暂不支持 AI 代办" : (isCalendarMirror ? "系统日历镜像暂不支持 AI 代办" : "授权助手为该任务生成执行计划与拆解建议"),
                                    isOn: $delegable
                                )
                                .disabled(delegableDisabled)
                                .opacity(delegableDisabled ? 0.45 : 1.0)
                                .onChange(of: delegable) { _, next in
                                    if !isHydrating && !next {
                                        proposalsFetchNonce += 1
                                        draftPollTask?.cancel()
                                        draftPollTask = nil
                                        draftPollTimedOut = false
                                        agentProposals.draftStatus = "idle"
                                        agentProposals.draftAction = nil
                                    }
                                    onFieldEdited()
                                }
                            }
                            .padding(14)
                            .vitalSubtleSurface(cornerRadius: 12)
                        }
                    }
                    .padding(.top, 10)
                }
                .padding(.horizontal, 18)
                .padding(.top, task.parentId == nil ? 14 : 8)
                .padding(.bottom, 24)
            }
        }
        .onAppear {
            editingSession = store.sessionGeneration
            isDisappeared = false
            loadFrom(task)
        }
        .task(id: task.id) {
            await store.loadSubtasksForParent(task, force: isDrawer, intoTodayInspector: isDrawer)
            await refreshAgentProposals()
        }
        .onChange(of: task.delegable) { _, next in
            if next == true {
                if !aiActionBusy && !isDisappeared {
                    Task { await refreshAgentProposals() }
                }
            } else {
                proposalsFetchNonce += 1
                draftPollTask?.cancel()
                draftPollTask = nil
                draftPollTimedOut = false
                agentProposals.draftStatus = "idle"
                agentProposals.draftAction = nil
            }
        }
        .onChange(of: task.status) { oldStatus, next in
            if next == .done || next == .canceled {
                proposalsFetchNonce += 1
                draftPollTask?.cancel()
                draftPollTask = nil
                draftPollTimedOut = false
                agentProposals.draftStatus = "idle"
                agentProposals.draftAction = nil
            } else if (oldStatus == .done || oldStatus == .canceled) && (next == .todo || next == .doing) {
                if !aiActionBusy && !isDisappeared {
                    Task { await refreshAgentProposals() }
                }
            }
        }
        .onChange(of: task.updatedAt) { _, newUpdatedAt in
            if let notice = store.externalTaskPatches[task.id],
               notice.updatedAt == newUpdatedAt,
               (baseUpdatedAt == notice.previousUpdatedAt || baseUpdatedAt == newUpdatedAt) {
                return
            }
            guard !isHydrating, !saving, newUpdatedAt != baseUpdatedAt else { return }
            if !dirty {
                loadFrom(task)
            } else {
                store.setTaskConflict("任务已在其他设备更新，可拉取最新或覆盖保存", for: task.id)
            }
        }
        .onChange(of: store.externalTaskPatches[task.id]) { _, notice in
            guard let notice else { return }
            let noticeNonce = notice.nonce
            let latest = currentServerTask
            let contiguous = (baseUpdatedAt == notice.previousUpdatedAt || baseUpdatedAt == notice.updatedAt)
            if !dirty && !contiguous {
                loadFrom(latest)
                DispatchQueue.main.async {
                    store.consumeExternalTaskPatch(taskId: task.id, nonce: noticeNonce)
                }
                return
            }
            hydrationToken += 1
            let token = hydrationToken
            isHydrating = true
            if contiguous {
                baseUpdatedAt = notice.updatedAt
                if let clearedAt = notice.clearsDirtyIfMatchesSavedAt,
                   lastDraftSavedAt == clearedAt || store.taskDrafts[task.id] == nil {
                    dirty = false
                    recoveredDraft = false
                    if lastDraftSavedAt == clearedAt {
                        lastDraftSavedAt = nil
                    }
                }
            } else if dirty && store.taskConflict(for: task.id) == nil {
                store.setTaskConflict("任务已在其他设备更新，可拉取最新或覆盖保存", for: task.id)
            }
            let changed = notice.changedFields
            if changed.contains("listId") {
                listId = latest.listId
            }
            if changed.contains("pinned") {
                pinned = latest.pinned
            }
            if changed.contains("priority") {
                priority = latest.priority
            }
            if changed.contains("status"), latest.status != .done {
                status = latest.status
            }
            if changed.contains("dueAt") || changed.contains("dueYmd") {
                if let d = VitalDate.parseISO(latest.dueAt) {
                    hasDueDate = true
                    dueDate = d
                } else {
                    hasDueDate = false
                }
            }
            if changed.contains("startAt") {
                if let sd = VitalDate.parseISO(latest.startAt) {
                    hasStartDate = true
                    startDate = sd
                } else {
                    hasStartDate = false
                }
            }
            if changed.contains("isAllDay") {
                isAllDay = latest.isAllDay
            }
            if changed.contains("reminderMode") {
                reminderMode = latest.reminderMode ?? "none"
            }
            if changed.contains("reminderOffsetMinutes") {
                reminderOffsetMinutes = latest.reminderOffsetMinutes ?? 15
            }
            if changed.contains("reminderAt") {
                customReminderDate = VitalDate.parseISO(latest.reminderAt) ?? dueDate.addingTimeInterval(-900)
            }
            if changed.contains("recurrenceKind") || changed.contains("recurrence") {
                recurrenceKind = latest.recurrenceKind ?? (latest.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
            }
            DispatchQueue.main.async {
                if hydrationToken == token {
                    isHydrating = false
                }
                store.consumeExternalTaskPatch(taskId: task.id, nonce: noticeNonce)
            }
        }
        .onChange(of: store.online) { _, isOnline in
            if isOnline && dirty && !saving && store.taskConflict(for: task.id) == nil {
                scheduleAutoSave(delayNs: 600_000_000)
            }
        }
        .onDisappear {
            isDisappeared = true
            autoSave.cancel()
            draftPollTask?.cancel()
            draftPollTask = nil
            guard store.isAuthenticated, store.sessionGeneration == editingSession else { return }
            let baseline = currentServerTask
            let fields = buildDiffFields()
            let hasManagedDirty = dirty && store.taskDrafts[task.id] != nil
            let hasUnmarkedDiff = !dirty && !baseUpdatedAt.isEmpty && baseline.updatedAt == baseUpdatedAt && !fields.isEmpty
            if hasManagedDirty || hasUnmarkedDiff {
                var rebasedExpectedAt: String? = nil
                var rebasedNotice: VitalStore.ExternalTaskPatchNotice? = nil
                if let notice = store.externalTaskPatches[task.id],
                   notice.updatedAt != baseUpdatedAt {
                    let normalizedExternal = Self.normalizedFieldGroups(notice.changedFields)
                    let normalizedLocal = Self.normalizedFieldGroups(Set(fields.keys))
                    if !baseUpdatedAt.isEmpty,
                       notice.previousUpdatedAt == baseUpdatedAt,
                       normalizedExternal.isDisjoint(with: normalizedLocal) {
                        rebasedExpectedAt = notice.updatedAt
                        rebasedNotice = notice
                    } else {
                        return
                    }
                }
                if !saving && store.taskConflict(for: task.id) == nil {
                    let expectedAt = rebasedExpectedAt ?? (baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt)
                    var snapshot = currentDraftSnapshot(baseUpdatedAtOverride: expectedAt)
                    if let notice = rebasedNotice,
                       let existing = store.latestTaskDraft(taskId: task.id),
                       existing.baseUpdatedAt == notice.updatedAt {
                        applyExternalFields(from: existing, changedFields: notice.changedFields, to: &snapshot)
                    }
                    lastDraftSavedAt = snapshot.savedAt
                    store.saveTaskDraft(snapshot, immediate: true)
                    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanTitle.isEmpty && !fields.isEmpty {
                        store.flushDetachedTaskEdit(
                            taskId: baseline.id,
                            baseline: baseline,
                            fields: fields,
                            expectedUpdatedAt: expectedAt,
                            snapshotSavedAt: snapshot.savedAt
                        )
                    }
                } else if saving,
                          let existing = store.latestTaskDraft(taskId: task.id),
                          existing.savedAt == lastDraftSavedAt {
                    // Flush existing draft to disk without changing `savedAt` so in-flight `saveChanges` can match & clear cleanly.
                    store.saveTaskDraft(existing, immediate: true)
                } else {
                    let expectedAt = rebasedExpectedAt ?? (baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt)
                    var snapshot = currentDraftSnapshot(baseUpdatedAtOverride: expectedAt)
                    if let notice = rebasedNotice,
                       let existing = store.latestTaskDraft(taskId: task.id),
                       existing.baseUpdatedAt == notice.updatedAt {
                        applyExternalFields(from: existing, changedFields: notice.changedFields, to: &snapshot)
                    }
                    lastDraftSavedAt = snapshot.savedAt
                    store.saveTaskDraft(snapshot, immediate: true)
                }
            }
        }
    }

    private var canShowAIDraftCard: Bool {
        delegable
            && (task.status == .todo || task.status == .doing)
            && status != .canceled
            && task.habitId == nil
            && task.calendarKey == nil
    }

    @ViewBuilder
    private var aiProposalsSection: some View {
        let decomposeAction = agentProposals.decomposeAction
        let showDraft = canShowAIDraftCard
        if decomposeAction != nil || showDraft {
            VStack(alignment: .leading, spacing: 10) {
                if let decomposeAction {
                    decomposeProposalCard(decomposeAction)
                }
                if showDraft {
                    draftProposalCard
                }
            }
        }
    }

    private func decomposeProposalCard(_ action: AgentAction) -> some View {
        let proposedSubtasks = action.payload?.subtasks ?? []
        let deferCount = action.payload?.deferCount
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lightbulb")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(deferCount.map { "已顺延 \($0) 次 · AI 建议拆解为子任务" } ?? "AI 建议将该任务拆解为子任务")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
            }

            if !proposedSubtasks.isEmpty {
                proposedSubtasksList(proposedSubtasks)
            } else if let summary = action.payloadSummary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
            }

            HStack(spacing: 8) {
                Button {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    Task { await settleProposal(action, feedback: "accepted") }
                } label: {
                    HStack(spacing: 5) {
                        if aiActionBusy {
                            ProgressView().controlSize(.mini).tint(Theme.onAccent)
                        }
                        Text("采纳并生成子任务")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .disabled(aiActionBusy || saving)

                Button("忽略") {
                    Task { await settleProposal(action, feedback: "dismissed") }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(aiActionBusy)

                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(12)
        .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var draftProposalCard: some View {
        let draftAction = agentProposals.draftAction
        let draftText = draftAction?.payload?.draft?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let proposedSubtasks = draftAction?.payload?.subtasks ?? []
        if let draftAction, (!draftText.isEmpty || !proposedSubtasks.isEmpty) {
            let acceptLabel = draftText.isEmpty
                ? "采纳并生成子任务"
                : (!proposedSubtasks.isEmpty ? "采纳计划与子任务" : "采纳到备注")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("AI 起草的执行计划")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                }

                if !draftText.isEmpty {
                    Text(draftText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if !proposedSubtasks.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("建议子任务")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                        proposedSubtasksList(proposedSubtasks)
                    }
                    .padding(.top, draftText.isEmpty ? 0 : 2)
                }

                HStack(spacing: 8) {
                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        Task { await settleProposal(draftAction, feedback: "accepted") }
                    } label: {
                        HStack(spacing: 5) {
                            if aiActionBusy {
                                ProgressView().controlSize(.mini).tint(Theme.onAccent)
                            }
                            Text(acceptLabel)
                        }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(aiActionBusy || saving)

                    Button("忽略") {
                        Task { await settleProposal(draftAction, feedback: "dismissed") }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(aiActionBusy)

                    Spacer()
                }
                .padding(.top, 2)
            }
            .padding(12)
            .background(Theme.selected.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if agentProposals.draftStatus == "queued" && draftPollTimedOut {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.warning)
                    Text("起草耗时较长，可点击刷新状态或重新起草")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                HStack(spacing: 8) {
                    Button("刷新状态") {
                        Task { await refreshAgentProposals() }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(aiActionBusy || saving)

                    Button {
                        Task { await triggerDraftProposal() }
                    } label: {
                        HStack(spacing: 4) {
                            if aiActionBusy {
                                ProgressView().controlSize(.mini).tint(Theme.accent)
                            }
                            Text("重新起草")
                        }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(aiActionBusy || saving)

                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.warningSoft.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else if agentProposals.draftStatus == "queued" {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Theme.accent)
                Text("AI 正在起草执行计划…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text("完成后自动展示")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.selected.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            let isFailed = agentProposals.draftStatus == "failed"
            HStack(spacing: 8) {
                Image(systemName: isFailed ? "exclamationmark.circle" : "sparkles")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isFailed ? Theme.warning : Theme.accent)
                Text(isFailed ? "上次起草未完成，可重新尝试" : "AI 助手可起草执行计划")
                    .font(.system(size: 12.5))
                    .foregroundStyle(isFailed ? Theme.muted : Theme.ink)
                Spacer()
                Button {
                    Task { await triggerDraftProposal() }
                } label: {
                    HStack(spacing: 4) {
                        if aiActionBusy {
                            ProgressView().controlSize(.mini).tint(Theme.accent)
                        }
                        Text(isFailed ? "重新起草" : "起草计划")
                    }
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(aiActionBusy || saving)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .vitalSubtleSurface(cornerRadius: 10)
        }
    }

    private func proposedSubtasksList(_ items: [AgentSubtaskProposal]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 8) {
                    Text("\(index + 1). \(item.title)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let mins = item.estimateMinutes, mins > 0 {
                        Text("\(mins)m")
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.tertiary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.surfaceMuted, in: Capsule())
                    }
                }
            }
        }
    }

    private func refreshAgentProposals() async {
        guard !isDisappeared else { return }
        proposalsFetchNonce += 1
        let nonce = proposalsFetchNonce
        let next = await store.fetchTaskAgentProposals(task: currentServerTask)
        guard !Task.isCancelled, !isDisappeared, proposalsFetchNonce == nonce else { return }
        agentProposals = next
        if next.draftStatus == "queued" {
            draftPollTimedOut = false
            if draftPollTask == nil {
                startDraftPolling()
            }
        } else {
            draftPollTimedOut = false
            draftPollTask?.cancel()
            draftPollTask = nil
        }
    }

    private func startDraftPolling() {
        draftPollTask?.cancel()
        let pollId = UUID()
        draftPollToken = pollId
        draftPollTimedOut = false
        draftPollTask = Task {
            defer {
                if draftPollToken == pollId {
                    draftPollTask = nil
                }
            }
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled, !isDisappeared else { return }
                proposalsFetchNonce += 1
                let nonce = proposalsFetchNonce
                let next = await store.fetchTaskAgentProposals(task: currentServerTask)
                guard !Task.isCancelled, !isDisappeared, proposalsFetchNonce == nonce else { return }
                agentProposals = next
                if next.draftStatus != "queued" {
                    draftPollTimedOut = false
                    return
                }
            }
            if !Task.isCancelled && !isDisappeared && agentProposals.draftStatus == "queued" {
                draftPollTimedOut = true
            }
        }
    }

    private func triggerDraftProposal() async {
        guard !aiActionBusy, !isDisappeared else { return }
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        aiActionBusy = true
        defer { if !isDisappeared { aiActionBusy = false } }
        draftPollTimedOut = false
        autoSave.cancel()
        if dirty {
            await saveChanges(enforceVersion: true, silent: true, showErrorToast: true)
            guard !isDisappeared, !dirty, store.taskConflict(for: task.id) == nil else { return }
        }
        guard !isDisappeared,
              delegable,
              currentServerTask.delegable == true,
              store.taskConflict(for: task.id) == nil else { return }
        proposalsFetchNonce += 1
        if let trigger = await store.triggerTaskDraft(taskId: task.id) {
            guard !isDisappeared else { return }
            if trigger.status == "queued" {
                agentProposals.draftStatus = "queued"
                agentProposals.draftAction = nil
            } else if let action = trigger.action {
                agentProposals.draftStatus = trigger.status
                agentProposals.draftAction = action
            }
            await refreshAgentProposals()
        }
    }

    private func settleProposal(_ action: AgentAction, feedback: String) async {
        guard !aiActionBusy, !isDisappeared else { return }
        aiActionBusy = true
        defer { if !isDisappeared { aiActionBusy = false } }
        if feedback == "accepted" {
            VitalMarkdownEditorRegistry.commitActiveIME()
            NSApp.keyWindow?.makeFirstResponder(nil)
            autoSave.cancel()
            if dirty {
                await saveChanges(enforceVersion: true, silent: true, showErrorToast: true)
                guard !isDisappeared, !dirty, store.taskConflict(for: task.id) == nil else { return }
            }
            guard !isDisappeared, store.taskConflict(for: task.id) == nil else { return }
            let sentEditVersion = editVersion
            saving = true
            let fresh = await store.settleAgentAction(action, task: currentServerTask, feedback: feedback)
            guard !isDisappeared else { return }
            saving = false
            if let fresh, editVersion == sentEditVersion {
                store.clearTaskDraft(taskId: task.id)
                lastDraftSavedAt = nil
                loadFrom(fresh)
            }
        } else {
            _ = await store.settleAgentAction(action, task: currentServerTask, feedback: feedback)
            guard !isDisappeared else { return }
        }
        await refreshAgentProposals()
    }

    private func activeContextBadge(
        icon: String,
        text: String,
        tint: Color,
        bg: Color,
        onTap: (() -> Void)? = nil
    ) -> some View {
        Group {
            if let onTap {
                Button(action: onTap) {
                    activeContextBadgeLabel(icon: icon, text: text, tint: tint, bg: bg)
                }
                .buttonStyle(.plain)
            } else {
                activeContextBadgeLabel(icon: icon, text: text, tint: tint, bg: bg)
            }
        }
    }

    private func activeContextBadgeLabel(icon: String, text: String, tint: Color, bg: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(bg, in: Capsule())
    }

    private var tagPickerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择或新建标签")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.muted)

            if store.tags.isEmpty {
                Text("暂无标签，可在下方新建")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tertiary)
            } else {
                ScrollView {
                    VitalFlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(store.tags) { tag in
                            let on = selectedTagIds.contains(tag.id)
                            Button {
                                if on { selectedTagIds.remove(tag.id) } else { selectedTagIds.insert(tag.id) }
                                onFieldEdited()
                            } label: {
                                HStack(spacing: 4) {
                                    if on {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                    }
                                    Text("#\(tag.name)")
                                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                                }
                                .foregroundStyle(on ? Theme.accent : Theme.ink)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(on ? Theme.selected : Theme.surfaceSubtle, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }

            VitalDivider(style: .subtle, axis: .horizontal)

            HStack(spacing: 6) {
                VitalTextField(placeholder: "新标签名称…", text: $newTagName, fontSize: 12, onSubmit: createAndAttachTag)
                Button("添加") { createAndAttachTag() }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 268)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private func quickRescheduleInEditor(dayOffset: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = store.userTimeZone
        let targetDay = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: Date())) ?? Date()
        var comps = cal.dateComponents([.year, .month, .day], from: targetDay)
        if hasDueDate && !isAllDay {
            let timeComps = cal.dateComponents([.hour, .minute], from: dueDate)
            comps.hour = timeComps.hour ?? 9
            comps.minute = timeComps.minute ?? 0
        } else {
            isAllDay = true
            comps.hour = 9
            comps.minute = 0
        }
        if let updatedDue = cal.date(from: comps) {
            if hasDueDate && hasStartDate {
                if isAllDay {
                    let dayDelta = cal.dateComponents([.day], from: cal.startOfDay(for: dueDate), to: cal.startOfDay(for: updatedDue)).day ?? 0
                    if let shiftedStart = cal.date(byAdding: .day, value: dayDelta, to: startDate) {
                        startDate = shiftedStart
                    } else {
                        hasStartDate = false
                    }
                } else {
                    let delta = updatedDue.timeIntervalSince(dueDate)
                    startDate = startDate.addingTimeInterval(delta)
                }
            } else if !hasDueDate && hasStartDate {
                hasStartDate = false
            }
            dueDate = updatedDue
            hasDueDate = true
            onFieldEdited()
        }
    }

    private func metadataField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.muted)
            content()
        }
    }

    private func currentDraftSnapshot(baseUpdatedAtOverride: String? = nil) -> TaskDraft {
        let baseline = currentServerTask
        return TaskDraft(
            taskId: baseline.id,
            title: title,
            notes: notes,
            baseUpdatedAt: baseUpdatedAtOverride ?? (baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt),
            savedAt: Date(),
            status: status,
            priority: priority,
            pinned: pinned,
            delegable: delegable,
            isMilestone: isMilestone,
            estimateMinutes: estimateMinutes,
            listId: listId,
            outcomeId: outcomeId,
            tagIds: Array(selectedTagIds),
            dueAtISO: hasDueDate ? (isAllDay ? VitalDate.ymd(dueDate, timeZone: store.userTimeZone) : VitalDate.formatISO(dueDate)) : "",
            startAtISO: hasStartDate ? VitalDate.formatISO(startDate) : "",
            isAllDay: isAllDay,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            reminderAtISO: reminderMode == "custom" ? VitalDate.formatISO(customReminderDate) : nil,
            recurrenceKind: recurrenceKind
        )
    }

    private func loadFrom(_ source: VitalTask) {
        hydrationToken += 1
        let token = hydrationToken
        isHydrating = true
        if let draft = store.latestTaskDraft(taskId: source.id) {
            baseUpdatedAt = draft.baseUpdatedAt
            lastDraftSavedAt = draft.savedAt
            title = draft.title
            notes = draft.notes
            status = draft.status ?? (source.status == .done ? .todo : source.status)
            priority = draft.priority ?? source.priority
            pinned = draft.pinned ?? source.pinned
            delegable = draft.delegable ?? (source.delegable ?? false)
            isMilestone = draft.isMilestone ?? (source.isMilestone ?? false)
            estimateMinutes = draft.estimateMinutes ?? (source.estimateMinutes ?? 0)
            listId = draft.listId ?? source.listId
            outcomeId = draft.outcomeId ?? (source.outcomeId ?? "")
            selectedTagIds = Set(draft.tagIds ?? source.tagIds)
            isAllDay = draft.isAllDay ?? source.isAllDay
            reminderMode = draft.reminderMode ?? (source.reminderMode ?? "none")
            reminderOffsetMinutes = draft.reminderOffsetMinutes ?? (source.reminderOffsetMinutes ?? 15)
            customReminderDate = VitalDate.parseISO(draft.reminderAtISO) ?? VitalDate.parseISO(source.reminderAt) ?? Date()
            let defaultRecurrence = source.recurrenceKind ?? (source.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
            recurrenceKind = draft.recurrenceKind ?? defaultRecurrence
            if let dueRaw = draft.dueAtISO {
                if dueRaw.isEmpty {
                    hasDueDate = false
                } else if let d = VitalDate.parseISO(dueRaw) ?? VitalDate.parseYMD(dueRaw, timeZone: store.userTimeZone) {
                    hasDueDate = true
                    dueDate = d
                }
            } else if let d = VitalDate.parseISO(source.dueAt) {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
            }
            if let startRaw = draft.startAtISO {
                if startRaw.isEmpty {
                    hasStartDate = false
                } else if let sd = VitalDate.parseISO(startRaw) {
                    hasStartDate = true
                    startDate = sd
                }
            } else if let sd = VitalDate.parseISO(source.startAt) {
                hasStartDate = true
                startDate = sd
            } else {
                hasStartDate = false
            }
            recoveredDraft = true
            dirty = true
        } else {
            baseUpdatedAt = source.updatedAt
            lastDraftSavedAt = nil
            title = source.title
            notes = source.notes
            status = source.status == .done ? .todo : source.status
            priority = source.priority
            pinned = source.pinned
            delegable = source.delegable ?? false
            isMilestone = source.isMilestone ?? false
            estimateMinutes = source.estimateMinutes ?? 0
            listId = source.listId
            outcomeId = source.outcomeId ?? ""
            selectedTagIds = Set(source.tagIds)
            isAllDay = source.isAllDay
            if let d = VitalDate.parseISO(source.dueAt) {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
                dueDate = Date()
            }
            if let sd = VitalDate.parseISO(source.startAt) {
                hasStartDate = true
                startDate = sd
            } else {
                hasStartDate = false
                startDate = Date()
            }
            reminderMode = source.reminderMode ?? "none"
            reminderOffsetMinutes = source.reminderOffsetMinutes ?? 15
            customReminderDate = VitalDate.parseISO(source.reminderAt) ?? dueDate.addingTimeInterval(-900)
            recurrenceKind = source.recurrenceKind ?? (source.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
            recoveredDraft = false
            dirty = false
        }
        let existingPatchNonce = store.externalTaskPatches[source.id]?.nonce
        DispatchQueue.main.async {
            if hydrationToken == token {
                isHydrating = false
                if let existingPatchNonce {
                    store.consumeExternalTaskPatch(taskId: source.id, nonce: existingPatchNonce)
                }
            }
        }
    }

    private func onFieldEdited() {
        guard !isHydrating, store.sessionGeneration == editingSession else { return }
        editVersion += 1
        dirty = true
        let snap = currentDraftSnapshot()
        lastDraftSavedAt = snap.savedAt
        store.saveTaskDraft(snap, immediate: false)
        scheduleAutoSave()
    }

    private func scheduleAutoSave(delayNs: UInt64 = 1_500_000_000) {
        autoSave.schedule(after: delayNs) {
            guard store.sessionGeneration == editingSession, !isDisappeared, dirty, !saving, store.taskConflict(for: task.id) == nil,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await saveChanges(enforceVersion: true, silent: true)
        }
    }

    /// Computes ONLY the fields that actually differ from `currentServerTask` so concurrent edits on unrelated fields
    /// and sequential self-saves never diff against a stale SwiftUI value snapshot.
    private func buildDiffFields() -> [String: Any] {
        let input = TaskEditorDiffInput(
            title: title,
            notes: notes,
            status: status,
            priority: priority,
            pinned: pinned,
            delegable: delegable,
            isMilestone: isMilestone,
            estimateMinutes: estimateMinutes,
            listId: listId,
            outcomeId: outcomeId,
            selectedTagIds: selectedTagIds,
            hasDueDate: hasDueDate,
            dueDate: dueDate,
            hasStartDate: hasStartDate,
            startDate: startDate,
            isAllDay: isAllDay,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            customReminderDate: customReminderDate,
            recurrenceKind: recurrenceKind
        )
        return TaskDiffBuilder.diffFields(from: input, against: currentServerTask, timeZone: store.userTimeZone)
    }

    private static func normalizedFieldGroups(_ keys: Set<String>) -> Set<String> {
        var result = Set<String>()
        result.reserveCapacity(keys.count)
        for key in keys {
            switch key {
            case "dueYmd": result.insert("dueAt")
            case "recurrenceKind": result.insert("recurrence")
            default: result.insert(key)
            }
        }
        return result
    }

    private func applyExternalFields(from existing: TaskDraft, changedFields: Set<String>, to snapshot: inout TaskDraft) {
        if changedFields.contains("listId") { snapshot.listId = existing.listId }
        if changedFields.contains("pinned") { snapshot.pinned = existing.pinned }
        if changedFields.contains("priority") { snapshot.priority = existing.priority }
        if changedFields.contains("status") { snapshot.status = existing.status }
        if changedFields.contains("dueAt") || changedFields.contains("dueYmd") { snapshot.dueAtISO = existing.dueAtISO }
        if changedFields.contains("startAt") { snapshot.startAtISO = existing.startAtISO }
        if changedFields.contains("isAllDay") { snapshot.isAllDay = existing.isAllDay }
        if changedFields.contains("reminderMode") { snapshot.reminderMode = existing.reminderMode }
        if changedFields.contains("reminderOffsetMinutes") { snapshot.reminderOffsetMinutes = existing.reminderOffsetMinutes }
        if changedFields.contains("reminderAt") || changedFields.contains("reminderMode") {
            snapshot.reminderAtISO = existing.reminderAtISO
        }
        if changedFields.contains("recurrenceKind") || changedFields.contains("recurrence") {
            snapshot.recurrenceKind = existing.recurrenceKind
        }
    }

    private func syncUnmodifiedFields(from updated: VitalTask, excluding sentKeys: Set<String>) {
        hydrationToken += 1
        let token = hydrationToken
        isHydrating = true
        if !sentKeys.contains("title") { title = updated.title }
        if !sentKeys.contains("notes") { notes = updated.notes }
        if !sentKeys.contains("status") { status = updated.status == .done ? .todo : updated.status }
        if !sentKeys.contains("priority") { priority = updated.priority }
        if !sentKeys.contains("pinned") { pinned = updated.pinned }
        if !sentKeys.contains("delegable") { delegable = updated.delegable ?? false }
        if !sentKeys.contains("isMilestone") { isMilestone = updated.isMilestone ?? false }
        if !sentKeys.contains("estimateMinutes") { estimateMinutes = updated.estimateMinutes ?? 0 }
        if !sentKeys.contains("listId") { listId = updated.listId }
        if !sentKeys.contains("outcomeId") { outcomeId = updated.outcomeId ?? "" }
        if !sentKeys.contains("tagIds") { selectedTagIds = Set(updated.tagIds) }
        if !sentKeys.contains("isAllDay") { isAllDay = updated.isAllDay }
        if !sentKeys.contains("dueAt") && !sentKeys.contains("dueYmd") {
            if let d = VitalDate.parseISO(updated.dueAt) {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
                dueDate = Date()
            }
        }
        if !sentKeys.contains("startAt") {
            if let sd = VitalDate.parseISO(updated.startAt) {
                hasStartDate = true
                startDate = sd
            } else {
                hasStartDate = false
                startDate = Date()
            }
        }
        if !sentKeys.contains("reminderMode") { reminderMode = updated.reminderMode ?? "none" }
        if !sentKeys.contains("reminderOffsetMinutes") { reminderOffsetMinutes = updated.reminderOffsetMinutes ?? 15 }
        if !sentKeys.contains("reminderAt") {
            customReminderDate = VitalDate.parseISO(updated.reminderAt) ?? dueDate.addingTimeInterval(-900)
        }
        if !sentKeys.contains("recurrenceKind") && !sentKeys.contains("recurrence") {
            recurrenceKind = updated.recurrenceKind ?? (updated.recurrence != nil ? TaskScheduleState.customRecurrenceSentinel : "")
        }
        DispatchQueue.main.async {
            if hydrationToken == token {
                isHydrating = false
            }
        }
    }

    private func createAndAttachTag() {
        let name = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        newTagName = ""
        Task {
            if let created = await store.createTag(name: name) {
                selectedTagIds.insert(created.id)
                onFieldEdited()
            }
        }
    }

    private func openLinkedEntity(kind: String, id: String) {
        if kind == "task" {
            if let onSelectTask {
                onSelectTask(id)
            } else {
                store.openFromNotificationURL("/todos?task=\(id)")
            }
        } else if kind == "inbox" {
            store.openFromNotificationURL("/inbox/\(id)")
        }
    }

    private func toggleCompletionFromEditor() async {
        guard !isDisappeared else { return }
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        autoSave.cancel()
        if dirty {
            await saveChanges(enforceVersion: true, silent: true, showErrorToast: true)
            guard !isDisappeared, !dirty, store.taskConflict(for: task.id) == nil else { return }
        }
        saving = true
        let target = currentServerTask
        await store.toggleTaskCompletion(target)
        guard !isDisappeared else { return }
        saving = false
        // Reload entire server state (including rolled-forward `dueDate`/`startDate` on recurring tasks!).
        if let fresh = store.cachedTask(id: task.id) {
            loadFrom(fresh)
        }
    }

    private func saveChanges(enforceVersion: Bool, silent: Bool, showErrorToast: Bool? = nil) async {
        guard store.sessionGeneration == editingSession else { return }
        if !silent {
            VitalMarkdownEditorRegistry.commitActiveIME()
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        if saving {
            if pendingSaveAfterInFlight {
                pendingSaveEnforceVersion = pendingSaveEnforceVersion && enforceVersion
                pendingSaveSilent = pendingSaveSilent && silent
                if showErrorToast == true {
                    pendingSaveShowErrorToast = true
                } else if pendingSaveShowErrorToast == nil {
                    pendingSaveShowErrorToast = showErrorToast
                }
            } else {
                pendingSaveAfterInFlight = true
                pendingSaveEnforceVersion = enforceVersion
                pendingSaveSilent = silent
                pendingSaveShowErrorToast = showErrorToast
            }
            return
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            if showErrorToast ?? !silent { store.showToast("任务标题不能为空", isError: true) }
            return
        }
        autoSave.cancel()
        let baseline = currentServerTask
        let fields = buildDiffFields()
        guard !fields.isEmpty else {
            let wasDirty = dirty
            let savedAtBefore = lastDraftSavedAt
            dirty = false
            recoveredDraft = false
            lastDraftSavedAt = nil
            if savedAtBefore == nil || store.latestTaskDraft(taskId: baseline.id)?.savedAt == savedAtBefore {
                store.clearTaskDraft(taskId: baseline.id)
            }
            if wasDirty && !silent {
                store.showToast("任务已保存")
            }
            return
        }
        let sentVersion = editVersion
        let savedAtBefore = lastDraftSavedAt
        saving = true
        let updated = await store.updateTask(
            baseline,
            fields: fields,
            enforceVersion: enforceVersion,
            expectedUpdatedAt: baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt,
            silentToast: silent,
            showErrorToast: showErrorToast,
            draftMode: .preserveEditorManaged,
            keepSelectedInPlace: !isDrawer
        )
        guard store.sessionGeneration == editingSession else { return }

        if isDisappeared {
            if let updated {
                if editVersion == sentVersion && !pendingSaveAfterInFlight {
                    if savedAtBefore == nil || store.latestTaskDraft(taskId: baseline.id)?.savedAt == savedAtBefore {
                        store.clearTaskDraft(taskId: baseline.id)
                    }
                } else if store.latestTaskDraft(taskId: baseline.id)?.savedAt == lastDraftSavedAt,
                          store.taskConflict(for: baseline.id) == nil {
                    let remainingFields = buildDiffFields()
                    if !cleanTitle.isEmpty && !remainingFields.isEmpty {
                        let rebasedSnap = currentDraftSnapshot(baseUpdatedAtOverride: updated.updatedAt)
                        store.saveTaskDraft(rebasedSnap, immediate: true)
                        store.flushDetachedTaskEdit(
                            taskId: baseline.id,
                            baseline: updated,
                            fields: remainingFields,
                            expectedUpdatedAt: updated.updatedAt,
                            snapshotSavedAt: rebasedSnap.savedAt
                        )
                    }
                }
            }
            return
        }

        saving = false

        if let updated {
            baseUpdatedAt = updated.updatedAt
            if editVersion == sentVersion && !pendingSaveAfterInFlight {
                // Do NOT call `loadFrom` on regular self-save — avoids flipping `isHydrating` and swallowing rapid typing.
                dirty = false
                recoveredDraft = false
                lastDraftSavedAt = nil
                if savedAtBefore == nil || store.latestTaskDraft(taskId: baseline.id)?.savedAt == savedAtBefore {
                    store.clearTaskDraft(taskId: baseline.id)
                }
                // On force-override save, pull back any remote fields we didn't overwrite so future edits won't clobber them.
                if !enforceVersion {
                    syncUnmodifiedFields(from: updated, excluding: Set(fields.keys))
                }
            } else {
                // Newer edits or an explicit follow-up save arrived while PATCH was in flight — preserve them & flush promptly!
                let runImmediately = pendingSaveAfterInFlight
                let nextEnforceVersion = pendingSaveEnforceVersion
                let nextSilent = pendingSaveSilent
                let nextShowErrorToast = pendingSaveShowErrorToast
                pendingSaveAfterInFlight = false
                pendingSaveEnforceVersion = true
                pendingSaveSilent = true
                pendingSaveShowErrorToast = nil
                let snap = currentDraftSnapshot()
                lastDraftSavedAt = snap.savedAt
                store.saveTaskDraft(snap, immediate: false)
                if runImmediately && (store.taskConflict(for: task.id) == nil || !nextEnforceVersion) {
                    await saveChanges(enforceVersion: nextEnforceVersion, silent: nextSilent, showErrorToast: nextShowErrorToast)
                } else {
                    scheduleAutoSave(delayNs: 900_000_000)
                }
            }
        } else {
            let runForceOverride = pendingSaveAfterInFlight && !pendingSaveEnforceVersion
            let nextSilent = pendingSaveSilent
            let nextShowErrorToast = pendingSaveShowErrorToast
            pendingSaveAfterInFlight = false
            pendingSaveEnforceVersion = true
            pendingSaveSilent = true
            pendingSaveShowErrorToast = nil
            if runForceOverride {
                await saveChanges(enforceVersion: false, silent: nextSilent, showErrorToast: nextShowErrorToast)
            }
        }
    }
}

private struct TaskLinkedEntitiesChipsView: View {
    let notes: String
    let store: VitalStore
    let onOpenEntity: (String, String) -> Void

    @State private var linkedEntities: [VitalWikiLinkResolver.EntityReference] = []

    var body: some View {
        Group {
            if !linkedEntities.isEmpty {
                VitalFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(linkedEntities, id: \.key) { ref in
                        let chip = store.resolvedEntityChip(kind: ref.kind, id: ref.id)
                        let resolvedTitle: String = {
                            if let title = chip?.title, !title.isEmpty {
                                return title
                            }
                            return "\(ref.kind == "task" ? "任务" : "收集") #\(ref.id.prefix(8))"
                        }()
                        let icon: String = {
                            if ref.kind == "task" {
                                return chip?.isDone == true ? "checkmark.circle.fill" : "circle"
                            }
                            return "doc.text"
                        }()
                        Button {
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            onOpenEntity(ref.kind, ref.id)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: icon)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                Text(resolvedTitle)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.selected, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(ref.kind == "task" ? "打开关联任务" : "打开关联收集条目")
                    }
                }
                .padding(.top, 2)
            }
        }
        .task(id: notes) {
            if !notes.contains("[[") {
                if !linkedEntities.isEmpty {
                    linkedEntities = []
                }
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let extracted = VitalWikiLinkResolver.extractEntities(from: notes)
            if extracted != linkedEntities {
                linkedEntities = extracted
                if !extracted.isEmpty {
                    store.hydrateEntityTitles(for: extracted.map { (kind: $0.kind, id: $0.id) })
                }
            }
        }
    }
}

private struct TaskSubtasksSection: View {
    let task: VitalTask
    let store: VitalStore
    let isCalendarMirror: Bool
    let onSelectTask: ((String) -> Void)?

    @State private var newSubtaskTitle: String = ""

    private var subtasks: [VitalTask] {
        var map: [String: VitalTask] = [:]
        for item in store.tasks where item.parentId == task.id && item.deletedAt == nil {
            map[item.id] = item
        }
        for item in store.todayInspectorTasks.values where item.parentId == task.id && item.deletedAt == nil {
            if let existing = map[item.id] {
                if item.updatedAt >= existing.updatedAt { map[item.id] = item }
            } else {
                map[item.id] = item
            }
        }
        return map.values.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.createdAt < rhs.createdAt
        }
    }

    var body: some View {
        let canCreateSubtasks = !isCalendarMirror
        let currentSubtasks = subtasks
        if canCreateSubtasks || !currentSubtasks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("子任务")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                    if !currentSubtasks.isEmpty {
                        let doneCount = currentSubtasks.filter { $0.status == .done }.count
                        Text("\(doneCount)/\(currentSubtasks.count)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.selected, in: Capsule())
                    }
                    Spacer()
                }

                if !currentSubtasks.isEmpty {
                    VStack(spacing: 2) {
                        ForEach(currentSubtasks) { sub in
                            HStack(spacing: 8) {
                                Button {
                                    Task { await store.toggleTaskCompletion(sub) }
                                } label: {
                                    Image(systemName: sub.status == .done ? "checkmark.circle.fill" : (sub.status == .canceled ? "xmark.circle" : "circle"))
                                        .font(.system(size: 14))
                                        .foregroundStyle(sub.status == .done ? Theme.accent : (sub.status == .canceled ? Theme.tertiary : Theme.muted))
                                        .padding(.leading, 8)
                                        .padding(.vertical, 7)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    sub.status == .done
                                        ? "标记子任务「\(sub.title)」为未完成"
                                        : (sub.status == .canceled ? "重新打开子任务「\(sub.title)」" : "完成子任务「\(sub.title)」")
                                )
                                Button {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    if let onSelectTask {
                                        onSelectTask(sub.id)
                                    } else {
                                        store.selectTask(sub.id)
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(sub.title)
                                            .font(.system(size: 13))
                                            .strikethrough(sub.status == .done || sub.status == .canceled)
                                            .foregroundStyle((sub.status == .done || sub.status == .canceled) ? Theme.muted : Theme.ink)
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10))
                                            .foregroundStyle(Theme.tertiary)
                                    }
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    Task { await store.deleteTask(sub) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.tertiary)
                                        .padding(.trailing, 8)
                                        .padding(.vertical, 7)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("删除子任务")
                            }
                            .vitalHover(cornerRadius: 7)
                        }
                    }
                }

                if canCreateSubtasks {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.accent.opacity(0.85))
                        TextField("添加子任务…", text: $newSubtaskTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink)
                            .onSubmit { addSubtask() }
                        if !newSubtaskTitle.trimmingCharacters(in: .whitespaces).isEmpty {
                            Button("添加") { addSubtask() }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .vitalSubtleSurface(cornerRadius: 9)
                }
            }
            .padding(.top, 10)
        }
    }

    private func addSubtask() {
        guard task.parentId == nil && !isCalendarMirror else { return }
        let text = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        newSubtaskTitle = ""
        Task {
            _ = await store.createTaskQuick(title: text, listId: task.listId, parentId: task.id)
        }
    }
}
