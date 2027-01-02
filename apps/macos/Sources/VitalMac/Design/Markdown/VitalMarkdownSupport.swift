import AppKit
import MarkdownEngine
import Observation

// MARK: - Vital Wiki-Link Resolver (Lossless `[[task:<uuid>]]` / `[[inbox:<uuid>]]`)

/// Resolves Vital's native entity references (`[[task:<uuid>]]` / `[[inbox:<uuid>]]`) without rewriting
/// storage syntax into `[[Name|id]]` (returning empty `id` preserves exact server/Web storage format).
struct VitalWikiLinkResolver: WikiLinkResolver {
    typealias EntityReference = VitalEntitySyntax.EntityRef

    static func parseEntity(_ raw: String) -> (kind: String, id: String)? {
        VitalEntitySyntax.parseEntity(raw)
    }

    static func stripCodeBlocksAndSpans(from text: String) -> String {
        VitalEntitySyntax.stripCodeBlocksAndSpans(from: text)
    }

    /// Extracts deduplicated `[[task:<uuid>]]` / `[[inbox:<uuid>]]` references in first-seen order,
    /// ignoring fenced code blocks and inline code spans.
    static func extractEntities(from text: String) -> [EntityReference] {
        VitalEntitySyntax.extractEntityRefs(from: text)
    }

    func resolve(displayName: String, range: NSRange) -> WikiLinkResolution? {
        guard Self.parseEntity(displayName) != nil else { return nil }
        // Empty `id` keeps `WikiLinkService.makeStorageState` 100% lossless (`[[task:<uuid>]]`).
        return WikiLinkResolution(id: "", exists: true)
    }
}

// MARK: - Mineral Garden Code Block Highlighter

struct VitalPlainCodeHighlighter: SyntaxHighlighter {
    static let appearanceChanged = Notification.Name("plus.aimo.vital.markdown.codeAppearanceChanged")

    func codeFont(size: CGFloat) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func backgroundColor() -> NSColor {
        Theme.nsSurfaceMuted
    }

    func highlight(code: String, language: String?) -> NSAttributedString? {
        nil
    }

    var appearanceDidChangeNotification: Notification.Name? {
        Self.appearanceChanged
    }
}

// MARK: - Surface Style & Selection Formatting State

enum VitalMarkdownSurfaceStyle {
    case subtle
    case paper
}

struct VitalMarkdownSelectionState: Equatable {
    var isBold: Bool = false
    var isItalic: Bool = false
    var isStrikethrough: Bool = false
    var isInlineCode: Bool = false
    var headingLevel: Int = 0
    var isUnorderedList: Bool = false
    var isOrderedList: Bool = false
    var isTaskList: Bool = false
    var isBlockquote: Bool = false

    mutating func apply(userInfo: [AnyHashable: Any]) {
        if let active = userInfo["isBold"] as? Bool { isBold = active }
        if let active = userInfo["isItalic"] as? Bool { isItalic = active }
        if let active = userInfo["isStrikethrough"] as? Bool { isStrikethrough = active }
        if let active = userInfo["isInlineCode"] as? Bool { isInlineCode = active }
        if let level = userInfo["headingLevel"] as? Int { headingLevel = level }
        if let active = userInfo["isUnorderedList"] as? Bool { isUnorderedList = active }
        if let active = userInfo["isOrderedList"] as? Bool { isOrderedList = active }
        if let active = userInfo["isTaskList"] as? Bool { isTaskList = active }
        if let active = userInfo["isBlockquote"] as? Bool { isBlockquote = active }
    }

    mutating func reset() {
        self = VitalMarkdownSelectionState()
    }
}

// MARK: - Editor Registry (Safe IME Commit & Find Bar Keyboard Coordination)

/// Coordinates active editor Find bar state and safe AppKit IME commits across window-level
/// keyboard shortcuts and cross-pane navigation.
@MainActor
enum VitalMarkdownEditorRegistry {
    private static var openFindBarOrder: [UUID] = []
    private static var focusedEditorScopeId: UUID? = nil
    private static var focusedFindFieldScopeId: UUID? = nil
    private static var focusedReplaceFieldScopeId: UUID? = nil

    static var hasOpenFindBar: Bool { !openFindBarOrder.isEmpty }
    static var isFindFieldFocused: Bool { focusedFindFieldScopeId != nil }

    static var activeFindScopeId: UUID? {
        if let id = focusedFindFieldScopeId ?? focusedReplaceFieldScopeId,
           openFindBarOrder.contains(id) {
            return id
        }
        if let id = focusedEditorScopeId,
           openFindBarOrder.contains(id) {
            return id
        }
        return openFindBarOrder.last
    }

    static func shouldEscapeCloseFindBar(in mainWindow: NSWindow) -> UUID? {
        if let id = focusedFindFieldScopeId ?? focusedReplaceFieldScopeId,
           openFindBarOrder.contains(id) {
            return id
        }
        if let id = focusedEditorScopeId,
           openFindBarOrder.contains(id) {
            return id
        }
        if let responder = mainWindow.firstResponder,
           (responder is NSTextView || responder is NSText || responder is NSControl) {
            return nil
        }
        return openFindBarOrder.last
    }

    static func targetScopeForFocusFind(in mainWindow: NSWindow) -> UUID? {
        if let id = focusedEditorScopeId {
            return id
        }
        if let id = focusedFindFieldScopeId ?? focusedReplaceFieldScopeId,
           openFindBarOrder.contains(id) {
            return id
        }
        return openFindBarOrder.last
    }

    static func setEditorFocused(_ focused: Bool, scopeId: UUID) {
        if focused {
            focusedEditorScopeId = scopeId
            if openFindBarOrder.contains(scopeId) {
                openFindBarOrder.removeAll { $0 == scopeId }
                openFindBarOrder.append(scopeId)
            }
        } else if focusedEditorScopeId == scopeId {
            focusedEditorScopeId = nil
        }
    }

    static func setFindBarOpen(_ open: Bool, scopeId: UUID) {
        openFindBarOrder.removeAll { $0 == scopeId }
        if open {
            openFindBarOrder.append(scopeId)
        } else {
            if focusedFindFieldScopeId == scopeId {
                focusedFindFieldScopeId = nil
            }
            if focusedReplaceFieldScopeId == scopeId {
                focusedReplaceFieldScopeId = nil
            }
        }
    }

    static func setFindFieldFocused(_ focused: Bool, scopeId: UUID) {
        if focused {
            focusedFindFieldScopeId = scopeId
            if openFindBarOrder.contains(scopeId) {
                openFindBarOrder.removeAll { $0 == scopeId }
                openFindBarOrder.append(scopeId)
            }
        } else if focusedFindFieldScopeId == scopeId {
            focusedFindFieldScopeId = nil
        }
    }

    static func setReplaceFieldFocused(_ focused: Bool, scopeId: UUID) {
        if focused {
            focusedReplaceFieldScopeId = scopeId
            if openFindBarOrder.contains(scopeId) {
                openFindBarOrder.removeAll { $0 == scopeId }
                openFindBarOrder.append(scopeId)
            }
        } else if focusedReplaceFieldScopeId == scopeId {
            focusedReplaceFieldScopeId = nil
        }
    }

    static func unregister(scopeId: UUID) {
        openFindBarOrder.removeAll { $0 == scopeId }
        if focusedEditorScopeId == scopeId {
            focusedEditorScopeId = nil
        }
        if focusedFindFieldScopeId == scopeId {
            focusedFindFieldScopeId = nil
        }
        if focusedReplaceFieldScopeId == scopeId {
            focusedReplaceFieldScopeId = nil
        }
    }

    static func commitActiveIME() {
        guard let tv = NSApp?.keyWindow?.firstResponder as? NSTextView, tv.hasMarkedText() else { return }
        tv.unmarkText()
        tv.inputContext?.discardMarkedText()
        if tv.isFieldEditor {
            tv.didChangeText()
        }
    }
}

// MARK: - Per-Instance Scoped Format Bus

/// Gives each `VitalMarkdownEditor` instance isolated notification names so formatting actions
/// in one editor (e.g., side drawer vs main pane) never cross-fire into another open editor.
@MainActor
@Observable
final class VitalMarkdownBusScope {
    private final class UploadTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [UUID: Task<Void, Never>] = [:]

        func register(_ task: Task<Void, Never>, id: UUID) {
            lock.lock()
            tasks[id] = task
            lock.unlock()
        }

        func remove(id: UUID) {
            lock.lock()
            tasks.removeValue(forKey: id)
            lock.unlock()
        }

        func cancelAll() {
            lock.lock()
            let active = Array(tasks.values)
            tasks.removeAll()
            lock.unlock()
            for task in active {
                task.cancel()
            }
        }
    }

    @ObservationIgnored let id = UUID()
    @ObservationIgnored let bus: MarkdownEditorBus
    @ObservationIgnored let applyTaskListName: Notification.Name
    @ObservationIgnored let selectionFormattingName: Notification.Name
    @ObservationIgnored let findResultsName: Notification.Name

    @ObservationIgnored var activeDocumentId: String = ""
    @ObservationIgnored var isDisappeared: Bool = false
    var activeUploads: Int = 0

    @ObservationIgnored private let uploadBox = UploadTaskBox()

    init() {
        let prefix = "plus.aimo.vital.md.\(id.uuidString)."
        let applyTaskList = Notification.Name(prefix + "taskList")
        let selFormatting = Notification.Name(prefix + "selFormatting")
        let findRes = Notification.Name(prefix + "findResults")
        self.applyTaskListName = applyTaskList
        self.selectionFormattingName = selFormatting
        self.findResultsName = findRes

        var builtBus = MarkdownEditorBus()
        builtBus.applyBoldRequest = Notification.Name(prefix + "bold")
        builtBus.applyItalicRequest = Notification.Name(prefix + "italic")
        builtBus.applyHeadingRequest = Notification.Name(prefix + "heading")
        builtBus.applyHighlightRequest = Notification.Name(prefix + "highlight")
        builtBus.applyStrikethroughRequest = Notification.Name(prefix + "strike")
        builtBus.applyInlineCodeRequest = Notification.Name(prefix + "inlineCode")
        builtBus.applyBlockquoteRequest = Notification.Name(prefix + "quote")
        builtBus.applyUnorderedListRequest = Notification.Name(prefix + "ul")
        builtBus.applyOrderedListRequest = Notification.Name(prefix + "ol")
        builtBus.applyTaskListRequest = applyTaskList
        builtBus.applyLinkRequest = Notification.Name(prefix + "link")
        builtBus.applyCodeBlockRequest = Notification.Name(prefix + "codeBlock")
        builtBus.applyHorizontalRuleRequest = Notification.Name(prefix + "hr")
        builtBus.applyInsertTextRequest = Notification.Name(prefix + "insertText")
        builtBus.selectionBoldDidChange = nil
        builtBus.selectionItalicDidChange = nil
        builtBus.selectionFormattingDidChange = selFormatting
        builtBus.findClearHighlights = Notification.Name(prefix + "findClear")
        builtBus.findQuery = Notification.Name(prefix + "findQuery")
        builtBus.findResults = findRes
        builtBus.replaceCurrent = Notification.Name(prefix + "replaceCurrent")
        builtBus.replaceAll = Notification.Name(prefix + "replaceAll")
        self.bus = builtBus
    }

    func post(_ name: Notification.Name?, userInfo: [AnyHashable: Any]? = nil) {
        guard let name else { return }
        NotificationCenter.default.post(name: name, object: nil, userInfo: userInfo)
    }

    func startUploadTask(_ operation: @escaping @MainActor () async -> Void) {
        let taskId = UUID()
        let box = uploadBox
        let task = Task { @MainActor in
            defer { box.remove(id: taskId) }
            await operation()
        }
        box.register(task, id: taskId)
    }

    nonisolated func registerUploadTask(_ task: Task<Void, Never>, id: UUID = UUID()) {
        uploadBox.register(task, id: id)
    }

    nonisolated func removeUploadTask(id: UUID) {
        uploadBox.remove(id: id)
    }

    nonisolated func cancelAllUploads() {
        uploadBox.cancelAll()
    }

    deinit {
        uploadBox.cancelAll()
        let scopeId = id
        Task { @MainActor in
            VitalMarkdownEditorRegistry.unregister(scopeId: scopeId)
        }
    }
}
