import AppKit
import SwiftUI

/// Reusable right-side task inspector drawer shared across `TodayView`, `ScheduleView`, `InboxView`, and `ReportsView`.
/// Reuses `TaskDetailEditor` directly with zero duplicated editor logic:
/// - Preserves structural identity: `content` stays in a single permanent layout slot whether the drawer is open or closed,
///   and `drawerBody` stays in a single slot across the `980pt` docked/floating threshold so editors and scroll state never reset.
/// - Wide windows (`>= 980pt` content width): docks as a non-occluding split-pane alongside `content` so left views stay 100% visible & clickable.
/// - Narrow windows (`< 980pt` content width): presents as a floating trailing card without an opaque click-blocking scrim.
/// - Escape dismissal is handled centrally in `VitalApp.handleLocalKeyDown` (IME & child-popover safe).
private struct TaskInspectorDockedKey: PreferenceKey {
    static let defaultValue: Bool? = nil

    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        if let next = nextValue() {
            value = next
        }
    }
}

private struct TaskInspectorSplitLayout: Layout {
    let dockedThreshold: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        if let width = proposal.width, let height = proposal.height,
           width.isFinite, height.isFinite {
            return CGSize(width: width, height: height)
        }
        let fallback = proposal.replacingUnspecifiedDimensions()
        guard let primary = subviews.first else {
            return fallback
        }
        let primarySize = primary.sizeThatFits(proposal)
        let resolvedWidth: CGFloat
        if let width = proposal.width, width.isFinite {
            resolvedWidth = width
        } else if primarySize.width.isFinite {
            resolvedWidth = primarySize.width
        } else {
            resolvedWidth = fallback.width
        }
        let resolvedHeight: CGFloat
        if let height = proposal.height, height.isFinite {
            resolvedHeight = height
        } else if primarySize.height.isFinite {
            resolvedHeight = primarySize.height
        } else {
            resolvedHeight = fallback.height
        }
        return CGSize(width: resolvedWidth, height: resolvedHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let primary = subviews.first else { return }
        guard subviews.count >= 2 else {
            primary.place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
            )
            return
        }

        let drawer = subviews[1]
        if bounds.width >= dockedThreshold {
            let drawerWidth = min(460, max(380, bounds.width * 0.39))
            let contentWidth = max(0, bounds.width - drawerWidth)
            primary.place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: contentWidth, height: bounds.height)
            )
            drawer.place(
                at: CGPoint(x: bounds.minX + contentWidth, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: drawerWidth, height: bounds.height)
            )
        } else {
            primary.place(
                at: bounds.origin,
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
            )
            let rawDrawerWidth = min(470, max(360, bounds.width * 0.54))
            let inset: CGFloat = 10
            let drawerWidth = min(rawDrawerWidth, max(280, bounds.width - inset * 2))
            let drawerHeight = max(120, bounds.height - inset * 2)
            drawer.place(
                at: CGPoint(x: bounds.maxX - inset - drawerWidth, y: bounds.minY + inset),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: drawerWidth, height: drawerHeight)
            )
        }
    }
}

struct TaskInspectorDrawerModifier: ViewModifier {
    private static let dockedThreshold: CGFloat = 980

    let store: VitalStore
    let section: AppSection
    @State private var isDocked: Bool = true

    func body(content: Content) -> some View {
        let isOpen = store.isInspectorOpen(in: section)
        TaskInspectorSplitLayout(dockedThreshold: Self.dockedThreshold) {
            content
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)

            if isOpen {
                TaskInspectorDrawerContainer(store: store, section: section, isDocked: isDocked)
                    .zIndex(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: TaskInspectorDockedKey.self,
                    value: proxy.size.width > 0 ? (proxy.size.width >= Self.dockedThreshold) : nil
                )
            }
        )
        .onPreferenceChange(TaskInspectorDockedKey.self) { nextDocked in
            guard let nextDocked else { return }
            Task { @MainActor in
                if isDocked != nextDocked { isDocked = nextDocked }
            }
        }
    }
}

private struct TaskInspectorDrawerContainer: View {
    let store: VitalStore
    let section: AppSection
    let isDocked: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isDocked ? 0 : 14, style: .continuous)
        drawerBody
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surface, in: shape)
            .clipShape(shape)
            .overlay {
                if !isDocked {
                    shape
                        .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .leading) {
                if isDocked {
                    VitalDivider(style: .pane, axis: .vertical)
                        .allowsHitTesting(false)
                }
            }
            .shadow(
                color: isDocked ? .clear : .black.opacity(0.16),
                radius: isDocked ? 0 : 24,
                x: isDocked ? 0 : -4,
                y: isDocked ? 0 : 6
            )
            .shadow(
                color: isDocked ? .clear : .black.opacity(0.06),
                radius: isDocked ? 0 : 6,
                x: isDocked ? 0 : -1,
                y: isDocked ? 0 : 1
            )
    }

    @ViewBuilder
    private var drawerBody: some View {
        if let inspected = store.inspectedTask(in: section) {
            TaskDetailEditor(
                task: inspected,
                store: store,
                isDrawer: true,
                onSelectTask: { targetId in
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    Task { await store.openTaskInspector(taskId: targetId, in: section) }
                },
                onOpenInTodos: {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    let targetList = inspected.listId
                    let targetId = inspected.id
                    store.closeTaskInspector()
                    store.activeSection = .todos
                    Task { await store.openTaskDeepLink(listId: targetList, taskId: targetId) }
                },
                onClose: {
                    VitalMarkdownEditorRegistry.commitActiveIME()
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    withAnimation(.easeOut(duration: 0.16)) {
                        store.closeTaskInspector()
                    }
                }
            )
            .id("\(store.sessionGeneration):\(inspected.id)")
        } else {
            VStack(spacing: 10) {
                HStack {
                    Spacer()
                    Button {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        store.closeTaskInspector()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 28, height: 28)
                            .vitalHover(cornerRadius: 8)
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
