import SwiftUI

struct TodosView: View {
    @ObservedObject var store: VitalStore
    @State private var newTaskTitle: String = ""
    @State private var filterText: String = ""
    @State private var sortByPriority: Bool = false
    @State private var showNewListSheet: Bool = false
    @State private var newListName: String = ""
    @State private var renamingList: VitalList?
    @State private var renameListText: String = ""

    private var visibleTasks: [VitalTask] {
        var result = store.tasks
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            result = result.filter {
                $0.title.lowercased().contains(q) || $0.notes.lowercased().contains(q)
            }
        }
        if sortByPriority {
            result.sort { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
                return lhs.sortOrder < rhs.sortOrder
            }
        }
        return result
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
                TextField("输入清单名称", text: $newListName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitNewList() }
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
        }
        .sheet(item: $renamingList) { list in
            VStack(alignment: .leading, spacing: 14) {
                Text("重命名清单")
                    .font(.system(size: 16, weight: .bold))
                TextField("清单名称", text: $renameListText)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { renamingList = nil }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("保存") {
                        let name = renameListText
                        renamingList = nil
                        Task { await store.renameList(id: list.id, name: name) }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                }
            }
            .padding(20)
            .frame(width: 320)
        }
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
        VStack(spacing: 0) {
            // Header & quick filter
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
                    TextField("筛选当前清单…", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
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
            } else if visibleTasks.isEmpty {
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
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(visibleTasks) { task in
                            taskRow(task)
                        }
                        if store.tasksNextCursor != nil {
                            Button("加载更多") {
                                Task { await store.loadTasks(listId: store.selectedListId, reset: false) }
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                            .padding(.vertical, 10)
                        }
                    }
                    .padding(10)
                }
            }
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
                    if task.status == .doing {
                        Text("进行中")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                    if task.priority > 0 {
                        Text(Theme.priorityLabel(task.priority))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.priorityColor(task.priority))
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(selected ? Theme.selected : Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Theme.accent.opacity(0.35) : Theme.hairline, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedTaskId = task.id
            store.taskConflictMessage = nil
        }
        .contextMenu {
            Button(task.status == .done ? "标记为未完成" : "标记为完成") {
                Task { await store.toggleTaskCompletion(task) }
            }
            Button(task.pinned ? "取消置顶" : "置顶任务") {
                Task { _ = await store.updateTask(task, fields: ["pinned": !task.pinned]) }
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
                    Task { _ = await store.updateTask(task, fields: ["dueAt": NSNull()]) }
                }
            }
            Menu("优先级") {
                ForEach([3, 2, 1, 0], id: \.self) { p in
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
    @State private var priority: Int = 0
    @State private var pinned: Bool = false
    @State private var delegable: Bool = false
    @State private var hasDueDate: Bool = false
    @State private var isAllDay: Bool = true
    @State private var dueDate: Date = Date()
    @State private var reminderMode: String = "none"
    @State private var recurrenceKind: String = ""
    @State private var outcomeId: String = ""
    @State private var listId: String = ""
    @State private var selectedTagIds: Set<String> = []
    @State private var saving: Bool = false
    @State private var dirty: Bool = false
    @State private var recoveredDraft: Bool = false
    @State private var isHydrating: Bool = true
    @State private var newSubtaskTitle: String = ""

    private var subtasks: [VitalTask] {
        store.tasks.filter { $0.parentId == task.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 10) {
                Button {
                    Task { await store.toggleTaskCompletion(task) }
                } label: {
                    Label(task.status == .done ? "已完成" : "完成任务", systemImage: task.status == .done ? "checkmark.circle.fill" : "circle")
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                if recoveredDraft {
                    Text("已恢复本机草稿")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.warning)
                } else if dirty {
                    Text("有未保存修改")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                }

                Spacer()

                Button {
                    Task { await saveChanges(enforceVersion: true) }
                } label: {
                    if saving {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Text("保存 (⌘↵)")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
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
                        Task { await saveChanges(enforceVersion: false) }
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
                        .onChange(of: title) { _, _ in markDirtyAndCacheDraft() }

                    // Metadata grid
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            metadataField("状态") {
                                Picker("", selection: $status) {
                                    Text("待办").tag(TaskStatus.todo)
                                    Text("进行中").tag(TaskStatus.doing)
                                    Text("已取消").tag(TaskStatus.canceled)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("优先级") {
                                Picker("", selection: $priority) {
                                    Text("普通").tag(0)
                                    Text("中").tag(1)
                                    Text("高").tag(2)
                                    Text("紧急").tag(3)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 12) {
                            metadataField("所属清单") {
                                Picker("", selection: $listId) {
                                    ForEach(store.lists) { l in
                                        Text(l.name).tag(l.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("关联线程") {
                                Picker("", selection: $outcomeId) {
                                    Text("无").tag("")
                                    ForEach(store.outcomes) { o in
                                        Text(o.name).tag(o.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 12) {
                            Toggle("截止日期", isOn: $hasDueDate)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12.5))
                            if hasDueDate {
                                DatePicker("", selection: $dueDate, displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                                    .labelsHidden()
                                Toggle("全天", isOn: $isAllDay)
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 12.5))
                            }
                            Spacer(minLength: 0)
                        }

                        HStack(spacing: 12) {
                            metadataField("提醒") {
                                Picker("", selection: $reminderMode) {
                                    Text("不提醒").tag("none")
                                    Text("到期时").tag("due")
                                    Text("提前 15 分钟").tag("offset")
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("重复") {
                                Picker("", selection: $recurrenceKind) {
                                    Text("不重复").tag("")
                                    Text("每天").tag("daily")
                                    Text("每周").tag("weekly")
                                    Text("每月").tag("monthly")
                                    Text("工作日").tag("weekdays")
                                    Text("法定工作日").tag("legal_workdays")
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 16) {
                            Toggle("置顶任务", isOn: $pinned)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12.5))
                            Toggle("可委托助手", isOn: $delegable)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12.5))
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(12)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    // Tags
                    if !store.tags.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("标签")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(store.tags) { tag in
                                        let on = selectedTagIds.contains(tag.id)
                                        Button {
                                            if on { selectedTagIds.remove(tag.id) } else { selectedTagIds.insert(tag.id) }
                                            dirty = true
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
                    }

                    // Markdown notes editor (AppKit NSTextView)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注（支持 Markdown，⌘↵ 保存）")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                        NativeTextEditor(
                            text: $notes,
                            fontSize: 13.5,
                            placeholder: "补充背景、步骤或参考链接…",
                            onCommit: {
                                Task { await saveChanges(enforceVersion: true) }
                            }
                        )
                        .frame(minHeight: 190)
                        .padding(8)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                        .onChange(of: notes) { _, _ in markDirtyAndCacheDraft() }
                    }

                    // Subtasks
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
                            }
                        }
                        HStack(spacing: 8) {
                            TextField("添加子任务…", text: $newSubtaskTitle)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5))
                                .onSubmit { addSubtask() }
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
        .onDisappear {
            if dirty {
                store.saveTaskDraft(taskId: task.id, title: title, notes: notes, baseUpdatedAt: task.updatedAt)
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

    private func loadFrom(_ source: VitalTask) {
        isHydrating = true
        if let draft = store.taskDrafts[source.id] {
            title = draft.title
            notes = draft.notes
            recoveredDraft = true
            dirty = true
        } else {
            title = source.title
            notes = source.notes
            recoveredDraft = false
            dirty = false
        }
        status = source.status == .done ? .todo : source.status
        priority = source.priority
        pinned = source.pinned
        delegable = source.delegable ?? false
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
        reminderMode = source.reminderMode ?? "none"
        recurrenceKind = source.recurrenceKind ?? ""
        DispatchQueue.main.async {
            isHydrating = false
        }
    }

    private func markDirtyAndCacheDraft() {
        guard !isHydrating else { return }
        if title == task.title && notes == task.notes { return }
        dirty = true
        store.saveTaskDraft(taskId: task.id, title: title, notes: notes, baseUpdatedAt: task.updatedAt)
    }

    private func addSubtask() {
        let text = newSubtaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        newSubtaskTitle = ""
        Task {
            _ = await store.createTaskQuick(title: text, listId: task.listId, parentId: task.id)
        }
    }

    private func saveChanges(enforceVersion: Bool) async {
        saving = true
        defer { saving = false }
        var fields: [String: Any] = [
            "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "notes": notes,
            "priority": priority,
            "pinned": pinned,
            "delegable": delegable,
            "isAllDay": isAllDay,
            "listId": listId,
            "tagIds": Array(selectedTagIds),
            "outcomeId": outcomeId.isEmpty ? NSNull() : outcomeId,
            "recurrenceKind": recurrenceKind.isEmpty ? NSNull() : recurrenceKind,
            "reminderMode": reminderMode,
        ]
        if task.status != .done {
            fields["status"] = status.rawValue
        }
        if reminderMode == "offset" {
            fields["reminderOffsetMinutes"] = 15
        }
        if hasDueDate {
            if isAllDay {
                fields["dueYmd"] = VitalDate.ymd(dueDate)
            } else {
                fields["dueAt"] = VitalDate.formatISO(dueDate)
            }
        } else {
            fields["dueAt"] = NSNull()
        }
        if let updated = await store.updateTask(task, fields: fields, enforceVersion: enforceVersion) {
            dirty = false
            recoveredDraft = false
            loadFrom(updated)
            store.showToast("任务已保存")
        }
    }
}
