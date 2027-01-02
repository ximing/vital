import SwiftUI

/// Shared offline-queued task creation banner used by both `TodayView` and `TodosView`.
struct OfflineTasksBanner: View {
    let store: VitalStore
    var maxVisible: Int = 4
    var compact: Bool = false

    var body: some View {
        let queuedOfflineTasks = store.offlineQueue.filter { $0.kind == .createTask }
        if !queuedOfflineTasks.isEmpty {
            VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                Label("待补传离线任务（\(queuedOfflineTasks.count)）", systemImage: "icloud.and.arrow.up")
                    .font(.system(size: compact ? 11 : 12.5, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                ForEach(queuedOfflineTasks.prefix(maxVisible)) { op in
                    Text("• \(op.payload["title"] ?? op.displaySummary)")
                        .font(.system(size: compact ? 11.5 : 12.5))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 8 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Theme.warningSoft,
                in: RoundedRectangle(cornerRadius: compact ? 10 : 12, style: .continuous)
            )
            .padding(.horizontal, compact ? 12 : 0)
            .padding(.bottom, compact ? 8 : 0)
        }
    }
}
