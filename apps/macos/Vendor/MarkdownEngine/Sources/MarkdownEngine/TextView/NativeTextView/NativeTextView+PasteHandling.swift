//
//  NativeTextView+PasteHandling.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 16.03.26.
//
//

import AppKit

extension NativeTextView {
    private static let pastableTextExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkd", "txt", "text"
    ]
    private static let maxPastableFileBytes = 2_000_000

    override func paste(_ sender: Any?) {
        guard isEditable else {
            super.paste(sender)
            return
        }

        let pasteboard = NSPasteboard.general

        if let imageEmbed = onPasteImage?(pasteboard) {
            if !imageEmbed.isEmpty {
                insertBlockEmbed(imageEmbed)
            }
            return
        }

        // Our own copy: prefer the private raw-markdown flavor so an in-app
        // copy→paste round-trips byte-exact. The derived HTML flavor is lossy
        // (e.g. the HTML renderer drops the `|UUID` of a wiki link), so this
        // must win over the HTML branch below.
        if let ownMarkdown = pasteboard.string(forType: MarkdownPasteboardWriter.markdownType) {
            let sanitized = sanitizePastedText(ownMarkdown)
            if !sanitized.isEmpty {
                insertPastedMarkdown(sanitized, storageForm: true)
                return
            }
        }

        // Rich paste: convert an HTML flavor (Claude, browsers, Word, Notion)
        // into Markdown so lists, headings, tables, and inline formatting
        // survive — the Obsidian-style incoming direction. Only run the
        // converter when the HTML actually carries block-level structure;
        // inline-only HTML (VS Code's per-line <div>s, a casually copied bold
        // word or link) would otherwise lose code indentation or gain stray
        // markdown, so we let it fall through to the clean plain-text flavor.
        if let html = pasteboard.string(forType: .html),
           Self.htmlHasBlockStructure(html),
           let markdown = HTMLToMarkdownConverter.markdown(fromHTML: html) {
            let sanitized = sanitizePastedText(markdown)
            if !sanitized.isEmpty {
                insertPastedMarkdown(sanitized)
                return
            }
        }

        if let pasted = pasteboard.string(forType: .string) {
            let sanitized = sanitizePastedText(pasted)
            if !sanitized.isEmpty {
                insertPastedMarkdown(sanitized)
                return
            }
        }

        if let fileText = textFromPastedFileURL(pasteboard: pasteboard) {
            let sanitized = sanitizePastedText(fileText)
            if !sanitized.isEmpty {
                insertPastedMarkdown(sanitized)
                return
            }
        }

        pasteAsPlainText(sender)
    }

    /// Insert pasted content as its own coalescing-fenced undo step: the paste
    /// enters via `insertText` (the typing path), so without fences before and
    /// after, the next edit coalesces into it and one Cmd+Z reverts both.
    private func insertPasted(_ text: String, replacementRange: NSRange) {
        breakUndoCoalescing()
        insertText(text, replacementRange: replacementRange)
        undoManager?.setActionName("Paste")
        breakUndoCoalescing()
    }

    /// Insert pasted text so it fits the line the caret is on: without a marker
    /// that line already has (`SmartPaste`; code and raw source take the text as it is), and with
    /// a quote's `>` on every further line instead of only the first.
    /// `storageForm`: our own copy, whose links carry their ids (`storageMarkdown`).
    func insertPastedMarkdown(_ text: String, storageForm: Bool = false) {
        var sel = selectedRange()
        let caret = sel.location
        var prepared = text.trimmingCharacters(in: .whitespaces)
        let adapted = SmartPaste.adapt(text, replacing: sel, in: string, listHelpers: configuration.lists.helpersEnabled)
        if !configuration.rawSourceMode, adapted != SmartPaste.Result(range: sel, text: prepared),
           !MarkdownDetection.isInsideCodeBlock(location: caret, in: string, registry: configuration.extensionRegistry) {
            sel = adapted.range
            prepared = adapted.text
        }
        prepared = MarkdownLists.blockquoteContinuedPaste(prepared, at: caret, in: string)
        // A paste ENDING in a table row would park the caret inside the table,
        // keeping its raw pipe source on screen. Add a line break so the caret
        // lands on a fresh line below and the table renders immediately.
        if endsInTableRow(prepared) { prepared += "\n" }
        if storageForm, prepared.contains("[["),
           let inserted = insertStorageMarkdown(prepared, replacing: sel, actionName: "Paste") {
            setSelectedRange(NSRange(location: NSMaxRange(inserted), length: 0))
            scrollRangeToVisible(selectedRange())
            return
        }
        insertPasted(prepared, replacementRange: sel)
    }

    /// Last line looks like a `|…|` table row and no newline follows it yet.
    private func endsInTableRow(_ text: String) -> Bool {
        guard !text.hasSuffix("\n"),
              let lastLine = text.split(separator: "\n", omittingEmptySubsequences: false).last
        else { return false }
        let t = lastLine.trimmingCharacters(in: .whitespaces)
        return t.count >= 3 && t.hasPrefix("|") && t.hasSuffix("|")
    }

    /// Inserts `embed` (storage form: `[[Name|id]]`, `![[Name|id]]`) at the selection
    /// on lines of its own, as one undo step (`insertStorageMarkdown`).
    func insertBlockEmbed(_ embed: String, actionName: String = "Paste") {
        let sel = selectedRange()
        let nsText = string as NSString
        var prefix = ""
        var suffix = ""
        if sel.location > 0, nsText.character(at: sel.location - 1) != 0x0A {
            prefix = "\n"
        }
        let afterLocation = sel.location + sel.length
        if afterLocation < nsText.length, nsText.character(at: afterLocation) != 0x0A {
            suffix = "\n"
        }
        guard let inserted = insertStorageMarkdown(prefix + embed + suffix, replacing: sel,
                                                   actionName: actionName) else { return }
        setSelectedRange(NSRange(location: NSMaxRange(inserted), length: 0))
        scrollRangeToVisible(selectedRange())
    }

    /// Puts `storage` (Markdown as the document stores it, links with their ids) in
    /// place of `range` as one undo step, and returns where it went. Links go in as
    /// their DISPLAY form with the id on `.wikiLinkID`, as every other link insertion
    /// does (`applyInlineReplacement`): inserted raw, the `|id` showed in the text.
    /// Raw source mode shows the stored text itself, ids included.
    @discardableResult
    func insertStorageMarkdown(_ storage: String, replacing range: NSRange, actionName: String) -> NSRange? {
        let raw = configuration.rawSourceMode
        let state = WikiLinkService.makeDisplayState(from: storage)
        let text = raw ? storage : state.display
        let display = text as NSString

        let coordinator = delegate as? NativeTextViewCoordinator
        breakUndoCoalescing()
        coordinator?.isProgrammaticEdit = true
        defer { coordinator?.isProgrammaticEdit = false }
        guard shouldChangeText(in: range, replacementString: text) else { return nil }
        textStorage?.replaceCharacters(in: range, with: text)
        for (key, link) in raw ? [:] : state.metadata {
            guard let id = link.id, !id.isEmpty else { continue }
            let open = display.character(at: key.location) == 0x21 ? 3 : 2   // `![[` or `[[`
            let length = key.length - open - 2
            guard length > 0 else { continue }
            textStorage?.addAttribute(.wikiLinkID, value: id,
                                      range: NSRange(location: range.location + key.location + open, length: length))
        }
        didChangeText()
        undoManager?.setActionName(actionName)
        breakUndoCoalescing()
        return NSRange(location: range.location, length: display.length)
    }

    /// `range` as the document stores it: its links carry their ids again (`[[Name|id]]`),
    /// read off `.wikiLinkID`. Copy carries this, so pasted links stay links to the same node.
    func storageMarkdown(in range: NSRange) -> String {
        guard let ts = textStorage, range.length > 0, NSMaxRange(range) <= ts.length else { return "" }
        let piece = ts.attributedSubstring(from: range)
        guard !configuration.rawSourceMode else { return piece.string }
        return WikiLinkService.makeStorageState(from: piece.string, existingMetadata: [:],
                                                textStorage: NSTextStorage(attributedString: piece)).storage
    }

    /// Reads the textual content of a pasted markdown/text file URL — the
    /// fallback that makes iOS Universal Clipboard pastes useful.
    /// Resolves symlinks first, verifies extension + regular-file + size cap
    /// (2 MB), and reads bounded bytes via `FileHandle`.
    private func textFromPastedFileURL(pasteboard: NSPasteboard) -> String? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        for url in urls where url.isFileURL {
            guard Self.pastableTextExtensions.contains(url.pathExtension.lowercased()) else { continue }
            let resolved = url.resolvingSymlinksInPath()
            guard resolved.isFileURL,
                  Self.pastableTextExtensions.contains(resolved.pathExtension.lowercased()) else {
                continue
            }
            guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  (values.fileSize ?? 0) <= Self.maxPastableFileBytes else {
                continue
            }
            guard let handle = try? FileHandle(forReadingFrom: resolved) else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: Self.maxPastableFileBytes + 1),
                  data.count <= Self.maxPastableFileBytes else {
                continue
            }
            if let s = String(data: data, encoding: .utf8) { return s }
            var converted: NSString?
            if NSString.stringEncoding(
                for: data,
                encodingOptions: nil,
                convertedString: &converted,
                usedLossyConversion: nil
            ) != 0, let s = converted as String? {
                return s
            }
        }
        return nil
    }

    /// Lightweight check for menu validation: inspects only pasteboard file URL
    /// extensions without touching the filesystem or reading file contents.
    private static func hasPastableTextFileURL(on pasteboard: NSPasteboard) -> Bool {
        guard pasteboard.availableType(from: [.fileURL]) != nil else { return false }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls.contains {
            $0.isFileURL && pastableTextExtensions.contains($0.pathExtension.lowercased())
        }
    }

    func sanitizePastedText(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "\r\n", with: "\n")
        // Normalize pasted bullet glyphs (• ‣ ◦ ·) at line start to Markdown '- ' lists.
        if let bulletRegex = try? NSRegularExpression(pattern: #"^([ \t]*)[•‣◦·][ \t]+"#, options: [.anchorsMatchLines]) {
            let nsRange = NSRange(location: 0, length: (out as NSString).length)
            out = bulletRegex.stringByReplacingMatches(in: out, range: nsRange, withTemplate: "$1- ")
        }
        if let regex = try? NSRegularExpression(pattern: "\\n{3,}") {
            let nsRange = NSRange(location: 0, length: (out as NSString).length)
            out = regex.stringByReplacingMatches(in: out, range: nsRange, withTemplate: "\n\n")
        }
        // The first line keeps its indentation, which says how a copied list nests;
        // `insertPastedMarkdown` drops it everywhere else.
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = out.range(of: trimmed)?.lowerBound else { return "" }
        return out[..<start].reversed().prefix { $0 == " " || $0 == "\t" }.reversed() + trimmed
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if let undoState = validateUndoItem(item) { return undoState }
        if item.action == #selector(paste(_:)), isEditable {
            let pasteboard = NSPasteboard.general
            if pasteboard.availableType(from: [MarkdownPasteboardWriter.markdownType, .string, .html]) != nil {
                return true
            }
            if PasteboardImageReader.hasPastableImageType(on: pasteboard) { return true }
            if Self.hasPastableTextFileURL(on: pasteboard) { return true }
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - HTML structure guard

    /// True when `html` carries block-level structure worth converting to
    /// Markdown — a list, heading, table, blockquote, preformatted block, or
    /// horizontal rule. Inline-only markup (<div>/<span>/<b>/<i>/<a>/<p>) is not
    /// enough: converting it would mangle VS Code's per-line <div> code or turn
    /// a casually copied bold word / link into stray markdown, so those pastes
    /// should fall through to the clean plain-text flavor instead.
    static func htmlHasBlockStructure(_ html: String) -> Bool {
        // "li" included bare: Chromium serializes a within-list selection as
        // naked <li> elements without the ul/ol wrapper (Claude/ChatGPT copies).
        let blockTags = ["ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6",
                         "table", "blockquote", "pre", "hr"]
        for tag in blockTags where openingTagCount(html, tag, stopAfter: 1) > 0 {
            return true
        }
        // Formatted prose (chatbot / web / Word copy): several real paragraphs
        // plus inline formatting. A lone styled word/sentence (≤1 <p>) and
        // VS Code's div/span code (no <p> at all) stay on the plain-text path.
        let inlineTags = ["strong", "em", "b", "i", "code", "mark", "del", "s", "a", "u"]
        if openingTagCount(html, "p", stopAfter: 2) >= 2,
           inlineTags.contains(where: { openingTagCount(html, $0, stopAfter: 1) > 0 }) {
            return true
        }
        return false
    }

    /// Occurrences of an opening `<tag>` / `<tag …>` / `<tag/>` in `html`,
    /// case-insensitive. The boundary check keeps prefixes from matching
    /// (`<p` vs `<pre`, `<b` vs `<br>`, `<s` vs `<span`). Stops counting at
    /// `stopAfter` so callers pay only for the answer they need.
    private static func openingTagCount(_ html: String, _ tag: String, stopAfter: Int) -> Int {
        let needle = "<" + tag
        var count = 0
        var searchRange = html.startIndex..<html.endIndex
        while let r = html.range(of: needle, options: .caseInsensitive, range: searchRange) {
            if r.upperBound < html.endIndex {
                let c = html[r.upperBound]
                if c == ">" || c == "/" || c == " " || c == "\t" || c == "\n" || c == "\r" {
                    count += 1
                    if count >= stopAfter { return count }
                }
            }
            searchRange = r.upperBound..<html.endIndex
        }
        return count
    }
}
