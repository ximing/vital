import AppKit
import Carbon
import MarkdownEngine
import Network

@main
@MainActor
struct VitalMacApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = VitalAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class VitalAppDelegate: NSObject, NSApplicationDelegate {
    let store = VitalStore()
    private let globalHotKey = GlobalHotKeyManager()
    private lazy var windowLifecycle = WindowLifecycleController(store: store)
    private lazy var menuBarController = MenuBarController(
        store: store,
        onOpenMainWindow: { [weak self] section in
            self?.windowLifecycle.presentMainWindow(section: section)
        },
        onOpenSettings: { [weak self] in
            self?.windowLifecycle.openSettingsWindow()
        },
        onNewTask: { [weak self] in
            self?.menuNewTask()
        },
        onNewInbox: { [weak self] in
            self?.menuNewInbox()
        }
    )
    private lazy var shortcutRouter = KeyboardShortcutRouter(
        store: store,
        mainWindowProvider: { [weak self] in
            self?.windowLifecycle.mainWindow
        }
    )

    private let pathMonitor = NWPathMonitor()
    private var lastNetworkInterfaces: [String] = []
    private var tickTimer: Timer?
    private var wakeDelayTask: Task<Void, Never>?
    private var didFinishLaunching: Bool = false
    private var pendingColdLaunchRoutePath: String?
    private var pendingColdLaunchServiceCapture: ServiceCapturePayload? = nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        store.sessionContext.notificationEngine.launchRestorePending = true
        let appleEvent = NSAppleEventManager.shared().currentAppleEvent
        let launchedAtLogin = appleEvent?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
            == keyAELaunchedAsLogInItem
        let backgroundFlag = CommandLine.arguments.contains("--background")

        NSApp.setActivationPolicy(.regular)
        menuBarController.isLaunchFinished = { [weak self] in self?.didFinishLaunching ?? true }
        menuBarController.onColdLaunchServiceCapture = { [weak self] in self?.pendingColdLaunchServiceCapture = $0 }
        menuBarController.registerSystemServices()
        applyAppearance(store.appearance)
        menuBarController.installMainMenu()
        bindStoreCallbacks()

        if store.showDesktopWidget {
            windowLifecycle.setWidgetVisible(true)
        }
        menuBarController.updateMenuBarItem(visible: store.showMenuBarIcon)
        applyGlobalHotKey(enabled: store.globalHotKeyEnabled)
        shortcutRouter.start()
        registerSystemObservers()
        startNetworkMonitor()
        startTickTimer()

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.store.restoreSessionOnLaunch()
            self.didFinishLaunching = true
            let pendingNotifURL = self.store.sessionContext.notificationEngine.flushPendingNotificationTap()
            if let route = self.pendingColdLaunchRoutePath {
                self.pendingColdLaunchRoutePath = nil
                self.pendingColdLaunchServiceCapture = nil
                if self.store.isAuthenticated {
                    let targetSection = Self.section(for: route)
                    self.windowLifecycle.presentMainWindow(section: targetSection, skipStaleRefresh: true)
                    self.store.openFromNotificationURL(route)
                } else {
                    self.windowLifecycle.presentMainWindow(section: .today)
                }
            } else if let payload = self.pendingColdLaunchServiceCapture {
                self.pendingColdLaunchServiceCapture = nil
                self.menuBarController.executeServiceCapture(payload)
            } else if let url = pendingNotifURL, self.store.isAuthenticated {
                let targetSection = Self.section(for: url)
                self.windowLifecycle.presentMainWindow(section: targetSection, skipStaleRefresh: true)
                self.store.openFromNotificationURL(url)
            } else {
                let quietStart = (launchedAtLogin || backgroundFlag)
                    && (self.store.showDesktopWidget || self.store.showMenuBarIcon)
                    && self.store.isAuthenticated
                if !quietStart {
                    self.windowLifecycle.presentMainWindow(section: .today)
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard didFinishLaunching else { return false }
        windowLifecycle.reopenMainWindow()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let oidcURL = urls.first(where: { VitalProtocol.extractOidcCode(from: $0) != nil }) {
            guard didFinishLaunching, !store.isAuthenticated, !store.hasActiveWebAuthSession else {
                return
            }
            windowLifecycle.presentMainWindow(section: .today)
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
                if !windowLifecycle.isMainWindowVisible {
                    windowLifecycle.reopenMainWindow(skipStaleRefresh: true)
                }
            } else {
                windowLifecycle.reopenMainWindow()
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
        shortcutRouter.stop()
        VitalMarkdownEditorRegistry.commitActiveIME()
        store.flushDraftsSync()
        windowLifecycle.cancelPendingTasks()
        wakeDelayTask?.cancel()
        wakeDelayTask = nil
        globalHotKey.unregister()
        pathMonitor.cancel()
        tickTimer?.invalidate()
        store.syncSocket.stop()
    }

    // MARK: - Wiring & Infrastructure

    private func bindStoreCallbacks() {
        store.onAppearanceChanged = { [weak self] mode in
            self?.applyAppearance(mode)
        }
        store.onWidgetVisibilityChanged = { [weak self] visible in
            self?.windowLifecycle.setWidgetVisible(visible)
        }
        store.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.menuBarController.updateMenuBarItem(visible: visible)
        }
        store.onGlobalHotKeyChanged = { [weak self] enabled in
            self?.applyGlobalHotKey(enabled: enabled)
        }
        store.onOpenMainWindow = { [weak self] section in
            self?.windowLifecycle.presentMainWindow(section: section)
        }
        store.onOpenSettings = { [weak self] in
            self?.windowLifecycle.openSettingsWindow()
        }
        store.onShowStickyAlert = { [weak self] item in
            self?.windowLifecycle.enqueueStickyAlert(item)
        }
        store.onClearStickyAlerts = { [weak self] in
            self?.windowLifecycle.clearStickyAlerts()
        }
        store.onDraftsClearedWhileWindowHidden = { [weak self] in
            self?.windowLifecycle.closeMainWindowForMemory()
        }
        store.onBadgeChanged = { [weak self] count in
            self?.menuBarController.updateBadges(count: count)
        }
        store.sessionContext.onPurgeUICaches = {
            RemoteImageCache.shared.clear()
            MarkdownDocumentView.clearCache()
            MarkdownEngineCaches.clearAll()
            URLCache.shared.removeAllCachedResponses()
        }
    }

    private func registerSystemObservers() {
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
    }

    private func startNetworkMonitor() {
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
                self?.windowLifecycle.triggerGlobalQuickCreate()
            }
            if !ok {
                store.showToast("全局热键 ⌃⌥⌘V 注册失败（可能被其他应用占用）", isError: true)
            }
        } else {
            globalHotKey.unregister()
        }
    }

    private func applyAppearance(_ mode: AppearanceMode) {
        NSApp.appearance = mode.nsAppearance
    }

    private static func section(for route: String) -> AppSection {
        switch VitalProtocol.parseAppRoute(from: route) {
        case .today, .outcome: return .today
        case .todos: return .todos
        case .schedule: return .schedule
        case .inbox: return .inbox
        case .habits: return .habits
        case .reports: return .reports
        }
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
        windowLifecycle.repositionWidget()
        store.asleep = false
        // Delay wake sync briefly so Wi-Fi/NWPathMonitor finishes reassociating instead of firing doomed pre-network requests.
        wakeDelayTask?.cancel()
        wakeDelayTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self, !self.store.asleep, self.store.online else { return }
            self.store.handleWakeOrReconnect()
        }
    }
    @objc private func handleScreenChange() { windowLifecycle.repositionWidget() }
    @objc private func handleDayChanged() { store.checkDayRolloverIfNeeded() }
    @objc private func handleAppDidBecomeActive() { store.refreshCalendarAuthState() }

    // MARK: - Main Menu Actions

    @objc func menuNewTask() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        windowLifecycle.reopenMainWindow()
        if store.isAuthenticated { store.presentRootSheet(.quickCreateTask) }
    }
    @objc func menuNewInbox() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        windowLifecycle.reopenMainWindow()
        if store.isAuthenticated { store.presentRootSheet(.quickCreateInbox) }
    }
    @objc func menuPalette() {
        VitalMarkdownEditorRegistry.commitActiveIME()
        windowLifecycle.reopenMainWindow()
        if store.isAuthenticated { store.presentRootSheet(.commandPalette) }
    }
    @objc func menuLocalSearch() {
        shortcutRouter.handleLocalSearch { [weak self] section in
            self?.windowLifecycle.presentMainWindow(section: section)
        }
    }
    @objc func menuUndo() { shortcutRouter.handleUndo() }
    @objc func menuFormatBold() { shortcutRouter.postMarkdownShortcut(.bold) }
    @objc func menuFormatItalic() { shortcutRouter.postMarkdownShortcut(.italic) }
    @objc func menuFormatInlineCode() { shortcutRouter.postMarkdownShortcut(.inlineCode) }
    @objc func menuFormatStrikethrough() { shortcutRouter.postMarkdownShortcut(.strikethrough) }
    @objc func menuFormatLink() { shortcutRouter.postMarkdownShortcut(.link) }
    @objc func menuRefresh() {
        guard store.isAuthenticated else { return }
        Task { await store.refreshActiveSection() }
    }
    @objc func menuShowMain() { windowLifecycle.reopenMainWindow() }
    @objc func menuGoToday() { navigate(.today) }
    @objc func menuGoTodos() { navigate(.todos) }
    @objc func menuGoSchedule() { navigate(.schedule) }
    @objc func menuGoInbox() { navigate(.inbox) }
    @objc func menuGoHabits() { navigate(.habits) }
    @objc func menuGoReports() { navigate(.reports) }
    @objc func menuToggleWidget() { store.showDesktopWidget.toggle() }
    @objc func menuOpenSettings() { windowLifecycle.openSettingsWindow() }
    @objc func menuOpenGitHub() {
        if let url = URL(string: "https://github.com/\(VitalProtocol.githubRepo)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func navigate(_ section: AppSection) {
        VitalMarkdownEditorRegistry.commitActiveIME()
        windowLifecycle.presentMainWindow(section: section, skipStaleRefresh: store.isAuthenticated)
        if store.isAuthenticated {
            Task { await store.refreshActiveSection() }
        }
    }
}
