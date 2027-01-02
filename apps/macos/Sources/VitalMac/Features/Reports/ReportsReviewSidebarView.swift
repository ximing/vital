import AppKit
import SwiftUI

struct ReportsReviewSidebarView: View {
    let reportId: String
    let store: VitalStore
    var isPopover: Bool = false
    let onInsertToken: (String) -> Void
    let onDismissPopover: () -> Void

    @State private var expandCompleted: Bool = false
    @State private var expandCarried: Bool = false
    @State private var expandCaptured: Bool = false

    var body: some View {
        Group {
            if let review = store.selectedReportReview, review.reportId == reportId {
                reviewContent(review)
                    .frame(
                        width: isPopover ? 280 : nil,
                        height: isPopover ? 420 : nil
                    )
            } else if let errorMessage = store.reportReviewError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 20))
                        .foregroundStyle(Theme.warning)
                    Text("本期回顾加载失败")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(errorMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                    Button("重试") {
                        Task { await store.loadReportReview(reportId: reportId) }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                }
                .padding(18)
                .frame(
                    minWidth: isPopover ? 260 : nil,
                    maxWidth: isPopover ? 260 : .infinity,
                    maxHeight: isPopover ? nil : .infinity
                )
            } else {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载本期回顾…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                }
                .padding(18)
                .frame(
                    minWidth: isPopover ? 240 : nil,
                    maxWidth: isPopover ? 240 : .infinity,
                    maxHeight: isPopover ? nil : .infinity
                )
            }
        }
        .background(Theme.canvas)
        .onChange(of: reportId) { _, _ in
            expandCompleted = false
            expandCarried = false
            expandCaptured = false
        }
    }

    private func reviewContent(_ review: ReportReview) -> some View {
        // Server places completed habits in `review.completed` with `completionId == nil` and `taskId == habitId`.
        let realCompletedTasks = review.completed.filter { $0.completionId != nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("本期回顾与引用")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Theme.ink)

                if !realCompletedTasks.isEmpty {
                    let visibleCompleted = expandCompleted ? realCompletedTasks : Array(realCompletedTasks.prefix(15))
                    VStack(alignment: .leading, spacing: 4) {
                        reviewGroupHeader("已完成任务（\(realCompletedTasks.count)）")
                        ForEach(visibleCompleted) { t in
                            let isInspecting = store.isInspectorOpen(in: .reports) && store.todayInspectorTaskId == t.taskId
                            reviewInsertRow(
                                icon: "checkmark.circle.fill",
                                color: Theme.accent,
                                title: t.title,
                                active: isInspecting,
                                helpText: "查看任务详情",
                                onOpen: {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    onDismissPopover()
                                    Task { await store.openTaskInspector(taskId: t.taskId, in: .reports) }
                                },
                                onInsert: {
                                    onInsertToken("[[task:\(t.taskId)]]")
                                }
                            )
                        }
                        if realCompletedTasks.count > 15 {
                            reviewExpandToggle(
                                expanded: expandCompleted,
                                hiddenCount: realCompletedTasks.count - 15
                            ) {
                                expandCompleted.toggle()
                            }
                        }
                    }
                }

                if !review.carried.isEmpty {
                    let visibleCarried = expandCarried ? review.carried : Array(review.carried.prefix(10))
                    VStack(alignment: .leading, spacing: 4) {
                        reviewGroupHeader("顺延 / 待推进（\(review.carried.count)）")
                        ForEach(visibleCarried) { t in
                            let isInspecting = store.isInspectorOpen(in: .reports) && store.todayInspectorTaskId == t.taskId
                            reviewInsertRow(
                                icon: "arrow.uturn.right.circle",
                                color: Theme.warning,
                                title: t.title,
                                active: isInspecting,
                                deleted: t.deleted,
                                helpText: t.deleted ? "该任务已删除" : "查看任务详情",
                                onOpen: t.deleted ? nil : {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    onDismissPopover()
                                    Task { await store.openTaskInspector(taskId: t.taskId, in: .reports) }
                                },
                                onInsert: {
                                    onInsertToken("[[task:\(t.taskId)]]")
                                }
                            )
                        }
                        if review.carried.count > 10 {
                            reviewExpandToggle(
                                expanded: expandCarried,
                                hiddenCount: review.carried.count - 10
                            ) {
                                expandCarried.toggle()
                            }
                        }
                    }
                }

                if !review.captured.isEmpty {
                    let visibleCaptured = expandCaptured ? review.captured : Array(review.captured.prefix(10))
                    VStack(alignment: .leading, spacing: 4) {
                        reviewGroupHeader("本期收集（\(review.captured.count)）")
                        ForEach(visibleCaptured) { item in
                            reviewInsertRow(
                                icon: "doc.text",
                                color: Theme.muted,
                                title: item.title,
                                helpText: "在收集箱打开",
                                onOpen: {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    onDismissPopover()
                                    store.openFromNotificationURL("/inbox/\(item.inboxId)")
                                },
                                onInsert: {
                                    onInsertToken("[[inbox:\(item.inboxId)]]")
                                }
                            )
                        }
                        if review.captured.count > 10 {
                            reviewExpandToggle(
                                expanded: expandCaptured,
                                hiddenCount: review.captured.count - 10
                            ) {
                                expandCaptured.toggle()
                            }
                        }
                    }
                }

                if !review.habitProgress.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        reviewGroupHeader("习惯进度")
                        ForEach(review.habitProgress) { h in
                            let ratio: Double? = h.target.flatMap { t in
                                t > 0 ? min(1.0, max(0.0, Double(h.done) / Double(t))) : nil
                            }
                            HStack(spacing: 8) {
                                Text(h.title)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                if let ratio {
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Theme.surfaceSubtle)
                                            .frame(width: 34, height: 5)
                                        Capsule()
                                            .fill(Theme.accent.opacity(ratio >= 1 ? 1.0 : 0.72))
                                            .frame(width: max(ratio > 0 ? 5 : 0, 34 * ratio), height: 5)
                                    }
                                }
                                Text(h.target.map { "\(h.done)/\($0)" } ?? "\(h.done) 次")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(Theme.selected, in: Capsule())
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 4)
                        }
                    }
                }

                if realCompletedTasks.isEmpty && review.carried.isEmpty && review.captured.isEmpty && review.habitProgress.isEmpty {
                    Text("本期尚无已完成任务或收集记录。")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(14)
        }
    }

    private func reviewGroupHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.tertiary)
            .padding(.bottom, 2)
    }

    private func reviewExpandToggle(expanded: Bool, hiddenCount: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(expanded ? "收起" : "展开其余 \(hiddenCount) 项")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .center)
            .vitalHover(cornerRadius: 6)
        }
        .buttonStyle(.plain)
    }

    private func reviewInsertRow(
        icon: String,
        color: Color,
        title: String,
        active: Bool = false,
        deleted: Bool = false,
        helpText: String? = nil,
        onOpen: (() -> Void)? = nil,
        onInsert: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            if let onOpen {
                Button(action: onOpen) {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.system(size: 12))
                            .foregroundStyle(color)
                        Text(title)
                            .font(.system(size: 12))
                            .strikethrough(deleted)
                            .foregroundStyle(deleted ? Theme.muted : Theme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .vitalHover(cornerRadius: 8, active: active)
                }
                .buttonStyle(.plain)
                .help(helpText ?? "")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 12))
                        .foregroundStyle(deleted ? Theme.tertiary : color)
                    Text(title)
                        .font(.system(size: 12))
                        .strikethrough(deleted)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if deleted {
                        Text("已删除")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Theme.tertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Theme.surfaceSubtle, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(helpText ?? "")
            }

            Button(action: onInsert) {
                Text("+ 引用")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .vitalHover(cornerRadius: 10)
                    .background(Theme.surfaceSubtle, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .help("插入引用到复盘正文")
        }
        .padding(.vertical, 1)
    }
}
