import AppKit
import SwiftUI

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

struct TodosTaskListColumnView: View {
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

            OfflineTasksBanner(store: store, maxVisible: 3, compact: true)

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
        .onChange(of: groups.closed.map(\.id)) { _, _ in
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

struct TodoTaskRowView: View {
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
