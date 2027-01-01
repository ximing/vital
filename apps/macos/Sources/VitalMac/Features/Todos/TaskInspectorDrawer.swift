import AppKit
import SwiftUI

/// Reusable non-blocking right-side floating task inspector drawer shared across `TodayView`, `ScheduleView`, and `InboxView`.
/// Reuses `TaskDetailEditor` directly with zero duplicated editor logic:
/// - Does NOT place an opaque click-blocking scrim over the left list, so clicking another task on the left
///   immediately hot-swaps the drawer in 1 single click.
/// - Pressing `Esc` or clicking `×` dismisses cleanly (and empty background clicks can also call `store.closeTaskInspector()`).
struct TaskInspectorDrawerModifier: ViewModifier {
    @ObservedObject var store: VitalStore
    let section: AppSection

    func body(content: Content) -> some View {
        let isOpen = store.isInspectorOpen(in: section)
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isOpen {
                    let drawerWidth = min(500, max(390, geo.size.width * 0.46))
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
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.18), value: isOpen)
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
                    .keyboardShortcut(.escape, modifiers: [])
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
