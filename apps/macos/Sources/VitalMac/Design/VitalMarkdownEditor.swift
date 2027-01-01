import AppKit
import MarkdownEngine
import SwiftUI

// MARK: - Vital Wiki-Link Resolver (Lossless `[[task:<uuid>]]` / `[[inbox:<uuid>]]`)

/// Resolves Vital's native entity references (`[[task:<uuid>]]` / `[[inbox:<uuid>]]`) without rewriting
/// storage syntax into `[[Name|id]]` (returning empty `id` preserves exact server/Web storage format).
struct VitalWikiLinkResolver: WikiLinkResolver {
    private static let entityRegex = try? NSRegularExpression(
        pattern: #"^(task|inbox):([0-9a-fA-F-]{36})$"#,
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
    private var inFlightKeys = Set<String>()
    private var failedKeys = Set<String>()
    private var tasks: [String: Task<Void, Never>] = [:]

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
        VitalEmbeddedImageProvider(
            revision: revision,
            lookup: { [weak self] rawURL in
                guard let resolved = Self.cacheKey(for: rawURL) else { return nil }
                if let cached = RemoteImageCache.shared.cachedImageSync(for: resolved.key) {
                    return cached
                }
                Task { @MainActor [weak self] in
                    self?.scheduleDownloadIfNeeded(
                        rawURL: rawURL,
                        cacheKey: resolved.key,
                        attachmentId: resolved.attachmentId,
                        resolveUploadURL: resolveUploadURL
                    )
                }
                return nil
            }
        )
    }

    private func scheduleDownloadIfNeeded(
        rawURL: String,
        cacheKey: String,
        attachmentId: String?,
        resolveUploadURL: ((String) async -> URL?)?
    ) {
        guard !inFlightKeys.contains(cacheKey), !failedKeys.contains(cacheKey) else { return }
        if RemoteImageCache.shared.image(for: cacheKey) != nil {
            revision &+= 1
            return
        }
        inFlightKeys.insert(cacheKey)
        tasks[cacheKey] = Task { [weak self] in
            defer {
                self?.inFlightKeys.remove(cacheKey)
                self?.tasks.removeValue(forKey: cacheKey)
            }
            var targetURL: URL?
            if let attachmentId, let resolver = resolveUploadURL {
                targetURL = await resolver(attachmentId)
            } else {
                targetURL = VitalProtocol.externalSafeURL(rawURL)
            }
            guard !Task.isCancelled, let url = targetURL else {
                if !Task.isCancelled { self?.failedKeys.insert(cacheKey) }
                return
            }
            guard let cg = await BoundedImageDownloader.shared.fetchAndDecodeCGImage(url: url),
                  !Task.isCancelled else {
                if !Task.isCancelled { self?.failedKeys.insert(cacheKey) }
                return
            }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            RemoteImageCache.shared.store(image, for: cacheKey)
            self?.revision &+= 1
        }
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        inFlightKeys.removeAll()
    }

    deinit {
        for task in tasks.values { task.cancel() }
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
final class VitalMarkdownBusScope {
    let id = UUID()
    let bus: MarkdownEditorBus

    init() {
        let prefix = "plus.aimo.vital.md.\(id.uuidString)."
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
            selectionBoldDidChange: Notification.Name(prefix + "selBold"),
            selectionItalicDidChange: Notification.Name(prefix + "selItalic")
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
    @ObservedObject var store: VitalStore
    var fontSize: CGFloat = 14
    var placeholder: String = ""
    var isEditable: Bool = true
    var fitsContent: Bool = false
    var minHeight: CGFloat = 180
    var showToolbar: Bool = true
    var showSourceToggle: Bool = true
    /// Optional external override binding for `实时 / 源码` when the parent view renders the mode toggle in its own header.
    var externalRawSourceMode: Binding<Bool>? = nil
    var onOpenEntity: ((String, String) -> Void)? = nil
    var resolveUploadURL: ((String) async -> URL?)? = nil
    var onDropFiles: (([URL]) -> Void)? = nil

    @State private var busScope = VitalMarkdownBusScope()
    @StateObject private var imageBridge = VitalMarkdownImageBridge()
    @State private var localRawOverride: Bool? = nil
    @State private var isFocused: Bool = false
    @State private var selectionBold: Bool = false
    @State private var selectionItalic: Bool = false

    private var isRawSourceMode: Bool {
        if let externalRawSourceMode {
            return externalRawSourceMode.wrappedValue
        }
        return localRawOverride ?? !store.liveMarkdownEditorEnabled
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
            incompleteLink: Theme.nsAccent.withAlphaComponent(0.7),
            findMatchHighlight: Theme.nsSelected,
            findCurrentMatchHighlight: Theme.nsAccent.withAlphaComponent(0.32),
            latexLightModeText: Theme.nsInk,
            latexDarkModeText: Theme.nsInk,
            strikethroughColor: Theme.nsMuted,
            highlightColor: Theme.nsAccent.withAlphaComponent(0.22)
        )
    }

    static func makeConfiguration(
        rawSourceMode: Bool,
        fitsContent: Bool,
        services: MarkdownEditorServices
    ) -> MarkdownEditorConfiguration {
        MarkdownEditorConfiguration(
            theme: makeTheme(),
            services: services,
            codeBlock: CodeBlockStyle(fontSizeScale: 0.88, paragraphSpacing: 4, horizontalIndent: 10),
            inlineCode: InlineCodeStyle(fontSizeScale: 0.88),
            lists: ListStyle(helpersEnabled: true, autoClosePairsEnabled: false, indentPerLevel: 22, maximumNestingLevel: 4, extraLineHeight: 2),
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

    private var editorFileDrop: EditorFileDrop? {
        guard let onDropFiles else { return nil }
        return EditorFileDrop(
            action: { files, _ in files.isEmpty ? .refuse : .handOff },
            markdown: { _ in nil },
            handOff: { files in onDropFiles(files) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showToolbar && isEditable {
                formatToolbar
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
                fileDrop: editorFileDrop,
                onLinkClick: { link, _ in
                    if let entity = VitalWikiLinkResolver.parseEntity(link) {
                        onOpenEntity?(entity.kind, entity.id)
                    } else if let url = VitalProtocol.externalSafeURL(link) {
                        NSWorkspace.shared.open(url)
                    }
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
        .onReceive(NotificationCenter.default.publisher(for: busScope.bus.selectionBoldDidChange!)) { note in
            if let active = note.userInfo?["isBold"] as? Bool {
                selectionBold = active
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: busScope.bus.selectionItalicDidChange!)) { note in
            if let active = note.userInfo?["isItalic"] as? Bool {
                selectionItalic = active
            }
        }
        .onDisappear {
            imageBridge.cancelAll()
        }
    }

    private var formatToolbar: some View {
        HStack(spacing: 2) {
            if !isRawSourceMode {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        toolbarButton(label: "H2", help: "二级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 2])
                        }
                        toolbarButton(label: "H3", help: "三级标题") {
                            busScope.post(busScope.bus.applyHeadingRequest, userInfo: ["level": 3])
                        }
                        toolbarDivider
                        toolbarIcon("bold", active: selectionBold, help: "加粗") {
                            busScope.post(busScope.bus.applyBoldRequest)
                        }
                        toolbarIcon("italic", active: selectionItalic, help: "斜体") {
                            busScope.post(busScope.bus.applyItalicRequest)
                        }
                        toolbarIcon("strikethrough", help: "删除线") {
                            busScope.post(busScope.bus.applyStrikethroughRequest)
                        }
                        toolbarIcon("chevron.left.forwardslash.chevron.right", help: "行内代码") {
                            busScope.post(busScope.bus.applyInlineCodeRequest)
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
                        toolbarIcon("minus", help: "分割线") {
                            busScope.post(busScope.bus.applyHorizontalRuleRequest)
                        }
                    }
                }
            } else {
                Text("纯 Markdown 源码模式")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.leading, 4)
            }

            Spacer(minLength: 4)

            if showSourceToggle {
                HStack(spacing: 2) {
                    modeChip(title: "实时", selected: !isRawSourceMode) {
                        setRawSourceMode(false)
                    }
                    modeChip(title: "源码", selected: isRawSourceMode) {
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

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 3)
    }

    private func toolbarButton(label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.muted)
                .frame(minWidth: 24, minHeight: 22)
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
                .frame(width: 24, height: 22)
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
    }
}
