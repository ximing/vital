import SwiftUI

struct ReportsView: View {
    @ObservedObject var store: VitalStore
    @State private var editTitle: String = ""
    @State private var editBody: String = ""
    @State private var previewMode: Bool = false
    @State private var saving: Bool = false
    @State private var dirty: Bool = false
    @State private var recoveredDraft: Bool = false
    @State private var isHydrating: Bool = true

    var body: some View {
        HStack(spacing: 0) {
            leftListColumn
                .frame(width: 268)
                .background(Theme.canvas)

            Divider().overlay(Theme.hairline)

            editorColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.surface)
        }
        .onChange(of: store.selectedReport?.id) { _, _ in
            if let rep = store.selectedReport {
                loadReport(rep)
            }
        }
        .onAppear {
            if let rep = store.selectedReport {
                loadReport(rep)
            }
        }
    }

    private var leftListColumn: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("回顾与复盘")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.ink)

                Picker("周期", selection: $store.reportPeriodType) {
                    ForEach(ReportPeriodType.allCases) { period in
                        Text(period.label.replacingOccurrences(of: "复盘", with: "")).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: store.reportPeriodType) { _, _ in
                    Task { await store.refreshReports() }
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
                                    Text("\(item.periodStart) ~ \(item.periodEnd)")
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(Theme.tertiary)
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
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(report.type.label) · v\(report.revision)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                        Text("\(report.periodStart) 至 \(report.periodEnd)")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(Theme.muted)
                    }

                    if recoveredDraft {
                        Text("已恢复本机草稿")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.warning)
                    } else if dirty {
                        Text("未保存")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.muted)
                    }

                    Spacer()

                    Button("填充本期汇总") {
                        Task {
                            await store.fillCurrentReport(report)
                            if let updated = store.selectedReport { loadReport(updated) }
                        }
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button {
                        Task { await store.generateCurrentReportAI(report) }
                    } label: {
                        Label("AI 生成", systemImage: "sparkles")
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button(previewMode ? "继续编辑" : "预览") {
                        previewMode.toggle()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))

                    Button {
                        Task { await save(report) }
                    } label: {
                        if saving {
                            ProgressView().controlSize(.small).tint(Theme.onAccent)
                        } else {
                            Text("保存 (⌘↵)")
                        }
                    }
                    .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    .disabled(saving)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

                if let conflict = store.reportConflictMessage {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.danger)
                        Text("版本冲突：\(conflict)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.danger)
                        Spacer()
                        Button("重新加载服务端版本") {
                            Task {
                                await store.openReport(id: report.id)
                                if let fresh = store.selectedReport {
                                    store.clearReportDraft(reportId: fresh.id)
                                    loadReport(fresh)
                                }
                            }
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Theme.dangerSoft)
                }

                Divider().overlay(Theme.hairline)

                VStack(alignment: .leading, spacing: 12) {
                    TextField("复盘标题", text: $editTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .onChange(of: editTitle) { _, _ in cacheDraft(for: report) }

                    if previewMode {
                        ScrollView {
                            MarkdownDocumentView(markdown: editBody, fontSize: 14.5)
                                .padding(.vertical, 6)
                        }
                    } else {
                        NativeTextEditor(
                            text: $editBody,
                            fontSize: 14,
                            placeholder: "写下本期的完成情况、反思与下阶段计划…（支持 Markdown，⌘↵ 保存）",
                            onCommit: {
                                Task { await save(report) }
                            }
                        )
                        .padding(8)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                        .onChange(of: editBody) { _, _ in cacheDraft(for: report) }
                    }
                }
                .padding(20)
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

    private func loadReport(_ report: VitalReport) {
        isHydrating = true
        if let draft = store.reportDrafts[report.id] {
            editTitle = draft.title
            editBody = draft.bodyMd
            recoveredDraft = true
            dirty = true
        } else {
            editTitle = report.title
            editBody = report.bodyMd
            recoveredDraft = false
            dirty = false
        }
        DispatchQueue.main.async {
            isHydrating = false
        }
    }

    private func cacheDraft(for report: VitalReport) {
        guard !isHydrating else { return }
        if editTitle == report.title && editBody == report.bodyMd { return }
        dirty = true
        store.saveReportDraft(reportId: report.id, title: editTitle, bodyMd: editBody, baseRevision: report.revision)
    }

    private func save(_ report: VitalReport) async {
        saving = true
        defer { saving = false }
        if let saved = await store.saveReport(report, title: editTitle, bodyMd: editBody) {
            dirty = false
            recoveredDraft = false
            loadReport(saved)
        }
    }
}
