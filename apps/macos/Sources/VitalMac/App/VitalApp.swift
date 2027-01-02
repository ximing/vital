import AppKit
import Carbon
import Network
import SwiftUI

extension Notification.Name {
    static let vitalFocusLocalSearch = Notification.Name("plus.aimo.vital.mac.focusLocalSearch")
    static let vitalMarkdownShortcut = Notification.Name("plus.aimo.vital.markdownShortcut")
    static let vitalFocusEditorFind = Notification.Name("plus.aimo.vital.focusEditorFind")
    static let vitalCloseEditorFind = Notification.Name("plus.aimo.vital.closeEditorFind")
    static let vitalStepEditorFind = Notification.Name("plus.aimo.vital.stepEditorFind")
}

/// System-wide global hotkey registrar using Carbon HIToolbox (`⌃⌥⌘V` for Quick Create).
@MainActor
final class GlobalHotKeyManager {
    private static let signature: OSType = 0x5649544C // 'VITL'
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    @discardableResult
    func registerQuickCapture(handler: @escaping () -> Void) -> Bool {
        unregister()
        self.onTrigger = handler

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == GlobalHotKeyManager.signature, hotKeyID.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.onTrigger?()
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &handlerRef
        )
        guard installStatus == noErr else { return false }

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        let regStatus = RegisterEventHotKey(UInt32(kVK_ANSI_V), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        if regStatus != noErr {
            unregister()
            return false
        }
        return true
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        onTrigger = nil
    }
}

@main
@MainActor
final class VitalAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let store = VitalStore()
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var widgetController: DesktopWidgetController?
    private lazy var stickyAlertController = StickyAlertController(
        onOpenURL: { [weak self] url in
            self?.store.openFromNotificationURL(url)
        },
        onCompleteTask: { [weak self] taskId in
            guard let self else { return }
            Task { @MainActor in
                await self.store.completeTaskFromAlert(taskId: taskId)
            }
        },
        shouldStillPresent: { [weak self] item in
            guard let self, self.store.isAuthenticated else { return false }
            let gen = self.store.sessionGeneration
            if case let .todos(_, taskId?) = VitalProtocol.parseAppRoute(from: item.url) {
                let presence = await self.store.checkTaskPresence(id: taskId)
                guard self.store.isAuthenticated && self.store.sessionGeneration == gen else {
                    return false
                }
                switch presence {
                case .closedOrDeleted:
                    return false
                case .open, .unavailable:
                    return true
                }
            }
            return self.store.isAuthenticated && self.store.sessionGeneration == gen
        }
    )
    private let globalHotKey = GlobalHotKeyManager()
    private let pathMonitor = NWPathMonitor()
    private var lastNetworkInterfaces: [String] = []
    private var tickTimer: Timer?
    private var wakeDelayTask: Task<Void, Never>?
    private var hiddenCloseFallbackTask: Task<Void, Never>?
    private var keyDownMonitor: Any?
    private var didFinishLaunching: Bool = false
    private var pendingColdLaunchRoutePath: String?
    private var lastBadgeCount: Int?

    private func ensureWidgetController() -> DesktopWidgetController {
        if let existing = widgetController { return existing }
        let created = DesktopWidgetController(store: store)
        widgetController = created
        return created
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = VitalAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appleEvent = NSAppleEventManager.shared().currentAppleEvent
        let launchedAtLogin = appleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
            == keyAELaunchedAsLogInItem
        let backgroundFlag = CommandLine.arguments.contains("--background")

        NSApp.setActivationPolicy(.regular)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        applyAppearance(store.appearance)
        installMainMenu()

        store.onAppearanceChanged = { [weak self] mode in
            self?.applyAppearance(mode)
        }
        store.onWidgetVisibilityChanged = { [weak self] visible in
            guard let self else { return }
            if visible {
                self.ensureWidgetController().setVisible(true)
            } else {
                self.widgetController?.setVisible(false)
                self.widgetController = nil
            }
        }
        store.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.updateMenuBarItem(visible: visible)
        }
        store.onGlobalHotKeyChanged = { [weak self] enabled in
            self?.applyGlobalHotKey(enabled: enabled)
        }
        store.onOpenMainWindow = { [weak self] section in
            self?.presentMainWindow(section: section)
        }
        store.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }
        store.onShowStickyAlert = { [weak self] item in
            self?.stickyAlertController.enqueue(item)
        }
        store.onClearStickyAlerts = { [weak self] in
            self?.stickyAlertController.clearAll()
        }
        store.onDraftsClearedWhileWindowHidden = { [weak self] in
            // Defer window teardown to next main-queue turn so an active auto-save finishes its defer/state cleanup first,
            // and rely on `windowWillClose` for single-pass memory trimming.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.store.windowVisible, !self.store.hasFlushableUnsavedWork, let win = self.mainWindow else { return }
                self.hiddenCloseFallbackTask?.cancel()
                self.hiddenCloseFallbackTask = nil
                win.close()
            }
        }
        store.onBadgeChanged = { [weak self] count in
            self?.updateBadges(count: count)
        }

        if store.showDesktopWidget {
            ensureWidgetController().setVisible(true)
        }
        updateMenuBarItem(visible: store.showMenuBarIcon)
        applyGlobalHotKey(enabled: store.globalHotKeyEnabled)

        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyDown(event)
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.addObserver(self, selector: #selector(handleWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        wsCenter.addObserver(self, selector: #selector(handleDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDayChanged),
            name: .NSCalendarDayChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let isOnline = (path.status == .satisfied)
            // Ignore transient peer-to-peer AWDL/LLW interface churn so active WS handshakes aren't aborted.
            let ifaces = path.availableInterfaces
                .map(\.name)
                .filter { !$0.hasPrefix("awdl") && !$0.hasPrefix("llw") }
                .sorted()
            Task { @MainActor in
                guard let self else { return }
                let statusChanged = (self.store.online != isOnline)
                let ifaceChanged = (!self.lastNetworkInterfaces.isEmpty && self.lastNetworkInterfaces != ifaces)
                self.lastNetworkInterfaces = ifaces
                if statusChanged {
                    self.store.online = isOnline
                }
                // Only force-reconnect on interface churn when WS is actually disconnected (never abort an in-flight `.connecting`).
                let willCallWakeReconnect = isOnline && !self.store.asleep && (statusChanged || (ifaceChanged && self.store.wsState == .disconnected))
                if willCallWakeReconnect {
                    self.wakeDelayTask?.cancel()
                    self.store.handleWakeOrReconnect()
                } else {
                    self.store.syncSocket.setOnline(isOnline)
                    if isOnline && !self.store.asleep && !statusChanged && ifaceChanged && self.store.wsState == .connected {
                        self.store.syncSocket.probeConnectionNow()
                    }
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "plus.aimo.vital.mac.network"))

        startTickTimer()

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.store.restoreSessionOnLaunch()
            self.didFinishLaunching = true
            if let route = self.pendingColdLaunchRoutePath {
                self.pendingColdLaunchRoutePath = nil
                if self.store.isAuthenticated {
                    let targetSection: AppSection
                    switch VitalProtocol.parseAppRoute(from: route) {
                    case .today, .outcome: targetSection = .today
                    case .todos: targetSection = .todos
                    case .schedule: targetSection = .schedule
                    case .inbox: targetSection = .inbox
                    case .habits: targetSection = .habits
                    case .reports: targetSection = .reports
                    }
                    self.presentMainWindow(section: targetSection, skipStaleRefresh: true)
                    self.store.openFromNotificationURL(route)
                } else {
                    self.presentMainWindow(section: .today)
                }
            } else {
                let quietStart = (launchedAtLogin || backgroundFlag) && (self.store.showDesktopWidget || self.store.showMenuBarIcon) && self.store.isAuthenticated
                if !quietStart {
                    self.presentMainWindow(section: .today)
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard didFinishLaunching else { return false }
        presentMainWindow(section: store.activeSection)
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let oidcURL = urls.first(where: { VitalProtocol.extractOidcCode(from: $0) != nil }) {
            guard didFinishLaunching, !store.isAuthenticated, !store.hasActiveWebAuthSession else {
                return
            }
            presentMainWindow(section: .today)
            store.handleIncomingOidcURL(oidcURL)
            return
        }
        for url in urls where url.scheme?.lowercased() == VitalProtocol.urlScheme {
            let routePath = VitalProtocol.routePath(fromVitalURL: url)
            if !didFinishLaunching {
                pendingColdLaunchRoutePath = routePath
                return
            }
            if store.isAuthenticated {
                store.openFromNotificationURL(routePath)
                if mainWindow == nil || !store.windowVisible {
                    presentMainWindow(section: store.activeSection, skipStaleRefresh: true)
                }
            } else {
                presentMainWindow(section: store.activeSection)
            }
            return
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        VitalMarkdownEditorRegistry.commitActiveIME()
        sender.keyWindow?.makeFirstResponder(nil)
        guard !store.flushDraftsSync() else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "部分草稿未能写入本机"
        alert.informativeText = "退出会丢失尚未写入的编辑。请检查磁盘空间和权限，或先复制未保存的内容。"
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "仍然退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
        VitalMarkdownEditorRegistry.commitActiveIME()
        store.flushDraftsSync()
        hiddenCloseFallbackTask?.cancel()
        hiddenCloseFallbackTask = nil
        wakeDelayTask?.cancel()
        wakeDelayTask = nil
        globalHotKey.unregister()
        pathMonitor.cancel()
        tickTimer?.invalidate()
        store.syncSocket.stop()
    }

    private func startTickTimer() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(
            timeInterval: 20,
            target: self,
            selector: #selector(handleTick),
            userInfo: nil,
            repeats: true
        )
        tickTimer?.tolerance = 4
    }

    private func applyGlobalHotKey(enabled: Bool) {
        if enabled {
            let ok = globalHotKey.registerQuickCapture { [weak self] in
                self?.triggerGlobalQuickCreate()
            }
            if !ok {
                store.showToast("全局热键 ⌃⌥⌘V 注册失败（可能被其他应用占用）", isError: true)
            }
        } else {
            globalHotKey.unregister()
        }
    }

    private func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let mainWindow,
              NSApp.keyWindow === mainWindow,
              mainWindow.attachedSheet == nil,
              store.isAuthenticated,
              store.activeRootSheet == nil else {
            return event
        }
        // Let visible child popovers / menus (e.g. schedule or tag popover) receive Escape / arrows / Space natively.
        if mainWindow.childWindows?.contains(where: { $0.isVisible }) == true {
            return event
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Escape closes an open Markdown editor Find bar only when that editor/Find bar owns focus,
        // otherwise dismisses/blurs the shared task inspector drawer without interrupting active IME composition.
        if mods.isEmpty && event.keyCode == 53 && !event.isARepeat {
            if let tv = mainWindow.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }
            if let scopeId = VitalMarkdownEditorRegistry.shouldEscapeCloseFindBar(in: mainWindow) {
                NotificationCenter.default.post(
                    name: .vitalCloseEditorFind,
                    object: nil,
                    userInfo: ["scopeId": scopeId]
                )
                return nil
            }
            if store.isInspectorOpen(in: store.activeSection) {
                if mainWindow.firstResponder is NSTextView {
                    mainWindow.makeFirstResponder(nil)
                    return nil
                }
                if let responder = mainWindow.firstResponder,
                   (responder is NSText || responder is NSControl) {
                    return event
                }
                store.closeTaskInspector()
                return nil
            }
        }

        // In-document Find match stepping (⌘G / ⇧⌘G scoped to active Find bar; ⇧↩ while Find field is focused).
        if let scopeId = VitalMarkdownEditorRegistry.activeFindScopeId {
            if let tv = mainWindow.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }
            if (mods == [.command] || mods == [.command, .shift]),
               event.charactersIgnoringModifiers?.lowercased() == "g" {
                let delta = mods.contains(.shift) ? -1 : 1
                NotificationCenter.default.post(
                    name: .vitalStepEditorFind,
                    object: nil,
                    userInfo: ["delta": delta, "scopeId": scopeId]
                )
                return nil
            }
            if VitalMarkdownEditorRegistry.isFindFieldFocused,
               mods == [.shift],
               (event.keyCode == 36 || event.keyCode == 76),
               !event.isARepeat {
                NotificationCenter.default.post(
                    name: .vitalStepEditorFind,
                    object: nil,
                    userInfo: ["delta": -1, "scopeId": scopeId]
                )
                return nil
            }
        }

        let isTodos = (store.activeSection == .todos)
        let isTodayInspector = (store.activeSection == .today && store.isInspectorOpen(in: .today))
        guard isTodos || isTodayInspector else {
            return event
        }
        // Never intercept Space / Arrow keys while any text input or interactive AppKit control holds focus.
        if let responder = mainWindow.firstResponder,
           (responder is NSTextView || responder is NSText || responder is NSControl) {
            return event
        }
        // Up / Down arrows navigate tasks
        if mods.isEmpty && (event.keyCode == 126 || event.keyCode == 125) {
            let delta = event.keyCode == 126 ? -1 : 1
            if isTodos {
                store.selectAdjacentTask(delta: delta)
            } else {
                store.selectAdjacentTodayTask(delta: delta)
            }
            return nil
        }
        // Space toggles completion on selected task (ignore key auto-repeat and Full Keyboard Access focused controls)
        if mods.isEmpty && event.keyCode == 49 && !event.isARepeat,
           (mainWindow.firstResponder == nil || mainWindow.firstResponder === mainWindow || mainWindow.firstResponder === mainWindow.contentView),
           let task = shortcutTargetTask(isTodos: isTodos) {
            Task { await store.toggleTaskCompletion(task) }
            return nil
        }
        // Cmd+Delete deletes selected task (ignore key auto-repeat and protect habit instances & read-only calendar mirrors)
        if mods == [.command] && event.keyCode == 51 && !event.isARepeat,
           let task = shortcutTargetTask(isTodos: isTodos),
           task.habitId == nil,
           task.calendarKey == nil {
            Task { await store.deleteTask(task) }
            return nil
        }
        return event
    }

    private func shortcutTargetTask(isTodos: Bool) -> VitalTask? {
        if isTodos {
            guard let id = store.selectedTaskId else { return nil }
            return store.tasks.first(where: { $0.id == id })
        }
        return store.inspectedTask(in: .today)
    }

    // MARK: - Badges & Menu Bar Status Item

    private func updateBadges(count: Int, force: Bool = false) {
        guard force || lastBadgeCount != count else { return }
        lastBadgeCount = count
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        if let button = statusItem?.button {
            button.title = count > 0 ? " \(count)" : ""
        }
    }

    private func updateMenuBarItem(visible: Bool) {
        if visible {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                if let path = Bundle.main.path(forResource: "tray", ofType: "png"),
                   let img = NSImage(contentsOfFile: path) {
                    img.isTemplate = true
                    img.size = NSSize(width: 16, height: 16)
                    button.image = img
                } else {
                    let img = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Vital")
                    img?.isTemplate = true
                    button.image = img
                }
                button.toolTip = "Vital（全局快建 ⌃⌥⌘V）"
            }
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
            updateBadges(count: store.widget.todayRemainingCount, force: true)
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if store.isAuthenticated {
            let newTask = NSMenuItem(title: "新建任务 (⌃⌥⌘V)", action: #selector(menuNewTask), keyEquivalent: "")
            newTask.target = self
            menu.addItem(newTask)

            let newInbox = NSMenuItem(title: "快速收集", action: #selector(menuNewInbox), keyEquivalent: "")
            newInbox.target = self
            menu.addItem(newInbox)

            menu.addItem(.separator())

            let todayTasks = store.widget.todayTasks
            if !todayTasks.isEmpty {
                let header = NSMenuItem(title: "今日待办（点击快速完成）", action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
                for task in todayTasks.prefix(6) {
                    let item = NSMenuItem(title: "○ \(task.title)", action: #selector(menuToggleQuickTask(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = task.id
                    menu.addItem(item)
                }
                menu.addItem(.separator())
            }

            let openMain = NSMenuItem(title: "打开 Vital 主窗口", action: #selector(menuShowMain), keyEquivalent: "")
            openMain.target = self
            menu.addItem(openMain)
        } else {
            let loginItem = NSMenuItem(title: "打开 Vital 登录", action: #selector(menuShowMain), keyEquivalent: "")
            loginItem.target = self
            menu.addItem(loginItem)
        }

        menu.addItem(.separator())

        let widgetItem = NSMenuItem(
            title: store.showDesktopWidget ? "隐藏桌面小组件" : "显示桌面小组件",
            action: #selector(menuToggleWidget),
            keyEquivalent: ""
        )
        widgetItem.target = self
        menu.addItem(widgetItem)

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Vital", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        menu.addItem(quitItem)
    }

    @objc private func menuToggleQuickTask(_ sender: NSMenuItem) {
        guard let taskId = sender.representedObject as? String,
              let task = store.widget.todayTasks.first(where: { $0.id == taskId }) else { return }
        Task { await store.toggleTaskCompletion(task) }
    }

    private func triggerGlobalQuickCreate() {
        if store.isAuthenticated {
            if store.showDesktopWidget {
                ensureWidgetController().focusQuickCompose()
            } else {
                presentMainWindow(section: store.activeSection)
                store.presentRootSheet(.quickCreateTask)
            }
        } else {
            presentMainWindow(section: .today)
        }
    }

    // MARK: - macOS System Right-Click Service ("发送到 Vital")

    @objc func sendSelectionToVital(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>?
    ) {
        let allURLs = (pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        let fileURLs = allURLs.filter(\.isFileURL)
        let webURLString = allURLs.first(where: { !$0.isFileURL && ($0.scheme == "http" || $0.scheme == "https") })?.absoluteString
        let text = pboard.string(forType: .string) ?? webURLString

        if fileURLs.isEmpty {
            if let png = pboard.data(forType: .png), png.count <= 25 * 1024 * 1024 {
                presentMainWindow(section: .inbox)
                if store.isAuthenticated {
                    store.handleSystemServiceCapture(text: text, fileURLs: [], imageData: (png, "image/png", "service-\(Int(Date().timeIntervalSince1970)).png"))
                }
                return
            } else if let tiff = pboard.data(forType: .tiff), tiff.count <= 40 * 1024 * 1024 {
                presentMainWindow(section: .inbox)
                if store.isAuthenticated {
                    let gen = store.sessionGeneration
                    Task.detached(priority: .userInitiated) {
                        guard let rep = NSBitmapImageRep(data: tiff),
                              let png = rep.representation(using: .png, properties: [:]),
                              png.count <= 25 * 1024 * 1024 else {
                            await MainActor.run {
                                guard self.store.sessionGeneration == gen, self.store.isAuthenticated else { return }
                                self.store.showToast("剪贴板图片超过 25MB 限制", isError: true)
                            }
                            return
                        }
                        let filename = "service-\(Int(Date().timeIntervalSince1970)).png"
                        await MainActor.run {
                            guard self.store.sessionGeneration == gen, self.store.isAuthenticated else { return }
                            self.store.handleSystemServiceCapture(text: text, fileURLs: [], imageData: (png, "image/png", filename))
                        }
                    }
                }
                return
            }
        }
        presentMainWindow(section: .inbox)
        if store.isAuthenticated {
            store.handleSystemServiceCapture(text: text, fileURLs: fileURLs, imageData: nil)
        }
    }

    // MARK: - Window Lifecycle (Low-Memory Release on Close)

    func presentMainWindow(section: AppSection, skipStaleRefresh: Bool = false) {
        hiddenCloseFallbackTask?.cancel()
        hiddenCloseFallbackTask = nil
        if store.activeSection != section {
            store.activeSection = section
        }
        if mainWindow == nil {
            let hosting = NSHostingController(rootView: RootView(store: store))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Vital"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.contentMinSize = NSSize(width: 940, height: 620)
            window.setContentSize(NSSize(width: 1260, height: 800))
            window.center()
            window.setFrameAutosaveName("VitalMainWindow")
            window.delegate = self
            mainWindow = window
            store.oidcAuthenticator.anchorWindow = window
        }
        let wasVisible = store.windowVisible
        store.windowVisible = true
        if !wasVisible && !skipStaleRefresh {
            store.refreshIfStaleOnWindowReopen()
        }
        NSApp.unhide(nil)
        mainWindow?.deminiaturize(nil)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Commit any active IME composition or pending field/editor edits synchronously before inspecting dirty state.
        if sender === mainWindow {
            VitalMarkdownEditorRegistry.commitActiveIME()
        }
        sender.makeFirstResponder(nil)
        if sender === mainWindow && !store.flushDraftsSync() {
            store.showToast("草稿未能写入本机，请检查磁盘空间和权限后重试。", isError: true)
            return false
        }
        if sender === mainWindow
            && store.online
            && store.hasFlushableUnsavedWork {
            sender.orderOut(nil)
            store.windowVisible = false
            hiddenCloseFallbackTask?.cancel()
            hiddenCloseFallbackTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self, !self.store.windowVisible, let win = self.mainWindow else { return }
                self.hiddenCloseFallbackTask = nil
                win.close()
            }
            return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === mainWindow {
            hiddenCloseFallbackTask?.cancel()
            hiddenCloseFallbackTask = nil
            store.windowVisible = false
            store.oidcAuthenticator.anchorWindow = nil
            mainWindow = nil
            store.trimMemoryForClosedMainWindow()
        } else if closed === settingsWindow {
            settingsWindow = nil
        }
    }

    func openSettingsWindow() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(store: store))
            let window = NSWindow(contentViewController: host)
            window.title = "Vital 设置"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            window.delegate = self
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func applyAppearance(_ mode: AppearanceMode) {
        NSApp.appearance = mode.nsAppearance
    }

    // MARK: - System Event Handlers

    @objc private func handleTick() { store.tick() }
    @objc private func handleWillSleep() {
        wakeDelayTask?.cancel()
        wakeDelayTask = nil
        tickTimer?.invalidate()
        tickTimer = nil
        store.handleWillSleep()
    }
    @objc private func handleDidWake() {
        startTickTimer()
        widgetController?.reposition()
        store.asleep = false
        // Delay wake sync briefly so Wi-Fi/NWPathMonitor finishes reassociating instead of firing doomed pre-network requests.
        wakeDelayTask?.cancel()
        wakeDelayTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, !self.store.asleep, self.store.online else { return }
            self.store.handleWakeOrReconnect()
        }
    }
    @objc private func handleScreenChange() { widgetController?.reposition() }
    @objc private func handleDayChanged() { store.checkDayRolloverIfNeeded() }
    @objc private func handleAppDidBecomeActive() { store.refreshCalendarAuthState() }

    // MARK: - Main Menu Actions

    @objc private func menuNewTask() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        presentMainWindow(section: store.activeSection)
        if store.isAuthenticated { store.presentRootSheet(.quickCreateTask) }
    }
    @objc private func menuNewInbox() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        presentMainWindow(section: store.activeSection)
        if store.isAuthenticated { store.presentRootSheet(.quickCreateInbox) }
    }
    @objc private func menuPalette() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        presentMainWindow(section: store.activeSection)
        if store.isAuthenticated { store.presentRootSheet(.commandPalette) }
    }
    @objc private func menuLocalSearch() {
        if let mainWindow,
           NSApp.keyWindow === mainWindow,
           mainWindow.attachedSheet == nil,
           store.isAuthenticated,
           store.activeRootSheet == nil,
           (VitalMarkdownEditorRegistry.hasOpenFindBar
                || ((mainWindow.firstResponder as? NSTextView).map { !$0.isFieldEditor } == true)),
           let scopeId = VitalMarkdownEditorRegistry.targetScopeForFocusFind(in: mainWindow) {
            NotificationCenter.default.post(
                name: .vitalFocusEditorFind,
                object: nil,
                userInfo: ["scopeId": scopeId]
            )
            return
        }
        presentMainWindow(section: store.activeSection)
        guard store.isAuthenticated else { return }
        if store.activeSection == .todos || store.activeSection == .inbox {
            if store.activeRootSheet != nil {
                store.presentRootSheet(nil)
            }
            NotificationCenter.default.post(name: .vitalFocusLocalSearch, object: nil)
        } else {
            store.presentRootSheet(.commandPalette)
        }
    }
    @objc private func menuUndo() {
        // When a text editor/field has focus, keep undo scoped to text rather than accidentally undoing task completion/deletion.
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView {
            // Never trigger undo mid-IME composition.
            if tv.hasMarkedText() { return }
            // Route through the responder chain so `NativeTextView.undo(_:)` validates the undo baseline first.
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
            return
        }
        // Only undo task actions when the main window is frontmost without an active sheet (never from Settings window).
        guard let mainWindow, NSApp.keyWindow === mainWindow, mainWindow.attachedSheet == nil else { return }
        Task { _ = await store.undoLastAction() }
    }
    private func postMarkdownShortcut(_ action: String) {
        guard let mainWindow,
              NSApp.keyWindow === mainWindow,
              mainWindow.attachedSheet == nil,
              store.isAuthenticated,
              store.activeRootSheet == nil,
              let tv = mainWindow.firstResponder as? NSTextView,
              !tv.isFieldEditor,
              !tv.hasMarkedText() else { return }
        NotificationCenter.default.post(
            name: .vitalMarkdownShortcut,
            object: nil,
            userInfo: ["action": action]
        )
    }
    @objc private func menuFormatBold() { postMarkdownShortcut("bold") }
    @objc private func menuFormatItalic() { postMarkdownShortcut("italic") }
    @objc private func menuFormatInlineCode() { postMarkdownShortcut("inlineCode") }
    @objc private func menuFormatStrikethrough() { postMarkdownShortcut("strikethrough") }
    @objc private func menuFormatLink() { postMarkdownShortcut("link") }
    @objc private func menuRefresh() {
        guard store.isAuthenticated else { return }
        Task { await store.refreshActiveSection() }
    }
    @objc private func menuShowMain() { presentMainWindow(section: store.activeSection) }
    @objc private func menuGoToday() { navigate(.today) }
    @objc private func menuGoTodos() { navigate(.todos) }
    @objc private func menuGoSchedule() { navigate(.schedule) }
    @objc private func menuGoInbox() { navigate(.inbox) }
    @objc private func menuGoHabits() { navigate(.habits) }
    @objc private func menuGoReports() { navigate(.reports) }
    @objc private func menuToggleWidget() { store.showDesktopWidget.toggle() }
    @objc private func menuOpenSettings() { openSettingsWindow() }
    @objc private func menuOpenGitHub() {
        if let url = URL(string: "https://github.com/\(VitalProtocol.githubRepo)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func navigate(_ section: AppSection) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        presentMainWindow(section: section, skipStaleRefresh: store.isAuthenticated)
        if store.isAuthenticated {
            Task { await store.refreshActiveSection() }
        }
    }

    private func installMainMenu() {
        let bar = NSMenu()
        func addSubmenu(_ title: String, _ build: (NSMenu) -> Void) {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            build(submenu)
            root.submenu = submenu
            bar.addItem(root)
        }

        addSubmenu("Vital") { m in
            m.addItem(withTitle: "关于 Vital", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
            m.addItem(.separator())
            m.addItem(withTitle: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
            m.addItem(.separator())
            m.addItem(withTitle: "隐藏 Vital", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
            let hideOthers = m.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            hideOthers.keyEquivalentModifierMask = [.command, .option]
            m.addItem(withTitle: "显示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
            m.addItem(.separator())
            m.addItem(withTitle: "退出 Vital", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        }

        addSubmenu("文件") { m in
            m.addItem(withTitle: "新建任务", action: #selector(menuNewTask), keyEquivalent: "n")
            let inbox = m.addItem(withTitle: "快速收集", action: #selector(menuNewInbox), keyEquivalent: "n")
            inbox.keyEquivalentModifierMask = [.command, .shift]
            m.addItem(.separator())
            m.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        }

        addSubmenu("编辑") { m in
            m.addItem(withTitle: "撤销", action: #selector(menuUndo), keyEquivalent: "z")
            let redo = m.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
            redo.keyEquivalentModifierMask = [.command, .shift]
            m.addItem(.separator())
            m.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
            m.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            m.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            m.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
            m.addItem(.separator())
            m.addItem(withTitle: "当前页筛选", action: #selector(menuLocalSearch), keyEquivalent: "f")
            m.addItem(withTitle: "命令面板与搜索", action: #selector(menuPalette), keyEquivalent: "k")
            let globalSearch = m.addItem(withTitle: "全局搜索", action: #selector(menuPalette), keyEquivalent: "f")
            globalSearch.keyEquivalentModifierMask = [.command, .shift]
        }

        addSubmenu("格式") { m in
            m.addItem(withTitle: "加粗", action: #selector(menuFormatBold), keyEquivalent: "b")
            m.addItem(withTitle: "斜体", action: #selector(menuFormatItalic), keyEquivalent: "i")
            m.addItem(withTitle: "行内代码", action: #selector(menuFormatInlineCode), keyEquivalent: "e")
            let strike = m.addItem(withTitle: "删除线", action: #selector(menuFormatStrikethrough), keyEquivalent: "x")
            strike.keyEquivalentModifierMask = [.command, .shift]
            let link = m.addItem(withTitle: "插入链接…", action: #selector(menuFormatLink), keyEquivalent: "k")
            link.keyEquivalentModifierMask = [.command, .shift]
        }

        addSubmenu("显示") { m in
            m.addItem(withTitle: "今天", action: #selector(menuGoToday), keyEquivalent: "1")
            m.addItem(withTitle: "待办", action: #selector(menuGoTodos), keyEquivalent: "2")
            m.addItem(withTitle: "日程", action: #selector(menuGoSchedule), keyEquivalent: "3")
            m.addItem(withTitle: "收集", action: #selector(menuGoInbox), keyEquivalent: "4")
            m.addItem(withTitle: "习惯", action: #selector(menuGoHabits), keyEquivalent: "5")
            m.addItem(withTitle: "回顾", action: #selector(menuGoReports), keyEquivalent: "6")
            m.addItem(.separator())
            m.addItem(withTitle: "刷新", action: #selector(menuRefresh), keyEquivalent: "r")
        }

        addSubmenu("窗口") { m in
            m.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
            m.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
            m.addItem(.separator())
            m.addItem(withTitle: "打开主窗口", action: #selector(menuShowMain), keyEquivalent: "0")
            let widget = m.addItem(withTitle: "显示或隐藏桌面小组件", action: #selector(menuToggleWidget), keyEquivalent: "w")
            widget.keyEquivalentModifierMask = [.command, .option]
        }

        addSubmenu("帮助") { m in
            m.addItem(withTitle: "访问 GitHub", action: #selector(menuOpenGitHub), keyEquivalent: "")
        }

        NSApp.mainMenu = bar
    }
}
