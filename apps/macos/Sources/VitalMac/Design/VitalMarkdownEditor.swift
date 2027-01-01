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

    /// Extracts deduplicated `[[task:<uuid>]]` / `[[inbox:<uuid>]]` references in first-seen order.
    static func extractEntities(from text: String) -> [EntityReference] {
        guard !text.isEmpty, text.contains("[["), let re = inlineEntityRegex else { return [] }
        let ns = text as NSString
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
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
@MainActor
final class VitalMarkdownImageBridge: ObservableObject {
    @Published private(set) var revision: Int = 0

    private final class LockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var inFlight = Set<String>()
        private var failed = Set<String>()
        private var activeTokens: [String: UUID] = [:]
        private var tasks: [String: (id: UUID, task: Task<Void, Never>)] = [:]

        /// Atomically reserves `key` as in-flight if it is neither already in-flight nor failed.
        func beginInFlight(key: String) -> UUID? {
            lock.lock()
            defer { lock.unlock() }
            guard !inFlight.contains(key), !failed.contains(key) else { return nil }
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
            guard !failed.isEmpty else { return false }
            failed.removeAll()
            return true
        }

        func cancelAll() {
            lock.lock()
            let active = Array(tasks.values.map(\.task))
            tasks.removeAll()
            activeTokens.removeAll()
            inFlight.removeAll()
            lock.unlock()
            for task in active {
                task.cancel()
            }
        }
    }

    private let state = LockBox()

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

    func makeProvider(resolveUploadURL: ((String) async -> URL?)?) -> VitalEmbeddedImageProvider {
        let state = self.state
        return VitalEmbeddedImageProvider(
            revision: revision,
            lookup: { [weak self] rawURL in
                guard let resolved = Self.cacheKey(for: rawURL) else { return nil }
                if let cached = RemoteImageCache.shared.cachedImageSync(for: resolved.key) {
                    return cached
                }
                // Synchronous lock-guarded check prevents per-keystroke Task spam for in-flight/failed URLs.
                guard let token = state.beginInFlight(key: resolved.key) else {
                    return nil
                }
                let task = Task { @MainActor [weak self] in
                    var didFail = false
                    defer {
                        state.finish(key: resolved.key, token: token, didFail: didFail && !Task.isCancelled)
                    }
                    if RemoteImageCache.shared.cachedImageSync(for: resolved.key) != nil {
                        self?.revision &+= 1
                        return
                    }
                    let targetURL: URL?
                    if let attachmentId = resolved.attachmentId, let resolver = resolveUploadURL {
                        targetURL = await resolver(attachmentId)
                    } else {
                        targetURL = VitalProtocol.externalSafeURL(rawURL)
                    }
                    guard !Task.isCancelled, let url = targetURL else {
                        if !Task.isCancelled { didFail = true }
                        return
                    }
                    guard let cg = await BoundedImageDownloader.shared.fetchAndDecodeCGImage(url: url),
                          !Task.isCancelled else {
                        if !Task.isCancelled { didFail = true }
                        return
                    }
                    let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    RemoteImageCache.shared.store(image, for: resolved.key)
                    self?.revision &+= 1
                }
                state.storeTask(task, forKey: resolved.key, token: token)
                return nil
            }
        )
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

// MARK: - Per-Instance Scoped Format Bus

/// Gives each `VitalMarkdownEditor` instance isolated notification names so formatting actions
/// in one editor (e.g., side drawer vs main pane) never cross-fire into another open editor.
final class VitalMarkdownBusScope: ObservableObject {
    let id = UUID()
    let bus: MarkdownEditorBus
    let selectionBoldName: Notification.Name
    let selectionItalicName: Notification.Name
    let findResultsName: Notification.Name

    @MainActor var activeDocumentId: String = ""
    @MainActor var isDisappeared: Bool = false
    @MainActor @Published var activeUploads: Int = 0

    init() {
        let prefix = "plus.aimo.vital.md.\(id.uuidString)."
        let selBold = Notification.Name(prefix + "selBold")
        let selItalic = Notification.Name(prefix + "selItalic")
        let findRes = Notification.Name(prefix + "findResults")
        self.selectionBoldName = selBold
        self.selectionItalicName = selItalic
        self.findResultsName = findRes
        self.bus = MarkdownEditorBus(
            applyBoldRequest: Notification.Name(prefix + "bold"),
            applyItalicRequest: Notification.Name(prefix + "italic"),
            applyHeadingRequest: Notification.Name(prefix + "heading"),
            applyHighlightRequest: Notification.Name(prefix + "highlight"),
            applyStrikethroughRequest: Notification.Name(prefix + "strike"),
            applyInlineCodeRequest: Notification.Name(prefix + "inlineCode"),
            applyBlockquoteRequest: Notification.Name(prefix + "quote"),
            applyUnorderedListRequest: Notification.Name(prefix + "ul"),
            applyOrderedListRequest: Notification.Name(prefix + "ol"),
            applyLinkRequest: Notification.Name(prefix + "link"),
            applyCodeBlockRequest: Notification.Name(prefix + "codeBlock"),
            applyHorizontalRuleRequest: Notification.Name(prefix + "hr"),
            applyInsertTextRequest: Notification.Name(prefix + "insertText"),
            selectionBoldDidChange: selBold,
            selectionItalicDidChange: selItalic,
            findClearHighlights: Notification.Name(prefix + "findClear"),
            findQuery: Notification.Name(prefix + "findQuery"),
            findResults: findRes,
            replaceCurrent: Notification.Name(prefix + "replaceCurrent"),
            replaceAll: Notification.Name(prefix + "replaceAll")
        )
    }

    func post(_ name: Notification.Name?, userInfo: [AnyHashable: Any]? = nil) {
        guard let name else { return }
        NotificationCenter.default.post(name: name, object: nil, userInfo: userInfo)
    }
}

// MARK: - Shared Live Markdown Editor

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
    var onOpenEntity: ((String, String) -> Void)? = nil
    var onOpenVitalURL: ((String) -> Void)? = nil
    var resolveUploadURL: ((String) async -> URL?)? = nil
    var onUploadAttachment: ((Data, String, String) async -> (url: String, name: String, isImage: Bool)?)? = nil

    @StateObject private var busScope = VitalMarkdownBusScope()
    @StateObject private var imageBridge = VitalMarkdownImageBridge()
    @State private var localRawOverride: Bool? = nil
    @State private var isFocused: Bool = false
    @State private var selectionBold: Bool = false
    @State private var selectionItalic: Bool = false

    // Link popover state
    @State private var showLinkPopover: Bool = false
    @State private var linkURLInput: String = ""
    @FocusState private var linkFieldFocused: Bool

    // In-document Find & Replace state
    @State private var showFindBar: Bool = false
    @State private var showReplaceRow: Bool = false
    @State private var findText: String = ""
    @State private var replaceText: String = ""
    @State private var findMatchCount: Int = 0
    @State private var findCurrentIndex: Int = 0
    @FocusState private var findFieldFocused: Bool

    private nonisolated static let maxAttachmentBytes = 25 * 1024 * 1024
    private nonisolated static let maxTiffClipboardBytes = 40 * 1024 * 1024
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
        services: MarkdownEditorServices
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
            textInsets: TextInsets(horizontal: 6, vertical: 8),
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
            images: imageBridge.makeProvider(resolveUploadURL: resolveUploadURL),
            syntaxHighlighter: VitalPlainCodeHighlighter(),
            latex: NoOpLatexRenderer(),
            bus: busScope.bus
        )
        return Self.makeConfiguration(
            rawSourceMode: isRawSourceMode,
            fitsContent: fitsContent,
            services: services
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

    private var editorPasteImageHandler: ((NSPasteboard) -> String?)? {
        guard isEditable, let uploader = onUploadAttachment else { return nil }
        let expectedDocId = documentId
        let scope = busScope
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
                guard png.count <= Self.maxAttachmentBytes else { return "" }
                let filename = "pasted-\(timestamp).png"
                Task { @MainActor in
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
            if let tiff = pboard.data(forType: .tiff), !tiff.isEmpty {
                guard tiff.count <= Self.maxTiffClipboardBytes else { return "" }
                let filename = "pasted-\(timestamp).png"
                Task { @MainActor in
                    let converted = await Task.detached(priority: .userInitiated) { () -> Data? in
                        guard let rep = NSBitmapImageRep(data: tiff),
                              let png = rep.representation(using: .png, properties: [:]),
                              !png.isEmpty,
                              png.count <= Self.maxAttachmentBytes else {
                            return nil
                        }
                        return png
                    }.value
                    guard let converted else { return }
                    await Self.uploadAndInsert(
                        data: converted,
                        mime: "image/png",
                        filename: filename,
                        expectedDocId: expectedDocId,
                        scope: scope,
                        uploader: uploader
                    )
                }
                return ""
            }
            return nil
        }
    }

    private var editorFileDrop: EditorFileDrop? {
        guard isEditable, let uploader = onUploadAttachment else { return nil }
        let expectedDocId = documentId
        let scope = busScope
        return EditorFileDrop(
            action: { files, _ in
                files.contains(where: { Self.inferredAttachmentMime(for: $0) != nil }) ? .handOff : .refuse
            },
            markdown: { _ in nil },
            handOff: { files in
                Task { @MainActor in
                    for url in files {
                        guard !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { break }
                        let loaded = await Task.detached(priority: .userInitiated) { () -> (Data, String, String)? in
                            let resolved = url.resolvingSymlinksInPath()
                            guard let mime = Self.inferredAttachmentMime(for: resolved),
                                  let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                                  values.isRegularFile == true,
                                  let size = values.fileSize,
                                  size > 0,
                                  size <= Self.maxAttachmentBytes,
                                  let data = try? Data(contentsOf: resolved),
                                  !data.isEmpty,
                                  data.count <= Self.maxAttachmentBytes else {
                                return nil
                            }
                            return (data, mime, resolved.lastPathComponent)
                        }.value
                        guard let (data, mime, filename) = loaded else { continue }
                        await Self.uploadAndInsert(
                            data: data,
                            mime: mime,
                            filename: filename,
                            expectedDocId: expectedDocId,
                            scope: scope,
                            uploader: uploader
                        )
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
        uploader: (Data, String, String) async -> (url: String, name: String, isImage: Bool)?
    ) async {
        guard !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { return }
        scope.activeUploads += 1
        defer { scope.activeUploads = max(0, scope.activeUploads - 1) }
        guard let result = await uploader(data, mime, filename) else { return }
        guard !scope.isDisappeared, scope.activeDocumentId == expectedDocId else { return }
        let safeName = sanitizedMarkdownLabel(result.name).isEmpty ? "attachment" : sanitizedMarkdownLabel(result.name)
        let snippet = result.isImage ? "\n![\(safeName)](\(result.url))\n" : "[\(safeName)](\(result.url))"
        scope.post(scope.bus.applyInsertTextRequest, userInfo: ["text": snippet])
    }

    static func vitalRoutePath(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("vital://"),
              let url = URL(string: trimmed) else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = components?.encodedHost ?? url.host ?? ""
        let rawPath = components?.percentEncodedPath ?? url.path
        var path = ""
        if !host.isEmpty {
            path += "/\(host)"
        }
        if !rawPath.isEmpty {
            path += rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)"
        }
        if path.isEmpty {
            path = "/"
        }
        if let query = components?.percentEncodedQuery ?? url.query, !query.isEmpty {
            path += "?\(query)"
        }
        return path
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
        VStack(alignment: .leading, spacing: 0) {
            if showToolbar && isEditable {
                formatToolbar
                Divider().overlay(Theme.hairline)
            }

            if showFindBar && isEditable {
                findAndReplaceBar
                Divider().overlay(Theme.hairline)
            }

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
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isFocused ? Theme.accent.opacity(0.45) : Theme.hairline, lineWidth: 1)
        )
        .onAppear {
            busScope.isDisappeared = false
            busScope.activeDocumentId = documentId
            if let initialInsert = pendingInsertText?.wrappedValue, !initialInsert.isEmpty {
                DispatchQueue.main.async {
                    consumePendingInsert(pendingInsertText?.wrappedValue)
                }
            }
        }
        .onChange(of: documentId) { _, nextDocId in
            busScope.activeDocumentId = nextDocId
            if showFindBar {
                closeFindBar()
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
        .onChange(of: isRawSourceMode) { _, _ in
            if showFindBar && !findText.isEmpty {
                let targetIndex = findCurrentIndex
                DispatchQueue.main.async {
                    postFindQuery(index: targetIndex)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: busScope.selectionBoldName)) { note in
            if let active = note.userInfo?["isBold"] as? Bool {
                selectionBold = active
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: busScope.selectionItalicName)) { note in
            if let active = note.userInfo?["isItalic"] as? Bool {
                selectionItalic = active
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: busScope.findResultsName)) { note in
            if let count = note.userInfo?["count"] as? Int {
                findMatchCount = count
                if count == 0 {
                    findCurrentIndex = 0
                } else if findCurrentIndex >= count {
                    findCurrentIndex = count - 1
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vitalMarkdownShortcut)) { note in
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
        .onReceive(NotificationCenter.default.publisher(for: .vitalFocusEditorFind)) { _ in
            guard isFocused, isEditable else { return }
            openFindBar()
        }
        .onDisappear {
            busScope.isDisappeared = true
            if showFindBar {
                busScope.post(busScope.bus.findClearHighlights)
            }
            imageBridge.cancelAll()
        }
    }

    private func consumePendingInsert(_ snippet: String?) {
        guard let snippet, !snippet.isEmpty else { return }
        busScope.post(busScope.bus.applyInsertTextRequest, userInfo: ["text": snippet])
        pendingInsertText?.wrappedValue = nil
    }

    private func openLinkPopover() {
        linkURLInput = ""
        showLinkPopover = true
        DispatchQueue.main.async {
            linkFieldFocused = true
        }
    }

    private func commitLinkInsert() {
        let trimmed = linkURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        showLinkPopover = false
        linkURLInput = ""
        DispatchQueue.main.async {
            busScope.post(busScope.bus.applyLinkRequest, userInfo: ["url": trimmed])
        }
    }

    private func openFindBar() {
        showFindBar = true
        DispatchQueue.main.async {
            findFieldFocused = true
            if !findText.isEmpty {
                postFindQuery(index: findCurrentIndex)
            }
        }
    }

    private func closeFindBar() {
        showFindBar = false
        showReplaceRow = false
        findMatchCount = 0
        findCurrentIndex = 0
        busScope.post(busScope.bus.findClearHighlights)
    }

    private func postFindQuery(index: Int) {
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
                        toolbarButton(label: "H2", help: "二级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 2])
                        }
                        toolbarButton(label: "H3", help: "三级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 3])
                        }
                        toolbarDivider
                        toolbarIcon("bold", active: selectionBold, help: "加粗 (⌘B)") {
                            busScope.post(busScope.bus.applyBoldRequest)
                        }
                        toolbarIcon("italic", active: selectionItalic, help: "斜体 (⌘I)") {
                            busScope.post(busScope.bus.applyItalicRequest)
                        }
                        toolbarIcon("strikethrough", help: "删除线 (⇧⌘X)") {
                            busScope.post(busScope.bus.applyStrikethroughRequest)
                        }
                        toolbarIcon("chevron.left.forwardslash.chevron.right", help: "行内代码 (⌘E)") {
                            busScope.post(busScope.bus.applyInlineCodeRequest)
                        }
                        toolbarIcon("link", active: showLinkPopover, help: "插入链接 (⇧⌘K)") {
                            openLinkPopover()
                        }
                        .popover(isPresented: $showLinkPopover, arrowEdge: .bottom) {
                            linkInsertPopover
                        }
                        toolbarDivider
                        toolbarIcon("list.bullet", help: "无序列表") {
                            busScope.post(busScope.bus.applyUnorderedListRequest)
                        }
                        toolbarIcon("list.number", help: "有序列表") {
                            busScope.post(busScope.bus.applyOrderedListRequest)
                        }
                        toolbarIcon("text.quote", help: "引用") {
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
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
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
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        setRawSourceMode(false)
                    }
                    modeChip(title: "源码", selected: isRawSourceMode) {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        setRawSourceMode(true)
                    }
                }
                .padding(2)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.surfaceMuted.opacity(0.45))
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 0, bottomTrailingRadius: 0, topTrailingRadius: 10, style: .continuous))
    }

    private var linkInsertPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("插入链接")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.muted)
            HStack(spacing: 6) {
                TextField("https://…", text: $linkURLInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(width: 210)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 1)
                    )
                    .focused($linkFieldFocused)
                    .onSubmit { commitLinkInsert() }
                Button("插入") {
                    commitLinkInsert()
                }
                .buttonStyle(VitalPrimaryButtonStyle(compact: true))
                .disabled(linkURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                    withAnimation(.easeInOut(duration: 0.12)) {
                        showReplaceRow.toggle()
                    }
                } label: {
                    Image(systemName: showReplaceRow ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(showReplaceRow ? Theme.accent : Theme.muted)
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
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
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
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
                        .contentShape(Rectangle())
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
                        .contentShape(Rectangle())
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
                        .contentShape(Rectangle())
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
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Theme.hairline, lineWidth: 1)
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
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Theme.surfaceMuted.opacity(0.32))
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 2)
    }

    private func toolbarButton(label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.muted)
                .frame(minWidth: 22, minHeight: 22)
                .contentShape(Rectangle())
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
                .background(active ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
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
                .background(selected ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("切换模式会清空当前文档撤销记录")
    }
}
