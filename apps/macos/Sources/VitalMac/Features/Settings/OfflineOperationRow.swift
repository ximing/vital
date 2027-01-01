import SwiftUI

struct OfflineOperationRow: View {
    @ObservedObject var store: VitalStore
    let operation: OfflineOperation
    @State private var editing = false
    @State private var title = ""
    @State private var bodyText = ""
    @State private var listId = ""

    private var isCreation: Bool {
        operation.kind == .createTask || operation.kind == .createInbox
    }

    private var bodyKey: String { operation.kind == .createTask ? "notes" : "markdown" }

    private var staleTick: Bool {
        operation.kind == .tickHabit && !operation.isTickForToday(in: store.userTimeZone)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(operation.displaySummary)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .help(operation.displaySummary)
                Spacer()
                if operation.requiresReview == true && !staleTick && !editing {
                    Button(isCreation ? "修改并重试" : "重试") {
                        if isCreation {
                            title = operation.payload["title"] ?? ""
                            bodyText = operation.payload[bodyKey] ?? ""
                            listId = operation.payload["listId"] ?? ""
                            editing = true
                        } else {
                            store.retryOfflineOperation(operation)
                        }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                }
                Button("丢弃") { store.discardOfflineOperation(id: operation.id) }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
            }
            if let error = operation.lastError {
                let state = operation.requiresReview == true ? "已暂停" : "待重试"
                Text("\(state) · \(error)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if editing { editor }
        }
        .disabled(store.flushingOfflineQueue)
        .padding(10)
        .vitalSubtleSurface(cornerRadius: 10)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("标题", text: $title)
            TextEditor(text: $bodyText).frame(height: 80)
            if operation.kind == .createTask {
                let lists = store.lists.filter { !$0.isArchived }
                Picker("清单", selection: $listId) {
                    if let old = operation.payload["listId"], !lists.contains(where: { $0.id == old }) {
                        Text("原清单不可用").tag(old)
                    }
                    ForEach(lists) { list in Text(list.name).tag(list.id) }
                }
                if listId != operation.payload["listId"] && operation.payload["parentId"] != nil {
                    Text("换清单后会作为独立任务创建。").font(.caption)
                }
            }
            HStack {
                Button("取消") { editing = false }
                Button("保存并重试") {
                    var updated = operation
                    updated.label = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.payload["title"] = updated.label
                    updated.payload[bodyKey] = bodyText.isEmpty ? nil : bodyText
                    if operation.kind == .createTask && listId != operation.payload["listId"] {
                        updated.payload["listId"] = listId
                        updated.payload["parentId"] = nil
                    }
                    if store.retryOfflineOperation(updated) { editing = false }
                }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.count > 500)
            }
            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
        }
    }
}
