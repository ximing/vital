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
