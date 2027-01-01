import AppKit
import MarkdownEngine
import SwiftUI

// MARK: - Vital Wiki-Link Resolver (Lossless `[[task:<uuid>]]` / `[[inbox:<uuid>]]`)

/// Resolves Vital's native entity references (`[[task:<uuid>]]` / `[[inbox:<uuid>]]`) without rewriting
/// storage syntax into `[[Name|id]]` (returning empty `id` preserves exact server/Web storage format).
struct VitalWikiLinkResolver: WikiLinkResolver {
    struct EntityReference: Hashable {
        let kind: String
        let id: String
        var key: String { "\(kind):\(id)" }
    }

    private static let entityRegex = try? NSRegularExpression(
        pattern: #"^(task|inbox):([0-9a-fA-F-]{36})$"#,
        options: []
    )

    private static let inlineEntityRegex = try? NSRegularExpression(
        pattern: #"\[\[(task|inbox):([0-9a-fA-F-]{36})\]\]"#,
        options: []
    )

    static func parseEntity(_ raw: String) -> (kind: String, id: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let re = entityRegex else { return nil }
        let ns = trimmed as NSString
        guard let match = re.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else { return nil }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }

    /// Strips CommonMark fenced code blocks (``` / ~~~) and inline backtick code spans in O(n) time
    /// so entity tokens inside code examples never produce clickable chips.
    static func stripCodeBlocksAndSpans(from text: String) -> String {
        guard text.contains("`") || text.contains("~") else { return text }
        let bytes = Array(text.utf8)
        let n = bytes.count

        let backtick: UInt8 = 0x60 // `
        let tilde: UInt8 = 0x7E    // ~
        let space: UInt8 = 0x20    // ' '
        let tab: UInt8 = 0x09      // '\t'
        let lf: UInt8 = 0x0A       // '\n'
        let cr: UInt8 = 0x0D       // '\r'
        let backslash: UInt8 = 0x5C // '\'

        // Phase 1: Filter out fenced code blocks line-by-line while preserving line boundaries.
        var nonFenced: [UInt8] = []
        nonFenced.reserveCapacity(n)
        var inFence = false
        var fenceChar: UInt8 = 0
        var fenceLen = 0

        var lineStart = 0
        while lineStart < n {
            var lineEnd = lineStart
            while lineEnd < n && bytes[lineEnd] != lf {
                lineEnd += 1
            }
            let contentEnd = (lineEnd > lineStart && bytes[lineEnd - 1] == cr) ? (lineEnd - 1) : lineEnd
            let nextLineStart = (lineEnd < n) ? (lineEnd + 1) : n

            var p = lineStart
            var leadingSpaces = 0
            while p < contentEnd && bytes[p] == space && leadingSpaces < 4 {
                p += 1
                leadingSpaces += 1
            }

            if inFence {
                if leadingSpaces <= 3 && p < contentEnd && bytes[p] == fenceChar {
                    var q = p
                    while q < contentEnd && bytes[q] == fenceChar { q += 1 }
                    if (q - p) >= fenceLen {
                        var r = q
                        while r < contentEnd && (bytes[r] == space || bytes[r] == tab) { r += 1 }
                        if r == contentEnd {
                            inFence = false
                            nonFenced.append(lf)
                            lineStart = nextLineStart
                            continue
                        }
                    }
                }
                nonFenced.append(lf)
                lineStart = nextLineStart
                continue
            }

            if leadingSpaces <= 3 && p < contentEnd && (bytes[p] == backtick || bytes[p] == tilde) {
                let ch = bytes[p]
                var q = p
                while q < contentEnd && bytes[q] == ch { q += 1 }
                let runLen = q - p
                if runLen >= 3 {
                    var infoHasBacktick = false
                    if ch == backtick {
                        var r = q
                        while r < contentEnd {
                            if bytes[r] == backtick {
                                infoHasBacktick = true
                                break
                            }
                            r += 1
                        }
                    }
                    if !infoHasBacktick {
                        inFence = true
                        fenceChar = ch
                        fenceLen = runLen
                        nonFenced.append(lf)
                        lineStart = nextLineStart
                        continue
                    }
                }
            }

            nonFenced.append(contentsOf: bytes[lineStart..<contentEnd])
            if lineEnd < n {
                nonFenced.append(lf)
            }
            lineStart = nextLineStart
        }

        // Phase 2: Strip inline backtick code spans in O(n) within paragraph boundaries.
        let m = nonFenced.count
        var out: [UInt8] = []
        out.reserveCapacity(m)
        var i = 0
        var unmatchedLengths = Set<Int>()

        func isBlankLineStart(at index: Int) -> Bool {
            var j = index
            while j < m && (nonFenced[j] == space || nonFenced[j] == tab) { j += 1 }
            return j < m && nonFenced[j] == lf
        }

        while i < m {
            let b = nonFenced[i]
            if b == lf {
                out.append(b)
                i += 1
                if isBlankLineStart(at: i) {
                    unmatchedLengths.removeAll(keepingCapacity: true)
                }
                continue
            }
            if b == backslash && i + 1 < m && (nonFenced[i + 1] == backslash || nonFenced[i + 1] == backtick) {
                out.append(b)
                out.append(nonFenced[i + 1])
                i += 2
                continue
            }
            if b == backtick {
                var runEnd = i
                while runEnd < m && nonFenced[runEnd] == backtick { runEnd += 1 }
                let k = runEnd - i

                var closingEnd: Int? = nil
                if !unmatchedLengths.contains(k) {
                    var scan = runEnd
                    while scan < m {
                        if nonFenced[scan] == lf && isBlankLineStart(at: scan + 1) {
                            break
                        }
                        if nonFenced[scan] == backtick {
                            var closeEnd = scan
                            while closeEnd < m && nonFenced[closeEnd] == backtick { closeEnd += 1 }
                            if (closeEnd - scan) == k {
                                closingEnd = closeEnd
                                break
                            }
                            scan = closeEnd
                        } else {
                            scan += 1
                        }
                    }
                    if closingEnd == nil {
                        unmatchedLengths.insert(k)
                    }
                }

                if let end = closingEnd {
                    out.append(space)
                    i = end
                } else {
                    out.append(contentsOf: nonFenced[i..<runEnd])
                    i = runEnd
                }
                continue
            }
            out.append(b)
            i += 1
        }

        return String(decoding: out, as: UTF8.self)
    }

    /// Extracts deduplicated `[[task:<uuid>]]` / `[[inbox:<uuid>]]` references in first-seen order,
    /// ignoring fenced code blocks and inline code spans.
    static func extractEntities(from text: String) -> [EntityReference] {
        guard !text.isEmpty, text.contains("[["), let re = inlineEntityRegex else { return [] }
        let filtered = stripCodeBlocksAndSpans(from: text)
        guard filtered.contains("[[") else { return [] }
        let ns = filtered as NSString
        let matches = re.matches(in: filtered, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [EntityReference] = []
        result.reserveCapacity(matches.count)
        for match in matches where match.numberOfRanges == 3 {
            let kind = ns.substring(with: match.range(at: 1)).lowercased()
            let id = ns.substring(with: match.range(at: 2)).lowercased()
            let ref = EntityReference(kind: kind, id: id)
            if seen.insert(ref.key).inserted {
                result.append(ref)
            }
        }
        return result
    }

    func resolve(displayName: String, range: NSRange) -> WikiLinkResolution? {
        guard Self.parseEntity(displayName) != nil else { return nil }
        // Empty `id` keeps `WikiLinkService.makeStorageState` 100% lossless (`[[task:<uuid>]]`).
        return WikiLinkResolution(id: "", exists: true)
    }
}

// MARK: - Embedded Image Bridge (`![alt](url)` & `/api/v1/uploads/<uuid>`)

/// Bridges `MarkdownEngine`'s synchronous `EmbeddedImageProvider` to Vital's bounded background
/// image downloader and `RemoteImageCache`, triggering a live re-render when an async image arrives.
/// Pins the current document's loaded images in a bounded per-editor cache (960px decode) so notes
/// with many photos never thrash `RemoteImageCache` in an infinite download-and-restyle loop.
@MainActor
final class VitalMarkdownImageBridge: ObservableObject {
    @Published private(set) var revision: Int = 0

    private nonisolated static let editorImageMaxPixelSize: CGFloat = 960
    private nonisolated static let maxPinnedImages = 32

    private final class LockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var activeDocumentId: String?
        private var pinnedGeneration: UInt64 = 0
        private var pinnedImages: [String: NSImage] = [:]
        private var pinnedOrder: [String] = []
        private var evictedKeys = Set<String>()
        private var inFlight = Set<String>()
        private var failed = Set<String>()
        private var activeTokens: [String: UUID] = [:]
        private var tasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]

        var pinnedCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return pinnedImages.count
        }

        private func resetPinnedIfGenerationChangedLocked(_ generation: UInt64) {
            if pinnedGeneration != generation {
                pinnedGeneration = generation
                pinnedImages.removeAll()
                pinnedOrder.removeAll()
                evictedKeys.removeAll()
            }
        }

        private func insertPinnedLocked(_ image: NSImage, forKey key: String) {
            if pinnedImages[key] != nil {
                pinnedImages[key] = image
                return
            }
            while pinnedOrder.count >= VitalMarkdownImageBridge.maxPinnedImages {
                let oldest = pinnedOrder.removeFirst()
                pinnedImages.removeValue(forKey: oldest)
                evictedKeys.insert(oldest)
            }
            pinnedImages[key] = image
            pinnedOrder.append(key)
        }

        func switchDocumentIfNeeded(_ documentId: String) {
            let tasksToCancel: [Task<Void, Never>]
            lock.lock()
            if activeDocumentId == nil {
                activeDocumentId = documentId
                lock.unlock()
                return
            }
            if activeDocumentId == documentId {
                lock.unlock()
                return
            }
            activeDocumentId = documentId
            tasksToCancel = Array(tasks.values.map(\.task))
            tasks.removeAll()
            activeTokens.removeAll()
            inFlight.removeAll()
            failed.removeAll()
            pinnedImages.removeAll()
            pinnedOrder.removeAll()
            evictedKeys.removeAll()
            lock.unlock()
            for task in tasksToCancel {
                task.cancel()
            }
        }

        func consumeResetRevisionNeeded(for nextDocumentId: String?) -> Bool {
            let tasksToCancel: [Task<Void, Never>]
            let hadContent: Bool
            lock.lock()
            if let nextDocumentId, activeDocumentId == nextDocumentId {
                // Already switched in `makeProvider(documentId:)` before `updateNSView`'s `isNodeSwitch` rebuild;
                // do not bump `revision` a second time or MarkdownEngine will run a redundant full restyle + layout.
                lock.unlock()
                return false
            }
            hadContent = !pinnedImages.isEmpty || !tasks.isEmpty || !failed.isEmpty || !evictedKeys.isEmpty
            activeDocumentId = nextDocumentId
            tasksToCancel = Array(tasks.values.map(\.task))
            tasks.removeAll()
            activeTokens.removeAll()
            inFlight.removeAll()
            failed.removeAll()
            pinnedImages.removeAll()
            pinnedOrder.removeAll()
            evictedKeys.removeAll()
            lock.unlock()
            for task in tasksToCancel {
                task.cancel()
            }
            return hadContent
        }

        func pinnedImage(forKey key: String, generation: UInt64) -> NSImage? {
            lock.lock()
            defer { lock.unlock() }
            resetPinnedIfGenerationChangedLocked(generation)
            return pinnedImages[key]
        }

        func pinIfAllowed(_ image: NSImage, forKey key: String, generation: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            resetPinnedIfGenerationChangedLocked(generation)
            guard !evictedKeys.contains(key) else { return }
            insertPinnedLocked(image, forKey: key)
        }

        func pinOnSuccess(_ image: NSImage, forKey key: String, token: UUID, generation: UInt64) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard activeTokens[key] == token else { return false }
            resetPinnedIfGenerationChangedLocked(generation)
            evictedKeys.remove(key)
            insertPinnedLocked(image, forKey: key)
            return true
        }

        /// Atomically reserves `key` as in-flight if it is not already in-flight, failed, or evicted.
        func beginInFlight(key: String) -> UUID? {
            lock.lock()
            defer { lock.unlock() }
            guard !inFlight.contains(key), !failed.contains(key), !evictedKeys.contains(key) else { return nil }
            let token = UUID()
            inFlight.insert(key)
            activeTokens[key] = token
            return token
        }

        func storeTask(_ task: Task<Void, Never>, forKey key: String, token: UUID) {
            lock.lock()
            guard activeTokens[key] == token else {
                lock.unlock()
                task.cancel()
                return
            }
            tasks[key] = (id: token, task: task)
            lock.unlock()
        }

        func finish(key: String, token: UUID, didFail: Bool) {
            lock.lock()
            defer { lock.unlock() }
            guard activeTokens[key] == token else { return }
            activeTokens.removeValue(forKey: key)
            if let existing = tasks[key], existing.id == token {
                tasks.removeValue(forKey: key)
            }
            inFlight.remove(key)
            if didFail {
                failed.insert(key)
            }
        }

        func resetFailures() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !failed.isEmpty || !evictedKeys.isEmpty else { return false }
            failed.removeAll()
            evictedKeys.removeAll()
            return true
        }

        func cancelAll() {
            lock.lock()
            let active = Array(tasks.values.map(\.task))
            tasks.removeAll()
            activeTokens.removeAll()
            inFlight.removeAll()
            failed.removeAll()
            pinnedImages.removeAll()
            pinnedOrder.removeAll()
            evictedKeys.removeAll()
            lock.unlock()
            for task in active {
                task.cancel()
            }
        }
    }

    private let state = LockBox()
    private var latestResolveUploadURL: ((String) async -> URL?)?

    var pinnedCount: Int {
        state.pinnedCount
    }

    private nonisolated static let uploadPathRegex = try? NSRegularExpression(
        pattern: #"^/api/v1/uploads/([0-9a-fA-F-]{36})$"#,
        options: []
    )

    nonisolated static func uploadAttachmentId(from urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let re = uploadPathRegex else { return nil }
        let ns = trimmed as NSString
        guard let match = re.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 2 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    nonisolated static func cacheKey(for rawURL: String) -> (key: String, attachmentId: String?)? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let attId = uploadAttachmentId(from: trimmed) {
            return ("att:\(attId)", attId)
        }
        if VitalProtocol.externalSafeURL(trimmed) != nil {
            return (trimmed, nil)
        }
        return nil
    }

    func makeProvider(
        documentId: String? = nil,
        resolveUploadURL: ((String) async -> URL?)?
    ) -> VitalEmbeddedImageProvider {
        latestResolveUploadURL = resolveUploadURL
        if let documentId {
            state.switchDocumentIfNeeded(documentId)
        }
        let state = self.state
        return VitalEmbeddedImageProvider(
            revision: revision,
            lookup: { [weak self] rawURL in
                guard let resolved = Self.cacheKey(for: rawURL) else { return nil }
                let currentGen = RemoteImageCache.shared.currentGeneration()
                if let pinned = state.pinnedImage(forKey: resolved.key, generation: currentGen) {
                    return pinned
                }
                if let cached = RemoteImageCache.shared.cachedImageSync(for: resolved.key) {
                    state.pinIfAllowed(cached, forKey: resolved.key, generation: currentGen)
                    return cached
                }
                // Synchronous lock-guarded check prevents per-keystroke Task spam and eviction loops.
                guard let token = state.beginInFlight(key: resolved.key) else {
                    return nil
                }
                let expectedGen = currentGen
                let task = Task { @MainActor [weak self] in
                    var didFail = false
                    defer {
                        state.finish(key: resolved.key, token: token, didFail: didFail && !Task.isCancelled)
                    }
                    guard !Task.isCancelled,
                          RemoteImageCache.shared.currentGeneration() == expectedGen else {
                        return
                    }
                    if let cached = RemoteImageCache.shared.cachedImageSync(for: resolved.key) {
                        if RemoteImageCache.shared.currentGeneration() == expectedGen,
                           state.pinOnSuccess(cached, forKey: resolved.key, token: token, generation: expectedGen) {
                            self?.revision &+= 1
                        }
                        return
                    }
                    let resolver = self?.latestResolveUploadURL ?? resolveUploadURL
                    let targetURL: URL?
                    if let attachmentId = resolved.attachmentId, let resolver {
                        targetURL = await resolver(attachmentId)
                    } else {
                        targetURL = VitalProtocol.externalSafeURL(rawURL)
                    }
                    guard !Task.isCancelled,
                          RemoteImageCache.shared.currentGeneration() == expectedGen,
                          let url = targetURL else {
                        if !Task.isCancelled && RemoteImageCache.shared.currentGeneration() == expectedGen {
                            didFail = true
                        }
                        return
                    }
                    guard let cg = await BoundedImageDownloader.shared.fetchAndDecodeCGImage(
                        url: url,
                        maxPixelSize: Self.editorImageMaxPixelSize
                    ),
                          !Task.isCancelled,
                          RemoteImageCache.shared.currentGeneration() == expectedGen else {
                        if !Task.isCancelled && RemoteImageCache.shared.currentGeneration() == expectedGen {
                            didFail = true
                        }
                        return
                    }
                    let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    let stored = RemoteImageCache.shared.store(
                        image,
                        for: resolved.key,
                        expectedGeneration: expectedGen
                    )
                    if stored && state.pinOnSuccess(image, forKey: resolved.key, token: token, generation: expectedGen) {
                        self?.revision &+= 1
                    }
                }
                state.storeTask(task, forKey: resolved.key, token: token)
                return nil
            }
        )
    }

    func resetForDocumentChange(to nextDocumentId: String? = nil) {
        if state.consumeResetRevisionNeeded(for: nextDocumentId) {
            revision &+= 1
        }
    }

    func resetFailures() {
        if state.resetFailures() {
            revision &+= 1
        }
    }

    func cancelAll() {
        state.cancelAll()
    }

    deinit {
        state.cancelAll()
    }
}

struct VitalEmbeddedImageProvider: EmbeddedImageProvider, @unchecked Sendable {
    let revision: Int
    let lookup: (String) -> NSImage?

    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        lookup(reference.name)
    }

    func fingerprint() -> AnyHashable {
        revision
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
final class VitalMarkdownBusScope: ObservableObject {
    let id = UUID()
    let bus: MarkdownEditorBus
    let applyTaskListName: Notification.Name
    let selectionFormattingName: Notification.Name
    let findResultsName: Notification.Name

    @MainActor var activeDocumentId: String = ""
    @MainActor var isDisappeared: Bool = false
    @MainActor @Published var activeUploads: Int = 0

    private let uploadLock = NSLock()
    private var uploadTasks: [UUID: Task<Void, Never>] = [:]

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

    @MainActor
    func startUploadTask(_ operation: @escaping @MainActor () async -> Void) {
        let taskId = UUID()
        uploadLock.lock()
        let task = Task { @MainActor [weak self] in
            defer { self?.removeUploadTask(id: taskId) }
            await operation()
        }
        uploadTasks[taskId] = task
        uploadLock.unlock()
    }

    func registerUploadTask(_ task: Task<Void, Never>, id: UUID = UUID()) {
        uploadLock.lock()
        uploadTasks[id] = task
        uploadLock.unlock()
    }

    func removeUploadTask(id: UUID) {
        uploadLock.lock()
        uploadTasks.removeValue(forKey: id)
        uploadLock.unlock()
    }

    func cancelAllUploads() {
        uploadLock.lock()
        let tasks = Array(uploadTasks.values)
        uploadTasks.removeAll()
        uploadLock.unlock()
        for task in tasks {
            task.cancel()
        }
    }

    deinit {
        cancelAllUploads()
        let scopeId = id
        Task { @MainActor in
            VitalMarkdownEditorRegistry.unregister(scopeId: scopeId)
        }
    }
}

// MARK: - Shared Live Markdown Editor

enum VitalMarkdownSurfaceStyle {
    case subtle
    case paper
}

/// Shared native AppKit Live-Preview Markdown editor powered by vendored `MarkdownEngine` (TextKit 2).
/// Reused across Task Notes (Todos + all 4 inspector drawers), Reports, and Inbox article editing.
struct VitalMarkdownEditor: View {
    @Binding var text: String
    let documentId: String
    var defaultLiveMarkdown: Bool = true
    var isOnline: Bool = true
    var fontSize: CGFloat = 14
    var placeholder: String = ""
    var isEditable: Bool = true
    var fitsContent: Bool = false
    var minHeight: CGFloat = 180
    var showToolbar: Bool = true
    var showSourceToggle: Bool = true
    var externalRawSourceMode: Binding<Bool>? = nil
    var pendingInsertText: Binding<String?>? = nil
    var pendingInsertAppendIfUntouched: Bool = false
    var onOpenEntity: ((String, String) -> Void)? = nil
    var onOpenVitalURL: ((String) -> Void)? = nil
    var resolveUploadURL: ((String) async -> URL?)? = nil
    var onUploadAttachment: (@MainActor (Data, String, String) async -> (url: String, name: String, isImage: Bool)?)? = nil
    var onUploadError: ((String) -> Void)? = nil
    var surfaceStyle: VitalMarkdownSurfaceStyle = .subtle

    @StateObject private var busScope = VitalMarkdownBusScope()
    @StateObject private var imageBridge = VitalMarkdownImageBridge()
    @State private var localRawOverride: Bool? = nil
    @State private var isFocused: Bool = false
    @State private var selectionBold: Bool = false
    @State private var selectionItalic: Bool = false
    @State private var selectionStrikethrough: Bool = false
    @State private var selectionInlineCode: Bool = false
    @State private var selectionHeadingLevel: Int = 0
    @State private var selectionUnorderedList: Bool = false
    @State private var selectionOrderedList: Bool = false
    @State private var selectionTaskList: Bool = false
    @State private var selectionBlockquote: Bool = false

    // Link popover state
    @State private var showLinkPopover: Bool = false
    @State private var linkURLInput: String = ""
    @State private var linkTitleInput: String = ""
    @State private var linkSelectedPreview: String = ""
    @FocusState private var linkFieldFocused: Bool
    @FocusState private var linkTitleFieldFocused: Bool

    // In-document Find & Replace state
    @State private var showFindBar: Bool = false
    @State private var showReplaceRow: Bool = false
    @State private var findText: String = ""
    @State private var replaceText: String = ""
    @State private var findMatchCount: Int = 0
    @State private var findCurrentIndex: Int = 0
    @State private var findRefreshTask: Task<Void, Never>? = nil
    @FocusState private var findFieldFocused: Bool
    @FocusState private var replaceFieldFocused: Bool

    private nonisolated static let maxAttachmentBytes = 25 * 1024 * 1024
    private nonisolated static let maxTiffClipboardBytes = 40 * 1024 * 1024
    private nonisolated static let jpegPasteboardType = NSPasteboard.PasteboardType("public.jpeg")
    private static let defaultTableMarkdown = "\n| 列 1 | 列 2 | 列 3 |\n| --- | --- | --- |\n|  |  |  |\n"

    private static let sharedTheme: MarkdownEditorTheme = makeTheme()

    private var isRawSourceMode: Bool {
        if let externalRawSourceMode {
            return externalRawSourceMode.wrappedValue
        }
        return localRawOverride ?? !defaultLiveMarkdown
    }

    private func setRawSourceMode(_ raw: Bool) {
        if let externalRawSourceMode {
            externalRawSourceMode.wrappedValue = raw
        } else {
            localRawOverride = raw
        }
    }

    static func makeTheme() -> MarkdownEditorTheme {
        MarkdownEditorTheme(
            bodyText: Theme.nsInk,
            mutedText: Theme.nsMuted,
            disabledText: Theme.nsTertiary,
            headingMarker: Theme.nsTertiary,
            link: Theme.nsAccent,
            incompleteLink: Theme.nsAccentSoft70,
            findMatchHighlight: Theme.nsSelected,
            findCurrentMatchHighlight: Theme.nsAccentSoft32,
            latexLightModeText: Theme.nsInk,
            latexDarkModeText: Theme.nsInk,
            strikethroughColor: Theme.nsMuted,
            highlightColor: Theme.nsAccentSoft22
        )
    }

    static func makeConfiguration(
        rawSourceMode: Bool,
        fitsContent: Bool,
        services: MarkdownEditorServices,
        surfaceStyle: VitalMarkdownSurfaceStyle = .subtle
    ) -> MarkdownEditorConfiguration {
        MarkdownEditorConfiguration(
            theme: sharedTheme,
            services: services,
            codeBlock: CodeBlockStyle(fontSizeScale: 0.88, paragraphSpacing: 4, horizontalIndent: 10),
            inlineCode: InlineCodeStyle(fontSizeScale: 0.88),
            lists: ListStyle(
                helpersEnabled: true,
                autoClosePairsEnabled: false,
                indentPerLevel: 22,
                maximumNestingLevel: 4,
                extraLineHeight: 2,
                typedArrowsEnabled: false
            ),
            taskCheckbox: TaskCheckboxStyle(uncheckedSymbolName: "square", checkedSymbolName: "checkmark.square.fill"),
            headings: HeadingStyle(
                fontMultipliers: [1.42, 1.22, 1.08, 1.0, 0.92, 0.86],
                topSpacingEm: [0.32, 0.26, 0.20, 0.16, 0.12, 0.08]
            ),
            imageEmbed: ImageEmbedStyle(minimumWidth: 64, fallbackMaxWidth: 440, paragraphSpacing: 6, imageGap: 6),
            paragraph: ParagraphStyle(spacingFactor: 0.28, lineHeightExtraSpacing: 2.5),
            overscroll: OverscrollPolicy(percent: 0, maxPoints: 0, minPoints: 0),
            scrollers: fitsContent ? .hidden : .vertical,
            textInsets: surfaceStyle == .paper
                ? TextInsets(horizontal: 2, vertical: 6)
                : TextInsets(horizontal: 12, vertical: 10),
            readingWidth: nil,
            rendersTablesDuringLiveResize: false,
            spellChecking: SpellCheckingPolicy(
                continuousSpellChecking: false,
                grammarChecking: false,
                automaticSpellingCorrection: false,
                automaticQuoteSubstitution: false
            ),
            heightBehavior: fitsContent ? .fitsContent : .scrolls,
            rawSourceMode: rawSourceMode,
            extensions: [StrikethroughExtension(), HighlightExtension()]
        )
    }

    private var configuration: MarkdownEditorConfiguration {
        let services = MarkdownEditorServices(
            wikiLinks: VitalWikiLinkResolver(),
            images: imageBridge.makeProvider(documentId: documentId, resolveUploadURL: resolveUploadURL),
            syntaxHighlighter: VitalPlainCodeHighlighter(),
            latex: NoOpLatexRenderer(),
            bus: busScope.bus
        )
        return Self.makeConfiguration(
            rawSourceMode: isRawSourceMode,
            fitsContent: fitsContent,
            services: services,
            surfaceStyle: surfaceStyle
        )
    }

    private var placeholderAttributed: NSAttributedString? {
        guard !placeholder.isEmpty else { return nil }
        return NSAttributedString(
            string: placeholder,
            attributes: [
                .font: NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: Theme.nsTertiary,
            ]
        )
    }

    private enum DroppedFileOutcome: Sendable {
        case loaded(Data, String, String)
        case oversized
        case unsupportedOrUnreadable
    }

    private var editorPasteImageHandler: ((NSPasteboard) -> String?)? {
        guard isEditable, let uploader = onUploadAttachment else { return nil }
        let expectedDocId = documentId
        let scope = busScope
        let uploadError = onUploadError
        return { pboard in
            // Preserve normal text/rich-text paste whenever plain text or RTF content is present.
            if pboard.availableType(from: [.rtf, .rtfd]) != nil {
                return nil
            }
            if let plain = pboard.string(forType: .string),
               !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
            let timestamp = Int(Date().timeIntervalSince1970)
            if let png = pboard.data(forType: .png), !png.isEmpty {
                guard png.count <= Self.maxAttachmentBytes else {
                    uploadError?("图片超过 25MB 限制，无法上传")
                    return ""
                }
                let filename = "pasted-\(timestamp).png"
                scope.startUploadTask {
                    await Self.uploadAndInsert(
                        data: png,
                        mime: "image/png",
                        filename: filename,
                        expectedDocId: expectedDocId,
                        scope: scope,
                        uploader: uploader
                    )
                }
                return ""
            }
            if let jpeg = pboard.data(forType: Self.jpegPasteboardType), !jpeg.isEmpty {
                guard jpeg.count <= Self.maxAttachmentBytes else {
                    uploadError?("图片超过 25MB 限制，无法上传")
                    return ""
                }
                let filename = "pasted-\(timestamp).jpg"
                scope.startUploadTask {
                    await Self.uploadAndInsert(
                        data: jpeg,
                        mime: "image/jpeg",
                        filename: filename,
                        expectedDocId: expectedDocId,
                        scope: scope,
                        uploader: uploader
                    )
                }
                return ""
            }
            if let tiff = pboard.data(forType: .tiff), !tiff.isEmpty {
                guard tiff.count <= Self.maxTiffClipboardBytes else {
                    uploadError?("图片超过 25MB 限制，无法上传")
                    return ""
                }
                let filename = "pasted-\(timestamp).png"
                Self.convertTiffAndUpload(
                    tiff: tiff,
                    filename: filename,
                    expectedDocId: expectedDocId,
                    scope: scope,
                    uploader: uploader,
                    onError: uploadError
                )
                return ""
            }
            if pboard.availableType(from: [.html, .fileURL]) == nil,
               NSImage.canInit(with: pboard),
               let image = NSImage(pasteboard: pboard),
               let tiff = image.tiffRepresentation,
               !tiff.isEmpty {
                guard tiff.count <= Self.maxTiffClipboardBytes else {
                    uploadError?("图片超过 25MB 限制，无法上传")
                    return ""
                }
                let filename = "pasted-\(timestamp).png"
                Self.convertTiffAndUpload(
                    tiff: tiff,
                    filename: filename,
                    expectedDocId: expectedDocId,
                    scope: scope,
                    uploader: uploader,
                    onError: uploadError
                )
                return ""
            }
            return nil
        }
    }

    @MainActor
    private static func convertTiffAndUpload(
        tiff: Data,
        filename: String,
        expectedDocId: String,
        scope: VitalMarkdownBusScope,
        uploader: @escaping @MainActor (Data, String, String) async -> (url: String, name: String, isImage: Bool)?,
        onError: ((String) -> Void)?
    ) {
        scope.startUploadTask {
            enum TiffConversionResult: Sendable {
                case png(Data)
                case oversized
                case failed
            }
            let result = await Task.detached(priority: .userInitiated) { () -> TiffConversionResult in
                guard !Task.isCancelled else { return .failed }
                guard let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]),
                      !png.isEmpty else {
                    return .failed
                }
                if png.count > Self.maxAttachmentBytes {
                    return .oversized
                }
                return .png(png)
            }.value
            guard !Task.isCancelled, !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { return }
            switch result {
            case .png(let converted):
                await Self.uploadAndInsert(
                    data: converted,
                    mime: "image/png",
                    filename: filename,
                    expectedDocId: expectedDocId,
                    scope: scope,
                    uploader: uploader
                )
            case .oversized:
                onError?("图片超过 25MB 限制，无法上传")
            case .failed:
                onError?("剪贴板图片解析失败，无法上传")
            }
        }
    }

    private var editorFileDrop: EditorFileDrop? {
        guard isEditable, let uploader = onUploadAttachment else { return nil }
        let expectedDocId = documentId
        let scope = busScope
        let uploadError = onUploadError
        return EditorFileDrop(
            action: { files, _ in
                files.contains(where: { Self.inferredAttachmentMime(for: $0) != nil }) ? .handOff : .refuse
            },
            markdown: { _ in nil },
            handOff: { files in
                scope.startUploadTask {
                    var uploadedAny = false
                    var hadOversized = false
                    var hadUnsupported = false
                    for url in files {
                        guard !Task.isCancelled, !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { break }
                        let outcome = await Task.detached(priority: .userInitiated) { () -> DroppedFileOutcome in
                            guard !Task.isCancelled else { return .unsupportedOrUnreadable }
                            let resolved = url.resolvingSymlinksInPath()
                            guard let mime = Self.inferredAttachmentMime(for: resolved) else {
                                return .unsupportedOrUnreadable
                            }
                            guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                                  values.isRegularFile == true,
                                  let size = values.fileSize,
                                  size > 0 else {
                                return .unsupportedOrUnreadable
                            }
                            if size > Self.maxAttachmentBytes {
                                return .oversized
                            }
                            guard let data = try? Data(contentsOf: resolved), !data.isEmpty else {
                                return .unsupportedOrUnreadable
                            }
                            if data.count > Self.maxAttachmentBytes {
                                return .oversized
                            }
                            return .loaded(data, mime, resolved.lastPathComponent)
                        }.value
                        guard !Task.isCancelled, !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { break }
                        switch outcome {
                        case .loaded(let data, let mime, let filename):
                            uploadedAny = true
                            await Self.uploadAndInsert(
                                data: data,
                                mime: mime,
                                filename: filename,
                                expectedDocId: expectedDocId,
                                scope: scope,
                                uploader: uploader
                            )
                        case .oversized:
                            hadOversized = true
                        case .unsupportedOrUnreadable:
                            hadUnsupported = true
                        }
                    }
                    guard !Task.isCancelled, !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { return }
                    if !uploadedAny {
                        if hadOversized {
                            uploadError?("文件超过 25MB 限制，无法上传")
                        } else if hadUnsupported {
                            uploadError?("不支持该文件类型或文件无法读取")
                        }
                    } else if hadOversized {
                        uploadError?("部分文件超过 25MB 限制，已跳过")
                    }
                }
            }
        )
    }

    private nonisolated static func inferredAttachmentMime(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        case "md", "markdown": return "text/markdown"
        default: return nil
        }
    }

    private static func sanitizedMarkdownLabel(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    private static func uploadAndInsert(
        data: Data,
        mime: String,
        filename: String,
        expectedDocId: String,
        scope: VitalMarkdownBusScope,
        uploader: @MainActor (Data, String, String) async -> (url: String, name: String, isImage: Bool)?
    ) async {
        guard !Task.isCancelled, !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { return }
        scope.activeUploads += 1
        defer { scope.activeUploads = max(0, scope.activeUploads - 1) }
        guard let result = await uploader(data, mime, filename) else { return }
        guard !Task.isCancelled, !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { return }
        let safeName = sanitizedMarkdownLabel(result.name).isEmpty ? "attachment" : sanitizedMarkdownLabel(result.name)
        let snippet = result.isImage ? "\n![\(safeName)](\(result.url))\n" : "[\(safeName)](\(result.url))"
        scope.post(
            scope.bus.applyInsertTextRequest,
            userInfo: ["text": snippet, "stealFocus": false]
        )
    }

    nonisolated static func vitalRoutePath(from raw: String) -> String? {
        VitalProtocol.routePath(fromVitalURLString: raw)
    }

    /// Normalizes a user-entered Markdown link URL: preserves `http://`, `https://`, `mailto:`,
    /// `vital://`, `/`, and `#`; prepends `https://` to bare domains/paths (e.g. `github.com/foo`);
    /// escapes raw `(` / `)` so Wikipedia-style URLs never break `[title](url)` syntax;
    /// rejects dangerous schemes such as `javascript:`, `data:`, and `file:`.
    nonisolated static func normalizedLinkURL(_ raw: String) -> String? {
        guard let normalized = validatedLinkURL(raw) else { return nil }
        return normalized
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
    }

    nonisolated private static func validatedLinkURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 2048,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: trimmed), !(url.host ?? "").isEmpty else { return nil }
            return trimmed
        }
        if lower.hasPrefix("mailto:") {
            guard trimmed.count > 7, URL(string: trimmed) != nil else { return nil }
            return trimmed
        }
        if lower.hasPrefix("vital://") {
            guard URL(string: trimmed) != nil else { return nil }
            return trimmed
        }
        if trimmed.hasPrefix("/") {
            guard !trimmed.hasPrefix("//") else { return nil }
            return trimmed
        }
        if trimmed.hasPrefix("#") {
            return trimmed
        }
        if trimmed.contains("://") {
            return nil
        }
        // Reject explicit non-allowed schemes (e.g. `javascript:`, `data:`, `file:`, `vbscript:`),
        // while still allowing bare `host:port/path` inputs like `example.com:8080/foo`.
        let firstDelimiter = trimmed.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? trimmed.endIndex
        let authorityPart = trimmed[..<firstDelimiter]
        if let colonIdx = authorityPart.firstIndex(of: ":") {
            let hostPart = authorityPart[..<colonIdx]
            let portPart = authorityPart[authorityPart.index(after: colonIdx)...]
            let isBareHostPort = !portPart.isEmpty
                && portPart.allSatisfy(\.isASCII)
                && portPart.allSatisfy(\.isNumber)
                && (hostPart.lowercased() == "localhost"
                    || (hostPart.contains(".") && !hostPart.hasPrefix(".") && !hostPart.hasSuffix(".")))
            guard isBareHostPort else { return nil }
            let candidate = "https://\(trimmed)"
            guard let url = URL(string: candidate), !(url.host ?? "").isEmpty else { return nil }
            return candidate
        }
        guard authorityPart.contains("."),
              !authorityPart.hasPrefix("."),
              !authorityPart.hasSuffix(".") else {
            return nil
        }
        let candidate = "https://\(trimmed)"
        guard let url = URL(string: candidate), !(url.host ?? "").isEmpty else { return nil }
        return candidate
    }

    private func handleLinkClick(_ link: String) {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let entity = VitalWikiLinkResolver.parseEntity(trimmed) {
            onOpenEntity?(entity.kind, entity.id)
        } else if let attId = VitalMarkdownImageBridge.uploadAttachmentId(from: trimmed) {
            Task {
                if let signed = await resolveUploadURL?(attId),
                   VitalProtocol.externalSafeURL(signed.absoluteString) != nil {
                    NSWorkspace.shared.open(signed)
                }
            }
        } else if let routePath = Self.vitalRoutePath(from: trimmed) {
            onOpenVitalURL?(routePath)
        } else if trimmed.lowercased().hasPrefix("mailto:"),
                  let url = URL(string: trimmed) {
            NSWorkspace.shared.open(url)
        } else if let url = VitalProtocol.externalSafeURL(trimmed) {
            NSWorkspace.shared.open(url)
        }
    }

    var body: some View {
        applyNotificationHandlers(
            to: applyFocusRegistryHandlers(
                to: applyLifecycleHandlers(to: editorChrome)
            )
        )
    }

    @ViewBuilder
    private var editorChrome: some View {
        switch surfaceStyle {
        case .subtle:
            VStack(alignment: .leading, spacing: 0) {
                if showToolbar && isEditable {
                    formatToolbar
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                        .padding(.bottom, 2)
                }

                if showFindBar && isEditable {
                    findAndReplaceBar
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            Theme.surface.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .padding(.horizontal, 6)
                        .padding(.top, showToolbar ? 2 : 6)
                        .padding(.bottom, 2)
                }

                editorSurface
            }
            .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isFocused ? Theme.accent.opacity(0.38) : .clear, lineWidth: 1)
            )

        case .paper:
            VStack(alignment: .leading, spacing: 0) {
                if showToolbar && isEditable {
                    formatToolbar
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            Theme.surfaceSubtle.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .padding(.bottom, showFindBar ? 6 : 10)
                }

                if showFindBar && isEditable {
                    findAndReplaceBar
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            Theme.surfaceSubtle.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .padding(.bottom, 8)
                }

                editorSurface
            }
            .background(Color.clear)
        }
    }

    @ViewBuilder
    private var editorSurface: some View {
        let editor = NativeTextViewWrapper(
            text: $text,
            configuration: configuration,
            fontName: "SF Pro",
            fontSize: fontSize,
            documentId: documentId,
            isEditable: isEditable,
            isFocused: $isFocused,
            onPasteImage: editorPasteImageHandler,
            fileDrop: editorFileDrop,
            onLinkClick: { link, _ in
                handleLinkClick(link)
            },
            placeholder: placeholderAttributed
        )

        if fitsContent {
            VStack(alignment: .leading, spacing: 0) {
                editor
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .background(
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isEditable && !isFocused {
                            isFocused = true
                        }
                    }
            )
        } else {
            editor
                .frame(maxWidth: .infinity, minHeight: minHeight, maxHeight: .infinity)
        }
    }

    private func applyLifecycleHandlers<Content: View>(to content: Content) -> some View {
        content
            .onAppear {
                busScope.isDisappeared = false
                busScope.activeDocumentId = documentId
                if isFocused {
                    VitalMarkdownEditorRegistry.setEditorFocused(true, scopeId: busScope.id)
                }
                if showFindBar {
                    VitalMarkdownEditorRegistry.setFindBarOpen(true, scopeId: busScope.id)
                }
                if let initialInsert = pendingInsertText?.wrappedValue, !initialInsert.isEmpty {
                    DispatchQueue.main.async {
                        consumePendingInsert(pendingInsertText?.wrappedValue)
                    }
                }
            }
            .onChange(of: documentId) { _, nextDocId in
                busScope.activeDocumentId = nextDocId
                busScope.cancelAllUploads()
                findRefreshTask?.cancel()
                findRefreshTask = nil
                imageBridge.resetForDocumentChange(to: nextDocId)
                resetSelectionFormattingState()
                if showFindBar {
                    closeFindBar(restoreFocus: false)
                }
            }
            .onChange(of: text) { _, _ in
                guard showFindBar, !findText.isEmpty else { return }
                findRefreshTask?.cancel()
                findRefreshTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled, !busScope.isDisappeared, showFindBar, !findText.isEmpty else { return }
                    if isFocused,
                       let tv = NSApp?.keyWindow?.firstResponder as? NSTextView,
                       tv.hasMarkedText() {
                        return
                    }
                    findRefreshTask = nil
                    postFindQuery(index: findCurrentIndex)
                }
            }
            .onChange(of: isOnline) { _, online in
                if online {
                    imageBridge.resetFailures()
                }
            }
            .onChange(of: pendingInsertText?.wrappedValue) { _, snippet in
                consumePendingInsert(snippet)
            }
            .onChange(of: isRawSourceMode) { _, raw in
                if raw {
                    resetSelectionFormattingState()
                }
                if showFindBar && !findText.isEmpty {
                    let targetIndex = findCurrentIndex
                    DispatchQueue.main.async {
                        postFindQuery(index: targetIndex)
                    }
                }
            }
            .onDisappear {
                busScope.isDisappeared = true
                busScope.cancelAllUploads()
                findRefreshTask?.cancel()
                findRefreshTask = nil
                VitalMarkdownEditorRegistry.unregister(scopeId: busScope.id)
                if showFindBar {
                    busScope.post(busScope.bus.findClearHighlights)
                }
                imageBridge.cancelAll()
            }
    }

    private func applyFocusRegistryHandlers<Content: View>(to content: Content) -> some View {
        content
            .onChange(of: isFocused) { _, focused in
                VitalMarkdownEditorRegistry.setEditorFocused(focused, scopeId: busScope.id)
            }
            .onChange(of: showFindBar) { _, open in
                VitalMarkdownEditorRegistry.setFindBarOpen(open, scopeId: busScope.id)
                if !open {
                    VitalMarkdownEditorRegistry.setFindFieldFocused(false, scopeId: busScope.id)
                    VitalMarkdownEditorRegistry.setReplaceFieldFocused(false, scopeId: busScope.id)
                }
            }
            .onChange(of: findFieldFocused) { _, focused in
                VitalMarkdownEditorRegistry.setFindFieldFocused(focused && showFindBar, scopeId: busScope.id)
            }
            .onChange(of: replaceFieldFocused) { _, focused in
                VitalMarkdownEditorRegistry.setReplaceFieldFocused(focused && showFindBar && showReplaceRow, scopeId: busScope.id)
            }
    }

    private func applyNotificationHandlers<Content: View>(to content: Content) -> some View {
        applyFindNotificationHandlers(to: applySelectionNotificationHandlers(to: content))
    }

    private func applySelectionNotificationHandlers<Content: View>(to content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: busScope.selectionFormattingName)) { note in
                handleSelectionFormattingNotification(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vitalMarkdownShortcut)) { note in
                handleMarkdownShortcutNotification(note)
            }
    }

    private func applyFindNotificationHandlers<Content: View>(to content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: busScope.findResultsName)) { note in
                handleFindResultsNotification(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vitalFocusEditorFind)) { note in
                guard isEditable else { return }
                if let target = note.userInfo?["scopeId"] as? UUID {
                    guard target == busScope.id else { return }
                } else {
                    guard isFocused || (showFindBar && !anotherEditorHasFocus) else { return }
                }
                openFindBar()
            }
            .onReceive(NotificationCenter.default.publisher(for: .vitalCloseEditorFind)) { note in
                guard showFindBar else { return }
                if let target = note.userInfo?["scopeId"] as? UUID {
                    guard target == busScope.id else { return }
                }
                let shouldRestoreFocus = isFocused || findFieldFocused || replaceFieldFocused
                closeFindBar(restoreFocus: shouldRestoreFocus)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vitalStepEditorFind)) { note in
                guard showFindBar, isEditable else { return }
                if let target = note.userInfo?["scopeId"] as? UUID {
                    guard target == busScope.id else { return }
                }
                let delta = note.userInfo?["delta"] as? Int ?? 1
                stepFindMatch(delta: delta)
            }
    }

    private func handleSelectionFormattingNotification(_ note: Notification) {
        guard !isRawSourceMode, let info = note.userInfo else { return }
        if let active = info["isBold"] as? Bool { selectionBold = active }
        if let active = info["isItalic"] as? Bool { selectionItalic = active }
        if let active = info["isStrikethrough"] as? Bool { selectionStrikethrough = active }
        if let active = info["isInlineCode"] as? Bool { selectionInlineCode = active }
        if let level = info["headingLevel"] as? Int { selectionHeadingLevel = level }
        if let active = info["isUnorderedList"] as? Bool { selectionUnorderedList = active }
        if let active = info["isOrderedList"] as? Bool { selectionOrderedList = active }
        if let active = info["isTaskList"] as? Bool { selectionTaskList = active }
        if let active = info["isBlockquote"] as? Bool { selectionBlockquote = active }
    }

    private func handleFindResultsNotification(_ note: Notification) {
        if let count = note.userInfo?["count"] as? Int {
            findMatchCount = count
            if count == 0 {
                findCurrentIndex = 0
            } else if let reportedIndex = note.userInfo?["currentIndex"] as? Int {
                findCurrentIndex = min(max(reportedIndex, 0), count - 1)
            } else {
                findCurrentIndex = min(max(findCurrentIndex, 0), count - 1)
            }
        }
    }

    private func handleMarkdownShortcutNotification(_ note: Notification) {
        guard isFocused, isEditable, !isRawSourceMode,
              let action = note.userInfo?["action"] as? String else { return }
        switch action {
        case "bold":
            busScope.post(busScope.bus.applyBoldRequest)
        case "italic":
            busScope.post(busScope.bus.applyItalicRequest)
        case "inlineCode":
            busScope.post(busScope.bus.applyInlineCodeRequest)
        case "strikethrough":
            busScope.post(busScope.bus.applyStrikethroughRequest)
        case "link":
            openLinkPopover()
        default:
            break
        }
    }

    private var anotherEditorHasFocus: Bool {
        guard !isFocused else { return false }
        if let tv = NSApp?.keyWindow?.firstResponder as? NSTextView, !tv.isFieldEditor {
            return true
        }
        return false
    }

    private func resetSelectionFormattingState() {
        selectionBold = false
        selectionItalic = false
        selectionStrikethrough = false
        selectionInlineCode = false
        selectionHeadingLevel = 0
        selectionUnorderedList = false
        selectionOrderedList = false
        selectionTaskList = false
        selectionBlockquote = false
    }

    private func consumePendingInsert(_ snippet: String?) {
        guard let snippet, !snippet.isEmpty else { return }
        busScope.post(
            busScope.bus.applyInsertTextRequest,
            userInfo: [
                "text": snippet,
                "appendIfUntouched": pendingInsertAppendIfUntouched,
                "ensureNewline": pendingInsertAppendIfUntouched,
            ]
        )
        pendingInsertText?.wrappedValue = nil
    }

    @MainActor
    private static func selectedPreviewText(from textView: NSTextView, maxLength: Int = 48) -> String {
        let range = textView.selectedRange()
        let ns = textView.string as NSString
        guard range.length > 0, range.location >= 0, NSMaxRange(range) <= ns.length else {
            return ""
        }
        let raw = ns.substring(with: range)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        if raw.count <= maxLength {
            return raw
        }
        return String(raw.prefix(maxLength)) + "…"
    }

    private func openLinkPopover() {
        linkURLInput = ""
        linkTitleInput = ""
        if isFocused,
           let tv = NSApp?.keyWindow?.firstResponder as? NSTextView,
           !tv.isFieldEditor {
            linkSelectedPreview = Self.selectedPreviewText(from: tv)
        } else {
            linkSelectedPreview = ""
        }
        showLinkPopover = true
        DispatchQueue.main.async {
            linkFieldFocused = true
        }
    }

    private func commitLinkInsert() {
        guard let normalizedURL = Self.normalizedLinkURL(linkURLInput) else { return }
        let sanitizedTitle = Self.sanitizedMarkdownLabel(linkTitleInput)
        showLinkPopover = false
        linkURLInput = ""
        linkTitleInput = ""
        linkSelectedPreview = ""
        DispatchQueue.main.async {
            var userInfo: [AnyHashable: Any] = ["url": normalizedURL]
            if !sanitizedTitle.isEmpty {
                userInfo["title"] = sanitizedTitle
            }
            busScope.post(busScope.bus.applyLinkRequest, userInfo: userInfo)
        }
    }

    private func openFindBar() {
        showFindBar = true
        VitalMarkdownEditorRegistry.setFindBarOpen(true, scopeId: busScope.id)
        DispatchQueue.main.async {
            findFieldFocused = true
            DispatchQueue.main.async {
                if findFieldFocused,
                   let fieldEditor = NSApp?.keyWindow?.firstResponder as? NSTextView,
                   fieldEditor.isFieldEditor {
                    fieldEditor.selectAll(nil)
                }
            }
            if !findText.isEmpty {
                postFindQuery(index: findCurrentIndex)
            }
        }
    }

    private func closeFindBar(restoreFocus: Bool = true) {
        findRefreshTask?.cancel()
        findRefreshTask = nil
        showFindBar = false
        showReplaceRow = false
        findFieldFocused = false
        replaceFieldFocused = false
        findMatchCount = 0
        findCurrentIndex = 0
        VitalMarkdownEditorRegistry.setFindBarOpen(false, scopeId: busScope.id)
        busScope.post(busScope.bus.findClearHighlights)
        if restoreFocus && isEditable {
            DispatchQueue.main.async {
                isFocused = true
            }
        }
    }

    private func postFindQuery(index: Int) {
        findRefreshTask?.cancel()
        findRefreshTask = nil
        guard !findText.isEmpty else {
            findMatchCount = 0
            findCurrentIndex = 0
            busScope.post(busScope.bus.findClearHighlights)
            return
        }
        let targetIndex = max(0, index)
        findCurrentIndex = targetIndex
        busScope.post(
            busScope.bus.findQuery,
            userInfo: ["query": findText, "currentIndex": targetIndex]
        )
    }

    private func stepFindMatch(delta: Int) {
        guard findMatchCount > 0 else { return }
        let next = (findCurrentIndex + delta + findMatchCount) % findMatchCount
        postFindQuery(index: next)
    }

    private func replaceCurrentMatch() {
        guard !findText.isEmpty, findMatchCount > 0 else { return }
        busScope.post(
            busScope.bus.replaceCurrent,
            userInfo: [
                "query": findText,
                "replacement": replaceText,
                "currentIndex": findCurrentIndex,
            ]
        )
    }

    private func replaceAllMatches() {
        guard !findText.isEmpty, findMatchCount > 0 else { return }
        busScope.post(
            busScope.bus.replaceAll,
            userInfo: [
                "query": findText,
                "replacement": replaceText,
            ]
        )
    }

    private var formatToolbar: some View {
        HStack(spacing: 2) {
            if !isRawSourceMode {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 1) {
                        toolbarButton(label: "H2", active: selectionHeadingLevel == 2, help: "二级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 2])
                        }
                        toolbarButton(label: "H3", active: selectionHeadingLevel == 3, help: "三级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 3])
                        }
                        toolbarDivider
                        toolbarIcon("bold", active: selectionBold, help: "加粗 (⌘B)") {
                            busScope.post(busScope.bus.applyBoldRequest)
                        }
                        toolbarIcon("italic", active: selectionItalic, help: "斜体 (⌘I)") {
                            busScope.post(busScope.bus.applyItalicRequest)
                        }
                        toolbarIcon("strikethrough", active: selectionStrikethrough, help: "删除线 (⇧⌘X)") {
                            busScope.post(busScope.bus.applyStrikethroughRequest)
                        }
                        toolbarIcon("chevron.left.forwardslash.chevron.right", active: selectionInlineCode, help: "行内代码 (⌘E)") {
                            busScope.post(busScope.bus.applyInlineCodeRequest)
                        }
                        toolbarIcon("link", active: showLinkPopover, help: "插入链接 (⇧⌘K)") {
                            openLinkPopover()
                        }
                        .popover(isPresented: $showLinkPopover, arrowEdge: .bottom) {
                            linkInsertPopover
                        }
                        toolbarDivider
                        toolbarIcon("list.bullet", active: selectionUnorderedList, help: "无序列表") {
                            busScope.post(busScope.bus.applyUnorderedListRequest)
                        }
                        toolbarIcon("list.number", active: selectionOrderedList, help: "有序列表") {
                            busScope.post(busScope.bus.applyOrderedListRequest)
                        }
                        toolbarIcon("checklist", active: selectionTaskList, help: "任务列表") {
                            busScope.post(busScope.bus.applyTaskListRequest)
                        }
                        toolbarIcon("text.quote", active: selectionBlockquote, help: "引用") {
                            busScope.post(busScope.bus.applyBlockquoteRequest)
                        }
                        toolbarIcon("curlybraces.square", help: "代码块") {
                            busScope.post(busScope.bus.applyCodeBlockRequest)
                        }
                        toolbarIcon("tablecells", help: "插入 3×3 表格") {
                            busScope.post(
                                busScope.bus.applyInsertTextRequest,
                                userInfo: ["text": Self.defaultTableMarkdown]
                            )
                        }
                        toolbarIcon("minus", help: "分割线") {
                            busScope.post(busScope.bus.applyHorizontalRuleRequest)
                        }
                    }
                    .padding(.trailing, 12)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(
                            colors: [.black, .black.opacity(0.0)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 14)
                    }
                )
            } else {
                Text("纯 Markdown 源码模式")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.leading, 4)
            }

            Spacer(minLength: 4)

            if busScope.activeUploads > 0 {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Theme.accent)
                    Text("上传中")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.trailing, 4)
            }

            toolbarIcon("magnifyingglass", active: showFindBar, help: "查找与替换 (⌘F)") {
                if showFindBar {
                    closeFindBar()
                } else {
                    openFindBar()
                }
            }

            if showSourceToggle {
                HStack(spacing: 2) {
                    modeChip(title: "实时", selected: !isRawSourceMode) {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp?.keyWindow?.makeFirstResponder(nil)
                        setRawSourceMode(false)
                    }
                    modeChip(title: "源码", selected: isRawSourceMode) {
                        VitalMarkdownEditorRegistry.commitActiveIME()
                        NSApp?.keyWindow?.makeFirstResponder(nil)
                        setRawSourceMode(true)
                    }
                }
                .padding(2)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            }
        }
    }

    private var linkInsertPopover: some View {
        let trimmedURL = linkURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let validNormalizedURL = Self.normalizedLinkURL(linkURLInput)
        let showInvalidHint = !trimmedURL.isEmpty && validNormalizedURL == nil

        return VStack(alignment: .leading, spacing: 8) {
            Text("插入链接")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.muted)

            if !linkSelectedPreview.isEmpty {
                Text("已选文本：\(linkSelectedPreview)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .frame(maxWidth: 260, alignment: .leading)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField("链接地址（如 https://… 或 github.com/…）", text: $linkURLInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(width: 260)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                showInvalidHint ? Theme.danger.opacity(0.6) : (linkFieldFocused ? Theme.accent.opacity(0.45) : .clear),
                                lineWidth: 1
                            )
                    )
                    .focused($linkFieldFocused)
                    .onSubmit { commitLinkInsert() }
                    .onExitCommand { showLinkPopover = false }

                TextField("显示文字（可选，留空保留已选文本）", text: $linkTitleInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(width: 260)
                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(linkTitleFieldFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                    )
                    .focused($linkTitleFieldFocused)
                    .onSubmit { commitLinkInsert() }
                    .onExitCommand { showLinkPopover = false }
            }

            HStack(spacing: 8) {
                if showInvalidHint {
                    Text("请输入有效的链接地址")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.danger)
                }
                Spacer(minLength: 4)
                Button("取消") {
                    showLinkPopover = false
                }
                .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                Button("插入") {
                    commitLinkInsert()
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .disabled(validNormalizedURL == nil)
            }
        }
        .padding(12)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    private var findAndReplaceBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    let next = !showReplaceRow
                    withAnimation(.easeInOut(duration: 0.12)) {
                        showReplaceRow = next
                    }
                    if !next {
                        replaceFieldFocused = false
                        VitalMarkdownEditorRegistry.setReplaceFieldFocused(false, scopeId: busScope.id)
                    }
                } label: {
                    Image(systemName: showReplaceRow ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(showReplaceRow ? Theme.accent : Theme.muted)
                        .frame(width: 18, height: 22)
                        .vitalHover(cornerRadius: 5, active: showReplaceRow)
                }
                .buttonStyle(.plain)
                .help(showReplaceRow ? "收起替换" : "展开替换")

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.tertiary)
                    TextField("查找…", text: $findText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink)
                        .focused($findFieldFocused)
                        .onChange(of: findText) { _, _ in
                            postFindQuery(index: 0)
                        }
                        .onSubmit {
                            stepFindMatch(delta: 1)
                        }
                        .onExitCommand {
                            closeFindBar()
                        }
                    if !findText.isEmpty {
                        Button {
                            findText = ""
                            postFindQuery(index: 0)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(findFieldFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                )

                Text(findMatchCount > 0 ? "\(findCurrentIndex + 1)/\(findMatchCount)" : "0")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(findMatchCount > 0 ? Theme.muted : Theme.tertiary)
                    .frame(minWidth: 28, alignment: .trailing)

                Button {
                    stepFindMatch(delta: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(findMatchCount > 0 ? Theme.ink : Theme.tertiary)
                        .frame(width: 22, height: 22)
                        .vitalHover(cornerRadius: 5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchCount == 0)
                .help("上一个匹配")

                Button {
                    stepFindMatch(delta: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(findMatchCount > 0 ? Theme.ink : Theme.tertiary)
                        .frame(width: 22, height: 22)
                        .vitalHover(cornerRadius: 5)
                }
                .buttonStyle(.plain)
                .disabled(findMatchCount == 0)
                .help("下一个匹配")

                Button {
                    closeFindBar()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 22, height: 22)
                        .vitalHover(cornerRadius: 5)
                }
                .buttonStyle(.plain)
                .help("关闭查找 (Esc)")
            }

            if showReplaceRow {
                HStack(spacing: 6) {
                    Color.clear.frame(width: 18, height: 1)

                    TextField("替换为…", text: $replaceText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink)
                        .focused($replaceFieldFocused)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(replaceFieldFocused ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
                        )
                        .onSubmit {
                            replaceCurrentMatch()
                        }
                        .onExitCommand {
                            closeFindBar()
                        }

                    Button("替换") {
                        replaceCurrentMatch()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(findText.isEmpty || findMatchCount == 0)

                    Button("全部") {
                        replaceAllMatches()
                    }
                    .buttonStyle(VitalSecondaryButtonStyle(compact: true))
                    .disabled(findText.isEmpty || findMatchCount == 0)
                }
            }
        }
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Theme.lineSubtle)
            .frame(width: 1, height: 11)
            .padding(.horizontal, 3)
    }

    private func toolbarButton(label: String, active: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: active ? .bold : .semibold, design: .rounded))
                .foregroundStyle(active ? Theme.accent : Theme.muted)
                .padding(.horizontal, 4)
                .frame(minWidth: 24, minHeight: 22, maxHeight: 22)
                .vitalHover(cornerRadius: 5, active: active)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func toolbarIcon(_ systemName: String, active: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? Theme.accent : Theme.muted)
                .frame(width: 22, height: 22)
                .vitalHover(cornerRadius: 5, active: active)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func modeChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.accent : Theme.muted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .vitalHover(cornerRadius: 4.5, active: selected)
        }
        .buttonStyle(.plain)
        .help("切换模式会清空当前文档撤销记录")
    }
}
