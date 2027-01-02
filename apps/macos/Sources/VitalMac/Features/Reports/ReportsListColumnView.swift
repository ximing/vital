import AppKit
import SwiftUI

struct ReportsListColumnView: View {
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

struct ReportListRowView: View, Equatable {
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
