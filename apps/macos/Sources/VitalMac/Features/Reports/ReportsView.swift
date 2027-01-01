import AppKit
import SwiftUI

struct ReportsView: View {
    @ObservedObject var store: VitalStore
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
                leftListColumn
                    .frame(width: 210)
                    .background(Theme.canvas)

                Divider().overlay(Theme.hairline)

                if let report = store.selectedReport {
                    ReportEditorPane(
                        report: report,
                        store: store,
                        compactToolbar: editorWidth < 520,
                        inlineReviewAvailable: inlineReviewAvailable,
                        showReviewSidebar: $showReviewSidebar,
                        showReviewPopover: $showReviewPopover,
                        pendingInsertToken: $pendingInsertToken,
                        reviewContent: { review in
                            reviewSidebar(review)
                        }
                    )
                    .id(report.id)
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

                if canShowReviewPane,
                   let selectedId = store.selectedReport?.id,
                   let review = store.selectedReportReview,
                   review.reportId == selectedId {
                    Divider().overlay(Theme.hairline)
                    reviewSidebar(review)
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

    private var leftListColumn: some View {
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
                HStack(spacing: 6) {
                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        store.shiftReportPeriod(-1)
                    } label: {
                        Image(systemName: "chevron.left").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button("本期") {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        store.reportAnchorDate = Date()
                        Task { await store.refreshReports() }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        store.shiftReportPeriod(1)
                    } label: {
                        Image(systemName: "chevron.right").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(!store.canShiftReportForward)
                    .opacity(store.canShiftReportForward ? 1.0 : 0.45)
                }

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
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                }
            }
            .padding(14)

            Divider().overlay(Theme.hairline)

            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(store.reportList) { item in
                        let active = store.selectedReport?.id == item.id
                        let hasDraft = store.reportDrafts[item.id] != nil
                        Button {
                            VitalMarkdownEditorRegistry.commitActiveIME()
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            Task { await store.openReport(id: item.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.system(size: 13.5, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? Theme.accent : Theme.ink)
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
                            .vitalHover(cornerRadius: 8, active: active)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(active ? Theme.accent.opacity(0.32) : Theme.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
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
                .padding(10)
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

    private func reviewSidebar(_ review: ReportReview) -> some View {
        // Server places completed habits in `review.completed` with `completionId == nil` and `taskId == habitId`.
        let realCompletedTasks = review.completed.filter { $0.completionId != nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("本期回顾与引用")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Theme.ink)

                if !realCompletedTasks.isEmpty {
                    reviewGroupHeader("已完成任务（\(realCompletedTasks.count)）")
                    ForEach(realCompletedTasks.prefix(15)) { t in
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
                                showReviewPopover = false
                                Task { await store.openTaskInspector(taskId: t.taskId, in: .reports) }
                            },
                            onInsert: {
                                pendingInsertToken = (UUID(), "[[task:\(t.taskId)]]")
                            }
                        )
                    }
                }

                if !review.carried.isEmpty {
                    reviewGroupHeader("顺延 / 待推进（\(review.carried.count)）")
                    ForEach(review.carried.prefix(10)) { t in
                        let isInspecting = store.isInspectorOpen(in: .reports) && store.todayInspectorTaskId == t.taskId
                        reviewInsertRow(
                            icon: "arrow.uturn.right.circle",
                            color: Theme.warning,
                            title: t.title,
                            active: isInspecting,
                            helpText: t.deleted ? nil : "查看任务详情",
                            onOpen: t.deleted ? nil : {
                                VitalMarkdownEditorRegistry.commitActiveIME()
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                showReviewPopover = false
                                Task { await store.openTaskInspector(taskId: t.taskId, in: .reports) }
                            },
                            onInsert: {
                                pendingInsertToken = (UUID(), "[[task:\(t.taskId)]]")
                            }
                        )
                    }
                }

                if !review.captured.isEmpty {
                    reviewGroupHeader("本期收集（\(review.captured.count)）")
                    ForEach(review.captured.prefix(10)) { item in
                        reviewInsertRow(
                            icon: "doc.text",
                            color: Theme.muted,
                            title: item.title,
                            helpText: "在收集箱打开",
                            onOpen: {
                                VitalMarkdownEditorRegistry.commitActiveIME()
                                NSApp.keyWindow?.makeFirstResponder(nil)
                                showReviewPopover = false
                                store.openFromNotificationURL("/inbox/\(item.inboxId)")
                            },
                            onInsert: {
                                pendingInsertToken = (UUID(), "[[inbox:\(item.inboxId)]]")
                            }
                        )
                    }
                }

                if !review.habitProgress.isEmpty {
                    reviewGroupHeader("习惯进度")
                    ForEach(review.habitProgress) { h in
                        HStack {
                            Text(h.title)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            Text(h.target.map { "\(h.done)/\($0)" } ?? "\(h.done) 次")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.accent)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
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
            .padding(.top, 2)
    }

    private func reviewInsertRow(
        icon: String,
        color: Color,
        title: String,
        active: Bool = false,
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
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .vitalHover(cornerRadius: 6, active: active)
                }
                .buttonStyle(.plain)
                .help(helpText ?? "")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 12))
                        .foregroundStyle(color)
                    Text(title)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button("+ 引用") { onInsert() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Theme.selected, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .fixedSize(horizontal: true, vertical: false)
                .help("插入引用到复盘正文")
        }
        .padding(.leading, 3)
        .padding(.trailing, 7)
        .padding(.vertical, 3)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Isolated report editor subview keyed by `.id(report.id)`:
/// - Typing never re-renders the 50-row report list or review sidebar
/// - Each report gets a clean `NativeTextEditor` UndoManager so `⌘Z` can never overwrite another report
private struct ReportEditorPane<ReviewContent: View>: View {
    let report: VitalReport
    @ObservedObject var store: VitalStore
    var compactToolbar: Bool = false
    var inlineReviewAvailable: Bool = true
    @Binding var showReviewSidebar: Bool
    @Binding var showReviewPopover: Bool
    @Binding var pendingInsertToken: (nonce: UUID, token: String)?
    @ViewBuilder var reviewContent: (ReportReview) -> ReviewContent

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
    @State private var editVersion: Int = 0
    @State private var autoSaveTask: Task<Void, Never>?
    @State private var pendingCitationInsert: String? = nil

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
                    .background(Theme.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                            reviewButtonActive ? Theme.selected : Theme.surfaceMuted,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(reviewButtonActive ? Theme.accent.opacity(0.35) : .clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help("切换本期回顾与引用面板")
                .popover(isPresented: $showReviewPopover, arrowEdge: .bottom) {
                    if let review = store.selectedReportReview, review.reportId == report.id {
                        reviewContent(review)
                            .frame(width: 280, height: 420)
                            .background(Theme.canvas)
                    } else {
                        Text("正在加载本期回顾…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.muted)
                            .padding(16)
                            .frame(width: 240)
                            .background(Theme.canvas)
                    }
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
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            if let conflict = store.reportConflictMessage {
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
                            autoSaveTask?.cancel()
                            saving = true
                            defer { saving = false }
                            await store.openReport(id: report.id)
                            if let fresh = store.selectedReport, fresh.id == report.id {
                                store.clearReportDraft(reportId: fresh.id)
                                store.reportConflictMessage = nil
                                loadReport(fresh)
                            }
                        }
                    }
                    .buttonStyle(VitalDangerButtonStyle(compact: true))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Theme.dangerSoft)
            }

            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 12) {
                TextField("复盘标题", text: $editTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: editTitle) { _, _ in onBodyOrTitleEdited() }

                if previewMode {
                    ScrollView {
                        MarkdownDocumentView(
                            markdown: editBody,
                            fontSize: 14.5,
                            embeds: mergedEmbeds(),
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
                            }
                        )
                        .padding(.vertical, 6)
                    }
                } else {
                    VitalMarkdownEditor(
                        text: $editBody,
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
                            await store.uploadEditorAttachment(
                                data: data,
                                mime: mime,
                                filename: name,
                                ownerType: "report",
                                ownerId: report.id
                            )
                        },
                        onUploadError: { store.showToast($0, isError: true) }
                    )
                    .id(report.id)
                    .onChange(of: editBody) { _, _ in onBodyOrTitleEdited() }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { loadReport(report) }
        .onChange(of: report.revision) { _, newRev in
            guard !isHydrating, !saving, newRev != baseRevision else { return }
            if !dirty {
                loadReport(report)
            } else {
                store.reportConflictMessage = "复盘已在其他设备修改（最新 v\(newRev)），可复制本机内容或加载服务端版"
            }
        }
        .onChange(of: store.online) { _, isOnline in
            if isOnline && dirty && !saving && store.reportConflictMessage == nil {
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
            autoSaveTask?.cancel()
            if dirty {
                store.saveReportDraft(reportId: report.id, title: editTitle, bodyMd: editBody, baseRevision: baseRevision, immediate: true)
                if !saving && store.reportConflictMessage == nil && !editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    store.flushDetachedReportEdit(
                        reportId: report.id,
                        periodType: report.type.rawValue,
                        periodKey: report.periodStart,
                        content: editBody,
                        baseUpdatedAt: report.updatedAt
                    )
                }
            }
        }
    }

    private func mergedEmbeds() -> ReportEmbeds {
        var taskMap = report.embeds?.tasks ?? [:]
        var inboxMap = report.embeds?.inbox ?? [:]
        if let review = store.selectedReportReview, review.reportId == report.id {
            for t in review.completed where t.completionId != nil {
                if taskMap[t.taskId] == nil {
                    taskMap[t.taskId] = ReportTaskEmbed(id: t.taskId, title: t.title, status: t.status, deletedAt: nil)
                }
            }
            for t in review.carried {
                if taskMap[t.taskId] == nil {
                    taskMap[t.taskId] = ReportTaskEmbed(id: t.taskId, title: t.title, status: t.status, deletedAt: t.deleted ? "deleted" : nil)
                }
            }
            for i in review.captured {
                if inboxMap[i.inboxId] == nil {
                    inboxMap[i.inboxId] = ReportInboxEmbed(id: i.inboxId, title: i.title, status: i.status, deletedAt: nil)
                }
            }
        }
        return ReportEmbeds(tasks: taskMap, inbox: inboxMap)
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

    private func loadReport(_ src: VitalReport) {
        isHydrating = true
        if let draft = store.latestReportDraft(reportId: src.id) {
            baseRevision = draft.baseRevision
            editTitle = draft.title
            editBody = draft.bodyMd
            recoveredDraft = true
            dirty = true
        } else {
            baseRevision = src.revision
            editTitle = src.title
            editBody = src.bodyMd
            recoveredDraft = false
            dirty = false
        }
        DispatchQueue.main.async {
            isHydrating = false
        }
    }

    private func runFillSummary() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task {
            autoSaveTask?.cancel()
            let sentVersion = editVersion
            let hasDirtyEdits = dirty || editTitle != report.title || editBody != report.bodyMd
            saving = true
            defer { saving = false }
            let (updated, didFill) = await store.fillCurrentReport(
                report,
                dirtyTitle: hasDirtyEdits ? editTitle : nil,
                dirtyBody: hasDirtyEdits ? editBody : nil,
                baseRevision: baseRevision
            )
            if didFill, let updated {
                loadReport(updated)
            } else if let preSaved = updated {
                baseRevision = preSaved.revision
                if editVersion == sentVersion && store.reportConflictMessage == nil {
                    dirty = false
                    recoveredDraft = false
                    store.clearReportDraft(reportId: report.id)
                } else if dirty {
                    store.saveReportDraft(reportId: report.id, title: editTitle, bodyMd: editBody, baseRevision: baseRevision, immediate: false)
                }
            }
        }
    }

    private func runAIGenerate() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task {
            autoSaveTask?.cancel()
            let sentVersion = editVersion
            let hasDirtyEdits = dirty || editTitle != report.title || editBody != report.bodyMd
            saving = true
            defer { saving = false }
            if let updated = await store.generateCurrentReportAI(
                report,
                dirtyTitle: hasDirtyEdits ? editTitle : nil,
                dirtyBody: hasDirtyEdits ? editBody : nil,
                baseRevision: baseRevision
            ) {
                baseRevision = updated.revision
                // Reset dirty/recoveredDraft after pre-save so the async AI worker's WS revision push
                // loads cleanly instead of triggering a false 409 conflict banner!
                if editVersion == sentVersion && store.reportConflictMessage == nil {
                    dirty = false
                    recoveredDraft = false
                    store.clearReportDraft(reportId: report.id)
                }
            }
        }
    }

    private func onBodyOrTitleEdited() {
        guard !isHydrating else { return }
        editVersion += 1
        if editTitle == report.title && editBody == report.bodyMd {
            autoSaveTask?.cancel()
            dirty = false
            recoveredDraft = false
            store.clearReportDraft(reportId: report.id)
            return
        }
        dirty = true
        store.saveReportDraft(reportId: report.id, title: editTitle, bodyMd: editBody, baseRevision: baseRevision, immediate: false)
        scheduleAutoSave()
    }

    private func scheduleAutoSave(delayNs: UInt64 = 2_000_000_000) {
        autoSaveTask?.cancel()
        autoSaveTask = Task {
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, dirty, !saving, store.reportConflictMessage == nil,
                  !editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await save(silent: true)
        }
    }

    private func save(silent: Bool) async {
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
        autoSaveTask?.cancel()
        let sentVersion = editVersion
        saving = true
        let saved = await store.saveReport(
            report,
            title: cleanTitle,
            bodyMd: editBody,
            baseRevision: baseRevision,
            silentToast: silent,
            clearDraft: false
        )
        saving = false

        if let saved {
            baseRevision = saved.revision
            if editVersion == sentVersion && !pendingSaveAfterInFlight {
                // Do NOT call `loadReport` on self-save — avoids `isHydrating` swallowing fast subsequent keystrokes.
                dirty = false
                recoveredDraft = false
                store.clearReportDraft(reportId: report.id)
            } else {
                let runImmediately = pendingSaveAfterInFlight
                let nextSilent = pendingSaveSilent
                pendingSaveAfterInFlight = false
                pendingSaveSilent = true
                store.saveReportDraft(reportId: report.id, title: editTitle, bodyMd: editBody, baseRevision: baseRevision, immediate: false)
                if runImmediately && store.reportConflictMessage == nil {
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
