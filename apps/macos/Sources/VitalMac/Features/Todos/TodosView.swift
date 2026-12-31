import SwiftUI

struct TodosView: View {
    @ObservedObject var store: VitalStore
    @State private var filterText: String = ""
    @State private var sortByPriority: Bool = false
    @State private var showCompletedSection: Bool = false
    @State private var showNewListSheet: Bool = false
    @State private var newListParentId: String? = nil
    @State private var newListName: String = ""
    @State private var renamingList: VitalList?
    @State private var renameListText: String = ""
    @FocusState private var filterFieldFocused: Bool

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
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = store.userTimeZone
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
                .frame(width: 156)
                .background(Theme.surface)

            Divider().overlay(Theme.hairline)

            taskListColumn
                .frame(minWidth: 210, idealWidth: 244, maxWidth: 296)
                .background(Theme.canvas)

            Divider().overlay(Theme.hairline)

            taskDetailColumn
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)
        }
        .onReceive(NotificationCenter.default.publisher(for: .vitalFocusLocalSearch)) { _ in
            filterFieldFocused = true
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

    /// Preserves time-of-day (and proportional `startAt` offset) when rescheduling non-all-day tasks to a target calendar day.
    static func rescheduleFields(for task: VitalTask, targetDay: Date, calendar: Calendar = .current) -> [String: Any] {
        if task.isAllDay || task.dueAt == nil {
            return ["dueYmd": VitalDate.ymd(targetDay), "isAllDay": true]
        }
        guard let origDue = VitalDate.parseISO(task.dueAt) else {
            return ["dueYmd": VitalDate.ymd(targetDay), "isAllDay": true]
        }
        var dayComps = calendar.dateComponents([.year, .month, .day], from: targetDay)
        let timeComps = calendar.dateComponents([.hour, .minute, .second], from: origDue)
        dayComps.hour = timeComps.hour
        dayComps.minute = timeComps.minute
        dayComps.second = timeComps.second
        guard let newDue = calendar.date(from: dayComps) else {
            return ["dueYmd": VitalDate.ymd(targetDay), "isAllDay": true]
        }
        var fields: [String: Any] = [
            "dueAt": VitalDate.formatISO(newDue),
            "isAllDay": false,
        ]
        if let origStart = VitalDate.parseISO(task.startAt) {
            let delta = newDue.timeIntervalSince(origDue)
            fields["startAt"] = VitalDate.formatISO(origStart.addingTimeInterval(delta))
        }
        return fields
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
                        newListParentId = nil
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

                if store.selectedListId != SmartListId.done.rawValue {
                    TodosQuickAddField(store: store)
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.tertiary)
                    TextField("筛选当前清单…（⌘F，↑↓ 切换，Space 完成）", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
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
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Theme.surfaceMuted.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .padding(14)

            Divider().overlay(Theme.hairline)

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
                .background(Theme.warningSoft)
                Divider().overlay(Theme.hairline)
            }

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
                NSApp.keyWindow?.makeFirstResponder(nil)
                Task { await store.toggleTaskCompletion(task) }
            } label: {
                Image(systemName: task.status == .done ? "checkmark.circle.fill" : (task.status == .canceled ? "xmark.circle" : "circle"))
                    .font(.system(size: 16))
                    .foregroundStyle(task.status == .done ? Theme.accent : (task.status == .canceled ? Theme.tertiary : Theme.priorityColor(task.priority)))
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
                        .strikethrough(task.status == .done || task.status == .canceled)
                        .foregroundStyle((task.status == .done || task.status == .canceled) ? Theme.muted : Theme.ink)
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
                    if let due = VitalDate.relativeDueLabel(dueAt: task.dueAt, isAllDay: task.isAllDay, timeZone: store.userTimeZone) {
                        Text(due.text)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(due.overdue && task.status != .done && task.status != .canceled ? Theme.danger : Theme.muted)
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
            store.selectTask(task.id)
        }
        .contextMenu {
            Button(task.status == .done ? "标记为未完成" : (task.status == .canceled ? "重新打开为待办" : "标记为完成")) {
                Task { await store.toggleTaskCompletion(task) }
            }
            if task.parentId == nil {
                Button(task.pinned ? "取消置顶" : "置顶任务") {
                    Task { _ = await store.updateTask(task, fields: ["pinned": !task.pinned], draftMode: .mergeExternalPatch) }
                }
            }
            Menu("改期") {
                Button("今天") {
                    let fields = Self.rescheduleFields(for: task, targetDay: Date())
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                Button("明天") {
                    let tmr = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                    let fields = Self.rescheduleFields(for: task, targetDay: tmr)
                    Task { _ = await store.updateTask(task, fields: fields, draftMode: .mergeExternalPatch) }
                }
                Button("清除日期") {
                    let clearFields = Self.clearDueFields(for: task)
                    Task { _ = await store.updateTask(task, fields: clearFields, draftMode: .mergeExternalPatch) }
                }
            }
            Menu("优先级") {
                ForEach([0, 1, 2, 3], id: \.self) { p in
                    Button(Theme.priorityLabel(p)) {
                        Task { _ = await store.updateTask(task, fields: ["priority": p], draftMode: .mergeExternalPatch) }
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

/// Isolated quick-add input so typing never recomputes `computeGroupedTasks()` in `TodosView`.
private struct TodosQuickAddField: View {
    @ObservedObject var store: VitalStore
    @State private var newTaskTitle: String = ""

    var body: some View {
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
                    let defaultDue: String? = (store.selectedListId == SmartListId.today.rawValue || store.selectedListId == SmartListId.upcoming.rawValue)
                        ? VitalDate.ymd(Date(), timeZone: store.userTimeZone)
                        : nil
                    Task {
                        _ = await store.createTaskQuick(
                            title: text,
                            listId: store.selectedListId,
                            dueYmd: defaultDue
                        )
                    }
                }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

private struct TaskDetailEditor: View {
    private static let customRecurrenceSentinel = "__custom__"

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
    @State private var dirty: Bool = false
    @State private var recoveredDraft: Bool = false
    @State private var isHydrating: Bool = true
    @State private var hydrationToken: Int = 0
    @State private var editVersion: Int = 0
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var newSubtaskTitle: String = ""
    @State private var showNewTagInput: Bool = false
    @State private var newTagName: String = ""

    private var currentServerTask: VitalTask {
        store.tasks.first(where: { $0.id == task.id }) ?? task
    }

    private var subtasks: [VitalTask] {
        store.tasks.filter { $0.parentId == task.id }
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

    private var reminderOffsetOptions: [VitalMenuOption<Int>] {
        var presets = [5, 15, 30, 60, 1440]
        if reminderOffsetMinutes > 0 && !presets.contains(reminderOffsetMinutes) {
            presets.append(reminderOffsetMinutes)
            presets.sort()
        }
        return presets.map { mins in
            if mins == 1440 { return VitalMenuOption(value: mins, label: "1 天") }
            if mins % 60 == 0 { return VitalMenuOption(value: mins, label: "\(mins / 60) 小时") }
            return VitalMenuOption(value: mins, label: "\(mins) 分钟")
        }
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
        if task.recurrence != nil && task.recurrenceKind == nil {
            opts.insert(VitalMenuOption(value: Self.customRecurrenceSentinel, label: "自定义规则"), at: 1)
        }
        return opts
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    Task { await toggleCompletionFromEditor() }
                } label: {
                    Label(
                        task.status == .done ? "已完成" : (task.status == .canceled ? "重新打开" : "完成任务"),
                        systemImage: task.status == .done ? "checkmark.circle.fill" : (task.status == .canceled ? "arrow.uturn.backward.circle" : "circle")
                    )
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
                            autoSaveTask?.cancel()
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

            Divider().overlay(Theme.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("任务标题", text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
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
                                    fallbackLabel: "已归档清单",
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
                                    fallbackLabel: "已关闭线程",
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

                        // Symmetrical 2-column Reminder + Recurrence row (offset picker gets its own full row so it never crushes at 360pt)
                        HStack(spacing: 12) {
                            metadataField("提醒") {
                                VitalDropdown(
                                    options: [
                                        VitalMenuOption(value: "none", label: "不提醒"),
                                        VitalMenuOption(value: "due", label: "到期时"),
                                        VitalMenuOption(value: "offset", label: "提前提醒"),
                                        VitalMenuOption(value: "custom", label: "自定义时间"),
                                    ],
                                    selection: $reminderMode,
                                    leadingIcon: "bell",
                                    disabled: !hasDueDate
                                )
                                .onChange(of: reminderMode) { _, next in
                                    if next == "custom" && VitalDate.parseISO(task.reminderAt) == nil {
                                        customReminderDate = dueDate.addingTimeInterval(-900)
                                    }
                                    onFieldEdited()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            metadataField("重复") {
                                VitalDropdown(
                                    options: recurrenceOptions,
                                    selection: $recurrenceKind,
                                    leadingIcon: "repeat",
                                    disabled: !hasDueDate
                                )
                                .onChange(of: recurrenceKind) { _, _ in onFieldEdited() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if reminderMode == "offset" && hasDueDate {
                            metadataField("提前时长") {
                                VitalDropdown(
                                    options: reminderOffsetOptions,
                                    selection: $reminderOffsetMinutes,
                                    leadingIcon: "clock.arrow.circlepath"
                                )
                                .onChange(of: reminderOffsetMinutes) { _, _ in onFieldEdited() }
                            }
                        }

                        if reminderMode == "custom" && hasDueDate {
                            metadataField("自定义提醒时刻") {
                                VitalDateField(
                                    placeholder: "选择提醒时间",
                                    date: $customReminderDate,
                                    isAllDay: false,
                                    isSet: true
                                )
                                .onChange(of: customReminderDate) { _, _ in onFieldEdited() }
                            }
                        }

                        Divider().overlay(Theme.hairline)

                        // Estimate + adaptive wrapping toggle chips (flows cleanly onto 2 lines on narrow widths)
                        HStack(alignment: .top, spacing: 10) {
                            VitalDropdown(
                                options: estimateOptions,
                                selection: $estimateMinutes,
                                leadingIcon: "hourglass",
                                compact: true
                            )
                            .frame(width: 108)
                            .onChange(of: estimateMinutes) { _, _ in onFieldEdited() }

                            VitalFlowLayout(spacing: 7, lineSpacing: 7) {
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
                                    disabled: task.status == .done || task.status == .canceled || status == .canceled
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
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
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

                    // Subtasks (top-level tasks only; server rejects 3rd-level nested subtasks with HTTP 400)
                    if let parentId = task.parentId {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.turn.up.left")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.accent)
                            Text("此任务为子任务")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.muted)
                            Spacer()
                            Button("查看所属父任务") {
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                if store.tasks.contains(where: { $0.id == parentId }) {
                                    store.selectTask(parentId)
                                } else {
                                    Task { await store.openTaskDeepLink(listId: task.listId, taskId: parentId) }
                                }
                            }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        }
                        .padding(10)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("子任务（\(subtasks.count)）")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                            ForEach(subtasks) { sub in
                                HStack(spacing: 8) {
                                    Button {
                                        Task { await store.toggleTaskCompletion(sub) }
                                    } label: {
                                        Image(systemName: sub.status == .done ? "checkmark.circle.fill" : (sub.status == .canceled ? "xmark.circle" : "circle"))
                                            .foregroundStyle(sub.status == .done ? Theme.accent : (sub.status == .canceled ? Theme.tertiary : Theme.muted))
                                    }
                                    .buttonStyle(.plain)
                                    Button {
                                        NSApp.keyWindow?.makeFirstResponder(nil)
                                        store.selectTask(sub.id)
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
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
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
                }
                .padding(18)
            }
        }
        .onAppear { loadFrom(task) }
        .task(id: task.id) {
            await store.loadSubtasksForParent(task)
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
                store.taskConflictMessage = "任务已在其他设备更新，可拉取最新或覆盖保存"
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
            } else if dirty && store.taskConflictMessage == nil {
                store.taskConflictMessage = "任务已在其他设备更新，可拉取最新或覆盖保存"
            }
            let changed = notice.changedFields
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
                recurrenceKind = latest.recurrenceKind ?? (latest.recurrence != nil ? Self.customRecurrenceSentinel : "")
            }
            DispatchQueue.main.async {
                if hydrationToken == token {
                    isHydrating = false
                }
                store.consumeExternalTaskPatch(taskId: task.id, nonce: noticeNonce)
            }
        }
        .onChange(of: store.online) { _, isOnline in
            if isOnline && dirty && !saving && store.taskConflictMessage == nil {
                scheduleAutoSave(delayNs: 600_000_000)
            }
        }
        .onDisappear {
            autoSaveTask?.cancel()
            if dirty && store.taskDrafts[task.id] != nil {
                if let notice = store.externalTaskPatches[task.id],
                   notice.updatedAt != baseUpdatedAt {
                    return
                }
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
        let baseline = currentServerTask
        return TaskDraft(
            taskId: baseline.id,
            title: title,
            notes: notes,
            baseUpdatedAt: baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt,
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
            let defaultRecurrence = source.recurrenceKind ?? (source.recurrence != nil ? Self.customRecurrenceSentinel : "")
            recurrenceKind = draft.recurrenceKind ?? defaultRecurrence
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
            customReminderDate = VitalDate.parseISO(source.reminderAt) ?? dueDate.addingTimeInterval(-900)
            recurrenceKind = source.recurrenceKind ?? (source.recurrence != nil ? Self.customRecurrenceSentinel : "")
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
        guard !isHydrating else { return }
        editVersion += 1
        dirty = true
        store.saveTaskDraft(currentDraftSnapshot(), immediate: false)
        scheduleAutoSave()
    }

    private func scheduleAutoSave(delayNs: UInt64 = 1_500_000_000) {
        autoSaveTask?.cancel()
        autoSaveTask = Task {
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, dirty, !saving, store.taskConflictMessage == nil,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await saveChanges(enforceVersion: true, silent: true)
        }
    }

    /// Computes ONLY the fields that actually differ from `currentServerTask` so concurrent edits on unrelated fields
    /// and sequential self-saves never diff against a stale SwiftUI value snapshot.
    private func buildDiffFields() -> [String: Any] {
        let baseline = currentServerTask
        var fields: [String: Any] = [:]
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty && cleanTitle != baseline.title { fields["title"] = cleanTitle }
        if notes != baseline.notes { fields["notes"] = notes }
        if baseline.status != .done && status != baseline.status { fields["status"] = status.rawValue }
        if priority != baseline.priority { fields["priority"] = priority }
        if baseline.parentId == nil && pinned != baseline.pinned { fields["pinned"] = pinned }
        let effectiveDelegable = (baseline.status == .done || baseline.status == .canceled || status == .canceled) ? false : delegable
        let effectiveMilestone = outcomeId.isEmpty ? false : isMilestone
        let effectiveReminder = hasDueDate ? reminderMode : "none"
        let effectiveRecurrence = hasDueDate ? recurrenceKind : ""

        if effectiveDelegable != (baseline.delegable ?? false) { fields["delegable"] = effectiveDelegable }
        if effectiveMilestone != (baseline.isMilestone ?? false) { fields["isMilestone"] = effectiveMilestone }
        let origEst = baseline.estimateMinutes ?? 0
        if estimateMinutes != origEst { fields["estimateMinutes"] = estimateMinutes > 0 ? estimateMinutes : NSNull() }
        if baseline.parentId == nil && !listId.isEmpty && !listId.hasPrefix("smart:") && listId != baseline.listId { fields["listId"] = listId }
        if outcomeId != (baseline.outcomeId ?? "") { fields["outcomeId"] = outcomeId.isEmpty ? NSNull() : outcomeId }
        if Set(baseline.tagIds) != selectedTagIds { fields["tagIds"] = Array(selectedTagIds) }

        let origHasDue = (baseline.dueAt != nil)
        let origDueDate = VitalDate.parseISO(baseline.dueAt)
        let dueChanged: Bool = {
            if hasDueDate != origHasDue { return true }
            if !hasDueDate { return false }
            if isAllDay != baseline.isAllDay { return true }
            guard let origDueDate else { return true }
            if isAllDay {
                return VitalDate.ymd(dueDate, timeZone: store.userTimeZone) != VitalDate.ymd(origDueDate, timeZone: store.userTimeZone)
            }
            return !VitalDate.sameMinute(dueDate, origDueDate)
        }()

        let origRecurrenceToken = baseline.recurrenceKind ?? (baseline.recurrence != nil ? Self.customRecurrenceSentinel : "")
        if hasDueDate && effectiveRecurrence != origRecurrenceToken {
            if effectiveRecurrence.isEmpty {
                // Server forbids sending both `recurrence` and `recurrenceKind`; clear whichever is currently set.
                if baseline.recurrenceKind != nil {
                    fields["recurrenceKind"] = NSNull()
                } else if baseline.recurrence != nil {
                    fields["recurrence"] = NSNull()
                }
            } else if effectiveRecurrence != Self.customRecurrenceSentinel {
                fields["recurrenceKind"] = effectiveRecurrence
            }
        }

        let origReminder = baseline.reminderMode ?? "none"
        let origOffset = baseline.reminderOffsetMinutes ?? 15
        let origCustomAt = VitalDate.parseISO(baseline.reminderAt)
        let customReminderChanged: Bool = {
            guard effectiveReminder == "custom" else { return false }
            guard let origCustomAt else { return true }
            return !VitalDate.sameMinute(customReminderDate, origCustomAt)
        }()
        if hasDueDate && (
            effectiveReminder != origReminder
            || (effectiveReminder == "offset" && reminderOffsetMinutes != origOffset)
            || customReminderChanged
        ) {
            fields["reminderMode"] = effectiveReminder
            if effectiveReminder == "offset" {
                fields["reminderOffsetMinutes"] = reminderOffsetMinutes
                fields["reminderAt"] = NSNull()
            } else if effectiveReminder == "custom" {
                fields["reminderAt"] = VitalDate.formatISO(customReminderDate)
                fields["reminderOffsetMinutes"] = NSNull()
            } else {
                fields["reminderOffsetMinutes"] = NSNull()
                fields["reminderAt"] = NSNull()
            }
        }

        // Independent `isAllDay` check so start-only tasks (`hasStartDate && !hasDueDate`) can toggle all-day cleanly!
        let allDayChanged = (hasDueDate || hasStartDate) && (isAllDay != baseline.isAllDay)
        if allDayChanged {
            fields["isAllDay"] = isAllDay
        }

        if dueChanged {
            if hasDueDate {
                fields["isAllDay"] = isAllDay
                if isAllDay {
                    fields["dueYmd"] = VitalDate.ymd(dueDate, timeZone: store.userTimeZone)
                } else {
                    fields["dueAt"] = VitalDate.formatISO(dueDate)
                }
            } else {
                for (k, v) in TodosView.clearDueFields(for: baseline) {
                    fields[k] = v
                }
            }
        }

        let origHasStart = (baseline.startAt != nil)
        let origStartDate = VitalDate.parseISO(baseline.startAt)
        let startChanged: Bool = {
            if hasStartDate != origHasStart { return true }
            if !hasStartDate { return false }
            if allDayChanged { return true }
            guard let origStartDate else { return true }
            if isAllDay {
                return VitalDate.ymd(startDate, timeZone: store.userTimeZone) != VitalDate.ymd(origStartDate, timeZone: store.userTimeZone)
            }
            return !VitalDate.sameMinute(startDate, origStartDate)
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
            guard !dirty, store.taskConflictMessage == nil else { return }
        }
        saving = true
        defer { saving = false }
        let target = currentServerTask
        await store.toggleTaskCompletion(target)
        // Reload entire server state (including rolled-forward `dueDate`/`startDate` on recurring tasks!).
        if let fresh = store.tasks.first(where: { $0.id == task.id }) {
            loadFrom(fresh)
        }
    }

    private func saveChanges(enforceVersion: Bool, silent: Bool) async {
        if saving {
            if pendingSaveAfterInFlight {
                pendingSaveEnforceVersion = pendingSaveEnforceVersion && enforceVersion
                pendingSaveSilent = pendingSaveSilent && silent
            } else {
                pendingSaveAfterInFlight = true
                pendingSaveEnforceVersion = enforceVersion
                pendingSaveSilent = silent
            }
            return
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            if !silent { store.showToast("任务标题不能为空", isError: true) }
            return
        }
        autoSaveTask?.cancel()
        let baseline = currentServerTask
        let fields = buildDiffFields()
        guard !fields.isEmpty else {
            let wasDirty = dirty
            dirty = false
            recoveredDraft = false
            store.clearTaskDraft(taskId: baseline.id)
            if wasDirty && !silent {
                store.showToast("任务已保存")
            }
            return
        }
        let sentVersion = editVersion
        saving = true
        let updated = await store.updateTask(
            baseline,
            fields: fields,
            enforceVersion: enforceVersion,
            expectedUpdatedAt: baseUpdatedAt.isEmpty ? baseline.updatedAt : baseUpdatedAt,
            silentToast: silent,
            draftMode: .preserveEditorManaged,
            keepSelectedInPlace: true
        )
        saving = false

        if let updated {
            baseUpdatedAt = updated.updatedAt
            if editVersion == sentVersion && !pendingSaveAfterInFlight {
                // Do NOT call `loadFrom` on self-save — avoids flipping `isHydrating` and swallowing rapid typing.
                dirty = false
                recoveredDraft = false
                store.clearTaskDraft(taskId: baseline.id)
            } else {
                // Newer edits or an explicit follow-up save arrived while PATCH was in flight — preserve them & flush promptly!
                let runImmediately = pendingSaveAfterInFlight
                let nextEnforceVersion = pendingSaveEnforceVersion
                let nextSilent = pendingSaveSilent
                pendingSaveAfterInFlight = false
                pendingSaveEnforceVersion = true
                pendingSaveSilent = true
                store.saveTaskDraft(currentDraftSnapshot(), immediate: false)
                if runImmediately && (store.taskConflictMessage == nil || !nextEnforceVersion) {
                    await saveChanges(enforceVersion: nextEnforceVersion, silent: nextSilent)
                } else {
                    scheduleAutoSave(delayNs: 900_000_000)
                }
            }
        } else {
            let runForceOverride = pendingSaveAfterInFlight && !pendingSaveEnforceVersion
            let nextSilent = pendingSaveSilent
            pendingSaveAfterInFlight = false
            pendingSaveEnforceVersion = true
            pendingSaveSilent = true
            if runForceOverride {
                await saveChanges(enforceVersion: false, silent: nextSilent)
            }
        }
    }
}
