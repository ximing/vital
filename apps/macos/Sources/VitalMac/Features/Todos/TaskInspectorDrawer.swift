import AppKit
import SwiftUI

/// Reusable right-side task inspector drawer shared across `TodayView`, `ScheduleView`, `InboxView`, and `ReportsView`.
/// Reuses `TaskDetailEditor` directly with zero duplicated editor logic:
/// - Zero idle overhead: when closed, returns `content` directly with no `GeometryReader` wrapper.
/// - Wide windows (`>= 980pt` content width): docks as a non-occluding split-pane alongside `content` so left views stay 100% visible & clickable.
/// - Narrow windows (`< 980pt` content width): presents as a floating trailing card without an opaque click-blocking scrim.
/// - Escape dismissal is handled centrally in `VitalApp.handleLocalKeyDown` (IME & child-popover safe).
struct TaskInspectorDrawerModifier: ViewModifier {
    @ObservedObject var store: VitalStore
    let section: AppSection

    @ViewBuilder
    func body(content: Content) -> some View {
        let isOpen = store.isInspectorOpen(in: section)
        if !isOpen {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                if geo.size.width >= 980 {
                    let drawerWidth = min(460, max(380, geo.size.width * 0.39))
                    HStack(spacing: 0) {
                        content
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        Divider()
                            .overlay(Theme.hairline)
                        drawerBody
                            .frame(width: drawerWidth)
                            .frame(maxHeight: .infinity)
                            .background(Theme.surface)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let drawerWidth = min(470, max(360, geo.size.width * 0.54))
                    ZStack(alignment: .trailing) {
                        content
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        drawerBody
                            .frame(width: drawerWidth)
                            .frame(maxHeight: .infinity)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Theme.hairline, lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.24), radius: 26, x: -6, y: 4)
                            .shadow(color: .black.opacity(0.08), radius: 6, x: -1, y: 1)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private var drawerBody: some View {
        if let inspected = store.inspectedTask(in: section) {
            TaskDetailEditor(
                task: inspected,
                store: store,
                isDrawer: true,
                onSelectTask: { targetId in
                    Task { await store.openTaskInspector(taskId: targetId, in: section) }
                },
                onOpenInTodos: {
                    let targetList = inspected.listId
                    let targetId = inspected.id
                    store.closeTaskInspector()
                    store.activeSection = .todos
                    Task { await store.openTaskDeepLink(listId: targetList, taskId: targetId) }
                },
                onClose: {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    withAnimation(.easeOut(duration: 0.16)) {
                        store.closeTaskInspector()
                    }
                }
            )
            .id(inspected.id)
        } else {
            VStack(spacing: 10) {
                HStack {
                    Spacer()
                    Button {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        store.closeTaskInspector()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .background(Theme.surfaceMuted.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("关闭详情 (Esc)")
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                Spacer()
                ProgressView("加载任务详情…")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
                Spacer()
            }
        }
    }
}

extension View {
    /// Mounts Vital's shared floating right-side task inspector drawer scoped to `section`.
    func taskInspectorDrawer(store: VitalStore, section: AppSection) -> some View {
        modifier(TaskInspectorDrawerModifier(store: store, section: section))
    }
}
