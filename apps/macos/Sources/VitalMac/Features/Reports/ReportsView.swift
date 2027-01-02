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
