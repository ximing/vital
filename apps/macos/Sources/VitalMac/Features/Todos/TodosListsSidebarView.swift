import SwiftUI

struct TodosListsSidebarView: View {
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
