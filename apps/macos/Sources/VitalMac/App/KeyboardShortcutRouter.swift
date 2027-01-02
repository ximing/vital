import AppKit

extension Notification.Name {
    static let vitalFocusLocalSearch = Notification.Name("plus.aimo.vital.mac.focusLocalSearch")
    static let vitalMarkdownShortcut = Notification.Name("plus.aimo.vital.markdownShortcut")
    static let vitalFocusEditorFind = Notification.Name("plus.aimo.vital.focusEditorFind")
    static let vitalCloseEditorFind = Notification.Name("plus.aimo.vital.closeEditorFind")
    static let vitalStepEditorFind = Notification.Name("plus.aimo.vital.stepEditorFind")
}

/// Typed `userInfo` keys shared by `KeyboardShortcutRouter` and `VitalMarkdownEditor`.
enum VitalEditorNotificationKey {
    static let action = "action"
    static let scopeId = "scopeId"
    static let delta = "delta"
}

/// Typed Markdown formatting shortcut actions posted via `.vitalMarkdownShortcut`.
enum VitalMarkdownShortcutAction: String, Sendable {
    case bold
    case italic
    case inlineCode
    case strikethrough
    case link
}

/// Typed notification publishers preserving exact notification names and `userInfo` keys.
enum VitalEditorNotification {
    @MainActor
    static func postFocusLocalSearch(center: NotificationCenter = .default) {
        center.post(name: .vitalFocusLocalSearch, object: nil)
    }

    @MainActor
    static func postMarkdownShortcut(
        _ action: VitalMarkdownShortcutAction,
        center: NotificationCenter = .default
    ) {
        center.post(
            name: .vitalMarkdownShortcut,
            object: nil,
            userInfo: [VitalEditorNotificationKey.action: action.rawValue]
        )
    }

    @MainActor
    static func postFocusFind(scopeId: UUID, center: NotificationCenter = .default) {
        center.post(
            name: .vitalFocusEditorFind,
            object: nil,
            userInfo: [VitalEditorNotificationKey.scopeId: scopeId]
        )
    }

    @MainActor
    static func postCloseFind(scopeId: UUID, center: NotificationCenter = .default) {
        center.post(
            name: .vitalCloseEditorFind,
            object: nil,
            userInfo: [VitalEditorNotificationKey.scopeId: scopeId]
        )
    }

    @MainActor
    static func postStepFind(delta: Int, scopeId: UUID, center: NotificationCenter = .default) {
        center.post(
            name: .vitalStepEditorFind,
            object: nil,
            userInfo: [
                VitalEditorNotificationKey.delta: delta,
                VitalEditorNotificationKey.scopeId: scopeId,
            ]
        )
    }
}

/// Named macOS hardware virtual key codes used by local shortcut routing.
enum VitalKeyCode: UInt16, Sendable {
    case returnKey = 36
    case space = 49
    case delete = 51
    case escape = 53
    case keypadEnter = 76
    case downArrow = 125
    case upArrow = 126

    var isReturnOrEnter: Bool {
        self == .returnKey || self == .keypadEnter
    }
}

/// Routes window-level local keyboard shortcuts, Markdown Find/formatting commands, and scoped Undo.
@MainActor
final class KeyboardShortcutRouter {
    struct KeyModifiers: OptionSet, Equatable, Sendable {
        let rawValue: UInt8

        static let command = KeyModifiers(rawValue: 1 << 0)
        static let option = KeyModifiers(rawValue: 1 << 1)
        static let control = KeyModifiers(rawValue: 1 << 2)
        static let shift = KeyModifiers(rawValue: 1 << 3)

        init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        init(eventFlags: NSEvent.ModifierFlags) {
            var value: KeyModifiers = []
            if eventFlags.contains(.command) { value.insert(.command) }
            if eventFlags.contains(.option) { value.insert(.option) }
            if eventFlags.contains(.control) { value.insert(.control) }
            if eventFlags.contains(.shift) { value.insert(.shift) }
            self = value
        }
    }

    /// Snapshot of window, editor, and store state evaluated purely by `resolve(...)`.
    struct KeyContext: Equatable, Sendable {
        var hasMarkedText: Bool = false
        var escapeFindScopeId: UUID? = nil
        var activeFindScopeId: UUID? = nil
        var isFindFieldFocused: Bool = false
        var isInspectorOpen: Bool = false
        var firstResponderIsTextView: Bool = false
        var firstResponderIsTextOrControl: Bool = false
        var firstResponderIsWindowNeutral: Bool = true
        var activeSection: AppSection = .today
        var isTodayInspectorOpen: Bool = false
        var hasTargetTask: Bool = false
        var canDeleteTargetTask: Bool = false
    }

    enum Action: Equatable, Sendable {
        case passThrough
        case closeEditorFind(scopeId: UUID)
        case blurFirstResponder
        case closeTaskInspector
        case stepEditorFind(delta: Int, scopeId: UUID)
        case selectAdjacentTask(isTodos: Bool, delta: Int)
        case toggleTargetTask
        case deleteTargetTask
    }

    private let store: VitalStore
    private let mainWindowProvider: @MainActor () -> NSWindow?
    private var keyDownMonitor: Any?

    init(store: VitalStore, mainWindowProvider: @escaping @MainActor () -> NSWindow?) {
        self.store = store
        self.mainWindowProvider = mainWindowProvider
    }

    func start() {
        stop()
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalKeyDown(event)
        }
    }

    func stop() {
        if let monitor = keyDownMonitor {
            NSEvent.removeMonitor(monitor)
            keyDownMonitor = nil
        }
    }

    /// Pure routing decision function for unit-testable local keyboard shortcut resolution.
    nonisolated static func resolve(
        keyCode rawKeyCode: UInt16,
        modifiers: KeyModifiers,
        charactersIgnoringModifiers: String?,
        isARepeat: Bool,
        context: KeyContext
    ) -> Action {
        let keyCode = VitalKeyCode(rawValue: rawKeyCode)

        // Escape closes an open Markdown editor Find bar only when that editor/Find bar owns focus,
        // otherwise dismisses/blurs the shared task inspector drawer without interrupting active IME composition.
        if modifiers.isEmpty && keyCode == .escape && !isARepeat {
            if context.hasMarkedText {
                return .passThrough
            }
            if let scopeId = context.escapeFindScopeId {
                return .closeEditorFind(scopeId: scopeId)
            }
            if context.isInspectorOpen {
                if context.firstResponderIsTextView {
                    return .blurFirstResponder
                }
                if context.firstResponderIsTextOrControl {
                    return .passThrough
                }
                return .closeTaskInspector
            }
        }

        // In-document Find match stepping (⌘G / ⇧⌘G scoped to active Find bar; ⇧↩ while Find field is focused).
        if let scopeId = context.activeFindScopeId {
            if context.hasMarkedText {
                return .passThrough
            }
            if (modifiers == [.command] || modifiers == [.command, .shift]),
               charactersIgnoringModifiers?.lowercased() == "g" {
                let delta = modifiers.contains(.shift) ? -1 : 1
                return .stepEditorFind(delta: delta, scopeId: scopeId)
            }
            if context.isFindFieldFocused,
               modifiers == [.shift],
               keyCode?.isReturnOrEnter == true,
               !isARepeat {
                return .stepEditorFind(delta: -1, scopeId: scopeId)
            }
        }

        let isTodos = (context.activeSection == .todos)
        let isTodayInspector = (context.activeSection == .today && context.isTodayInspectorOpen)
        guard isTodos || isTodayInspector else {
            return .passThrough
        }

        // Never intercept Space / Arrow keys while any text input or interactive AppKit control holds focus.
        if context.firstResponderIsTextView || context.firstResponderIsTextOrControl {
            return .passThrough
        }

        // Up / Down arrows navigate tasks.
        if modifiers.isEmpty && (keyCode == .upArrow || keyCode == .downArrow) {
            let delta = (keyCode == .upArrow) ? -1 : 1
            return .selectAdjacentTask(isTodos: isTodos, delta: delta)
        }

        // Space toggles completion on selected task (ignore key auto-repeat and Full Keyboard Access focused controls).
        if modifiers.isEmpty && keyCode == .space && !isARepeat,
           context.firstResponderIsWindowNeutral,
           context.hasTargetTask {
            return .toggleTargetTask
        }

        // Cmd+Delete deletes selected task (ignore key auto-repeat and protect habit instances & read-only calendar mirrors).
        if modifiers == [.command] && keyCode == .delete && !isARepeat,
           context.canDeleteTargetTask {
            return .deleteTargetTask
        }

        return .passThrough
    }

    func handleLocalKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let mainWindow = mainWindowProvider(),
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

        let isTodos = (store.activeSection == .todos)
        let isTodayInspectorOpen = store.isInspectorOpen(in: .today)
        let targetTask: VitalTask? = (isTodos || (store.activeSection == .today && isTodayInspectorOpen))
            ? shortcutTargetTask(isTodos: isTodos)
            : nil

        let responder = mainWindow.firstResponder
        let textView = responder as? NSTextView
        let context = KeyContext(
            hasMarkedText: textView?.hasMarkedText() == true,
            escapeFindScopeId: VitalMarkdownEditorRegistry.shouldEscapeCloseFindBar(in: mainWindow),
            activeFindScopeId: VitalMarkdownEditorRegistry.activeFindScopeId,
            isFindFieldFocused: VitalMarkdownEditorRegistry.isFindFieldFocused,
            isInspectorOpen: store.isInspectorOpen(in: store.activeSection),
            firstResponderIsTextView: textView != nil,
            firstResponderIsTextOrControl: (responder is NSText || responder is NSControl),
            firstResponderIsWindowNeutral: (responder == nil || responder === mainWindow || responder === mainWindow.contentView),
            activeSection: store.activeSection,
            isTodayInspectorOpen: isTodayInspectorOpen,
            hasTargetTask: targetTask != nil,
            canDeleteTargetTask: targetTask.map { $0.habitId == nil && $0.calendarKey == nil } ?? false
        )

        let action = Self.resolve(
            keyCode: event.keyCode,
            modifiers: KeyModifiers(eventFlags: event.modifierFlags),
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            isARepeat: event.isARepeat,
            context: context
        )

        switch action {
        case .passThrough:
            return event
        case .closeEditorFind(let scopeId):
            VitalEditorNotification.postCloseFind(scopeId: scopeId)
            return nil
        case .blurFirstResponder:
            mainWindow.makeFirstResponder(nil)
            return nil
        case .closeTaskInspector:
            store.closeTaskInspector()
            return nil
        case .stepEditorFind(let delta, let scopeId):
            VitalEditorNotification.postStepFind(delta: delta, scopeId: scopeId)
            return nil
        case .selectAdjacentTask(let isTodos, let delta):
            if isTodos {
                store.selectAdjacentTask(delta: delta)
            } else {
                store.selectAdjacentTodayTask(delta: delta)
            }
            return nil
        case .toggleTargetTask:
            guard let targetTask else { return event }
            Task { await store.toggleTaskCompletion(targetTask) }
            return nil
        case .deleteTargetTask:
            guard let targetTask else { return event }
            Task { await store.deleteTask(targetTask) }
            return nil
        }
    }

    func handleLocalSearch(presentMainWindow: @MainActor (AppSection) -> Void) {
        if let mainWindow = mainWindowProvider(),
           NSApp.keyWindow === mainWindow,
           mainWindow.attachedSheet == nil,
           store.isAuthenticated,
           store.activeRootSheet == nil,
           (VitalMarkdownEditorRegistry.hasOpenFindBar
                || ((mainWindow.firstResponder as? NSTextView).map { !$0.isFieldEditor } == true)),
           let scopeId = VitalMarkdownEditorRegistry.targetScopeForFocusFind(in: mainWindow) {
            VitalEditorNotification.postFocusFind(scopeId: scopeId)
            return
        }
        presentMainWindow(store.activeSection)
        guard store.isAuthenticated else { return }
        if store.activeSection == .todos || store.activeSection == .inbox {
            if store.activeRootSheet != nil {
                store.presentRootSheet(nil)
            }
            VitalEditorNotification.postFocusLocalSearch()
        } else {
            store.presentRootSheet(.commandPalette)
        }
    }

    func handleUndo() {
        // When a text editor/field has focus, keep undo scoped to text rather than accidentally undoing task completion/deletion.
        if let tv = NSApp.keyWindow?.firstResponder as? NSTextView {
            // Never trigger undo mid-IME composition.
            if tv.hasMarkedText() { return }
            // Route through the responder chain so `NativeTextView.undo(_:)` validates the undo baseline first.
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
            return
        }
        // Only undo task actions when the main window is frontmost without an active sheet (never from Settings window).
        guard let mainWindow = mainWindowProvider(),
              NSApp.keyWindow === mainWindow,
              mainWindow.attachedSheet == nil else { return }
        Task { _ = await store.undoLastAction() }
    }

    func postMarkdownShortcut(_ action: VitalMarkdownShortcutAction) {
        guard let mainWindow = mainWindowProvider(),
              NSApp.keyWindow === mainWindow,
              mainWindow.attachedSheet == nil,
              store.isAuthenticated,
              store.activeRootSheet == nil,
              let tv = mainWindow.firstResponder as? NSTextView,
              !tv.isFieldEditor,
              !tv.hasMarkedText() else { return }
        VitalEditorNotification.postMarkdownShortcut(action)
    }

    private func shortcutTargetTask(isTodos: Bool) -> VitalTask? {
        if isTodos {
            guard let id = store.selectedTaskId else { return nil }
            return store.tasks.first(where: { $0.id == id })
        }
        return store.inspectedTask(in: .today)
    }
}
