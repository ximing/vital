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
final class DesktopWidgetController: NSObject, NSWindowDelegate {
    private let store: VitalStore
    private let panel: VitalDesktopPanel
    private let hostingView: NSHostingView<DesktopWidgetBodyView>
    private let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    private let desktopCollectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
    private let composeCollectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    private var dragStartMouse: CGPoint?
    private var dragStartOrigin: CGPoint?
    private var lastDragTimestamp: TimeInterval = 0

    init(store: VitalStore) {
        self.store = store
        self.panel = VitalDesktopPanel(
            contentRect: CGRect(origin: .zero, size: VitalWidgetPlacement.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.hostingView = NSHostingView(rootView: DesktopWidgetBodyView(store: store))
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.level = desktopLevel
        panel.collectionBehavior = desktopCollectionBehavior
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = false
        panel.delegate = self

        hostingView.rootView = DesktopWidgetBodyView(
            store: store,
            onDragChanged: { [weak self] in self?.updateDrag() },
            onDragEnded: { [weak self] in self?.endDrag() },
            onResetPosition: { [weak self] in self?.resetToPrimaryScreen() },
            onEnterCompose: { [weak self] in self?.focusQuickCompose() },
            onExitCompose: { [weak self] in self?.restoreDesktopLevel() }
        )
        hostingView.frame = CGRect(origin: .zero, size: VitalWidgetPlacement.size)
        panel.contentView = hostingView
        reposition()
    }

    func windowDidResignKey(_ notification: Notification) {
        restoreDesktopLevel()
        if store.widget.composeMode
            && !store.widget.saving
            && store.widget.quickInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            store.widget.composeMode = false
        }
    }

    func setVisible(_ visible: Bool) {
        if visible {
            reposition()
            panel.orderFrontRegardless()
        } else {
            restoreDesktopLevel()
            panel.orderOut(nil)
        }
    }

    func focusQuickCompose() {
        if !store.showDesktopWidget {
            store.showDesktopWidget = true
        }
        store.widget.composeMode = true
        store.widget.statusMessage = nil
        store.widget.composeFocusNonce += 1
        // Temporarily elevate to floating + `.fullScreenAuxiliary` and activate the process without
        // `.activateAllWindows` so keyboard input arrives from other apps without pulling the main window forward.
        if panel.collectionBehavior != composeCollectionBehavior {
            panel.collectionBehavior = composeCollectionBehavior
        }
        panel.level = .floating
        _ = NSRunningApplication.current.activate(options: [])
        reposition()
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func restoreDesktopLevel() {
        if panel.collectionBehavior != desktopCollectionBehavior {
            panel.collectionBehavior = desktopCollectionBehavior
        }
        if panel.level != desktopLevel {
            panel.level = desktopLevel
        }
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

    private func updateDrag() {
        let mouse = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        // If a previous drag was cancelled by macOS without firing onEnded, the uptime gap resets the anchor cleanly.
        if dragStartMouse == nil || (now - lastDragTimestamp) > 0.35 {
            dragStartMouse = mouse
            dragStartOrigin = panel.frame.origin
            lastDragTimestamp = now
            return
        }
        lastDragTimestamp = now
        guard let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
        let nextOrigin = CGPoint(
            x: startOrigin.x + (mouse.x - startMouse.x),
            y: startOrigin.y + (mouse.y - startMouse.y)
        )
        panel.setFrameOrigin(nextOrigin)
    }

    private func endDrag() {
        dragStartMouse = nil
        dragStartOrigin = nil
        lastDragTimestamp = 0
        let clamped = VitalWidgetPlacement.resolveFrame(
            saved: VitalWidgetPlacement.encode(panel.frame),
            screens: NSScreen.screens.map(\.visibleFrame)
        )
        panel.setFrame(clamped, display: true)
        UserDefaults.standard.set(VitalWidgetPlacement.encode(clamped), forKey: VitalWidgetPlacement.defaultsKey)
    }
}

struct DesktopWidgetBodyView: View {
    let store: VitalStore
    @Bindable private var widget: VitalWidgetState
    var onDragChanged: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onResetPosition: (() -> Void)?
    var onEnterCompose: (() -> Void)?
    var onExitCompose: (() -> Void)?
    @FocusState private var composeFieldFocused: Bool
    @State private var captureError: String? = nil

    init(
        store: VitalStore,
        onDragChanged: (() -> Void)? = nil,
        onDragEnded: (() -> Void)? = nil,
        onResetPosition: (() -> Void)? = nil,
        onEnterCompose: (() -> Void)? = nil,
        onExitCompose: (() -> Void)? = nil
    ) {
        self.store = store
        self._widget = Bindable(wrappedValue: store.widget)
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.onResetPosition = onResetPosition
        self.onEnterCompose = onEnterCompose
        self.onExitCompose = onExitCompose
    }

    var body: some View {
        let _ = store.currentDayKey
        let _ = store.overdueBoundaryTick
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
                HStack(spacing: 4) {
                    if widget.isAuthenticated {
                        Button {
                            Task { await store.refreshWidgetAll() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .vitalHover(cornerRadius: 7)
                        .help("刷新今日待办与日程")

                        Button {
                            captureError = nil
                            if widget.composeMode {
                                widget.composeMode = false
                                widget.statusMessage = nil
                                onExitCompose?()
                            } else if let onEnterCompose {
                                onEnterCompose()
                            } else {
                                widget.composeMode = true
                                widget.statusMessage = nil
                            }
                        } label: {
                            Image(systemName: widget.composeMode ? "checklist" : "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 26, height: 26)
                                .vitalHover(cornerRadius: 7)
                                .background(Theme.selected, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(widget.composeMode ? "返回今日清单" : "快速新建任务或收集")
                    }

                    Menu {
                        Button("打开主窗口 (⌘0)") { store.onOpenMainWindow?(.today) }
                        Button("刷新今日待办与日程") { Task { await store.refreshWidgetAll() } }
                        Divider()
                        Button("移回主屏默认位置") { onResetPosition?() }
                        Button("隐藏桌面小组件 (⌥⌘W)") { store.showDesktopWidget = false }
                        Divider()
                        Button("退出 Vital") { NSApp.terminate(nil) }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 26, height: 26)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .vitalHover(cornerRadius: 7)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Theme.surfaceSubtle)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in onDragChanged?() }
                    .onEnded { _ in onDragEnded?() }
            )

            VitalDivider(style: .subtle)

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
                    VitalSegmentedControl(
                        options: VitalWidgetState.CaptureTarget.allCases.map {
                            VitalSegmentedOption(value: $0, label: $0.rawValue)
                        },
                        selection: $widget.captureTarget,
                        compact: true
                    )

                    TextField(
                        widget.captureTarget == .task ? "快速添加到今天（回车保存）…" : "输入链接或随手收集内容（回车保存）…",
                        text: $widget.quickInputText
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink)
                    .focused($composeFieldFocused)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(composeFieldFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                    )
                    .onSubmit {
                        submitCompose()
                    }
                    .onAppear {
                        DispatchQueue.main.async { composeFieldFocused = true }
                    }
                    .onChange(of: widget.composeFocusNonce) { _, _ in
                        captureError = nil
                        DispatchQueue.main.async { composeFieldFocused = true }
                    }
                    .onChange(of: widget.quickInputText) { _, _ in
                        if captureError != nil { captureError = nil }
                        if widget.statusMessage == "保存失败" { widget.statusMessage = nil }
                    }
                    .onChange(of: widget.captureTarget) { _, _ in
                        if captureError != nil { captureError = nil }
                        if widget.statusMessage == "保存失败" { widget.statusMessage = nil }
                    }

                    let errorText = captureError ?? (widget.statusMessage == "保存失败" ? "保存失败" : nil)
                    if let err = errorText {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.danger)
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.danger)
                                .lineLimit(2)
                        }
                    } else if let msg = widget.statusMessage {
                        Text(msg)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    HStack {
                        Button("返回") {
                            captureError = nil
                            if widget.statusMessage == "保存失败" { widget.statusMessage = nil }
                            widget.composeMode = false
                            onExitCompose?()
                        }
                        .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                        .keyboardShortcut(.escape, modifiers: [])
                        Spacer()
                        Button("保存") {
                            submitCompose()
                        }
                        .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                        .disabled(widget.saving || widget.quickInputText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let msg = widget.statusMessage {
                        let isErrorMsg = (msg == "保存失败" || msg.contains("失败"))
                        HStack(spacing: 8) {
                            Image(systemName: isErrorMsg ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(isErrorMsg ? Theme.danger : Theme.accent)
                                .frame(width: 14)
                            Text(msg)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isErrorMsg ? Theme.danger : Theme.accent)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(isErrorMsg ? Theme.dangerSoft : Theme.selected, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    if let next = widget.nextEvent {
                        Button {
                            if next.calendarKey != nil {
                                store.openFromNotificationURL("/schedule")
                            } else {
                                store.openFromNotificationURL("/todos/lists/\(next.listId)?task=\(next.taskId)")
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "clock")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.warning)
                                    .frame(width: 14)
                                if let dt = VitalDate.parseISO(next.occurrenceAt) {
                                    Text(VitalDate.shortTime(dt, timeZone: store.userTimeZone))
                                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(Theme.warning)
                                }
                                Text(next.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .vitalHover(cornerRadius: 8)
                            .background(Theme.warningSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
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
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(widget.todayTasks) { task in
                                    HStack(spacing: 8) {
                                        Button {
                                            Task { await store.toggleTaskCompletion(task) }
                                        } label: {
                                            Image(systemName: "circle")
                                                .font(.system(size: 14))
                                                .foregroundStyle(Theme.priorityColor(task.priority))
                                                .frame(width: 14)
                                                .padding(.leading, 8)
                                                .padding(.vertical, 5)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("完成任务「\(task.title)」")

                                        Button {
                                            store.openFromNotificationURL("/todos/lists/\(task.listId)?task=\(task.id)")
                                        } label: {
                                            HStack(spacing: 6) {
                                                Text(task.title)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(Theme.ink)
                                                    .lineLimit(1)
                                                Spacer(minLength: 4)
                                                if task.calendarKey != nil {
                                                    HStack(spacing: 2.5) {
                                                        Image(systemName: "calendar")
                                                            .font(.system(size: 8.5, weight: .medium))
                                                        Text("日历")
                                                            .font(.system(size: 9.5, weight: .medium))
                                                    }
                                                    .foregroundStyle(Theme.warning)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1.5)
                                                    .background(Theme.warningSoft, in: Capsule())
                                                    .fixedSize(horizontal: true, vertical: false)
                                                    .help("系统日历镜像（只读）")
                                                }
                                                if let due = VitalDate.relativeDueLabel(dueAt: task.dueAt, isAllDay: task.isAllDay, timeZone: store.userTimeZone), due.overdue {
                                                    Text(due.text)
                                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                                        .foregroundStyle(Theme.danger)
                                                        .lineLimit(1)
                                                        .fixedSize(horizontal: true, vertical: false)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.trailing, 8)
                                            .padding(.vertical, 5)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .vitalHover(cornerRadius: 8)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .frame(width: VitalWidgetPlacement.size.width, height: VitalWidgetPlacement.size.height)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.cardEdge, lineWidth: 0.5)
        )
        .tint(Theme.accent)
    }

    private func submitCompose() {
        guard !widget.saving else { return }
        captureError = nil
        let previousToastId = store.toast?.id
        Task {
            await store.submitWidgetQuickCapture()
            if widget.statusMessage == "保存失败" {
                if let toast = store.toast, toast.isError, toast.id != previousToastId, !toast.message.isEmpty {
                    captureError = toast.message
                } else {
                    captureError = "保存失败"
                }
            } else {
                captureError = nil
            }
            if !widget.composeMode {
                onExitCompose?()
            }
        }
    }
}
