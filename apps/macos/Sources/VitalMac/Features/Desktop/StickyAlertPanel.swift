import AppKit
import Observation
import SwiftUI

private final class VitalFloatingAlertPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
@Observable
final class StickyAlertState {
    var items: [StickyAlertItem] = []

    func push(_ item: StickyAlertItem) {
        if items.contains(where: { $0.id == item.id }) { return }
        items.insert(item, at: 0)
    }

    func dismiss(id: String) {
        items.removeAll { $0.id == id }
    }

    func clearAll() {
        items.removeAll()
    }
}

/// Native AppKit `NSPanel` floating sticky alert matching Tauri's `notify-alert` (360×162, top-right, all spaces).
@MainActor
final class StickyAlertController: NSObject {
    static let panelSize = CGSize(width: 368, height: 168)
    let state = StickyAlertState()
    private var panel: VitalFloatingAlertPanel?
    private var attentionRequestId: Int?
    private var snoozeTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private let onOpenURL: (String) -> Void
    private let onCompleteTask: ((String) -> Void)?
    private let shouldStillPresent: ((StickyAlertItem) async -> Bool)?

    init(
        onOpenURL: @escaping (String) -> Void,
        onCompleteTask: ((String) -> Void)? = nil,
        shouldStillPresent: ((StickyAlertItem) async -> Bool)? = nil
    ) {
        self.onOpenURL = onOpenURL
        self.onCompleteTask = onCompleteTask
        self.shouldStillPresent = shouldStillPresent
        super.init()
    }

    func enqueue(_ item: StickyAlertItem) {
        snoozeTasks.removeValue(forKey: item.id)?.task.cancel()
        state.push(item)
        presentPanel()
        if let prev = attentionRequestId {
            NSApp.cancelUserAttentionRequest(prev)
        }
        attentionRequestId = NSApp.requestUserAttention(.criticalRequest)
    }

    func snooze(_ item: StickyAlertItem, minutes: Int = 10) {
        state.dismiss(id: item.id)
        closeIfEmpty()
        snoozeTasks.removeValue(forKey: item.id)?.task.cancel()
        let token = UUID()
        let task = Task { [weak self] in
            defer {
                if let self, self.snoozeTasks[item.id]?.token == token {
                    self.snoozeTasks.removeValue(forKey: item.id)
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if let check = self.shouldStillPresent {
                let stillValid = await check(item)
                guard !Task.isCancelled, stillValid else { return }
            }
            guard !Task.isCancelled else { return }
            if self.snoozeTasks[item.id]?.token == token {
                self.snoozeTasks.removeValue(forKey: item.id)
            }
            self.enqueue(item)
        }
        snoozeTasks[item.id] = (token, task)
    }

    /// Dismisses currently visible alerts without cancelling pending snoozes (used by "全部忽略").
    func dismissVisibleAll() {
        state.clearAll()
        closeIfEmpty()
    }

    /// Immediately cancels all pending snoozes, clears visible alerts, and dismisses the panel (called on sign-out / 401).
    func clearAll() {
        snoozeTasks.values.forEach { $0.task.cancel() }
        snoozeTasks.removeAll()
        state.clearAll()
        closeIfEmpty()
    }

    func closeIfEmpty() {
        if state.items.isEmpty {
            if let req = attentionRequestId {
                NSApp.cancelUserAttentionRequest(req)
                attentionRequestId = nil
            }
            panel?.orderOut(nil)
            panel = nil
        }
    }

    private func presentPanel() {
        if panel == nil {
            let p = VitalFloatingAlertPanel(
                contentRect: CGRect(origin: .zero, size: Self.panelSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.isReleasedWhenClosed = false
            p.level = .floating
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.isMovableByWindowBackground = true

            let hosting = NSHostingView(rootView: StickyAlertBodyView(
                state: state,
                onOpen: { [weak self] item in
                    self?.snoozeTasks.removeValue(forKey: item.id)?.task.cancel()
                    self?.state.dismiss(id: item.id)
                    self?.closeIfEmpty()
                    self?.onOpenURL(item.url)
                },
                onSnooze: { [weak self] item in
                    self?.snooze(item, minutes: 10)
                },
                onCompleteTask: { [weak self] item, taskId in
                    self?.snoozeTasks.removeValue(forKey: item.id)?.task.cancel()
                    self?.state.dismiss(id: item.id)
                    self?.closeIfEmpty()
                    self?.onCompleteTask?(taskId)
                },
                onDismiss: { [weak self] id in
                    self?.snoozeTasks.removeValue(forKey: id)?.task.cancel()
                    self?.state.dismiss(id: id)
                    self?.closeIfEmpty()
                },
                onDismissAll: { [weak self] in
                    self?.dismissVisibleAll()
                }
            ))
            hosting.frame = CGRect(origin: .zero, size: Self.panelSize)
            p.contentView = hosting
            panel = p
        }

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let area = screen.visibleFrame
            let x = max(area.minX + 16, area.maxX - Self.panelSize.width - 16)
            let y = max(area.minY + 16, area.maxY - Self.panelSize.height - 16)
            panel?.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: Self.panelSize), display: true)
        }
        panel?.orderFrontRegardless()
    }
}

struct StickyAlertBodyView: View {
    let state: StickyAlertState
    let onOpen: (StickyAlertItem) -> Void
    let onSnooze: (StickyAlertItem) -> Void
    var onCompleteTask: ((StickyAlertItem, String) -> Void)? = nil
    let onDismiss: (String) -> Void
    let onDismissAll: () -> Void

    private func linkedTaskId(for item: StickyAlertItem) -> String? {
        if case let .todos(_, taskId) = VitalProtocol.parseAppRoute(from: item.url) {
            return taskId
        }
        return nil
    }

    var body: some View {
        if let current = state.items.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    VitalBrandMark(size: 18, cornerRadius: 4)
                    Text("Vital 提醒")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    if state.items.count > 1 {
                        Text("+\(state.items.count - 1) 条")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.warning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.warningSoft, in: Capsule())
                    }
                    Spacer()
                    Button {
                        onDismiss(current.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .vitalHover(cornerRadius: 6)
                    .help("关闭提醒")
                }

                Text(current.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)

                if !current.body.isEmpty {
                    Text(current.body)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                HStack(spacing: 6) {
                    if state.items.count > 1 {
                        Button("全部忽略") { onDismissAll() }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    }
                    Spacer()
                    if let taskId = linkedTaskId(for: current), let onCompleteTask {
                        Button("完成") { onCompleteTask(current, taskId) }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    }
                    Button("10 分钟后") { onSnooze(current) }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    Button("前往查看") { onOpen(current) }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                }
            }
            .padding(14)
            .frame(width: StickyAlertController.panelSize.width, height: StickyAlertController.panelSize.height)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
            )
            .tint(Theme.accent)
        }
    }
}
