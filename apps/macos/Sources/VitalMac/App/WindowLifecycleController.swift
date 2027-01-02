import AppKit
import SwiftUI

/// Coordinates main window creation & low-memory teardown, Settings window management,
/// and Desktop Widget / Sticky Alert auxiliary windows.
@MainActor
final class WindowLifecycleController: NSObject, NSWindowDelegate {
    private let store: VitalStore
    private(set) var mainWindow: NSWindow?
    private(set) var settingsWindow: NSWindow?
    private var widgetController: DesktopWidgetController?
    private var hiddenCloseFallbackTask: Task<Void, Never>?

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

    init(store: VitalStore) {
        self.store = store
        super.init()
    }

    var isMainWindowVisible: Bool {
        mainWindow != nil && store.windowVisible
    }

    private func ensureWidgetController() -> DesktopWidgetController {
        if let existing = widgetController { return existing }
        let created = DesktopWidgetController(store: store)
        widgetController = created
        return created
    }

    // MARK: - Main Window Presentation & Low-Memory Teardown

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

    func reopenMainWindow(skipStaleRefresh: Bool = false) {
        presentMainWindow(section: store.activeSection, skipStaleRefresh: skipStaleRefresh)
    }

    /// Closes a hidden main window on the next main-queue turn once all pending drafts/writes finish,
    /// allowing `windowWillClose` to release the SwiftUI hierarchy and trim transient memory in a single pass.
    func closeMainWindowForMemory() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      !self.store.windowVisible,
                      !self.store.hasFlushableUnsavedWork,
                      let win = self.mainWindow else { return }
                self.hiddenCloseFallbackTask?.cancel()
                self.hiddenCloseFallbackTask = nil
                win.close()
            }
        }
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

    // MARK: - Settings Window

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

    // MARK: - Desktop Widget & Sticky Alert Coordination

    func setWidgetVisible(_ visible: Bool) {
        if visible {
            ensureWidgetController().setVisible(true)
        } else {
            widgetController?.setVisible(false)
            widgetController = nil
        }
    }

    func repositionWidget() {
        widgetController?.reposition()
    }

    func triggerGlobalQuickCreate() {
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

    func enqueueStickyAlert(_ item: StickyAlertItem) {
        stickyAlertController.enqueue(item)
    }

    func clearStickyAlerts() {
        stickyAlertController.clearAll()
    }

    func cancelPendingTasks() {
        hiddenCloseFallbackTask?.cancel()
        hiddenCloseFallbackTask = nil
    }
}
