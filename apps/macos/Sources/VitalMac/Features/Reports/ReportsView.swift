import AppKit
import SwiftUI

struct ReportsView: View {
    @ObservedObject var store: VitalStore
    @State private var editTitle: String = ""
    @State private var editBody: String = ""
    @State private var baseRevision: Int = 0
    @State private var previewMode: Bool = false
    @State private var showReviewSidebar: Bool = true
    @State private var saving: Bool = false
    @State private var dirty: Bool = false
    @State private var recoveredDraft: Bool = false
    @State private var isHydrating: Bool = true
    @State private var autoSaveTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 0) {
            leftListColumn
                .frame(width: 220)
                .background(Theme.canvas)

            Divider().overlay(Theme.hairline)

            editorColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)

            if showReviewSidebar, let review = store.selectedReportReview {
                Divider().overlay(Theme.hairline)
                reviewSidebar(review)
                    .frame(width: 248)
                    .background(Theme.canvas)
            }
        }
        .onChange(of: store.selectedReport?.id) { _, _ in
            if let rep = store.selectedReport {
                loadReport(rep)
            }
        }
        .onChange(of: store.selectedReport?.revision) { _, newRev in
            guard let rep = store.selectedReport, !isHydrating, !saving, let newRev, newRev != baseRevision else { return }
            if !dirty {
                loadReport(rep)
            } else {
                store.reportConflictMessage = "复盘已在其他设备修改（最新 v\(newRev)），可复制本机内容或加载服务端版"
            }
        }
        .onAppear {
            if let rep = store.selectedReport {
                loadReport(rep)
            }
        }
        .onDisappear {
            autoSaveTask?.cancel()
            if dirty, let rep = store.selectedReport {
                store.saveReportDraft(reportId: rep.id, title: editTitle, bodyMd: editBody, baseRevision: baseRevision, immediate: true)
            }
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

                Picker("周期", selection: $store.reportPeriodType) {
                    ForEach(ReportPeriodType.allCases) { period in
                        Text(period.label.replacingOccurrences(of: "复盘", with: "")).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: store.reportPeriodType) { _, _ in
                    store.reportAnchorDate = Date()
                    Task { await store.refreshReports() }
                }

                // Period prev / current / next navigation
                HStack(spacing: 6) {
                    Button { store.shiftReportPeriod(-1) } label: {
                        Image(systemName: "chevron.left").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button("本期") {
                        store.reportAnchorDate = Date()
                        Task { await store.refreshReports() }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button { store.shiftReportPeriod(1) } label: {
                        Image(systemName: "chevron.right").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(!store.canShiftReportForward)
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
                                ForEach(ov.heatmap.suffix(28)) { cell in
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(cell.wrote ? Theme.accent : (cell.completed > 0 ? Theme.accent.opacity(0.35) : Theme.surfaceMuted))
                                        .frame(height: 10)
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
                            .background(active ? Theme.selected : Theme.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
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

    @ViewBuilder
    private var editorColumn: some View {
        if let report = store.selectedReport {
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

                    Button("填充汇总") {
                        Task {
                            await store.fillCurrentReport(
                                report,
                                dirtyTitle: dirty ? editTitle : nil,
                                dirtyBody: dirty ? editBody : nil,
                                baseRevision: baseRevision
                            )
                            if let updated = store.selectedReport { loadReport(updated) }
                        }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                    if report.type == .daily {
                        Button {
                            Task { await store.generateCurrentReportAI(report) }
                        } label: {
                            Label("AI 生成", systemImage: "sparkles")
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Button(previewMode ? "编辑" : "预览") {
                        previewMode.toggle()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                    Button {
                        showReviewSidebar.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(showReviewSidebar ? Theme.accent : Theme.muted)
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .help("切换本期回顾与引用面板")

                    Button {
                        Task { await save(report, silent: false) }
                    } label: {
                        if saving {
                            ProgressView().controlSize(.small).tint(Theme.onAccent)
                        } else {
                            Text("保存")
                        }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("立即保存 (⌘↩)")
                    .disabled(saving)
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
                            Task {
                                await store.openReport(id: report.id)
                                if let fresh = store.selectedReport {
                                    store.clearReportDraft(reportId: fresh.id)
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
                        .onChange(of: editTitle) { _, _ in onBodyOrTitleEdited(for: report) }

                    if previewMode {
                        ScrollView {
                            MarkdownDocumentView(
                                markdown: editBody,
                                fontSize: 14.5,
                                embeds: mergedEmbeds(for: report),
                                onOpenEntity: { kind, id in
                                    if kind == "task" {
                                        store.openFromNotificationURL("/todos?task=\(id)")
                                    } else if kind == "inbox" {
                                        store.openFromNotificationURL("/inbox/\(id)")
                                    }
                                }
                            )
                            .padding(.vertical, 6)
                        }
                    } else {
                        NativeTextEditor(
                            text: $editBody,
                            fontSize: 14,
                            placeholder: "写下本期的完成情况、反思与下阶段计划…（停输自动保存，或从右侧插入任务/收集引用）",
                            onCommit: {
                                Task { await save(report, silent: false) }
                            }
                        )
                        .padding(8)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                        .onChange(of: editBody) { _, _ in onBodyOrTitleEdited(for: report) }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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
        }
    }

    /// Merges server-hydrated `report.embeds` with `selectedReportReview` so freshly clicked `+ 引用` resolves immediately in Preview.
    private func mergedEmbeds(for report: VitalReport) -> ReportEmbeds {
        var taskMap = report.embeds?.tasks ?? [:]
        var inboxMap = report.embeds?.inbox ?? [:]
        if let review = store.selectedReportReview {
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

    private func reviewSidebar(_ review: ReportReview) -> some View {
        // Server places completed habits in `review.completed` with `completionId == nil` and `taskId == habitId`.
        // Exclude those from task citation chips because `[[task:<habitId>]]` cannot resolve on the server.
        let realCompletedTasks = review.completed.filter { $0.completionId != nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("本期回顾与引用")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Theme.ink)

                if !realCompletedTasks.isEmpty {
                    reviewGroupHeader("已完成任务（\(realCompletedTasks.count)）")
                    ForEach(realCompletedTasks.prefix(15)) { t in
                        reviewInsertRow(icon: "checkmark.circle.fill", color: Theme.accent, title: t.title) {
                            insertEntityToken(kind: "task", id: t.taskId)
                        }
                    }
                }

                if !review.carried.isEmpty {
                    reviewGroupHeader("顺延 / 待推进（\(review.carried.count)）")
                    ForEach(review.carried.prefix(10)) { t in
                        reviewInsertRow(icon: "arrow.uturn.right.circle", color: Theme.warning, title: t.title) {
                            insertEntityToken(kind: "task", id: t.taskId)
                        }
                    }
                }

                if !review.captured.isEmpty {
                    reviewGroupHeader("本期收集（\(review.captured.count)）")
                    ForEach(review.captured.prefix(10)) { item in
                        reviewInsertRow(icon: "doc.text", color: Theme.muted, title: item.title) {
                            insertEntityToken(kind: "inbox", id: item.inboxId)
                        }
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
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
                    }
                }

                if review.completed.isEmpty && review.carried.isEmpty && review.captured.isEmpty && review.habitProgress.isEmpty {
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

    private func reviewInsertRow(icon: String, color: Color, title: String, onInsert: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button("+ 引用") { onInsert() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Theme.selected, in: RoundedRectangle(cornerRadius: 5))
        }
        .padding(7)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func insertEntityToken(kind: String, id: String) {
        let token = "[[\(kind):\(id)]]"
        if editBody.contains(token) {
            store.showToast("正文中已包含该引用")
            return
        }
        if editBody.isEmpty {
            editBody = token + "\n"
        } else if editBody.hasSuffix("\n") {
            editBody += token + "\n"
        } else {
            editBody += "\n" + token + "\n"
        }
        if let report = store.selectedReport {
            onBodyOrTitleEdited(for: report)
        }
        store.showToast("已插入引用到复盘正文")
    }

    private func loadReport(_ report: VitalReport) {
        isHydrating = true
        if let draft = store.latestReportDraft(reportId: report.id) {
            baseRevision = draft.baseRevision
            editTitle = draft.title
            editBody = draft.bodyMd
            recoveredDraft = true
            dirty = true
        } else {
            baseRevision = report.revision
            editTitle = report.title
            editBody = report.bodyMd
            recoveredDraft = false
            dirty = false
        }
        DispatchQueue.main.async {
            isHydrating = false
        }
    }

    private func onBodyOrTitleEdited(for report: VitalReport) {
        guard !isHydrating else { return }
        if editTitle == report.title && editBody == report.bodyMd {
            dirty = false
            store.clearReportDraft(reportId: report.id)
            return
        }
        dirty = true
        store.saveReportDraft(reportId: report.id, title: editTitle, bodyMd: editBody, baseRevision: baseRevision, immediate: false)
        autoSaveTask?.cancel()
        autoSaveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, dirty, !saving, store.reportConflictMessage == nil,
                  let current = store.selectedReport, current.id == report.id else { return }
            await save(current, silent: true)
        }
    }

    private func save(_ report: VitalReport, silent: Bool) async {
        autoSaveTask?.cancel()
        saving = true
        defer { saving = false }
        if let saved = await store.saveReport(report, title: editTitle, bodyMd: editBody, baseRevision: baseRevision, silentToast: silent) {
            dirty = false
            recoveredDraft = false
            loadReport(saved)
        }
    }
}
