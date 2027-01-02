import AppKit
import MarkdownEngine
import Observation
import os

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
    private nonisolated static let registeredScopesLock = OSAllocatedUnfairLock(initialState: Set<UUID>())

    private(set) static var deinitUnregisterCountForTesting: Int = 0

    static func resetDeinitUnregisterCountForTesting() {
        deinitUnregisterCountForTesting = 0
    }

    nonisolated static func isScopeRegistered(_ scopeId: UUID) -> Bool {
        registeredScopesLock.withLock { $0.contains(scopeId) }
    }

    private static func syncRegisteredFlag(for scopeId: UUID) {
        let isActive = openFindBarOrder.contains(scopeId)
            || focusedEditorScopeId == scopeId
            || focusedFindFieldScopeId == scopeId
            || focusedReplaceFieldScopeId == scopeId
        registeredScopesLock.withLock { set in
            if isActive {
                set.insert(scopeId)
            } else {
                set.remove(scopeId)
            }
        }
    }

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
        let previous = focusedEditorScopeId
        if focused {
            focusedEditorScopeId = scopeId
            if openFindBarOrder.contains(scopeId) {
                openFindBarOrder.removeAll { $0 == scopeId }
                openFindBarOrder.append(scopeId)
            }
        } else if focusedEditorScopeId == scopeId {
            focusedEditorScopeId = nil
        }
        if let previous, previous != scopeId {
            syncRegisteredFlag(for: previous)
        }
        syncRegisteredFlag(for: scopeId)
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
        syncRegisteredFlag(for: scopeId)
    }

    static func setFindFieldFocused(_ focused: Bool, scopeId: UUID) {
        let previous = focusedFindFieldScopeId
        if focused {
            focusedFindFieldScopeId = scopeId
            if openFindBarOrder.contains(scopeId) {
                openFindBarOrder.removeAll { $0 == scopeId }
                openFindBarOrder.append(scopeId)
            }
        } else if focusedFindFieldScopeId == scopeId {
            focusedFindFieldScopeId = nil
        }
        if let previous, previous != scopeId {
            syncRegisteredFlag(for: previous)
        }
        syncRegisteredFlag(for: scopeId)
    }

    static func setReplaceFieldFocused(_ focused: Bool, scopeId: UUID) {
        let previous = focusedReplaceFieldScopeId
        if focused {
            focusedReplaceFieldScopeId = scopeId
            if openFindBarOrder.contains(scopeId) {
                openFindBarOrder.removeAll { $0 == scopeId }
                openFindBarOrder.append(scopeId)
            }
        } else if focusedReplaceFieldScopeId == scopeId {
            focusedReplaceFieldScopeId = nil
        }
        if let previous, previous != scopeId {
            syncRegisteredFlag(for: previous)
        }
        syncRegisteredFlag(for: scopeId)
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
        registeredScopesLock.withLock { _ = $0.remove(scopeId) }
    }

    static func unregisterFromDeinit(scopeId: UUID) {
        deinitUnregisterCountForTesting += 1
        unregister(scopeId: scopeId)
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
    private struct LifecycleState: Sendable {
        var didRegister: Bool = false
        var uploadTasks: [UUID: Task<Void, Never>] = [:]
    }

    @ObservationIgnored let id = UUID()
    @ObservationIgnored private var _cachedBus: MarkdownEditorBus? = nil
    @ObservationIgnored private let lifecycleLock = OSAllocatedUnfairLock(initialState: LifecycleState())

    @ObservationIgnored var activeDocumentId: String = ""
    @ObservationIgnored var isDisappeared: Bool = false
    var activeUploads: Int = 0

    init() {}

    nonisolated static func notificationName(_ suffix: String, scopeId: UUID) -> Notification.Name {
        Notification.Name("plus.aimo.vital.md.\(scopeId.uuidString).\(suffix)")
    }

    var hasMaterializedBusForTesting: Bool {
        _cachedBus != nil
    }

    nonisolated var didRegister: Bool {
        lifecycleLock.withLock { $0.didRegister }
    }

    nonisolated var hasUploadTasks: Bool {
        lifecycleLock.withLock { !$0.uploadTasks.isEmpty }
    }

    nonisolated func markRegistered() {
        lifecycleLock.withLock { $0.didRegister = true }
    }

    var applyTaskListName: Notification.Name {
        _cachedBus?.applyTaskListRequest ?? Self.notificationName("taskList", scopeId: id)
    }

    var selectionFormattingName: Notification.Name {
        _cachedBus?.selectionFormattingDidChange ?? Self.notificationName("selFormatting", scopeId: id)
    }

    var findResultsName: Notification.Name {
        _cachedBus?.findResults ?? Self.notificationName("findResults", scopeId: id)
    }

    var bus: MarkdownEditorBus {
        if let cached = _cachedBus {
            return cached
        }
        let scopeId = id
        var builtBus = MarkdownEditorBus()
        builtBus.applyBoldRequest = Self.notificationName("bold", scopeId: scopeId)
        builtBus.applyItalicRequest = Self.notificationName("italic", scopeId: scopeId)
        builtBus.applyHeadingRequest = Self.notificationName("heading", scopeId: scopeId)
        builtBus.applyHighlightRequest = Self.notificationName("highlight", scopeId: scopeId)
        builtBus.applyStrikethroughRequest = Self.notificationName("strike", scopeId: scopeId)
        builtBus.applyInlineCodeRequest = Self.notificationName("inlineCode", scopeId: scopeId)
        builtBus.applyBlockquoteRequest = Self.notificationName("quote", scopeId: scopeId)
        builtBus.applyUnorderedListRequest = Self.notificationName("ul", scopeId: scopeId)
        builtBus.applyOrderedListRequest = Self.notificationName("ol", scopeId: scopeId)
        builtBus.applyTaskListRequest = Self.notificationName("taskList", scopeId: scopeId)
        builtBus.applyLinkRequest = Self.notificationName("link", scopeId: scopeId)
        builtBus.applyCodeBlockRequest = Self.notificationName("codeBlock", scopeId: scopeId)
        builtBus.applyHorizontalRuleRequest = Self.notificationName("hr", scopeId: scopeId)
        builtBus.applyInsertTextRequest = Self.notificationName("insertText", scopeId: scopeId)
        builtBus.selectionBoldDidChange = nil
        builtBus.selectionItalicDidChange = nil
        builtBus.selectionFormattingDidChange = Self.notificationName("selFormatting", scopeId: scopeId)
        builtBus.findClearHighlights = Self.notificationName("findClear", scopeId: scopeId)
        builtBus.findQuery = Self.notificationName("findQuery", scopeId: scopeId)
        builtBus.findResults = Self.notificationName("findResults", scopeId: scopeId)
        builtBus.replaceCurrent = Self.notificationName("replaceCurrent", scopeId: scopeId)
        builtBus.replaceAll = Self.notificationName("replaceAll", scopeId: scopeId)
        _cachedBus = builtBus
        return builtBus
    }

    func post(_ name: Notification.Name?, userInfo: [AnyHashable: Any]? = nil) {
        guard let name else { return }
        NotificationCenter.default.post(name: name, object: nil, userInfo: userInfo)
    }

    func startUploadTask(_ operation: @escaping @MainActor () async -> Void) {
        let taskId = UUID()
        let lock = lifecycleLock
        let task = Task { @MainActor in
            defer {
                lock.withLock { _ = $0.uploadTasks.removeValue(forKey: taskId) }
            }
            await operation()
        }
        lock.withLock { $0.uploadTasks[taskId] = task }
    }

    nonisolated func registerUploadTask(_ task: Task<Void, Never>, id: UUID = UUID()) {
        lifecycleLock.withLock { $0.uploadTasks[id] = task }
    }

    nonisolated func removeUploadTask(id: UUID) {
        lifecycleLock.withLock { _ = $0.uploadTasks.removeValue(forKey: id) }
    }

    nonisolated func cancelAllUploads() {
        let active = lifecycleLock.withLock { state -> [Task<Void, Never>] in
            guard !state.uploadTasks.isEmpty else { return [] }
            let tasks = Array(state.uploadTasks.values)
            state.uploadTasks.removeAll()
            return tasks
        }
        for task in active {
            task.cancel()
        }
    }

    deinit {
        let (shouldUnregisterFlag, pendingTasks) = lifecycleLock.withLock { state -> (Bool, [Task<Void, Never>]) in
            let tasks: [Task<Void, Never>]
            if state.uploadTasks.isEmpty {
                tasks = []
            } else {
                tasks = Array(state.uploadTasks.values)
                state.uploadTasks.removeAll()
            }
            return (state.didRegister, tasks)
        }
        for task in pendingTasks {
            task.cancel()
        }
        let scopeId = id
        if shouldUnregisterFlag || VitalMarkdownEditorRegistry.isScopeRegistered(scopeId) {
            Task { @MainActor in
                VitalMarkdownEditorRegistry.unregisterFromDeinit(scopeId: scopeId)
            }
        }
    }
}
