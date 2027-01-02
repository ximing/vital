import AppKit
import SwiftUI

struct ReportsView: View {
    let store: VitalStore
    @State private var showReviewSidebar: Bool = true
    @State private var showReviewPopover: Bool = false
    @State private var pendingInsertToken: (nonce: UUID, token: String)?

    var body: some View {
        GeometryReader { geo in
            // Require >= 960pt content width before showing the 236pt review pane so the center editor never
            // gets crushed when the outer rail expands at 1040pt.
            let inlineReviewAvailable = geo.size.width >= 960
            let canShowReviewPane = showReviewSidebar && inlineReviewAvailable
            let editorWidth = geo.size.width - 210 - (canShowReviewPane ? 236 : 0)
            HStack(spacing: 0) {
                ReportsListColumnView(store: store)
                    .frame(width: 210)
                    .background(Theme.canvas)

                VitalDivider(style: .pane, axis: .vertical)

                if let report = store.selectedReport {
                    ReportEditorPane(
                        report: report,
                        store: store,
                        compactToolbar: editorWidth < 520,
                        inlineReviewAvailable: inlineReviewAvailable,
                        showReviewSidebar: $showReviewSidebar,
                        showReviewPopover: $showReviewPopover,
                        pendingInsertToken: $pendingInsertToken,
                        reviewContent: {
                            ReportsReviewSidebarView(
                                reportId: report.id,
                                store: store,
                                isPopover: true,
                                onInsertToken: { token in
                                    pendingInsertToken = (UUID(), token)
                                },
                                onDismissPopover: {
                                    showReviewPopover = false
                                }
                            )
                        }
                    )
                    .id("\(store.sessionGeneration):\(report.id)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.surface)
                } else {
                    VStack(spacing: 8) {
                        if store.loadingReports {
                            ProgressView()
                        } else {
                            Image(systemName: "book.pages")
                                .font(.system(size: 30))
                                .foregroundStyle(Theme.tertiary)
                            Text("选择一篇复盘或点击刷新载入本期复盘")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.surface)
                }

                if canShowReviewPane, let selectedId = store.selectedReport?.id {
                    VitalDivider(style: .pane, axis: .vertical)
                    ReportsReviewSidebarView(
                        reportId: selectedId,
                        store: store,
                        isPopover: false,
                        onInsertToken: { token in
                            pendingInsertToken = (UUID(), token)
                        },
                        onDismissPopover: {
                            showReviewPopover = false
                        }
                    )
                    .frame(width: 236)
                    .background(Theme.canvas)
                }
            }
        }
        .taskInspectorDrawer(store: store, section: .reports)
        .onChange(of: store.selectedReport?.id) { _, _ in
            showReviewPopover = false
        }
    }
}

private struct ReportsListColumnView: View {
    let store: VitalStore

    var body: some View {
        let selectedId = store.selectedReport?.id
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("回顾与复盘")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                }

                VitalSegmentedControl(
                    options: ReportPeriodType.allCases.map {
                        VitalSegmentedOption(value: $0, label: $0.label.replacingOccurrences(of: "复盘", with: ""))
                    },
                    selection: Binding(
                        get: { store.reportPeriodType },
                        set: { next in
                            guard next != store.reportPeriodType else { return }
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            store.reportPeriodType = next
                            store.reportAnchorDate = Date()
                            Task { await store.refreshReports() }
                        }
                    ),
                    compact: true
                )

                // Period prev / current / next navigation
                HStack(spacing: 2) {
                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        store.shiftReportPeriod(-1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                            .vitalHover(cornerRadius: 7)
                    }
                    .buttonStyle(.plain)

                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        store.reportAnchorDate = Date()
                        Task { await store.refreshReports() }
                    } label: {
                        Text("本期")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .vitalHover(cornerRadius: 7)
                    }
                    .buttonStyle(.plain)

                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        store.shiftReportPeriod(1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 26)
                            .vitalHover(cornerRadius: 7)
                    }
                    .buttonStyle(.plain)
                    .disabled(!store.canShiftReportForward)
                    .opacity(store.canShiftReportForward ? 1.0 : 0.45)
                }
                .padding(2.5)
                .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                if let ov = store.reportOverview {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            statMini("完成", "\(ov.totals.completed)")
                            statMini("收集", "\(ov.totals.captured)")
                            statMini("连写", "\(ov.streaks.wroteDays)天")
                        }
                        if !ov.heatmap.isEmpty {
                            HStack(spacing: 2) {
                                ForEach(ov.heatmap.suffix(31)) { cell in
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(cell.wrote ? Theme.accent : (cell.completed > 0 ? Theme.accent.opacity(0.35) : Theme.surfaceMuted))
                                        .frame(height: 10)
                                        .help("\(cell.date)：完成 \(cell.completed)\(cell.wrote ? " · 已复盘" : "")")
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(14)

            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(store.reportList) { item in
                        ReportListRowView(
                            item: item,
                            isSelected: selectedId == item.id,
                            hasDraft: store.reportDrafts[item.id] != nil,
                            onSelect: {
                                VitalMarkdownEditorRegistry.commitActiveIME()
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                Task { await store.openReport(id: item.id) }
                            }
                        )
                        .equatable()
                    }
                    if store.reportsNextCursor != nil {
                        Color.clear
                            .frame(height: 1)
                            .onAppear {
                                if !store.loadingMoreReports {
                                    Task { await store.loadMoreReports() }
                                }
                            }
                        HStack {
                            Spacer()
                            if store.loadingMoreReports {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("加载更早复盘") {
                                    Task { await store.loadMoreReports() }
                                }
                                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                            }
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
    }

    private func statMini(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.tertiary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReportListRowView: View, Equatable {
    let item: ReportListItem
    let isSelected: Bool
    let hasDraft: Bool
    let onSelect: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
            && lhs.isSelected == rhs.isSelected
            && lhs.hasDraft == rhs.hasDraft
    }

    var body: some View {
        Button(action: onSelect) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Theme.accent : Theme.ink)
                        .lineLimit(1)
                    Text(VitalDate.displayReportPeriod(start: item.periodStart, end: item.periodEnd))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                }
                Spacer()
                if hasDraft {
                    Text("草稿")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.warning)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .vitalHover(cornerRadius: 9, active: isSelected)
        }
        .buttonStyle(.plain)
    }
}

private struct ReportsReviewSidebarView: View {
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

private struct ReportEntityHydrationKey: Equatable {
    let reportId: String
    let online: Bool
    let markdown: String
}

/// Each session and report uses a separate editor:
/// - Typing never re-renders the 50-row report list or review sidebar
/// - Each report gets a clean `VitalMarkdownEditor` UndoManager so `⌘Z` can never overwrite another report
private struct ReportEditorPane<ReviewContent: View>: View {
    let report: VitalReport
    let store: VitalStore
    var compactToolbar: Bool = false
    var inlineReviewAvailable: Bool = true
    @Binding var showReviewSidebar: Bool
    @Binding var showReviewPopover: Bool
    @Binding var pendingInsertToken: (nonce: UUID, token: String)?
    @ViewBuilder var reviewContent: () -> ReviewContent

    @State private var editTitle: String = ""
    @State private var editBody: String = ""
    @State private var baseRevision: Int = 0
    @State private var previewMode: Bool = false
    @State private var saving: Bool = false
    @State private var pendingSaveAfterInFlight: Bool = false
    @State private var pendingSaveSilent: Bool = true
    @State private var dirty: Bool = false
    @State private var recoveredDraft: Bool = false
    @State private var isHydrating: Bool = true
    @State private var hydrationToken: Int = 0
    @State private var editVersion: Int = 0
    @State private var autoSave = EditorAutoSave()
    @State private var editingSession: Int?
    @State private var pendingCitationInsert: String? = nil
    @State private var isDisappeared: Bool = false
    @State private var lastDraftSavedAt: Date? = nil

    private var titleBinding: Binding<String> {
        Binding(
            get: { editTitle },
            set: { next in
                guard next != editTitle else { return }
                editTitle = next
                onBodyOrTitleEdited()
            }
        )
    }

    private var bodyBinding: Binding<String> {
        Binding(
            get: { editBody },
            set: { next in
                guard next != editBody else { return }
                editBody = next
                onBodyOrTitleEdited()
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(report.type.label) · v\(report.revision)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                    Text(VitalDate.displayReportPeriod(start: report.periodStart, end: report.periodEnd))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)

                if recoveredDraft {
                    Text("已恢复草稿")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.warning)
                        .lineLimit(1)
                } else if saving {
                    Text("保存中…")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                } else if dirty {
                    Text("未保存")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if compactToolbar {
                    Menu {
                        Button("填充本期汇总") { runFillSummary() }
                        if report.type == .daily {
                            Button("AI 生成复盘") { runAIGenerate() }
                        }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 26)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .frame(width: 28, height: 26)
                    .fixedSize()
                    .vitalHover(cornerRadius: 8)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .disabled(saving)
                } else {
                    Button("填充汇总") { runFillSummary() }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(saving)

                    if report.type == .daily {
                        Button {
                            runAIGenerate()
                        } label: {
                            Label("AI 生成", systemImage: "sparkles")
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .disabled(saving)
                    }
                }

                Button(previewMode ? "编辑" : "预览") {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    previewMode.toggle()
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

                let reviewButtonActive = (inlineReviewAvailable && showReviewSidebar) || (!inlineReviewAvailable && showReviewPopover)
                Button {
                    if inlineReviewAvailable {
                        showReviewSidebar.toggle()
                    } else {
                        showReviewPopover.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 12.5, weight: reviewButtonActive ? .semibold : .medium))
                        .foregroundStyle(reviewButtonActive ? Theme.accent : Theme.muted)
                        .frame(width: 30, height: 26)
                        .vitalHover(cornerRadius: 8, active: reviewButtonActive)
                        .background(
                            reviewButtonActive ? Theme.selected : Theme.surfaceSubtle,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("切换本期回顾与引用面板")
                .popover(isPresented: $showReviewPopover, arrowEdge: .bottom) {
                    reviewContent()
                }

                Button {
                    Task { await save(silent: false) }
                } label: {
                    if saving {
                        ProgressView().controlSize(.small).tint(Theme.onAccent)
                    } else {
                        Text("保存")
                    }
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .keyboardShortcut(store.isInspectorOpen(in: .reports) ? nil : KeyboardShortcut(.return, modifiers: .command))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .help(store.isInspectorOpen(in: .reports) ? "立即保存" : "立即保存 (⌘↩)")
                .disabled(saving || editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            if let conflict = store.reportConflict(for: report.id) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text("版本冲突：\(conflict)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                    Spacer()
                    Button("复制本机内容") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(editBody, forType: .string)
                        store.showToast("已将本机草稿复制到剪贴板")
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("加载服务端版") {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        Task {
                            autoSave.cancel()
                            saving = true
                            defer { if !isDisappeared { saving = false } }
                            if let fresh = await store.openReport(id: report.id) {
                                guard store.sessionGeneration == editingSession, fresh.id == report.id else { return }
                                store.clearReportDraft(reportId: fresh.id)
                                store.setReportConflict(nil, for: fresh.id)
                                if !isDisappeared {
                                    loadReport(fresh)
                                }
                            }
                        }
                    }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Theme.dangerSoft)
            }

            VStack(alignment: .leading, spacing: 12) {
                TextField("复盘标题", text: titleBinding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                if previewMode {
                    ScrollView {
                        MarkdownDocumentView(
                            markdown: editBody,
                            fontSize: 14.5,
                            embeds: report.embeds,
                            resolveEntity: { kind, id in
                                resolvePreviewEntity(kind: kind, id: id)
                            },
                            resolveUploadURL: { attId in
                                await store.resolveUploadURL(attachmentId: attId)
                            },
                            onOpenEntity: { kind, id in
                                if kind == "task" {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    NSApp.keyWindow?.makeFirstResponder(nil)
                                    Task { await store.openTaskInspector(taskId: id, in: .reports) }
                                } else if kind == "inbox" {
                                    VitalMarkdownEditorRegistry.commitActiveIME()
                                    store.openFromNotificationURL("/inbox/\(id)")
                                }
                            },
                            onOpenVitalURL: { routePath in
                                store.openFromNotificationURL(routePath)
                            }
                        )
                        .padding(.vertical, 6)
                        .task(id: ReportEntityHydrationKey(reportId: report.id, online: store.online, markdown: editBody)) {
                            let entities = VitalWikiLinkResolver.extractEntities(from: editBody)
                            if !entities.isEmpty {
                                store.hydrateEntityTitles(for: entities.map { (kind: $0.kind, id: $0.id) })
                            }
                        }
                    }
                } else {
                    VitalMarkdownEditor(
                        text: bodyBinding,
                        documentId: "report:\(report.id)",
                        defaultLiveMarkdown: store.liveMarkdownEditorEnabled,
                        isOnline: store.online,
                        fontSize: 14,
                        placeholder: "写下本期的完成情况、反思与下阶段计划…（停输自动保存，或从右侧插入任务/收集引用）",
                        isEditable: true,
                        fitsContent: false,
                        minHeight: 260,
                        showToolbar: true,
                        showSourceToggle: true,
                        pendingInsertText: $pendingCitationInsert,
                        pendingInsertAppendIfUntouched: true,
                        stealFocusOnPendingInsert: false,
                        onOpenEntity: { kind, id in
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            if kind == "task" {
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                Task { await store.openTaskInspector(taskId: id, in: .reports) }
                            } else if kind == "inbox" {
                                store.openFromNotificationURL("/inbox/\(id)")
                            }
                        },
                        onOpenVitalURL: { routePath in
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            store.openFromNotificationURL(routePath)
                        },
                        resolveUploadURL: { attId in
                            await store.resolveUploadURL(attachmentId: attId)
                        },
                        onUploadAttachment: { data, mime, name in
                            guard store.sessionGeneration == editingSession else { return nil }
                            return await store.uploadEditorAttachment(
                                data: data,
                                mime: mime,
                                filename: name,
                                ownerType: "report",
                                ownerId: report.id
                            )
                        },
                        onUploadError: { store.showToast($0, isError: true) },
                        surfaceStyle: .paper
                    )
                    .id(report.id)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            editingSession = store.sessionGeneration
            isDisappeared = false
            loadReport(report)
        }
        .onChange(of: report.revision) { _, newRev in
            guard !isHydrating, !saving, newRev != baseRevision else { return }
            if let savedAt = lastDraftSavedAt,
               store.reportLastFlushedSavedAt[report.id] == savedAt {
                baseRevision = newRev
                dirty = false
                recoveredDraft = false
                lastDraftSavedAt = nil
                return
            }
            if !dirty {
                loadReport(report)
            } else {
                store.setReportConflict("复盘已在其他设备修改（最新 v\(newRev)），可复制本机内容或加载服务端版", for: report.id)
            }
        }
        .onChange(of: store.online) { _, isOnline in
            if isOnline && dirty && !saving && store.reportConflict(for: report.id) == nil {
                scheduleAutoSave(delayNs: 600_000_000)
            }
        }
        .onChange(of: inlineReviewAvailable) { _, available in
            if available && showReviewPopover {
                showReviewPopover = false
            }
        }
        .onChange(of: pendingInsertToken?.nonce) { _, _ in
            guard let req = pendingInsertToken else { return }
            pendingInsertToken = nil
            insertToken(req.token)
        }
        .onDisappear {
            isDisappeared = true
            autoSave.cancel()
            guard store.isAuthenticated, store.sessionGeneration == editingSession else { return }
            let hasEdits = dirty || (baseRevision == report.revision && (editTitle != report.title || editBody != report.bodyMd))
            if hasEdits {
                if !saving && store.reportConflict(for: report.id) == nil {
                    let savedAt = persistLocalDraft(immediate: true)
                    let cleanTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanTitle.isEmpty {
                        store.flushDetachedReportEdit(
                            reportId: report.id,
                            periodType: report.type.rawValue,
                            periodKey: report.periodStart,
                            content: editBody,
                            baseUpdatedAt: report.updatedAt,
                            title: cleanTitle,
                            baseRevision: baseRevision,
                            draftSavedAt: savedAt
                        )
                    }
                } else if saving,
                          let existing = store.latestReportDraft(reportId: report.id),
                          existing.savedAt == lastDraftSavedAt {
                    // Flush existing draft to disk without changing `savedAt` so in-flight `save` can match & clear cleanly.
                    store.saveReportDraft(
                        reportId: report.id,
                        title: existing.title,
                        bodyMd: existing.bodyMd,
                        baseRevision: existing.baseRevision,
                        immediate: true,
                        savedAt: existing.savedAt
                    )
                } else {
                    persistLocalDraft(immediate: true)
                }
            }
        }
    }

    private func resolvePreviewEntity(kind: String, id: String) -> (title: String, isDone: Bool)? {
        if let review = store.selectedReportReview, review.reportId == report.id {
            if kind == "task" {
                if let t = review.completed.first(where: { $0.completionId != nil && $0.taskId == id }) {
                    return (t.title, t.status == .done)
                }
                if let t = review.carried.first(where: { $0.taskId == id }) {
                    return (t.title, t.status == .done)
                }
            } else if kind == "inbox" {
                if let i = review.captured.first(where: { $0.inboxId == id }) {
                    return (i.title, false)
                }
            }
        }
        return store.resolvedEntityChip(kind: kind, id: id)
    }

    private func insertToken(_ token: String) {
        if editBody.contains(token) {
            store.showToast("正文中已包含该引用")
            return
        }
        if !previewMode {
            pendingCitationInsert = token + "\n"
            store.showToast("已插入引用到复盘正文")
            return
        }
        if editBody.isEmpty {
            editBody = token + "\n"
        } else if editBody.hasSuffix("\n") {
            editBody += token + "\n"
        } else {
            editBody += "\n" + token + "\n"
        }
        onBodyOrTitleEdited()
        store.showToast("已插入引用到复盘正文")
    }

    @discardableResult
    private func persistLocalDraft(immediate: Bool) -> Date {
        let now = Date()
        lastDraftSavedAt = now
        store.saveReportDraft(
            reportId: report.id,
            title: editTitle,
            bodyMd: editBody,
            baseRevision: baseRevision,
            immediate: immediate,
            savedAt: now
        )
        return now
    }

    private func loadReport(_ src: VitalReport) {
        hydrationToken += 1
        let token = hydrationToken
        isHydrating = true
        if let draft = store.latestReportDraft(reportId: src.id) {
            baseRevision = draft.baseRevision
            lastDraftSavedAt = draft.savedAt
            editTitle = draft.title
            editBody = draft.bodyMd
            recoveredDraft = true
            dirty = true
        } else {
            baseRevision = src.revision
            lastDraftSavedAt = nil
            editTitle = src.title
            editBody = src.bodyMd
            recoveredDraft = false
            dirty = false
        }
        DispatchQueue.main.async {
            if hydrationToken == token {
                isHydrating = false
            }
        }
    }

    private func runFillSummary() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task {
            guard store.sessionGeneration == editingSession else { return }
            autoSave.cancel()
            let sentVersion = editVersion
            let hasDirtyEdits = dirty || editTitle != report.title || editBody != report.bodyMd
            saving = true
            defer { if !isDisappeared { saving = false } }
            let (updated, didFill) = await store.fillCurrentReport(
                report,
                dirtyTitle: hasDirtyEdits ? editTitle : nil,
                dirtyBody: hasDirtyEdits ? editBody : nil,
                baseRevision: baseRevision
            )
            guard !isDisappeared, store.sessionGeneration == editingSession else { return }
            if didFill, let updated {
                loadReport(updated)
            } else if let preSaved = updated {
                baseRevision = preSaved.revision
                if editVersion == sentVersion && store.reportConflict(for: report.id) == nil {
                    dirty = false
                    recoveredDraft = false
                    lastDraftSavedAt = nil
                    store.clearReportDraft(reportId: report.id)
                } else if dirty {
                    persistLocalDraft(immediate: false)
                }
            }
        }
    }

    private func runAIGenerate() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task {
            guard store.sessionGeneration == editingSession else { return }
            autoSave.cancel()
            let sentVersion = editVersion
            let hasDirtyEdits = dirty || editTitle != report.title || editBody != report.bodyMd
            saving = true
            defer { if !isDisappeared { saving = false } }
            if let updated = await store.generateCurrentReportAI(
                report,
                dirtyTitle: hasDirtyEdits ? editTitle : nil,
                dirtyBody: hasDirtyEdits ? editBody : nil,
                baseRevision: baseRevision
            ) {
                guard !isDisappeared, store.sessionGeneration == editingSession else { return }
                baseRevision = updated.revision
                // Reset dirty/recoveredDraft after pre-save so the async AI worker's WS revision push
                // loads cleanly instead of triggering a false 409 conflict banner!
                if editVersion == sentVersion && store.reportConflict(for: report.id) == nil {
                    dirty = false
                    recoveredDraft = false
                    lastDraftSavedAt = nil
                    store.clearReportDraft(reportId: report.id)
                }
            }
        }
    }

    private func onBodyOrTitleEdited() {
        guard !isHydrating, store.sessionGeneration == editingSession else { return }
        editVersion += 1
        if !saving && editTitle == report.title && editBody == report.bodyMd {
            autoSave.cancel()
            dirty = false
            recoveredDraft = false
            lastDraftSavedAt = nil
            store.clearReportDraft(reportId: report.id)
            return
        }
        dirty = true
        persistLocalDraft(immediate: false)
        scheduleAutoSave()
    }

    private func scheduleAutoSave(delayNs: UInt64 = 2_000_000_000) {
        autoSave.schedule(after: delayNs) {
            guard store.sessionGeneration == editingSession, !isDisappeared, dirty, !saving, store.reportConflict(for: report.id) == nil,
                  !editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await save(silent: true)
        }
    }

    private func save(silent: Bool) async {
        guard store.sessionGeneration == editingSession else { return }
        if !silent {
            VitalMarkdownEditorRegistry.commitActiveIME()
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        if saving {
            pendingSaveAfterInFlight = true
            pendingSaveSilent = pendingSaveSilent && silent
            return
        }
        let cleanTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            if !silent { store.showToast("复盘标题不能为空", isError: true) }
            return
        }
        let hasChanges = dirty || recoveredDraft || cleanTitle != report.title || editBody != report.bodyMd
        if !hasChanges {
            if !silent { store.showToast("已是最新，无需保存") }
            return
        }
        autoSave.cancel()
        let sentVersion = editVersion
        let savedAtBefore = lastDraftSavedAt
        saving = true
        let saved = await store.saveReport(
            report,
            title: cleanTitle,
            bodyMd: editBody,
            baseRevision: baseRevision,
            silentToast: silent,
            clearDraft: false
        )
        guard store.sessionGeneration == editingSession else { return }

        if isDisappeared {
            if let saved {
                if editVersion == sentVersion && !pendingSaveAfterInFlight {
                    if savedAtBefore == nil || store.latestReportDraft(reportId: report.id)?.savedAt == savedAtBefore {
                        store.clearReportDraft(reportId: report.id)
                    }
                } else if (lastDraftSavedAt == nil || store.latestReportDraft(reportId: report.id)?.savedAt == lastDraftSavedAt),
                          store.reportConflict(for: report.id) == nil {
                    let latestTitle = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !latestTitle.isEmpty {
                        let now = Date()
                        store.saveReportDraft(
                            reportId: report.id,
                            title: latestTitle,
                            bodyMd: editBody,
                            baseRevision: saved.revision,
                            immediate: true,
                            savedAt: now
                        )
                        store.flushDetachedReportEdit(
                            reportId: report.id,
                            periodType: report.type.rawValue,
                            periodKey: report.periodStart,
                            content: editBody,
                            baseUpdatedAt: saved.updatedAt,
                            title: latestTitle,
                            baseRevision: saved.revision,
                            draftSavedAt: now
                        )
                    }
                }
            }
            return
        }

        saving = false

        if let saved {
            baseRevision = saved.revision
            if editVersion == sentVersion && !pendingSaveAfterInFlight {
                // Do NOT call `loadReport` on self-save — avoids `isHydrating` swallowing fast subsequent keystrokes.
                dirty = false
                recoveredDraft = false
                lastDraftSavedAt = nil
                if savedAtBefore == nil || store.latestReportDraft(reportId: report.id)?.savedAt == savedAtBefore {
                    store.clearReportDraft(reportId: report.id)
                }
            } else {
                let runImmediately = pendingSaveAfterInFlight
                let nextSilent = pendingSaveSilent
                pendingSaveAfterInFlight = false
                pendingSaveSilent = true
                persistLocalDraft(immediate: false)
                if runImmediately && store.reportConflict(for: report.id) == nil {
                    await save(silent: nextSilent)
                } else {
                    scheduleAutoSave(delayNs: 1_000_000_000)
                }
            }
        } else {
            pendingSaveAfterInFlight = false
            pendingSaveSilent = true
        }
    }
}
