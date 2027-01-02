import SwiftUI

struct ConvertInboxSheet: View {
    let item: InboxItem
    let store: VitalStore
    @Environment(\.dismiss) private var dismiss

    @State private var taskTitle: String
    @State private var targetListId: String = ""
    @State private var saving: Bool = false

    init(item: InboxItem, store: VitalStore) {
        self.item = item
        self.store = store
        self._taskTitle = State(initialValue: item.title)
    }

    private var listOptions: [VitalMenuOption<String>] {
        let base = store.lists.map {
            VitalMenuOption(value: $0.id, label: $0.name, icon: $0.kind == "inbox" ? "tray" : "list.bullet")
        }
        return base.isEmpty ? [VitalMenuOption(value: "", label: "默认清单", icon: "tray")] : base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("转为待办任务")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.ink)

            VStack(alignment: .leading, spacing: 5) {
                Text("任务标题")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                VitalTextField(placeholder: "任务标题", text: $taskTitle, autoFocus: true) {
                    submit()
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("目标清单")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.muted)
                VitalDropdown(
                    options: listOptions,
                    selection: $targetListId,
                    placeholder: "默认清单",
                    leadingIcon: "tray"
                )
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
                    else { Text("转为待办 (⌘↵)") }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(Theme.surface)
        .tint(Theme.accent)
        .onAppear {
            targetListId = store.defaultInboxListUUID() ?? ""
        }
    }

    private func submit() {
        let clean = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !saving else { return }
        saving = true
        let listId = targetListId.isEmpty ? nil : targetListId
        Task {
            defer { saving = false }
            let ok = await store.convertInboxToTask(item, listId: listId, title: clean)
            if ok {
                dismiss()
            }
        }
    }
}
