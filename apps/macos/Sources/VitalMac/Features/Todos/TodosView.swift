import SwiftUI

struct TodosView: View {
    @ObservedObject var store: VitalStore
    @State private var newTaskTitle: String = ""
    @State private var filterText: String = ""
    @State private var sortByPriority: Bool = false
    @State private var showCompletedSection: Bool = false
    @State private var showNewListSheet: Bool = false
    @State private var newListName: String = ""
    @State private var renamingList: VitalList?
    @State private var renameListText: String = ""

    private struct GroupedTasks {
        let doing: [VitalTask]
        let overdue: [VitalTask]
        let regular: [VitalTask]
        let closed: [VitalTask]
        let isEmpty: Bool

        func visibleIds(isDoneList: Bool, showCompleted: Bool) -> [String] {
            var ids = (doing + overdue + regular).map(\.id)
            if isDoneList || showCompleted {
                ids.append(contentsOf: closed.map(\.id))
            }
            return ids
        }
    }

    private func computeGroupedTasks() -> GroupedTasks {
        let loadedIds = Set(store.tasks.map(\.id))
        var filtered = store.tasks.filter { $0.parentId == nil || !loadedIds.contains($0.parentId!) }
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            filtered = filtered.filter {
                $0.title.lowercased().contains(q) || $0.notes.lowercased().contains(q)
            }
        }
        if sortByPriority {
            // Vital server priority scale: 0 = 紧急 (highest) ... 3 = 普通 (lowest)
            filtered.sort { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                return lhs.sortOrder < rhs.sortOrder
            }
        }
        let now = Date()
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)

        var doing: [VitalTask] = []
        var overdue: [VitalTask] = []
        var regular: [VitalTask] = []
        var closed: [VitalTask] = []

        for t in filtered {
            switch t.status {
            case .doing:
                doing.append(t)
            case .todo:
                if let due = VitalDate.parseISO(t.dueAt),
                   (t.isAllDay ? (cal.startOfDay(for: due) < todayStart) : (due < now)) {
                    overdue.append(t)
                } else {
                    regular.append(t)
                }
            case .done, .canceled:
                closed.append(t)
            }
        }
        return GroupedTasks(
            doing: doing,
            overdue: overdue,
            regular: regular,
            closed: closed,
            isEmpty: filtered.isEmpty
        )
    }

    private var selectedTask: VitalTask? {
        guard let id = store.selectedTaskId else { return nil }
        return store.tasks.first(where: { $0.id == id })
    }

    private var selectedListTitle: String {
        if let smart = SmartListId(rawValue: store.selectedListId) {
            return smart.title
        }
        return store.lists.first(where: { $0.id == store.selectedListId })?.name ?? "待办"
    }

    var body: some View {
        HStack(spacing: 0) {
            listsSidebar
                .frame(width: 176)
                .background(Theme.surface)

            Divider().overlay(Theme.hairline)

            taskListColumn
                .frame(minWidth: 248, idealWidth: 286, maxWidth: 320)
                .background(Theme.canvas)

            Divider().overlay(Theme.hairline)

            taskDetailColumn
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)
        }
        .sheet(isPresented: $showNewListSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("新建清单")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.ink)
                VitalTextField(placeholder: "输入清单名称", text: $newListName, onSubmit: commitNewList)
                HStack {
                    Spacer()
                    Button("取消") { showNewListSheet = false }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("创建") { commitNewList() }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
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
                VitalTextField(placeholder: "清单名称", text: $renameListText) {
                    let name = renameListText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    renamingList = nil
                    Task { await store.renameList(id: list.id, name: name) }
                }
                HStack {
                    Spacer()
                    Button("取消") { renamingList = nil }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("保存") {
                        let name = renameListText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        renamingList = nil
                        Task { await store.renameList(id: list.id, name: name) }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(renameListText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 320)
            .background(Theme.surface)
            .tint(Theme.accent)
        }
    }

    /// Server forbids PATCH containing both `recurrence` and `recurrenceKind` in the same payload.
    static func clearDueFields(for task: VitalTask) -> [String: Any] {
        var fields: [String: Any] = [
            "dueAt": NSNull(),
            "reminderMode": "none",
            "reminderOffsetMinutes": NSNull(),
        ]
        if task.recurrenceKind != nil {
            fields["recurrenceKind"] = NSNull()
        } else if task.recurrence != nil {
            fields["recurrence"] = NSNull()
        }
        return fields
    }

    private func commitNewList() {
        let name = newListName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        newListName = ""
        showNewListSheet = false
        Task { await store.createList(name: name) }
    }

    private var listsSidebar: some View {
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
                        showNewListSheet = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                    }
                    .buttonStyle(.plain)
                    .help("新建清单")
                }
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 4)

                let topLists = store.lists.filter { $0.parentId == nil }
                ForEach(topLists) { list in
                    userListRow(list, indent: 0)
                    let children = store.lists.filter { $0.parentId == list.id }
                    ForEach(children) { child in
                        userListRow(child, indent: 14)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 16)
        }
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
                Button("重命名") {
                    renameListText = list.name
                    renamingList = list
                }
                Button("删除清单", role: .destructive) {
                    Task { await store.deleteList(id: list.id) }
                }
            }
        }
    }

    private func listRowButton(id: String, title: String, icon: String, count: Int?, indent: CGFloat = 0) -> some View {
        let active = store.selectedListId == id
        return Button {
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
            .background(active ? Theme.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var taskListColumn: some View {
        let groups = computeGroupedTasks()
        let visibleOrder = groups.visibleIds(
            isDoneList: store.selectedListId == SmartListId.done.rawValue,
            showCompleted: showCompletedSection
        )

        return VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack {
                    Text(selectedListTitle)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Button {
                        sortByPriority.toggle()
                    } label: {
                        Label(sortByPriority ? "按优先级" : "默认排序", systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 11.5))
                            .foregroundStyle(sortByPriority ? Theme.accent : Theme.muted)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(Theme.accent)
                    TextField("在当前清单新建任务…", text: $newTaskTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .onSubmit {
                            let text = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !text.isEmpty else { return }
                            newTaskTitle = ""
                            Task {
                                _ = await store.createTaskQuick(
                                    title: text,
                                    listId: store.selectedListId,
                                    dueYmd: store.selectedListId == SmartListId.today.rawValue ? VitalDate.ymd() : nil
                                )
                            }
                        }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                    TextField("筛选当前清单…（↑↓ 切换，Space 完成）", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !filterText.isEmpty {
                        Button { filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Theme.surfaceMuted.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .padding(14)

            Divider().overlay(Theme.hairline)

            if store.loadingTasks && store.tasks.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if groups.isEmpty {
                Spacer()
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 28))
                        .foregroundStyle(Theme.tertiary)
                    Text("当前清单没有任务")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            if !groups.doing.isEmpty {
                                groupSection(title: "进行中", color: Theme.accent, items: groups.doing)
                            }
                            if !groups.overdue.isEmpty {
                                groupSection(title: "已逾期", color: Theme.danger, items: groups.overdue)
                            }
                            if !groups.regular.isEmpty {
                                let title = (groups.doing.isEmpty && groups.overdue.isEmpty) ? nil : "待办"
                                groupSection(title: title, color: Theme.muted, items: groups.regular)
                            }
                            if !groups.closed.isEmpty {
                                if store.selectedListId == SmartListId.done.rawValue {
                                    groupSection(title: nil, color: Theme.muted, items: groups.closed)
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
                                        .padding(.horizontal, 4)
                                        .padding(.top, 8)
                                    }
                                    .buttonStyle(.plain)

                                    if showCompletedSection {
                                        ForEach(groups.closed) { task in
                                            taskRow(task)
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
                        .padding(10)
                    }
                    .onChange(of: store.selectedTaskId) { _, nextId in
                        if let nextId {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                proxy.scrollTo(nextId, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { store.visibleOrderedTaskIds = visibleOrder }
        .onChange(of: visibleOrder) { _, next in store.visibleOrderedTaskIds = next }
    }

    @ViewBuilder
    private func groupSection(title: String?, color: Color, items: [VitalTask]) -> some View {
        if let title {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(color)
                Text("\(items.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(color.opacity(0.85))
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)
        }
        ForEach(items) { task in
            taskRow(task)
        }
    }

    private func taskRow(_ task: VitalTask) -> some View {
        let selected = store.selectedTaskId == task.id
        let hasDraft = store.taskDrafts[task.id] != nil
        return HStack(alignment: .top, spacing: 10) {
            Button {
                Task { await store.toggleTaskCompletion(task) }
            } label: {
                Image(systemName: task.status == .done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(task.status == .done ? Theme.accent : Theme.priorityColor(task.priority))
                    .padding(.top, 1)
            }
            .buttonStyle(.plain)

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
                        .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                        .strikethrough(task.status == .done)
                        .foregroundStyle(task.status == .done ? Theme.muted : Theme.ink)
                        .lineLimit(2)
                    if hasDraft {
                        Text("草稿")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.warning)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.warningSoft, in: Capsule())
                    }
                }

                HStack(spacing: 8) {
                    if let due = VitalDate.relativeDueLabel(dueAt: task.dueAt, isAllDay: task.isAllDay) {
                        Text(due.text)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(due.overdue && task.status != .done ? Theme.danger : Theme.muted)
                    }
                    if let mins = task.estimateMinutes, mins > 0 {
                        Text("\(mins)m")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(Theme.tertiary)
                    }
                    if Theme.isElevatedPriority(task.priority) {
                        Text(Theme.priorityLabel(task.priority))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.priorityColor(task.priority))
                    }
                }
            }
            Spacer()
        }
        .id(task.id)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(selected ? Theme.selected : Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Theme.accent.opacity(0.35) : Theme.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            NSApp.keyWindow?.makeFirstResponder(nil)
            store.selectedTaskId = task.id
            store.taskConflictMessage = nil
        }
        .contextMenu {
            Button(task.status == .done ? "标记为未完成" : "标记为完成") {
                Task { await store.toggleTaskCompletion(task) }
            }
            if task.parentId == nil {
                Button(task.pinned ? "取消置顶" : "置顶任务") {
                    Task { _ = await store.updateTask(task, fields: ["pinned": !task.pinned]) }
                }
            }
            Menu("改期") {
                Button("今天") {
                    Task { _ = await store.updateTask(task, fields: ["dueYmd": VitalDate.ymd(), "isAllDay": true]) }
                }
                Button("明天") {
                    let tmr = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                    Task { _ = await store.updateTask(task, fields: ["dueYmd": VitalDate.ymd(tmr), "isAllDay": true]) }
                }
                Button("清除日期") {
                    let clearFields = Self.clearDueFields(for: task)
                    Task { _ = await store.updateTask(task, fields: clearFields) }
                }
            }
            Menu("优先级") {
                ForEach([0, 1, 2, 3], id: \.self) { p in
                    Button(Theme.priorityLabel(p)) {
                        Task { _ = await store.updateTask(task, fields: ["priority": p]) }
                    }
                }
            }
            Divider()
            Button("删除任务", role: .destructive) {
                Task { await store.deleteTask(task) }
            }
        }
    }

    @ViewBuilder
    private var taskDetailColumn: some View {
        if let task = selectedTask {
            TaskDetailEditor(task: task, store: store)
                .id(task.id)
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

private struct TaskDetailEditor: View {
    let task: VitalTask
    @ObservedObject var store: VitalStore

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var status: TaskStatus = .todo
    @State private var priority: Int = Theme.defaultTaskPriority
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
    @State private var recurrenceKind: String = ""
    @State private var outcomeId: String = ""
    @State private var listId: String = ""
    @State private var selectedTagIds: Set<String> = []
    @State private var baseUpdatedAt: String = ""
    @State private var saving: Bool = false
    @State private var dirty: Bool = false
    @State private var recoveredDraft: Bool = false
    @State private var isHydrating: Bool = true
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var newSubtaskTitle: String = ""
    @State private var showNewTagInput: Bool = false
    @State private var newTagName: String = ""

    private var subtasks: [VitalTask] {
        store.tasks.filter { $0.parentId == task.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    Task { await toggleCompletionFromEditor() }
                } label: {
                    Label(task.status == .done ? "已完成" : "完成任务", systemImage: task.status == .done ? "checkmark.circle.fill" : "circle")
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .disabled(saving)

                if recoveredDraft {
                    Text("已恢复本机草稿")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.warning)
                } else if saving {
                    Text("自动保存中…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.accent)
                } else if dirty {
                    Text("有未保存修改")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                }

                Spacer()

                Button {
                    Task { await saveChanges(enforceVersion: true, silent: false) }
                } label: {
                    if saving {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Text("保存 (⌘↵)")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("删除") {
                    Task { await store.deleteTask(task) }
                }
                .buttonStyle(VitalDangerButtonStyle(compact: true))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            if let conflict = store.taskConflictMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text("版本冲突：\(conflict)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.danger)
                    Spacer()
                    Button("拉取最新") {
                        Task {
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

            Divider().overlay(Theme.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("任务标题", text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .onChange(of: title) { _, _ in onFieldEdited() }

                    // Metadata grid (Mineral Garden custom controls, 0 Aqua blue/grey widgets)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            metadataField("状态") {
                                if task.status == .done {
                                    HStack(spacing: 6) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.accent)
                                        Text("已完成（点击左上角按钮可重新打开）")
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
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("优先级") {
                                VitalSegmentedControl(
                                    options: [
                                        VitalSegmentedOption(value: 3, label: "普通"),
                                        VitalSegmentedOption(value: 2, label: "中", tint: Theme.accent),
                                        VitalSegmentedOption(value: 1, label: "高", tint: Theme.warning),
                                        VitalSegmentedOption(value: 0, label: "紧急", tint: Theme.danger),
                                    ],
                                    selection: $priority
                                )
                                .onChange(of: priority) { _, _ in onFieldEdited() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 12) {
                            metadataField("所属清单") {
                                VitalDropdown(
                                    options: store.lists.map { VitalMenuOption(value: $0.id, label: $0.name, icon: $0.kind == "inbox" ? "tray" : "list.bullet") },
                                    selection: $listId,
                                    placeholder: "选择清单",
                                    leadingIcon: "tray",
                                    disabled: task.parentId != nil
                                )
                                .onChange(of: listId) { _, _ in onFieldEdited() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("关联线程") {
                                VitalDropdown(
                                    options: [VitalMenuOption(value: "", label: "无")]
                                        + store.outcomes.map { VitalMenuOption(value: $0.id, label: $0.name, icon: "point.3.connected.trianglepath.dotted") },
                                    selection: $outcomeId,
                                    placeholder: "无",
                                    leadingIcon: "point.3.connected.trianglepath.dotted"
                                )
                                .onChange(of: outcomeId) { _, next in
                                    if next.isEmpty && isMilestone { isMilestone = false }
                                    onFieldEdited()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 12) {
                            metadataField("截止日期") {
                                VitalDateField(
                                    placeholder: "添加截止日期",
                                    date: $dueDate,
                                    isAllDay: isAllDay,
                                    isSet: hasDueDate,
                                    onEnable: {
                                        hasDueDate = true
                                    },
                                    onClear: {
                                        hasDueDate = false
                                    }
                                )
                                .onChange(of: hasDueDate) { _, on in
                                    if !on {
                                        if reminderMode != "none" { reminderMode = "none" }
                                        if !recurrenceKind.isEmpty { recurrenceKind = "" }
                                    }
                                    onFieldEdited()
                                }
                                .onChange(of: dueDate) { _, _ in onFieldEdited() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("开始时间") {
                                VitalDateField(
                                    placeholder: "添加开始时间",
                                    date: $startDate,
                                    isAllDay: isAllDay,
                                    isSet: hasStartDate,
                                    onEnable: {
                                        hasStartDate = true
                                    },
                                    onClear: {
                                        hasStartDate = false
                                    }
                                )
                                .onChange(of: hasStartDate) { _, _ in onFieldEdited() }
                                .onChange(of: startDate) { _, _ in onFieldEdited() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 12) {
                            metadataField("提醒") {
                                HStack(spacing: 6) {
                                    VitalDropdown(
                                        options: [
                                            VitalMenuOption(value: "none", label: "不提醒"),
                                            VitalMenuOption(value: "due", label: "到期时"),
                                            VitalMenuOption(value: "offset", label: "提前提醒"),
                                        ],
                                        selection: $reminderMode,
                                        leadingIcon: "bell",
                                        disabled: !hasDueDate
                                    )
                                    .onChange(of: reminderMode) { _, _ in onFieldEdited() }

                                    if reminderMode == "offset" && hasDueDate {
                                        VitalDropdown(
                                            options: [
                                                VitalMenuOption(value: 5, label: "5 分钟"),
                                                VitalMenuOption(value: 15, label: "15 分钟"),
                                                VitalMenuOption(value: 30, label: "30 分钟"),
                                                VitalMenuOption(value: 60, label: "1 小时"),
                                                VitalMenuOption(value: 1440, label: "1 天"),
                                            ],
                                            selection: $reminderOffsetMinutes
                                        )
                                        .frame(width: 88)
                                        .onChange(of: reminderOffsetMinutes) { _, _ in onFieldEdited() }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("重复") {
                                VitalDropdown(
                                    options: [
                                        VitalMenuOption(value: "", label: task.recurrence != nil && recurrenceKind.isEmpty ? "自定义规则" : "不重复"),
                                        VitalMenuOption(value: "daily", label: "每天"),
                                        VitalMenuOption(value: "weekly", label: "每周"),
                                        VitalMenuOption(value: "monthly", label: "每月"),
                                        VitalMenuOption(value: "yearly", label: "每年"),
                                        VitalMenuOption(value: "weekdays", label: "工作日"),
                                        VitalMenuOption(value: "weekends", label: "周末"),
                                        VitalMenuOption(value: "legal_workdays", label: "法定工作日"),
                                        VitalMenuOption(value: "holidays", label: "法定节假日"),
                                    ],
                                    selection: $recurrenceKind,
                                    leadingIcon: "repeat",
                                    disabled: !hasDueDate
                                )
                                .onChange(of: recurrenceKind) { _, _ in onFieldEdited() }
                            }
                            .frame(width: (reminderMode == "offset" && hasDueDate) ? 132 : nil, alignment: .leading)
                            .frame(maxWidth: (reminderMode == "offset" && hasDueDate) ? nil : .infinity, alignment: .leading)

                            metadataField("预估耗时") {
                                VitalDropdown(
                                    options: [
                                        VitalMenuOption(value: 0, label: "未设"),
                                        VitalMenuOption(value: 15, label: "15 分钟"),
                                        VitalMenuOption(value: 30, label: "30 分钟"),
                                        VitalMenuOption(value: 45, label: "45 分钟"),
                                        VitalMenuOption(value: 60, label: "1 小时"),
                                        VitalMenuOption(value: 120, label: "2 小时"),
                                    ],
                                    selection: $estimateMinutes,
                                    leadingIcon: "hourglass"
                                )
                                .onChange(of: estimateMinutes) { _, _ in onFieldEdited() }
                            }
                            .frame(width: 108, alignment: .leading)
                        }

                        Divider().overlay(Theme.hairline)

                        HStack(spacing: 8) {
                            VitalToggleChip(
                                label: "全天",
                                icon: "sun.max",
                                isOn: $isAllDay,
                                disabled: !hasDueDate && !hasStartDate
                            )
                            .onChange(of: isAllDay) { _, _ in onFieldEdited() }

                            VitalToggleChip(
                                label: "置顶任务",
                                icon: "pin.fill",
                                isOn: $pinned,
                                disabled: task.parentId != nil
                            )
                            .onChange(of: pinned) { _, _ in onFieldEdited() }

                            VitalToggleChip(
                                label: "可委托助手",
                                icon: "sparkles",
                                isOn: $delegable,
                                disabled: task.status == .done || status == .canceled
                            )
                            .onChange(of: delegable) { _, _ in onFieldEdited() }

                            VitalToggleChip(
                                label: "里程碑",
                                icon: "flag.fill",
                                isOn: $isMilestone,
                                disabled: outcomeId.isEmpty
                            )
                            .help(outcomeId.isEmpty ? "需先关联线程后才可设为里程碑" : "标记为关联线程的关键里程碑")
                            .onChange(of: isMilestone) { _, _ in onFieldEdited() }

                            Spacer(minLength: 0)
                        }
                    }
                    .padding(14)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 1)
                    )

                    // Tags + Inline Create Tag
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("标签")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                            Spacer()
                            Button(showNewTagInput ? "取消" : "+ 新建标签") {
                                showNewTagInput.toggle()
                                newTagName = ""
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.accent)
                        }

                        if showNewTagInput {
                            HStack(spacing: 6) {
                                VitalTextField(placeholder: "输入新标签名…", text: $newTagName, fontSize: 12, onSubmit: createAndAttachTag)
                                Button("添加") { createAndAttachTag() }
                                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                                    .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(store.tags) { tag in
                                    let on = selectedTagIds.contains(tag.id)
                                    Button {
                                        if on { selectedTagIds.remove(tag.id) } else { selectedTagIds.insert(tag.id) }
                                        onFieldEdited()
                                    } label: {
                                        Text("#\(tag.name)")
                                            .font(.system(size: 12))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(on ? Theme.selected : Theme.surfaceMuted, in: Capsule())
                                            .foregroundStyle(on ? Theme.accent : Theme.muted)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Markdown notes editor
                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注（支持 Markdown，停输自动保存或 ⌘↵ 立即保存）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                        NativeTextEditor(
                            text: $notes,
                            fontSize: 13.5,
                            placeholder: "补充背景、步骤或参考链接…",
                            onCommit: {
                                Task { await saveChanges(enforceVersion: true, silent: false) }
                            }
                        )
                        .frame(minHeight: 180)
                        .padding(8)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                        .onChange(of: notes) { _, _ in onFieldEdited() }
                    }

                    // Subtasks with complete & delete
                    VStack(alignment: .leading, spacing: 8) {
                        Text("子任务（\(subtasks.count)）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                        ForEach(subtasks) { sub in
                            HStack(spacing: 8) {
                                Button {
                                    Task { await store.toggleTaskCompletion(sub) }
                                } label: {
                                    Image(systemName: sub.status == .done ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(sub.status == .done ? Theme.accent : Theme.muted)
                                }
                                .buttonStyle(.plain)
                                Text(sub.title)
                                    .font(.system(size: 13))
                                    .strikethrough(sub.status == .done)
                                    .foregroundStyle(sub.status == .done ? Theme.muted : Theme.ink)
                                Spacer()
                                Button {
                                    Task { await store.deleteTask(sub) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Theme.tertiary)
                                }
                                .buttonStyle(.plain)
                                .help("删除子任务")
                            }
                        }
                        HStack(spacing: 8) {
                            VitalTextField(placeholder: "添加子任务…", text: $newSubtaskTitle, fontSize: 12.5, onSubmit: addSubtask)
                            Button("添加") { addSubtask() }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                                .disabled(newSubtaskTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                .padding(18)
            }
        }
        .onAppear { loadFrom(task) }
        .onChange(of: task.updatedAt) { _, newUpdatedAt in
            guard !isHydrating, !saving, newUpdatedAt != baseUpdatedAt else { return }
            if !dirty {
                loadFrom(task)
            } else {
                store.taskConflictMessage = "任务已在其他设备更新，可拉取最新或覆盖保存"
            }
        }
        .onDisappear {
            autoSaveTask?.cancel()
            if dirty {
                store.saveTaskDraft(currentDraftSnapshot(), immediate: true)
            }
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

    private func currentDraftSnapshot() -> TaskDraft {
        TaskDraft(
            taskId: task.id,
            title: title,
            notes: notes,
            baseUpdatedAt: baseUpdatedAt.isEmpty ? task.updatedAt : baseUpdatedAt,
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
            dueAtISO: hasDueDate ? (isAllDay ? VitalDate.ymd(dueDate) : VitalDate.formatISO(dueDate)) : "",
            startAtISO: hasStartDate ? VitalDate.formatISO(startDate) : "",
            isAllDay: isAllDay,
            reminderMode: reminderMode,
            reminderOffsetMinutes: reminderOffsetMinutes,
            recurrenceKind: recurrenceKind
        )
    }

    private func loadFrom(_ source: VitalTask) {
        isHydrating = true
        if let draft = store.latestTaskDraft(taskId: source.id) {
            baseUpdatedAt = draft.baseUpdatedAt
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
            recurrenceKind = draft.recurrenceKind ?? (source.recurrenceKind ?? "")
            if let dueRaw = draft.dueAtISO {
                if dueRaw.isEmpty {
                    hasDueDate = false
                } else if let d = VitalDate.parseISO(dueRaw) ?? VitalDate.parseYMD(dueRaw) {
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
            recurrenceKind = source.recurrenceKind ?? ""
            recoveredDraft = false
            dirty = false
        }
        DispatchQueue.main.async {
            isHydrating = false
        }
    }

    private func onFieldEdited() {
        guard !isHydrating else { return }
        let changed = buildDiffFields()
        guard !changed.isEmpty else {
            dirty = false
            store.clearTaskDraft(taskId: task.id)
            return
        }
        dirty = true
        store.saveTaskDraft(currentDraftSnapshot(), immediate: false)
        autoSaveTask?.cancel()
        autoSaveTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, dirty, !saving, store.taskConflictMessage == nil else { return }
            await saveChanges(enforceVersion: true, silent: true)
        }
    }

    /// Computes ONLY the fields that actually differ from `task` so concurrent edits on unrelated fields stay clean.
    private func buildDiffFields() -> [String: Any] {
        var fields: [String: Any] = [:]
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty && cleanTitle != task.title { fields["title"] = cleanTitle }
        if notes != task.notes { fields["notes"] = notes }
        if task.status != .done && status != task.status { fields["status"] = status.rawValue }
        if priority != task.priority { fields["priority"] = priority }
        if task.parentId == nil && pinned != task.pinned { fields["pinned"] = pinned }
        let effectiveDelegable = (task.status == .done || status == .canceled) ? false : delegable
        let effectiveMilestone = outcomeId.isEmpty ? false : isMilestone
        let effectiveReminder = hasDueDate ? reminderMode : "none"
        let effectiveRecurrence = hasDueDate ? recurrenceKind : ""

        if effectiveDelegable != (task.delegable ?? false) { fields["delegable"] = effectiveDelegable }
        if effectiveMilestone != (task.isMilestone ?? false) { fields["isMilestone"] = effectiveMilestone }
        let origEst = task.estimateMinutes ?? 0
        if estimateMinutes != origEst { fields["estimateMinutes"] = estimateMinutes > 0 ? estimateMinutes : NSNull() }
        if task.parentId == nil && !listId.isEmpty && !listId.hasPrefix("smart:") && listId != task.listId { fields["listId"] = listId }
        if outcomeId != (task.outcomeId ?? "") { fields["outcomeId"] = outcomeId.isEmpty ? NSNull() : outcomeId }
        if Set(task.tagIds) != selectedTagIds { fields["tagIds"] = Array(selectedTagIds) }

        let origHasDue = (task.dueAt != nil)
        let origDueDate = VitalDate.parseISO(task.dueAt)
        let dueChanged: Bool = {
            if hasDueDate != origHasDue { return true }
            if !hasDueDate { return false }
            if isAllDay != task.isAllDay { return true }
            guard let origDueDate else { return true }
            if isAllDay {
                return VitalDate.ymd(dueDate) != VitalDate.ymd(origDueDate)
            }
            return abs(dueDate.timeIntervalSince(origDueDate)) >= 60
        }()

        if hasDueDate && effectiveRecurrence != (task.recurrenceKind ?? "") {
            fields["recurrenceKind"] = effectiveRecurrence.isEmpty ? NSNull() : effectiveRecurrence
        }

        let origReminder = task.reminderMode ?? "none"
        let origOffset = task.reminderOffsetMinutes ?? 15
        if hasDueDate && (effectiveReminder != origReminder || (effectiveReminder == "offset" && reminderOffsetMinutes != origOffset)) {
            fields["reminderMode"] = effectiveReminder
            if effectiveReminder == "offset" {
                fields["reminderOffsetMinutes"] = reminderOffsetMinutes
            } else {
                fields["reminderOffsetMinutes"] = NSNull()
            }
        }

        if dueChanged {
            if hasDueDate {
                fields["isAllDay"] = isAllDay
                if isAllDay {
                    fields["dueYmd"] = VitalDate.ymd(dueDate)
                } else {
                    fields["dueAt"] = VitalDate.formatISO(dueDate)
                }
            } else {
                for (k, v) in TodosView.clearDueFields(for: task) {
                    fields[k] = v
                }
            }
        }

        let origHasStart = (task.startAt != nil)
        let origStartDate = VitalDate.parseISO(task.startAt)
        let startChanged: Bool = {
            if hasStartDate != origHasStart { return true }
            if !hasStartDate { return false }
            guard let origStartDate else { return true }
            return abs(startDate.timeIntervalSince(origStartDate)) >= 60
        }()
        if startChanged {
            fields["startAt"] = hasStartDate ? VitalDate.formatISO(startDate) : NSNull()
        }
        return fields
    }

    private func createAndAttachTag() {
        let name = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        newTagName = ""
        showNewTagInput = false
        Task {
            if let created = await store.createTag(name: name) {
                selectedTagIds.insert(created.id)
                onFieldEdited()
            }
        }
    }

    private func addSubtask() {
        let text = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        newSubtaskTitle = ""
        Task {
            _ = await store.createTaskQuick(title: text, listId: task.listId, parentId: task.id)
        }
    }

    private func toggleCompletionFromEditor() async {
        autoSaveTask?.cancel()
        if dirty {
            await saveChanges(enforceVersion: true, silent: true)
            guard store.taskConflictMessage == nil else { return }
        }
        saving = true
        defer { saving = false }
        let target = store.tasks.first(where: { $0.id == task.id }) ?? task
        await store.toggleTaskCompletion(target)
        if let fresh = store.tasks.first(where: { $0.id == task.id }) {
            baseUpdatedAt = fresh.updatedAt
            status = fresh.status == .done ? .todo : fresh.status
            if fresh.status == .done { delegable = false }
        }
    }

    private func saveChanges(enforceVersion: Bool, silent: Bool) async {
        autoSaveTask?.cancel()
        let fields = buildDiffFields()
        guard !fields.isEmpty else {
            dirty = false
            recoveredDraft = false
            store.clearTaskDraft(taskId: task.id)
            return
        }
        saving = true
        defer { saving = false }
        if let updated = await store.updateTask(
            task,
            fields: fields,
            enforceVersion: enforceVersion,
            expectedUpdatedAt: baseUpdatedAt.isEmpty ? task.updatedAt : baseUpdatedAt,
            silentToast: silent
        ) {
            dirty = false
            recoveredDraft = false
            loadFrom(updated)
        }
    }
}
