import AppKit
import MarkdownEngine
import SwiftUI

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
    var pendingInsertAppendIfUntouched: Bool = false
    var stealFocusOnPendingInsert: Bool = true
    var onOpenEntity: ((String, String) -> Void)? = nil
    var onOpenVitalURL: ((String) -> Void)? = nil
    var resolveUploadURL: ((String) async -> URL?)? = nil
    var onUploadAttachment: (@MainActor (Data, String, String) async -> (url: String, name: String, isImage: Bool)?)? = nil
    var onUploadError: ((String) -> Void)? = nil
    var surfaceStyle: VitalMarkdownSurfaceStyle = .subtle

    @State private var busScope = VitalMarkdownBusScope()
    @State private var imageBridge = VitalMarkdownImageBridge()
    @State private var localRawOverride: Bool? = nil
    @State private var isFocused: Bool = false
    @State private var selectionState = VitalMarkdownSelectionState()

    // Link popover state
    @State private var showLinkPopover: Bool = false
    @State private var linkSelectedPreview: String = ""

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

    // MARK: - Paste & File Drop Attachment Upload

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
                            guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                                  values.isRegularFile == true,
                                  let size = values.fileSize,
                                  size > 0 else {
                                return .unsupportedOrUnreadable
                            }
                            if size > Self.maxAttachmentBytes {
                                return .oversized
                            }
                            let media = InboxMedia(
                                fileURL: resolved,
                                mime: mime,
                                byteCount: size,
                                modified: values.contentModificationDate
                            )
                            guard let data = try? await media.loadData(), !data.isEmpty else {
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
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "mov", "qt": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "ogg", "oga": return "audio/ogg"
        case "wav": return "audio/wav"
        case "flac": return "audio/flac"
        default: return nil
        }
    }

    static func sanitizedMarkdownLabel(_ raw: String) -> String {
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

    // MARK: - Link Normalization & Click Handling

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

    // MARK: - Body & Surface Composition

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
                    toolbarView
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                        .padding(.bottom, 2)
                }

                if showFindBar && isEditable {
                    findBarView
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
                    toolbarView
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            Theme.surfaceSubtle.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .padding(.bottom, showFindBar ? 6 : 10)
                }

                if showFindBar && isEditable {
                    findBarView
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

    private var toolbarView: some View {
        VitalMarkdownToolbar(
            busScope: busScope,
            selection: selectionState,
            isRawSourceMode: isRawSourceMode,
            showSourceToggle: showSourceToggle,
            showFindBar: showFindBar,
            showLinkPopover: $showLinkPopover,
            linkSelectedPreview: linkSelectedPreview,
            onOpenLinkPopover: openLinkPopover,
            onCommitLink: commitLinkInsert,
            onToggleFindBar: {
                if showFindBar {
                    closeFindBar()
                } else {
                    openFindBar()
                }
            },
            onSetRawSourceMode: setRawSourceMode
        )
    }

    private var findBarView: some View {
        VitalMarkdownFindBar(
            showReplaceRow: $showReplaceRow,
            findText: $findText,
            replaceText: $replaceText,
            findMatchCount: findMatchCount,
            findCurrentIndex: findCurrentIndex,
            findFieldFocused: $findFieldFocused,
            replaceFieldFocused: $replaceFieldFocused,
            scopeId: busScope.id,
            onQueryChanged: { postFindQuery(index: 0) },
            onStepMatch: stepFindMatch,
            onReplaceCurrent: replaceCurrentMatch,
            onReplaceAll: replaceAllMatches,
            onClose: { closeFindBar() }
        )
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

    // MARK: - Lifecycle, Focus Registry & Notification Wiring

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
                selectionState.reset()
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
                    selectionState.reset()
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
                    VitalMarkdownFindActions.postClearHighlights(on: busScope)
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
                guard !isRawSourceMode, let info = note.userInfo else { return }
                selectionState.apply(userInfo: info)
            }
            .onReceive(NotificationCenter.default.publisher(for: .vitalMarkdownShortcut)) { note in
                handleMarkdownShortcutNotification(note)
            }
    }

    private func applyFindNotificationHandlers<Content: View>(to content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: busScope.findResultsName)) { note in
                if let resolved = VitalMarkdownFindActions.clampedFindResults(
                    userInfo: note.userInfo,
                    currentIndex: findCurrentIndex
                ) {
                    findMatchCount = resolved.count
                    findCurrentIndex = resolved.index
                }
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

    private func consumePendingInsert(_ snippet: String?) {
        guard let snippet, !snippet.isEmpty else { return }
        busScope.post(
            busScope.bus.applyInsertTextRequest,
            userInfo: [
                "text": snippet,
                "appendIfUntouched": pendingInsertAppendIfUntouched,
                "ensureNewline": pendingInsertAppendIfUntouched,
                "stealFocus": stealFocusOnPendingInsert,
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
        if isFocused,
           let tv = NSApp?.keyWindow?.firstResponder as? NSTextView,
           !tv.isFieldEditor {
            linkSelectedPreview = Self.selectedPreviewText(from: tv)
        } else {
            linkSelectedPreview = ""
        }
        showLinkPopover = true
    }

    private func commitLinkInsert(url normalizedURL: String, title sanitizedTitle: String) {
        showLinkPopover = false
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
                if findFieldFocused {
                    VitalMarkdownFindActions.selectAllInActiveFieldEditor()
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
        VitalMarkdownFindActions.postClearHighlights(on: busScope)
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
            VitalMarkdownFindActions.postClearHighlights(on: busScope)
            return
        }
        let targetIndex = max(0, index)
        findCurrentIndex = targetIndex
        VitalMarkdownFindActions.postFindQuery(query: findText, index: targetIndex, on: busScope)
    }

    private func stepFindMatch(delta: Int) {
        guard findMatchCount > 0 else { return }
        let next = VitalMarkdownFindActions.wrappedMatchIndex(
            current: findCurrentIndex,
            delta: delta,
            count: findMatchCount
        )
        postFindQuery(index: next)
    }

    private func replaceCurrentMatch() {
        guard !findText.isEmpty, findMatchCount > 0 else { return }
        VitalMarkdownFindActions.postReplaceCurrent(
            query: findText,
            replacement: replaceText,
            index: findCurrentIndex,
            on: busScope
        )
    }

    private func replaceAllMatches() {
        guard !findText.isEmpty, findMatchCount > 0 else { return }
        VitalMarkdownFindActions.postReplaceAll(
            query: findText,
            replacement: replaceText,
            on: busScope
        )
    }
}
