import AppKit
import SwiftUI

enum VitalWidgetPlacement {
    static let size = CGSize(width: 336, height: 296)
    static let defaultsKey = "vital.widget.frame"

    static func resolveFrame(saved: String?, screens: [CGRect]) -> CGRect {
        let parts = (saved ?? "").split(separator: " ").compactMap { Double($0) }
        var result = CGRect(origin: .zero, size: size)
        let fallback = screens.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        if parts.count >= 4, parts.allSatisfy(\.isFinite) {
            result.origin = CGPoint(x: parts[0], y: parts[1])
            if let screen = screens.first(where: {
                let inter = $0.intersection(result)
                return inter.width >= 140 && inter.height >= 100
            }) {
                result.origin.x = min(max(screen.minX + 8, result.minX), max(screen.minX + 8, screen.maxX - size.width - 8))
                result.origin.y = min(max(screen.minY + 8, result.minY), max(screen.minY + 8, screen.maxY - size.height - 8))
                return result
            }
        }
        result.origin = CGPoint(
            x: max(fallback.minX + 20, fallback.maxX - size.width - 28),
            y: max(fallback.minY + 20, fallback.maxY - size.height - 28)
        )
        return result
    }

    static func encode(_ frame: CGRect) -> String {
        "\(Int(frame.minX.rounded())) \(Int(frame.minY.rounded())) \(Int(frame.width.rounded())) \(Int(frame.height.rounded()))"
    }
}

private final class VitalDesktopPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class DesktopWidgetController: NSObject {
    private let store: VitalStore
    private let panel: VitalDesktopPanel
    private let hostingView: NSHostingView<DesktopWidgetBodyView>

    init(store: VitalStore) {
        self.store = store
        self.panel = VitalDesktopPanel(
            contentRect: CGRect(origin: .zero, size: VitalWidgetPlacement.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.hostingView = NSHostingView(rootView: DesktopWidgetBodyView(store: store, onMovePanel: nil, onResetPosition: nil))
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = false

        hostingView.rootView = DesktopWidgetBodyView(
            store: store,
            onMovePanel: { [weak self] delta in self?.movePanel(by: delta) },
            onResetPosition: { [weak self] in self?.resetToPrimaryScreen() }
        )
        hostingView.frame = CGRect(origin: .zero, size: VitalWidgetPlacement.size)
        panel.contentView = hostingView
        reposition()
    }

    func setVisible(_ visible: Bool) {
        if visible {
            reposition()
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    func focusQuickCompose() {
        store.showDesktopWidget = true
        store.widget.composeMode = true
        setVisible(true)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func reposition() {
        let saved = UserDefaults.standard.string(forKey: VitalWidgetPlacement.defaultsKey)
        let frame = VitalWidgetPlacement.resolveFrame(saved: saved, screens: NSScreen.screens.map(\.visibleFrame))
        panel.setFrame(frame, display: true)
    }

    func resetToPrimaryScreen() {
        UserDefaults.standard.removeObject(forKey: VitalWidgetPlacement.defaultsKey)
        reposition()
    }

    private func movePanel(by delta: CGSize) {
        var origin = panel.frame.origin
        origin.x += delta.width
        origin.y -= delta.height
        panel.setFrameOrigin(origin)
        UserDefaults.standard.set(VitalWidgetPlacement.encode(panel.frame), forKey: VitalWidgetPlacement.defaultsKey)
    }
}

struct DesktopWidgetBodyView: View {
    let store: VitalStore
    @ObservedObject private var widget: VitalWidgetState
    var onMovePanel: ((CGSize) -> Void)?
    var onResetPosition: (() -> Void)?
    @State private var lastDrag: CGSize = .zero

    init(
        store: VitalStore,
        onMovePanel: ((CGSize) -> Void)? = nil,
        onResetPosition: (() -> Void)? = nil
    ) {
        self.store = store
        self._widget = ObservedObject(wrappedValue: store.widget)
        self.onMovePanel = onMovePanel
        self.onResetPosition = onResetPosition
    }

    var body: some View {
        VStack(spacing: 0) {
            // Draggable header
            HStack(spacing: 8) {
                VitalBrandMark(size: 18, cornerRadius: 5)
                Text("Vital")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Theme.ink)
                if widget.isAuthenticated {
                    Text("剩余 \(widget.todayRemainingCount)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.selected, in: Capsule())
                }
                Spacer()
                if widget.isAuthenticated {
                    Button {
                        Task { await store.refreshToday() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("刷新今日待办")

                    Button {
                        widget.composeMode.toggle()
                        widget.statusMessage = nil
                    } label: {
                        Image(systemName: widget.composeMode ? "checklist" : "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 24, height: 24)
                            .background(Theme.selected, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(widget.composeMode ? "返回今日清单" : "快速新建任务或收集")
                }

                Menu {
                    Button("打开主窗口 (⌘0)") { store.onOpenMainWindow?(.today) }
                    Button("刷新今日待办") { Task { await store.refreshToday() } }
                    Divider()
                    Button("移回主屏默认位置") { onResetPosition?() }
                    Button("隐藏桌面小组件 (⌥⌘W)") { store.showDesktopWidget = false }
                    Divider()
                    Button("退出 Vital Native") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Theme.surfaceMuted.opacity(0.75))
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let step = CGSize(
                            width: value.translation.width - lastDrag.width,
                            height: value.translation.height - lastDrag.height
                        )
                        lastDrag = value.translation
                        onMovePanel?(step)
                    }
                    .onEnded { _ in lastDrag = .zero }
            )

            if !widget.isAuthenticated {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "lock.shield")
                        .font(.system(size: 24))
                        .foregroundStyle(Theme.tertiary)
                    Text("登录后在桌面常驻查看今日待办")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.muted)
                    Button("打开 Vital 登录") { store.onOpenMainWindow?(.today) }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                    Spacer()
                }
                .padding(14)
            } else if widget.composeMode {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("", selection: $widget.captureTarget) {
                        ForEach(VitalWidgetState.CaptureTarget.allCases) { target in
                            Text(target.rawValue).tag(target)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    TextField(
                        widget.captureTarget == .task ? "快速添加到今天（回车保存）…" : "输入链接或随手收集内容（回车保存）…",
                        text: $widget.quickInputText
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13.5))
                    .onSubmit { Task { await store.submitWidgetQuickCapture() } }

                    if let msg = widget.statusMessage {
                        Text(msg)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    HStack {
                        Button("返回") { widget.composeMode = false }
                            .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        Spacer()
                        Button("保存") { Task { await store.submitWidgetQuickCapture() } }
                            .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                            .disabled(widget.saving || widget.quickInputText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let next = widget.nextEvent {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.warning)
                            if let dt = VitalDate.parseISO(next.occurrenceAt) {
                                Text(VitalDate.shortTime(dt))
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Theme.warning)
                            }
                            Text(next.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Theme.warningSoft, in: RoundedRectangle(cornerRadius: 8))
                    }

                    if widget.todayTasks.isEmpty {
                        Spacer()
                        Text("今日待办已全部完成")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                        Spacer()
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(widget.todayTasks) { task in
                                    HStack(spacing: 8) {
                                        Button {
                                            Task { await store.toggleTaskCompletion(task) }
                                        } label: {
                                            Image(systemName: "circle")
                                                .font(.system(size: 14))
                                                .foregroundStyle(Theme.priorityColor(task.priority))
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            store.openFromNotificationURL("/todos/lists/\(task.listId)?task=\(task.id)")
                                        } label: {
                                            HStack(spacing: 6) {
                                                Text(task.title)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(Theme.ink)
                                                    .lineLimit(1)
                                                Spacer(minLength: 4)
                                                if let due = VitalDate.relativeDueLabel(dueAt: task.dueAt, isAllDay: task.isAllDay), due.overdue {
                                                    Text(due.text)
                                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                                        .foregroundStyle(Theme.danger)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(12)
            }
        }
        .frame(width: VitalWidgetPlacement.size.width, height: VitalWidgetPlacement.size.height)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
    }
}
