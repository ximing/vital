import AppKit

struct ServiceCapturePayload: Equatable, Sendable {
    let text: String?
    let fileURLs: [URL]
    let pngData: Data?
    let tiffData: Data?
}

/// Owns the macOS status bar item, dynamic menu construction, Dock/StatusBar badge deduplication,
/// and the macOS System Services right-click capture provider (`NSServices`).
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let store: VitalStore
    private let onOpenMainWindow: @MainActor (AppSection) -> Void
    private let onOpenSettings: @MainActor () -> Void
    private let onNewTask: @MainActor () -> Void
    private let onNewInbox: @MainActor () -> Void

    var isLaunchFinished: () -> Bool = { true }
    var onColdLaunchServiceCapture: ((ServiceCapturePayload) -> Void)?

    private var statusItem: NSStatusItem?
    private(set) var lastBadgeCount: Int?

    init(
        store: VitalStore,
        onOpenMainWindow: @escaping @MainActor (AppSection) -> Void,
        onOpenSettings: @escaping @MainActor () -> Void,
        onNewTask: @escaping @MainActor () -> Void,
        onNewInbox: @escaping @MainActor () -> Void
    ) {
        self.store = store
        self.onOpenMainWindow = onOpenMainWindow
        self.onOpenSettings = onOpenSettings
        self.onNewTask = onNewTask
        self.onNewInbox = onNewInbox
        super.init()
    }

    func registerSystemServices() {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
    }

    // MARK: - Application Main Menu Bar

    func installMainMenu() {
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
            m.addItem(withTitle: "设置…", action: #selector(VitalAppDelegate.menuOpenSettings), keyEquivalent: ",")
            m.addItem(.separator())
            m.addItem(withTitle: "隐藏 Vital", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
            let hideOthers = m.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            hideOthers.keyEquivalentModifierMask = [.command, .option]
            m.addItem(withTitle: "显示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
            m.addItem(.separator())
            m.addItem(withTitle: "退出 Vital", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        }

        addSubmenu("文件") { m in
            m.addItem(withTitle: "新建任务", action: #selector(VitalAppDelegate.menuNewTask), keyEquivalent: "n")
            let inbox = m.addItem(withTitle: "快速收集", action: #selector(VitalAppDelegate.menuNewInbox), keyEquivalent: "n")
            inbox.keyEquivalentModifierMask = [.command, .shift]
            m.addItem(.separator())
            m.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        }

        addSubmenu("编辑") { m in
            m.addItem(withTitle: "撤销", action: #selector(VitalAppDelegate.menuUndo), keyEquivalent: "z")
            let redo = m.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
            redo.keyEquivalentModifierMask = [.command, .shift]
            m.addItem(.separator())
            m.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
            m.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
            m.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
            m.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
            m.addItem(.separator())
            m.addItem(withTitle: "当前页筛选", action: #selector(VitalAppDelegate.menuLocalSearch), keyEquivalent: "f")
            m.addItem(withTitle: "命令面板与搜索", action: #selector(VitalAppDelegate.menuPalette), keyEquivalent: "k")
            let globalSearch = m.addItem(withTitle: "全局搜索", action: #selector(VitalAppDelegate.menuPalette), keyEquivalent: "f")
            globalSearch.keyEquivalentModifierMask = [.command, .shift]
        }

        addSubmenu("格式") { m in
            m.addItem(withTitle: "加粗", action: #selector(VitalAppDelegate.menuFormatBold), keyEquivalent: "b")
            m.addItem(withTitle: "斜体", action: #selector(VitalAppDelegate.menuFormatItalic), keyEquivalent: "i")
            m.addItem(withTitle: "行内代码", action: #selector(VitalAppDelegate.menuFormatInlineCode), keyEquivalent: "e")
            let strike = m.addItem(withTitle: "删除线", action: #selector(VitalAppDelegate.menuFormatStrikethrough), keyEquivalent: "x")
            strike.keyEquivalentModifierMask = [.command, .shift]
            let link = m.addItem(withTitle: "插入链接…", action: #selector(VitalAppDelegate.menuFormatLink), keyEquivalent: "k")
            link.keyEquivalentModifierMask = [.command, .shift]
        }

        addSubmenu("显示") { m in
            m.addItem(withTitle: "今天", action: #selector(VitalAppDelegate.menuGoToday), keyEquivalent: "1")
            m.addItem(withTitle: "待办", action: #selector(VitalAppDelegate.menuGoTodos), keyEquivalent: "2")
            m.addItem(withTitle: "日程", action: #selector(VitalAppDelegate.menuGoSchedule), keyEquivalent: "3")
            m.addItem(withTitle: "收集", action: #selector(VitalAppDelegate.menuGoInbox), keyEquivalent: "4")
            m.addItem(withTitle: "习惯", action: #selector(VitalAppDelegate.menuGoHabits), keyEquivalent: "5")
            m.addItem(withTitle: "回顾", action: #selector(VitalAppDelegate.menuGoReports), keyEquivalent: "6")
            m.addItem(.separator())
            m.addItem(withTitle: "刷新", action: #selector(VitalAppDelegate.menuRefresh), keyEquivalent: "r")
        }

        addSubmenu("窗口") { m in
            m.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
            m.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
            m.addItem(.separator())
            m.addItem(withTitle: "打开主窗口", action: #selector(VitalAppDelegate.menuShowMain), keyEquivalent: "0")
            let widget = m.addItem(withTitle: "显示或隐藏桌面小组件", action: #selector(VitalAppDelegate.menuToggleWidget), keyEquivalent: "w")
            widget.keyEquivalentModifierMask = [.command, .option]
        }

        addSubmenu("帮助") { m in
            m.addItem(withTitle: "访问 GitHub", action: #selector(VitalAppDelegate.menuOpenGitHub), keyEquivalent: "")
        }

        NSApp.mainMenu = bar
    }

    // MARK: - Badges & Menu Bar Status Item

    func updateBadges(count: Int, force: Bool = false) {
        guard force || lastBadgeCount != count else { return }
        lastBadgeCount = count
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        if let button = statusItem?.button {
            button.title = count > 0 ? " \(count)" : ""
        }
    }

    func updateMenuBarItem(visible: Bool) {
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

    @objc private func menuNewTask() { onNewTask() }
    @objc private func menuNewInbox() { onNewInbox() }
    @objc private func menuShowMain() { onOpenMainWindow(store.activeSection) }
    @objc private func menuToggleWidget() { store.showDesktopWidget.toggle() }
    @objc private func menuOpenSettings() { onOpenSettings() }

    @objc private func menuToggleQuickTask(_ sender: NSMenuItem) {
        guard let taskId = sender.representedObject as? String,
              let task = store.widget.todayTasks.first(where: { $0.id == taskId }) else { return }
        Task { await store.toggleTaskCompletion(task) }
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

        var pngData: Data? = nil
        var tiffData: Data? = nil
        if fileURLs.isEmpty {
            if let png = pboard.data(forType: .png), png.count <= 25 * 1024 * 1024 {
                pngData = png
            } else if let tiff = pboard.data(forType: .tiff), tiff.count <= 40 * 1024 * 1024 {
                tiffData = tiff
            }
        }

        let payload = ServiceCapturePayload(
            text: text,
            fileURLs: fileURLs,
            pngData: pngData,
            tiffData: tiffData
        )
        if !isLaunchFinished() {
            onColdLaunchServiceCapture?(payload)
            return
        }
        executeServiceCapture(payload)
    }

    func executeServiceCapture(_ payload: ServiceCapturePayload) {
        if payload.fileURLs.isEmpty {
            if let png = payload.pngData, png.count <= 25 * 1024 * 1024 {
                onOpenMainWindow(.inbox)
                if store.isAuthenticated {
                    store.handleSystemServiceCapture(
                        text: payload.text,
                        fileURLs: [],
                        imageData: (png, "image/png", "service-\(Int(Date().timeIntervalSince1970)).png")
                    )
                }
                return
            } else if let tiff = payload.tiffData, tiff.count <= 40 * 1024 * 1024 {
                onOpenMainWindow(.inbox)
                if store.isAuthenticated {
                    let store = self.store
                    let gen = store.sessionGeneration
                    let text = payload.text
                    Task.detached(priority: .userInitiated) {
                        guard let rep = NSBitmapImageRep(data: tiff),
                              let png = rep.representation(using: .png, properties: [:]),
                              png.count <= 25 * 1024 * 1024 else {
                            await MainActor.run {
                                guard store.sessionGeneration == gen, store.isAuthenticated else { return }
                                store.showToast("剪贴板图片超过 25MB 限制", isError: true)
                            }
                            return
                        }
                        let filename = "service-\(Int(Date().timeIntervalSince1970)).png"
                        await MainActor.run {
                            guard store.sessionGeneration == gen, store.isAuthenticated else { return }
                            store.handleSystemServiceCapture(
                                text: text,
                                fileURLs: [],
                                imageData: (png, "image/png", filename)
                            )
                        }
                    }
                }
                return
            }
        }
        onOpenMainWindow(.inbox)
        if store.isAuthenticated {
            store.handleSystemServiceCapture(text: payload.text, fileURLs: payload.fileURLs, imageData: nil)
        }
    }
}
